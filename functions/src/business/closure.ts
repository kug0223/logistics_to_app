// business/closure.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · business/lifecycle.ts 에서 나눔).
import {onDocumentCreated, onDocumentUpdated} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {
  isLongTermCommitment,
  kstDateNum,
  longTermCommitmentRange,
} from "../commitment_dates";
import {
  srvAppGrantRefs,
  srvLifecycleCancelBulk,
  srvWithdrawInvitesByBusinessEnd,
} from "../common/application";
import {srvActualWorkReasonOf, srvHasActualWorkStarted} from "../common/attendance";
import {checkBusinessLicense, hasValidBusinessLicense} from "../common/business";
import {onCall} from "../common/callable";
import {serializeFirestoreData, srvAckPermanentTriggerError} from "../common/errors";
import {db} from "../common/firebase";
import {srvPersistNotificationWithId} from "../common/notify";
import {ATTENDANCE_NON_WORK_STATUSES, CONFIRMED_STATUSES} from "../common/statuses";
import {srvKstDayStartMs, kstDayKey} from "../common/kst";
import {isSuperAdmin, requireAuth, requireSuperAdmin, srvBizRelationOf} from "../common/guard";
import {
  srvScheduleNotStarted,
  srvNotStartedOnly,
  ARCHIVE_PREVIEW_MAX,
  ARCHIVE_PREVIEW_BUDGET_MS,
  srvArchiveCommitClass,
  srvRejectPendingByBusinessEnd,
  ARCHIVE_PAGE,
  srvHandleGetMyBusiness,
} from "./lifecycle";

/**
 * [ARCHIVE-CASCADE-PAGINATION] 질의를 **문서 id 순서**로 마지막 페이지까지 훑는다.
 *
 *   처리하면서 상태를 바꾸면 그 문서는 질의에서 빠진다. offset·스냅샷 커서였다면 남은 문서의
 *   위치가 당겨져 건너뛸 수 있지만, 여기 커서는 "마지막으로 본 id 뒤"라서 아직 조건에 맞는
 *   문서를 빠뜨리지 않는다(빠진 문서는 이미 처리된 것뿐이다).
 *
 * @param {FirebaseFirestore.Query} base 필터만 걸린 질의(정렬·limit 없음)
 * @param {Function} onPage 페이지 처리
 * @param {{deadlineMs?: number, maxDocs?: number}} opts 시간·건수 상한(넘으면 complete=false)
 * @return {Promise<{scanned: number, complete: boolean}>} 끝까지 읽었는가
 */
async function srvForEachIdPage(
  base: FirebaseFirestore.Query,
  onPage: (docs: FirebaseFirestore.QueryDocumentSnapshot[]) => Promise<void>,
  opts: {deadlineMs?: number; maxDocs?: number} = {}
): Promise<{scanned: number; complete: boolean}> {
  let last: string | null = null;
  let scanned = 0;
  for (;;) {
    if (opts.deadlineMs && Date.now() > opts.deadlineMs) return {scanned, complete: false};
    let q = base.orderBy(admin.firestore.FieldPath.documentId()).limit(ARCHIVE_PAGE);
    if (last) q = q.startAfter(last);
    const snap = await q.get();
    if (snap.empty) return {scanned, complete: true};
    scanned += snap.size;
    await onPage(snap.docs);
    last = snap.docs[snap.docs.length - 1].id;
    if (snap.size < ARCHIVE_PAGE) return {scanned, complete: true};
    if (opts.maxDocs && scanned >= opts.maxDocs) return {scanned, complete: false};
  }
}

/** [ARCHIVE-CASCADE-PAGINATION] 연쇄 결과. */
type SrvArchiveCascadeReport = {
  /** COMPLETE: 남은 것 없음 · NEEDS_ATTENTION: 끝났지만 실근무 계약 대기가 보존됨 · INCOMPLETE: 실패/잔여 */
  state: "COMPLETE" | "NEEDS_ATTENTION" | "INCOMPLETE";
  counts: Record<string, number>;
};

/** 초대 철회로 끝난 지원서인가 — 그 알림은 철회 writer 가 직접 보낸다. */
function srvIsInviteWithdrawnByClosure(d: FirebaseFirestore.DocumentData): boolean {
  const h = d["statusHistory"];
  return Array.isArray(h) && h.some((e) =>
    e && typeof e === "object" && (e as Record<string, unknown>)["action"] === "INVITE_WITHDRAWN_BY_CLOSURE");
}

/** 사업장 종료로 끝난 지원서이고 아직 알림 표식이 없는가. */
function srvNeedsBusinessEndNotice(d: FirebaseFirestore.DocumentData): boolean {
  return d["cancelReason"] === "BUSINESS_DEACTIVATED" &&
    (d["status"] === "REJECTED" || d["status"] === "CANCELED") &&
    d["businessEndNotifiedAt"] == null &&
    !srvIsInviteWithdrawnByClosure(d);
}

/**
 * [ARCHIVE-CASCADE-PAGINATION] 운영 종료 연쇄 본문 — 트리거와 재실행 callable 이 함께 쓴다.
 *
 *   분류 정책은 그대로다(srvArchiveCommitClass 와 같은 결과):
 *     초대 → 철회 · 열린 공고 → CLOSED · 대기 → REJECTED · 시작 전·무근무 확정 계열 → CANCELED
 *     · 보존 근무에 연결되지 않은 미서명 계약 → voided · 위 결과마다 알림 한 번.
 *     실근무 계약 대기·시작 지난 근무는 손대지 않는다.
 *   건마다 트랜잭션에서 현재 상태(와 실근무)를 다시 보고 쓴다 — 다시 실행해도 같은 결과다.
 *   마지막에 남은 것을 **다시 센다**. 처리했어야 할 것이 남아 있으면 INCOMPLETE 다.
 *
 * @param {string} businessId 사업장
 * @return {Promise<SrvArchiveCascadeReport>} 결과
 */
async function srvRunBusinessArchiveCascade(businessId: string): Promise<SrvArchiveCascadeReport> {
  const c: Record<string, number> = {
    invitesWithdrawn: 0, tosClosed: 0, pendingRejected: 0, commitmentsCanceled: 0,
    contractsVoided: 0, notified: 0, failures: 0,
    residualOpenTos: 0, residualPending: 0, residualInvites: 0, residualFutureCommitments: 0,
    residualVoidableContracts: 0, residualUnnotified: 0, preservedWorkedContractPending: 0,
  };
  const fail = (step: string, e: unknown) => {
    c.failures++;
    console.error(`[사업장 비활성화] ${step} 실패 (${businessId}):`, e);
  };
  const apps = db.collection("applications").where("businessId", "==", businessId);
  const ts = admin.firestore.FieldValue.serverTimestamp;

  // 1) 초대 철회 — 한 번에 500건씩 처리하는 기존 writer 를 남은 것이 없을 때까지 부른다.
  try {
    for (let i = 0; i < 100; i++) {
      const n = await srvWithdrawInvitesByBusinessEnd({businessId, reason: "BUSINESS_DEACTIVATED", actor: null});
      c.invitesWithdrawn += n;
      if (n === 0) break;
    }
  } catch (e) {
    fail("초대 철회", e);
  }

  // 1-b) [12-06 감사4 #2] 대기 중인 서브관리자 초대(member_invitations)도 취소 — 위 철회는 근무 초대(applications)만 다룬다.
  //   수락 callable 도 종료 사업장을 거절하지만, 받은 사람 목록에 살아 있는 초대가 남지 않게 정리한다(멱등 · 남은 것이 없을 때까지).
  try {
    for (let i = 0; i < 100; i++) {
      const pend = await db.collection("member_invitations")
        .where("businessId", "==", businessId)
        .where("status", "==", "pending")
        .limit(400).get();
      if (pend.empty) break;
      const b = db.batch();
      for (const d of pend.docs) b.update(d.ref, {status: "cancelled", canceledAt: ts(), cancelReason: "BUSINESS_DEACTIVATED"});
      await b.commit();
      if (pend.size < 400) break;
    }
  } catch (e) {
    fail("서브관리자 초대 취소", e);
  }

  // 2) 열린 공고 → CLOSED
  for (const st of ["ACTIVE", "FULL", "SCHEDULED"]) {
    try {
      await srvForEachIdPage(
        db.collection("tos").where("businessId", "==", businessId).where("status", "==", st),
        async (docs) => {
          const r = await Promise.allSettled(docs.map((t) => t.ref.update({
            status: "CLOSED", closedReason: "BUSINESS_DEACTIVATED", closedAt: ts(),
          })));
          r.forEach((x, k) => x.status === "fulfilled" ? c.tosClosed++ : fail(`공고 ${docs[k].id}`, x.reason));
        });
    } catch (e) {
      fail(`공고 질의(${st})`, e);
    }
  }

  // 3) 대기 지원 → REJECTED (건마다 트랜잭션 재확인)
  try {
    await srvForEachIdPage(apps.where("status", "==", "PENDING"), async (docs) => {
      const r = await srvRejectPendingByBusinessEnd(docs);
      c.pendingRejected += r.done.length;
      c.failures += r.failed;
    });
  } catch (e) {
    fail("대기 지원 질의", e);
  }

  // 4) 확정 계열 — 시작 전만 후보, 트랜잭션 안에서 실근무 재확인(있으면 보존)
  for (const st of ["CONTRACT_PENDING", "CONFIRMED"]) {
    try {
      await srvForEachIdPage(apps.where("status", "==", st), async (docs) => {
        // [판정296 P3 · C1] 취소와 같은 거래에서 열람권 영속 회수 + 실제 좌석 기여 반납.
        const rep = await srvLifecycleCancelBulk(srvNotStartedOnly(docs), {
          status: "CANCELED", cancelReason: "BUSINESS_DEACTIVATED", canceledAt: ts(),
        }, CONFIRMED_STATUSES, {revokeGrants: true, returnSeat: true});
        c.commitmentsCanceled += rep.canceled.length;
        c.failures += rep.failed.length;
      });
    } catch (e) {
      fail(`확정 계열 질의(${st})`, e);
    }
  }

  // 4b) [판정296 정책 P3] 이 보관이 취소한(이전 실행 포함) 관계에 남은 approved 열람권도 회수(재개) — 지원서가 지금도
  //   비활성(활성 상태 아님)일 때만 · 건마다 거래. 실패는 실패로 센다(재실행 대상).
  try {
    await srvForEachIdPage(apps.where("cancelReason", "==", "BUSINESS_DEACTIVATED"), async (docs) => {
      for (const d of docs) {
        try {
          const grantRefs = await srvAppGrantRefs(d.id, d.get("uid"));
          await db.runTransaction(async (tx) => {
            const a = await tx.get(d.ref);
            if (a.exists && [...CONFIRMED_STATUSES, "PENDING", "INVITED"].includes((a.get("status") as string | undefined) ?? "")) return;
            const gs = await tx.getAll(...grantRefs);
            for (const g of gs) {
              if (g.exists && g.get("status") === "approved") {
                tx.update(g.ref, {status: "revoked", revokedAt: ts(), revokeReason: "APPLICATION_CANCELED"});
                c.grantsRevoked = (c.grantsRevoked ?? 0) + 1;
              }
            }
          });
        } catch (e) {
          fail(`열람권 회수 ${d.id}`, e);
        }
      }
    });
  } catch (e) {
    fail("열람권 회수 질의", e);
  }

  // 5) 미서명 계약 — 연결 지원서가 살아 있지 않으면 voided. 연결 지원서를 못 읽으면 보류(실패로 센다).
  //   [SEC-98] 근로기준법 제42조: 계약서 문서는 삭제 금지 — voided 상태로 표시한다.
  //   completed 계약은 질의 대상이 아니다(법정 보존).
  const pendingContracts = db.collection("employment_contracts").where("businessId", "==", businessId)
    .where("status", "in", ["pending_employer", "pending_worker"]);
  const contractLive = async (cd: FirebaseFirestore.QueryDocumentSnapshot): Promise<boolean> => {
    const ids: string[] = Array.isArray(cd.get("applicationIds")) ?
      (cd.get("applicationIds") as string[]) :
      (cd.get("applicationId") ? [cd.get("applicationId") as string] : []);
    if (ids.length === 0) return false;
    const linked = await db.getAll(...ids.map((id) => db.collection("applications").doc(id)));
    return linked.some((a) => a.exists && CONFIRMED_STATUSES.includes(a.get("status") as string));
  };
  try {
    await srvForEachIdPage(pendingContracts, async (docs) => {
      await Promise.all(docs.map(async (cd) => {
        try {
          if (await contractLive(cd)) return;
          await cd.ref.update({status: "voided", voidReason: "BUSINESS_DEACTIVATED", contractVoidedAt: ts()});
          c.contractsVoided++;
        } catch (e) {
          fail(`계약 ${cd.id}`, e);
        }
      }));
    });
  } catch (e) {
    fail("계약 질의", e);
  }

  // 6) 알림 — 위 결과(이번 실행이든 이전 실행이든)마다 한 번. 표식이 없는 건만 보낸다.
  //   알림 id 는 결정적(biz_end_<id>)이라 이미 있으면 ALREADY_EXISTS 로 끝나고, 그때도 표식을 남긴다.
  //   저장 실패는 실패로 센다(재실행 대상). 발송(FCM)은 저장 트리거(onNotificationCreated)의 몫이다.
  try {
    await srvForEachIdPage(apps.where("cancelReason", "==", "BUSINESS_DEACTIVATED"), async (docs) => {
      const todo = docs.filter((d) => srvNeedsBusinessEndNotice(d.data()));
      const ok = new Set([
        ...await srvNotifyPendingEndedByBusiness(todo.filter((d) => d.get("status") === "REJECTED")),
        ...await srvNotifyCommitmentEndedByBusiness(todo.filter((d) => d.get("status") === "CANCELED")),
      ]);
      await Promise.all(todo.map(async (d) => {
        if (!ok.has(d.id)) {
          c.failures++;
          return;
        }
        try {
          await d.ref.update({businessEndNotifiedAt: ts()});
          c.notified++;
        } catch (e) {
          fail(`알림 표식 ${d.id}`, e);
        }
      }));
    });
  } catch (e) {
    fail("알림 질의", e);
  }

  // 7) 다시 센다 — 처리했어야 할 것이 남았으면 완료가 아니다.
  try {
    const cnt = async (q: FirebaseFirestore.Query) => (await q.count().get()).data().count;
    for (const st of ["ACTIVE", "FULL", "SCHEDULED"]) {
      c.residualOpenTos += await cnt(db.collection("tos").where("businessId", "==", businessId).where("status", "==", st));
    }
    c.residualPending = await cnt(apps.where("status", "==", "PENDING"));
    c.residualInvites = await cnt(apps.where("status", "==", "INVITED"));
    const now = Date.now();
    for (const st of ["CONTRACT_PENDING", "CONFIRMED"]) {
      await srvForEachIdPage(apps.where("status", "==", st), async (docs) => {
        for (const a of docs) {
          const d = a.data();
          const needsWork = d["status"] === "CONTRACT_PENDING" || srvScheduleNotStarted(d, now);
          const worked = needsWork ? (await srvHasActualWorkStarted(a.id, d)).started : false;
          const cls = srvArchiveCommitClass(d, worked, now);
          if (cls === "FUTURE_CANCEL") c.residualFutureCommitments++;
          else if (cls === "WORKED_CONTRACT_PENDING") c.preservedWorkedContractPending++;
        }
      });
    }
    await srvForEachIdPage(pendingContracts, async (docs) => {
      for (const cd of docs) if (!(await contractLive(cd))) c.residualVoidableContracts++;
    });
    await srvForEachIdPage(apps.where("cancelReason", "==", "BUSINESS_DEACTIVATED"), async (docs) => {
      c.residualUnnotified += docs.filter((d) => srvNeedsBusinessEndNotice(d.data())).length;
    });
  } catch (e) {
    fail("잔여 확인", e);
  }

  const residual = c.residualOpenTos + c.residualPending + c.residualInvites +
    c.residualFutureCommitments + c.residualVoidableContracts + c.residualUnnotified;
  const state: SrvArchiveCascadeReport["state"] = c.failures > 0 || residual > 0 ? "INCOMPLETE" :
    c.preservedWorkedContractPending > 0 ? "NEEDS_ATTENTION" : "COMPLETE";
  console.log(`[사업장 비활성화] ${state} (${businessId}) ${JSON.stringify(c)}`);
  return {state, counts: c};
}

/**
 * [ARCHIVE-CASCADE-PAGINATION] 연쇄 결과를 사업장 문서에 남긴다 — 운영자가 미완료·주의 상태를
 *   찾고(archiveCascade.state) 다시 실행할 수 있게. 이 쓰기도 onBusinessDeactivated 를 깨우지만,
 *   그 핸들러는 deactivatedAt 이 새로 생긴 변경만 처리하므로 다시 돌지 않는다.
 *
 * @param {string} businessId 사업장
 * @param {SrvArchiveCascadeReport} r 결과
 * @return {Promise<void>}
 */
async function srvRecordArchiveCascade(businessId: string, r: SrvArchiveCascadeReport): Promise<void> {
  try {
    await db.collection("businesses").doc(businessId).update({
      archiveCascade: {state: r.state, counts: r.counts, runAt: admin.firestore.FieldValue.serverTimestamp()},
      archiveCascadeRuns: admin.firestore.FieldValue.increment(1),
    });
  } catch (e) {
    console.error(`[사업장 비활성화] 결과 기록 실패 (${businessId}):`, e);
  }
}

// ═══════════════════════════════════════════════════════════
// 🏢 사업장 비활성화 시 TO·지원서 자동 정리
//
// 트리거: businesses/{businessId} 문서에 deactivatedAt 필드가 새로 추가될 때
// 처리 대상:
//   - 활성 TO (ACTIVE / FULL / SCHEDULED) → CLOSED (closedReason: BUSINESS_DEACTIVATED)
//   - 각 TO의 PENDING 지원서 → REJECTED (cancelReason: BUSINESS_DEACTIVATED)
//   - CONFIRMED / CONTRACT_PENDING 지원서는 급여 데이터 포함 가능 →
//     근로기준법 제42조 3년 보존 의무로 현재 미처리 (TODO: 별도 관리자 정리 워크플로 필요)
//
// 실시간 처리 특성:
//   - Firestore onDocumentUpdated 트리거는 문서 변경 후 통상 1~5초 이내 실행
//   - CF 실행 전 짧은 창(수 초) 동안 CLOSED 전 TO에 새 지원이 접수될 수 있음
//     → 대응: 탈퇴 직후 deactivatedAt 기반으로 UI에서 비활성 사업장 TO 숨김 처리 권장
//   - retry: true → 실패 시 최대 7회 지수 백오프 재시도 (멱등성 보장 필수)
//   - 멱등성 보장: where('status', '==', 'ACTIVE') 조건으로 이미 처리된 TO는 재조회 안 됨
//
// 처리 제한:
//   - Firestore batch: 500건 제한 → BATCH_LIMIT=400으로 여유 확보
//   - 타임아웃: timeoutSeconds=300 (기본 60초 → 5분으로 상향)
//   - whereIn 사용 불가(보안 규칙 충돌) → ACTIVE/FULL/SCHEDULED 각각 별도 쿼리
// ═══════════════════════════════════════════════════════════
export const onBusinessDeactivated = onDocumentUpdated(
  {
    document: "businesses/{businessId}",
    region: "asia-northeast3",
    timeoutSeconds: 300,
    retry: true,
  },
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    const businessId = event.params.businessId;

    // deactivatedAt이 이번 업데이트에서 새로 추가됐을 때만 처리 (멱등성 보장)
    if (!before || !after) return;
    // [BUSINESS-ARCHIVE 정정] 앱이 사업장을 만들 때 `deactivatedAt: null` 을 쓴다
    //   (BusinessModel.toMap). `!== undefined` 비교는 null 을 "이미 비활성"으로 읽어,
    //   앱으로 만든 사업장은 운영 종료해도 이 연쇄가 한 번도 돌지 않았다. null 과
    //   필드 없음을 같은 "활성"으로 본다.
    if (before.deactivatedAt != null || after.deactivatedAt == null) return;

    console.log(`🏢 [사업장 비활성화] 처리 시작: ${businessId}`);

    // [ARCHIVE-CASCADE-PAGINATION] 본문은 srvRunBusinessArchiveCascade 하나다 — 재실행 callable
    //   (callableRetryBusinessArchiveCascade)과 같은 코드를 돈다.
    //   예전 본문은 질의마다 limit 500 을 한 번 읽고 끝냈고(초과분 누락), 단계 실패를 로그만 남기고
    //   정상 종료했다 — retry: true 인데도 플랫폼은 재시도할 이유를 몰랐다.
    //   이제 미완료면 결과를 사업장 문서에 남기고 **던진다**. 같은 이벤트가 다시 오면 처리된 건은
    //   상태가 바뀌어 다시 잡히지 않고, 알림은 지원서 표식(businessEndNotifiedAt)으로 한 번만 간다.
    const cascade = await srvRunBusinessArchiveCascade(businessId);
    await srvRecordArchiveCascade(businessId, cascade);
    if (cascade.state === "INCOMPLETE") {
      throw new Error(`[사업장 비활성화] 미완료 — 재시도: ${businessId} ${JSON.stringify(cascade.counts)}`);
    }

    // [R7-P4.4E.11A §2·§3·§14] 여기서 이미지를 지우지 않는다.
    //
    //   비활성화는 **임시 중단**이다(`isApproved: false`). 영구 삭제가 아니다.
    //   그런데 예전 [MEDIUM-2] 블록은 workType 이미지를 Storage 에서 물리
    //   삭제했다. 결과는 두 가지였다:
    //
    //     ① 재활성화해도 이미지가 돌아오지 않는다. Firestore 포인터는
    //        그대로 남아 있으므로 **dangling pointer** 가 되고, 화면은
    //        "등록됨"인데 파일은 없다. 사용자는 이유 없이 재업로드를
    //        요구받는다 — 중단은 서류를 버리겠다는 뜻이 아니었다.
    //     ② 그 삭제는 Firestore 에 적힌 URL 을 그대로 Admin SDK 로
    //        지웠다. 그 필드는 사업장 관리자가 직접 쓸 수 있으므로
    //        남의 네임스페이스 경로를 적어 두면 비활성화만으로
    //        타인 object 를 지울 수 있었다.
    //
    //   그래서 파괴적 정리는 **영구 삭제(`onBusinessDeleted`)에만** 둔다.
    //   대표·추가·교통·업무유형 이미지와 사업자등록증, 그리고 그 포인터들은
    //   비활성화에서 전부 보존한다.
    //
    //   DEACTIVATE != DELETE — 이 블록을 되살리지 않는다.
  }
);

// ── callableRetryBusinessArchiveCascade ──────────────────────────────────────
// [ARCHIVE-CASCADE-PAGINATION] 운영 종료 연쇄를 다시 실행한다 — 트리거 재시도가 끝났거나
//   (플랫폼 재시도에는 기간 한계가 있다) 연쇄 뒤에 늦게 커밋된 쓰기가 남았을 때의 경로.
//   운영 종료(deactivatedAt)된 사업장에만, 소유자 또는 SUPER_ADMIN 이. 본문은 트리거와 같다.
// Input : { businessId }
// Output: { success, state, counts }
export const callableRetryBusinessArchiveCascade = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 540},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId} = (request.data ?? {}) as {businessId?: string};
    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    const [bizSnap, callerSnap] = await Promise.all([
      db.collection("businesses").doc(businessId).get(),
      db.collection("users").doc(callerUid).get(),
    ]);
    if (!bizSnap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
    const rel = srvBizRelationOf(callerUid, callerSnap.data(), bizSnap.data());
    if (rel !== "superAdmin" && rel !== "owner") {
      throw new HttpsError("permission-denied", "사업장 소유자만 다시 실행할 수 있습니다.");
    }
    if (bizSnap.get("deactivatedAt") == null) {
      throw new HttpsError("failed-precondition", "운영을 종료한 사업장이 아닙니다.");
    }
    const r = await srvRunBusinessArchiveCascade(businessId);
    await srvRecordArchiveCascade(businessId, r);
    return {success: true, state: r.state, counts: r.counts};
  }
);

// ═══════════════════════════════════════════════════════════
// 🏢 사업장 생성 시 자동 승인 처리
// ═══════════════════════════════════════════════════════════
// Trust Boundary Charter: 법적 상태 전이(isApproved) → CF 처리 필수
// settings/system.businessAutoApprove=true(기본)이면 즉시 isApproved:true
// false이면 슈퍼관리자가 수동으로 승인해야 활성화됨
// [server_299 · AUD-9 T4] retry:true — 예전에는 거래 일시 오류·등록증 확인 실패(CHECK_FAILED)를 catch 로 삼켜 정상 종료했다.
//   재시도가 없으니 businessAutoApprove=true · 등록증 정상이어도 자동 승인이 영구 누락됐다(소유자 '다시 확인' 만 남음).
//   이제 일시 오류는 재전파해 같은 이벤트를 다시 실행하고, 영구 오류는 trigger_failures 에 남기고 ACK 한다.
//   정책은 그대로다: 자동 승인 여부·등록증 판정·거래 안 중복 차단 모두 같다. 재시도가 늦게 도착해도 승인 거래는
//   callableRecheckBusinessApproval 과 같이 운영 중지(deactivatedAt)된 사업장을 승인하지 않는다(BA-53 과 같은 꼴).
//   1시간이 넘은 이벤트는 다시 판정하지 않는다 — 기록만 남기고 소유자 '다시 확인' 경로(재평가 callable)에 맡긴다.
const SRV_BIZ_CREATED_MAX_AGE_MS = 60 * 60 * 1000;
export const onBusinessCreated = onDocumentCreated(
  {document: "businesses/{businessId}", region: "asia-northeast3", retry: true},
  async (event) => {
    const data = event.data?.data();
    if (!data) return null;
    const bizId = event.params.businessId;

    try {
      const evAt = typeof event.time === "string" ? Date.parse(event.time) : NaN;
      if (Number.isFinite(evAt) && Date.now() - evAt > SRV_BIZ_CREATED_MAX_AGE_MS) {
        throw new Error("EVENT_TOO_OLD — 자동 승인 재판정 중단");
      }
      const settingsDoc = await db.collection("settings").doc("system").get();
      const autoApprove = settingsDoc.exists
        ? (settingsDoc.data()?.businessAutoApprove as boolean | undefined) ?? true
        : true;  // settings/system 문서 없으면 기본값 자동승인

      if (autoApprove) {
        // [LICENSE-GATE] fake license URL로 자동승인 우회 차단 (P1 fix 2026-09-08)
        // [server_299] '없음(MISSING)'과 '확인 못 함(CHECK_FAILED)'을 나눈다 — 확인 못 함은 일시 오류로 재시도한다.
        const licenseCheck = await checkBusinessLicense(bizId, data);
        if (licenseCheck === "CHECK_FAILED") {
          throw Object.assign(new Error("LICENSE_CHECK_FAILED UNAVAILABLE"), {code: 14});
        }
        if (licenseCheck !== "VALID") {
          console.warn(`[onBusinessCreated] 유효한 사업자등록증 없음 — 자동 승인 보류: ${bizId}`);
          // isApproved remains false; SUPER_ADMIN 수동 승인 + 실제 증빙 업로드 필요
        } else {
          // [MEDIUM-02-FIX] at-least-once 재시도로 approvedAt 타임스탬프 중복 기록 방지
          // 트랜잭션으로 isApproved 상태를 원자적으로 확인 후 갱신
          await db.runTransaction(async (tx) => {
            const fresh = await tx.get(event.data!.ref);
            if (fresh.data()?.isApproved === true) return;  // 이미 승인됨 — 중복 실행 차단
            if (fresh.data()?.deactivatedAt) return;  // [server_299] 운영 중지된 사업장은 승인하지 않는다(재평가 callable 과 같음)
            tx.update(event.data!.ref, {
              isApproved: true,
              approvedAt: Timestamp.now(),
              approvedBy: "system_auto",
            });
          });
          console.log(`[onBusinessCreated] 자동 승인 완료: ${bizId}`);
        }
      } else {
        console.log(`[onBusinessCreated] 수동 승인 대기: ${bizId}`);
      }
    } catch (e) {
      console.error("[onBusinessCreated] 승인 처리 실패:", e);
      const tooOld = String((e as Error)?.message ?? "").startsWith("EVENT_TOO_OLD");
      await srvAckPermanentTriggerError("onBusinessCreated", bizId, e,
        {businessId: bizId, recovery: tooOld ? "소유자 '다시 확인'(승인 재평가 callable) · 오래된 이벤트" :
          "소유자 '다시 확인'(승인 재평가 callable) 또는 SUPER_ADMIN 수동 승인"});
    }

    return null;
  }
);

// ═══════════════════════════════════════════════════════════
// 🏢 내 사업장 목록 조회 (adminIds arrayContains — list 권한 불필요)
// ═══════════════════════════════════════════════════════════
export const callableGetMyBusiness = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetMyBusiness
);

// ─────────────────────────────────────────────────────────────────────────────
/**
 * [BUSINESS-ARCHIVE] 사업장 비활성화로 취소된 확정 근무를 근로자에게 알린다.
 *
 *   이전에는 상태만 CANCELED/BUSINESS_DEACTIVATED 로 바뀌고 근로자는 몰랐다.
 *   알림 id 는 결정적(`biz_end_<applicationId>`)이라 트리거 재시도에도 한 번만 남는다.
 *   실근무가 있어 보존된 건(srvLifecycleCancelBulk 의 preserved)은 대상이 아니다.
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} canceled 취소된 지원서
 * @return {Promise<string[]>} 알림이 저장됐거나 이미 있는 지원서 id(실패는 빠진다)
 */
async function srvNotifyCommitmentEndedByBusiness(
  canceled: FirebaseFirestore.QueryDocumentSnapshot[]
): Promise<string[]> {
  const ok: string[] = [];
  await Promise.allSettled(canceled.map(async (d) => {
    const uid = d.get("uid") as string | undefined;
    if (!uid) {
      ok.push(d.id); // 받을 사람이 없다 — 다시 시도할 일이 아니다
      return;
    }
    const title = (d.get("toTitle") as string | undefined) ?? "근무";
    const wd = d.get("workDate") as admin.firestore.Timestamp | undefined;
    const dateLabel = wd && typeof wd.toMillis === "function" ?
      kstDayKey(wd).slice(5, 10).replace("-", "/") + " " :
      "";
    try {
      await srvPersistNotificationWithId(uid, `biz_end_${d.id}`, {
        userId: uid,
        // [BUSINESS-ARCHIVE] 기존 type 을 쓴다 — 새 type 은 구·현 앱 파서가 몰라
        //   other 로 떨어지고 눌러도 아무 데도 가지 않는다(notification_type_locator_parity).
        //   사건도 같다: 사업장 쪽이 확정 근무를 취소했다.
        type: "confirmationCanceled",
        title: "확정된 근무가 취소되었습니다",
        body: `사업장 운영이 중단되어 ${dateLabel}'${title}' 근무가 취소되었습니다.`,
        data: {applicationId: d.id, businessId: d.get("businessId"),
          action: "applicationDetail", reason: "BUSINESS_DEACTIVATED"},
        category: "personal",
        isRead: false,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        readAt: null,
      });
      ok.push(d.id);
    } catch (e) {
      if ((e as {code?: number})?.code === 6) ok.push(d.id); // 이미 있다 — 한 번만
      else {
        console.error(`[사업장 비활성화] 근로자 알림 실패 ${d.id}:`, e);
      }
    }
  }));
  return ok;
}

/**
 * [BUSINESS-ARCHIVE] 사업장 비활성화로 마감된 **대기 지원**을 지원자에게 알린다.
 *
 *   쓰기가 실제로 반영된 건(지금 REJECTED/BUSINESS_DEACTIVATED)만 알린다 — 배치 실패
 *   뒤 개별 갱신이 실패한 건에 "마감됐다"고 말하지 않는다. id 는 결정적이다.
 *   type 은 앱이 이미 아는 applicationRejected(지원 결과 화면으로 간다).
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} pending 처리 대상이던 대기 지원서
 * @return {Promise<string[]>} 알림이 저장됐거나 이미 있는 지원서 id(실패는 빠진다)
 */
async function srvNotifyPendingEndedByBusiness(
  pending: FirebaseFirestore.QueryDocumentSnapshot[]
): Promise<string[]> {
  const ok: string[] = [];
  await Promise.allSettled(pending.map(async (d) => {
    const uid = d.get("uid") as string | undefined;
    if (!uid) {
      ok.push(d.id); // 받을 사람이 없다 — 다시 시도할 일이 아니다
      return;
    }
    const now = await d.ref.get();
    if (now.get("status") !== "REJECTED" || now.get("cancelReason") !== "BUSINESS_DEACTIVATED") return;
    const title = (d.get("toTitle") as string | undefined) ?? "근무";
    const wd = d.get("workDate") as admin.firestore.Timestamp | undefined;
    const dateLabel = wd && typeof wd.toMillis === "function" ?
      kstDayKey(wd).slice(5, 10).replace("-", "/") + " " :
      "";
    try {
      await srvPersistNotificationWithId(uid, `biz_end_${d.id}`, {
        userId: uid,
        type: "applicationRejected",
        title: "지원이 마감되었습니다",
        body: `사업장 운영이 중단되어 ${dateLabel}'${title}' 지원이 마감되었습니다.`,
        data: {applicationId: d.id, businessId: d.get("businessId"),
          action: "applicationDetail", reason: "BUSINESS_DEACTIVATED"},
        category: "personal",
        isRead: false,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        readAt: null,
      });
      ok.push(d.id);
    } catch (e) {
      if ((e as {code?: number})?.code === 6) ok.push(d.id); // 이미 있다 — 한 번만
      else {
        console.error(`[사업장 비활성화] 대기 지원 알림 실패 ${d.id}:`, e);
      }
    }
  }));
  return ok;
}

/**
 * [BUSINESS-ARCHIVE] 운영 종료 확인 화면의 사전 조회 — onBusinessDeactivated 가 할 일을
 * **같은 술어로** 센다(쓰기 없음).
 *
 *   ── 사전 해결 필수(하나라도 있으면 callableArchiveOwnBusiness 가 종료하지 않는다) ──
 *   inProgressShifts    출근만 있고 퇴근이 없는 어제·오늘 근태 — 퇴근 처리 후 종료
 *   ongoingLongTerm     이미 시작했고 끝나지 않은 장기 근무 — 종료 정책이 없어 일괄
 *                       취소하지 않는다. 기존 해지·퇴사 경로로 먼저 끝내야 한다
 *   contractPendingWorked 실근무(출근·정산)가 있는 계약 대기 — 종료 뒤에는 확정·취소·서명이
 *                       모두 막힌다. 종료 전에 계약 서명으로 확정해야 한다
 *   ── 종료 과정에서 기록을 남기며 처리(onBusinessDeactivated) ──
 *   openPostings        ACTIVE/FULL/SCHEDULED 공고 → CLOSED(BUSINESS_DEACTIVATED)
 *   pendingApplications 사업장의 모든 대기 지원(마감·만료 공고 포함) → REJECTED + 알림
 *   invites             INVITED → CANCELED(BUSINESS_DEACTIVATED, 철회 이력) + 알림
 *   futureConfirmed     예정 시작 전·실근무 없는 확정·계약 대기(모든 공고) → CANCELED + 알림
 *   contractsVoided     취소되는 근무에만 연결된 미서명 계약 → voided
 *   ── 종료 후 보존·처리(급여 탭·계약 관리에서 계속) ──
 *   keptStarted         예정 시작이 지난 단기·끝난 장기 확정 → 유지
 *   contractsKept       유지되는 근무의 미서명 계약 → 유지(서명 가능)
 *   unpaidWages · workedUncalculated · interimPending · interimApproved
 *                       미지급·계산 전 급여, 대기·승인 정산 → 그대로(소유자 탈퇴는 막힌다)
 *
 *   각 질의는 limit 1000 — 넘으면 truncated=true 이고 종료를 막는다.
 *   트리거와 같은 범위: 공고·대기·계약 대기·확정·초대·계약 모두 사업장 전체를 id 페이지로 끝까지
 *   (ARCHIVE_PREVIEW_MAX·시간 예산을 넘으면 truncated). canArchive = 사전 해결 항목이 0 이고 끝까지 셌다.
 *
 * @param {string} businessId 사업장
 * @return {Promise<Record<string, number | boolean>>} 건수
 */
async function srvArchivePreview(businessId: string): Promise<Record<string, number | boolean>> {
  const LIM = 1000;
  const now = Date.now();
  const todayNum = kstDateNum(new Date(now));
  const todayStart = admin.firestore.Timestamp.fromMillis(srvKstDayStartMs(now));
  const yesterdayStart = admin.firestore.Timestamp.fromMillis(srvKstDayStartMs(now) - 86400000);
  // [ARCHIVE-CASCADE-PAGINATION] 공고·지원서·계약·초대는 연쇄(srvRunBusinessArchiveCascade)와 **같은
  //   질의를 같은 id 페이지로** 끝까지 센다. 예전에는 질의마다 상한 한 번(500·1000)이었고 연쇄도
  //   500건만 처리했다. 시간(ARCHIVE_PREVIEW_BUDGET_MS)이나 건수(ARCHIVE_PREVIEW_MAX) 안에 끝까지
  //   읽지 못하면 truncated → canArchive=false — 끝까지 판정하지 못한 채 쓰기를 시작하지 않는다.
  const deadlineMs = now + ARCHIVE_PREVIEW_BUDGET_MS;
  let truncated = false;
  const scan = async (q: FirebaseFirestore.Query): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> => {
    const out: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    const r = await srvForEachIdPage(q, async (docs) => {
      out.push(...docs);
    }, {deadlineMs, maxDocs: ARCHIVE_PREVIEW_MAX});
    if (!r.complete) truncated = true;
    return out;
  };
  const apps = db.collection("applications").where("businessId", "==", businessId);
  const [openTos, confirmedDocs, invitedDocs, pendingDocs, cpDocs, contractDocs] = await Promise.all([
    scan(db.collection("tos").where("businessId", "==", businessId)
      .where("status", "in", ["ACTIVE", "FULL", "SCHEDULED"])),
    scan(apps.where("status", "==", "CONFIRMED")),
    scan(apps.where("status", "==", "INVITED")),
    scan(apps.where("status", "==", "PENDING")),
    scan(apps.where("status", "==", "CONTRACT_PENDING")),
    scan(db.collection("employment_contracts").where("businessId", "==", businessId)
      .where("status", "in", ["pending_employer", "pending_worker"])),
  ]);
  const [recentAtt, calcCnt, confCnt, pendPast, interimPend, interimAppr] = await Promise.all([
    // 진행 중 출근 — 어제·오늘 근무일 중 출근만 있고 퇴근이 없는 기록(야간 교대 포함)
    db.collection("attendance").where("businessId", "==", businessId)
      .where("workDate", ">=", yesterdayStart).limit(LIM).get(),
    db.collection("attendance").where("businessId", "==", businessId)
      .where("wageStatus", "==", "calculated").count().get(),
    db.collection("attendance").where("businessId", "==", businessId)
      .where("wageStatus", "==", "confirmed").count().get(),
    db.collection("attendance").where("businessId", "==", businessId)
      .where("wageStatus", "==", "pending").where("workDate", "<=", todayStart)
      .select("status", "checkIn", "wageStatus").limit(LIM).get(),
    db.collection("interim_settlement_requests").where("businessId", "==", businessId)
      .where("status", "==", "PENDING").count().get(),
    db.collection("interim_settlement_requests").where("businessId", "==", businessId)
      .where("status", "==", "APPROVED").count().get(),
  ]);
  if (recentAtt.size >= LIM || pendPast.size >= LIM) truncated = true;
  // 연쇄는 삭제 표시된 공고도 같은 질의로 닫는다 — 같은 수를 센다.
  const openToCount = openTos.length;
  const pending = pendingDocs.length;
  // 확정 계열 분류 — 연쇄와 같은 한 벌(srvArchiveCommitClass).
  //   실근무는 판정에 영향이 있는 건(시작 전, 또는 계약 대기)만 읽는다.
  let futureConfirmed = 0;
  let ongoingLongTerm = 0;
  let keptStarted = 0;
  let contractPendingWorked = 0;
  const keptIds = new Set<string>();
  for (const a of [...confirmedDocs, ...cpDocs]) {
    if (Date.now() > deadlineMs) {
      truncated = true;
      break;
    }
    const d = a.data();
    const needsWork = d["status"] === "CONTRACT_PENDING" || srvScheduleNotStarted(d, now);
    const worked = needsWork ? (await srvHasActualWorkStarted(a.id, d)).started : false;
    const cls = srvArchiveCommitClass(d, worked, now);
    if (cls === "FUTURE_CANCEL") {
      futureConfirmed++;
      continue;
    }
    keptIds.add(a.id);
    if (cls === "WORKED_CONTRACT_PENDING") {
      contractPendingWorked++;
    } else if (isLongTermCommitment(d as Record<string, unknown>) &&
        longTermCommitmentRange(d as Record<string, unknown>).endNum >= todayNum) {
      ongoingLongTerm++;
    } else {
      keptStarted++;
    }
  }
  const inProgressShifts = recentAtt.docs.filter((x) => x.get("checkIn") != null &&
    x.get("checkOut") == null &&
    !ATTENDANCE_NON_WORK_STATUSES.includes(x.get("status") as string)).length;
  let workedUncalculated = 0;
  for (const x of pendPast.docs) if (srvActualWorkReasonOf(x.data())) workedUncalculated++;
  // 미서명 계약 — 유지되는 근무에 연결되면 남고(서명 가능), 아니면 무효 처리된다
  let contractsVoided = 0;
  let contractsKept = 0;
  for (const c of contractDocs) {
    const ids: string[] = Array.isArray(c.get("applicationIds")) ?
      (c.get("applicationIds") as string[]) :
      (c.get("applicationId") ? [c.get("applicationId") as string] : []);
    if (ids.some((id) => keptIds.has(id))) contractsKept++;
    else contractsVoided++;
  }
  const out: Record<string, number | boolean> = {
    // 사전 해결 필수(있으면 종료를 막는다)
    inProgressShifts,
    ongoingLongTerm,
    contractPendingWorked,
    // 종료 과정에서 기록을 남기며 처리
    openPostings: openToCount,
    pendingApplications: pending,
    invites: invitedDocs.length,
    futureConfirmed,
    contractsVoided,
    // 종료 후 보존·처리
    keptStarted,
    contractsKept,
    unpaidWages: calcCnt.data().count + confCnt.data().count,
    workedUncalculated,
    interimPending: interimPend.data().count,
    interimApproved: interimAppr.data().count,
    truncated,
  };
  out.canArchive = !srvArchiveBlocked(out);
  return out;
}

/**
 * [BUSINESS-ARCHIVE] 사전 해결 없이는 종료할 수 없는 항목이 있는가.
 * 상한을 넘으면(truncated) 건수를 믿을 수 없으므로 막는다.
 *
 * @param {Record<string, number | boolean>} p 사전 조회
 * @return {boolean} 막아야 하면 true
 */
function srvArchiveBlocked(p: Record<string, number | boolean>): boolean {
  return (p.inProgressShifts as number) > 0 || (p.ongoingLongTerm as number) > 0 ||
    (p.contractPendingWorked as number) > 0 ||
    p.truncated === true;
}

/**
 * [BUSINESS-ARCHIVE] 화면이 본 사전 조회와 지금 원장이 같은가(모든 건수).
 *
 * @param {unknown} expected 앱이 보낸 사전 조회
 * @param {Record<string, number | boolean>} now 지금 다시 센 결과
 * @return {boolean} 같으면 true
 */
function srvArchivePreviewSame(
  expected: unknown, now: Record<string, number | boolean>
): boolean {
  if (!expected || typeof expected !== "object") return false;
  const e = expected as Record<string, unknown>;
  return Object.keys(now).every((k) => e[k] === now[k]);
}

// ── callableArchiveOwnBusiness ────────────────────────────────────────────────
// [BUSINESS-ARCHIVE 2026-10-16] 사업장 소유자의 "사업장 운영 종료" — 비활성화·보관.
//
//   이전의 사업장 "삭제"는 앱이 사업장 문서를 직접 지웠고, onBusinessDeleted 가
//   공고를 하드 삭제해 모든 지원서(확정·실근무 포함)와 중간정산·급여 변경 이력까지
//   지웠다. 이제 사용자 행동은 이 callable 하나다 — 기록은 지우지 않고 비활성화한다.
//   후속은 onBusinessDeactivated 가 맡는다(감사 가능한 상태 전이):
//     공고 CLOSED/BUSINESS_DEACTIVATED · 대기 지원 REJECTED · 확정 CANCELED(실근무 보존)
//     · 미서명 계약 voided · 초대 철회 · 근로자 알림.
//   되돌리기는 SUPER_ADMIN 의 callableManageBusiness(reactivate)다.
// Input : { businessId }
// Output: { success, alreadyArchived? }
export const callableArchiveOwnBusiness = onCall(
  // [ARCHIVE-CASCADE-PAGINATION] 사전 조회가 끝까지 페이지를 센다 — 기본 60초로는 부족할 수 있다.
  {region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 300},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, preview} = (request.data ?? {}) as {businessId?: string; preview?: boolean};
    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    const bizRef = db.collection("businesses").doc(businessId);
    // [BUSINESS-ARCHIVE] 확인 화면용 사전 조회 — 쓰지 않는다. 실패는 그대로 던진다
    //   (앱은 실패를 0건으로 보이지 않고 실행을 막는다).
    if (preview === true) {
      const bizSnap = await bizRef.get();
      if (!bizSnap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
      if (bizSnap.get("ownerId") !== callerUid) {
        throw new HttpsError("permission-denied", "사업장 소유자만 운영을 종료할 수 있습니다.");
      }
      return {success: true, preview: await srvArchivePreview(businessId),
        alreadyArchived: bizSnap.get("deactivatedAt") != null};
    }
    // [BUSINESS-ARCHIVE] 실행 직전 원장을 **다시** 센다. 화면이 본 사전 조회와 다르거나,
    //   사전 해결 항목(진행 중 출근·진행 중 장기 근무·상한 초과)이 있으면 종료하지 않고
    //   새 결과를 돌려준다. 다시 세지 못하면(질의 실패) 그대로 throw — 종료하지 않는다.
    const pre = await bizRef.get();
    if (!pre.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
    if (pre.get("ownerId") !== callerUid) {
      throw new HttpsError("permission-denied", "사업장 소유자만 운영을 종료할 수 있습니다.");
    }
    if (pre.get("deactivatedAt") != null) return {success: true, alreadyArchived: true};
    const fresh = await srvArchivePreview(businessId);
    if (srvArchiveBlocked(fresh)) {
      throw new HttpsError("failed-precondition",
        "운영을 종료하기 전에 먼저 정리해야 할 근무가 있습니다.",
        {code: "ARCHIVE_BLOCKED", preview: fresh});
    }
    const {expected} = (request.data ?? {}) as {expected?: unknown};
    if (!srvArchivePreviewSame(expected, fresh)) {
      throw new HttpsError("failed-precondition",
        "확인하신 뒤 정리 대상이 바뀌었습니다. 새 결과를 확인해 주세요.",
        {code: "ARCHIVE_PREVIEW_CHANGED", preview: fresh});
    }
    const result = await db.runTransaction(async (tx) => {
      const snap = await tx.get(bizRef);
      if (!snap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
      const d = snap.data()!;
      // 공동 관리자·SubAdmin 이 아니라 **소유자**만 — 이전 삭제 rules 와 같은 주체.
      if (srvBizRelationOf(callerUid, undefined, d) !== "owner") {
        throw new HttpsError("permission-denied", "사업장 소유자만 운영을 종료할 수 있습니다.");
      }
      if (d["deactivatedAt"] != null) return {success: true, alreadyArchived: true};
      tx.update(bizRef, {
        isApproved: false,
        deactivatedAt: admin.firestore.FieldValue.serverTimestamp(),
        deactivatedBy: callerUid,
        archivedAt: admin.firestore.FieldValue.serverTimestamp(),
        archivedBy: callerUid,
        archiveReason: "OWNER_CLOSED",
      });
      return {success: true};
    });
    return result;
  }
);

// [V9-FIX] callableManageBusiness
//   슈퍼어드민 전용 사업장 상태 관리 (승인/비활성화/재활성화)
//   Trust Boundary Charter: 법적 상태 전이(isApproved) + 감사 추적 필드(*By) CF 전용
// ─────────────────────────────────────────────────────────────────────────────
export const callableManageBusiness = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20, timeoutSeconds: 60},
  async (request) => {
    const callerUid = requireAuth(request);

    const {action, businessId} = request.data as {action: string; businessId: string};

    if (!businessId || typeof businessId !== "string" || businessId.trim() === "") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!["approve", "deactivate", "reactivate"].includes(action)) {
      throw new HttpsError("invalid-argument", "유효하지 않은 action입니다. (approve|deactivate|reactivate)");
    }

    // 슈퍼어드민 권한 검증
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.", {missingMessage: "호출자 정보를 찾을 수 없습니다."});

    const bizRef = db.collection("businesses").doc(businessId);
    const bizSnap = await bizRef.get();
    if (!bizSnap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");

    // [BA-53] 승인은 운영 재개가 아니다 · 반복 승인은 새 사건이 아니다(승인 시각·승인자를 덮어쓰지 않는다) ·
    //   SA 가 검토한 값(사업자등록증 URL·사업자번호·사업장명)이 그 사이 바뀌었으면 승인하지 않는다(expected 를 보낸 새 앱만).
    if (action === "approve") {
        const cur: Record<string, any> = bizSnap.data() ?? {};
        if (cur.deactivatedAt != null)
            throw new HttpsError("failed-precondition", "운영이 중지된 사업장입니다. 운영 재개는 재활성화로 처리해 주세요.", { code: "BUSINESS_DEACTIVATED" });
        if (cur.isApproved === true)
            return { success: true, alreadyApproved: true };
        const expected = (request.data as {expected?: unknown})?.expected;
        const reviewKey = (d: Record<string, any>) => ({ licenseUrl: d.businessLicenseImageUrl ?? null, businessNumber: d.businessNumber ?? null, name: d.name ?? null });
        const changedOf = (a: Record<string, any>, b: Record<string, any>) => [["licenseUrl", "사업자등록증"], ["businessNumber", "사업자번호"], ["name", "사업장명"]]
            .filter(([k]) => (a[k] ?? null) !== (b[k] ?? null)).map(([, label]) => label);
        if (expected !== undefined && expected !== null) {
            if (typeof expected !== "object")
                throw new HttpsError("invalid-argument", "expected 형식이 올바르지 않습니다.");
            const changed = changedOf(reviewKey(cur), expected);
            if (changed.length)
                throw new HttpsError("failed-precondition", `검토하신 뒤 ${changed.join("·")} 정보가 바뀌었습니다. 목록을 다시 불러와 확인한 뒤 승인해 주세요.`, { code: "REVIEW_STALE", changed });
        }
        // [LICENSE-GATE] 실제 Storage 사업자등록증 존재 확인 후 승인 (P1 fix 2026-09-08)
        const licenseValid = await hasValidBusinessLicense(businessId, cur);
        if (!licenseValid) {
            throw new HttpsError("failed-precondition", "사업자등록증이 등록되지 않았거나 유효하지 않습니다. 실제 파일이 업로드된 후 승인해 주세요.");
        }
        // 확인(위)과 쓰기 사이의 변경 — 같은 값인지 트랜잭션에서 다시 본다.
        const result = await db.runTransaction(async (tx) => {
            const fresh: Record<string, any> = (await tx.get(bizRef)).data() ?? {};
            if (fresh.deactivatedAt != null)
                throw new HttpsError("failed-precondition", "운영이 중지된 사업장입니다. 운영 재개는 재활성화로 처리해 주세요.", { code: "BUSINESS_DEACTIVATED" });
            if (fresh.isApproved === true)
                return { success: true, alreadyApproved: true };
            const changed = changedOf(reviewKey(fresh), reviewKey(cur));
            if (changed.length)
                throw new HttpsError("failed-precondition", `확인하는 사이 ${changed.join("·")} 정보가 바뀌었습니다. 목록을 다시 불러와 확인한 뒤 승인해 주세요.`, { code: "REVIEW_STALE", changed });
            tx.update(bizRef, { isApproved: true, approvedAt: admin.firestore.FieldValue.serverTimestamp(), approvedBy: callerUid });
            return { success: true };
        });
        console.log(`✅ [callableManageBusiness] action=approve businessId=${businessId} by=${callerUid}`);
        return result;
    }
    // [SA-DEACT.50 재사용 — 승인 우회 방어만] 비활성이 아닌 사업장의 재활성은 승인(등록증 확인)을 건너뛰는 길이 되므로 막는다.
    if (action === "reactivate" && (bizSnap.data() ?? {}).deactivatedAt == null) {
        if ((bizSnap.data() ?? {}).isApproved === true)
            return { success: true, alreadyActive: true };
        throw new HttpsError("failed-precondition", "비활성화된 사업장이 아닙니다. 승인 대기 사업장은 승인으로 처리해 주세요.");
    }
    // [12-06 감사10 A10-04] 비활성·재활성을 같은 거래에서 판정한다.
    //   · 비활성 반복 = 새 사건 아님(비활성 시각·처리자를 덮어쓰지 않고 alreadyDeactivated) — 화면은 이 값을 이미 읽는다.
    //   · 재활성 = 승인된 적이 있는 사업장만 승인 상태로. 예전에는 늘 isApproved: true 라, 승인 전(대기)에 비활성된
    //     사업장이 재활성만으로 등록증 확인 없이 승인됐다(위 '승인 우회 방어'의 남은 구멍).
    //     판단 근거 = approvedAt — 모든 승인 경로(수동·자동·재평가)가 남기고, 비활성이 지우지 않으며, 사업장 관리자는
    //     rules 로 쓸 수 없다(새 필드를 두면 거부 목록 rules 에 빠져 소유자가 직접 쓸 수 있으므로 두지 않는다).
    const result = await db.runTransaction(async (tx) => {
      const fresh: Record<string, any> = (await tx.get(bizRef)).data() ?? {};
      if (action === "deactivate") {
        if (fresh.deactivatedAt != null) return {success: true, alreadyDeactivated: true};
        tx.update(bizRef, {
          isApproved: false,
          deactivatedAt: admin.firestore.FieldValue.serverTimestamp(),
          deactivatedBy: callerUid,
        });
        return {success: true};
      }
      // reactivate
      if (fresh.deactivatedAt == null) {
        if (fresh.isApproved === true) return {success: true, alreadyActive: true};
        throw new HttpsError("failed-precondition", "비활성화된 사업장이 아닙니다. 승인 대기 사업장은 승인으로 처리해 주세요.");
      }
      const wasApproved = fresh.approvedAt != null;
      tx.update(bizRef, {
        isApproved: wasApproved,
        deactivatedAt: admin.firestore.FieldValue.delete(),
        deactivatedBy: admin.firestore.FieldValue.delete(),
        reactivatedAt: admin.firestore.FieldValue.serverTimestamp(),
        reactivatedBy: callerUid,
      });
      return wasApproved ? {success: true} : {success: true, returnedToPending: true};
    });
    console.log(`✅ [callableManageBusiness] action=${action} businessId=${businessId} by=${callerUid}`);
    return result;
  }
);

// ─────────────────────────────────────────────────────────────────────────────
// [APPROVAL-RECOVERY] callableRecheckBusinessApproval
//
// 문제: 자동 승인은 onBusinessCreated 1회만 실행된다. 그 순간 Storage API가
//   일시적으로 실패하면 hasValidBusinessLicense가 fail-closed로 false를 반환하고,
//   트리거는 catch 후 종료한다. 재평가 트리거가 없으므로 사업자등록증이 정상
//   존재하고 businessAutoApprove=true인데도 isApproved=false가 영구 고착된다.
//   UI는 이를 정상 수동 승인 대기처럼 보여주어 사용자가 스스로 벗어날 수 없다.
//
// 이 callable은 **새로운 승인 권한이 아니라 자동 승인 정책의 재평가 경로**다.
//   · settings/system.businessAutoApprove 를 서버가 다시 읽는다
//   · 사업자등록증을 동일한 canonical 검증(Storage object 존재)으로 다시 확인한다
//   · 위 둘을 통과할 때만 승인한다 — 클라이언트가 보낸 값은 신뢰하지 않는다
//   · businessAutoApprove=false면 절대 self-approve 하지 않는다
//
// 호출자 개시(사용자가 "다시 확인"을 누를 때)로만 실행된다.
// 자동 재시도·스케줄러·업데이트 트리거를 추가하지 않는다.
// ─────────────────────────────────────────────────────────────────────────────
export const callableRecheckBusinessApproval = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId} = request.data as {businessId?: unknown};
    if (!businessId || typeof businessId !== "string" || businessId.trim() === "") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    const bizRef = db.collection("businesses").doc(businessId);
    const [callerSnap, bizSnap] = await Promise.all([
      db.collection("users").doc(callerUid).get(),
      bizRef.get(),
    ]);
    if (!bizSnap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");

    const callerData = callerSnap.data();
    const bizData = bizSnap.data();
    if (!isSuperAdmin(callerData)) {
      // [HIGH-AUTH] assertBizAdmin과 동일 — pending 계정 차단
      const accountStatus = callerData?.accountStatus as string | undefined;
      if (accountStatus !== undefined && accountStatus !== "active") {
        throw new HttpsError("permission-denied", "계정 승인 대기 중입니다. 승인 후 이용 가능합니다.");
      }
      // 소유자만 재평가할 수 있다. assertBizAdmin은 adminIds·subAdminBusinessIds까지
      // 인정하므로 여기서는 쓰지 않는다 — SUB_ADMIN에게 사업장 승인 상태를 바꿀
      // 경로를 열어주지 않기 위해서다.
      if (srvBizRelationOf(callerUid, callerData, bizData) !== "owner") {
        throw new HttpsError("permission-denied", "사업장 소유자만 승인 상태를 다시 확인할 수 있습니다.");
      }
    }

    // 1. 이미 승인됨 — 반복 호출 안전
    if (bizData?.isApproved === true) {
      return {status: "ALREADY_APPROVED", isApproved: true};
    }

    // 2. 비활성화된 사업장은 자가 복구 대상이 아니다 (SUPER_ADMIN reactivate 경로 유지)
    if (bizData?.deactivatedAt) {
      return {status: "AWAITING_MANUAL_REVIEW", isApproved: false};
    }

    // 3. 자동 승인 정책을 서버가 다시 읽는다 — 클라이언트 값 신뢰 금지
    const settingsDoc = await db.collection("settings").doc("system").get();
    const autoApprove = settingsDoc.exists
      ? (settingsDoc.data()?.businessAutoApprove as boolean | undefined) ?? true
      : true; // settings/system 문서 없으면 onBusinessCreated와 동일 기본값
    if (!autoApprove) {
      // 수동 승인 정책 — 재확인으로 우회할 수 없다.
      return {status: "AWAITING_MANUAL_REVIEW", isApproved: false};
    }

    // 4. 사업자등록증 재검증 (Storage object 존재) — Firestore 쓰기 이전에 수행
    const licenseCheck = await checkBusinessLicense(businessId, bizData);
    if (licenseCheck === "CHECK_FAILED") {
      // 판정 자체를 못 했다 — "등록증 없음"으로 단정하지 않는다.
      console.warn(`[recheckBusinessApproval] license 확인 실패(일시적 가능): ${businessId}`);
      return {status: "TEMPORARY_CHECK_FAILED", isApproved: false};
    }
    if (licenseCheck === "MISSING") {
      return {status: "LICENSE_NOT_READY", isApproved: false};
    }

    // 5. 승인 — onBusinessCreated와 동일한 트랜잭션 패턴으로 approvedAt 중복 기록 방지.
    //    Storage 검증은 위에서 끝났으므로 트랜잭션 콜백 안에 외부 호출이 없다.
    let stoppedByDeactivation = false; // [BA-53]
    await db.runTransaction(async (tx) => {
      const fresh = await tx.get(bizRef);
      if (fresh.data()?.isApproved === true) return; // 경합 — 이미 승인됨
      // [BA-53] 위 확인(트랜잭션 밖) 뒤 운영 중지가 커밋됐으면 승인하지 않는다.
      if (fresh.data()?.deactivatedAt) { stoppedByDeactivation = true; return; }
      tx.update(bizRef, {
        isApproved: true,
        approvedAt: Timestamp.now(),
        approvedBy: "system_auto_recheck",
      });
    });
    if (stoppedByDeactivation) return { status: "AWAITING_MANUAL_REVIEW", isApproved: false };
    console.log(`✅ [recheckBusinessApproval] 승인 완료: ${businessId} by=${callerUid}`);
    return {status: "APPROVED", isApproved: true};
  }
);

// ─── callableGetAllBusinesses ────────────────────────────────────────────────
// [SA-01-CF] 슈퍼어드민 전용 사업장 목록 조회 — Admin SDK로 rate limiting 강제
// Trust Boundary Charter: businesses 컬렉션에 adminIds(UID 목록) 포함 → CF 전용
// ─────────────────────────────────────────────────────────────────────────────
export const callableGetAllBusinesses = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.", {missingMessage: "호출자 정보를 찾을 수 없습니다."});

    const snap = await db.collection("businesses")
      .orderBy("createdAt", "desc")
      .limit(300)
      .get();

    const businesses = snap.docs.map((doc) => ({id: doc.id, ...serializeFirestoreData(doc.data())}));
    return {businesses};
  }
);

// ═══════════════════════════════════════════════════════════
// 🔑 슈퍼어드민 — 관리자별 TO 한도 설정/초기화
// ═══════════════════════════════════════════════════════════
// 이전: to_limit_settings_screen users/{uid}.maxActiveTOs 직접 write (타인 데이터 CF 필수)
// 현재: Admin SDK 경유 — SUPER_ADMIN 검증 후 maxActiveTOs 갱신
export const callableSetAdminTOLimit = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const {targetUid, value} = request.data as {targetUid?: string; value?: number | null};
    if (!targetUid) throw new HttpsError("invalid-argument", "targetUid가 필요합니다.");
    if (value === null || value === undefined) {
      await db.collection("users").doc(targetUid).update({
        maxActiveTOs: admin.firestore.FieldValue.delete(),
      });
    } else {
      if (typeof value !== "number" || !Number.isInteger(value) || value < 1 || value > 50) {
        throw new HttpsError("invalid-argument", "value는 1~50 사이의 정수여야 합니다.");
      }
      await db.collection("users").doc(targetUid).update({maxActiveTOs: value});
    }
    return {success: true};
  }
);

// ═══════════════════════════════════════════════════════════
// 🔑 슈퍼어드민 — 사업장 소유자 정보 일괄 조회
// ═══════════════════════════════════════════════════════════
// 이전: all_businesses_screen users whereIn 직접 쿼리 (USER list CF 정책 위반)
// 현재: Admin SDK 경유 — SUPER_ADMIN 검증 후 name/email만 반환
export const callableGetOwnerInfosByIds = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const {ownerIds} = request.data as {ownerIds?: string[]};
    if (!ownerIds || !Array.isArray(ownerIds) || ownerIds.length === 0) return {owners: {}};
    if (ownerIds.length > 300) throw new HttpsError("invalid-argument", "ownerIds는 300개 이하여야 합니다.");
    const result: Record<string, {name: string; email: string; businessLicenseImageUrl: string | null}> = {};
    for (let i = 0; i < ownerIds.length; i += 30) {
      const chunk = ownerIds.slice(i, i + 30);
      const snap = await db.collection("users")
        .where(admin.firestore.FieldPath.documentId(), "in", chunk)
        .get();
      for (const doc of snap.docs) {
        const data = doc.data();
        result[doc.id] = {
          name: (data["name"] as string | undefined) ?? "알 수 없음",
          email: (data["email"] as string | undefined) ?? "",
          // [REG-2] legacy 사업자등록증 URL — users/{uid}.businessLicenseImageUrl
          // business.businessLicenseImageUrl이 없는 레거시 사업장의 SUPER_ADMIN 폴백 표시용
          businessLicenseImageUrl: (data["businessLicenseImageUrl"] as string | undefined) ?? null,
        };
      }
    }
    return {owners: result};
  }
);
