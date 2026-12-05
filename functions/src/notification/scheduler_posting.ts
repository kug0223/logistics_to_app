// notification/scheduler_posting.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {Timestamp, type Firestore} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {BIZ_IMAGE_STATE_COL, bizImageUpdateFields} from "../business_image_thumb";
import {txReadinessReader} from "../application/shared";
import {srvTerminateWaitingApplicationInTx} from "../common/application";
import {hasValidBusinessLicense} from "../common/business";
import {srvDeletionBarrierExistsInTx} from "../common/callable";
import {db} from "../common/firebase";
import {srvActivationGeneration, srvPersistNotificationInTx} from "../common/notify";
import {srvSchedulerEventNotificationId} from "./shared";
import {
  buildPostingCapacityScopeKey,
  getEffectiveActivePostingCountTx,
  resolvePostingCapacityContextTx,
  syncGroupMasterStatus,
} from "../posting/shared";
import {SRV_CLOSE_CLEANUP_COL, srvCloseCleanupClear, srvCloseSlotsCleanupFlow} from "../posting/slot_close";
import {evaluatePostingReadinessFirestore, srvFlexSlotCompleteness} from "../posting/to_write";
import type {SrvFlexSlotCompleteness} from "../posting/to_write";

/** 예약 공개를 막은 이유 코드(tos.publishBlockedReason). */
const SRV_SLOT_BLOCK_REASON: Record<Exclude<SrvFlexSlotCompleteness, "COMPLETE">, string> = {
  INCOMPLETE: "SLOTS_INCOMPLETE",
  UNVERIFIED: "SLOTS_UNVERIFIED",
};

/**
 * 1️⃣ 예약 공개 TO 처리
 * @param {Timestamp} now - 현재 시간
 */
async function processScheduledPublish(now: Timestamp): Promise<void> {
  console.log("  📢 [예약공개] 처리 중...");

  const snapshot = await db
    .collection("tos")
    .where("publishMode", "==", "scheduled")
    .where("isPublished", "==", false)
    .where("publishAt", "<=", now)
    .limit(500)
    .get();
  if (snapshot.size >= 500) {
    console.warn("  ⚠️ [예약공개] 500건 limit 도달 — 다음 실행에서 잔여 처리");
  }

  if (snapshot.empty) {
    console.log("  ✅ [예약공개] 공개할 TO 없음");
    return;
  }

  console.log(`  📋 [예약공개] 대상 TO: ${snapshot.size}개`);

  // [CAPACITY-STAGE3B] pre-batch bizActiveCounts/appConfigSnap 제거 — per-scope TX로 전환
  // [5D.1A] Business Posting Readiness 일괄 조회 (scheduled activation 재검증)
  const uniqueBizIds = [...new Set(
    snapshot.docs
      .map((d) => d.data().businessId as string | undefined)
      .filter((id): id is string => !!id),
  )];
  // [CAPACITY-STAGE3B] bizId → ownerUid 수집 Map (TX grouping용 — scope pre-group)
  const bizOwnerMap = new Map<string, string>();

  // [P4.4C.1] 여기서는 **ownerId 만** 모은다.
  //
  //   예전에는 이 자리에서 손으로 쓴 부분 readiness 를 판정했다 —
  //   승인 + 등록증(필드 truthy 만, Storage provenance 없음) + 활성 업무.
  //   canonical gate(`assertBusinessPostingReady`)와 **다른 판정 코드**였고,
  //   계약서 템플릿과 고용주 날인이 빠져 있었다. 판정을 두 벌 두면 한쪽이
  //   조용히 뒤처진다.
  //
  //   readiness 는 transaction 안에서 canonical evaluator 하나로 본다.
  //   ownerId 는 scope 그룹핑에 필요하므로 그것만 미리 읽는다.
  await Promise.all(
    uniqueBizIds.map(async (bizId): Promise<void> => {
      try {
        const bizSnap = await db.collection("businesses").doc(bizId).get();
        const ownerId = bizSnap.data()?.ownerId as string | undefined;
        if (ownerId) bizOwnerMap.set(bizId, ownerId);
      } catch (e) {
        console.error("    ⚠️ bizId=" + bizId + " owner 조회 실패:", e);
      }
    }),
  );

  // ── [CAPACITY-STAGE3B] per-scope-group TX ───────────────────────────────────
  // eligible 후보를 scopeKey(오너) 단위로 그룹화 — 각 그룹을 단일 TX로 처리
  const scopeGroups = new Map<string, admin.firestore.QueryDocumentSnapshot[]>();

  for (const doc of snapshot.docs) {
    const data = doc.data();
    if (data.closedBy != null) {
      console.log(`    ⏭ ${doc.id} 수동마감 상태 — 공개 건너뜀`);
      continue;
    }
    // [INVITE-DELETE-GUARD] soft delete(callableDeleteTO)는 status·publishMode 를
    //   그대로 둔다 — 이 검사가 없으면 삭제한 예약 공고가 공개 시각에 ACTIVE·게시로
    //   되살아나고 공개 알림까지 나간다.
    if (data.isDeleted === true) {
      console.log(`    ⏭ ${doc.id} 삭제된 공고 — 공개 건너뜀`);
      continue;
    }
    const bizId = data.businessId as string | undefined;
    if (!bizId) {
      console.warn(`    ⚠️ ${doc.id} businessId 없음 — 건너뜀`);
      continue;
    }
    // [P4.4C.1] readiness 는 transaction 안에서 본다 — 여기서 미리
    //   거르지 않는다(판정 시점과 commit 시점이 갈라지지 않게).
    const ownerId = bizOwnerMap.get(bizId);
    if (!ownerId) {
      console.warn(`    ⚠️ [CAPACITY-STAGE3B] ${doc.id} ownerId 없음 — 건너뜀`);
      continue;
    }
    const scopeKey = buildPostingCapacityScopeKey(ownerId);
    if (!scopeGroups.has(scopeKey)) scopeGroups.set(scopeKey, []);
    scopeGroups.get(scopeKey)!.push(doc);
  }

  const publishedTOIds: string[] = [];
  const affectedGroupIds = new Set<string>();
  let processedCount = 0;

  for (const [expectedScopeKey, groupDocs] of scopeGroups) {
    // 결정론적 순서: publishAt ASC, 동일 시각이면 doc ID ASC
    groupDocs.sort((a, b) => {
      const aMs = (a.data().publishAt as admin.firestore.Timestamp | undefined)?.toMillis() ?? 0;
      const bMs = (b.data().publishAt as admin.firestore.Timestamp | undefined)?.toMillis() ?? 0;
      if (aMs !== bMs) return aMs - bMs;
      return a.id < b.id ? -1 : 1;
    });

    const groupBizIds = [...new Set(
      groupDocs.map((d) => d.data().businessId as string).filter(Boolean),
    )];
    const groupToRefs = groupDocs.map((d) => db.collection("tos").doc(d.id));
    let groupPublishedIds: string[] = [];

    // [P4.4C.1] 예약 공개 readiness 는 **transaction 안에서** 본다.
    //
    //   P4.4C 에서는 transaction **밖에서** 한 번 확인했다. 그러면 확인과
    //   commit 사이에 창이 남는다 — 템플릿이나 사업주 날인이 그 사이에
    //   지워져도 그대로 ACTIVE 가 된다(TOCTOU). 근로자에게는 "확정해도
    //   계약을 만들 수 없는 공고" 가 열린다.
    //
    //   그래서 prerequisite 문서를 같은 transaction 의 **read-set** 에
    //   넣는다. 그 문서가 commit 사이에 바뀌면 Firestore 가 transaction 을
    //   재시도하므로 stale 상태로 공개되지 않는다.
    //
    //   사업자등록증만 예외다 — 그 판정은 Storage 객체 존재까지 보므로
    //   Firestore read-set 에 넣을 수 없다. 그 축은 아래에서 transaction
    //   밖에서 본다(필드 값은 read-set 에 들어간다).
    const licenseBlockedBizIds = new Set<string>();
    for (const bizId of groupBizIds) {
      try {
        const bizSnapPre = await db.collection("businesses").doc(bizId).get();
        if (!(await hasValidBusinessLicense(bizId, bizSnapPre.data()))) {
          licenseBlockedBizIds.add(bizId);
        }
      } catch (e) {
        // 못 읽었으면 공개하지 않는다 — fail closed.
        licenseBlockedBizIds.add(bizId);
        console.warn(
          "[processScheduledPublish] 등록증 확인 실패 biz=" + bizId + ":",
          String(e)
        );
      }
    }
    try {
      await db.runTransaction(async (tx) => {
        // ── ALL READS FIRST ─────────────────────────────────────────────────

        // 모든 사업장 신선 재읽기 + scope drift 검증
        const freshBizSnaps = await Promise.all(
          groupBizIds.map((bizId) => tx.get(db.collection("businesses").doc(bizId))),
        );
        for (const bizSnap of freshBizSnaps) {
          if (!bizSnap.exists) {
            throw new Error(`SCOPE_DRIFT: 사업장(${bizSnap.id}) 없음 — 그룹 건너뜀`);
          }
          const freshOwnerId = bizSnap.data()?.ownerId as string | undefined;
          if (!freshOwnerId) {
            throw new Error(`SCOPE_DRIFT: 사업장(${bizSnap.id}) ownerId 없음 — 그룹 건너뜀`);
          }
          if (buildPostingCapacityScopeKey(freshOwnerId) !== expectedScopeKey) {
            throw new Error(
              `SCOPE_DRIFT: 사업장(${bizSnap.id}) scopeKey 변경 — 그룹 건너뜀`,
            );
          }
        }

        // [P4.4C.1] readiness — **이 read 들이 read-set 에 들어간다.**
        //   업무·계약서 템플릿·사업주 날인 문서가 commit 전에 바뀌면
        //   transaction 이 재시도되고, 그때 이 판정이 다시 돈다.
        const blockedReasonByBiz = new Map<string, string>();
        for (let bi = 0; bi < groupBizIds.length; bi++) {
          const bizId = groupBizIds[bi];
          if (licenseBlockedBizIds.has(bizId)) {
            blockedReasonByBiz.set(bizId, "BUSINESS_LICENSE_NOT_READY");
            continue;
          }
          // [D4] 예약 공개는 이미 만든 공고다 — 업무유형 활성 여부로 막지 않는다.
          const reason = await evaluatePostingReadinessFirestore(
            bizId, freshBizSnaps[bi].data(), txReadinessReader(tx), {existingPosting: true}
          );
          if (reason) blockedReasonByBiz.set(bizId, reason);
        }
        // owner capacity context (첫 번째 bizId 기준 — 동일 오너 검증 완료)
        const {scopeKey, activePostingCapacity} =
          await resolvePostingCapacityContextTx(tx, groupBizIds[0]);
        if (scopeKey !== expectedScopeKey) {
          throw new Error(`SCOPE_DRIFT: resolver scopeKey 불일치 — 그룹 건너뜀`);
        }

        // 모든 candidate TO 신선 재읽기
        const freshToSnaps = await Promise.all(groupToRefs.map((ref) => tx.get(ref)));
        // [IMG1] 사업장별 대표사진 상태(쓰기 전 읽기) — 공개 때 공고 스냅샷을 최신으로.
        const imgStateByBiz = new Map<string, Record<string, unknown> | null>();
        await Promise.all(groupBizIds.map(async (bid) => {
          const st = await tx.get(db.collection(BIZ_IMAGE_STATE_COL).doc(bid));
          imgStateByBiz.set(bid, bizImageUpdateFields(st.data(), admin.firestore.FieldValue.delete()));
        }));

        // 오너 scope 현재 활성 공고 수
        const nowMs = Date.now();
        const effectiveCount = await getEffectiveActivePostingCountTx(tx, scopeKey, nowMs);
        let remaining = activePostingCapacity - effectiveCount;
        // [CREATE-ROLLBACK] 슬롯 완성 판정도 READ 다 — 쓰기 전에 모두 읽는다
        //   (트랜잭션은 쓰기 뒤 읽기를 허용하지 않는다).
        const slotVerdicts = await Promise.all(freshToSnaps.map((fs) => fs.exists ?
          srvFlexSlotCompleteness(fs.ref, fs.data()!, tx) :
          Promise.resolve("COMPLETE" as SrvFlexSlotCompleteness)));

        // ── WRITES (모든 READ 완료 후) ────────────────────────────────────
        groupPublishedIds = [];

        for (let i = 0; i < groupDocs.length; i++) {
          if (remaining <= 0) break;

          const freshSnap = freshToSnaps[i];
          if (!freshSnap.exists) continue;
          const freshData = freshSnap.data()!;

          // 신선 재검증 — 다른 세션이 이미 처리했거나 상태 변경된 경우 방어
          if (freshData.isPublished === true) continue;
          if (freshData.status !== "SCHEDULED") continue;
          if (freshData.publishMode !== "scheduled") continue;
          if (freshData.closedBy != null) continue;
          // [INVITE-DELETE-GUARD] 쓰기 직전에도 삭제를 다시 본다(사전 필터와 이 tx 사이 경합).
          if (freshData.isDeleted === true) continue;
          // [N5R · 판정303r E1] 공개 이력이 있는 장기 공고의 보존 만료가 지났으면 예약 공개하지 않고 이유를 남긴다(새 기간 자동 부여 0).
          //   준비 상태·슬롯 판정보다 먼저 — 만료된 재공개는 그 밖의 조건과 무관하게 공개하지 않는다.
          {
            const sExp = freshData.postingExpiryDate as admin.firestore.Timestamp | undefined;
            if (freshData.type === "contract" && freshData.unpublishedAt != null && sExp &&
                typeof sExp.toMillis === "function" && sExp.toMillis() <= now.toMillis()) {
              if (freshData.publishBlockedReason !== "POSTING_PERIOD_ENDED") {
                tx.update(freshSnap.ref, {publishBlockedReason: "POSTING_PERIOD_ENDED", publishBlockedAt: now});
              }
              continue;
            }
          }
          // [CREATE-ROLLBACK] 슬롯 생성이 끝났다고 증명되지 않는 슬롯 공고는 공개하지 않고,
          //   왜 막혔는지를 같은 트랜잭션에서 적는다(관리자 수정 화면이 읽는다).
          const slotVerdict = slotVerdicts[i];
          if (slotVerdict !== "COMPLETE") {
            const code = SRV_SLOT_BLOCK_REASON[slotVerdict];
            if (freshData.publishBlockedReason !== code) {
              tx.update(freshSnap.ref, {publishBlockedReason: code, publishBlockedAt: now});
            }
            continue;
          }
          // [P4.4C.1] 준비 미충족 사업장의 TO 는 SCHEDULED 로 남긴다.
          //   그리고 **왜** 막혔는지를 같은 transaction 에서 적는다 —
          //   판정과 기록이 갈라지면 화면이 낡은 이유를 말한다.
          //   자동 마감·자동 취소는 하지 않는다(별도 정책).
          const blockedReason =
            blockedReasonByBiz.get(freshData.businessId as string);
          if (blockedReason) {
            if (freshData.publishBlockedReason !== blockedReason) {
              tx.update(freshSnap.ref, {
                publishBlockedReason: blockedReason,
                publishBlockedAt: now,
              });
            }
            continue;
          }
          const freshPublishAt = freshData.publishAt as admin.firestore.Timestamp | undefined;
          if (!freshPublishAt || freshPublishAt.toMillis() > now.toMillis()) continue;

          tx.update(freshSnap.ref, {
            ...(imgStateByBiz.get(freshData.businessId as string) ?? {}), // [IMG1]
            isPublished: true,
            publishedAt: now,
            status: "ACTIVE",
            statusUpdatedAt: now,
            postingCapacityScopeKey: scopeKey,
            // [P4.4C.1] 공개됐으니 막힘 흔적을 지운다 — 남겨 두면 화면이
            //   이미 해결된 이유를 계속 말한다.
            publishBlockedReason: admin.firestore.FieldValue.delete(),
            publishBlockedAt: admin.firestore.FieldValue.delete(),
          });
          groupPublishedIds.push(freshSnap.id);
          remaining--;
        }
      });

      // TX 성공 후 side effects 수집 (TX commit 후에만)
      for (const toId of groupPublishedIds) {
        publishedTOIds.push(toId);
        processedCount++;
        const originalDoc = snapshot.docs.find((d) => d.id === toId);
        if (originalDoc?.data().groupId) {
          affectedGroupIds.add(originalDoc.data().groupId as string);
        }
        console.log(`    → ${toId} 공개 처리 (scope: ${expectedScopeKey})`);
      }
    } catch (groupErr) {
      // 그룹 격리: 해당 scope 그룹은 SCHEDULED 유지, 다음 실행에서 재시도
      console.error(`  ❌ [예약공개] scope(${expectedScopeKey}) TX 실패 — SCHEDULED 유지:`, groupErr);
    }
  }

  const skipped = snapshot.size - processedCount;
  console.log(`  ✅ [예약공개] ${processedCount}개 TO 공개 완료! (건너뜀: ${skipped}개)`);

  // [008] 공개된 TO의 슬롯 중 visibleFrom이 이미 지난 것은 삭제 — 즉시 노출
  // (publishMode 변경이나 조기 게시로 visibleFrom이 과거 일자에 남아있는 경우 대응)
  // [PERF-2026-07-16] 순차 → Promise.allSettled 병렬 처리 (TO 간 독립적)
  await Promise.allSettled(
    publishedTOIds.map(async (toId) => {
      const slotsSnap = await db
        .collection("tos").doc(toId)
        .collection("slots").get();
      if (slotsSnap.empty) return;
      let slotBatch = db.batch();
      let slotCount = 0;
      for (const slot of slotsSnap.docs) {
        const vf = slot.data().visibleFrom as Timestamp | undefined;
        if (vf && vf.toMillis() <= now.toMillis()) {
          slotBatch.update(slot.ref, { visibleFrom: admin.firestore.FieldValue.delete() });
          slotCount++;
          if (slotCount >= 499) {
            await slotBatch.commit();
            slotBatch = db.batch();
            slotCount = 0;
          }
        }
      }
      if (slotCount > 0) await slotBatch.commit();
    })
  ).then((results) => {
    results.forEach((r, i) => {
      if (r.status === "rejected") {
        console.error(`  ⚠️ [예약공개] ${publishedTOIds[i]} 슬롯 visibleFrom 정리 실패:`, r.reason);
      }
    });
  });

  // 그룹 마스터 상태 동기화 — 병렬 처리로 N번 순차 쿼리 단축
  await Promise.all([...affectedGroupIds].map((gid) => syncGroupMasterStatus(db, gid)));
}

// ═══════════════════════════════════════════════════════════
// 📦 WorkDetail 마감 처리
// ═══════════════════════════════════════════════════════════

/**
 * 2️⃣ WorkDetail 시간 마감 처리 — contract TO 전용
 *    flex TO의 workDetail 마감은 processSlotWorkDetailExpiry에서 처리
 * @param {Timestamp} now - 현재 시간
 */
async function processWorkDetailExpiry(now: Timestamp): Promise<void> {
  console.log("  🔒 [WorkDetail 마감] 처리 중...");

  const tosSnapshot = await db
    .collection("tos")
    .where("status", "==", "ACTIVE")
    .where("type", "==", "contract")
    .limit(500)
    .get();

  if (tosSnapshot.empty) {
    console.log("  ✅ [WorkDetail 마감] 활성 TO 없음");
    return;
  }

  if (tosSnapshot.size >= 500) {
    console.warn("  ⚠️ [WorkDetail 마감] 500건 limit 도달 — 다음 실행에서 잔여 처리");
  }
  console.log(`  📋 [WorkDetail 마감] 활성 TO: ${tosSnapshot.size}개 검사`);

  // workDetails는 TO 문서에 embedded array로 저장 (서브컬렉션 제거됨)
  const candidates: {toDoc: FirebaseFirestore.QueryDocumentSnapshot; expiredTypes: string[]}[] = [];
  for (const toDoc of tosSnapshot.docs) {
    const workDetails: any[] = toDoc.data().workDetails ?? [];
    const expiredTypes = [...new Set(workDetails
      .filter((wd: any) => srvWorkDetailExpiredAt(wd, now))
      .map((wd: any) => wd.workType as string))];
    if (expiredTypes.length > 0) candidates.push({toDoc, expiredTypes});
  }

  let totalClosed = 0;
  const affectedTOIds = new Set<string>();
  const affectedGroupIds = new Set<string>();

  // [RETRY-OVERLAP 2026-10-27] ① 대기 지원 자동 취소(지원서별 거래 + 알림 문서)
  //   ② 전부 성공한 TO 만 업무상세 마감(TO별 거래).
  //   [L001] 만료된 workType의 PENDING 지원서를 AUTO_CANCELED로 처리 — CF syncTOStats가 totalPending 재계산.
  await Promise.allSettled(
    candidates.map(async ({toDoc, expiredTypes}) => {
      const toId = toDoc.id;
      try {
        const c = await srvCancelPendingForExpiredTypes(
          db.collection("applications").where("toId", "==", toId), expiredTypes, now,
          "WORK_DETAIL_EXPIRED",
          (d) => `${d.businessName ?? "사업장"} 업무 상세가 마감되어 지원이 자동 취소되었습니다.`);
        if (c.changed > 0) console.log(`    → ${toId} PENDING ${c.changed}건 AUTO_CANCELED`);
        if (c.failed > 0) {
          console.warn(`  ⚠️ [WorkDetail 마감] ${toId} 자동 취소 ${c.failed}건 실패 — 업무상세를 열어 두고 다음 실행에서 다시 본다`);
          return;
        }
        // 거래 안에서 다시 본다 — 취소한 업무만 닫는다(그 사이 바뀐 업무를 취소 없이 닫지 않는다)
        const r = await db.runTransaction(async (tx) => {
          const snap = await tx.get(toDoc.ref);
          const d = snap.exists ? snap.data() : undefined;
          if (!d || d.status !== "ACTIVE") return null;
          const wds: any[] = d.workDetails ?? [];
          const types = new Set(wds
            .filter((wd: any) => srvWorkDetailExpiredAt(wd, now) && expiredTypes.includes(wd.workType))
            .map((wd: any) => wd.workType as string));
          if (types.size === 0) return null;
          tx.update(toDoc.ref, {
            workDetails: wds.map((wd: any) => types.has(wd.workType) ?
              {...wd, closedAt: now, closedReason: "TIME_EXPIRED"} :
              wd),
            // [판정292 J2 · 판정293] 서버 자동 마감도 편집 버전을 올린다 — 마감 전 폼으로 저장하면 STALE-EDIT.
            //   실제로 닫은 업무가 있을 때만(위 no-op 은 쓰기 0) · 같은 거래의 fresh 값 + 1.
            editRevision: ((d.editRevision as number | undefined) ?? 0) + 1,
          });
          return {types: [...types], groupId: d.groupId as string | undefined};
        });
        if (!r) return;
        totalClosed += r.types.length;
        affectedTOIds.add(toId);
        r.types.forEach((wt) => console.log(`    → ${toId}/${wt} WorkDetail 마감`));
        if (r.groupId) affectedGroupIds.add(r.groupId);
      } catch (err) {
        console.error(`[WorkDetail 마감] ${toId} 처리 실패 — 나머지 계속:`, err);
      }
    })
  );

  console.log(`  ✅ [WorkDetail 마감] ${totalClosed}개 마감 완료`);

  // [PERF-2026-07-16] TO status 동기화 — 병렬 처리
  await Promise.allSettled(
    [...affectedTOIds].map(async (toId) => {
      try {
        await syncTOStatusFromWorkDetails(db, toId);
      } catch (err) {
        console.error(`[WorkDetail 마감] TO ${toId} status 동기화 실패 — 나머지 계속:`, err);
      }
    })
  );

  // 영향받은 그룹 마스터 동기화 — 병렬 처리
  await Promise.all([...affectedGroupIds].map((gid) => syncGroupMasterStatus(db, gid)));
}

// [RETRY-OVERLAP 2026-10-27] 마감 자동 취소 — 지원서별 거래.
//   거래 안에서 지금도 PENDING 인지 본다(그 사이 확정·취소된 지원서를 덮지 않는다).
//   상태 전이와 근로자 알림 문서를 같은 거래에 쓴다 — 전이를 만든 거래만 알림이 생기고,
//   전이가 커밋됐는데 알림 문서가 없는 중간 상태가 없다. 탈퇴 barrier 는 읽기 구간에서 읽는다.
//   알림 id 는 지원서 + 활성화 세대(재지원은 새 사건). 푸시는 onNotificationCreated 가 보낸다.
async function srvExpiryCancelPending(
  appDocs: FirebaseFirestore.QueryDocumentSnapshot[],
  now: Timestamp,
  reason: string,
  bodyOf: (d: FirebaseFirestore.DocumentData) => string
): Promise<{changed: number; failed: number}> {
  const results = await Promise.allSettled(appDocs.map((appDoc) => db.runTransaction(async (tx) => {
    const snap = await tx.get(appDoc.ref);
    const cur = snap.exists ? snap.data() : undefined;
    if (!cur || cur.status !== "PENDING") return false;
    const uid = typeof cur.uid === "string" ? cur.uid : "";
    const suppressed = uid ? await srvDeletionBarrierExistsInTx(tx, uid) : true;
    tx.update(appDoc.ref, {
      status: "AUTO_CANCELED",
      canceledAt: now,
      cancelReason: reason,
    });
    if (!suppressed) {
      srvPersistNotificationInTx(tx, uid,
        srvSchedulerEventNotificationId(`expiry_autocancel_${reason}`, appDoc.id, `g${srvActivationGeneration(cur)}`), {
          userId: uid,
          type: "confirmationCanceled",
          category: "personal", // [Phase 2] 근무자에게 발송 → personal
          title: "지원 자동 취소",
          body: bodyOf(cur),
          data: {applicationId: appDoc.id, businessId: (cur.businessId as string) ?? "", screen: "mySchedule", reason},
          isRead: false,
          createdAt: now,
        });
    }
    return true;
  })));
  let changed = 0;
  results.forEach((r, i) => {
    if (r.status === "fulfilled" && r.value === true) changed++;
    else if (r.status === "rejected") {
      console.error(`[${reason}] ${appDocs[i].id} 자동 취소 거래 실패 — 다음 실행에서 다시 본다:`, r.reason);
    }
  });
  return {changed, failed: results.filter((r) => r.status === "rejected").length};
}

// [RETRY-OVERLAP 2026-10-27] 업무상세 만료 판정 — 세 마감 경로가 같은 술어를 쓴다(기존 식 그대로).
function srvWorkDetailExpiredAt(wd: any, now: Timestamp): boolean {
  if (wd.isEmergencyOpen === true) return false;
  if (wd.closedAt != null) return false;
  const deadline = wd.applicationDeadline as Timestamp | null | undefined;
  return deadline != null && typeof deadline.toMillis === "function" &&
    deadline.toMillis() <= now.toMillis();
}

// [RETRY-OVERLAP 2026-10-27] 한 마감 단위(업무상세·슬롯)의 대기 지원을 **먼저** 정리한다.
//   부모를 먼저 마감하면, 취소가 중간에 실패한 지원서는 다음 실행이 다시 보지 않는다
//   (마감된 업무는 만료 후보가 아니다) — PENDING 으로 영구히 남는다. 그래서 순서를 뒤집는다:
//   ① 지원서별 거래로 취소 ② 전부 성공했을 때만 부모를 거래로 마감.
//   실패하면 부모를 열어 두고 다음 실행이 둘 다 다시 한다.
async function srvCancelPendingForExpiredTypes(
  baseQuery: FirebaseFirestore.Query,
  workTypes: string[],
  now: Timestamp,
  reason: string,
  bodyOf: (d: FirebaseFirestore.DocumentData) => string
): Promise<{changed: number; failed: number}> {
  let failed = 0;
  let changed = 0;
  for (const workType of workTypes) {
    const pendingApps = await baseQuery
      .where("selectedWorkType", "==", workType)
      .where("status", "==", "PENDING")
      .get();
    if (pendingApps.empty) continue;
    const r = await srvExpiryCancelPending(pendingApps.docs, now, reason, bodyOf);
    changed += r.changed;
    failed += r.failed;
  }
  return {changed, failed};
}

// ═══════════════════════════════════════════════════════════
// 📦 슬롯 WorkDetail 마감 처리 (flex TO 전용)
// ═══════════════════════════════════════════════════════════

/**
 * 2-2️⃣ flex TO 슬롯의 WorkDetail 시간 마감 처리
 *
 * flex TO는 workDetails가 슬롯 서브컬렉션에 저장됨.
 * 각 슬롯의 workDetail.applicationDeadline이 지나면 closedAt을 기록하고,
 * 슬롯 내 모든 workDetail이 마감되면 슬롯 status를 'closed'로 갱신.
 * isManualClosed는 건드리지 않음 — 자동 만료와 수동 마감을 구분해야
 * 재오픈 가능 여부를 올바르게 판단할 수 있음.
 *
 * @param {Timestamp} now - 현재 시간
 */
async function processSlotWorkDetailExpiry(now: Timestamp): Promise<void> {
  console.log("  🔒 [슬롯 WorkDetail 마감] 처리 중...");

  // 열린 슬롯 전체 조회 (collection group)
  // limit(5000): 무제한 조회 시 비용 폭탄 방지 — 5000개 초과 슬롯은 다음 실행에서 처리됨
  // [SLOT-001 수정] "full" 슬롯도 포함 — full 슬롯도 PENDING 지원서가 있을 수 있음
  const slotsSnap = await db
    .collectionGroup("slots")
    .where("status", "in", ["open", "full"])
    .limit(5000)
    .get();

  if (slotsSnap.size >= 5000) {
    console.warn("  ⚠️ [슬롯 WorkDetail 마감] 5000건 limit 도달 — 초과분은 다음 실행에서 처리. 슬롯 폭증 시 CF 메모리 압박 가능.");
  }

  if (slotsSnap.empty) {
    console.log("  ✅ [슬롯 WorkDetail 마감] 처리할 슬롯 없음");
    return;
  }

  console.log(`  📋 [슬롯 WorkDetail 마감] 오픈 슬롯: ${slotsSnap.size}개 검사`);

  // 1단계: 만료된 업무가 있는 슬롯
  type SlotPending = {
    slotDoc: FirebaseFirestore.QueryDocumentSnapshot;
    expiredTypes: string[];
    toId: string | undefined;
  };
  const pending: SlotPending[] = [];

  for (const slotDoc of slotsSnap.docs) {
    const slotData = slotDoc.data();
    if (slotData.closedBy != null) continue;

    const workDetails: any[] = slotData.workDetails ?? [];
    if (workDetails.length === 0) continue;

    const expiredTypes = [...new Set(workDetails
      .filter((wd: any) => srvWorkDetailExpiredAt(wd, now))
      .map((wd: any) => wd.workType as string))];
    if (expiredTypes.length === 0) continue;

    // [AUD-9 S1 · rules_303 §3] 공고 id 는 **경로로만** 정한다. 슬롯 데이터 toId 는 공고 관리자가 create/update 로
    //   쓸 수 있는 값이다(rules 가 묶지 않음). 예전처럼 데이터를 경로보다 먼저 믿으면 A 사업장 관리자가 자기 슬롯에
    //   toId = B 공고를 적고 만료 업무를 두는 것만으로, 이 스케줄러가 B 공고의 같은 slotId·업무 PENDING 지원을
    //   AUTO_CANCELED 하고 B 공고 totalRequired 를 줄이고 B 공고 상태를 동기화했다(교차 사업장 변조).
    //   tos/{toId}/slots 아래가 아닌 'slots' 문서는 이 스케줄러의 대상이 아니다. 데이터 toId 가 경로와 다르면 기록만 남긴다.
    const parentDoc = slotDoc.ref.parent.parent;
    if (!parentDoc || parentDoc.parent.id !== "tos") continue;
    const toId: string | undefined = parentDoc.id;
    if (slotData.toId != null && slotData.toId !== toId) {
      console.warn(`  ⚠️ [슬롯 WorkDetail 마감] ${toId}/${slotDoc.id} 데이터 toId 가 경로와 다름 — 경로 공고로 처리`);
    }

    pending.push({slotDoc, expiredTypes, toId});
  }

  // [CREATE-ROLLBACK] soft delete 된 공고의 슬롯은 마감 처리하지 않는다 — 생성 롤백·공식
  //   삭제로 지운 공고 아래 남은 슬롯에 workDetail 마감·공고 status 동기화·totalRequired
  //   감소를 쓰면 삭제된 공고가 다시 상태 전이를 일으킨다(트리거가 깨어난다). 만료 대상이
  //   된 공고만 읽는다. 읽지 못하면 이전처럼 처리한다(기존 동작 — 바꾸지 않는다).
  //   [RETRY-OVERLAP] 같은 읽기로 TO 존재도 안다 — 고아 슬롯은 예전처럼 슬롯만 닫는다.
  const toExists = new Map<string, boolean>();
  {
    const ids = [...new Set(pending.map((p) => p.toId).filter((x): x is string => !!x))];
    const deleted = new Set<string>();
    for (let i = 0; i < ids.length; i += 100) {
      const chunk = ids.slice(i, i + 100);
      try {
        const snaps = await db.getAll(...chunk.map((id) => db.collection("tos").doc(id)));
        snaps.forEach((t) => {
          toExists.set(t.id, t.exists);
          if (t.exists && t.get("isDeleted") === true) deleted.add(t.id);
        });
      } catch (e) {
        console.error("[슬롯 WorkDetail 마감] 공고 삭제 여부 확인 실패 — 기존대로 처리:", e);
      }
    }
    if (deleted.size > 0) {
      console.log(`    ⏭ 삭제된 공고 ${deleted.size}개의 슬롯 마감 건너뜀`);
      for (let i = pending.length - 1; i >= 0; i--) {
        const t = pending[i].toId;
        if (t && deleted.has(t)) pending.splice(i, 1);
      }
    }
  }

  let totalClosedDetails = 0;
  let totalClosedSlots = 0;
  const affectedTOIds = new Set<string>();

  // [RETRY-OVERLAP 2026-10-27] 슬롯마다 ① [L003] 대기 지원 자동 취소(지원서별 거래 + 알림 문서)
  //   ② 전부 성공했을 때만 슬롯별 거래로 마감 + [TO-M-06] TO.totalRequired 감소를 **같은 거래**에.
  //   겹친 두 실행 중 나중 거래는 이미 닫힌 항목을 보므로 다시 닫지도, 다시 빼지도 않는다.
  //   TO 는 거래에서 읽지 않고 increment 만 쓴다(같은 TO 의 슬롯 거래끼리 읽기 경합을 만들지 않는다).
  //   같은 슬롯의 만료되지 않은 업무와 그 지원서는 건드리지 않는다.
  await Promise.allSettled(
    pending.map(async ({slotDoc, expiredTypes, toId}) => {
      try {
        if (toId) {
          // slotId+selectedWorkType+status 복합 인덱스 사용 (firestore.indexes.json A02/S42 인덱스)
          const c = await srvCancelPendingForExpiredTypes(
            db.collection("applications").where("toId", "==", toId).where("slotId", "==", slotDoc.id),
            expiredTypes, now, "SLOT_WORK_DETAIL_EXPIRED",
            (d) => `${d.businessName ?? "사업장"} 슬롯 업무 상세가 마감되어 지원이 자동 취소되었습니다.`);
          if (c.changed > 0) console.log(`    → [L003] ${toId}/${slotDoc.id} PENDING ${c.changed}건 → AUTO_CANCELED`);
          if (c.failed > 0) {
            console.warn(`  ⚠️ [슬롯 WorkDetail 마감] ${toId}/${slotDoc.id} 자동 취소 ${c.failed}건 실패 — 슬롯을 열어 두고 다음 실행에서 다시 본다`);
            return;
          }
        }
        const r = await db.runTransaction(async (tx) => {
          const snap = await tx.get(slotDoc.ref);
          const cur = snap.exists ? snap.data() : undefined;
          if (!cur || cur.closedBy != null || !["open", "full"].includes(cur.status as string)) return null;
          const wds: any[] = cur.workDetails ?? [];
          const exp = wds.filter((wd: any) => srvWorkDetailExpiredAt(wd, now) && expiredTypes.includes(wd.workType));
          if (exp.length === 0) return null;
          const types = new Set(exp.map((wd: any) => wd.workType as string));
          const upd = wds.map((wd: any) =>
            types.has(wd.workType) ? {...wd, closedAt: now, closedReason: "TIME_EXPIRED"} : wd);
          const all = upd.every((wd: any) => wd.isEmergencyOpen === true || wd.closedAt != null);
          // [판정292 J2 · 판정293] 실제로 닫은 업무가 있을 때만 슬롯 편집 버전 +1(fresh · 같은 거래) — 공고 totalRequired 증감은 편집이 아니다.
          const slotUpdate: Record<string, any> = {workDetails: upd,
            editRevision: ((cur.editRevision as number | undefined) ?? 0) + 1};
          if (all) {
            slotUpdate.status = "closed";
            slotUpdate.closedAt = now;
            slotUpdate.closedReason = "TIME_EXPIRED";
          }
          tx.update(slotDoc.ref, slotUpdate);
          const delta = exp.reduce((acc: number, wd: any) => acc + (Number(wd.requiredCount) || 0), 0);
          if (delta > 0 && toId && toExists.get(toId) !== false) {
            tx.update(db.collection("tos").doc(toId), {
              totalRequired: admin.firestore.FieldValue.increment(-delta),
            });
          }
          return {exp, all};
        });
        if (!r) return;
        totalClosedDetails += r.exp.length;
        if (r.all) totalClosedSlots++;
        if (toId) {
          affectedTOIds.add(toId);
          r.exp.forEach((wd: any) => console.log(`    → ${toId}/${slotDoc.id}/${wd.workType} 마감`));
        }
      } catch (err) {
        console.error(`⚠️ [슬롯 WorkDetail 마감] 슬롯 ${slotDoc.id} 처리 실패 — 나머지 계속:`, err);
      }
    })
  );

  console.log(
    `  ✅ [슬롯 WorkDetail 마감] 업무상세 ${totalClosedDetails}개, ` +
      `슬롯 ${totalClosedSlots}개 마감 완료`
  );

  // [PERF-2026-07-16] TO status 동기화 — 병렬 처리
  await Promise.allSettled(
    [...affectedTOIds].map(async (toId) => {
      try {
        await syncTOStatusFromSlots(db, toId, now);
      } catch (err) {
        console.error(`[슬롯 WorkDetail 마감] TO ${toId} status 동기화 실패 — 나머지 계속:`, err);
      }
    })
  );
}

/**
 * flex TO의 status를 하위 슬롯 상태 기반으로 동기화
 * 열린 슬롯이 하나라도 있으면 ACTIVE, 모두 닫혔으면 CLOSED.
 *
 * @param {Firestore} firestore
 * @param {string} toId
 * @param {Timestamp} now
 */
async function syncTOStatusFromSlots(
  firestore: Firestore,
  toId: string,
  now: Timestamp
): Promise<void> {
  try {
    // [PERF] toDoc + slotsSnap 병렬 조회
    const [toDoc, slotsSnap] = await Promise.all([
      firestore.collection("tos").doc(toId).get(),
      firestore.collection("tos").doc(toId).collection("slots").get(),
    ]);
    if (!toDoc.exists) return;
    const toData = toDoc.data()!;
    // closedBy 있음 = 관리자 직접마감 → cascade 평가 대상 아님 (Flutter 불변식과 일치)
    if (toData.closedBy != null) return;

    if (slotsSnap.empty) return;

    // Flutter _maybeCascadeCloseExpiredTO와 동일 조건: open + full 모두 활성으로 판단
    const hasOpenSlot = slotsSnap.docs.some((doc) => {
      const d = doc.data();
      return !d.isManualClosed && (d.status === "open" || d.status === "full");
    });

    const currentStatus = toData.status as string;
    const newStatus = hasOpenSlot ? "ACTIVE" : "CLOSED";
    // [N5S · D296-PUB-01] 미공개(DRAFT·SCHEDULED)는 사람이 정한 상태다 — 열린 슬롯이 남았다고 ACTIVE 로 올리지 않는다
    //   (예전: 비공개 공고가 활성 한도를 차지하고, 예약 공고는 예약 공개 대상(status SCHEDULED)에서 빠졌다). 전부 만료면 CLOSED 는 기존대로.
    if (newStatus === "ACTIVE" && (currentStatus === "DRAFT" || currentStatus === "SCHEDULED")) return;

    if (currentStatus !== newStatus) {
      const updateData: Record<string, any> = {
        status: newStatus,
        statusUpdatedAt: now,
      };
      if (newStatus === "CLOSED") {
        updateData.closedAt = now;
        updateData.closedReason = "ALL_SLOTS_EXPIRED";
      }
      await firestore.collection("tos").doc(toId).update(updateData);
      console.log(`    ✓ TO ${toId} status: ${currentStatus} → ${newStatus}`);

      const groupId = toData.groupId as string | undefined;
      if (groupId) {
        await syncGroupMasterStatus(firestore, groupId);
      }
    }
  } catch (error) {
    console.error(`❌ 슬롯 기반 TO status 동기화 실패 (${toId}):`, error);
  }
}

// ═══════════════════════════════════════════════════════════
// 📦 TO 마감 처리
// ═══════════════════════════════════════════════════════════

/**
 * 3️⃣ TO 시간 마감 처리
 * @param {Timestamp} now - 현재 시간
 */
// [POSTING-EXPIRY-CALL 2026-10-27] 공고 마감 두 종류는 대상이 다르다 — 신청 마감(ACTIVE·applicationDeadline 지남)과
//   장기 공고 게시 만료(contract·ACTIVE·postingExpiryDate 지남). 예전에는 한 함수였고, 신청 마감 대상이 0 이면 앞에서
//   return 해 게시 만료 구간이 그 시간에 아예 돌지 않았다(LOCAL 재현). 두 부분을 순서 그대로 따로 돌린다.
//   신청 마감 쪽이 실패해도 게시 만료는 돌리고, 그 실패는 그대로 위로 올린다 — 핸들러가 '[TO 마감] 실패' 로 센다.
async function processTOExpiry(now: Timestamp): Promise<void> {
  let deadlineError: unknown = null;
  try {
    await srvTOApplicationDeadlineExpiry(now);
  } catch (e) {
    deadlineError = e;
    console.error("❌ [TO 마감] 신청 마감 처리 실패 — 장기 게시 만료는 계속:", e);
  }
  await srvContractPostingExpiry(now);
  if (deadlineError) throw deadlineError;
}

// 신청 마감(ACTIVE·applicationDeadline 지남) — 본문은 예전 processTOExpiry 앞부분 그대로
async function srvTOApplicationDeadlineExpiry(now: Timestamp): Promise<void> {
  console.log("  🔒 [TO 마감] 처리 중...");

  const snapshot = await db
    .collection("tos")
    .where("status", "==", "ACTIVE")
    .where("applicationDeadline", "<=", now)
    .limit(500)
    .get();
  if (snapshot.size >= 500) {
    console.warn("  ⚠️ [TO 마감] 500건 limit 도달 — 다음 실행에서 잔여 처리");
  }

  if (snapshot.empty) {
    console.log("  ✅ [TO 마감] 처리할 TO 없음");
    return;
  }

  const tosToClose = snapshot.docs.filter((doc) => {
    const data = doc.data();
    // closedBy 있음 = 관리자 직접마감 → 자동만료 대상 아님
    return data.closedBy == null;
  });

  if (tosToClose.length === 0) {
    console.log("  ✅ [TO 마감] 새로 마감할 TO 없음");
    return;
  }

  console.log(`  📋 [TO 마감] 대상: ${tosToClose.length}개`);

  // [PERF] 슬롯 + PENDING 지원서 병렬 프리패치 — for 루프 안 N+1 제거
  type _SnapOrNull = FirebaseFirestore.QuerySnapshot | null;
  const _flexIds = tosToClose
    .filter((d) => d.data().type === "flex" || d.data().toType === "flex")
    .map((d) => d.id);

  const [_flexSlotsEntries, _pendingAppsEntries] = await Promise.all([
    Promise.all(_flexIds.map((id) =>
      db.collection("tos").doc(id).collection("slots")
        .where("status", "in", ["open", "full"]).get()
        .then((snap): [string, _SnapOrNull] => [id, snap])
        .catch((e) => { console.error(`[TO 마감] ${id} 슬롯 프리패치 실패:`, e); return [id, null] as [string, _SnapOrNull]; })
    )),
    Promise.all(tosToClose.map((doc) =>
      db.collection("applications")
        .where("toId", "==", doc.id)
        .where("status", "==", "PENDING").get()
        .then((snap): [string, _SnapOrNull] => [doc.id, snap])
        .catch((e) => { console.error(`[TO 마감] ${doc.id} PENDING 프리패치 실패:`, e); return [doc.id, null] as [string, _SnapOrNull]; })
    )),
  ]);
  const _flexSlotsMap = new Map<string, _SnapOrNull>(_flexSlotsEntries);
  const _pendingAppsMap = new Map<string, _SnapOrNull>(_pendingAppsEntries);

  const affectedGroupIds = new Set<string>();
  let closedTOCount = 0;

  for (const doc of tosToClose) {
    // [RETRY-OVERLAP 2026-10-27] ① [L002] 대기 지원 자동 취소(지원서별 거래 + 알림 문서)를 **먼저** 한다.
    //   예전에는 TO 마감 batch 를 끝에 커밋했고, 취소가 실패해도(프리패치 실패 포함) TO 는 닫혔다 —
    //   닫힌 TO 는 이 조회(ACTIVE)에 다시 걸리지 않으므로 그 지원서는 PENDING 으로 남았다.
    //   그래서 취소가 전부 성공한 TO 만 닫는다. 실패하면 ACTIVE 로 두고 다음 실행이 다시 한다.
    // [CF-TRY-06 수정] try-catch — 단일 TO 처리 실패 시 나머지 TO 계속 처리
    try {
      const pendingApps = _pendingAppsMap.get(doc.id) ?? null;
      if (pendingApps === null) {
        console.warn(`  ⚠️ [TO 마감] ${doc.id} 대기 지원 조회 실패 — 이번 실행에서는 닫지 않는다`);
        continue;
      }
      if (!pendingApps.empty) {
        const c = await srvExpiryCancelPending(pendingApps.docs, now, "TO_EXPIRED",
          (d) => `${d.businessName ?? "사업장"} 공고가 마감되어 지원이 자동 취소되었습니다.`);
        if (c.changed > 0) console.log(`    → ${doc.id} PENDING ${c.changed}건 AUTO_CANCELED`);
        if (c.failed > 0) {
          console.warn(`  ⚠️ [TO 마감] ${doc.id} 자동 취소 ${c.failed}건 실패 — 이번 실행에서는 닫지 않는다`);
          continue;
        }
      }

      // ② TO 마감 — 거래 안에서 지금도 ACTIVE·마감 시각 지남·관리자 직접마감 아님일 때만
      const closed = await db.runTransaction(async (tx) => {
        const snap = await tx.get(doc.ref);
        const data = snap.exists ? snap.data() : undefined;
        if (!data || data.status !== "ACTIVE" || data.closedBy != null ||
          !(data.applicationDeadline instanceof Timestamp) ||
          data.applicationDeadline.toMillis() > now.toMillis()) return null;

        // workDetails embedded array — 부모 TO 마감 시 open 항목 일괄 닫기
        const workDetails: any[] = data.workDetails ?? [];
        const updateData: Record<string, any> = {
          status: "CLOSED",
          closedAt: now,
          closedReason: "TIME_EXPIRED",
          statusUpdatedAt: now,
          isPublished: false, // 쿼터 카운트(isPublished==true 기준)에서 제외 — 누락 버그 수정
          // [판정292 J2 · 판정293] 자동 마감은 공고를 바꾼다 — 편집 버전 +1(fresh · 같은 거래 · 위 조건 불충족이면 쓰기 0).
          editRevision: ((data.editRevision as number | undefined) ?? 0) + 1,
        };
        if (workDetails.length > 0) {
          const hasOpenItems = workDetails.some(
            (wd: any) => wd.isEmergencyOpen !== true && wd.closedAt == null
          );
          if (hasOpenItems) {
            updateData.workDetails = workDetails.map((wd: any) =>
              (wd.isEmergencyOpen === true || wd.closedAt != null) ?
                wd :
                {...wd, closedAt: now, closedReason: "PARENT_TO_CLOSED"}
            );
          }
        }
        tx.update(doc.ref, updateData);
        return data;
      });
      if (!closed) continue;
      closedTOCount++;
      console.log(`    → ${doc.id} TO 마감`);
      if (closed.groupId) {
        affectedGroupIds.add(closed.groupId as string);
      }

      // [CRITICAL-07 수정] flex TO: 슬롯 서브컬렉션도 함께 CLOSED 처리 (TO 가 실제로 닫혔을 때만)
      // processSlotWorkDetailExpiry는 applicationDeadline 기준으로 슬롯 workDetail을 닫지만,
      // TO 레벨 applicationDeadline이 슬롯 개별 마감보다 먼저 오면 슬롯이 open으로 남을 수 있음
      if (closed.type === "flex" || closed.toType === "flex") {
        const slotsSnap = _flexSlotsMap.get(doc.id) ?? null;
        if (slotsSnap && !slotsSnap.empty) {
          // [M-9 수정 2026-07-17] 단일 배치 → 499건 분할 처리
          //   슬롯 500개 이상 TO는 단일 배치가 Firestore 500건 제한 초과로 전체 실패했던 버그 수정
          const SLOT_BATCH_SIZE = 499;
          for (let bi = 0; bi < slotsSnap.docs.length; bi += SLOT_BATCH_SIZE) {
            const slotBatch = db.batch();
            for (const slotDoc of slotsSnap.docs.slice(bi, bi + SLOT_BATCH_SIZE)) {
              slotBatch.update(slotDoc.ref, {
                status: "closed",
                closedAt: now,
                closedReason: "PARENT_TO_EXPIRED",
              });
            }
            await slotBatch.commit();
          }
          console.log(`    → ${doc.id} flex 슬롯 ${slotsSnap.size}개 CLOSED`);
        }
      }
    } catch (err) {
      console.error(`[TO 마감] ${doc.id} 처리 실패 — 나머지 계속:`, err);
    }
  }

  console.log(`  ✅ [TO 마감] ${closedTOCount}/${tosToClose.length}개 완료!`);

  // 그룹 마스터 동기화 — 병렬 처리
  await Promise.all([...affectedGroupIds].map((gid) => syncGroupMasterStatus(db, gid)));
}

// 장기 공고 게시 만료(contract·ACTIVE·postingExpiryDate 지남) — 본문은 예전 processTOExpiry 뒷부분 그대로
async function srvContractPostingExpiry(now: Timestamp): Promise<void> {
  // ── 장기 TO 게시기간 만료 처리 ─────────────────────────────
  // applicationDeadline이 아닌 postingExpiryDate 기준으로 CLOSED 처리
  console.log("  🔒 [장기 TO 게시만료] 처리 중...");
  const contractExpirySnap = await db
    .collection("tos")
    .where("type", "==", "contract")
    .where("status", "==", "ACTIVE")
    .where("postingExpiryDate", "<=", now)
    .limit(200)
    .get();

  if (!contractExpirySnap.empty) {
    // [RETRY-OVERLAP 2026-10-27] TO별 거래 — 지금도 ACTIVE·게시 만료일 지남일 때만 CLOSED 로 바꾸고,
    //   그 전이와 관리자 알림 문서를 같은 거래에 쓴다. 알림 id 는 TO + 게시 만료일(새 게시 기간은 새 사건).
    const contractGroupIds = new Set<string>();
    let closedCount = 0;
    const closeResults = await Promise.allSettled(contractExpirySnap.docs.map((doc) => db.runTransaction(async (tx) => {
      const snap = await tx.get(doc.ref);
      const d = snap.exists ? snap.data() : undefined;
      if (!d || d.status !== "ACTIVE" || d.type !== "contract" ||
        !(d.postingExpiryDate instanceof Timestamp) ||
        d.postingExpiryDate.toMillis() > now.toMillis()) return null;
      // 관리자에게 만료 알림 — 다시 모집하기 안내
      const creator = d.businessId && typeof d.creatorUID === "string" ? d.creatorUID : "";
      const suppressed = creator ? await srvDeletionBarrierExistsInTx(tx, creator) : true;
      tx.update(doc.ref, {
        status: "CLOSED",
        closedAt: now,
        closedReason: "POSTING_EXPIRED",
        statusUpdatedAt: now,
        isPublished: false,
        // [DECOMMISSIONED] _canExtend 필드 제거 — 연장 기능 종료
      });
      if (!suppressed) {
        srvPersistNotificationInTx(tx, creator,
          srvSchedulerEventNotificationId("to_posting_expired", doc.id, String(d.postingExpiryDate.toMillis())), {
            userId: creator,
            type: "toPostingExpired",
            title: "공고 게시 만료",
            body: `'${d.title ?? "공고"}' 게시기간이 만료되었습니다. 다시 모집하려면 [다시 모집하기]를 사용하세요.`,
            data: {
              toId: doc.id,
              businessId: d.businessId,
              screen: "toDetail",
            },
            isRead: false,
            createdAt: now,
          });
      }
      return d;
    })));
    closeResults.forEach((r, i) => {
      if (r.status === "fulfilled" && r.value) {
        closedCount++;
        console.log(`    → ${contractExpirySnap.docs[i].id} 장기 TO 게시만료 CLOSED`);
        if (r.value.groupId) contractGroupIds.add(r.value.groupId as string);
      } else if (r.status === "rejected") {
        console.error(`[장기 TO 게시만료] ${contractExpirySnap.docs[i].id} 거래 실패 — 다음 실행에서 다시 본다:`, r.reason);
      }
    });
    await Promise.all([...contractGroupIds].map((gid) => syncGroupMasterStatus(db, gid)));
    console.log(`  ✅ [장기 TO 게시만료] ${closedCount}개 CLOSED 완료`);
  } else {
    console.log("  ✅ [장기 TO 게시만료] 처리할 TO 없음");
  }
}


// ═══════════════════════════════════════════════════════════
// 🔧 동기화 헬퍼 함수들
// ═══════════════════════════════════════════════════════════

/**
 * WorkDetail 상태 기반으로 TO status 동기화
 * @param {Firestore} firestore - Firestore 인스턴스
 * @param {string} toId - TO 문서 ID
 */
async function syncTOStatusFromWorkDetails(
  firestore: Firestore,
  toId: string
): Promise<void> {
  try {
    // workDetails는 TO 문서에 embedded array로 저장 (서브컬렉션 제거됨)
    const toDoc = await firestore.collection("tos").doc(toId).get();
    if (!toDoc.exists) return;

    const toData = toDoc.data();
    if (!toData) return;

    // closedBy 있음 = 관리자 직접마감 → cascade 평가 대상 아님 (Flutter 불변식과 일치)
    if (toData.closedBy != null) return;

    const workDetails: any[] = toData.workDetails ?? [];
    if (workDetails.length === 0) return;

    const hasOpenWorkDetail = workDetails.some((wd: any) => {
      if (wd.isEmergencyOpen === true) return true;
      return wd.closedAt == null;
    });

    const currentStatus = toData.status;
    const newStatus = hasOpenWorkDetail ? "ACTIVE" : "CLOSED";

    if (currentStatus !== newStatus) {
      await firestore.collection("tos").doc(toId).update({
        status: newStatus,
        statusUpdatedAt: Timestamp.now(),
        ...(newStatus === "CLOSED" && {
          closedAt: Timestamp.now(),
          closedReason: "ALL_WORKDETAILS_CLOSED",
        }),
      });
      console.log(
        `    ✓ TO ${toId} status: ${currentStatus} → ${newStatus}`
      );
    }
  } catch (error) {
    console.error(`❌ TO status 동기화 실패 (${toId}):`, error);
  }
}

// ── processExpiredTOInvitations ───────────────────────────────────────────────
// masterScheduler 시간별 작업: inviteExpiresAt <= now 인 INVITED 지원서 → EXPIRED
async function processExpiredTOInvitations(now: admin.firestore.Timestamp): Promise<void> {
  const snap = await db.collection("applications")
    .where("status", "==", "INVITED")
    .where("inviteExpiresAt", "<=", now)
    .limit(200)
    .get();
  if (snap.empty) { console.log("✅ [초대 만료] 처리할 항목 없음"); return; }

  // [Phase 8.1E.2B/C] batch → per-transaction: read-before-write 순서 + canonical invariant
  let success = 0; let skipped = 0; let errors = 0;
  const expiredAt = admin.firestore.Timestamp.now();

  for (const doc of snap.docs) {
    try {
      // [R7-P4.4E.11C.0C.0b.1 §11] 전이와 counter 계약은 공용 helper 가
      //   갖는다 — 계정삭제 cleanup 이 같은 식을 쓴다.
      const outcome = await db.runTransaction((tx) =>
        srvTerminateWaitingApplicationInTx(tx, doc.ref, {
          expectStatus: "INVITED",
          status: "EXPIRED",
          action: "AUTO_EXPIRE",
          at: expiredAt,
          fields: {expiredAt},
        }));
      if (outcome === "skipped") skipped++;
      else success++;
    } catch (err) {
      errors++;
      console.error(`[초대 만료] 처리 실패 (appId=${doc.id}):`, err);
    }
  }

  console.log(`✅ [초대 만료] 완료: 대상=${snap.size}, 성공=${success}, skip=${skipped}, 오류=${errors}`);
}

/** masterScheduler 매시 — 표식(=약속한 정리)만 재개한다. 공고 ACTIVE·applicationDeadline 과 무관하게 표식 컬렉션에서 찾는다. */
//   [판정296 C296-CLOSE-R3] 표식은 nextAttemptAt 오름차순으로 100개씩 본다. 실패한 표식은 nextAttemptAt 을 그 시각으로 밀어
//   맨 뒤로 간다 → 앞 100개가 계속 실패해도 다음 매시에 101번째부터 차례가 온다(예전: limit(100) 고정 · 문서 id 순 — 굶을 수 있었다).
//   모든 표식 writer(CloseSlots 닫기 커밋 · cleanupOnly 등록 · 실패 기록)는 nextAttemptAt 을 쓴다.
const SRV_CLOSE_CLEANUP_CRON_LIMIT = 100;
async function processCloseSlotCleanupMarkers(now: Timestamp): Promise<void> {
  void now;
  const snap = await db.collection(SRV_CLOSE_CLEANUP_COL)
    .orderBy("nextAttemptAt", "asc").limit(SRV_CLOSE_CLEANUP_CRON_LIMIT).get();
  if (snap.empty) return;
  const byTo = new Map<string, {businessId: string; tokens: Map<string, string>}>();
  for (const d of snap.docs) {
    const toId = d.get("toId") as string | undefined;
    const slotId = d.get("slotId") as string | undefined;
    const bid = d.get("businessId") as string | undefined;
    const token = d.get("token") as string | undefined;
    if (!toId || !slotId || !bid || !token) { await d.ref.delete().catch(() => {}); continue; }
    const g = byTo.get(toId) ?? {businessId: bid, tokens: new Map<string, string>()};
    g.tokens.set(slotId, token);
    byTo.set(toId, g);
  }
  let resumed = 0;
  for (const [toId, g] of byTo) {
    const toSnap = await db.collection("tos").doc(toId).get();
    if (!toSnap.exists || toSnap.get("businessId") !== g.businessId) {
      // 공고가 없거나 사업장이 다르면 이 사건은 끝났다 — 표식만 지운다.
      for (const [slotId, token] of g.tokens) await srvCloseCleanupClear(toId, slotId, token).catch(() => {});
      continue;
    }
    const done = {applicationsRejected: 0};
    const r = await srvCloseSlotsCleanupFlow(null, g.businessId, toId, g.tokens, done);
    resumed += done.applicationsRejected;
    console.log(`[closeCleanup] 재개 ${toId}: ${JSON.stringify(r.outcomes.map((o) => [o.slotId, o.state, o.applied]))}` +
      (r.toStatusFailed ? " 공고상태실패" : ""));
  }
  if (resumed > 0) console.log(`[closeCleanup] 매시 재개 거절 ${resumed}건`);
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  processScheduledPublish,
  processWorkDetailExpiry,
  processSlotWorkDetailExpiry,
  processTOExpiry,
  processExpiredTOInvitations,
  processCloseSlotCleanupMarkers,
};
