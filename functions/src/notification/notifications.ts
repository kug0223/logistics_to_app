// notification/notifications.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {getSubAdminsWithPermission, isSuperAdmin, requireAuth, srvBizRelationOf} from "../common/guard";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {srvPersistNotification} from "../common/notify";
import {kstWall} from "../common/kst";

// ═══════════════════════════════════════════════════════════
// 🔔 알림 생성 Callable — 클라이언트 직접 write 차단 후 이 함수로 단일화
// Admin SDK로 쓰므로 Firestore 보안 규칙(allow create: if false)을 우회
// ═══════════════════════════════════════════════════════════

// [.67~.69 NOTIF-AUTHORITY / NOTIF-CONTENT] createNotification 관계 증명과 본문 구성.
//   앱 정상 호출 8곳은 모두 업무 문서 id 를 싣는다. 종류가 방향을 정한다(관리자→근로자 5종 · 근로자→관리자 4종).
//   SA 를 수신자로 고르는 정상 흐름은 이 callable 에 없다(SA 경보는 서버 스캔이 직접 쓴다). 운영 공지형(systemNotice·other)은 SA 만.
//   제목·본문·이동 키는 정본 문서(사업장·지원서·초대·스케줄 요청·발신자 이름)로 서버가 만든다 — 앱 팩토리와 같은 문구.
type SrvNotifComposed = {title: string; body: string; data: Record<string, string>};
const SRV_NOTIF_SUBADMIN_PERM: Record<string, string> = {
  applicationConfirmed: "canManageTo", applicationRejected: "canManageTo", confirmationCanceled: "canManageTo",
  contractTerminating: "canManageWorkers",
};
const SRV_NOTIF_ADMIN_TO_WORKER = new Set(["applicationConfirmed", "applicationRejected", "confirmationCanceled", "contractTerminating", "memberInvitationReceived"]);
const SRV_NOTIF_WORKER_TO_ADMIN = new Set(["applicationCanceled", "scheduleChangeRequested", "memberInvitationRejected", "contractRequested"]);
const SRV_SCHEDULE_TYPE_TEXT: Record<string, string> = {LEAVE: "휴무", NO_WORK: "미출근", EXTRA_WORK: "추가근무", CANCEL_LEAVE: "휴무취소", CANCEL_EXTRA: "추가근무취소"};
function srvNotifAppStateOk(type: string, d: FirebaseFirestore.DocumentData): boolean {
  const st = String(d["status"] ?? "");
  switch (type) {
    case "applicationConfirmed": return st === "CONTRACT_PENDING" || st === "CONFIRMED";
    case "applicationRejected": return st === "REJECTED";
    case "confirmationCanceled": case "applicationCanceled": return st === "CANCELED" || st === "REJECTED" || st === "AUTO_CANCELED";
    case "contractTerminating": return d["renewalDecision"] === "TERMINATE";
    case "contractRequested": return st === "CONTRACT_PENDING" || st === "CONFIRMED";
    default: return false;
  }
}
// KST 월/일 — 앱 FormatHelper.formatDateShort 와 같은 모양
//   [SERVER-MERGE-1] DEV 배포본 이름은 srvKstMd — A 에 같은 이름(Date 인자) helper 가 있어 이름만 바꿨다(식 동일).
function srvNotifKstMd(v: unknown): string {
  const ms = v instanceof admin.firestore.Timestamp ? v.toMillis() : null;
  if (ms == null) return "-";
  const w = kstWall(ms);
  return `${w.month}/${w.day}`;
}
// 사용자 작성 사유 — 현재 앱은 data.reason, 이전 앱은 본문의 '사유: ' 줄. 한 줄 · 200자. 상태 문장을 대신하지 못한다(항상 그 뒤 '사유:' 로만 붙는다).
function srvNotifReason(data: Record<string, unknown>, rawBody: string): string | null {
  let r = typeof data["reason"] === "string" ? data["reason"] as string : null;
  if (r == null) { const m = /(?:^|\n)사유: ([^\n]*)/.exec(rawBody); r = m ? m[1] : null; }
  if (r == null) return null;
  r = r.replace(/[\r\n]+/g, " ").trim().slice(0, 200);
  return r.length > 0 ? r : null;
}
async function srvNotifRelationProof(p: {type: string; callerUid: string; recipientUid: string; businessId: string;
    data: Record<string, unknown>; rawBody: string; callerIsAdmin: boolean; callerIsSubAdminOnly: boolean; recipientIsAdmin: boolean;
    recipientRole?: string; callerName: string; businessName: string}): Promise<{reason: string; composed?: SrvNotifComposed}> {
  if (p.type === "systemNotice" || p.type === "other") return {reason: "RESERVED_TYPE"};
  // srv-common-ok: 수신자 역할 확인(호출자 인가 아님) — 슈퍼관리자에게는 업무 알림을 보내지 않는다
  if (p.recipientRole === "SUPER_ADMIN") return {reason: "RECIPIENT_SUPER_ADMIN"};
  const str = (k: string): string | null => { const v = p.data[k]; return typeof v === "string" && v.length > 0 ? v : null; };
  const owns = (d: FirebaseFirestore.DocumentData | undefined, uid: string, field: string): boolean =>
    !!d && d["businessId"] === p.businessId && (d[field] === uid || (field === "uid" && d["userId"] === uid));
  const biz = p.businessName || "사업장"; const who = p.callerName || "사용자";
  const reason = srvNotifReason(p.data, p.rawBody); const reasonLine = reason ? `\n사유: ${reason}` : "";
  const base = {businessId: p.businessId};
  if (SRV_NOTIF_ADMIN_TO_WORKER.has(p.type)) { // 관리자 → 그 사업장의 지원자·초대 대상
    if (!p.callerIsAdmin) return {reason: "TYPE_DIRECTION"};
    if (p.callerIsSubAdminOnly) {
      const need = SRV_NOTIF_SUBADMIN_PERM[p.type];
      if (!need) return {reason: "SUBADMIN_TYPE_NOT_ALLOWED"};
      const m = await db.collection("businesses").doc(p.businessId).collection("members").doc(p.callerUid).get();
      const perms = (m.data()?.["permissions"] as Record<string, boolean> | undefined) ?? {};
      if (perms[need] !== true) return {reason: "SUBADMIN_PERMISSION"};
    }
    if (p.type === "memberInvitationReceived") {
      const invId = str("invitationId"); if (!invId) return {reason: "NO_RELATION_ID"};
      const inv = (await db.collection("member_invitations").doc(invId).get()).data();
      if (!(owns(inv, p.recipientUid, "targetUid") && inv?.["invitedBy"] === p.callerUid)) return {reason: "INVITATION_MISMATCH"};
      if (inv?.["status"] !== "pending") return {reason: "EVENT_STATE"};
      return {reason: "OK", composed: {title: "관리자 초대", body: `${who}님이 ${biz}의 관리자로 초대했습니다.`,
        data: {...base, invitationId: invId, action: "memberInvitation"}}};
    }
    const appId = str("applicationId"); if (!appId) return {reason: "NO_RELATION_ID"};
    const app = (await db.collection("applications").doc(appId).get()).data();
    if (!owns(app, p.recipientUid, "uid")) return {reason: "APPLICATION_MISMATCH"};
    if (!srvNotifAppStateOk(p.type, app!)) return {reason: "EVENT_STATE"};
    const wt = String(app!["selectedWorkType"] ?? app!["workType"] ?? ""); const day = srvNotifKstMd(app!["workDate"]);
    const d = {...base, applicationId: appId};
    switch (p.type) {
      case "applicationConfirmed": return {reason: "OK", composed: {title: "지원 승인",
        body: `${biz}의 ${wt} 지원이 승인되었습니다. 관리자가 곧 계약서를 발송할 예정입니다.\n근무일: ${day}`, data: {...d, action: "applicationDetail"}}};
      case "applicationRejected": return {reason: "OK", composed: {title: "지원 거절",
        body: `${biz}의 ${wt} 지원이 거절되었습니다.${reasonLine}\n근무일: ${day}`, data: {...d, action: "applicationDetail"}}};
      case "confirmationCanceled": return {reason: "OK", composed: {title: "확정 취소",
        body: `${biz}의 ${wt} 확정이 취소되었습니다.${reasonLine}\n근무일: ${day}`, data: {...d, action: "applicationDetail"}}};
      default: return {reason: "OK", composed: {title: "계약 종료 통보", // contractTerminating
        body: `${biz}과의 계약이 ${srvNotifKstMd(app!["workEndDate"])}에 종료됩니다.`, data: {...d, screen: "mySchedule"}}};
    }
  }
  if (SRV_NOTIF_WORKER_TO_ADMIN.has(p.type)) { // 근로자 → 그 사업장 운영진: 발신자 자신의 업무 문서
    if (!p.recipientIsAdmin) return {reason: "TYPE_DIRECTION"};
    if (p.type === "scheduleChangeRequested") {
      const reqId = str("requestId"); if (!reqId) return {reason: "NO_RELATION_ID"};
      const rq = (await db.collection("schedule_change_requests").doc(reqId).get()).data();
      if (!owns(rq, p.callerUid, "applicantUid")) return {reason: "REQUEST_MISMATCH"};
      const tt = SRV_SCHEDULE_TYPE_TEXT[String(rq!["requestType"] ?? "")] ?? "스케줄변경";
      const rr = typeof rq!["reason"] === "string" && (rq!["reason"] as string).trim() ? `\n사유: ${(rq!["reason"] as string).replace(/[\r\n]+/g, " ").trim().slice(0, 200)}` : "";
      return {reason: "OK", composed: {title: `${tt} 요청`, body: `${who}님이 ${srvNotifKstMd(rq!["targetDate"])} ${tt}을(를) 요청했습니다.${rr}`,
        data: {...base, requestId: reqId, action: "scheduleChangeRequest"}}};
    }
    if (p.type === "memberInvitationRejected") {
      const q = await db.collection("member_invitations").where("targetUid", "==", p.callerUid)
        .where("businessId", "==", p.businessId).where("invitedBy", "==", p.recipientUid).where("status", "==", "rejected").limit(1).get();
      if (q.empty) return {reason: "INVITATION_MISMATCH"};
      return {reason: "OK", composed: {title: "초대 거절됨", body: `${who}님이 ${biz} 관리자 초대를 거절했습니다.`, data: {...base, action: "memberManagement"}}};
    }
    const appId = str("applicationId"); if (!appId) return {reason: "NO_RELATION_ID"};
    const app = (await db.collection("applications").doc(appId).get()).data();
    if (!owns(app, p.callerUid, "uid")) return {reason: "APPLICATION_MISMATCH"};
    if (!srvNotifAppStateOk(p.type, app!)) return {reason: "EVENT_STATE"};
    const wt = String(app!["selectedWorkType"] ?? app!["workType"] ?? ""); const day = srvNotifKstMd(app!["workDate"]);
    if (p.type === "contractRequested") return {reason: "OK", composed: {title: "계약서 요청",
      body: `${who}님이 ${biz} ${wt} 근무 계약서를 요청했습니다.\n근무일: ${day}`, data: {...base, applicationId: appId}}};
    const wd = app!["workDate"] instanceof admin.firestore.Timestamp ? (app!["workDate"] as admin.firestore.Timestamp).toDate().toISOString() : "";
    return {reason: "OK", composed: {title: "지원 취소", body: `${who}님이 ${wt} 지원을 취소했습니다.\n근무일: ${day}`,
      data: {...base, applicationId: appId, ...(app!["toId"] ? {toId: String(app!["toId"])} : {}), ...(app!["workDetailId"] ? {workDetailId: String(app!["workDetailId"])} : {}),
        ...(wt ? {workType: wt} : {}), ...(wd ? {workDate: wd} : {}), action: "applicantDetail"}}};
  }
  return {reason: "TYPE_DIRECTION"};
}

const SRV_SERVER_OWNED_NOTIF_TYPES = new Set(["applicationCanceled", "memberInvitationRejected"]);

export const createNotification = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const data = request.data as Record<string, unknown>;
    const userId = data.userId as string | undefined;
    if (!userId || typeof userId !== "string") {
      throw new HttpsError("invalid-argument", "userId가 필요합니다.");
    }
    // [12-06 L55] 서버 후속 trigger 가 주인인 알림 — 대기 지원 취소 · 관리자 초대 거절.
    //   전이(앱 거래)가 커밋되면 application/followups.ts 가 결정적 작업으로 보낸다. 옛 앱이 같은 알림을
    //   여기로 또 보내면 쓰지 않고 성공 모양으로 답한다(중복 0 · 옛 앱 오류 표시 0). 새 앱은 부르지 않는다.
    if (SRV_SERVER_OWNED_NOTIF_TYPES.has(String(data.type ?? ""))) {
      return {id: null};
    }

    // [특이사항] 알림은 항상 타인에게도 보낼 수 있어야 함 (지원자→관리자, 관리자→지원자).
    // Admin SDK 우회이므로 최상위 필드와 data 서브필드 모두 화이트리스트로 임의 저장을 차단한다.
    // data 서브필드 허용 키: FCM 딥링크 라우팅에서 실제 사용되는 키만 포함.
    // 허용 외 키는 자동 제거 — XSS·딥링크 조작 방지.
    //
    const rawData = (data.data as Record<string, unknown> | undefined) ?? {};
    // [E-1a 수정] workDetailId·workType — 관리자 알림 탭 시 WorkApplicantsDialog 딥링크에 필요
    // [E-1b 수정] expiryDate — createContractExpiringReminder FCM payload 보존
    // [E-1D/E 수정] reason — createApplicationAutoCanceled·createTOCanceled의 reason 필드 보존
    // [FCM-02] workDate 추가 — notification_screen에서 날짜 기반 DayApplicantsDialog 분기에 필요
    const allowedDataKeys = new Set([
      "screen", "action", "applicationId", "businessId", "toId",
      "requestId", "reviewId", "contractId", "attendanceId", "invitationId",
      "workDetailId", "workType", "expiryDate", "reason", "workDate",
      "settlementRequestId", "netAmount", "scheduledTransferDate",
    ]);
    const filteredData: Record<string, unknown> = {};
    for (const key of Object.keys(rawData)) {
      if (!allowedDataKeys.has(key)) continue;
      const strVal = String(rawData[key]);
      // SEC-12: 값 길이 제한 (FCM data payload는 256자 이하 권장)
      if (strVal.length > 256) continue;
      filteredData[key] = strVal;
    }

    // ── 발신자-수신자 관계 검증 ─────────────────────────────────
    // 타인에게 알림을 보낼 때: 발신자 또는 수신자가 해당 사업장의 관리자여야 한다.
    // · 관리자→근무자: 발신자(callerUid)가 adminIds에 있음 → 허용
    // · 근무자→관리자: 수신자(userId)가 adminIds에 있음 → 허용
    // · 근무자→근무자: 둘 다 adminIds에 없음 → 차단
    // SUPER_ADMIN은 모든 수신자 허용. 본인 알림(userId == callerUid)은 검증 생략.
    // [.69 NOTIF-CONTENT] 업무 알림은 서버가 정본 문서로 제목·본문·이동 키를 구성한다(아래 관계 증명이 채운다).
    let notifComposed: SrvNotifComposed | null = null;
    if (userId !== callerUid) {
      const callerSnap = await db.collection("users").doc(callerUid).get();

      // SEC-56: SUPER_ADMIN도 수신자 존재 확인 — 존재하지 않는 userId로 알림 문서 생성 차단
      if (isSuperAdmin(callerSnap.data())) {
        const recipientSnap = await db.collection("users").doc(userId).get();
        if (!recipientSnap.exists) {
          throw new HttpsError("not-found", "수신자를 찾을 수 없습니다.");
        }
      } else {
        const targetBusinessId = filteredData.businessId as string | undefined;
        if (!targetBusinessId) {
          throw new HttpsError("permission-denied", "타인에게 알림 발송 시 businessId가 필요합니다.");
        }

        // [PERF-2026-07-21] bizSnap + recipientSnap 독립 읽기 → Promise.all 병렬화
        const [bizSnap, recipientSnap] = await Promise.all([
          db.collection("businesses").doc(targetBusinessId).get(),
          db.collection("users").doc(userId).get(),
        ]);
        if (!bizSnap.exists) {
          throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
        }
        if (!recipientSnap.exists) {
          throw new HttpsError("not-found", "수신자를 찾을 수 없습니다.");
        }
        // 소유자·adminIds 관계(호출자는 이 분기에서 슈퍼관리자가 아니다 · 수신자는 역할을 보지 않는다).
        const callerIsOwnerOrAdmin = srvBizRelationOf(callerUid, callerSnap.data(), bizSnap.data()) !== null;
        const callerSubAdminBusinessIds = (callerSnap.data()?.subAdminBusinessIds ?? []) as string[];
        const callerIsAdmin = callerIsOwnerOrAdmin || callerSubAdminBusinessIds.includes(targetBusinessId);

        const recipientSubAdminBusinessIds = (recipientSnap.data()?.subAdminBusinessIds ?? []) as string[];
        const recipientIsAdmin = srvBizRelationOf(userId, undefined, bizSnap.data()) !== null ||
          recipientSubAdminBusinessIds.includes(targetBusinessId);

        // 관리자 ↔ 근무자 방향 알림만 허용 — 근무자↔근무자 스팸 차단
        // [설계] 지원자→관리자, 관리자→지원자 등 모든 업무 관계 알림을 허용한다.
        // members 서브컬렉션은 하위 관리자(sub-admin)만 존재 — 지원자·확정근무자는 소속이 없으므로
        // 멤버십 기반 체크([SEC-SENDER-VERIFY], [SEC-48])는 정상 알림 흐름을 차단함 → 제거.
        // 스팸 방어는 businessId 존재 확인 + userId 존재 확인 + worker↔worker 블록으로 충분.
        if (!callerIsAdmin && !recipientIsAdmin) {
          throw new HttpsError("permission-denied", "해당 사업장 관리자와 근무자 간 알림만 허용됩니다.");
        }
        // [.67~.69 NOTIF-AUTHORITY] 사업장 id 를 아는 것은 수신 근거가 아니다 — 알림이 가리키는 업무 문서로 관계·사건 상태를 증명하고,
        //   그 문서로 본문을 만든다. 아래 쓰기(쿨다운·rate limit·알림·팬아웃)보다 먼저.
        const proof = await srvNotifRelationProof({
          type: (data.type as string | undefined) ?? "general", callerUid, recipientUid: userId, businessId: targetBusinessId,
          data: filteredData, rawBody: (data.body as string | undefined) ?? "", callerIsAdmin,
          callerIsSubAdminOnly: callerIsAdmin && !callerIsOwnerOrAdmin, recipientIsAdmin,
          recipientRole: recipientSnap.data()?.role as string | undefined, callerName: (callerSnap.data()?.name as string | undefined) ?? "",
          businessName: (bizSnap.data()?.name as string | undefined) ?? "",
        });
        if (proof.reason !== "OK") {
          throw new HttpsError("permission-denied", "이 알림을 보낼 업무 관계를 확인할 수 없습니다.", {reason: proof.reason});
        }
        notifComposed = proof.composed ?? null;
      }
    }
    // ────────────────────────────────────────────────────────────

    // SEC-21: title/body 길이 제한, type enum 검증
    const rawTitle = data.title as string | undefined;
    const rawBody = data.body as string | undefined;
    const rawType = (data.type as string | undefined) ?? "general";
    // [Phase 2] category 필드 — 클라이언트가 명시적으로 전달하는 알림 카테고리
    // personal(근무자) / admin(관리자) / system(시스템)
    // null 이면 클라이언트가 미전달 — Firestore에 저장하지 않음 (resolvedCategory 폴백 유지)
    const ALLOWED_NOTIF_CATEGORIES = new Set(["personal", "admin", "system"]);
    const rawCategory = data.category as string | undefined;
    const validatedCategory = rawCategory && ALLOWED_NOTIF_CATEGORIES.has(rawCategory) ? rawCategory : null;
    if (!rawTitle || rawTitle.length > 100) {
      throw new HttpsError("invalid-argument", "title은 1~100자여야 합니다.");
    }
    if (rawBody && rawBody.length > 500) {
      throw new HttpsError("invalid-argument", "body는 500자 이하여야 합니다.");
    }
    // type: 영문자·숫자·언더스코어만 허용 (XSS·injection 차단), 최대 50자
    if (!/^[A-Za-z_][A-Za-z0-9_]{0,49}$/.test(rawType)) {
      throw new HttpsError("invalid-argument", "알림 타입 형식이 올바르지 않습니다.");
    }
    // [MEDIUM] 허용 목록 화이트리스트 — 임의 type 저장 차단
    // [2026-07-21] Dart NotificationType._typeToString() 값과 전수 동기화
    const ALLOWED_NOTIFICATION_TYPES = new Set([
      // 레거시 타입 (역호환 유지 — Dart enum에 없거나 철자 다름)
      "general", "contractApproved", "contractRejected", "applicationReconfirmed",
      "paymentTransferred", "toPublished", "noShow", "latePenalty",
      "renewalReminder",
      "scheduleChangeRequest",   // 레거시 (현행 Dart: scheduleChangeRequested)
      "idCardAccessRequest",     // 레거시 (현행 Dart: idCardAccessRequested)
      "REVIEW_REQUEST",          // 레거시 (현행: reviewRequest, 역직렬화 호환)
      // 지원 관련
      "newApplication", "applicationConfirmed", "applicationRejected",
      "applicationCanceled", "confirmationCanceled", "workTypeChanged",
      // 근무 관련
      "workReminder", "workCanceled",
      // 스케줄 변경
      "scheduleChangeRequested", "scheduleChangeApproved", "scheduleChangeRejected",
      // 계약 관련
      "contractRequested", "contractSignRequested", "contractSigned",
      "contractVoided", "contractExpiringReminder", "contractRenewed", "contractTerminating",
      // [RENEWAL-PROPOSAL-COMMITMENT] 제안 · 응답
      "renewalProposal", "renewalAccepted", "renewalDeclined",
      // [WORKER-CONTRACT-EXPIRY-NOTICE] 근로자 본인에게 가는 정보성 알림
      "workerContractExpiring", "workerContractEnded",
      // 퇴사/해지
      "terminationRequested", "terminationApproved", "terminationRejected",
      "resignRequested", "resignApproved", "resignRejected",
      // 급여
      "wageConfirmed", "wageTransferred", "wageCancelConfirmed", "retroactiveDeductionAlert",
      // 중간정산
      "interimSettlementRequested", "interimSettlementApproved", "interimSettlementRejected",
      "interimSettlementCompleted",
      // 리뷰
      "reviewReceived", "reviewRequest",
      // 신분증
      "idCardAccessRequested", "idCardAccessApproved", "idCardAccessRejected", "idCardAccessExpiringSoon",
      // 멤버 관리
      "memberInvitationReceived", "memberInvitationAccepted", "memberInvitationRejected",
      // TO 초대
      "toInvite", "toInviteAccepted", "toInviteDeclined", "toInviteCanceled",
      // [Phase 8.1C] JOB→WORKER 매칭 알림
      "toMatch",
      // 공고 만료
      "toPostingExpiringTomorrow", "toPostingExpired",
      // 출퇴근 재확인
      "reconfirmRequest", "reconfirmAdminWarning", "reconfirmDeclined",
      // 퇴사 리마인더
      "resignReminder",
      // 시스템
      "systemNotice", "other",
    ]);
    if (!ALLOWED_NOTIFICATION_TYPES.has(rawType)) {
      throw new HttpsError("invalid-argument", "허용되지 않는 알림 타입입니다.");
    }
    // [A4-FIX] contractRequested 타입: applicationId 기반 24h 서버 쿨다운
    // SharedPreferences 기반 클라이언트 쿨다운은 재설치·타기기로 우회 가능 → 서버 강제로 전환
    // [A4-LOOP-FIX] 다수 관리자 사업장에서 Dart가 adminIds 루프로 CF를 반복 호출 시:
    //   1번째 호출이 lastContractRequestedAt을 설정하면 2번째 호출이 쿨다운에 걸림
    //   → loopGraceMs(60초) 이내 호출은 동일 루프로 간주, 에러 없이 알림만 발송
    if (rawType === "contractRequested") {
      // [AUD-1 A11] 계약서 요청은 **근로자 본인 지원서**로만 — applicationId 필수 · 그 지원서가 data.businessId 사업장 것 ·
      //   수신자는 다른 사람(관리자). 예전: applicationId 가 없으면 쿨다운도 소속 확인도 없이 통과했고 속도 제한도 빠졌다.
      const appId = filteredData.applicationId as string | undefined;
      if (!appId || appId.includes("/")) {
        throw new HttpsError("invalid-argument", "계약서 요청에는 지원서가 필요합니다.", {code: "CONTRACT_REQUEST_APPLICATION_REQUIRED"});
      }
      if (userId === callerUid) {
        throw new HttpsError("permission-denied", "계약서 요청은 사업장 관리자에게 보냅니다.", {code: "CONTRACT_REQUEST_SELF"});
      }
      {
        const appRef = db.collection("applications").doc(appId);
        const appSnap = await appRef.get();
        if (!appSnap.exists || appSnap.data()?.businessId !== filteredData.businessId) {
          throw new HttpsError("permission-denied", "본인의 지원서에 대해서만 계약서를 요청할 수 있습니다.",
            {code: "CONTRACT_REQUEST_APPLICATION_MISMATCH"});
        }
        {
          // [SEC-NOTIF-OWN] applicationId 소유권 검증 — 타인 쿨다운 오염 + contractRequested 스팸 방지
          if (appSnap.data()?.uid !== callerUid) {
            throw new HttpsError("permission-denied", "본인의 지원서에 대해서만 계약서를 요청할 수 있습니다.");
          }
          const lastReq = appSnap.data()?.lastContractRequestedAt as FirebaseFirestore.Timestamp | undefined;
          if (lastReq) {
            const diffMs = Date.now() - lastReq.toMillis();
            const cooldownMs = 24 * 60 * 60 * 1000;
            const loopGraceMs = 60 * 1000; // 루프 내 연속 호출 허용 (다수 관리자 알림 발송)
            if (diffMs >= loopGraceMs && diffMs < cooldownMs) {
              // 1분 초과 + 24시간 미만 → 실제 재요청 쿨다운
              const remainHours = Math.ceil((cooldownMs - diffMs) / (60 * 60 * 1000));
              throw new HttpsError("resource-exhausted", `${remainHours}시간 후 재요청 가능합니다.`);
            }
            // diffMs >= cooldownMs: 쿨다운 만료 → 타임스탬프 갱신 후 발송 허용
            if (diffMs >= cooldownMs) {
              await appRef.update({lastContractRequestedAt: admin.firestore.FieldValue.serverTimestamp()});
            }
            // diffMs < loopGraceMs: 루프 내 호출 — 타임스탬프 업데이트 없이 알림만 발송
          } else {
            // 첫 번째 요청: lastContractRequestedAt 설정
            await appRef.update({lastContractRequestedAt: admin.firestore.FieldValue.serverTimestamp()});
          }
        }
      }
    }

    // [M-7 수정 2026-08-07] 발신자별 알림 rate limit — 5분 윈도우 30건 초과 차단
    // contractRequested는 위에서 이미 24h 쿨다운으로 처리, 이중 적용 방지를 위해 제외
    // [AUD-1 A11] 속도 제한은 모든 유형에 — contractRequested 도 예외 아님(관리자 수가 한도보다 훨씬 적다).
    {
      const rateLimitRef = db.collection("rate_limits").doc(`notifications_${callerUid}`);
      await db.runTransaction(async (tx) => {
        const snap = await tx.get(rateLimitRef);
        const now = Date.now();
        const windowMs = 5 * 60 * 1000; // 5분
        const maxCount = 30;
        if (snap.exists) {
          const windowStart = (snap.data()?.windowStart as FirebaseFirestore.Timestamp)?.toMillis() ?? 0;
          const count = (snap.data()?.count as number) ?? 0;
          if (now - windowStart < windowMs) {
            if (count >= maxCount) {
              throw new HttpsError("resource-exhausted", "알림 발송 한도를 초과했습니다. 잠시 후 다시 시도하세요.");
            }
            tx.update(rateLimitRef, {count: count + 1});
          } else {
            // 새 윈도우 시작
            tx.set(rateLimitRef, {windowStart: admin.firestore.Timestamp.fromMillis(now), count: 1});
          }
        } else {
          tx.set(rateLimitRef, {windowStart: admin.firestore.Timestamp.fromMillis(now), count: 1});
        }
      });
    }

    const payload: Record<string, unknown> = {
      userId,
      title: notifComposed ? notifComposed.title : rawTitle,
      body: notifComposed ? notifComposed.body : rawBody,
      type: rawType,
      data: notifComposed ? notifComposed.data : filteredData,
      isRead: false,
      createdAt: Timestamp.now(),
      // [Phase 2] category: 명시적으로 전달된 경우에만 저장 (null 이면 필드 생략)
      ...(validatedCategory !== null ? {category: validatedCategory} : {}),
    };

    // [R7-P4.4E.11C.0C.0a.5 §32] primary recipient gate — helper 가 소유한다.
    //   [§21·§27] 수신자가 탈퇴 파괴 단계면 생성 0 이 정상 결과다. 호출부에
    //   오류를 주지 않는다 — 삭제 상태를 외부에 노출하지 않는다(§29).
    const persisted = await srvPersistNotification(userId, payload);

    console.log(
      `✅ [알림 생성] created=${persisted.created} ` +
      `suppressed=${persisted.suppressed}`);

    // 서브어드민 팬아웃 — 특정 관리자 타입 알림은 해당 권한을 가진 서브어드민에게도 복사
    // [팬아웃 제외] callableApplyToTO·callableRequestResignation·callableRequestInterimSettlement는
    //   각 CF 내부에서 직접 getSubAdminsWithPermission()을 호출하므로 여기서 이중 처리 불필요
    const SUB_ADMIN_FAN_OUT: Record<string, string> = {
      contractSigned:          "canManageContract",
      applicationCanceled:     "canManageTo",
      scheduleChangeRequested: "canManageWorkers",   // 클라이언트 → createNotification 경유
      contractRequested:       "canManageContract",  // 클라이언트 → createNotification 경유
      // [REG-FCM-C-01] confirmationCanceled 제거 — userId=workerUID로 발송되는 근무자용 알림이므로
      // 서브어드민 팬아웃 시 근무자용 텍스트가 관리자에게 전달되는 오발송 발생
    };
    // [AUD-1 A11] 본인 수신 알림은 관계 확인을 건너뛰므로 fan-out 하지 않는다 — 예전: 무관한 근로자가 자기에게 보내며
    //   data.businessId 로 임의 사업장을 적으면 그 사업장 서브관리자에게 자유 문구 알림이 복제됐다(피싱).
    if (userId !== callerUid && rawType in SUB_ADMIN_FAN_OUT) {
      const requiredPerm = SUB_ADMIN_FAN_OUT[rawType];
      const fanoutBizId = filteredData.businessId as string | undefined;
      if (fanoutBizId) {
        try {
          const subAdminIds = await getSubAdminsWithPermission(fanoutBizId, requiredPerm);
          // [FANOUT-DUP] 이미 BUSINESS_ADMIN으로 알림을 받는 UID(businesses.adminIds) 제외 — 중복 발송 방지
          const bizSnap = await db.collection("businesses").doc(fanoutBizId).get();
          const bizAdminIds: string[] = (bizSnap.data()?.adminIds as string[] | undefined) ?? [];
          const newRecipients = subAdminIds.filter((id) => id !== userId && !bizAdminIds.includes(id));
          if (newRecipients.length > 0) {
            // [R7-P4.4E.11C.0C.0a.5 §33·§34·§59] fanout 은 recipient 별로
            //   독립 판정한다. 한 명이 탈퇴 중이라 생략되는 것은 오류가
            //   아니므로 전체 fanout 을 실패시키지 않는다 — all-or-nothing
            //   금지. batch 는 읽을 수 없어 recipient 별 barrier 를 같은 원자
            //   경계에 넣을 수 없으므로 helper 호출로 바꿨다. 이 batch 에는
            //   domain mutation 이 없었다(알림만) — 결합이 깨지지 않는다.
            const fanoutResults = await Promise.allSettled(
              newRecipients.map((subAdminUid) => srvPersistNotification(
                subAdminUid, {...payload, userId: subAdminUid})));
            let fanoutCreated = 0;
            let fanoutSuppressed = 0;
            let fanoutFailed = 0;
            for (const r of fanoutResults) {
              if (r.status === "rejected") fanoutFailed++;
              else if (r.value.created) fanoutCreated++;
              else fanoutSuppressed++;
            }
            console.log(
              `🔔 [팬아웃] ${rawType}: created=${fanoutCreated} ` +
              `suppressed=${fanoutSuppressed} failed=${fanoutFailed}`);
          }
        } catch (e) {
          console.error(`⚠️ [팬아웃] ${rawType} 서브어드민 알림 실패:`, e);
        }
      }
    }

    // [§30] 기존 client 스키마를 그대로 유지한다 — `{id}` 다.
    //   억제된 경우 null 이고, 클라이언트는 이미 `String?` 로 받아 로그만 한다.
    //   [§29] `ACCOUNT_DELETED` 같은 새 상태값을 노출하지 않는다.
    return {id: persisted.notificationId};
  }
);
