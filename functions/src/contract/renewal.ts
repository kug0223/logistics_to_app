// contract/renewal.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {srvApplySeatCommitOverlap, srvCollectSeatCommitOverlap} from "../common/application";
import {authorizeBusiness, requireAuth} from "../common/guard";
import {ARCHIVE_NEW_WORK_MESSAGE, srvAssertBizOpenInTx} from "../common/business";
import {
  onCall,
  srvAssertAccountNotFrozenInTx,
  srvAssertNoRestrictionForNewCommitment,
} from "../common/callable";
import {SRV_RESIGN_DERIVED_RESET} from "../common/contract";
import {SRV_TERMINATION_DERIVED_RESET} from "../termination_agg";
import {serializeFirestoreData, srvQueryAllDocs} from "../common/errors";
import {db} from "../common/firebase";
import {srvPersistNotificationWithId} from "../common/notify";
import {srvKstDateNum, srvKstWeekdayKo, kstWall, srvIsScheduledShiftEqual, SRV_SHIFT_TIME_INVALID} from "../common/kst";

// ─── callableCreateContractRenewal ──────────────────────────────────────────
// [M7-FIX] 계약 연장 CF 이전 — 법적 타임스탬프 서버 강제 + TOCTOU 방지
// 이전 이유:
//   1. confirmedAt/appliedAt: DateTime.now() 클라이언트 조작 → 계약일자 위변조
//   2. contractVoidedAt: DateTime.now() → 무효화 일자 위조
//   3. WriteBatch에 원본 상태 검증 없음 → 이미 연장된 계약 이중 연장 가능
// ════════════════════════════════════════════════════════════════════════════
// [RENEWAL-PROPOSAL-COMMITMENT] 연장 제안 — canonical entity
//
//   관리자가 연장 버튼을 누르면 곧바로 NEW Application 이 CONTRACT_PENDING
//   으로 만들어졌다. 그런데 ALfit 에서 CONTRACT_PENDING 은 좌석이 있고,
//   출근할 수 있고, 결근 대상이 되고, 계약 발송 의무가 생기는 상태다.
//
//     관리자 혼자 누른 버튼이 근로자에게 새 근무 의무를 만들었다.
//
//   근로자는 새 기간에 아직 아무 말도 하지 않았는데.
//
//   그래서 writer 경계를 옮긴다.
//
//     관리자 제안   = proposal      (약속 아님 · 좌석 0 · 출근 0)
//     근로자 수락   = commitment    (여기서부터 CONTRACT_PENDING)
//     전자계약 서명 = 문서화·완료
//
//   Policy C(CONTRACT_PENDING 에서도 출근 가능)는 **바꾸지 않는다**.
//   문제는 그 상태를 너무 일찍 만든 것이지 Policy C 자체가 아니다.
//   이제 renewal 의 CONTRACT_PENDING 은 "근로자가 이미 수락한 상태"다.
//
//   INVITED 를 재사용하지 않은 이유(.4C.1 READ):
//     · 초대 수락은 CONFIRMED 로 직행한다(CONTRACT_PENDING 을 건너뛴다)
//     · 매시간 도는 초대 만료 sweeper 가 무관한 규칙으로 EXPIRED 처리한다
//     · INVITED 생성이 공고의 totalPending/pendingCount 를 올린다
//     · 초대 snapshot 은 **현재 공고 값**으로 만들어진다(승계가 아니다)
//     · 근로자 화면이 일반 신규 초대로 보여준다
// ════════════════════════════════════════════════════════════════════════════

/** 아직 응답을 기다리는 제안. 한 OLD 관계에 최대 하나. */
const RENEWAL_PROPOSAL_PENDING = "PENDING";

/**
 * 저장된 상태와 **지금 유효한** 상태는 다를 수 있다.
 *
 *   저장 = PENDING
 *   그런데 효력일이 이미 지났다
 *   → 지금 수락하면 아무도 근무하지 않은 날을 근무일로 만든다
 *   → 유효 상태 = STALE
 *
 * scheduler 가 정리해 주기를 기다리지 않는다. 판정은 읽는 순간 한다 —
 * 그래야 scheduler 가 늦어도 과거 의무가 생기지 않는다.
 *
 * @param {Record<string, unknown>} p 제안 문서
 * @param {Date} now 서버 현재 시각
 * @return {string} 지금 유효한 상태
 */
function srvRenewalProposalEffectiveStatus(
  p: Record<string, unknown>,
  now: Date
): string {
  const persisted = (p["status"] as string) ?? "";
  if (persisted !== RENEWAL_PROPOSAL_PENDING) return persisted;

  const start = p["effectiveStart"] as admin.firestore.Timestamp | undefined;
  if (!start) return "STALE";
  const startNum = srvKstDateNum(start.toDate());
  const todayNum = srvKstDateNum(now);
  if (startNum < todayNum) return "STALE";
  if (startNum > todayNum) return RENEWAL_PROPOSAL_PENDING;

  // 효력일 == 오늘. 날짜만 맞아서는 부족하다 — 오늘이 근무일이고 그 날의
  //   근무 시작시각이 이미 지났다면, 수락은 **오늘 아침 근무**를 뒤늦게
  //   의무로 만드는 일이 된다.
  const workDays = p["workDays"] as string[] | undefined;
  const isWorkDay = !Array.isArray(workDays) || workDays.length === 0 ||
    workDays.includes(srvKstWeekdayKo(now));
  if (!isWorkDay) return RENEWAL_PROPOSAL_PENDING;

  const startTime = (p["startTime"] as string) ?? "";
  const m = /^(\d{1,2}):(\d{2})$/.exec(startTime);
  if (!m) return RENEWAL_PROPOSAL_PENDING;
  const kstNow = kstWall(now.getTime());
  const nowMinutes = kstNow.hour * 60 + kstNow.minute;
  const shiftMinutes = Number(m[1]) * 60 + Number(m[2]);
  return nowMinutes > shiftMinutes ? "STALE" : RENEWAL_PROPOSAL_PENDING;
}

/**
 * 제안이 담는 약속. **원본 Application 에서 승계한다.**
 *
 * 현재 공고 값으로 다시 만들지 않는다 — 공고는 그 사이에 바뀔 수 있고,
 * 근로자가 수락한 것은 공고가 아니라 제안이다.
 * @param {Record<string, unknown>} old 원본 지원서
 * @return {Record<string, unknown>} 약속 snapshot
 */
function srvRenewalPromiseSnapshot(
  old: Record<string, unknown>
): Record<string, unknown> {
  const keep = [
    "selectedWorkType", "workDays", "startTime", "endTime",
    "breakMinutes", "wage", "wageType", "taxDeductionType",
    "payScheduleType", "payScheduleDay", "payScheduleTime",
    "baseHourlyWage", "baseHourlyWageMode", "nightIncluded",
    "nightAllowanceApplied", "wdId", "workDetailId", "toId", "toTitle",
  ];
  const out: Record<string, unknown> = {};
  for (const k of keep) if (old[k] !== undefined) out[k] = old[k];
  return out;
}

/**
 * [B5 · 12-07 invalid] 연장이 승계할 약속 시각(제안/원본 snapshot → 없으면 원본 지원서)이 시작 == 종료면 거절한다.
 *   연장은 새 시간을 입력받지 않고 원본 약속을 그대로 잇는다 — invalid 약속이 새 기간으로 이어지지 않게 한다(원본은 바꾸지 않는다).
 * @param {Record<string, unknown>} promise 승계 snapshot(srvRenewalPromiseSnapshot 결과)
 * @param {Record<string, unknown>} base 원본 지원서(snapshot 에 시각이 없을 때)
 * @param {boolean} accept 수락 경로면 true(안내 문구만 다르다)
 */
function srvAssertRenewalShiftValid(
  promise: Record<string, unknown>, base: Record<string, unknown>, accept: boolean
): void {
  if (!srvIsScheduledShiftEqual(promise["startTime"] ?? base["startTime"], promise["endTime"] ?? base["endTime"])) return;
  throw new HttpsError("failed-precondition",
    accept ?
      "이 계약의 근무 시작·종료 시간이 같아 연장을 수락할 수 없습니다. 사업장에 근무 시간 확인을 요청해 주세요." :
      "원본 계약의 근무 시작·종료 시간이 같아 연장을 제안할 수 없습니다. 근무 시간을 바로잡은 새 계약으로 진행해 주세요.",
    {code: SRV_SHIFT_TIME_INVALID});
}

/**
 * 근로자에게 연장 제안이 도착했다. **행동이 필요한** 알림이다.
 *
 * deep link 는 제안 하나를 정확히 가리킨다 — 일반 계약 목록만 열면
 * 근로자가 어떤 제안에 답해야 하는지 스스로 찾아야 한다.
 * @param {object} a 제안의 사실들
 * @return {Promise<void>} 실패해도 제안 자체에는 영향이 없다
 */
async function srvNotifyRenewalProposal(a: {
  proposalId: string;
  workerUid: string;
  businessId: string;
  businessName: string;
  effectiveStartMs: number;
  effectiveEndMs: number;
}): Promise<void> {
  if (!a.workerUid) return;
  const md = (ms: number) => {
    const d = kstWall(ms);
    return `${d.month}/${d.day}`;
  };
  try {
    await srvPersistNotificationWithId(a.workerUid, `renewal_proposal_${a.proposalId}`, {
      userId: a.workerUid,
      type: "renewalProposal",
      title: "계약 연장 제안",
      body: `${a.businessName}에서 ${md(a.effectiveStartMs)}~` +
        `${md(a.effectiveEndMs)} 계약 연장을 제안했습니다.`,
      data: {
        proposalId: a.proposalId,
        businessId: a.businessId,
        screen: "renewalProposal",
      },
      category: "personal",
      isRead: false,
      createdAt: admin.firestore.Timestamp.now(),
    });
  } catch (e) {
    if ((e as {code?: number})?.code === 6) return; // 이미 보냈다
    console.error("⚠️ [renewalProposal] 알림 저장 실패:", e);
  }
}

/**
 * 근로자의 응답을 관리자에게 알린다. 정보이고, 할 일이 아니다 —
 * 수락 뒤 계약서 발송은 Home 의 canonical task 가 말한다.
 * @param {object} a 사업장과 원본 지원서
 * @param {string} workerUid 응답한 근로자
 * @param {boolean} accepted 수락 여부
 * @return {Promise<void>} 실패해도 응답 처리에는 영향이 없다
 */
async function srvNotifyRenewalResponse(
  a: {businessId: string; oldApplicationId: string},
  workerUid: string,
  accepted: boolean
): Promise<void> {
  try {
    const bizSnap = await db.collection("businesses").doc(a.businessId).get();
    const adminIds = (bizSnap.data()?.adminIds as string[] | undefined) ?? [];
    const ownerId = bizSnap.data()?.ownerId as string | undefined;
    const targets = new Set<string>(adminIds);
    if (ownerId) targets.add(ownerId);
    if (targets.size === 0) return;
    const userSnap = await db.collection("users").doc(workerUid).get();
    const name = (userSnap.data()?.name as string | undefined) ?? "근무자";
    const type = accepted ? "renewalAccepted" : "renewalDeclined";
    await Promise.all([...targets].map((uid) =>
      srvPersistNotificationWithId(uid, `${type}_${a.oldApplicationId}_${workerUid}`, {
        userId: uid,
        type,
        title: accepted ? "연장 제안 수락" : "연장 제안 거절",
        body: accepted ?
          `${name}님이 계약 연장 제안을 수락했습니다.` :
          `${name}님이 계약 연장 제안을 거절했습니다.`,
        data: {
          applicationId: a.oldApplicationId,
          businessId: a.businessId,
          screen: "fixedWorker",
        },
        category: "admin", // [12-06 감사6 N-03] 받는 사람 = 사업장 관리자(앱 분류 값은 personal·admin·system 뿐)
        isRead: false,
        createdAt: admin.firestore.Timestamp.now(),
      })
        .catch((e) => {
          if ((e as {code?: number})?.code !== 6) throw e;
        })
    ));
  } catch (e) {
    console.error("⚠️ [renewalResponse] 알림 저장 실패:", e);
  }
}

/**
 * [R8-P3B.2] 계약 연장 확정 알림 — 근무자 본인에게.
 *
 *   연장 문서를 만든 뒤 **클라이언트가** 알림 callable 을 다시 불렀다.
 *   연장은 근무자가 반드시 알아야 하는 사실인데, 그 통지가 관리자 앱의
 *   생존에 달려 있었다.
 *
 * @param {object} a 연장된 계약의 사실들
 * @return {Promise<void>} 실패해도 연장 자체에는 영향이 없다
 */
async function srvNotifyContractRenewed(a: {
  applicationId: string;
  workerUid: string;
  businessId: string;
  businessName: string;
  newEndDateMs: number;
}): Promise<void> {
  if (!a.workerUid) {
    console.error(
      "⚠️ [contractRenewed] workerUid 없음 — application=" + a.applicationId);
    return;
  }
  const end = kstWall(a.newEndDateMs);
  const md = `${end.month}/${end.day}`;
  try {
    await srvPersistNotificationWithId(a.workerUid, `contract_renewed_${a.applicationId}_${a.workerUid}`, {
      userId: a.workerUid,
      type: "contractRenewed",
      title: "계약 연장 확정",
      body: `${a.businessName}과의 계약이 ${md}까지 연장되었습니다.`,
      data: {
        applicationId: a.applicationId,
        businessId: a.businessId,
        screen: "mySchedule",
      },
      category: "personal",
      isRead: false,
      createdAt: admin.firestore.Timestamp.now(),
    });
  } catch (e) {
    if ((e as {code?: number})?.code === 6) return; // 재시도 — 이미 보냈다
    console.error(
      `⚠️ [contractRenewed] 알림 저장 실패 uid=${a.workerUid} ` +
      `application=${a.applicationId}:`, e);
  }
}

/**
 * [RENEWAL-PROPOSAL-COMMITMENT] 관리자가 연장을 **제안**한다.
 *
 *   이 writer 는 제안 문서 하나만 만든다.
 *
 *   여기서 만들지 않는 것: NEW Application · renewalDecision=EXTEND ·
 *   좌석 · 계약서 · 근태. 근로자가 수락하기 전까지 새 약속은 없다.
 */
export const callableCreateRenewalProposal = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      oldApplicationId, effectiveStartMs, effectiveEndMs, supersedeProposalId,
    } = (request.data ?? {}) as {
      oldApplicationId?: string;
      effectiveStartMs?: number;
      effectiveEndMs?: number;
      supersedeProposalId?: string;
    };
    if (!oldApplicationId || typeof oldApplicationId !== "string") {
      throw new HttpsError("invalid-argument", "oldApplicationId가 필요합니다.");
    }
    if (typeof effectiveStartMs !== "number" ||
        typeof effectiveEndMs !== "number") {
      throw new HttpsError("invalid-argument", "날짜 파라미터가 누락되었습니다.");
    }
    if (effectiveStartMs >= effectiveEndMs) {
      throw new HttpsError("invalid-argument", "종료일이 시작일보다 이후여야 합니다.");
    }

    const oldRef = db.collection("applications").doc(oldApplicationId);
    const oldSnap = await oldRef.get();
    if (!oldSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const oldData = oldSnap.data() ?? {};
    const businessId = oldData.businessId as string;
    const workerUid = oldData.uid as string;

    await authorizeBusiness(callerUid, businessId, {perm: "canManageContract"});
    // [BUSINESS-ARCHIVE] 운영을 종료한 사업장은 새 기간을 약속하지 않는다.
    await srvAssertBusinessOpenForNewCommitment(businessId);
    // [B5 invalid] 시작 == 종료 약속은 새 기간으로 잇지 않는다.
    srvAssertRenewalShiftValid(srvRenewalPromiseSnapshot(oldData), oldData, false);

    // ── 효력일 검증 — [LATE-RENEW-EFFECTIVE-DATE-POLICY] 그대로 ──────
    const oldEnd = (oldData.actualResignDate ?? oldData.workEndDate) as
      Timestamp | undefined;
    const startNum = srvKstDateNum(new Date(effectiveStartMs));
    if (oldEnd) {
      const oldEndNum = srvKstDateNum(oldEnd.toDate());
      if (startNum <= oldEndNum) {
        throw new HttpsError("invalid-argument",
          "갱신 계약 시작일은 원본 계약 종료일 다음 날부터여야 합니다.");
      }
      const todayNum = srvKstDateNum(new Date());
      if (todayNum > oldEndNum && startNum < todayNum) {
        throw new HttpsError("invalid-argument",
          "이미 계약이 만료되어 오늘 이후 날짜부터 새 계약을 시작할 수 있습니다.");
      }
    }

    const proposalRef = db.collection("renewal_proposals").doc();
    const proposalId = proposalRef.id;

    await db.runTransaction(async (tx) => {
      // [ARCHIVE-WRITER-FENCE] 연장 제안도 새 기간의 약속이다 — 종료 판정이 트랜잭션 밖뿐이었다.
      await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_NEW_WORK_MESSAGE);
      const fresh = await tx.get(oldRef);
      if (!fresh.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      const f = fresh.data() ?? {};

      if (f.renewalDecision != null) {
        throw new HttpsError("failed-precondition",
          "이미 계약 갱신/종료 결정이 처리된 근무자입니다.");
      }
      const ended = ["APPROVED", "AUTO_APPROVED"];
      if (ended.includes(f.resignStatus as string)) {
        throw new HttpsError("failed-precondition",
          "퇴사가 승인된 근무자의 계약은 연장할 수 없습니다.");
      }
      if (ended.includes(f.terminationStatus as string)) {
        throw new HttpsError("failed-precondition",
          "계약 해지가 승인된 근무자의 계약은 연장할 수 없습니다.");
      }
      if (!Array.isArray(f.workDays) || (f.workDays as string[]).length === 0) {
        throw new HttpsError("failed-precondition",
          "장기 근무 관계만 연장 제안할 수 있습니다.");
      }
      // 수락 writer 가 거절할 것을 여기서 먼저 말한다.
      //
      //   OLD 가 아직 CONTRACT_PENDING 이면 수락 단계에서 "확정 상태의
      //   계약만 연장할 수 있습니다"로 막힌다. 제안은 보내지고 근로자는
      //   수락 버튼을 눌렀는데 계속 실패하는 막다른 길이 된다 —
      //   관리자가 지금 알아야 한다.
      if ((f.status as string) !== "CONFIRMED") {
        throw new HttpsError("failed-precondition",
          "현재 계약서 서명이 끝난 뒤에 연장을 제안할 수 있습니다.");
      }

      // ── 한 관계에 응답 대기 제안은 하나 ─────────────────────────
      //   client 질의만 믿지 않는다. 버튼 중복 탭·재시도·두 관리자의
      //   동시 제안이 모두 여기를 지난다.
      const activeSnap = await tx.get(
        db.collection("renewal_proposals")
          .where("oldApplicationId", "==", oldApplicationId)
          .where("status", "==", RENEWAL_PROPOSAL_PENDING));
      const now = new Date();
      for (const d of activeSnap.docs) {
        if (supersedeProposalId && d.id === supersedeProposalId) continue;
        if (srvRenewalProposalEffectiveStatus(d.data(), now) ===
            RENEWAL_PROPOSAL_PENDING) {
          throw new HttpsError("already-exists",
            "이미 응답을 기다리는 연장 제안이 있습니다.");
        }
        // ── [RENEWAL-PROPOSAL-STALE-RECOVERY] 여기서 은퇴시킨다 ──────
        //
        //   저장은 PENDING 인데 효력일이 지나 더 이상 수락할 수 없는
        //   제안이다. 읽는 쪽은 모두 derived 판정을 하므로 correctness
        //   는 이미 지켜지지만, 문서를 PENDING 인 채로 남겨 두면
        //   "응답 대기 제안은 한 관계에 하나"라는 규칙이 저장 수준에서
        //   깨지고, 나중에 보는 사람이 사실과 다른 상태를 읽는다.
        //
        //   SUPERSEDED 가 아니라 STALE 이다. SUPERSEDED 는 **아직
        //   유효한** 제안을 관리자가 조건을 바꿔 대체한 경우이고,
        //   이것은 아무도 대체하지 않았는데 시간이 지나 못 쓰게 된
        //   경우다. 둘을 섞으면 나중에 이유를 구분할 수 없다.
        //
        //   `respondedAt` 을 쓰지 않는다 — 아무도 응답하지 않았다.
        tx.update(d.ref, {
          status: "STALE",
          staledAt: admin.firestore.FieldValue.serverTimestamp(),
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
      }

      // 조건을 바꿔 다시 보내는 경우 — 기존 제안을 명시적으로 대체한다.
      //   근로자가 본 조건과 수락되는 조건이 달라지면 안 되므로, 수정이
      //   아니라 대체다.
      if (supersedeProposalId) {
        const supRef =
          db.collection("renewal_proposals").doc(supersedeProposalId);
        const sup = await tx.get(supRef);
        if (sup.exists &&
            sup.data()?.status === RENEWAL_PROPOSAL_PENDING &&
            sup.data()?.oldApplicationId === oldApplicationId) {
          tx.update(supRef, {
            status: "SUPERSEDED",
            supersededByProposalId: proposalId,
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
        }
      }

      tx.set(proposalRef, {
        businessId,
        businessName: (f.businessName as string | undefined) ?? "",
        workerUid,
        oldApplicationId,
        status: RENEWAL_PROPOSAL_PENDING,
        effectiveStart: admin.firestore.Timestamp.fromMillis(effectiveStartMs),
        effectiveEnd: admin.firestore.Timestamp.fromMillis(effectiveEndMs),
        ...srvRenewalPromiseSnapshot(f),
        proposedByUid: callerUid,
        proposedAt: admin.firestore.FieldValue.serverTimestamp(),
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      // OLD 에는 찾아가기 편하라고 두는 참조일 뿐이다.
      //   진실은 renewal_proposals 문서에 있다.
      tx.update(oldRef, {
        renewalProposalId: proposalId,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });

    try {
      await srvNotifyRenewalProposal({
        proposalId, workerUid, businessId,
        businessName: (oldData.businessName as string | undefined) ?? "",
        effectiveStartMs, effectiveEndMs,
      });
    } catch (e) {
      console.error("⚠️ [renewalProposal] 알림 실패 (제안은 생성됨):", e);
    }
    return {success: true, proposalId};
  }
);

/**
 * [RENEWAL-PROPOSAL-COMMITMENT] 근로자가 연장 제안을 **거절**한다.
 *
 *   거절은 관리자의 계약 해지도, 근로자의 퇴사도, 결근도 아니다.
 *   OLD 는 원래 종료일까지 그대로 유지되고, `renewalDecision` 은
 *   여전히 비어 있다 — 관리자는 다시 결정할 수 있다.
 */
export const callableDeclineRenewalProposal = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {proposalId} = (request.data ?? {}) as {proposalId?: string};
    if (!proposalId || typeof proposalId !== "string") {
      throw new HttpsError("invalid-argument", "proposalId가 필요합니다.");
    }

    const ref = db.collection("renewal_proposals").doc(proposalId);
    let notify: {businessId: string; oldApplicationId: string} | null = null;
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) throw new HttpsError("not-found", "연장 제안을 찾을 수 없습니다.");
      const p = snap.data() ?? {};
      if ((p.workerUid as string) !== callerUid) {
        throw new HttpsError("permission-denied", "본인의 제안만 응답할 수 있습니다.");
      }
      if ((p.status as string) !== RENEWAL_PROPOSAL_PENDING) {
        throw new HttpsError("failed-precondition",
          "이미 처리된 연장 제안입니다.");
      }
      // [RENEWAL-PROPOSAL-STALE-RECOVERY] 효력일이 지난 제안은 거절도
      //   할 수 없다. 이미 쓸 수 없게 된 제안에 뒤늦게 "거절"을 남기면,
      //   근로자가 거절한 것처럼 보이고 관리자에게 거절 알림까지 간다.
      //   아무도 거절하지 않았다 — 시간이 지났을 뿐이다.
      if (srvRenewalProposalEffectiveStatus(p, new Date()) !==
          RENEWAL_PROPOSAL_PENDING) {
        throw new HttpsError("failed-precondition",
          "이 연장 제안은 계약 시작일이 지나 더 이상 응답할 수 없습니다.");
      }
      tx.update(ref, {
        status: "DECLINED",
        respondedByUid: callerUid,
        respondedAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      // OLD 의 편의 참조만 지운다. renewalDecision 은 건드리지 않는다 —
      //   거절은 관리자의 결정이 아니다.
      const oldAppRef = db.collection("applications")
        .doc(p.oldApplicationId as string);
      tx.update(oldAppRef, {
        renewalProposalId: admin.firestore.FieldValue.delete(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      notify = {
        businessId: p.businessId as string,
        oldApplicationId: p.oldApplicationId as string,
      };
    });

    if (notify) {
      try {
        await srvNotifyRenewalResponse(notify, callerUid, false);
      } catch (e) {
        console.error("⚠️ [renewalDeclined] 알림 실패 (거절은 처리됨):", e);
      }
    }
    return {success: true};
  }
);

/** 근로자가 자신의 응답 대기 제안을 읽는다. */
export const callableGetMyRenewalProposals = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    return srvReadMyRenewalProposals(callerUid);
  }
);
// [L9 · 판정289] callableGetMyRenewalProposals 의 handler 본문 — 로직은 옮기기만 했다(들여쓰기·request.data → data 외 동일).
//   기존 endpoint 와 근로자 홈 묶음(callableGetWorkerHomeBundle)이 같은 helper 를 쓴다.
async function srvReadMyRenewalProposals(uid: string) {
  const snap = await db.collection("renewal_proposals")
    .where("workerUid", "==", uid)
    .where("status", "==", RENEWAL_PROPOSAL_PENDING)
    .limit(50)
    .get();
  const now = new Date();
  // 저장은 PENDING 이어도 효력일이 지난 것은 행동할 수 없다.
  //   목록에서 빼되, 읽기 실패와 구분되도록 빈 배열은 빈 배열로만 쓴다.
  const proposals = snap.docs
    .filter((d) => srvRenewalProposalEffectiveStatus(d.data(), now) ===
      RENEWAL_PROPOSAL_PENDING)
    .map((d) => ({id: d.id, ...serializeFirestoreData(d.data())}));
  return {proposals};
}

/** 관리자가 사업장의 응답 대기 제안을 읽는다. */
export const callableGetRenewalProposalsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId} = (request.data ?? {}) as {businessId?: string};
    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    // [R5-D2] 갱신 제안을 만드는 쪽(callableCreateRenewalProposal)이
    //   canManageContract 를 요구한다. 그 제안 목록도 같은 도메인이다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageContract"});
    const snap = await db.collection("renewal_proposals")
      .where("businessId", "==", businessId)
      .where("status", "==", RENEWAL_PROPOSAL_PENDING)
      .limit(500)
      .get();
    const now = new Date();
    return {
      proposals: snap.docs.map((d) => ({
        id: d.id,
        ...serializeFirestoreData(d.data()),
        effectiveStatus: srvRenewalProposalEffectiveStatus(d.data(), now),
      })),
    };
  }
);

/**
 * [BUSINESS-ARCHIVE] 이 사업장에 **새 약속**(계약 연장 등)을 만들어도 되는가.
 *   운영 종료(비활성)했거나 사업장 문서를 확인할 수 없으면 거절한다(모름 → 새 약속 없음).
 *   지난 근무의 정산·근태 경로는 이 검사를 쓰지 않는다.
 *
 * @param {string} businessId 사업장
 * @return {Promise<void>} 열려 있지 않으면 throw
 */
async function srvAssertBusinessOpenForNewCommitment(businessId: string): Promise<void> {
  const b = typeof businessId === "string" && businessId ?
    await db.collection("businesses").doc(businessId).get() : null;
  if (!b || !b.exists) {
    throw new HttpsError("failed-precondition", "사업장 정보를 확인할 수 없어 처리할 수 없습니다.");
  }
  if (b.get("deactivatedAt") != null) {
    throw new HttpsError("failed-precondition",
      "사업장이 운영을 종료해 새 계약을 맺을 수 없습니다.", {code: "BUSINESS_CLOSED"});
  }
}

export const callableCreateContractRenewal = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    throw new HttpsError(
      "failed-precondition",
      "계약 연장은 근무자의 수락이 필요합니다. 앱을 최신 버전으로 업데이트해주세요."
    );
  }
);

/**
 * [RENEWAL-PROPOSAL-COMMITMENT] 근로자가 연장 제안을 **수락**한다.
 *
 *   여기가 새 기간에 대한 약속이 성립하는 자리다. 이 트랜잭션이 성공한
 *   뒤에야 NEW Application 이 CONTRACT_PENDING 이 되고, 그때부터 기존
 *   Policy C 대로 좌석·근무일정·근태 자격이 효력일부터 살아난다.
 *
 *   근로자의 전자서명은 이 약속의 **문서화**이지 약속 자체가 아니다.
 *   그래서 서명 전에도 CONTRACT_PENDING 으로 둘 수 있다 — 근로자가
 *   이미 수락했기 때문이다.
 */
export const callableAcceptRenewalProposal = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {proposalId} = (request.data ?? {}) as {proposalId?: string};
    if (!proposalId || typeof proposalId !== "string") {
      throw new HttpsError("invalid-argument", "proposalId가 필요합니다.");
    }
    const proposalRef = db.collection("renewal_proposals").doc(proposalId);
    const proposalSnap = await proposalRef.get();
    if (!proposalSnap.exists) {
      throw new HttpsError("not-found", "연장 제안을 찾을 수 없습니다.");
    }
    const proposal = proposalSnap.data()!;
    if ((proposal.workerUid as string) !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 제안만 응답할 수 있습니다.");
    }
    if ((proposal.status as string) !== RENEWAL_PROPOSAL_PENDING) {
      throw new HttpsError("failed-precondition", "이미 처리된 연장 제안입니다.");
    }
    // 저장은 PENDING 이어도 효력일이 지났으면 수락을 막는다.
    //   여기서 통과시키면 아무도 근무하지 않은 날이 근무일이 된다.
    //   시작일을 오늘로 **조용히 당기지 않는다** — 그것도 관리자가 보낸
    //   제안을 시스템이 고쳐 쓰는 일이다. 관리자가 다시 제안해야 한다.
    if (srvRenewalProposalEffectiveStatus(proposal, new Date()) !==
        RENEWAL_PROPOSAL_PENDING) {
      throw new HttpsError("failed-precondition",
        "제안한 계약 시작일이 지났습니다. 사업장에 새 시작일로 다시 요청해주세요.");
    }

    const originalApplicationId = proposal.oldApplicationId as string;
    const newStartDateMs =
      (proposal.effectiveStart as Timestamp).toMillis();
    const newEndDateMs = (proposal.effectiveEnd as Timestamp).toMillis();
    if (newStartDateMs >= newEndDateMs) {
      throw new HttpsError("invalid-argument", "종료일이 시작일보다 이후여야 합니다.");
    }
    // [CRN-01-FIX] 시작일 하한 검증 — 소급 계약 생성으로 법적 모순 계약 방지 (30일 이전 불가)
    const THIRTY_DAYS_MS = 30 * 24 * 60 * 60 * 1000;
    if (newStartDateMs < Date.now() - THIRTY_DAYS_MS) {
      throw new HttpsError("invalid-argument", "계약 시작일은 30일 이전으로 소급할 수 없습니다.");
    }

    // 1. 원본 application 조회 (businessId 추출 목적)
    const originalRef = db.collection("applications").doc(originalApplicationId);
    const originalSnap = await originalRef.get();
    if (!originalSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const originalData = originalSnap.data()!;
    const businessId = originalData.businessId as string;
    // [BUSINESS-ARCHIVE] 제안 뒤 사업장이 운영을 종료했으면 수락으로 새 약속을 만들지 않는다.
    await srvAssertBusinessOpenForNewCommitment(businessId);
    // [B5 invalid] 수락이 저장할 약속(제안 snapshot 우선 · 없으면 원본) — 시작 == 종료면 새 약속을 만들지 않는다.
    srvAssertRenewalShiftValid(srvRenewalPromiseSnapshot(proposal), originalData, true);

    // ── 갱신 시작일은 원본 종료일 **다음 날**부터 ──────────────────────
    //
    // [CRN-02-FIX] 는 `newStart < originalEnd` 만 막았다. 그래서 같은 날짜가
    //   통과했고, workEndDate 는 inclusive 이므로 그 하루가 원본과 갱신
    //   **양쪽의 근무일**이 됐다. 실측(DEV): 한 사람이 그 날 좌석을 둘
    //   차지했다.
    //
    //   주석과 오류 문구는 처음부터 "종료일 이후"라고 말하고 있었다 —
    //   어긋난 것은 비교 연산자 하나였다.
    //
    //   ms 가 아니라 KST 달력 날짜로 비교한다. workEndDate 는 KST 자정으로
    //   저장되기도 하고 UTC 자정으로 저장되기도 해서, 밀리초 비교는 같은
    //   날짜를 다른 날로 보거나 그 반대가 될 수 있다.
    //
    //   종료 기준은 canonical 과 같은 effectiveEnd 다. 퇴사 승인자는 아래
    //   [RESIGN-GATE] 에서 따로 막히지만, 기준을 둘로 두지 않는다.
    const originalEndDate = (originalData.actualResignDate ??
      originalData.workEndDate) as Timestamp | undefined;
    const newStartNum = srvKstDateNum(new Date(newStartDateMs));
    if (originalEndDate) {
      const originalEndNum = srvKstDateNum(originalEndDate.toDate());
      if (newStartNum <= originalEndNum) {
        throw new HttpsError(
          "invalid-argument",
          "갱신 계약 시작일은 원본 계약 종료일 다음 날부터여야 합니다."
        );
      }

      // ── [LATE-RENEW-EFFECTIVE-DATE-POLICY] ────────────────────────
      //
      //   Post-expiry renewal must use an explicit effective date.
      //   Core V1 ordinary renewal does not silently infer retroactive
      //   D+1 continuity.
      //
      //   This is a product-safety rule, not a legal determination that
      //   employment continuity is broken by a calendar gap.
      //
      //   OLD 종료 9/20 · 오늘 9/26 에 연장하면 여태 9/21 로 시작할 수
      //   있었다. 그런데 9/21~9/25 에는 근무 자격도 근태도 결근 의무도
      //   좌석도 없었다. 나중에 버튼을 눌렀다는 이유로 그 기간이 새
      //   계약기간이 되어서는 안 된다.
      //
      //   과거 효력일이 법적으로 불가능해서가 아니다. V1 에 과거 근무
      //   reconciliation · 근태 보정 · NO_SHOW 제거 · 임금 재산정이
      //   없기 때문에 택한 운영 제한이다. 실제로 공백 기간에 근무한
      //   사실이 있었다면 그것은 별도의 reconciliation 문제다.
      //
      //   client 검증만 믿지 않는다. 다이얼로그를 열어 둔 채 자정을
      //   넘겨도 여기서 걸린다.
      const todayNum = srvKstDateNum(new Date());
      if (todayNum > originalEndNum && newStartNum < todayNum) {
        throw new HttpsError(
          "invalid-argument",
          "이미 계약이 만료되어 오늘 이후 날짜부터 새 계약을 시작할 수 있습니다."
        );
      }
    }

    // 2. 이 제안이 정말 이 관계의 것인가.
    //
    //   권한 검증은 위에서 끝났다 — 이 mutation 의 주체는 관리자가 아니라
    //   **근로자 본인**이다. 여기서는 제안·원본·근로자가 한 관계를
    //   가리키는지만 본다. 사업장이 어긋나면 남의 관계에 약속이 생긴다.
    if ((proposal.businessId as string) !== businessId) {
      throw new HttpsError("failed-precondition", "제안과 계약의 사업장이 다릅니다.");
    }
    if ((originalData.uid as string) !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 계약만 연장할 수 있습니다.");
    }

    // 3. 서명 대기 계약서 사전 조회 (트랜잭션 외부)
    const pendingStatuses = ["pending_employer", "pending_worker"];
    const seenContractIds = new Set<string>();
    const pendingContractRefs: admin.firestore.DocumentReference[] = [];

    // [server_298 · limit 2차] 끝까지 읽고 상태로 거른다(예전 limit 5 — 연장이 쌓이면 미서명 계약을 놓쳤다).
    const [contractQ1, contractQ2] = await Promise.all([
      srvQueryAllDocs(db.collection("employment_contracts")
        .where("applicationId", "==", originalApplicationId)
        .where("businessId", "==", businessId), 50, 1000),
      srvQueryAllDocs(db.collection("employment_contracts")
        .where("applicationIds", "array-contains", originalApplicationId)
        .where("businessId", "==", businessId), 50, 1000),
    ]);
    for (const cDoc of [...contractQ1.docs, ...contractQ2.docs]) {
      if (!seenContractIds.has(cDoc.id) && pendingStatuses.includes(cDoc.data().status as string)) {
        seenContractIds.add(cDoc.id);
        pendingContractRefs.push(cDoc.ref);
      }
    }

    // 4. 신규 application docId 사전 생성
    const newRef = db.collection("applications").doc();
    const newApplicationId = newRef.id;

    // 5. 트랜잭션 실행
    await db.runTransaction(async (tx) => {
      // [R7-P4.4E.11C.0C.0b §1·§14] 연장 수락은 **새 기간에 대한 약속**이다
      //   — 기존 약속의 후속 처리가 아니다. 이 함수에는 계정 lifecycle
      //   검사가 아예 없었다. 새 Application 쓰기와 같은 TX 에서 본다.
      // [RESTRICTION-COMMITMENT-GUARD · SERVER-MERGE-1] 갱신 수락도 새 약속 — 노쇼 제재 중이면 받지 않는다(DEV 10-21 00009-kiq 정책).
      //   DEV 배포본 원본(zip 22c8)은 로컬에 없다. 같은 날 배포된 Confirm·Approve 와 같은 helper·같은 거래 users 문서로 판정한다.
      srvAssertNoRestrictionForNewCommitment(await srvAssertAccountNotFrozenInTx(tx, callerUid, "사용자"), "worker");
      // [ARCHIVE-WRITER-FENCE] 사업장 종료도 같은 TX 에서 본다(사전 확인은 트랜잭션 밖이었다).
      await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_NEW_WORK_MESSAGE);
      // 5-0. 제안 상태 재확인.
      //
      //   수락 × 철회, 수락 × 대체, 수락 × 두 번 누르기가 모두 여기서
      //   갈린다. 부분 성공 — 제안은 ACCEPTED 인데 새 계약이 없는 상태 —
      //   을 만들지 않으려면 제안 쓰기가 같은 트랜잭션에 있어야 한다.
      const freshProposalSnap = await tx.get(proposalRef);
      if (!freshProposalSnap.exists) {
        throw new HttpsError("not-found", "연장 제안을 찾을 수 없습니다.");
      }
      const freshProposal = freshProposalSnap.data()!;
      if ((freshProposal.status as string) !== RENEWAL_PROPOSAL_PENDING) {
        throw new HttpsError("failed-precondition", "이미 처리된 연장 제안입니다.");
      }
      if ((freshProposal.oldApplicationId as string) !== originalApplicationId) {
        throw new HttpsError("failed-precondition", "제안과 계약이 일치하지 않습니다.");
      }

      // 5-1. TOCTOU 방지: 원본 상태 트랜잭션 내 재확인
      const freshSnap = await tx.get(originalRef);
      if (!freshSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      const freshData = freshSnap.data()!;

      if (freshData.renewalDecision === "EXTEND") {
        throw new HttpsError("already-exists", "이미 연장 처리된 계약입니다.");
      }
      if (freshData.status !== "CONFIRMED") {
        throw new HttpsError("failed-precondition", "확정 상태의 계약만 연장할 수 있습니다.");
      }
      // [RESIGN-GATE] 퇴사/계약해지 승인된 근무자 renewal 차단
      // actualResignDate/terminationEffectiveDate 이전이어도 승인 결정 자체로 차단
      // 이유: 승인된 퇴사는 D까지 기존 근무만 유지 → 신규 계약 lifecycle 생성 금지
      const approvedExitStatuses = ["APPROVED", "AUTO_APPROVED"];
      if (approvedExitStatuses.includes(freshData.resignStatus as string)) {
        throw new HttpsError("failed-precondition", "퇴사가 승인된 근무자의 계약은 연장할 수 없습니다.");
      }
      if (approvedExitStatuses.includes(freshData.terminationStatus as string)) {
        throw new HttpsError("failed-precondition", "계약 해지가 승인된 근무자의 계약은 연장할 수 없습니다.");
      }

      // 5-1a. [R7-APPLICATION-LIFECYCLE.1B] 약속이 생기는 순간의 겹침 계약
      //
      //   근로자가 수락하는 **이 순간**이 commitment boundary 다. 제안은
      //   약속이 아니었고(`manager proposal ≠ commitment`), 여기서 새 기간에
      //   대한 `CONTRACT_PENDING` 이 생긴다. 그런데 이 자리에는 겹침 계약이
      //   없었다 — 그래서 수락 직후 다음 두 상태가 조용히 공존할 수 있었다.
      //
      //     새 갱신 약속  +  그 기간에 겹치는 다른 CONFIRMED/CONTRACT_PENDING
      //     새 갱신 약속  +  그 기간에 겹치는 PENDING/INVITED 가 그대로 생존
      //
      //   그래서 다른 확정 writer 세 곳(`callableConfirmApplication` ·
      //   `callableApproveApplicationForReview` · `callableAcceptTOInvitation`)
      //   과 **같은 공용 엔진**에 합류한다. renewal 전용 겹침 정책을 만들지
      //   않는다 — 정책이 갈리면 한쪽만 고쳐지는 날이 온다.
      //
      //   [§25·§75] Firestore 는 모든 읽기가 모든 쓰기보다 앞이어야 한다.
      //   바로 아래 계약서 `voided` 루프가 이 트랜잭션의 **첫 쓰기**이므로
      //   수집(읽기)은 반드시 그 앞이다. 엔진이 `tx.get(query)` 로 읽으므로
      //   그 후보 집합이 read-set 에 들어간다 — 같은 근로자에 대해 다른
      //   확정이 먼저 커밋되면 이 트랜잭션이 재시도되고 최신 상태로 다시
      //   판정한다(경쟁하는 확정과의 직렬화).
      //
      //   [§6·§7] 판정 대상은 **새 기간**이다. 약속의 출처는 공고가 아니라
      //   제안이고(`srvRenewalPromiseSnapshot(freshProposal)` — 시간·요일·
      //   업무), 기간은 `proposal.effectiveStart/effectiveEnd` 다. 지금
      //   공고를 다시 읽지 않는다 — 근로자가 본 조건이 약속이다.
      //
      //   [§13·§14] **원본 한 건만** 제외한다. 갱신은 그 관계의 연장이고
      //   원본 종료일 다음 날부터 시작하므로 보통은 술어상 겹치지도 않는다.
      //   그러나 원본에 종료일이 없으면(`actualResignDate ?? workEndDate` 가
      //   `undefined`) 그 구간이 무한이 되어 **갱신이 자기 자신에게 막힌다**.
      //   제외 대상은 클라이언트가 보낸 값이 아니다 — 서버가 proposal 을
      //   fresh read 해서 PENDING · 같은 근로자 · 같은 사업장 · 같은 lineage ·
      //   원본 `CONFIRMED` 를 모두 확인한 뒤의 `oldApplicationId` 다.
      const renewalNowTs = Timestamp.now();
      const renewalOverlapPlan = await srvCollectSeatCommitOverlap(tx, {
        applicantUid: callerUid,
        applicationId: newApplicationId,
        fd: {
          ...freshData,
          ...srvRenewalPromiseSnapshot(freshProposal),
          workDate: Timestamp.fromMillis(newStartDateMs),
          desiredStartDate: Timestamp.fromMillis(newStartDateMs),
          workEndDate: Timestamp.fromMillis(newEndDateMs),
        },
        excludeCommittedId: originalApplicationId,
      });

      // 5-2. 서명 대기 계약서 재확인 후 voided 처리 (contractVoidedAt: serverTimestamp)
      for (const cRef of pendingContractRefs) {
        const cSnap = await tx.get(cRef);
        if (cSnap.exists && pendingStatuses.includes(cSnap.data()!.status as string)) {
          tx.update(cRef, {
            status: "voided",
            contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
            voidReason: "RENEWAL",
          });
        }
      }

      // 5-3. 신규 application 생성 (confirmedAt/appliedAt/createdAt: serverTimestamp)
      const newData: Record<string, unknown> = {
        ...freshData,
        // ── 근로자가 수락한 것은 **제안**이다 ──────────────────────
        //   지금 공고를 다시 읽어 약속을 재구성하지 않는다. 제안을 보낸
        //   뒤 공고가 바뀌었어도, 근로자가 본 조건과 저장되는 조건은
        //   같아야 한다.
        ...srvRenewalPromiseSnapshot(freshProposal),
        workDate: admin.firestore.Timestamp.fromMillis(newStartDateMs),
        workEndDate: admin.firestore.Timestamp.fromMillis(newEndDateMs),
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        confirmedAt: admin.firestore.FieldValue.serverTimestamp(),
        appliedAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        renewedFromApplicationId: originalApplicationId,
        status: "CONTRACT_PENDING",
        renewalDecision: null,
        renewalNotifiedAt: null,
        // ── [LATE-RENEW-EFFECTIVE-DATE-POLICY] 명시적 효력일 ──────────
        //
        //   여기는 `null` 이었다. 그러면 근무 가능 시작일이
        //   `srvLongTermEligibleOnDay` 의 confirmedAt 보정으로 결정된다:
        //
        //     desiredStartDate == null && confirmedAt > workDate
        //       → effectiveStart = confirmedAt 날짜
        //
        //   그래서 만료 뒤 연장에서 세 값이 서로 다른 말을 했다.
        //
        //     Application.workDate   = 9/21   (소급)
        //     Contract.contractStart = 9/21   (소급)
        //     eligibility            = 9/26   (보정이 조용히 당김)
        //
        //   보정 기능 자체는 건드리지 않는다 — 예전 데이터를 지킨다.
        //   다만 **정상 writer 가 그 보정에 기대지 않게** 한다. 효력일을
        //   명시적으로 적으면 셋이 처음부터 같은 날을 말한다.
        //
        //   만료 전 연장(시작 = D+1, 미래)에서는 보정이 애초에 발동하지
        //   않으므로 동작이 달라지지 않는다. 값이 드러날 뿐이다.
        desiredStartDate: admin.firestore.Timestamp.fromMillis(newStartDateMs),
        statusHistory: [],
        resignStatus: null,
        resignRequestedAt: null,
        resignRequestDate: null,
        // [BL284-01] 원관계의 파생 필드·보조 표식이 ...freshData 로 복사되지 않게
        ...SRV_RESIGN_DERIVED_RESET,
        actualResignDate: null,
        terminationStatus: null,
        terminationRequestedAt: null,
        ...SRV_TERMINATION_DERIVED_RESET, // [B6] 원관계의 자동 승인 경계가 ...freshData 로 복사되지 않게
        terminationEffectiveDate: null,
        terminationRejectReason: null,
        leaveDates: [],
        extraWorkDates: [],
        // [HIGH-2] ...freshData 스프레드로 원본 임금 집계 필드가 복사되는 것을 방지 — 새 계약은 임금 0 상태에서 시작
        wageStatus: "pending",
        finalWage: null,
        wageDetail: null,
        wageConfirmedAt: null,
        wageTransferredAt: null,
        interimSettledAmount: 0,
        // [M-1 수정 2026-07-15] lastContractRequestedAt 복사 차단 — 계약 재발송 24h 쿨다운 오작동 방지
        //   ...freshData 스프레드로 원본 시각이 복사되면 새 계약 첫 발송이 24h 이후에야 가능
        lastContractRequestedAt: null,
        // ── 서류 접근 사전동의 (원본 snapshot 승계) ──
        // [DOCUMENT-ACCESS-CONSENT-RENEWAL-POLICY]
        // ...freshData 스프레드로도 복사되지만 우연한 복사에 의존하지 않는다.
        // 자동 갱신(processContractRenewalChecks)과 동일 semantics임을 코드로 고정한다.
        // 값을 만들어내지 않는다 — 원본에 필드가 없으면 새 문서에도 없다.
        ...(freshData.documentAccessConsentGiven !== undefined && {
          documentAccessConsentGiven: freshData.documentAccessConsentGiven,
        }),
        ...(freshData.idCardConsentGiven !== undefined && {
          idCardConsentGiven: freshData.idCardConsentGiven,
        }),
        ...(freshData.documentAccessConsentVersion !== undefined && {
          documentAccessConsentVersion: freshData.documentAccessConsentVersion,
        }),
      };
      // yearMonth는 checkIn 기록 시 설정됨 — 원본 값 제거 (set()에서 FieldValue.delete() 불가)
      delete newData.yearMonth;
      tx.set(newRef, newData);

      // 5-4. 원본 renewalDecision=EXTEND + renewedToApplicationId 기록
      //
      //   [RENEWAL-PROPOSAL-COMMITMENT] EXTEND 는 **여기서만** 적는다.
      //   제안을 보낸 시점에 적으면 "갱신 성립"이라는 기존 의미가
      //   "관리자 의사"로 바뀌어, 이 값을 읽는 다섯 곳(.4B 세 화면 ·
      //   D-0 스케줄러 · 해지요청 mutex)이 모두 다른 말을 하게 된다.
      tx.update(originalRef, {
        renewalDecision: "EXTEND",
        renewedToApplicationId: newApplicationId,
        renewalProposalId: admin.firestore.FieldValue.delete(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      // 5-5. 제안을 같은 트랜잭션에서 닫는다.
      tx.update(proposalRef, {
        status: "ACCEPTED",
        newApplicationId,
        respondedByUid: callerUid,
        respondedAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });

      // 5-6. [R7-APPLICATION-LIFECYCLE.1B] 겹치는 관심을 같은 트랜잭션에서 접는다.
      //
      //   위 5-1a 가 모은 것을 여기서 적용한다 — 약속 생성·원본 EXTEND·
      //   제안 ACCEPTED 와 **한 트랜잭션**이다. 그래서 "새 약속은 생겼는데
      //   겹치는 PENDING 이 영구히 살아 있는" 부분 상태가 생기지 않는다.
      //
      //   엔진은 loser 의 `AUTO_CANCELED` + `SCHEDULE_CONFLICT` + 그 자리의
      //   `workDetailCounts[wdId].pendingCount` 만 되돌린다. 대상의 좌석을
      //   잡지 않으므로 갱신이 유지하는 기존 `totalConfirmed`(아래 5-7 주석)
      //   와 중복 쓰기가 없다. reliability 패널티도 쓰지 않는다 —
      //   근로자의 선택이 아니다.
      srvApplySeatCommitOverlap(tx, renewalOverlapPlan, {
        applicationId: newApplicationId,
        nowTs: renewalNowTs,
      });

      // [MEDIUM-3] totalConfirmed +1 제거 — 갱신은 기존 카운터 유지
      //   원본 application이 CONFIRMED 상태로 이미 totalConfirmed에 포함됨.
      //   D-0 자동 갱신(processContractRenewalChecks)도 동일하게 카운터 미조정.
      //   갱신은 계약 기간 연장이며 확정 인원 변경이 아니므로 +1 불필요.
    });

    // [R8-P3B.2 §20] 연장은 이미 커밋됐다 — 알림 실패가 되돌리지 않는다.
    try {
      await srvNotifyRenewalResponse(
        {businessId, oldApplicationId: originalApplicationId}, callerUid, true);
    } catch (e) {
      console.error("⚠️ [renewalAccepted] 알림 실패 (수락은 완료됨):", e);
    }
    try {
      const bizSnapRenew =
        await db.collection("businesses").doc(businessId).get();
      await srvNotifyContractRenewed({
        applicationId: newApplicationId,
        workerUid: (originalData.uid as string | undefined) ?? "",
        businessId,
        businessName:
          (bizSnapRenew.data()?.name as string | undefined) ??
          (originalData.businessName as string | undefined) ?? "",
        newEndDateMs,
      });
    } catch (e) {
      console.error(
        "⚠️ [createContractRenewal] 연장 알림 실패 (연장은 완료됨):", e);
    }

    return {success: true, newApplicationId};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  RENEWAL_PROPOSAL_PENDING,
  srvRenewalProposalEffectiveStatus,
  srvReadMyRenewalProposals,
};
