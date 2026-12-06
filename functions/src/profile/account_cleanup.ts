// profile/account_cleanup.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvLifecycleCancelBulk, srvTerminateWaitingApplicationInTx} from "../common/application";
import {requireAuth, authorizeBusiness} from "../common/guard";
import {allowDuringAccountDeletion, onCall} from "../common/callable";
import {db} from "../common/firebase";
import {srvActivationGeneration} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {
  srvCountOrphanMoneyObligations,
  srvCountStaleOwnerBusinesses,
  srvCountWorkerUnpaidPayableWages,
  srvCountPayableUnpaidWages,
} from "./shared";

// ─── callableDeleteAccountApplications ───────────────────────────────────────
// 탈퇴 처리 3-pre4: 활성 지원서 일괄 취소 + scheduled 출근 기록 absent 처리
// Admin SDK로 실행 → applications LIST 직접 쿼리 / USER update 규칙 불필요
// 반환: pendingToIds·confirmedApps (하위 호환 유지 — CF 내부 통합 후 클라이언트 미사용)
// [CF-MERGED 2026-08-10] totalPending·totalConfirmed 카운터 감소 → CF 내부 처리 완료
//   클라이언트가 반환값으로 카운터 직접 업데이트하는 코드 제거됨
export const callableDeleteAccountApplications = onCall(
  allowDuringAccountDeletion({region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 120}),
  async (request) => {
    const callerUid = requireAuth(request);

    // 활성 지원서 병렬 조회 (Admin SDK → rules 우회)
    // [R7-P4.4E.11C.0C.0b.1 §1] INVITED 가 빠져 있었다. 그런데 이 제품에서
    //   INVITED 는 historical row 가 아니다 — `PENDING_STATUSES` 가
    //   `[PENDING, INVITED]` 이고 관리자 화면은 그것을 "초대 중"으로
    //   센다. 그래서 탈퇴가 끝난 뒤에도 **없는 사람의 응답을 기다리는**
    //   상태가 남았다.
    const [pendingSnap, contractSnap, confirmedSnap, attSnap, invitedSnap] =
      await Promise.all([
        db.collection("applications").where("uid", "==", callerUid).where("status", "==", "PENDING").get(),
        db.collection("applications").where("uid", "==", callerUid).where("status", "==", "CONTRACT_PENDING").get(),
        db.collection("applications").where("uid", "==", callerUid).where("status", "==", "CONFIRMED").get(),
        db.collection("attendance").where("userId", "==", callerUid).where("status", "==", "scheduled").get(),
        db.collection("applications").where("uid", "==", callerUid).where("status", "==", "INVITED").get(),
      ]);

    const now = admin.firestore.FieldValue.serverTimestamp();

    // [LIFECYCLE-R0.1 §2·§3] 확정 계열은 **건마다 트랜잭션**으로 취소한다.
    //   판정과 쓰기가 같은 일관성 경계 안에 있어야 체크인과 직렬화된다.
    //   PENDING은 약속이 아니므로 판정 대상이 아니다 — 기존대로 batch.
    // [판정296 §2-5 K-1c · P2(b)] 탈퇴 취소가 끊는 미서명 계약을 같은 거래에서 무효 + 사업주 영속 알림.
    const delReport = await srvLifecycleCancelBulk(
      [...contractSnap.docs, ...confirmedSnap.docs],
      {status: "CANCELED", canceledAt: now, cancelReason: "USER_DELETED"},
      CONFIRMED_STATUSES, {voidContracts: {reason: "WORKER_ACCOUNT_DELETED"}});
    const delPreserved = delReport.preserved;
    // 보존된 건의 attendance는 건드리지 않는다.
    const delPreservedIds = new Set(delPreserved.map((p) => p.id));

    const allAppDocs = [...pendingSnap.docs, ...delReport.canceled];
    const pendingToIds: string[] = [];
    const confirmedApps: { id: string; toId: string | null; slotId: string | null; workType: string | null }[] = [];

    // 상태 분류 + 배치 쓰기용 업데이트 목록 구성
    //   확정 계열은 위 트랜잭션에서 이미 쓰였다 — 여기서는 카운터 집계만 한다.
    type DocUpdate = {ref: FirebaseFirestore.DocumentReference; data: Record<string, unknown>};
    const allUpdates: DocUpdate[] = [];

    for (const doc of allAppDocs) {
      const d = doc.data();
      const status = d.status as string;
      const toId = (d.toId as string | undefined) ?? null;
      // [R7-P4.4E.11C.0C.0b.2 §1·§12] PENDING 은 여기서 쓰지 않는다.
      //   예전에는 batch 로 상태만 바꾸고, 대기 counter 는 **나중에**
      //   `TO.totalPending` 하나만 따로 내렸다. 그래서 삭제 뒤에
      //   `TO 0명 / slot 1명 / workDetail 1명` 이 성립했다.
      //   이제 상태 전이와 대기 counter 세 개가 **같은 transaction** 에서
      //   공용 helper 로 처리된다(아래 "PENDING 종료" 구간).
      if (status === "PENDING" && toId) {
        pendingToIds.push(toId);
      } else if ((status === "CONFIRMED" || status === "CONTRACT_PENDING") && toId) {
        confirmedApps.push({
          id: doc.id,
          toId,
          slotId: (d.slotId as string | undefined) ?? null,
          workType: (d.selectedWorkType as string | undefined) ?? null,
        });
      }
    }

    // [LIFECYCLE-R0.1 §16] 보존된 지원서의 근태는 건드리지 않는다.
    //   status=="scheduled" 조회라 체크인한 row는 애초에 들어오지 않지만,
    //   같은 지원서의 다른 날 예정 row까지 absent로 만들면 살려 둔 근무가
    //   반쪽이 된다.
    for (const doc of attSnap.docs) {
      const appId = doc.data().applicationId as string | undefined;
      if (appId && delPreservedIds.has(appId)) continue;
      allUpdates.push({ref: doc.ref, data: {status: "absent", absentReason: "USER_DELETED", updatedAt: now}});
    }

    // [BUG-C027 FIX] Batch 500건 한도 초과 방지 — 499건씩 청크 분할
    //   지원서(최대 ~300) + 출근부(최대 ~수백) 합계 501건 이상 시 단일 batch.commit() 크래시
    if (allUpdates.length > 0) {
      const CHUNK = 499;
      for (let i = 0; i < allUpdates.length; i += CHUNK) {
        const chunkBatch = db.batch();
        for (const {ref, data} of allUpdates.slice(i, i + CHUNK)) {
          chunkBatch.update(ref, data);
        }
        await chunkBatch.commit();
      }
    }

    // ── Counter 감소 내장 ────────────────────────────────────────────────────
    // [CF-MERGED] 기존 클라이언트 처리 2종 → CF 내부로 통합 (CF 호출 N+1건 절약)
    //   · 기존: PENDING → 클라이언트가 Firestore 개별 update, CONFIRMED → callableDecrementSlotConfirmed N번
    //   · 변경: Admin SDK로 직접 처리. 클라이언트 pendingToIds·confirmedApps 처리 코드 제거.

    // (A) [R7-P4.4E.11C.0C.0b.2 §1·§21] PENDING 대기 counter 블록 **삭제**.
    //
    //   이 자리에는 `TO.totalPending` 만 내리는 코드가 있었다. 같은
    //   사건에서 `slot.pendingCount` 와
    //   `slot.workDetailCounts[wdId].pendingCount` 는 그대로 남아, 지원
    //   생성 때 올린 세 counter 중 하나만 역연산됐다 — 삭제 뒤
    //   "TO 0명 / slot 1명 / workDetail 1명" 이 성립했다.
    //
    //   이제 위 PENDING 종료 구간이 공용 helper 로 세 개를 상태 전이와
    //   같은 transaction 에서 함께 내린다. 여기서 또 내리면 **이중 감소**가
    //   되므로 블록을 지웠다 — 같은 counter 의 주인은 하나다.

    // (B) CONFIRMED/CONTRACT_PENDING totalConfirmed: 병렬 GET + 단일 batch (음수방지 + 멱등)
    //     [PERF] 기존 직렬 트랜잭션 K건 → 병렬 GET + batch 1회로 전환 (K=50: 7.5s → ~0.1s)
    //     Admin SDK 환경: rules ±1 제한 없음 → 트랜잭션 불필요, batch로 충분
    //     멱등: 재시도 시 applications가 이미 CANCELED → 초기 쿼리에서 제외 → 이 블록 자체 미실행
    if (confirmedApps.length > 0) {
      try {
        // 1. toId별 그룹화 (같은 TO에 여러 지원 집계)
        // [Phase 8.1E.5] workTypeCounts 제거 — slots에서 workTypeCounts Map 제거
        const toGroups = new Map<string, {
          totalDecrement: number;
          slots: Map<string, {decrement: number}>;
          flexWorkTypes: Map<string, number>;
        }>();

        for (const app of confirmedApps) {
          if (!toGroups.has(app.toId!)) {
            toGroups.set(app.toId!, {totalDecrement: 0, slots: new Map(), flexWorkTypes: new Map()});
          }
          const group = toGroups.get(app.toId!)!;
          group.totalDecrement += 1;

          if (app.slotId) {
            if (!group.slots.has(app.slotId)) {
              group.slots.set(app.slotId, {decrement: 0});
            }
            const slotGroup = group.slots.get(app.slotId)!;
            slotGroup.decrement += 1;
          } else if (app.workType) {
            group.flexWorkTypes.set(
              app.workType,
              (group.flexWorkTypes.get(app.workType) ?? 0) + 1
            );
          }
        }

        // 2. 모든 TO 병렬 GET (음수방지용 현재값 확인)
        const toEntries = [...toGroups.entries()];
        const toSnaps = await Promise.all(
          toEntries.map(([toId]) => db.collection("tos").doc(toId).get())
        );

        // 3. 슬롯이 있는 경우 슬롯도 병렬 GET
        type SlotFetch = {
          toId: string; slotId: string;
          ref: FirebaseFirestore.DocumentReference;
        };
        const slotFetches: SlotFetch[] = [];
        for (const [toId, group] of toGroups) {
          for (const slotId of group.slots.keys()) {
            slotFetches.push({
              toId, slotId,
              ref: db.collection("tos").doc(toId).collection("slots").doc(slotId),
            });
          }
        }
        const slotSnaps = slotFetches.length > 0
          ? await Promise.all(slotFetches.map((sf) => sf.ref.get()))
          : [];
        const slotSnapMap = new Map<string, FirebaseFirestore.DocumentSnapshot>();
        slotFetches.forEach((sf, i) => slotSnapMap.set(`${sf.toId}/${sf.slotId}`, slotSnaps[i]));

        // 4. [H-1 FIX] 단일 batch → ops 수집 후 499-청크 배치
        // 기존 단일 counterBatch: TO(N) + slot(N) + 멱등 마킹(N) = 최대 3N ops → 167앱 이상 500 초과
        // 수정: ops 배열 수집 → Math.ceil(ops/499)개 배치 순차 커밋
        type CounterOp = {ref: FirebaseFirestore.DocumentReference; data: Record<string, unknown>};
        const counterOps: CounterOp[] = [];

        for (let i = 0; i < toEntries.length; i++) {
          const [toId, group] = toEntries[i];
          const toSnap = toSnaps[i];
          const toRef = db.collection("tos").doc(toId);
          const currentConfirmed = (toSnap.data()?.totalConfirmed as number) ?? 0;
          const actualDecrement = Math.min(group.totalDecrement, currentConfirmed);

          if (actualDecrement > 0) {
            const toUpdate: Record<string, unknown> = {
              totalConfirmed: admin.firestore.FieldValue.increment(-actualDecrement),
            };
            // flex TO workType 서브카운터 (슬롯 없는 TO)
            for (const [wt, cnt] of group.flexWorkTypes.entries()) {
              const wtCounts =
                (toSnap.data()?.workTypeConfirmedCounts as Record<string, number> | undefined) ?? {};
              const actualWtDecrement = Math.min(cnt, wtCounts[wt] ?? 0);
              if (actualWtDecrement > 0) {
                toUpdate[`workTypeConfirmedCounts.${wt}`] =
                  admin.firestore.FieldValue.increment(-actualWtDecrement);
              }
            }
            counterOps.push({ref: toRef, data: toUpdate});
          }

          // 슬롯별 confirmedCount 업데이트 — [Phase 8.1E.5] workTypeCounts 제거
          for (const [slotId, slotGroup] of group.slots.entries()) {
            const slotSnap = slotSnapMap.get(`${toId}/${slotId}`);
            const slotRef = toRef.collection("slots").doc(slotId);
            const slotConfirmed = (slotSnap?.data()?.confirmedCount as number) ?? 0;
            const actualSlotDecrement = Math.min(slotGroup.decrement, slotConfirmed);

            if (actualSlotDecrement > 0) {
              counterOps.push({ref: slotRef, data: {
                confirmedCount: admin.firestore.FieldValue.increment(-actualSlotDecrement),
              }});
            }
          }
        }

        // 멱등 마킹 (재시도 대비 — 이미 CANCELED된 앱이므로 재진입 시 이 블록 자체 미실행)
        const decNow = admin.firestore.FieldValue.serverTimestamp();
        for (const app of confirmedApps) {
          counterOps.push({
            ref: db.collection("applications").doc(app.id),
            data: {confirmedDecrementedAt: decNow},
          });
        }

        // 499-ops 청크 배치 커밋 (ops=0인 경우 루프 진입 없음)
        const COUNTER_CHUNK = 499;
        for (let ci = 0; ci < counterOps.length; ci += COUNTER_CHUNK) {
          const chunkBatch = db.batch();
          for (const op of counterOps.slice(ci, ci + COUNTER_CHUNK)) {
            chunkBatch.update(op.ref, op.data);
          }
          await chunkBatch.commit();
        }
      } catch (e) {
        console.error(`callableDeleteAccountApplications: confirmedDecrement batch failed:`, e);
      }
    }

    // ── PENDING 종료 ──────────────────────────────────────────────────────────
    // [R7-P4.4E.11C.0C.0b.2 §2·§3·§11·§12] 상태 semantics 는 그대로다 —
    //   `CANCELED` + `cancelReason: "USER_DELETED"`. 바뀐 것은 **대기
    //   counter 를 같은 transaction 에서 함께 내린다**는 것뿐이다.
    //
    //   지원 생성(`callableApplyToTO`)이 올리는 projection 과 정확히
    //   대칭이다:
    //     · `TO.totalPending`                                  항상
    //     · `slot.pendingCount`                                slot 있을 때
    //     · `slot.workDetailCounts[wdId].pendingCount`         wdId 해석 시
    //   장기(slot 없음) 지원은 TO 하나만 올렸으므로 하나만 내린다(§10).
    //
    //   [§9] identity 해석 실패·counter 모순은 transaction 전체를 실패시킨다.
    //   그러면 지원서는 PENDING 으로 남고 Final residual 이 그것을 세서
    //   파괴를 막는다 — "일단 aggregate 만 고치기"는 하지 않는다.
    let pendingTerminated = 0;
    let pendingSkipped = 0;
    let pendingFailed = 0;
    if (pendingSnap.docs.length > 0) {
      const pendAt = admin.firestore.Timestamp.now();
      for (const doc of pendingSnap.docs) {
        try {
          const outcome = await db.runTransaction((tx) =>
            srvTerminateWaitingApplicationInTx(tx, doc.ref, {
              expectStatus: "PENDING",
              status: "CANCELED",
              action: "USER_DELETED",
              at: pendAt,
              fields: {canceledAt: pendAt, cancelReason: "USER_DELETED"},
            }));
          if (outcome === "skipped") pendingSkipped++;
          else pendingTerminated++;
        } catch (e) {
          pendingFailed++;
          console.error(
            "[deleteAccountApplications] PENDING 종료 실패 — " +
            `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
        }
      }
      console.info(
        `[deleteAccountApplications] PENDING terminated=${pendingTerminated} ` +
        `skipped=${pendingSkipped} failed=${pendingFailed}`);
    }

    // ── INVITED 종료 ──────────────────────────────────────────────────────────
    // [R7-P4.4E.11C.0C.0b.1 §3·§4·§5] 상태만 끝내고 **문서는 지우지 않는다.**
    //   누가 언제 어떤 조건으로 초대했는지는 남아야 한다.
    //
    //   종료 상태는 `AUTO_CANCELED` + `cancelReason: "ACCOUNT_DELETED"` 다.
    //     · `REJECTED` 는 "초대 거절" — 근로자가 거절한 사실이 아니다
    //     · `CANCELED` 는 "초대 철회" — 관리자가 철회한 사실도 아니다
    //     · `EXPIRED` 는 "응답 만료" — 시간이 지난 것도 아니다
    //   `AUTO_CANCELED` 는 화면이 "자동 종료"로 읽고, 이미 사유별 분기를
    //   갖고 있다(`SCHEDULE_CONFLICT` → "일정 겹침 종료"). 같은 자리에
    //   사유 하나만 더한다. 새 status enum 을 만들지 않는다.
    //
    //   전이와 counter 계약은 초대 만료 scheduler 와 **같은 helper** 다(§11).
    //   그래서 대기 counter 세 개가 정확히 1 내려가고, 재시도는 멱등이다.
    let invitedTerminated = 0;
    let invitedSkipped = 0;
    let invitedFailed = 0;
    if (invitedSnap.docs.length > 0) {
      const invAt = admin.firestore.Timestamp.now();
      for (const doc of invitedSnap.docs) {
        try {
          const outcome = await db.runTransaction((tx) =>
            srvTerminateWaitingApplicationInTx(tx, doc.ref, {
              expectStatus: "INVITED",
              status: "AUTO_CANCELED",
              action: "ACCOUNT_DELETED",
              at: invAt,
              fields: {canceledAt: invAt, cancelReason: "ACCOUNT_DELETED"},
            }));
          if (outcome === "skipped") invitedSkipped++;
          else invitedTerminated++;
        } catch (e) {
          // [§8] 삼키지 않는다 — 집계로 돌려주고, Final 의 residual gate 가
          //   active INVITED 를 다시 세서 파괴를 막는다.
          invitedFailed++;
          console.error(
            "[deleteAccountApplications] INVITED 종료 실패 — " +
            `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
        }
      }
      console.info(
        `[deleteAccountApplications] INVITED terminated=${invitedTerminated} ` +
        `skipped=${invitedSkipped} failed=${invitedFailed}`);
    }

    // ── PENDING 변경 요청 취소 ─────────────────────────────────────────────────
    // [BUG-05 FIX] schedule_change_requests / payment_change_requests PENDING 고아
    //   기존: 미처리 → 관리자 화면에 탈퇴 사용자 요청 잔류, 처리 시 users 조회 실패 가능
    //   변경: 탈퇴 시 PENDING 상태 요청을 canceled(USER_DELETED)로 처리
    try {
      const [schedSnap, payChgSnap] = await Promise.all([
        // [R7-P4.4E.11C.0C.0a.1] status 가 소문자 "pending" 이었다.
        //   Firestore 쿼리는 대소문자를 구분하고, 두 collection 의 canonical
        //   값은 생성·승인 writer 모두 대문자 "PENDING" 이다. 그래서 이
        //   cleanup 은 **한 건도 취소하지 못했다** — 쿼리가 항상 공집합이었다.
        db.collection("schedule_change_requests")
          .where("applicantUid", "==", callerUid)
          .where("status", "==", "PENDING")
          .get(),
        db.collection("payment_change_requests")
          .where("workerId", "==", callerUid)
          .where("status", "==", "PENDING")
          .get(),
      ]);
      const changeReqDocs = [...schedSnap.docs, ...payChgSnap.docs];
      if (changeReqDocs.length > 0) {
        const CHUNK = 499;
        for (let i = 0; i < changeReqDocs.length; i += CHUNK) {
          const reqBatch = db.batch();
          for (const doc of changeReqDocs.slice(i, i + CHUNK)) {
            reqBatch.update(doc.ref, {
              // [R7-P4.4E.11C.0C.0a.1] 소문자 "canceled" 였다. 같은
              //   대소문자 실수의 나머지 절반이다 — 쿼리는 "pending",
              //   쓰기는 "canceled" 였고 두 collection 의 canonical 값은
              //   둘 다 대문자다(생성 PENDING · 승인 APPROVED · 거절
              //   REJECTED · 취소 CANCELED).
              //
              //   서버 승인은 `!== "PENDING"` 이라 소문자여도 막혔지만,
              //   클라이언트 파서의 default 가 PENDING 이다. 그래서 정리된
              //   요청이 관리자 화면에 **대기 중으로 보이고**, 누르면 서버가
              //   거부하는 유령 요청이 됐다.
              status: "CANCELED",
              cancelReason: "USER_DELETED",
              canceledAt: admin.firestore.FieldValue.serverTimestamp(),
            });
          }
          await reqBatch.commit();
        }
      }
    } catch (e) {
      console.error(`callableDeleteAccountApplications: change request cancellation failed (${callerUid}):`, e);
    }

    return {
      canceledCount: allAppDocs.length,
      attendanceCount: attSnap.docs.filter((d) => {
        const a = d.data().applicationId as string | undefined;
        return !(a && delPreservedIds.has(a));
      }).length,
      // [LIFECYCLE-R0] 건너뛴 건 — 탈퇴해도 일한 기록은 남는다.
      preservedCount: delPreserved.length,
      // [R7-P4.4E.11C.0C.0b.1 §8] PARTIAL ≠ SUCCESS — 실패 수를 숨기지 않는다.
      invitedTerminated,
      invitedSkipped,
      invitedFailed,
      // [R7-P4.4E.11C.0C.0b.2 §9] PENDING 도 같다 — 실패는 집계로 드러난다.
      pendingTerminated,
      pendingSkipped,
      pendingFailed,
      // pendingToIds · confirmedApps: 클라이언트 CF 통합 후 참조 불필요 (하위 호환 유지용)
      pendingToIds,
      confirmedApps,
    };
  }
);

// ─── callableCleanupApplicationData ──────────────────────────────────────────
// 지원 취소 시 연관 문서(idCardAccessRequests·schedule_change_requests·attendance) 일괄 정리
// 권한: 지원서의 근무자 본인 OR 해당 사업장 관리자/서브어드민/슈퍼어드민
// Admin SDK로 실행 → 보안 규칙 우회 → USER list 쿼리 직접 접근 불필요
export const callableCleanupApplicationData = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const { applicationId } = (request.data ?? {}) as { applicationId?: string };

    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }

    // 지원서 조회
    const appSnap =
      await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) {
      return { cleaned: 0 }; // 이미 없으면 정리할 것도 없음
    }
    const appData = appSnap.data()!;
    const workerUid = appData.uid as string;
    const businessId = appData.businessId as string;

    // 권한 검증: 근무자 본인 또는 사업장 관리자/서브어드민/슈퍼어드민
    const isWorker = callerUid === workerUid;
    if (!isWorker) {
      // [J01 · server_299 §8] 사업장 관계(소유자·adminIds·슈퍼관리자) 또는 하위 관리자(두 배정 필드 + 현재 멤버 행) ·
      //   계정 상태 — 공용 판정표. 정리는 membership 만 본다(새 capability 없음 · 본인 가지는 위에서 따로).
      await authorizeBusiness(callerUid, businessId);
    }
    return srvCleanupInactiveApplicationData(appSnap);
  }
);

/**
 * [12-06 L55] 끝난 지원의 연관 문서 정리 — callable 과 대기 취소 후속 trigger 가 같은 몸통을 쓴다.
 *   권한 판정은 호출자 몫이다(trigger 는 서버 사건이라 권한 판정 없음). 거래 fence 로 재지원·되살림을 건드리지 않고,
 *   대상 문서도 지금 그 상태일 때만 쓰므로 몇 번 다시 실행해도 결과가 같다(멱등).
 * @param {FirebaseFirestore.DocumentSnapshot} appSnap 지원서 스냅샷(exists)
 * @return {Promise<{cleaned: number, skipped?: string}>} 정리 수 · 활성이면 skipped
 */
async function srvCleanupInactiveApplicationData(
  appSnap: FirebaseFirestore.DocumentSnapshot
): Promise<{cleaned: number; skipped?: string}> {
    const applicationId = appSnap.id;
    const appData = appSnap.data();
    if (!appData) return {cleaned: 0};

    // 연관 문서 병렬 조회
    // [ID-CONSENT] auto-grant(approved) 직접 doc 참조 + 수동 pending 요청 쿼리 병렬 처리
    // [AUD-2 G-2] 진행 중인 지원(대기·초대·확정·계약 대기)은 정리하지 않는다 — 확정 근무 근태에 '취소됨' 표식을 쓰거나
    //   열람권을 회수하면 퇴근 누락 처리 등에서 빠진다. 무변경으로 답한다(오류 아님 · 호출 경로는 취소·거절 뒤 정리).
    if (["PENDING", "INVITED", "CONFIRMED", "CONTRACT_PENDING"].includes((appData.status as string | undefined) ?? "")) {
      return {cleaned: 0, skipped: "APPLICATION_ACTIVE"};
    }
    const autoGrantRef = db.collection("idCardAccessRequests").doc(`auto_${applicationId}`);
    const [idCardSnap, scrSnap, attSnap, autoGrantSnap] = await Promise.all([
      db.collection("idCardAccessRequests")
        .where("applicationId", "==", applicationId)
        .where("status", "==", "pending")
        .get(),
      db.collection("schedule_change_requests")
        .where("applicationId", "==", applicationId)
        .where("status", "==", "PENDING")
        .get(),
      db.collection("attendance")
        .where("applicationId", "==", applicationId)
        .where("wageStatus", "==", "pending")
        .get(),
      autoGrantRef.get(),
    ]);

    // [판정296 §2-5] 정리는 **같은 거래의 상태 fence** 로 쓴다 — 초기 조회의 '비활성' 판정만 믿지 않는다.
    //   각 묶음 거래에서 지원서를 다시 읽어 지금도 비활성이고 활성 세대가 처음과 같을 때만, 그리고 각 대상 문서도
    //   지금 그 상태(pending 요청 · approved 자동 열람권 · PENDING 일정 요청 · pending 근태)일 때만 쓴다.
    //   그 사이 재지원/재초대로 되살아났으면(다른 세대·활성) 쓰기 0 · {skipped: "APPLICATION_ACTIVE"}.
    const appGen0 = srvActivationGeneration(appData);
    const INACTIVE_GUARD = ["PENDING", "INVITED", "CONFIRMED", "CONTRACT_PENDING"];
    type CleanOp = {ref: FirebaseFirestore.DocumentReference; ok: (s: FirebaseFirestore.DocumentSnapshot) => boolean;
      data: Record<string, unknown>};
    const ops: CleanOp[] = [
      ...idCardSnap.docs.map((d) => ({ref: d.ref, ok: (s: FirebaseFirestore.DocumentSnapshot) => s.get("status") === "pending",
        data: {status: "canceled"}})),
      ...(autoGrantSnap.exists && autoGrantSnap.data()?.status === "approved" ? [{ref: autoGrantRef,
        ok: (s: FirebaseFirestore.DocumentSnapshot) => s.get("status") === "approved",
        data: {status: "revoked", revokedAt: admin.firestore.FieldValue.serverTimestamp(), revokeReason: "APPLICATION_CLEANUP"}}] : []),
      ...scrSnap.docs.map((d) => ({ref: d.ref, ok: (s: FirebaseFirestore.DocumentSnapshot) => s.get("status") === "PENDING",
        data: {status: "CANCELED"}})),
      ...attSnap.docs.map((d) => ({ref: d.ref, ok: (s: FirebaseFirestore.DocumentSnapshot) => s.get("wageStatus") === "pending",
        data: {canceledWithApplication: true}})),
    ];
    let cleaned = 0;
    let fencedActive = false;
    for (let i = 0; i < ops.length && !fencedActive; i += 400) {
      const chunk = ops.slice(i, i + 400);
      const n = await db.runTransaction(async (tx) => {
        const a = await tx.get(appSnap.ref);
        if (a.exists && (INACTIVE_GUARD.includes((a.get("status") as string | undefined) ?? "") ||
            srvActivationGeneration(a.data()) !== appGen0)) return -1;
        const fresh = await tx.getAll(...chunk.map((o) => o.ref));
        let k = 0;
        chunk.forEach((o, j) => {
          if (fresh[j].exists && o.ok(fresh[j])) { tx.update(o.ref, o.data); k++; }
        });
        return k;
      });
      if (n < 0) fencedActive = true;
      else cleaned += n;
    }
    if (fencedActive) return {cleaned, skipped: "APPLICATION_ACTIVE"};

    return { cleaned };
}

/**
 * [AUD-2 K-1a/b] 근로자 서명을 기다리는(탈퇴 전에 처리해야 하는) 계약인가.
 *   끝난 상태(completed · voided · expired · 옛 대문자 VOID/EXPIRED)가 아니고, 근로자 서명 흔적(workerSignedAt · workerSignatureUrl ·
 *   workerSignaturePath)이 없으면 그렇다. 현행 pending_employer/pending_worker 가 여기에 든다.
 */
function srvContractAwaitsWorkerSignature(c: FirebaseFirestore.DocumentData): boolean {
  const st = String(c["status"] ?? "");
  if (["completed", "voided", "expired", "VOID", "EXPIRED", "COMPLETED"].includes(st)) return false;
  return c["workerSignedAt"] == null && !c["workerSignatureUrl"] && !c["workerSignaturePath"];
}

// ─── callableGetWithdrawBlockers ──────────────────────────────────────────────
// 탈퇴 전 차단/경고 조건 서버 체크 — 관리자·근로자 공통
// BUSINESS_ADMIN: 미확정/미이체 급여, 중간정산 대기, 확정 근무자 있는 진행 중 TO
// USER: 미서명 계약서, 미이체 급여, 진행 중 장기 근무
// 반환: { hardBlocks: [{type, count}], warnings: [{type, count}] }
export const callableGetWithdrawBlockers = onCall(
  // [M-3 FIX] timeoutSeconds 추가 — 기본 60초 한도에서 대형 사업장 전체 TO 스캔 타임아웃 방지
  // 탈퇴 차단 확인 실패 시 UI에 재시도 수단 없어 탈퇴 영구 불가 → 여유있게 120초 설정
  allowDuringAccountDeletion({region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 120}),
  async (request) => {
    const callerUid = requireAuth(request);
    const role = (request.auth!.token["role"] as string) || "";

    const hardBlocks: Array<{type: string; count: number}> = [];
    const warnings: Array<{type: string; count: number}> = [];

    // [R7-P4.4E.11C.1.2 §55·§63] 서버 precondition 과 **같은 helper** 를 쓴다.
    //
    //   role 블록 **앞**이다. 아래 사업장 조회는 `adminIds array-contains`
    //   이고 비어 있으면 그 자리에서 `return {hardBlocks: [], warnings: []}`
    //   한다 — owner 가 adminIds 에서 빠진 사업장은 거기서 영원히 보이지
    //   않는다. 그런데 그것이 정확히 막아야 하는 경우다.
    //
    //   [§80] 쿼리 실패는 삼키지 않는다. preview 전체가 실패하면 클라이언트는
    //   그때 이미 탈퇴 버튼을 비활성화한다 — 기존 helper 들과 같은 계약이다.
    const staleOwner = await srvCountStaleOwnerBusinesses(callerUid, role);
    if (staleOwner.queryFailed) {
      throw new HttpsError(
        "failed-precondition",
        "사업장 소유 정보를 확인할 수 없습니다. 잠시 후 다시 시도해주세요."
      );
    }
    if (staleOwner.count > 0) {
      hardBlocks.push({
        type: "BUSINESS_OWNER_SUCCESSION_REQUIRED",
        count: staleOwner.count,
      });
    }

    if (role === "BUSINESS_ADMIN" || role === "SUPER_ADMIN") { // srv-common-ok: 자기 계정 종류로 탈퇴 차단 항목을 고른다 — 인가 아님
      // 관리자가 속한 모든 활성 사업장 (managedBusinessIds 아닌 Firestore 직접 쿼리)
      const bizSnap = await db.collection("businesses")
        .where("adminIds", "array-contains", callerUid)
        .get();
      const bizIds = bizSnap.docs
        .filter((d) => !d.data()["deactivatedAt"])
        .map((d) => d.id);
      // [BUSINESS-ARCHIVE] 돈(미지급 급여·정산 대기)은 운영을 종료한 사업장까지 본다 —
      //   서버 탈퇴 gate(srvCountOrphanMoneyObligations)와 같은 범위. 공고·계약은
      //   살아 있는 사업장만(닫히며 이미 정리됐다).
      const moneyBizIds = bizSnap.docs.map((d) => d.id);

      if (moneyBizIds.length === 0) {
        // [R7-P4.4E.11C.1.2] 빈 배열 리터럴을 돌려주면 위에서 담은 blocker 를
        //   버린다. 담은 것을 그대로 돌려준다.
        return {hardBlocks, warnings};
      }

      // whereIn 최대 30개 배치 처리
      const CHUNK = 30;
      const toBatches = (ids: string[]): string[][] => {
        const out: string[][] = [];
        for (let i = 0; i < ids.length; i += CHUNK) out.push(ids.slice(i, i + CHUNK));
        return out;
      };
      const batches = toBatches(bizIds);
      const moneyBatches = toBatches(moneyBizIds);

      // 병렬 체크
      // [NOTE] Firestore 이중 in 연산자 금지 → 각 wageStatus/status 별 분리 쿼리 또는 in-memory 필터
      const ACTIVE_TO_STATUSES = ["ACTIVE", "FULL", "SCHEDULED"];

      const [wageCount, interimCount, toData, contractCount] = await Promise.all([
        // 1. 미확정(calculated) + 미이체(confirmed) 출근기록 — BLOCK
        // [FIX] in+in 금지 → wageStatus별 분리 쿼리 (businessId in batch × 1 in 씩)
        // [PERF] 직렬 for-loop → Promise.all 병렬 쿼리 전환 (2 × B → 1 라운드)
        // [A-010 FIX] limit(100) → count() 집계 — 100건 초과 시 과소보고 방지
        //   count()는 문서를 읽지 않고 건수만 반환 → 비용 절약 + 정확도 개선
        // [H-M1] count() 는 노쇼·결근 0원(이체 writer 가 notPayable 로 거절)까지 세서 preview 가 영구 차단됐다.
        //   Final·근로자 판정과 같은 공통 술어(지급 대상만)로 센다.
        (async () => {
          const counts = await Promise.all(moneyBizIds.map((b) => srvCountPayableUnpaidWages("businessId", b)));
          return counts.reduce((total, c) => total + c, 0);
        })(),

        // 2. 중간정산 승인 대기 — BLOCK
        // [PERF] 직렬 for-loop → Promise.all 병렬 쿼리 전환
        (async () => {
          const allSnaps = await Promise.all(
            moneyBatches.map((batch) =>
              db.collection("interim_settlement_requests")
                .where("businessId", "in", batch)
                .where("status", "==", "PENDING")
                .get()
            )
          );
          return allSnaps.reduce((count, snap) => count + snap.size, 0);
        })(),

        // 3. 진행 중 TO — totalConfirmed 있으면 BLOCK, totalPending만 있으면 WARNING
        // [M-3 FIX] 활성 상태(ACTIVE/FULL/SCHEDULED)별 분리 쿼리 → 소프트삭제·CLOSED·EXPIRED 서버 제외
        // in(businessId) + ==(status) 조합은 단일 in 쿼리이므로 복합 in 제한 우회
        // 기존 in+in 금지 경고 유지 (in+in은 Firebase에서 아직 제한)
        (async () => {
          let confirmedWorkers = 0;
          let pendingApplicants = 0;
          let emptyActiveTos = 0; // confirmed/pending 없는 활성 TO
          const allSnaps = await Promise.all(
            ACTIVE_TO_STATUSES.flatMap((status) =>
              batches.map((batch) =>
                db.collection("tos")
                  .where("businessId", "in", batch)
                  .where("status", "==", status)
                  .get()
              )
            )
          );
          for (const snap of allSnaps) {
            for (const doc of snap.docs) {
              const d = doc.data();
              if (d["isDeleted"] === true) continue;
              if (!ACTIVE_TO_STATUSES.includes(d["status"] as string)) continue;
              const conf = (d["totalConfirmed"] as number) || 0;
              const pend = (d["totalPending"] as number) || 0;
              confirmedWorkers += conf;
              pendingApplicants += pend;
              if (conf === 0 && pend === 0) emptyActiveTos++;
            }
          }
          return {confirmedWorkers, pendingApplicants, emptyActiveTos};
        })(),

        // 4. 고정계약(isLongTerm) 근로자 활성 계약 — BLOCK
        // 서명 전(pending_*) · 서명 완료(completed) 모두 포함 — voided/expired 제외
        // [NOTE] in+equality 복합 인덱스 불확실 → businessId 단독 조회 후 in-memory 필터
        (async () => {
          const activeStatuses = ["pending_employer", "pending_worker", "completed"];
          const allSnaps = await Promise.all(
            batches.map((batch) =>
              db.collection("employment_contracts")
                .where("businessId", "in", batch)
                .where("isLongTerm", "==", true)
                .get()
            )
          );
          return allSnaps.reduce((count, snap) =>
            count + snap.docs.filter((d) =>
              activeStatuses.includes(d.data()["status"] as string)
            ).length
          , 0);
        })(),
      ]);

      // BLOCK 조건
      if (wageCount > 0) {
        hardBlocks.push({type: "UNPAID_WAGES", count: wageCount});
      }
      if (interimCount > 0) {
        hardBlocks.push({type: "INTERIM_PENDING", count: interimCount});
      }
      // [R7-P4.4E.11C.0C.0a.6 §14] preview 와 Final 이 **같은 술어**를 쓴다.
      //
      //   `srvAssertAccountDeletionAllowed` 가 authoritative 하고 이것은
      //   advisory 다. 그러나 술어가 갈라지면 "preview 는 통과인데 삭제가
      //   거부되는" 상태가 된다 — 사용자는 이유를 알 수 없다. 그래서 같은
      //   helper 를 부른다.
      //
      //   [§19] 이 helper 는 쿼리 실패를 삼키지 않는다. 그러면 preview 전체가
      //   실패하고, 클라이언트는 이미 그때 삭제 버튼을 비활성화한다.
      //   [R7-P4.4E.11C.0C.0a.6.1 §11] `UNPAID_WAGES` 는 여기서 다시 push
      //   하지 않는다. 위 `wageCount` 가 **successor 유무와 무관하게**
      //   사업장 전체를 세어 이미 hardBlock 으로 올렸다 — 즉 preview 가
      //   서버보다 넓다. 같은 code 를 두 번 올리면 화면에 같은 줄이 두 번
      //   뜨고, 수를 합치면 실제 건수와도 달라진다. 집합 관계는
      //   `FinalBlocked ⊆ PreviewBlocked` 이므로 "preview 는 통과인데
      //   삭제가 거부되는" 방향은 발생하지 않는다.
      const orphanInterim = await srvCountOrphanMoneyObligations(callerUid);
      if (orphanInterim.orphanApproved > 0) {
        hardBlocks.push({
          type: "INTERIM_SETTLEMENT_UNPROCESSED",
          count: orphanInterim.orphanApproved,
        });
      }
      // [R7-P4.4E.11C.0C.0a.6.2 §6] 같은 helper 가 세는 세 번째 항목이다.
      //   위 `wageCount` 는 `calculated`/`confirmed` 만 본다 — 출근했는데
      //   아직 계산되지 않은 건은 어느 preview blocker 에도 없었다.
      if (orphanInterim.orphanWorkedUncalculated > 0) {
        hardBlocks.push({
          type: "WORKED_WAGE_UNCALCULATED",
          count: orphanInterim.orphanWorkedUncalculated,
        });
      }
      if (toData.confirmedWorkers > 0) {
        hardBlocks.push({type: "CONFIRMED_WORKERS", count: toData.confirmedWorkers});
      }
      if (contractCount > 0) {
        hardBlocks.push({type: "ACTIVE_CONTRACTS", count: contractCount});
      }

      // WARNING 조건
      if (toData.pendingApplicants > 0) {
        warnings.push({type: "PENDING_APPLICANTS", count: toData.pendingApplicants});
      }
      if (toData.emptyActiveTos > 0) {
        warnings.push({type: "ACTIVE_TOS", count: toData.emptyActiveTos});
      }

    } else {
      // USER 역할
      const [unsignedCount, pendingWageCount, confirmedWorkCount, subAdminBizCount] = await Promise.all([
        // 1. 미서명 계약서 — BLOCK
        // VOID/EXPIRED 제외: EXPIRED는 서명 불가 상태이므로 영구 해소 불가능한 BLOCK 방지
        (async () => {
          // [AUD-2 K-1a/b] 탈퇴 관문과 같은 판정(srvContractAwaitsWorkerSignature)
          const snap = await db.collection("employment_contracts")
            .where("workerId", "==", callerUid)
            .get();
          return snap.docs.filter((d) => srvContractAwaitsWorkerSignature(d.data())).length;
        })(),

        // 2. 미확정/미이체 급여 — BLOCK
        // [R7-P4.4E.11C.0C.0a.6.2 §15] 예전에는 warning 이었다. 그런데
        //   계정이 사라지면 그 돈은 **영구히 이체 불가**가 된다 —
        //   stale 판정과 회복 경로가 함께 닫힌다. 서버가 막기로 했으므로
        //   preview 도 같은 canonical 술어를 쓴다.
        //   count() 대신 문서를 보는 이유는 노쇼·결근 0원 건을 빼기
        //   위해서다(`srvIsNonPayableZero`) — 보낼 돈이 없는 건으로
        //   탈퇴를 막으면 해소할 방법이 없다.
        // [INDEX] attendance: (userId ASC, wageStatus ASC) 복합 인덱스 사용
        srvCountWorkerUnpaidPayableWages(callerUid),

        // 3. 진행 중 장기 근무 확정 — WARNING
        // [FIX] 'applicantId' → 'uid' (Firestore 실제 필드명)
        // [FIX] 'type' == 'long_term' → 'isLongTermApplication' == true (인덱스 있음)
        (async () => {
          const snap = await db.collection("applications")
            .where("uid", "==", callerUid)
            .where("status", "==", "CONFIRMED")
            .where("isLongTermApplication", "==", true)
            .get();
          return snap.size;
        })(),

        // 4. 서브관리자 등록 사업장 수 — BLOCK (회원탈퇴 전 서브관리자 직책 해제 필요)
        (async () => {
          const snap = await db.collection("users").doc(callerUid).get();
          const ids = (snap.data()?.subAdminBusinessIds ?? []) as string[];
          return ids.length;
        })(),
      ]);

      // [판정296 · P2] 미서명 계약은 더 이상 탈퇴를 막지 않는다(탈퇴 때 무효 처리) — 같은 유형 이름으로 경고만 알린다.
      if (unsignedCount > 0) {
        warnings.push({type: "UNSIGNED_CONTRACT", count: unsignedCount});
      }
      if (pendingWageCount > 0) {
        hardBlocks.push({type: "PENDING_WAGES", count: pendingWageCount});
      }
      if (confirmedWorkCount > 0) {
        warnings.push({type: "CONFIRMED_WORK", count: confirmedWorkCount});
      }
      if (subAdminBizCount > 0) {
        hardBlocks.push({type: "SUBADMIN_MEMBERSHIP", count: subAdminBizCount});
      }
    }

    return {hardBlocks, warnings};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {srvCleanupInactiveApplicationData};
