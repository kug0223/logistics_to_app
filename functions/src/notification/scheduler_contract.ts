// notification/scheduler_contract.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {resignClassifyPending, resignSameRequest} from "../resign_agg";
import {SRV_TERMINATION_DERIVED_RESET, terminationAutoApproveCheck} from "../termination_agg";
import {srvDeletionBarrierExistsInTx} from "../common/callable";
import {srvContractLinkedAppIds} from "../common/contract";
import {db} from "../common/firebase";
import {srvPersistNotificationInTx, srvPersistNotificationWithId} from "../common/notify";
import {CONFIRMED_STATUSES, ENDED_APPLICATION_STATUSES} from "../common/statuses";
import {srvKstDateKey, srvKstDateNum, kstDayKey, kstDayStartMs, kstWall} from "../common/kst";
import {RENEWAL_PROPOSAL_PENDING, srvRenewalProposalEffectiveStatus} from "../contract/renewal";
import {shortenedPreConsentExpiry, srvExitDecisionLogInTx} from "../contract/termination";
import {srvSchedulerEventNotificationId} from "./shared";

/**
 * [판정296 정책 P7] 하루 sweep — 미서명 계약(pending_employer · pending_worker) 중 **연결 지원서가 모두 명확히 비활성**
 *   (CANCELED · AUTO_CANCELED · REJECTED)인 것만 voided(voidReason APPLICATION_INACTIVE · voidedBy system).
 *   · 날짜(계약 기간·근무일)로 만료시키지 않는다 · 완료 계약은 대상 아님 · 연결 0 · 지원서 없음 · 다른 상태 = 모름 → 보류.
 *   · 계약 거래마다 계약·지원서를 다시 읽는다(fresh) — 그 사이 서명·재활성화되면 쓰기 0.
 *   · bounded 재개: 문서 id 순 커서(sweep_cursors/pendingContractInactive)로 한 번에 최대 300건 · 끝에 닿으면 처음부터.
 */
async function processPendingContractInactiveSweep(now: Timestamp): Promise<{voided: number; held: number; scanned: number}> {
  void now;
  const curRef = db.collection("sweep_cursors").doc("pendingContractInactive");
  const cur = await curRef.get();
  const lastId = typeof cur.get("lastId") === "string" ? cur.get("lastId") as string : "";
  let q: FirebaseFirestore.Query = db.collection("employment_contracts")
    .where("status", "in", ["pending_employer", "pending_worker"])
    .orderBy(admin.firestore.FieldPath.documentId());
  if (lastId) q = q.where(admin.firestore.FieldPath.documentId(), ">", lastId);
  const snap = await q.limit(300).get();
  let voided = 0; let held = 0;
  for (const d of snap.docs) {
    try {
      const linked = [...srvContractLinkedAppIds(d.data())];
      if (linked.length === 0) { held++; continue; }
      const r = await db.runTransaction(async (tx) => {
        const c = await tx.get(d.ref);
        if (!c.exists || !["pending_employer", "pending_worker"].includes((c.get("status") as string | undefined) ?? "")) return "skip";
        const ids = [...srvContractLinkedAppIds(c.data()!)];
        if (ids.length === 0) return "held";
        const apps = await tx.getAll(...ids.map((x) => db.collection("applications").doc(x)));
        if (apps.some((a) => !a.exists)) return "held";
        if (!apps.every((a) => ENDED_APPLICATION_STATUSES.includes((a.get("status") as string | undefined) ?? ""))) return "skip";
        tx.update(d.ref, {
          status: "voided", voidedBy: "system", voidReason: "APPLICATION_INACTIVE",
          contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
        return "voided";
      });
      if (r === "voided") voided++;
      else if (r === "held") held++;
    } catch (e) {
      held++;
      console.error(`[pendingContractSweep] ${d.id} 실패(다음 차례 재시도):`, e);
    }
  }
  const next = snap.docs.length < 300 ? "" : snap.docs[snap.docs.length - 1].id;
  await curRef.set({lastId: next, updatedAt: admin.firestore.FieldValue.serverTimestamp()});
  if (voided > 0 || held > 0) console.log(`[pendingContractSweep] 무효 ${voided} · 보류 ${held} · 본 ${snap.docs.length}`);
  return {voided, held, scanned: snap.docs.length};
}

// ═══════════════════════════════════════════════════════════

// ─── [DEFERRED-EXIT] D+1 종료(퇴사·해지) 효력 전환 ─────────
// 승인된 퇴사 신청(resignStatus=APPROVED|AUTO_APPROVED, status=CONFIRMED|CONTRACT_PENDING)을
// actualResignDate(D) 경과 후 실제 CANCELED로 전환.
// 매일 자정 processContractRenewalChecks와 병렬 실행.
// ──────────────────────────────────────────────────────────
async function processExitEffectiveTransition(now: Timestamp): Promise<void> {
  const nowDate = now.toDate();
  const pendingContractStatuses = ["pending_employer", "pending_worker"];
  const nowDateNum = srvKstDateNum(nowDate);

  // [EXIT-KST-BOUNDARY] 종료는 **KST 달력 하루** 단위로 성립한다.
  //
  //   예전 조건은 `actualResignDate < now` 였다. actualResignDate 가 그날
  //   한낮의 시각으로 들어오면 같은 D 의 저녁에 이미 종료로 잡혔다 —
  //   D 는 마지막 **근무 가능일**인데 D 당일에 관계가 끝나 버린다.
  //
  //   오늘 KST 자정을 경계로 쓰면 의미가 정확히 맞는다:
  //     D < 오늘 자정  ⟺  D 는 어제 이전  ⟺  오늘 > D
  //   쿼리 경계이므로 기존 인덱스를 그대로 쓴다.
  const todayKstMidnight = Timestamp.fromMillis(kstDayStartMs(nowDate.getTime()));

  // [STARVATION-SAFE] exitField×status 복합 인덱스 활용 (in-memory 필터 없음)
  //   퇴사와 해지는 같은 종료 사건이다 — 같은 전환을 쓴다.
  const exitQuery = (field: string, statusValue: string, appStatus: string) =>
    db.collection("applications")
      .where(field, "==", statusValue)
      .where("status", "==", appStatus)
      .where("actualResignDate", "<", todayKstMidnight)
      .limit(100).get();

  const snaps = await Promise.all([
    exitQuery("resignStatus", "APPROVED", "CONFIRMED"),
    exitQuery("resignStatus", "APPROVED", "CONTRACT_PENDING"),
    exitQuery("resignStatus", "AUTO_APPROVED", "CONFIRMED"),
    exitQuery("resignStatus", "AUTO_APPROVED", "CONTRACT_PENDING"),
    exitQuery("terminationStatus", "APPROVED", "CONFIRMED"),
    exitQuery("terminationStatus", "APPROVED", "CONTRACT_PENDING"),
    exitQuery("terminationStatus", "AUTO_APPROVED", "CONFIRMED"),
    exitQuery("terminationStatus", "AUTO_APPROVED", "CONTRACT_PENDING"),
  ]);

  const seen = new Set<string>();
  const allDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
  for (const snap of snaps) {
    for (const doc of snap.docs) {
      if (!seen.has(doc.id)) { seen.add(doc.id); allDocs.push(doc); }
    }
  }

  // 승인 경로만 다르고 전환 자체는 같다 — 문구/사유만 분기한다.
  const exitKindOf = (d: FirebaseFirestore.DocumentData): "RESIGNATION" | "TERMINATION" => {
    const approved = ["APPROVED", "AUTO_APPROVED"];
    return approved.includes(d.resignStatus as string) ?
      "RESIGNATION" : "TERMINATION";
  };

  if (allDocs.length === 0) {
    console.log("  ✅ [종료 효력 전환] 처리 대상 없음");
  } else {
    console.log(`  🔄 [종료 효력 전환] 처리 대상: ${allDocs.length}건`);

    const results = await Promise.allSettled(allDocs.map(async (doc) => {
      try {
        const app = doc.data();
        const exitKind = exitKindOf(app);
        const actualResignDate = (app.actualResignDate as Timestamp | undefined)?.toDate();
        // [EXIT-KST-BOUNDARY] D 당일은 아직 종료가 아니다 — 오늘 > D 일 때만.
        if (!actualResignDate ||
            nowDateNum <= srvKstDateNum(actualResignDate)) return;

        // 계약서 사전 조회 (TX 외부 — TX 내에서 voiding에만 사용)
        const contractQ = await db.collection("employment_contracts")
          .where("applicationId", "==", doc.id)
          .where("businessId", "==", app.businessId)
          .limit(5).get();
        const contractsToVoid = contractQ.docs.filter(
          (d) => pendingContractStatuses.includes(d.data().status as string)
        );

        // ── 원자적 TX: status=CANCELED + canonical capacity decrement + 계약서 voiding ──
        // [ATOMIC-CAPACITY] status=CANCELED와 canonical capacity decrement를 동일 TX에서 처리
        // reads-before-writes 순서: Application → TO → Slot → (writes)
        await db.runTransaction(async (tx) => {
          // ── 1. 모든 read ─────────────────────────────────────────────────────
          const freshSnap = await tx.get(doc.ref);
          const freshApp = freshSnap.data();
          if (!freshApp) return;
          const freshStatus = freshApp.status as string | undefined;
          // 멱등성 + 상태 guard: CONFIRMED/CONTRACT_PENDING 아니거나 이미 decrement 완료 시 skip
          if (freshStatus !== "CONFIRMED" && freshStatus !== "CONTRACT_PENDING") return;
          if (freshApp.confirmedDecrementedAt) return;
          const freshActualResignDate = (freshApp.actualResignDate as Timestamp | undefined)?.toDate();
          // [EXIT-KST-BOUNDARY] 트랜잭션 안에서도 같은 KST 달력 기준으로 본다.
          if (!freshActualResignDate ||
              nowDateNum <= srvKstDateNum(freshActualResignDate)) return;
          // 승인된 종료만 전환한다 — fresh 상태로 다시 확인한다.
          const freshApproved = ["APPROVED", "AUTO_APPROVED"];
          if (!freshApproved.includes(freshApp.resignStatus as string) &&
              !freshApproved.includes(freshApp.terminationStatus as string)) return;

          const toId = app.toId as string | undefined;
          const slotId = app.slotId as string | undefined;
          const wdId = app.wdId as string | undefined;
          const selectedWorkType = app.selectedWorkType as string | undefined;

          let toSnap: FirebaseFirestore.DocumentSnapshot | undefined;
          let slotSnap: FirebaseFirestore.DocumentSnapshot | undefined;
          let isNewSchemaSlot = false;
          if (toId) {
            const toRef = db.collection("tos").doc(toId);
            toSnap = await tx.get(toRef);
            if (slotId) {
              slotSnap = await tx.get(toRef.collection("slots").doc(slotId));
              const decWds =
                (slotSnap.data()?.workDetails as Record<string, unknown>[] | undefined) ?? [];
              isNewSchemaSlot = decWds.some(
                (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0
              );
            }
          }

          // [CONTRACT-FRESH-READ] candidate contract TX 내부 fresh read
          // pre-query는 candidate ref 확보용만 — fresh status가 pending인 경우에만 void
          // completed는 법적 증거 보존 대상 → race로 completed 전환된 경우 절대 skip
          const contractFreshSnaps = await Promise.all(
            contractsToVoid.map((c) => tx.get(c.ref))
          );

          // ── 2. 모든 write ────────────────────────────────────────────────────
          // [CAUSALITY] Application CANCELED + confirmedDecrementedAt (idempotency marker)
          // [STARVATION-SAFE] resignAttendanceNormalizedAt=null → attendance 재시도 쿼리 대상
          tx.update(doc.ref, {
            status: "CANCELED",
            canceledAt: now,
            cancelReason: `${exitKind}_EFFECTIVE`,
            resignAttendanceNormalizedAt: null,
            confirmedDecrementedAt: admin.firestore.FieldValue.serverTimestamp(),
          });

          // [CONTRACT_VOID_AT_EFFECTIVE_D1] fresh status = pending_* 인 경우에만 void
          // Scenario B: pre-query 후 completed 전환 → TX fresh read에서 skip → completed 불변
          const voidablePendingStatuses = ["pending_employer", "pending_worker"];
          for (const freshContractSnap of contractFreshSnaps) {
            const freshContractStatus =
              freshContractSnap.data()?.status as string | undefined;
            if (
              freshContractSnap.exists &&
              freshContractStatus &&
              voidablePendingStatuses.includes(freshContractStatus)
            ) {
              tx.update(freshContractSnap.ref, {
                status: "voided",
                contractVoidedAt: now,
                voidReason: exitKind,
              });
            }
            // completed / voided / canceled / 기타 → skip (법적 증거 보존)
          }

          // [CANONICAL-CAPACITY] TO / slot / wdId canonical decrement (음수 방지 + new-schema guard)
          if (toId && toSnap) {
            const toRef = db.collection("tos").doc(toId);
            const currentTotalConfirmed = (toSnap.data()?.totalConfirmed as number) ?? 0;
            if (currentTotalConfirmed > 0) {
              const toUpdate: Record<string, admin.firestore.FieldValue> = {
                totalConfirmed: admin.firestore.FieldValue.increment(-1),
              };
              if (!slotId && selectedWorkType) {
                // non-slot: workTypeConfirmedCounts 서브카운터 음수 방지
                const currentWorkTypeCount =
                  ((toSnap.data()?.workTypeConfirmedCounts as Record<string, number> | undefined)
                    ?.[selectedWorkType] ?? 0);
                if (currentWorkTypeCount > 0) {
                  toUpdate[`workTypeConfirmedCounts.${selectedWorkType}`] =
                    admin.firestore.FieldValue.increment(-1);
                }
              }
              tx.update(toRef, toUpdate);

              if (slotId && slotSnap) {
                const slotRef = toRef.collection("slots").doc(slotId);
                const slotConfirmedCount = (slotSnap.data()?.confirmedCount as number) ?? 0;
                if (slotConfirmedCount > 0) {
                  if (isNewSchemaSlot && !wdId) {
                    // [Phase 8.1E.2D] new-schema slot + wdId 없음 → aggregate-only 금지
                    console.error(
                      `[퇴사 D+1] Phase8.1E.2D: new-schema slot wdId 없음 — slot 카운터 스킵 ` +
                      `(appId=${doc.id}). callableRecalculateTOStats로 교정 필요.`
                    );
                  } else {
                    const slotUpdate: Record<string, admin.firestore.FieldValue> = {
                      confirmedCount: admin.firestore.FieldValue.increment(-1),
                    };
                    if (wdId) {
                      // [wdId canonical] workDetailCounts.{wdId}.confirmedCount
                      const wdcEntry = (
                        slotSnap.data()?.workDetailCounts as
                          Record<string, {confirmedCount?: number}> | undefined
                      )?.[wdId];
                      if ((wdcEntry?.confirmedCount ?? 0) > 0) {
                        slotUpdate[`workDetailCounts.${wdId}.confirmedCount`] =
                          admin.firestore.FieldValue.increment(-1);
                      }
                    }
                    tx.update(slotRef, slotUpdate);
                  }
                }
              }
            }
          }
        });

        // post-TX side effects — TX commit 성공 후에만 실행 (순서: attendance → token revoke)
        // scheduled attendance → absent 처리 (actualResignDate=D 초과 날짜만, strict >)
        {
          let lastAtt: FirebaseFirestore.DocumentSnapshot | undefined;
          while (true) {
            let attQ: FirebaseFirestore.Query = db.collection("attendance")
              .where("applicationId", "==", doc.id)
              .where("status", "==", "scheduled")
              .limit(499);
            if (lastAtt) attQ = attQ.startAfter(lastAtt);
            const scheduledSnap = await attQ.get();
            if (scheduledSnap.empty) break;
            const attBatch = db.batch();
            let updated = 0;
            let lastDoc: FirebaseFirestore.DocumentSnapshot | undefined;
            for (const attDoc of scheduledSnap.docs) {
              lastDoc = attDoc;
              const workDate = (attDoc.data().workDate as Timestamp | undefined)?.toDate();
              // [STRICT-GT] actualResignDate(=D)는 마지막 근무일 — D+1 이후만
              // [EXIT-NOT-ABSENT · SERVER-MERGE-1] '결근'으로 바꾸지 않는다. 재판정 요청만 남기면 판정기(onAttendanceNoShowReconcile)가
              //   그 날을 근무 대상 아님으로 보관한다(DEV 10-22 CROSS-BUNDLE 정책 '결근 표시 금지' · 현재 DEV masterScheduler 00148).
              if (workDate && workDate > actualResignDate) {
                attBatch.update(attDoc.ref, {exitReconcileRequestedAt: now, updatedAt: now});
                updated++;
              }
            }
            if (updated > 0) await attBatch.commit();
            if (scheduledSnap.size < 499) break;
            lastAtt = lastDoc;
          }
        }

        // [EXIT-SESSION-SCOPE] 여기서 계정 세션을 끊지 않는다.
        //
        //   이 자리에는 revokeRefreshTokens(app.uid) 가 있었다. 그런데 종료되는
        //   것은 **한 사업장과의 근무 관계**이고, refresh token revoke 는
        //   ALfit **계정 전체**의 사건이다. 범위가 다르다.
        //
        //   A 사업장 계약이 끝났다고 B 사업장에서 여전히 근무 중인 사람의
        //   세션까지 끊으면, 아무 일도 없던 관계가 함께 로그아웃된다.
        //   사업장이 하나뿐인 사람에게도 보통의 퇴사·해지는 계정 정지가 아니다.
        //
        //   종료된 관계의 접근은 authorization 이 막는다 — Application.status
        //   = CANCELED, check-in 의 소유권·businessId·확정상태·actualResignDate
        //   게이트, worker-day resolver 의 AFTER_RESIGN, 승인 시 이미 수행되는
        //   SubAdmin 권한 회수. 로그아웃은 authorization rule 이 아니다.
        //
        //   계정 전역 무효화는 실제 계정 보안 사건에만 남는다 —
        //   블랙리스트 등록, 비밀번호 재설정, 본인 세션 무효화.

        // [STARVATION-SAFE] 출근기록 정리 완료 마커 — null→serverTimestamp 전환으로 재시도 쿼리에서 제외
        await doc.ref.update({
          resignAttendanceNormalizedAt: admin.firestore.FieldValue.serverTimestamp(),
        }).catch((e) => console.warn(`[종료 D+1] 마커 기록 실패 ${doc.id}: ${e}`));

        console.log(`  ✅ [종료 D+1/${exitKind}] ${doc.id} 처리 완료`);
      } catch (err) {
        console.error(`[종료 D+1] 문서 ${doc.id} 처리 실패: ${err}`);
        throw err;
      }
    }));

    const successCount = results.filter((r) => r.status === "fulfilled").length;
    console.log(`  ✅ [종료 효력 전환] ${successCount}/${allDocs.length}건 처리 완료`);
  }

  // [ATTENDANCE-RETRY] TX 성공 후 attendance 처리 실패한 문서 재처리
  // resignAttendanceNormalizedAt==null인 CANCELED+RESIGNATION_EFFECTIVE 대상
  const retrySnap = await db.collection("applications")
    .where("cancelReason", "in",
      ["RESIGNATION_EFFECTIVE", "TERMINATION_EFFECTIVE"])
    .where("status", "==", "CANCELED")
    .where("resignAttendanceNormalizedAt", "==", null)
    .limit(50).get();

  if (!retrySnap.empty) {
    console.log(`  🔄 [종료 D+1 재시도] attendance 미완료 ${retrySnap.size}건`);
    await Promise.allSettled(retrySnap.docs.map(async (doc) => {
      try {
        const app = doc.data();
        const actualResignDate = (app.actualResignDate as Timestamp | undefined)?.toDate();
        if (!actualResignDate) return;
        let lastAtt: FirebaseFirestore.DocumentSnapshot | undefined;
        while (true) {
          let attQ: FirebaseFirestore.Query = db.collection("attendance")
            .where("applicationId", "==", doc.id)
            .where("status", "==", "scheduled")
            .limit(499);
          if (lastAtt) attQ = attQ.startAfter(lastAtt);
          const scheduledSnap = await attQ.get();
          if (scheduledSnap.empty) break;
          const attBatch = db.batch();
          let updated = 0;
          let lastDoc: FirebaseFirestore.DocumentSnapshot | undefined;
          for (const attDoc of scheduledSnap.docs) {
            lastDoc = attDoc;
            const workDate = (attDoc.data().workDate as Timestamp | undefined)?.toDate();
            if (workDate && workDate > actualResignDate) {
              attBatch.update(attDoc.ref, {exitReconcileRequestedAt: now, updatedAt: now}); // [EXIT-NOT-ABSENT · SERVER-MERGE-1]
              updated++;
            }
          }
          if (updated > 0) await attBatch.commit();
          if (scheduledSnap.size < 499) break;
          lastAtt = lastDoc;
        }
        await doc.ref.update({
          resignAttendanceNormalizedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
        console.log(`  ✅ [종료 D+1 재시도] ${doc.id} attendance 정리 완료`);
      } catch (e) {
        console.error(`[종료 D+1 재시도] ${doc.id} 실패: ${e}`);
      }
    }));
  }
}
// [D3-RETRO-EXCLUDE] 제안 효력일(KST 일)이 요청 시각의 KST 일보다 이르면 소급 요청이다.
//   [.11 WORKTREE-PARITY] live 와 같은 판정.
function srvIsRetroResignRequest(a: FirebaseFirestore.DocumentData): boolean {
  const eff = a["resignRequestDate"];
  const req = a["resignRequestedAt"];
  if (!(eff instanceof Timestamp) || !(req instanceof Timestamp)) return false;
  return srvKstDateNum(eff.toDate()) < srvKstDateNum(req.toDate());
}

// [RETRY-OVERLAP 2026-10-27] 표식 + 관리자 알림 문서를 한 거래에 — 자정 퇴사 경고(D+1·D+2).
//   예전 순서(표식 확인 → 알림 → 표식, FCM-FIX)는 알림 유실은 막았지만 겹친 실행에서 둘 다 표식 전에 읽어 중복을 냈다.
//   지금은 같은 거래가 현재 상태·표식을 다시 읽고, 알림 문서와 표식을 함께 커밋한다 — 유실도 중복도 없다.
//   푸시는 기존 onNotificationCreated 가 문서 생성에서 보낸다(거래 안 네트워크 호출 없음).
async function srvClaimAndNotifyAdminsInTx(
  ref: FirebaseFirestore.DocumentReference,
  recipients: string[],
  isDue: (d: FirebaseFirestore.DocumentData) => boolean,
  markerUpdate: Record<string, unknown>,
  notifIdOf: (d: FirebaseFirestore.DocumentData) => string,
  payloadOf: (uid: string, d: FirebaseFirestore.DocumentData) => Record<string, unknown>
): Promise<boolean> {
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const d = snap.exists ? snap.data() : undefined;
    if (!d || !isDue(d)) return false;
    const blocked = await Promise.all(recipients.map((u) => srvDeletionBarrierExistsInTx(tx, u)));
    const id = notifIdOf(d);
    recipients.forEach((u, i) => {
      if (!blocked[i]) srvPersistNotificationInTx(tx, u, id, payloadOf(u, d));
    });
    tx.update(ref, markerUpdate);
    return true;
  });
}

// [RETRY-OVERLAP 2026-10-27] 표식이 **이번 요청(회차)** 에 대한 것인가 — 요청 시각 이후에 찍힌 표식만 유효하다.
//   퇴사 요청을 취소하고 다시 하면 새 요청 시각이 생기므로 다시 경고를 받는다(평생 표식 하나가 다음 요청을 막지 않는다).
function srvMarkedForRound(marker: unknown, roundAt: unknown): boolean {
  if (marker == null) return false;
  if (!(marker instanceof Timestamp) || !(roundAt instanceof Timestamp)) return true;
  return marker.toMillis() >= roundAt.toMillis();
}

// ═══════════════════════════════════════════════════════════
// 🔄 고정근무 계약 만료 D-15 알림 및 D-0 미결정 조정
//    (자동 연장은 Core V1 에서 지원하지 않는다 — [AUTO-RENEW-POLICY])
// ═══════════════════════════════════════════════════════════

/**
 * KST 달력일 'M/D'. 알림 문구는 근로자가 읽는 날짜로 말한다.
 * @param {Date} d 대상 시각
 * @return {string} M/D
 */
function srvKstMd(d: Date): string {
  const k = kstWall(d.getTime());
  return `${k.month}/${k.day}`;
}

/**
 * [WORKER-CONTRACT-EXPIRY-NOTICE] 계약 종료 **예정** — 근로자에게.
 *
 *   D-15 창은 관리자 알림과 같은 것을 쓴다. 다만 dedupe 는 따로 한다 —
 *   `renewalNotifiedAt` 은 "관리자에게 보냈다"는 뜻이고, 한 필드가 두
 *   수신자를 동시에 의미하게 만들면 한쪽이 조용히 누락된다.
 *
 *   보내기 직전 상태를 다시 본다. 이미 결정됐거나 퇴사·해지가 승인된
 *   관계에 "종료 예정"을 보내면 사실과 다르다.
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} docs D-15 후보
 * @param {Timestamp} now 실행 시각
 * @return {Promise<void>} 실패해도 계약 상태를 바꾸지 않는다
 */
async function srvNotifyWorkerContractExpiring(
  docs: FirebaseFirestore.QueryDocumentSnapshot[],
  now: Timestamp
): Promise<void> {
  let sent = 0;
  for (const doc of docs) {
    try {
      const app = doc.data();
      const uid = app.uid as string | undefined;
      const end = (app.actualResignDate ?? app.workEndDate) as
        Timestamp | undefined;
      if (!uid || !end) continue;
      // 장기 근무관계만. 단기 지원서에 보내지 않는다.
      if (!Array.isArray(app.workDays) || app.workDays.length === 0) continue;
      // 이미 결정된 관계에는 "종료 예정"이 아니다.
      if (app.renewalDecision) continue;
      const done = ["APPROVED", "AUTO_APPROVED"];
      if (done.includes(app.resignStatus as string)) continue;
      if (done.includes(app.terminationStatus as string)) continue;
      // 종료일이 바뀌어 더 이상 D-15 가 아니면 보내지 않는다.
      const endNum = srvKstDateNum(end.toDate());
      const targetNum = srvKstDateNum(
        new Date(now.toDate().getTime() + 15 * 24 * 60 * 60 * 1000));
      if (endNum !== targetNum) continue;

      const dayKey = srvKstDateKey(end.toDate());
      await srvPersistNotificationWithId(uid, `worker_contract_expiring_${doc.id}_${dayKey}`, {
        userId: uid,
        type: "workerContractExpiring",
        title: "계약 종료 예정",
        body: `${(app.businessName as string | undefined) ?? "사업장"} ` +
          `근로계약은 ${srvKstMd(end.toDate())}까지입니다. ` +
          "연장 여부가 결정되면 별도로 안내됩니다.",
        data: {
          applicationId: doc.id,
          businessId: app.businessId,
          expiryDate: new Date(end.toMillis()).toISOString(),
          screen: "mySchedule",
        },
        category: "personal",
        isRead: false,
        createdAt: now,
      });
      sent++;
    } catch (e) {
      // 이미 보냈다(ALREADY_EXISTS) — scheduler 재시도에서 정상이다.
      if ((e as {code?: number})?.code === 6) continue;
      console.error(
        `[worker 종료예정] ${doc.id} 실패 — 나머지 계속:`, e);
    }
  }
  console.log(`  ✅ [worker 종료예정] ${sent}건 발송`);
}

/**
 * [WORKER-CONTRACT-EXPIRY-NOTICE] 계약이 **끝났다** — 근로자에게.
 *
 *   D 는 마지막 근무 가능일이므로 D+1 에 말한다.
 *
 *   같은 D+1 이라도 관계의 상태가 다르다. 한 문장으로 뭉치면 거짓이
 *   된다:
 *
 *     · 연장을 수락해 **내일부터 이어지는** 사람에게 "종료되었습니다"
 *       만 보내면 새 약속을 부정하는 말이 된다      → 보내지 않는다
 *     · 나중 날짜로 연장한 사람에게는 공백이 실제 정보다 → 시작일을 함께
 *     · 아직 응답을 기다리는 제안이 있으면 그 사실을 함께
 *     · 관리자가 종료를 결정한 건은 이미 contractTerminating 이 간다
 *       → 중복해서 보내지 않는다
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} docs 어제 만료 후보
 * @param {Timestamp} now 실행 시각
 * @return {Promise<void>} 실패해도 계약 상태를 바꾸지 않는다
 */
async function srvNotifyWorkerContractEnded(
  docs: FirebaseFirestore.QueryDocumentSnapshot[],
  now: Timestamp
): Promise<void> {
  const nowDate = now.toDate();
  const candidates = docs.filter((d) => {
    const a = d.data();
    if (!a.uid) return false;
    if (!Array.isArray(a.workDays) || a.workDays.length === 0) return false;
    // 관리자 종료 결정은 contractTerminating 이 이미 알린다.
    if (a.renewalDecision === "TERMINATE") return false;
    const done = ["APPROVED", "AUTO_APPROVED"];
    // 퇴사·해지 효력일 경로는 이번 알림의 대상이 아니다(.5 범위).
    if (done.includes(a.resignStatus as string)) return false;
    if (done.includes(a.terminationStatus as string)) return false;
    return true;
  });
  if (candidates.length === 0) {
    console.log("  ✅ [worker 종료] 0건");
    return;
  }

  // 응답을 기다리는 제안이 있는지 — 저장 상태가 아니라 **지금 유효한**
  //   상태로 본다. 시작일이 지난 제안을 "확인 중"이라 말하면 안 된다.
  const waiting = await srvOldAppsWithActiveProposal(
    candidates.map((d) => d.id), nowDate);

  let sent = 0;
  for (const doc of candidates) {
    try {
      const app = doc.data();
      const uid = app.uid as string;
      const end = (app.actualResignDate ?? app.workEndDate) as Timestamp;
      const bizName = (app.businessName as string | undefined) ?? "사업장";
      const endMd = srvKstMd(end.toDate());

      let body: string;
      if (app.renewalDecision === "EXTEND") {
        // 연장이 성립했다. 새 계약이 언제 시작하는지가 핵심 정보다.
        const newId = app.renewedToApplicationId as string | undefined;
        if (!newId) continue;
        const newSnap = await db.collection("applications").doc(newId).get();
        if (!newSnap.exists) continue;
        const n = newSnap.data() ?? {};
        const newStart = (n.desiredStartDate ?? n.workDate) as
          Timestamp | undefined;
        if (!newStart) continue;
        const endNum = srvKstDateNum(end.toDate());
        const startNum = srvKstDateNum(newStart.toDate());
        // 하루도 끊기지 않고 이어지면 "종료되었습니다"는 오해다.
        //   새 약속은 이미 renewal/계약 알림이 전한다.
        if (startNum <= endNum + 1) continue;
        body = `${bizName}의 기존 계약기간이 ${endMd}자로 종료되었습니다. ` +
          `새 계약은 ${srvKstMd(newStart.toDate())}부터 시작됩니다.`;
      } else if (waiting.has(doc.id)) {
        // [R5-F] 알림은 그때 일어난 일의 기록이지 지금 상태가 아니다.
        //
        //   예전 문구는 "확인 중인 연장 제안은 별도로 처리할 수 있습니다"
        //   였다. 두 가지가 틀렸다. 하나는 보낼 때의 제안 상태를 얼려
        //   단정한 것이다 — 읽는 시점에는 이미 수락·거절·만료됐을 수 있다.
        //   다른 하나는 처리할 수 있다고 말하면서 이 알림에는 proposalId 가
        //   없고 목적지도 내 일정이라, 눌러도 제안으로 가지 못한다는 것이다.
        //
        //   그래서 단정하지 않고, 현재 상태를 다시 보게 한다. 제안이 살아
        //   있으면 홈의 연장 제안 카드가 제안 문서를 근거로 계속 떠 있다.
        body = `${bizName}의 기존 계약기간이 ${endMd}자로 종료되었습니다. ` +
          "연장 제안이 있는 경우 현재 상태는 앱에서 확인할 수 있습니다.";
      } else {
        body = `${bizName}의 기존 계약기간이 ${endMd}자로 종료되었습니다. ` +
          "새로운 근무 일정이 확정되면 다시 안내드립니다.";
      }

      await srvPersistNotificationWithId(uid, `worker_contract_ended_${doc.id}_${srvKstDateKey(end.toDate())}`, {
        userId: uid,
        type: "workerContractEnded",
        title: "계약 종료",
        body,
        data: {
          applicationId: doc.id,
          businessId: app.businessId,
          expiryDate: new Date(end.toMillis()).toISOString(),
          screen: "mySchedule",
        },
        category: "personal",
        isRead: false,
        createdAt: now,
      });
      sent++;
    } catch (e) {
      if ((e as {code?: number})?.code === 6) continue; // 이미 보냈다
      console.error(`[worker 종료] ${doc.id} 실패 — 나머지 계속:`, e);
    }
  }
  console.log(`  ✅ [worker 종료] ${sent}건 발송`);
}

/**
 * 매 자정 실행:
 *   - D-15: 만료 15일 전 관리자에게 연장/종료 선택 알림
 *   - D-0 (무응답): **연장하지 않는다.** 결정이 필요한 건수만 남긴다.
 *                   [AUTO-RENEW-POLICY] — 침묵은 합의가 아니다.
 *   - D-0 (TERMINATE 결정): 종료 완료 알림
 * @param {Timestamp} now - 현재 시간
 */
async function processContractRenewalChecks(now: Timestamp): Promise<void> {
  // workEndDate = 근무 끝 날의 KST 자정 시각. 날짜 경계는 모두 오늘 KST 자정(todayStartMs) 기준이다.
  const DAY_MS = 24 * 60 * 60 * 1000;
  const todayStartMs = kstDayStartMs(now);

  // D-15 기준일 (KST 하루 전체)
  const d15Start = Timestamp.fromMillis(todayStartMs + 15 * DAY_MS);
  const d15End = Timestamp.fromMillis(todayStartMs + 16 * DAY_MS - 1);

  // D-0 기준일 (어제 KST 만료 = 오늘 새벽 자정 처리)
  const d0Start = Timestamp.fromMillis(todayStartMs - DAY_MS);
  const d0End = Timestamp.fromMillis(todayStartMs);

  let d15Count = 0;
  let d0Count = 0;

  try {
    // ── D-15: 만료 15일 전 알림 ──────────────────────────────
    // [M-8 수정 2026-07-15] limit 없음 → limit(200) 추가 (D-0와 동일 패턴)
    const d15Snap = await db.collection("applications")
      .where("status", "in", CONFIRMED_STATUSES)
      .where("workEndDate", ">=", d15Start)
      .where("workEndDate", "<=", d15End)
      .limit(200)
      .get();
    if (d15Snap.size >= 200) {
      console.warn("  ⚠️ [D-15] 200건 limit 도달 — 잔여 건 다음 실행에서 처리");
    }

    // [특이사항] 루프 안에서 users/businesses를 개별 순차 조회하면 N×2 I/O → 타임아웃 위험.
    // 처리 대상을 먼저 필터링한 뒤 고유 uid/businessId를 병렬 pre-fetch로 해결한다.
    const d15Candidates = d15Snap.docs.filter((doc) => {
      const app = doc.data();
      return app.workDays?.length > 0 && !app.renewalDecision && !app.renewalNotifiedAt;
    });

    const uidsNeedingLookup = [...new Set(
      d15Candidates
        .filter((doc) => !doc.data().applicantName && doc.data().uid)
        .map((doc) => doc.data().uid as string),
    )];
    const d15BizIds = [...new Set(
      d15Candidates
        .filter((doc) => doc.data().businessId)
        .map((doc) => doc.data().businessId as string),
    )];

    // allSettled: users 또는 businesses 조회 일부 실패 시 나머지가 중단되지 않도록 개선
    const [usersResult, bizResult] = await Promise.allSettled([
      uidsNeedingLookup.length > 0
        ? Promise.all(uidsNeedingLookup.map((uid) => db.collection("users").doc(uid).get()))
        : Promise.resolve([]),
      d15BizIds.length > 0
        ? Promise.all(d15BizIds.map((id) => db.collection("businesses").doc(id).get()))
        : Promise.resolve([]),
    ]);
    const prefetchedUsers = usersResult.status === "fulfilled" ? usersResult.value : [];
    const prefetchedBiz = bizResult.status === "fulfilled" ? bizResult.value : [];

    const d15UserMap = new Map(prefetchedUsers.map((doc) => [doc.id, doc.data()]));
    const d15BizMap = new Map(prefetchedBiz.map((doc) => [doc.id, doc.data()]));

    // [PERF] D-15 트랜잭션 병렬화 — 각 doc이 독립된 문서 집합을 다루므로 Promise.allSettled 안전
    const d15Results = await Promise.allSettled(d15Candidates.map(async (doc) => {
      const app = doc.data();
      const expiryDate = (app.workEndDate as Timestamp).toDate();

      // 사용자 이름 (pre-fetched map 사용)
      let workerName: string = app.applicantName ?? "";
      if (!workerName && app.uid) {
        const userData = d15UserMap.get(app.uid as string);
        workerName = userData?.name ?? "근무자";
      }
      if (!workerName) workerName = "근무자";

      // 사업장 관리자 목록 (pre-fetched map 사용, ownerId fallback)
      const bizData = d15BizMap.get(app.businessId as string);
      // [BUSINESS-ARCHIVE] 운영을 종료한 사업장은 연장할 수 없다(새 약속 차단) — 연장 검토를
      //   권하는 알림을 보내지 않는다. 표시(renewalNotifiedAt)도 남기지 않는다(재활성화 시 다시 판정).
      if (bizData?.deactivatedAt != null) return;
      const adminIds: string[] = (() => {
        const ids = (bizData?.adminIds as string[] | undefined) ?? [];
        if (ids.length > 0) return ids;
        const fallback = bizData?.ownerId as string | undefined;
        return fallback ? [fallback] : [];
      })();

      // notifRef를 트랜잭션 외부에서 미리 생성 — 재시도 시 동일 ID 재사용으로 중복 알림 방지
      const notifRefs = adminIds.map((adminId) =>
        db.collection("users").doc(adminId).collection("notifications").doc()
      );

      // 트랜잭션으로 중복 발송 방지
      await db.runTransaction(async (tx) => {
        const snap = await tx.get(doc.ref);
        if (snap.data()?.renewalNotifiedAt) return; // 이미 발송됨

        // [R7-P4.4E.11C.0C.0a.5 §17·§24·§33·§59] 이 알림은 marker 갱신과
        //   **같은 transaction** 에 묶여 있다(중복 발송 방지). 그 결합을 풀지
        //   않고, 같은 transaction 에서 수신자 barrier 를 읽는다.
        //
        //   Firestore 는 한 transaction 에서 **모든 읽기가 모든 쓰기보다
        //   앞**이어야 한다. 그래서 recipient 별 barrier 를 루프 안에서 읽지
        //   않고 먼저 한 번에 읽는다 — 그러지 않으면 두 번째 수신자의 읽기가
        //   첫 번째 쓰기 뒤에 와서 transaction 이 깨진다.
        //
        //   [§59] 한 명이 탈퇴 중이라 생략되는 것은 오류가 아니다 —
        //   나머지 수신자는 그대로 받는다(all-or-nothing 금지).
        const adminBlocked = await Promise.all(
          adminIds.map((adminId) =>
            srvDeletionBarrierExistsInTx(tx, adminId)));

        // 관리자 전원에게 알림
        for (let i = 0; i < adminIds.length; i++) {
          const adminId = adminIds[i];
          const notifRef = notifRefs[i];
          if (adminBlocked[i]) continue;
          tx.set(notifRef, {
            userId: adminId,
            type: "contractExpiringReminder",
            title: "계약 만료 임박",
            body: `${workerName}님의 계약이 ` +
              `${srvKstMd(expiryDate)}에 ` +
              "만료됩니다. 연장 또는 종료를 선택해 주세요.",
            data: {
              applicationId: doc.id,
              businessId: app.businessId,
              expiryDate: expiryDate.toISOString(),
              screen: "contractRenewal",
            },
            isRead: false,
            createdAt: now,
          });
        }
        tx.update(doc.ref, {renewalNotifiedAt: now});
      });
    }));
    d15Count = d15Results.filter((r) => r.status === "fulfilled").length;
    d15Results.filter((r) => r.status === "rejected").forEach((r, i) => {
      console.error(`[D-15 알림] 문서 ${d15Candidates[i]?.id} 처리 실패:`, (r as PromiseRejectedResult).reason);
    });

    console.log(`  ✅ [D-15 알림] ${d15Count}건 발송`);

    // ── D-0: 미결정 만료 — 조정만 한다 ────────────────────────
    //
    // [AUTO-RENEW-POLICY]
    //   Core V1 does not infer renewal consent from inactivity.
    //   Renewal commitment is created only through the canonical
    //   manual/batch renewal writer and contract-signing flow.
    //   Scheduler may remind/reconcile, but must not create a
    //   CONFIRMED renewed Application without explicit commitment.
    //
    //   여기서는 무응답을 **1개월 자동 연장**으로 해석해 새 Application 을
    //   CONFIRMED 로 만들고 근로자에게 "자동 연장되었습니다" 를 보냈다.
    //
    //   그런데 수동 연장은 같은 사건을 이렇게 처리한다:
    //
    //       CONTRACT_PENDING → 사업주 서명 → 근로자 서명 → CONFIRMED
    //
    //   같은 "계약 연장"인데 한쪽만 근로자 합의 없이 확정됐다.
    //   확정은 약속이고, 아무도 결정하지 않았다는 사실은 합의가 아니다.
    //   미결정은 미결정이다 — TERMINATE 도 EXTEND 도 아니다.
    //
    //   그래서 이 자리는 이제 아무것도 쓰지 않는다. 관측만 남긴다.
    //   연장이 필요하면 관리자가 FixedWorker 에서 연장하고, 그 경로는
    //   만료 이후에도 열려 있다(행 액션 메뉴에는 날짜 창이 없다).
    //
    //   장래에 자동 연장을 지원하려면 사전 동의·조건 snapshot·사전 고지·
    //   opt-out 같은 canonical state 가 먼저 있어야 한다. 그것이 없는 동안
    //   침묵을 동의로 읽지 않는다.
    const d0Snap = await db.collection("applications")
      .where("status", "in", CONFIRMED_STATUSES)
      .where("workEndDate", ">=", d0Start)
      .where("workEndDate", "<", d0End)
      .limit(200)
      .get();
    if (d0Snap.size >= 200) {
      console.warn("  ⚠️ [D-0] 200건 limit 도달 — 잔여 건 다음 실행에서 처리");
    }
    for (const doc of d0Snap.docs) {
      const app = doc.data();
      if (!app.workDays || app.workDays.length === 0) continue;
      if (app.renewalDecision) continue; // 이미 결정됨
      d0Count++;
    }
    // 쓰지 않는다 — 결정이 필요한 건이 몇 건인지만 남긴다.
    console.log(
      `  ℹ️ [D-0 미결정] ${d0Count}건 — 자동 연장하지 않음 (AUTO-RENEW-POLICY)`);

    // ── D-0 종료 결정 완료 알림 ──────────────────────────────
    // renewalDecision='TERMINATE' + 어제 만료된 계약 → 근무자에게 종료 완료 알림
    // [특이사항] (status, renewalDecision, workEndDate) 복합 인덱스 필요 — firestore.indexes.json에 추가 완료.
    let terminateD0Count = 0;
    const d0TerminateSnap = await db.collection("applications")
      .where("status", "in", CONFIRMED_STATUSES)
      .where("renewalDecision", "==", "TERMINATE")
      .where("workEndDate", ">=", d0Start)
      .where("workEndDate", "<", d0End)
      .limit(200)
      .get();

    for (const doc of d0TerminateSnap.docs) {
      try { // [CF-TRY-02 수정] per-document 오류 격리 — 한 건 실패해도 나머지 계속 처리
      const app = doc.data();
      if (!app.workDays || app.workDays.length === 0) continue;
      // 이미 종료 알림 보낸 경우 스킵 (stale pre-check — 성능 최적화, TX 내 fresh check로 재확인)
      if (app.terminationCompletionNotifiedAt) continue;

      // [GAP-CONTRACT-TERMINATING-NOTIFICATION-IDEMPOTENCY-01 FIX]
      // notifRef TX 외부 사전 생성 — TX retry 시 동일 document ID 재사용 → set() 멱등
      // db.runTransaction 내 fresh read + marker 재확인 → concurrent invocation 중복 방지
      // D-15 contractExpiringReminder 패턴과 일관된 방식
      const notifRef = db
        .collection("users")
        .doc(app.uid as string)
        .collection("notifications")
        .doc();

      const txResult = await db.runTransaction(async (tx) => {
        const freshSnap = await tx.get(doc.ref);
        if (!freshSnap.exists) return "SKIP";
        const freshData = freshSnap.data()!;
        if (freshData.terminationCompletionNotifiedAt) return "ALREADY_NOTIFIED";

        // [0a.5 §17·§24·§56·§57] marker 결합 유지 + 같은 TX 에서 barrier.
        //   억제돼도 marker 는 세운다 — 발송 metadata 이고 domain truth 가 아니다.
        const blocked = await srvDeletionBarrierExistsInTx(tx, freshData.uid as string);
        if (blocked) {
          tx.update(doc.ref, {terminationCompletionNotifiedAt: now});
          return "SUPPRESSED";
        }

        tx.set(notifRef, {
          userId: freshData.uid,
          type: "contractTerminating",
          title: "계약 종료 완료",
          body: `${freshData.businessName} 계약이 종료되었습니다. 이용해 주셔서 감사합니다.`,
          data: {applicationId: doc.id, businessId: freshData.businessId, screen: "mySchedule"},
          isRead: false,
          createdAt: now,
        });
        tx.update(doc.ref, {terminationCompletionNotifiedAt: now});
        return "CREATED";
      });

      if (txResult === "CREATED") terminateD0Count++;
      } catch (err) {
        console.error(`[D-0 종료알림] 문서 ${doc.id} 처리 실패 — 나머지 계속:`, err);
      }
    }
    console.log(`  ✅ [D-0 종료알림] ${terminateD0Count}건 처리`);

    // ── [WORKER-CONTRACT-EXPIRY-NOTICE] 근로자에게도 말한다 ──────
    //
    //   여태 계약 만료를 미리 듣는 사람은 **관리자뿐**이었다(D-15
    //   contractExpiringReminder). 근로자는 자기 계약이 언제 끝나는지
    //   앱 어디에서도 먼저 듣지 못했다.
    //
    //   실제로 끝났다는 통지도 `renewalDecision = TERMINATE` 인
    //   경우에만 갔다(contractTerminating). 아무도 결정하지 않은 채
    //   만료된 관계 — .4B 가 다룬 바로 그 상태 — 에서는 근로자에게
    //   아무 말도 하지 않았다. 근로자 입장에서는 계약이 조용히
    //   사라진다.
    //
    //   이것은 **정보**이지 할 일이 아니다. 연장 수락/거절은 별도의
    //   renewalProposal flow 가 담당하고, 여기서 두 번째 수락 버튼을
    //   만들지 않는다.
    //
    //   창은 새로 만들지 않는다 — 위에서 이미 계산한 D-15 / D+1 창을
    //   그대로 쓴다. cadence 를 하나 더 만들면 그것이 또 한 벌의 진실이
    //   된다.
    await srvNotifyWorkerContractExpiring(d15Snap.docs, now);
    await srvNotifyWorkerContractEnded(d0Snap.docs, now);

    // ── D+1 퇴사 대기 알림 (관리자에게 2일 남은 경고) ────────
    // 요청일로부터 1일 경과한 신청서 대상 (내일=D+2, 모레=D+3 자동승인)
    {
      const d1Start = todayStartMs - 1 * DAY_MS;
      const d1End   = todayStartMs; // 오늘 KST 자정
      const d1Snap = await db.collection("applications")
        .where("resignStatus", "==", "PENDING")
        .where("resignRequestedAt", ">=", Timestamp.fromMillis(d1Start))
        .where("resignRequestedAt", "<",  Timestamp.fromMillis(d1End))
        .limit(500).get();
      // [PERF-M12] businesses 프리패치 Map — 루프 내 개별 조회 제거
      const d1UniqueBizIds = [...new Set(d1Snap.docs.map((d) => d.data().businessId as string))];
      const d1BizSnaps = await Promise.all(d1UniqueBizIds.map((bid) => db.collection("businesses").doc(bid).get()));
      const d1BizMap = new Map(d1BizSnaps.map((snap, i) => [d1UniqueBizIds[i], snap]));
      await Promise.all(d1Snap.docs.map(async (d1Doc) => {
        try {
          const app = d1Doc.data();
          const bizSnap = d1BizMap.get(app.businessId as string);
          const bizData = bizSnap?.exists ? bizSnap.data() : undefined;
          const adminIds: string[] = (() => {
            const ids = (bizData?.adminIds as string[] | undefined) ?? [];
            if (ids.length > 0) return ids;
            const fb = bizData?.ownerId as string | undefined;
            return fb ? [fb] : [];
          })().filter((u) => typeof u === "string" && u.length > 0);
          // [RETRY-OVERLAP 2026-10-27] 표식·지금도 PENDING 확인·알림 문서를 한 거래에(helper 설명).
          //   알림 id 는 지원서 + 이번 퇴사 요청 시각.
          await srvClaimAndNotifyAdminsInTx(d1Doc.ref, adminIds,
            (d) => d.resignStatus === "PENDING" && !srvMarkedForRound(d.d1NotifiedAt, d.resignRequestedAt),
            {d1NotifiedAt: admin.firestore.FieldValue.serverTimestamp()},
            (d) => srvSchedulerEventNotificationId("resign_reminder_d1", d1Doc.id,
              d.resignRequestedAt instanceof Timestamp ? String(d.resignRequestedAt.toMillis()) : "na"),
            (aid, d) => ({
              userId: aid,
              type: "resignReminder",
              title: "⏰ 퇴사 요청 미처리 알림",
              // [RETRO-MANUAL-REVIEW] 소급 요청은 자동 승인되지 않는다 — 자동 승인을 약속하지 않는다.
              body: srvIsRetroResignRequest(d) ?
                `${d.applicantName ?? "근무자"}님의 소급 퇴사 요청은 자동 승인되지 않습니다. 관리자 수동 심사가 필요합니다.` :
                `${d.applicantName ?? "근무자"}님의 퇴사 요청 후 1일이 지났습니다. 2일 내 미처리 시 자동 승인됩니다.`,
              data: {applicationId: d1Doc.id, businessId: d.businessId, screen: "fixedWorker"},
              isRead: false,
              createdAt: now,
            }));
        } catch (e) {
          console.error(`[D+1 퇴사 알림] 실패 ${d1Doc.id}:`, e);
        }
      }));
    }

    // ── D+2 퇴사 긴급 알림 (내일 자동 승인 경고) ─────────────
    // 요청일로부터 2일 경과한 신청서 대상 (내일=D+3 자동승인)
    {
      const d2Start = todayStartMs - 2 * DAY_MS;
      const d2End   = todayStartMs - 1 * DAY_MS;
      const d2Snap = await db.collection("applications")
        .where("resignStatus", "==", "PENDING")
        .where("resignRequestedAt", ">=", Timestamp.fromMillis(d2Start))
        .where("resignRequestedAt", "<",  Timestamp.fromMillis(d2End))
        .limit(500).get();
      // [PERF-M12] businesses 프리패치 Map — 루프 내 개별 조회 제거
      const d2UniqueBizIds = [...new Set(d2Snap.docs.map((d) => d.data().businessId as string))];
      const d2BizSnaps = await Promise.all(d2UniqueBizIds.map((bid) => db.collection("businesses").doc(bid).get()));
      const d2BizMap = new Map(d2BizSnaps.map((snap, i) => [d2UniqueBizIds[i], snap]));
      await Promise.all(d2Snap.docs.map(async (d2Doc) => {
        try {
          const app = d2Doc.data();
          const bizSnap = d2BizMap.get(app.businessId as string);
          const bizData = bizSnap?.exists ? bizSnap.data() : undefined;
          const adminIds: string[] = (() => {
            const ids = (bizData?.adminIds as string[] | undefined) ?? [];
            if (ids.length > 0) return ids;
            const fb = bizData?.ownerId as string | undefined;
            return fb ? [fb] : [];
          })().filter((u) => typeof u === "string" && u.length > 0);
          // [RETRY-OVERLAP 2026-10-27] D+1 과 같은 방식 — 표식·현재 상태·알림 문서를 한 거래에.
          await srvClaimAndNotifyAdminsInTx(d2Doc.ref, adminIds,
            (d) => d.resignStatus === "PENDING" && !srvMarkedForRound(d.d2NotifiedAt, d.resignRequestedAt),
            {d2NotifiedAt: admin.firestore.FieldValue.serverTimestamp()},
            (d) => srvSchedulerEventNotificationId("resign_reminder_d2", d2Doc.id,
              d.resignRequestedAt instanceof Timestamp ? String(d.resignRequestedAt.toMillis()) : "na"),
            (aid, d) => ({
              userId: aid,
              type: "resignReminder",
              title: srvIsRetroResignRequest(d) ? "📋 퇴사 요청 수동 심사 필요" : "⚠️ 퇴사 요청 긴급 처리 필요",
              body: srvIsRetroResignRequest(d) ?
                `${d.applicantName ?? "근무자"}님의 소급 퇴사 요청은 자동 승인되지 않습니다. 승인 또는 거절해 주세요.` :
                `${d.applicantName ?? "근무자"}님의 퇴사 요청이 내일 자동 승인됩니다. 지금 바로 처리해 주세요.`,
              data: {applicationId: d2Doc.id, businessId: d.businessId, screen: "fixedWorker"},
              isRead: false,
              createdAt: now,
            }));
        } catch (e) {
          console.error(`[D+2 퇴사 알림] 실패 ${d2Doc.id}:`, e);
        }
      }));
    }

    // ── D+3 퇴사 요청 자동 승인 ──────────────────────────────
    const threeDaysAgoUTC = Timestamp.fromMillis(todayStartMs - 3 * DAY_MS);

    // [BL284-01 · C288-01] 후보 쿼리(파생 필드 · 복합 인덱스)·거래 fresh 재검증은 helper 로 옮겼다.
    await srvProcessResignAutoApproveD3(now, todayStartMs);

    // ── D+3 계약해지 요청 자동 승인 ──────────────────────────
    // [특이사항] (terminationStatus, terminationRequestedAt) 복합 인덱스 필요 — firestore.indexes.json에 추가 완료.
    // [B6 · 개념 지도 판정 §2] 후보 쿼리는 그대로 둔다 — requestedAt <= T−72h ⇔ terminationAutoApproveAt(=ceilKST(r+72h)) <= T.
    //   새 필드만 거르면 필드 없는 옛 PENDING 이 빠진다. fresh 거래가 같은 요청·기한을 다시 본다(termination_agg).
    let autoTerminationCount = 0;
    const pendingTerminationSnap = await db.collection("applications")
      .where("terminationStatus", "==", "PENDING")
      .where("terminationRequestedAt", "<=", threeDaysAgoUTC)
      .limit(200)
      .get();

    // [PERF-H2] 사업장 문서 프리패치 → 루프 내 개별 조회 제거 + Promise.allSettled 병렬화
    const termUniqueBizIds = [...new Set(pendingTerminationSnap.docs.map((d) => d.data().businessId as string))];
    const termBizSnapList = await Promise.all(termUniqueBizIds.map((bid) => db.collection("businesses").doc(bid).get()));
    const termBizMap = new Map(termBizSnapList.map((snap, i) => [termUniqueBizIds[i], snap]));

    const termResults = await Promise.allSettled(pendingTerminationSnap.docs.map(async (doc) => {
      try {
        const app = doc.data();

        // [DEFERRED-TERMINATION] D+3 은 **응답 시한**이지 종료일 계산식이 아니다.
        //
        //   예전에는 여기서 requestedAt + 24h 를 새 terminationEffectiveDate 로
        //   덮어썼다. 같은 해지 요청인데 근로자가 수락하면 D, 응답을 안 하면
        //   전혀 다른 날이 마지막 근무일이 됐다. 승인 방법이 종료일을 바꿔서는
        //   안 된다 — 요청이 이미 가진 D 를 그대로 쓴다.
        //
        //   requestedAt + 3일  = 응답이 없어 승인되는 시점
        //   terminationEffectiveDate = D = 마지막 근무 가능일
        //   서로 다른 business clock 이다.
        //
        // [C04 정정] 예전 주석은 "계약해지는 terminationEffectiveDate 기반
        //   isWorkingOnDate 로 처리되므로 attendance 정리가 불필요하다"고 적혀
        //   있었다. 실제 canonical resolver 는 그 필드를 읽지 않는다:
        //       operational effective end = actualResignDate ?? workEndDate
        //   그래서 승인이 actualResignDate 를 확정하고, 계약서·정원·attendance
        //   정리는 퇴사와 **같은** D+1 전환이 담당한다.
        // [RETRY-OVERLAP 2026-10-27] 자동 승인 전이와 근로자·관리자 알림 문서를 같은 거래에 쓴다(퇴사와 같은 방식).
        // [BUG-CF-03 수정] 관리자에게도 계약해지 자동승인 알림 — 프리패치 Map에서 조회
        const terminationBizDoc = termBizMap.get(app.businessId as string);
        const terminationBizData = terminationBizDoc?.exists ? terminationBizDoc.data() : undefined;
        const terminationAdminIds: string[] = (() => {
          const ids = (terminationBizData?.adminIds as string[] | undefined) ?? [];
          if (ids.length > 0) return ids;
          const fallback = terminationBizData?.ownerId as string | undefined;
          return fallback ? [fallback] : [];
        })().filter((u) => typeof u === "string" && u.length > 0);

        await db.runTransaction(async (tx) => {
          const snap = await tx.get(doc.ref);
          const freshD3 = snap.data();
          if (!freshD3 || freshD3.terminationStatus !== "PENDING") return false;
          // [B6 · 판정288 같은 경합 처분] 후보와 **같은 요청**(주기 + 접수시각 정확 일치)이고 기한(autoAt <= 오늘 KST 자정)이
          //   지났을 때만 — 후보를 읽은 뒤 취소→새 요청 B 로 바뀌었으면 B 를 A 의 기한으로 조기 승인하지 않는다(무부작용 skip).
          const d3Check = terminationAutoApproveCheck(app, freshD3, Math.floor(todayStartMs / 1000),
            (v: unknown): v is Timestamp => v instanceof Timestamp);
          if (!d3Check.ok) {
            console.log(`  ⏸ [D+3 계약해지] ${doc.id} 자동승인 skip — ${d3Check.reason}`);
            return false;
          }
          const d3Effective =
            (freshD3.terminationEffectiveDate as Timestamp | undefined) ?? null;
          if (!d3Effective) {
            // 요청 writer 가 항상 넣는 값이다. 없으면 종료일을 발명하지 않고
            // 그대로 둔다 — 다음 실행에서 다시 대상이 된다.
            console.error(
              `[D+3 계약해지] terminationEffectiveDate 없음 — 자동승인 보류 ${doc.id}`);
            return false;
          }
          const workerUid = typeof freshD3.uid === "string" ? freshD3.uid : "";
          const reqKey = freshD3.terminationRequestedAt instanceof Timestamp ?
            String(freshD3.terminationRequestedAt.toMillis()) : "na";
          const workerBlocked = workerUid ? await srvDeletionBarrierExistsInTx(tx, workerUid) : true;
          const adminBlocked = await Promise.all(terminationAdminIds.map((u) => srvDeletionBarrierExistsInTx(tx, u)));
          // [DEFERRED-TERMINATION] manual 과 동일한 canonical state 만 쓴다.
          //   status·정원·계약서·토큰은 D+1 효력 전환 소유다.
          const tAutoUpd = {
            terminationStatus: "AUTO_APPROVED",
            terminationRespondedAt: now,
            actualResignDate: d3Effective,
            ...SRV_TERMINATION_DERIVED_RESET, // [B6] 결정됐으면 경계를 비운다(수동 승인과 같다)
          };
          tx.update(doc.ref, tAutoUpd);
          srvExitDecisionLogInTx(tx, doc.id, freshD3, "TERMINATION", "AUTO_APPROVE",
            {type: "SYSTEM", uid: null, job: "masterScheduler.processContractRenewalChecks.D3"}, tAutoUpd);
          if (!workerBlocked) {
            srvPersistNotificationInTx(tx, workerUid,
              srvSchedulerEventNotificationId("termination_auto_approved_worker", doc.id, reqKey), {
                userId: workerUid,
                type: "terminationApproved",
                category: "personal", // [12-06 FSM P7 N09] 양방향 type
                title: "계약해지 자동 승인",
                body: `${app.businessName} 계약해지 요청이 자동 승인되었습니다.`,
                // [E-1-A 수정] businessId 추가 — mySchedule 딥링크 라우팅 일관성 보장
                data: {applicationId: doc.id, businessId: app.businessId, action: "terminationDetail"},
                isRead: false,
                createdAt: now,
              });
          }
          terminationAdminIds.forEach((adminId, i) => {
            if (adminBlocked[i]) return;
            srvPersistNotificationInTx(tx, adminId,
              srvSchedulerEventNotificationId("termination_auto_approved_admin", doc.id, reqKey), {
                userId: adminId,
                type: "terminationApproved",
                category: "admin", // [12-06 FSM P7 N09] 관리자 사본
                title: "계약해지 자동 승인됨",
                body: `${app.applicantName ?? "근무자"}님의 계약해지 요청이 자동 승인되었습니다.`,
                // [FCM-01] screen: "fixedWorker" — FCM background 딥링크로 관리자 IntegratedWorkforceScreen 직접 이동
                data: {applicationId: doc.id, businessId: app.businessId, screen: "fixedWorker"},
                isRead: false,
                createdAt: now,
              });
          });
          return true;
        });

      } catch (err) {
        console.error(`[D+3 계약해지 자동승인] 문서 ${doc.id} 처리 실패 — 나머지 계속 진행:`, err);
        throw err;
      }
    }));
    autoTerminationCount = termResults.filter((r) => r.status === "fulfilled").length;
    console.log(`  ✅ [D+3 계약해지 자동승인] ${autoTerminationCount}건 처리`);

  } catch (error) {
    console.error("❌ [계약 연장 처리] 오류:", error);
  }
}

// [BL284-01 · C288-01 · 판정288] D+3 퇴사 자동 승인 + 소급 요청 수동 심사 알림.
//
//   후보 쿼리는 서버 전용 파생 필드를 쓴다(writer 가 요청 거래에 같이 저장 · backfill·재스캔 완전성 확인 뒤 전환).
//     정상 : PENDING ∧ resignRetroRequest == false ∧ resignAutoApproveAt <= 오늘 KST 자정(T)
//     소급 : PENDING ∧ resignRetroRequest == true  ∧ resignRequestedAt   <= T − 3일(기존 D+3 날짜 기준 그대로)
//   정상 자동 승인 거래는 fresh 를 다시 읽어 **후보와 같은 요청**(주기 + 요청시각)인지, 지금도 PENDING·확정 상태·
//   원필드/파생값이 정확하고 비소급·autoAt <= T 인지 모두 확인한 뒤에만 승인한다. 효력일(actualResignDate)·알림
//   사건키·본문도 fresh 에서 취한다. 후보를 읽은 뒤 취소→새 요청 B 로 바뀌었으면 A 의 처리는 무부작용 skip
//   (예전에는 B 를 A 의 효력일로 조기 승인할 수 있는 정적 경로가 있었다 — C288-01).
//   exit_decision_log 주기·알림 id·barrier·거래 내 저장은 그대로다.
async function srvProcessResignAutoApproveD3(
  now: Timestamp, todayStartMs: number
): Promise<number> {
  const cutoff = Timestamp.fromMillis(todayStartMs);
  const retroBoundary = Timestamp.fromMillis(cutoff.toMillis() - 3 * 24 * 60 * 60 * 1000);
  const isTs = (v: unknown): v is Timestamp => v instanceof Timestamp;

  // 끝까지 페이지 — 건너뛴 문서가 같은 쿼리에 계속 잡혀도 뒤의 문서가 굶지 않게(200 × 최대 50).
  const pageAll = async (
    mk: () => FirebaseFirestore.Query, label: string
  ): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> => {
    const out: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    for (let page = 0; page < 50; page++) {
      let q = mk().limit(200);
      if (last) q = q.startAfter(last);
      const ps = await q.get();
      out.push(...ps.docs);
      if (ps.docs.length < 200) return out;
      last = ps.docs[ps.docs.length - 1];
    }
    console.warn(`  ⚠️ [D+3 퇴사] ${label} 후보가 페이지 상한(10000)에 닿았다 — 다음 실행에서 이어진다`);
    return out;
  };
  const normalDocs = await pageAll(() => db.collection("applications")
    .where("resignStatus", "==", "PENDING")
    .where("resignRetroRequest", "==", false)
    .where("resignAutoApproveAt", "<=", cutoff)
    .orderBy("resignAutoApproveAt"), "정상");
  const retroDocs = await pageAll(() => db.collection("applications")
    .where("resignStatus", "==", "PENDING")
    .where("resignRetroRequest", "==", true)
    .where("resignRequestedAt", "<=", retroBoundary)
    .orderBy("resignRequestedAt"), "소급");

  if (retroDocs.length > 0) {
    console.log(`  ⏸ [D+3 퇴사] 소급 요청 ${retroDocs.length}건 자동 승인 제외(관리자 심사)`);
    // 표식은 후보를 읽은 그 문서 버전에만 쓴다(lastUpdateTime 전제) — 그 사이 새 요청으로 바뀌었으면 쓰지 않는다.
    await Promise.allSettled(retroDocs
      .filter((d) => d.data().resignAutoApproveSkipped == null)
      .map((d) => d.ref.update({resignAutoApproveSkipped: {reason: "RETROACTIVE_REQUEST", at: now}},
        {lastUpdateTime: d.updateTime})));
    // [RETRO-MANUAL-REVIEW] 결정될 때까지 하루 한 번 관리자에게 '수동 심사 필요' — D+2 이후에도 알림이 끊기지 않게.
    const retroToday = kstDayKey(todayStartMs);
    const retroBizIds = [...new Set(retroDocs.map((d) => d.data().businessId as string))];
    const retroBizSnaps = await Promise.all(retroBizIds.map((bid) => db.collection("businesses").doc(bid).get()));
    const retroBizMap = new Map(retroBizSnaps.map((snap, i) => [retroBizIds[i], snap]));
    await Promise.allSettled(retroDocs
      .filter((d) => d.data().resignManualReviewNotifiedDate !== retroToday)
      .map(async (d) => {
        const app = d.data();
        const bizData = retroBizMap.get(app.businessId as string)?.data();
        const ids = (bizData?.adminIds as string[] | undefined) ?? [];
        const adminIds = (ids.length > 0 ? ids : (bizData?.ownerId ? [bizData.ownerId as string] : []))
          .filter((u) => typeof u === "string" && u.length > 0);
        // [RETRY-OVERLAP 2026-10-27] 하루 한 번 표식·지금도 소급 PENDING 확인·알림 문서를 한 거래에. 알림 id 는 지원서 + 그날.
        await srvClaimAndNotifyAdminsInTx(d.ref, adminIds,
          (x) => x.resignStatus === "PENDING" && x.resignRetroRequest === true &&
            resignClassifyPending(x, isTs).state === "VALID" && x.resignManualReviewNotifiedDate !== retroToday,
          {resignManualReviewNotifiedDate: retroToday},
          () => srvSchedulerEventNotificationId("resign_manual_review", d.id, retroToday),
          (aid, x) => ({
            userId: aid, type: "resignReminder", title: "📋 퇴사 요청 수동 심사 필요",
            body: `${x.applicantName ?? "근무자"}님의 소급 퇴사 요청은 자동 승인되지 않습니다. 승인 또는 거절해 주세요.`,
            data: {applicationId: d.id, businessId: x.businessId, screen: "fixedWorker", manualReview: true},
            isRead: false, createdAt: now,
          }));
      }));
  }

  // [PERF-H1] 사업장 문서 프리패치 → 루프 내 개별 조회 제거 + Promise.allSettled 병렬화
  const resignUniqueBizIds = [...new Set(normalDocs.map((d) => d.data().businessId as string))];
  const resignBizSnapList = await Promise.all(resignUniqueBizIds.map((bid) => db.collection("businesses").doc(bid).get()));
  const resignBizMap = new Map(resignBizSnapList.map((snap, i) => [resignUniqueBizIds[i], snap]));

  const resignResults = await Promise.allSettled(normalDocs.map(async (doc) => {
    try {
      const cand = doc.data();
      // [DS-08B.4] 종료일이 확정되는 순간 신분증 접근 창도 함께 줄인다.
      const autoResignGrantRef = db
        .collection("idCardAccessRequests").doc(`auto_${doc.id}`);
      // 관리자 수신자 (ownerId fallback) — 프리패치 Map에서 조회
      const bizDoc = resignBizMap.get(cand.businessId as string);
      const bizDocData = bizDoc?.exists ? bizDoc.data() : undefined;
      const resignAdminIds: string[] = (() => {
        const ids = (bizDocData?.adminIds as string[] | undefined) ?? [];
        if (ids.length > 0) return ids;
        const fallback = bizDocData?.ownerId as string | undefined;
        return fallback ? [fallback] : [];
      })().filter((u) => typeof u === "string" && u.length > 0);

      // [RETRY-OVERLAP 2026-10-27] 자동 승인 전이와 근로자·관리자 알림 문서를 **같은 거래**에 쓴다.
      //   알림 id 는 지원서 + 퇴사 요청 시각(새 요청은 새 사건). barrier 는 읽기 구간에서 읽는다.
      return await db.runTransaction(async (tx) => {
        const snap = await tx.get(doc.ref);
        // [TX-READ-BEFORE-WRITE] grant read도 write 이전에 완료
        const grantSnap = await tx.get(autoResignGrantRef);
        const fresh = snap.data();
        if (fresh?.resignStatus !== "PENDING") return false; // 이미 처리됨
        // [C288-01] 후보와 같은 요청(주기 + 요청시각)인지 — 취소 뒤 새 요청이면 이 후보는 무부작용 skip.
        if (!resignSameRequest(cand, fresh, isTs)) return false;
        if (fresh.businessId !== cand.businessId) return false;
        if (!CONFIRMED_STATUSES.includes(fresh.status as string)) return false;
        // [D3-RETRO-EXCLUDE · BL284-01] 원필드·파생값이 정확하고 비소급이며 due 가 이번 실행 기준(T) 이하일 때만.
        const cls = resignClassifyPending(fresh, isTs);
        if (cls.state !== "VALID" || cls.retro || cls.autoAtSeconds === null ||
            cls.autoAtSeconds * 1000 > cutoff.toMillis()) return false;
        // actualResignDate: 근무자가 희망한 날짜(fresh) — VALID 면 Timestamp 가 보장된다.
        const actualResignDate = (fresh.resignRequestDate as Timestamp).toDate();
        const workerUid = typeof fresh.uid === "string" ? fresh.uid : "";
        const reqKey = String((fresh.resignRequestedAt as Timestamp).toMillis());
        const workerBlocked = workerUid ? await srvDeletionBarrierExistsInTx(tx, workerUid) : true;
        const adminBlocked = await Promise.all(resignAdminIds.map((u) => srvDeletionBarrierExistsInTx(tx, u)));
        // [DEFERRED-RESIGN] 승인은 결정만 — status=CANCELED·카운터·계약·attendance는 D+1에서 처리
        const autoUpd = {
          resignStatus: "AUTO_APPROVED",
          resignApprovedAt: now,
          actualResignDate: Timestamp.fromDate(actualResignDate),
        };
        tx.update(doc.ref, autoUpd);
        // [EXIT-DECISION-LOG] 자동 결정 — 주체는 스케줄러(사람 아님)
        srvExitDecisionLogInTx(tx, doc.id, fresh, "RESIGN", "AUTO_APPROVE",
          {type: "SYSTEM", uid: null, job: "masterScheduler.processContractRenewalChecks.D3"}, autoUpd);
        const shortened = shortenedPreConsentExpiry(
          grantSnap, actualResignDate.getTime());
        if (shortened) {
          tx.update(autoResignGrantRef, {expiresAt: shortened});
        }
        // [DEFERRED-RESIGN] TOKEN_REVOKE_AT_EFFECTIVE_D1 — 토큰 무효화는 D+1에서 처리
        // [EXIT-MEMBERSHIP-OWNERSHIP] 관리자 멤버십은 근로 종료가 지우지 않는다.
        //   멤버십은 관리자 초대 수락으로만 생기는 별도 entity 다 — canonical
        //   제거 writer 는 callableRemoveMember / callableLeaveAsSubAdmin.
        // [DEFERRED-RESIGN] 카운터·계약·attendance 정리는 D+1 processResignEffectiveTransition이 담당

        // 근무자에게 자동 승인 알림
        // [FCM-03 수정] businessId 누락 → notification_screen resignApproved 분기에서
        // IntegratedWorkforceScreen(initialBusinessId: null)로 열리는 버그 방지
        if (!workerBlocked) {
          srvPersistNotificationInTx(tx, workerUid,
            srvSchedulerEventNotificationId("resign_auto_approved_worker", doc.id, reqKey), {
              userId: workerUid,
              type: "resignApproved",
              category: "personal", // [12-06 FSM P7 N09] 양방향 type
              title: "퇴사 요청 자동 승인",
              body: `${fresh.businessName} 퇴사 요청이 자동 승인되었습니다.`,
              data: {applicationId: doc.id, businessId: fresh.businessId, action: "resignDetail"},
              isRead: false,
              createdAt: now,
            });
        }
        resignAdminIds.forEach((adminId, i) => {
          if (adminBlocked[i]) return;
          srvPersistNotificationInTx(tx, adminId,
            srvSchedulerEventNotificationId("resign_auto_approved_admin", doc.id, reqKey), {
              userId: adminId,
              type: "resignApproved",
              category: "admin", // [12-06 FSM P7 N09] 관리자 사본
              title: "퇴사 요청 자동 승인됨",
              body: `${fresh.applicantName ?? "근무자"}님의 퇴사 요청이 자동 승인되었습니다.`,
              // [E-1-B 수정] businessId 추가 — notification_screen resignApproved 케이스에서
              // initialBusinessId를 인자로 전달할 때 null이 되는 버그 방지
              // [FCM-01] screen: "fixedWorker" — FCM background 딥링크로 관리자 IntegratedWorkforceScreen 직접 이동
              data: {applicationId: doc.id, businessId: fresh.businessId, screen: "fixedWorker"},
              isRead: false,
              createdAt: now,
            });
        });
        return true;
      });
    } catch (err) {
      console.error(`[D+3 퇴사 자동승인] 문서 ${doc.id} 처리 실패 — 나머지 계속 진행:`, err);
      throw err;
    }
  }));
  const autoResignCount = resignResults.filter((r) => r.status === "fulfilled" && r.value === true).length;
  console.log(`  ✅ [D+3 퇴사 자동승인] ${autoResignCount}건 처리`);
  return autoResignCount;
}

/**
 * 이 OLD 관계에 지금 응답을 기다리는 제안이 있는가.
 *
 * 관리자 Home 이 "결정 필요"와 "응답 대기"를 가르는 기준이다 — 제안을
 * 이미 보낸 건을 계속 할 일로 세면, 관리자는 같은 일을 또 하라는 말을
 * 듣는다.
 *
 * @param {string[]} oldApplicationIds 원본 지원서 id 들
 * @param {Date} now 서버 현재 시각
 * @return {Promise<Set<string>>} 응답 대기 중인 원본 id 집합
 */
async function srvOldAppsWithActiveProposal(
  oldApplicationIds: string[],
  now: Date
): Promise<Set<string>> {
  const out = new Set<string>();
  if (oldApplicationIds.length === 0) return out;
  const CHUNK = 30;
  for (let i = 0; i < oldApplicationIds.length; i += CHUNK) {
    const ids = oldApplicationIds.slice(i, i + CHUNK);
    const snap = await db.collection("renewal_proposals")
      .where("oldApplicationId", "in", ids)
      .where("status", "==", RENEWAL_PROPOSAL_PENDING)
      .get();
    for (const d of snap.docs) {
      const data = d.data();
      // 저장은 PENDING 이어도 효력일이 지났으면 응답 대기가 아니다 —
      //   그 건은 관리자가 새 날짜로 다시 제안해야 한다.
      if (srvRenewalProposalEffectiveStatus(data, now) !==
          RENEWAL_PROPOSAL_PENDING) continue;
      out.add(data["oldApplicationId"] as string);
    }
  }
  return out;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  processPendingContractInactiveSweep,
  processExitEffectiveTransition,
  processContractRenewalChecks,
  srvOldAppsWithActiveProposal,
};
