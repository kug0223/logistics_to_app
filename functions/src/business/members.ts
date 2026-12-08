// business/members.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentUpdated} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {onCall, srvAssertNotDeletingAccount} from "../common/callable";
import {serializeFirestoreData, srvAckPermanentTriggerError} from "../common/errors";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {requireAuth, requireSuperAdmin, authorizeBusiness} from "../common/guard";
import {kstWall} from "../common/kst";

// ═══════════════════════════════════════════════════════════
// 👥 초대 수락 시 user.subAdminBusinessIds 설정 (Admin SDK, 클라이언트 규칙 우회)
// ═══════════════════════════════════════════════════════════

// [server_299 · AUD-9 T2] retry:true — 일시 오류(UNAVAILABLE 등)를 ACK 로 잃지 않는다(예전 주석은 재시도를 가정했지만 설정이 없었다).
//   재실행은 멱등이다: 같은 거래가 멤버 행 현재 상태를 다시 보고 arrayUnion 한다. 영구 오류는 trigger_failures 에 남기고 ACK.
export const onMemberInvitationAccepted = onDocumentUpdated(
  {document: "member_invitations/{invitationId}", region: "asia-northeast3", retry: true},
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    if (before.status !== "pending" || after.status !== "accepted") return;

    // [SEC-001] before 값 사용 — after는 수신자가 targetUid/businessId를 변조했을 수 있음
    const targetUid = before.targetUid as string | undefined;
    const businessId = before.businessId as string | undefined;
    if (!targetUid || !businessId) {
      console.error("⚠️ [초대수락 트리거] targetUid 또는 businessId 누락", before);
      return;
    }

    // [INVITE-ROLE-GRANT] 권한 부여의 주인은 callableAcceptInvitation 이다.
    //   그 callable 은 만료(3일)·사업장·기존 멤버·계정 상태를 같은 트랜잭션에서 보고
    //   invitation·members 행·subAdminBusinessIds 를 함께 쓴다. 이 트리거는 그 결과를
    //   다시 확인할 뿐 **스스로 권한을 만들지 않는다** — 예전에는 status 전이만 보고
    //   subAdminBusinessIds 를 붙여서, 규칙이 허용한 수신자의 직접 'accepted' 쓰기가
    //   callable 의 검사를 모두 건너뛰었다(만료돼 관리자 목록에서 사라진 초대 포함).
    //   members 행이 없거나 다른 초대로 만들어졌으면 아무것도 쓰지 않는다 —
    //   멤버 해제 뒤 같은 이벤트가 다시 와도 권한이 되살아나지 않는다.
    //   [server_299 · AUD-9 T1] 멤버 행 확인과 users 갱신을 **같은 거래**로 한다. 예전에는 거래 밖에서 확인한 뒤
    //   update 해서, 그 사이에 멤버 해제(callableRemoveMember: 멤버 행 삭제 + 배정 제거 · users 를 읽는 거래)가
    //   커밋되면 해제된 사업장이 subAdminBusinessIds 에 되살아났다. 이제 해제가 먼저 커밋되면 이 거래는 멤버 행이
    //   없는 것을 보고 아무것도 쓰지 않고, 나중이면 해제가 배정을 지운다(두 거래가 users 문서에서 직렬화된다).
    const invitationId = event.params.invitationId;
    const memberRef = db.collection("businesses").doc(businessId).collection("members").doc(targetUid);
    const userRef = db.collection("users").doc(targetUid);
    try {
      const outcome = await db.runTransaction(async (tx) => {
        const memberSnap = await tx.get(memberRef);
        const member = memberSnap.exists ? memberSnap.data() : undefined;
        if (!member || member.invitationId !== invitationId || member.uid !== targetUid) return "NO_MEMBER";
        const userSnap = await tx.get(userRef);
        // [INVITE-RETRY-FIX] 탈퇴 사용자 — 재시도해도 같으므로 쓰지 않고 끝낸다(예전 NOT_FOUND code 5 처리와 같음)
        if (!userSnap.exists) return "NO_USER";
        tx.update(userRef, {
          subAdminBusinessIds: admin.firestore.FieldValue.arrayUnion(businessId),
          subAdminOf: admin.firestore.FieldValue.delete(), // 레거시 필드 정리
        });
        return "GRANTED";
      });
      if (outcome === "NO_MEMBER") {
        console.error(
          `⚠️ [초대수락 트리거] 수락 callable 이 만든 멤버 행이 없다 — 권한 부여 안 함: inv=${invitationId}`);
      } else if (outcome === "NO_USER") {
        console.error(`⚠️ [초대수락 트리거] 사용자 없음 — 재시도 없음: uid=${targetUid}`);
      } else {
        console.log(`✅ [초대수락 트리거] subAdminBusinessIds 설정 완료: uid=${targetUid}, bizId=${businessId}`);
      }
    } catch (e) {
      await srvAckPermanentTriggerError("onMemberInvitationAccepted", invitationId, e,
        {invitationId, targetUid, businessId, recovery: "callableAcceptInvitation 결과 확인 · 수동 재부여"});
    }
  }
);

/**
 * [R5-D2] 멤버 관리 권한 — 사업장 관리자와 SUPER_ADMIN 만.
 *
 *   CLAUDE.md 의 결정: 멤버 관리는 SubAdmin 을 완전히 제외한다. 권한을 준다는
 *   것은 이양이므로, 권한을 받은 사람이 또 권한을 나눠 줄 수는 없다.
 *
 *   그래서 capability 를 보지 않는다 — SubAdmin 이 모든 capability 를 갖고
 *   있어도 멤버 관리 권한은 생기지 않는다. 새 capability 를 만들지도 않는다.
 *
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장
 * @return {Promise<void>} 권한이 없으면 throw
 */
async function srvAssertMemberManagementAuthority(
  callerUid: string, businessId: string
): Promise<void> {
  // [J04] 소유자·adminIds·슈퍼관리자만 — 하위 관리자는 플래그가 모두 true 여도 거절(ownerOrAdminOnly).
  //   공용 판정표로 계정 상태(승인 대기 차단)·사업장 존재도 함께 본다.
  await authorizeBusiness(callerUid, businessId, {
    ownerOrAdminOnly: true,
    ownerOrAdminOnlyMessage: "해당 사업장 관리자만 멤버를 관리할 수 있습니다.",
  });
}

// ─── callableCheckPendingInvitation ─────────────────────────────────────────
// 특정 사용자에게 유효한 초대(3일 이내 PENDING)가 있는지 확인 (CF 이전 2026-07-13)
// 기존: Flutter에서 다중 등호필터 쿼리 → Security Rules PERMISSION_DENIED
// 수정: CF에서 Admin SDK로 쿼리 → 규칙 우회, 서버측 권한 검증
export const callableCheckPendingInvitation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId, targetUid} = (request.data ?? {}) as {
      businessId?: string;
      targetUid?: string;
    };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!targetUid || typeof targetUid !== "string" || targetUid.trim().length === 0) {
      throw new HttpsError("invalid-argument", "targetUid가 필요합니다.");
    }

    // [R5-D2] 멤버 초대 여부 조회 — 멤버 관리 권한이 필요하다.
    await srvAssertMemberManagementAuthority(callerUid, businessId);

    // 3일 이내 발송된 PENDING 초대 확인
    const expiryMs = Date.now() - 3 * 24 * 60 * 60 * 1000;
    const snap = await db.collection("member_invitations")
      .where("businessId", "==", businessId)
      .where("targetUid", "==", targetUid)
      .where("status", "==", "pending")
      .where("createdAt", ">", admin.firestore.Timestamp.fromMillis(expiryMs))
      .limit(1)
      .get();

    return {hasPending: !snap.empty};
  }
);

// ─── callableGetSentPendingInvitations ───────────────────────────────────────
// BUSINESS_ADMIN이 특정 사업장에 발송한 pending 초대 목록 (3일 이내만)
// [CF 이전 2026-07-27] member_invitations list 쿼리 rules PERMISSION_DENIED → Admin SDK 이전
export const callableGetSentPendingInvitations = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const {businessId} = (request.data ?? {}) as {businessId?: string};
    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    // [H-1 수정] businesses.adminIds 기반 검증 — managedBusinessIds(클라이언트 오염 취약) 미사용
    // [R5-D2] 멤버 관리 화면의 데이터다 — 사업장 소속만으로는 부족하다.
    //   화면은 이미 SubAdmin 에게 이 호출을 건너뛰지만, 서버가 막지 않으면
    //   직접 호출로 누가 초대됐는지 다 읽힌다.
    await srvAssertMemberManagementAuthority(uid, businessId);
    const expiryMs = Date.now() - 3 * 24 * 60 * 60 * 1000;
    const snap = await db.collection("member_invitations")
      .where("businessId", "==", businessId)
      .where("status", "==", "pending")
      .where("createdAt", ">", admin.firestore.Timestamp.fromMillis(expiryMs))
      .orderBy("createdAt", "desc")
      .limit(50)
      .get();
    return {
      invitations: snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
    };
  }
);

// ─── callableAcceptInvitation ─────────────────────────────────────────────────
// [CF-MIGRATED D4-CP1] acceptInvitation CF 이전 — 3일 만료 서버 강제
// 클라이언트 직접 Firestore 배치에서 Admin SDK로 이전 → rules 30일 루프홀 차단
export const callableAcceptInvitation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {invitationId} = (request.data ?? {}) as {invitationId?: string};
    if (!invitationId || typeof invitationId !== "string") {
      throw new HttpsError("invalid-argument", "invitationId가 필요합니다.");
    }

    const invRef = db.collection("member_invitations").doc(invitationId);

    // [RACE-FIX 2026-09-07] batch → TX 전환.
    // reject / cancel 이 TX read 이후 먼저 commit돼도
    // TX retry 시 invitation fresh read로 status 재확인 → 단일 terminal state 보장.
    // 삭제된 사업장 초대 수락 차단(business exists 검증) 추가.
    let capturedInv: FirebaseFirestore.DocumentData | undefined;
    await db.runTransaction(async (tx) => {
      // [TX 내부 read 1] 초대 — 모든 eligibility 판단은 TX snapshot 기준
      const invSnap = await tx.get(invRef);
      if (!invSnap.exists) throw new HttpsError("not-found", "초대장을 찾을 수 없습니다.");
      const inv = invSnap.data()!;
      capturedInv = inv;

      if (inv.targetUid !== callerUid) {
        throw new HttpsError("permission-denied", "본인 초대가 아닙니다.");
      }
      if (inv.status !== "pending") {
        throw new HttpsError("failed-precondition", "이미 처리된 초대입니다.");
      }
      // [D4-CP1 핵심 수정 유지] 3일 만료 서버 강제 — rules 30일 루프홀 차단
      const createdAtMs = (inv.createdAt as admin.firestore.Timestamp).toMillis();
      if (createdAtMs < Date.now() - 3 * 24 * 60 * 60 * 1000) {
        throw new HttpsError("failed-precondition", "초대 유효기간(3일)이 만료되었습니다.");
      }

      const businessId = inv.businessId as string;
      const bizRef = db.collection("businesses").doc(businessId);
      const memberRef = db.collection("businesses").doc(businessId)
        .collection("members").doc(callerUid);
      const userRef = db.collection("users").doc(callerUid);

      // [TX 내부 read 2-4] business / member / user — 병렬 조회
      const [bizSnap, memberSnap, userSnap] = await Promise.all([
        tx.get(bizRef),
        tx.get(memberRef),
        tx.get(userRef), // write 전 존재 보장 + TX 읽기 집합 편입
      ]);
      if (!bizSnap.exists) {
        throw new HttpsError("not-found", "해당 사업장이 존재하지 않습니다.");
      }
      // [12-06 감사4 #2] 운영을 종료한 사업장의 초대는 수락하지 않는다 — 종료 뒤 멤버 행·subAdminBusinessIds 가 새로 생기지 않게.
      //   같은 거래에서 사업장 문서를 읽으므로 운영 종료 거래와 겹치면 재실행에서 종료를 본다.
      if (bizSnap.get("deactivatedAt") != null) {
        throw new HttpsError("failed-precondition", "운영을 종료한 사업장이라 초대를 수락할 수 없어요.",
          {code: "BUSINESS_CLOSED"});
      }
      // [R7-P4.4E.11C.0C.0a.3 §27·§31] 탈퇴 freeze 가 선 계정의 수락을 막는다.
      //   members 행에는 이름과 전화번호가 들어간다. cleanup 직후 수락이
      //   성립하면 그 개인정보가 다시 생긴다. 이 snapshot 은 이미 읽고 있던
      //   것이다 — 추가 조회가 없다.
      srvAssertNotDeletingAccount(userSnap.data());
      // [INVITE-ROLE-GRANT] 서브관리자 권한은 사업장 데이터 열람·운영 권한이다.
      srvAssertMemberInvitationGrantAllowed(userSnap.data(), Date.now());
      if (memberSnap.exists) {
        throw new HttpsError("already-exists", "이미 해당 사업장의 멤버입니다.");
      }

      // [TX 내부 write] invitation + member + user mirror — 단일 TX atomic
      tx.update(invRef, {
        status: "accepted",
        respondedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      tx.set(memberRef, {
        uid: callerUid,
        businessId,
        name: (inv.targetName as string | undefined) ?? "",
        phone: (inv.targetPhone as string | undefined) ?? null,
        role: "WORKER",
        permissions: (inv.permissions as Record<string, boolean> | undefined) ?? {},
        invitationId,
        invitedBy: (inv.invitedBy as string | undefined) ?? null,
        addedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      // [1D-INV-FIX 유지] invitation / member doc / subAdminBusinessIds 모두 단일 TX
      tx.update(userRef, {
        subAdminBusinessIds: admin.firestore.FieldValue.arrayUnion(businessId),
        subAdminOf: admin.firestore.FieldValue.delete(), // legacy field cleanup
      });
      // [L56 r5] 초대한 관리자에게 수락 알림 — 수락과 같은 거래의 작업(예전: 커밋 뒤 · 실패 삼킴).
      {
        const adminUid = inv.invitedBy as string | undefined;
        if (adminUid) {
          {
            const memJobRef = db.collection(NOTIF_JOB_COL).doc();
            tx.create(memJobRef, srvNotificationJobDoc("direct", {
              sourceKind: "memberInvitationAccepted",
              sourceId: invitationId,
              recipientUid: adminUid,
              notificationId: `memberInvitationAccepted_${invitationId}_${memJobRef.id}`,
              payload: {
            userId: adminUid,
            type: "memberInvitationAccepted",
            title: "관리자 초대 수락",
            body: `${inv.targetName ?? "근무자"}님이 ${inv.businessName ?? ""}${inv.businessName ? " " : ""}관리자 초대를 수락했어요.`,
            data: {action: "memberManagement", businessId},
            isRead: false,
            createdAt: admin.firestore.Timestamp.now(),
          },
            }));
          }
        }
      }
    });

    // [L56 r5] 관리자 수락 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    void capturedInv;

    return {success: true};
  }
);

/**
 * [INVITE-ROLE-GRANT] 멤버(서브관리자) 초대 수락 — 권한을 받을 수 있는 계정인가.
 *
 *   블랙리스트와 **영구 제한**은 새 서브관리자 권한을 받을 수 없다. 이미 가진 권한은 여기서
 *   회수하지 않는다(수락 시점 판정뿐).
 *   [P-제한A · 판정302 §2-1 · 명시 정책 정정 12-05] **기간형(유한) 제한은 더 이상 거절하지 않는다** —
 *   권한 수락은 새 근무 약속이 아니다(제한 A = 로그인 허용 · 새 근로 약속만 차단). 권한·관계·위임·
 *   초대 유효성 · 블랙 · 영구 · freeze(deleting) 판정은 호출부 거래에서 그대로다.
 *   영구 제한(해제 시각의 KST 연도 ≥ 9999)은 따로 코드를 준다. KST 9999-01-01 00:00 은
 *   UTC 9998년이라 UTC 연도로 재면 놓친다(CheckIn 과 같은 경계).
 *
 * @param {FirebaseFirestore.DocumentData | undefined} data user 문서 데이터
 * @param {number} nowMs 판정 시각
 */
function srvAssertMemberInvitationGrantAllowed(
  data: FirebaseFirestore.DocumentData | undefined,
  nowMs: number
): void {
  if (data?.["isBlacklisted"] === true) {
    throw new HttpsError("permission-denied",
      "계정이 제한되어 초대를 수락할 수 없습니다.", {code: "ACCOUNT_BLACKLISTED"});
  }
  const ru = data?.["restrictedUntil"];
  const untilMs = ru && typeof ru.toMillis === "function" ? ru.toMillis() as number : null;
  if (untilMs == null || untilMs <= nowMs) return;
  if (kstWall(untilMs).year >= 9999) {
    throw new HttpsError("permission-denied",
      "서비스 이용이 영구 제한된 계정은 초대를 수락할 수 없습니다.",
      {code: "ACCOUNT_PERMANENTLY_RESTRICTED"});
  }
  // 유한 제한 — 허용(위 [P-제한A] 정정).
}

// ═══════════════════════════════════════════════════════════
// 🌏 외국인 근로자 목록 조회 (슈퍼관리자 전용)
// ═══════════════════════════════════════════════════════════
// [CF-MIGRATED 2026-07-17] USER list = CF 정책 준수 (feedback_user_list_cf_pattern.md)
// 이전: foreign_worker_approval_screen 직접 list 쿼리
//       allow list: if isSuperAdmin() 규칙으로 보호됐으나 USER list CF 정책 일관성 위반.
// Input:  {} (호출자 역할 서버 검증)
// Output: { users: object[] } — foreignIdNumber 있는 USER 목록
// [Phase 6] callableGetForeignWorkerUsers 제거 완료 — foreign_worker_approval_screen.dart와 함께 삭제.
// V3 외국인 목록 조회가 필요하다면 callableGetAllUsers로 대체 (role+foreignIdentityFingerprint 필터링).

// ═══════════════════════════════════════════════════════════
// 🔑 슈퍼어드민 — 사업장 관리자 목록 조회 (TO 한도 설정용)
// ═══════════════════════════════════════════════════════════
// 이전: to_limit_settings_screen users 직접 list 쿼리 (USER list CF 정책 위반)
// 현재: Admin SDK 경유 — SUPER_ADMIN 검증 후 BUSINESS_ADMIN 목록 반환
export const callableGetBusinessAdmins = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const snap = await db.collection("users")
      .where("role", "==", "BUSINESS_ADMIN")
      .orderBy("name")
      .limit(500)
      .get();
    const admins = snap.docs.map(d => {
      const data = d.data();
      return {
        uid: d.id,
        name: (data["name"] as string | undefined) ?? "이름 없음",
        businessName: (data["businessName"] as string | undefined) ?? null,
        managedBizCount: ((data["managedBusinessIds"] as unknown[] | undefined) ?? []).length,
        maxActiveTOs: (data["maxActiveTOs"] as number | undefined) ?? null,
      };
    });
    return {admins};
  }
);

// ─── callableRemoveMember ─────────────────────────────────────────────────────
// [CF-MIGRATED] Trust Boundary Charter — subAdminBusinessIds는 _protectedUserFields
// 클라이언트 직접 users/{uid} 쓰기에서 CF로 이전 (member_service.dart removeMember)
// BUSINESS_ADMIN 전용 (CLAUDE.md: 멤버 관리는 SubAdmin 완전 제외)
export const callableRemoveMember = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, uid} = (request.data ?? {}) as {businessId?: string; uid?: string};
    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!uid || typeof uid !== "string") {
      throw new HttpsError("invalid-argument", "uid가 필요합니다.");
    }

    // ── 호출자 권한 확인 (BUSINESS_ADMIN 전용, businesses.adminIds 기반 서버 검증) ──
    // [HIGH-04-FIX 동일 패턴] managedBusinessIds는 클라이언트 오염 가능 → businesses.adminIds 사용
    // [R5-D2] 인라인이던 판정을 canonical helper 로 옮겼다 — 초대 목록·초대
    //   확인 조회가 같은 판정을 쓴다. 규칙은 그대로다.
    await srvAssertMemberManagementAuthority(callerUid, businessId);
    const bizSnap = await db.collection("businesses").doc(businessId).get();
    if (!bizSnap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");

    // ── 대상 멤버 존재 확인 ──────────────────────────────────────────────────────
    const memberRef = db.collection("businesses").doc(businessId)
      .collection("members").doc(uid);
    if (!(await memberRef.get()).exists) {
      throw new HttpsError("not-found", "해당 멤버를 찾을 수 없습니다.");
    }

    // ── 트랜잭션: 멤버 삭제 + subAdminBusinessIds 서버 제거 ─────────────────────
    const userRef = db.collection("users").doc(uid);
    await db.runTransaction(async (tx) => {
      const userSnap = await tx.get(userRef);
      tx.delete(memberRef);

      const userData = userSnap.data();
      if (!userData) return;

      const subAdminIds = (userData.subAdminBusinessIds as string[] | undefined) ?? [];
      const legacySubAdminOf = userData.subAdminOf as string | undefined;
      const isSubAdminOfThisBiz =
        subAdminIds.includes(businessId) || legacySubAdminOf === businessId;

      if (isSubAdminOfThisBiz) {
        tx.update(userRef, {
          subAdminBusinessIds: admin.firestore.FieldValue.arrayRemove(businessId),
          subAdminOf: admin.firestore.FieldValue.delete(),
        });
      }
    });

    return {success: true};
  }
);

// ── callableLeaveAsSubAdmin ───────────────────────────────────────────────────
// 서브관리자가 특정 사업장에서 스스로 직책 해제 (회원탈퇴 차단 해소 경로)
// Trust Boundary: 타인(businesses/members) + 자신의 _protected 필드 수정 → CF 필수
// Input : { businessId }
// Output: { success }
export const callableLeaveAsSubAdmin = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId} = request.data as {businessId: string};
    if (!businessId) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    const userRef  = db.collection("users").doc(callerUid);
    const memberRef = db.collection("businesses").doc(businessId)
                       .collection("members").doc(callerUid);

    await db.runTransaction(async (tx) => {
      const userSnap = await tx.get(userRef);
      if (!userSnap.exists) throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");

      const subAdminIds = (userSnap.data()?.subAdminBusinessIds ?? []) as string[];
      // [12-06 감사4 #4] 옛 필드(subAdminOf)만 가진 서브관리자도 같은 사업장 소속으로 본다 — callableRemoveMember 와 같은 판정.
      //   예전에는 새 배열에 없으면 성공만 돌려주고 아무것도 바꾸지 않아, 앱(옛 필드도 읽는다)에 그 사업장이 계속 남았다.
      const legacySubAdminOf = userSnap.data()?.subAdminOf as string | undefined;
      const isLegacy = legacySubAdminOf === businessId;
      if (!subAdminIds.includes(businessId) && !isLegacy) {
        // 이미 해제된 상태이면 멱등 처리 (에러 없이 성공 반환)
        return;
      }

      // 1. members 서브컬렉션 삭제 (존재하지 않아도 무해)
      const memberSnap = await tx.get(memberRef);
      if (memberSnap.exists) {
        tx.delete(memberRef);
      }

      // 2. users.subAdminBusinessIds 에서 해당 businessId 제거 (+ 옛 필드가 이 사업장이면 같이 지운다)
      tx.update(userRef, {
        subAdminBusinessIds: admin.firestore.FieldValue.arrayRemove(businessId),
        ...(isLegacy ? {subAdminOf: admin.firestore.FieldValue.delete()} : {}),
      });
    });

    return {success: true};
  }
);
