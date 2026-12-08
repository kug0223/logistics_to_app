// application/followups.ts — [12-06 L55] 앱이 직접 쓴 전이의 후속을 서버가 인수한다(재시도 · 멱등).
//
//   대기 지원 취소: 앱 거래가 PENDING → CANCELED(USER_CANCELED) 를 쓴 뒤, 연관 문서 정리와 운영진 알림을 앱이 순서대로
//     불렀다. 그 사이 앱이 꺼지거나 통신이 끊기면 후속이 사라졌다(판정 FSM_retro_audit_5 §8 L55).
//   초대 거절: 앱이 member_invitations 를 rejected 로 쓴 뒤 알림 callable 을 불렀다 — 같은 유실 창.
//
//   이제 두 전이를 서버 trigger(retry 선언)가 받는다.
//   · 정리 = srvCleanupInactiveApplicationData(callable 과 같은 몸통 · 거래 fence · 멱등).
//   · 알림 = 알림 영속 작업(notification_jobs · direct) 을 **결정적 작업 id** 로 접수 — 실제 발송은 작업 실행기·sweeper.
//     같은 사건이 몇 번 다시 와도 작업은 수신자당 1개, 알림 문서도 결정적 id 라 1개다.
//   · 사건 identity = 지원서 활성화 세대(재지원 뒤 다시 취소 = 다른 사건) · 초대는 초대 문서 id.
//   · 카운터는 여기서 다루지 않는다 — syncTOStats 가 원장에서 절대값으로 다시 센다(판정 B-2 반증 반영).
//   옛 앱이 계속 보내는 같은 종류의 알림 callable 은 서버가 쓰지 않고 성공으로 답한다(notifications.ts · 중복 0).
import {onDocumentUpdated} from "firebase-functions/v2/firestore";
import * as admin from "firebase-admin";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvActivationGeneration, srvNotificationJobDoc} from "../common/notify";
import {getSubAdminsWithPermission, srvBizRelationOf} from "../common/guard";
import {srvAckPermanentTriggerError, srvEventDocRef} from "../common/errors";
import {srvKstMonthDay} from "../common/kst";
import {srvResolveApplicantName} from "./shared";
import {srvCleanupInactiveApplicationData} from "../profile/account_cleanup";

/** 재시도 이벤트가 이보다 오래되면 알림은 의미가 없다 — 기록하고 끝낸다(정리는 그 전에 이미 시도). */
const SRV_FOLLOWUP_MAX_EVENT_AGE_MS = 24 * 60 * 60 * 1000;

/**
 * 대기 지원의 본인 취소 전이인가 — 앱 거래가 쓰는 모양(PENDING → CANCELED · cancelReason USER_CANCELED).
 * @param {FirebaseFirestore.DocumentData | undefined} before 이전 값
 * @param {FirebaseFirestore.DocumentData | undefined} after 이후 값
 * @return {boolean} 후속 대상인가
 */
function srvIsUserPendingCancel(
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined
): boolean {
  return !!before && !!after && before["status"] === "PENDING" &&
    after["status"] === "CANCELED" && after["cancelReason"] === "USER_CANCELED";
}

/**
 * 초대 거절 전이인가(pending → rejected).
 * @param {FirebaseFirestore.DocumentData | undefined} before 이전 값
 * @param {FirebaseFirestore.DocumentData | undefined} after 이후 값
 * @return {boolean} 후속 대상인가
 */
function srvIsInvitationRejected(
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined
): boolean {
  return !!before && !!after && before["status"] === "pending" && after["status"] === "rejected";
}

/** 지원 취소 알림 id — 지원서 + 활성화 세대(같은 사건 재실행은 같은 id · 재지원 뒤 취소는 다른 id). */
function srvAppCanceledNotificationId(applicationId: string, generation: number): string {
  return `applicationCanceled_${applicationId}_g${generation}`;
}
/** 같은 사건 · 같은 수신자의 작업 id. */
function srvAppCanceledJobId(applicationId: string, generation: number, recipientUid: string): string {
  return `direct__applicationCanceled__${applicationId}__g${generation}__${recipientUid}`;
}
function srvInvRejectedNotificationId(invitationId: string): string {
  return `memberInvitationRejected_${invitationId}`;
}
function srvInvRejectedJobId(invitationId: string): string {
  return `direct__memberInvitationRejected__${invitationId}`;
}

/**
 * 지원 취소 알림 본문 — 예전 createNotification 의 서버 구성(관계 증명 뒤 본문)과 같은 문장·이동 키.
 * @param {FirebaseFirestore.DocumentData} app 지원서(취소 뒤)
 * @param {string} applicantName 지원자 이름
 * @return {{title: string, body: string, data: Record<string, string>}} 알림 내용
 */
function srvAppCanceledContent(app: FirebaseFirestore.DocumentData, applicantName: string):
    {title: string; body: string; data: Record<string, string>} {
  const wt = String(app["selectedWorkType"] ?? app["workType"] ?? "");
  const wd = app["workDate"] instanceof admin.firestore.Timestamp ? app["workDate"] as admin.firestore.Timestamp : null;
  const day = wd ? srvKstMonthDay(wd.toMillis()) : "-";
  const data: Record<string, string> = {businessId: String(app["businessId"] ?? ""), applicationId: ""};
  if (app["toId"]) data.toId = String(app["toId"]);
  if (app["workDetailId"]) data.workDetailId = String(app["workDetailId"]);
  if (wt) data.workType = wt;
  if (wd) data.workDate = wd.toDate().toISOString();
  data.action = "applicantDetail";
  return {title: "지원 취소", body: `${applicantName}님이 ${wt} 지원을 취소했어요.\n근무일: ${day}`, data};
}

/**
 * 결정적 id 작업을 없을 때만 만든다(한 거래 · 재실행이면 0건).
 * @param {Array<{id: string, doc: Record<string, unknown>}>} jobs 작업
 * @return {Promise<number>} 새로 만든 수
 */
async function srvEnqueueDirectJobsOnce(jobs: Array<{id: string; doc: Record<string, unknown>}>): Promise<number> {
  if (jobs.length === 0) return 0;
  const refs = jobs.map((j) => db.collection(NOTIF_JOB_COL).doc(j.id));
  return db.runTransaction(async (tx) => {
    const snaps = await tx.getAll(...refs);
    let n = 0;
    snaps.forEach((s, i) => {
      if (s.exists) return;
      tx.create(refs[i], jobs[i].doc);
      n++;
    });
    return n;
  });
}

/** 너무 오래된 재시도 이벤트인가. */
function srvFollowupEventTooOld(event: {time?: string}): boolean {
  const t = event.time ? Date.parse(event.time) : NaN;
  return Number.isFinite(t) && Date.now() - t > SRV_FOLLOWUP_MAX_EVENT_AGE_MS;
}

export const onApplicationPendingCanceledFollowup = onDocumentUpdated(
  {document: "applications/{applicationId}", region: "asia-northeast3", retry: true},
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    if (!srvIsUserPendingCancel(before, after)) return;
    const appRef = srvEventDocRef([event.data?.after, event.data?.before],
      `applications/${event.params.applicationId}`, "대기 취소 후속", event.params.applicationId);
    const applicationId = appRef.id;
    if (srvFollowupEventTooOld(event)) {
      await srvAckPermanentTriggerError("onApplicationPendingCanceledFollowup", applicationId,
        new Error("EVENT_TOO_OLD"), {applicationId, recovery: "callableCleanupApplicationData 수동 호출 · 알림 생략"});
      return;
    }
    try {
      // ① 연관 문서 정리 — 지금 문서로(재지원으로 되살아났으면 fence 가 쓰기 0).
      const fresh = await appRef.get();
      if (fresh.exists) {
        const r = await srvCleanupInactiveApplicationData(fresh);
        console.log(`[대기 취소 후속] 정리 cleaned=${r.cleaned}${r.skipped ? " skip=" + r.skipped : ""}`);
      }
      // ② 운영진 알림 작업 — 이 사건(취소 시점 세대)의 수신자마다 1개.
      const gen = srvActivationGeneration(after);
      const businessId = String(after!["businessId"] ?? "");
      const applicantUid = String(after!["uid"] ?? "");
      if (!businessId) return;
      const bizSnap = await db.collection("businesses").doc(businessId).get();
      if (!bizSnap.exists) return;
      const biz = bizSnap.data() ?? {};
      // 수신자 목록(권한 판정 아님) — 예전 앱과 같은 집합: adminIds(없으면 소유자) + canManageTo 하위관리자 · 중복은 Set.
      const operators = ((biz["adminIds"] as string[] | undefined) ?? []).filter((u) => typeof u === "string" && u);
      const owner = biz["ownerId"];
      if (operators.length === 0 && typeof owner === "string" && owner) operators.push(owner);
      const subs = await getSubAdminsWithPermission(businessId, "canManageTo");
      const recipients = Array.from(new Set([...operators, ...subs])).filter((u) => u !== applicantUid && !u.includes("/"));
      if (recipients.length === 0) return;
      const name = await srvResolveApplicantName(after!, applicantUid || undefined);
      const content = srvAppCanceledContent(after!, name);
      content.data.applicationId = applicationId;
      const notificationId = srvAppCanceledNotificationId(applicationId, gen);
      const n = await srvEnqueueDirectJobsOnce(recipients.map((uid) => ({
        id: srvAppCanceledJobId(applicationId, gen, uid),
        doc: srvNotificationJobDoc("direct", {
          sourceKind: "applicationCanceled", sourceId: applicationId, recipientUid: uid, notificationId,
          payload: {userId: uid, type: "applicationCanceled", title: content.title, body: content.body,
            data: content.data, category: "admin", isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp()},
        }),
      })));
      console.log(`[대기 취소 후속] 알림 작업 새로 ${n} / 수신자 ${recipients.length}`);
    } catch (e) {
      await srvAckPermanentTriggerError("onApplicationPendingCanceledFollowup", applicationId, e,
        {applicationId, recovery: "callableCleanupApplicationData 재호출 · 알림 작업 수동 접수"});
    }
  }
);

export const onMemberInvitationRejectedFollowup = onDocumentUpdated(
  {document: "member_invitations/{invitationId}", region: "asia-northeast3", retry: true},
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    if (!srvIsInvitationRejected(before, after)) return;
    const invitationId = srvEventDocRef([event.data?.after, event.data?.before],
      `member_invitations/${event.params.invitationId}`, "초대 거절 후속", event.params.invitationId).id;
    if (srvFollowupEventTooOld(event)) {
      await srvAckPermanentTriggerError("onMemberInvitationRejectedFollowup", invitationId,
        new Error("EVENT_TOO_OLD"), {invitationId, recovery: "알림 생략"});
      return;
    }
    // [SEC-001 같은 꼴] 수신자·사업장·대상은 before 값 — 거절하는 쪽이 after 를 바꿔도 수신자를 돌릴 수 없다.
    const invitedBy = before!["invitedBy"] as string | undefined;
    const businessId = before!["businessId"] as string | undefined;
    const targetUid = before!["targetUid"] as string | undefined;
    if (!invitedBy || !businessId || invitedBy.includes("/")) return;
    try {
      const bizSnap = await db.collection("businesses").doc(businessId).get();
      // 예전 관계 증명과 같은 조건: 받는 사람이 지금 그 사업장 운영진(소유자·adminIds)일 때만.
      if (!bizSnap.exists || srvBizRelationOf(invitedBy, undefined, bizSnap.data()) === null) {
        console.log(`[초대 거절 후속] 수신자가 사업장 운영진이 아니다 — 알림 0 (inv=${invitationId})`);
        return;
      }
      const name = await srvResolveApplicantName(null, targetUid);
      const bizName = String(bizSnap.get("name") ?? "") || "사업장";
      const n = await srvEnqueueDirectJobsOnce([{
        id: srvInvRejectedJobId(invitationId),
        doc: srvNotificationJobDoc("direct", {
          sourceKind: "memberInvitationRejected", sourceId: invitationId, recipientUid: invitedBy,
          notificationId: srvInvRejectedNotificationId(invitationId),
          payload: {userId: invitedBy, type: "memberInvitationRejected", title: "관리자 초대 거절",
            body: `${name}님이 ${bizName} 관리자 초대를 거절했어요.`,
            data: {businessId, action: "memberManagement"}, category: "admin", isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp()},
        }),
      }]);
      console.log(`[초대 거절 후속] 알림 작업 새로 ${n}`);
    } catch (e) {
      await srvAckPermanentTriggerError("onMemberInvitationRejectedFollowup", invitationId, e,
        {invitationId, recovery: "알림 작업 수동 접수"});
    }
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님 · 시험용 순수 판정).
export {
  srvIsUserPendingCancel,
  srvIsInvitationRejected,
  srvAppCanceledNotificationId,
  srvAppCanceledJobId,
  srvInvRejectedNotificationId,
  srvInvRejectedJobId,
  srvAppCanceledContent,
};
