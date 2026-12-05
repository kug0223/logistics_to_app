// common/guard.ts — 서버 공통 검사 장치(A3b · 2026-12-03). 인증 확인 · 사업장 인가를 한 곳에서.
//
//   requireAuth(request)                      손으로 쓴 `if (!request.auth) throw …` 의 정본.
//   requireSuperAdmin(uid, msg)               슈퍼관리자 전용 callable 의 인가(users/{uid}.role) · isSuperAdmin(data) 판정만.
//   authorizeBusiness(uid, bid, opts)         대상 사업장 관계 + 목적별 capability(판정 J01–J05 · R6).
//                                             opts.perm = AND · opts.anyPerm = OR(기존 OR 보존) · opts.ownerOrAdminOnly =
//                                             하위 관리자 금지(멤버 관리 J04) · opts.deniedMessage = 업무별 문구.
//   checkBusiness(uid, bid, opts)             위와 같은 판정을 판정/null 로 — 인가 거절만 null, 운영 오류는 던진다.
//   authorizeBusinessInTx(tx, uid, bid, opts) 거래 안 판정 — 거래 밖과 같은 판정표(J03 · 계정 상태·사업장 없음·멤버 행).
//   srvDecideBizAuthz(...)                    읽은 문서로 판정만(읽기 0) — 여러 사업장 묶음(srvAuthorizeBusinesses)·후보 목록용.
//   srvAdminScope(uid, userData, sel, opts)   관리자 조회 범위(managed ∪ 배정)를 같은 판정표로 걸러 낸다.
//   srvBizHasPerm(authz, perm)                인가 통과 뒤 일부 필드만 더 좁힐 때(계좌 투영 등).
//
//   관계: 슈퍼관리자 → 소유자 → adminIds → 하위 관리자(배정 두 필드 + 현재 members 행). 역할 이름(BUSINESS_ADMIN)으로
//   capability 확인을 건너뛰지 않는다(J01). 통장사본 SUPER 금지(정책 4)·서명 열람자 등 업무별 예외는 호출부가 지킨다.
import {HttpsError} from "firebase-functions/v2/https";
import {db} from "./firebase";

/**
 * 손으로 쓴 인증 확인의 정본. 인증이 없으면 `unauthenticated`("로그인이 필요합니다.").
 *   지금 대다수(A1 꼴)와 같은 조건 — `request.auth` 가 없을 때만 거부한다.
 * @param {{auth?: {uid: string} | null}} request callable 요청
 * @return {string} 호출자 uid
 */
function requireAuth(request: {auth?: {uid: string} | null}): string {
  if (!request.auth) throw new HttpsError("unauthenticated", "로그인이 필요합니다.");
  return request.auth.uid;
}

/** members/{uid}.permissions 의 권한 플래그(앱 A5 Perm 과 같은 다섯). */
type SrvBizPerm =
  | "canManageTo" | "canManageWage" | "canManageWorkers" | "canManageContract" | "canCancelTransfer";

/** 플래그가 없을 때의 기본 거절 문구 — 지금 가장 많이 쓰는 문구(A3b_inventory §2.4). */
const SRV_BIZ_PERM_DENIED: Readonly<Record<SrvBizPerm, string>> = Object.freeze({
  canManageTo: "TO 관리 권한이 없습니다.",
  canManageWage: "급여 관리 권한이 없습니다.",
  canManageWorkers: "근로자 관리 권한이 없습니다.",
  canManageContract: "계약 관리 권한이 없습니다.",
  canCancelTransfer: "이체 취소 권한이 없습니다.",
});

/** 호출자와 사업장의 관계. subAdmin = 배정(subAdminBusinessIds·옛 subAdminOf) + 현재 멤버 행. */
type SrvBizRelation = "superAdmin" | "owner" | "admin" | "subAdmin";

interface SrvBizAuthz {
  relation: SrvBizRelation;
  callerData: FirebaseFirestore.DocumentData | undefined;
  bizData: FirebaseFirestore.DocumentData | undefined;
  /** 하위 관리자일 때 members/{uid} (목적별 추가 capability 판정용 — srvBizHasPerm). 그 밖은 undefined. */
  memberData: FirebaseFirestore.DocumentData | undefined;
}

/**
 * 인가 옵션 — 목적별 capability(판정 J01).
 *   perm             AND — 모두 true 여야 한다(급여 → 이체 취소처럼 순서대로 확인).
 *   anyPerm          OR — 하나라도 true 면 된다(계약 열람: 공고 또는 계약 · 근태 열람: 근무자 또는 급여 등 기존 OR 보존).
 *   ownerOrAdminOnly 소유자·adminIds·슈퍼관리자만 — 하위 관리자는 플래그와 무관하게 거절(멤버 관리 · 판정 J04).
 */
interface SrvBizAuthzOpts {
  perm?: SrvBizPerm | SrvBizPerm[];
  anyPerm?: SrvBizPerm[];
  deniedMessage?: string;
  ownerOrAdminOnly?: boolean;
  ownerOrAdminOnlyMessage?: string;
}

/**
 * 관계만 본다(읽기 0) — 슈퍼관리자 → 소유자 → adminIds. 그 밖은 null(배정·멤버 행은 호출자가 본다).
 * @param {string} callerUid 호출자
 * @param {FirebaseFirestore.DocumentData | undefined} callerData users/{uid}
 * @param {FirebaseFirestore.DocumentData | undefined} bizData businesses/{bid}
 * @return {SrvBizRelation | null} 관계
 */
function srvBizRelationOf(
  callerUid: string,
  callerData: FirebaseFirestore.DocumentData | undefined,
  bizData: FirebaseFirestore.DocumentData | undefined,
): SrvBizRelation | null {
  if (callerData?.role === "SUPER_ADMIN") return "superAdmin";
  if (bizData?.ownerId === callerUid) return "owner";
  const adminIds = (bizData?.adminIds as string[] | undefined) ?? [];
  if (adminIds.includes(callerUid)) return "admin";
  return null;
}

/**
 * @param {SrvBizPerm | SrvBizPerm[] | undefined} perm 인자
 * @return {SrvBizPerm[]} 확인 순서대로
 */
function srvBizPermList(perm: SrvBizPerm | SrvBizPerm[] | undefined): SrvBizPerm[] {
  if (perm === undefined) return [];
  return Array.isArray(perm) ? perm : [perm];
}

/**
 * 판정 결과에 목적별 capability 가 있는가(읽기 0) — 슈퍼관리자·소유자·adminIds 는 전부 true,
 * 하위 관리자는 members 플래그. 계좌 필드 투영처럼 "인가는 통과했고 일부 필드만 더 좁히는" 곳에 쓴다.
 * @param {SrvBizAuthz} authz authorizeBusiness 결과
 * @param {SrvBizPerm} perm 플래그
 * @return {boolean} 있으면 true
 */
function srvBizHasPerm(authz: SrvBizAuthz, perm: SrvBizPerm): boolean {
  if (authz.relation !== "subAdmin") return true;
  const flags = (authz.memberData?.permissions as Record<string, boolean> | undefined) ?? {};
  return flags[perm] === true;
}

/** srvDecideBizAuthz 가 받는 읽은 문서. */
interface SrvBizDocs {
  callerData: FirebaseFirestore.DocumentData | undefined;
  bizExists: boolean;
  bizData: FirebaseFirestore.DocumentData | undefined;
  memberExists: boolean;
  memberData: FirebaseFirestore.DocumentData | undefined;
}

/**
 * 읽은 세 문서로 인가를 판정한다(읽기 0 · 거절은 HttpsError). 거래 밖·안·묶음 집계가 같은 판정표를 쓴다(J01–J03).
 *   1. 슈퍼관리자 → 통과
 *   2. 계정 상태가 있고 active 가 아님 → permission-denied(승인 대기) — 필드 미존재는 옛 계정 호환으로 통과
 *   3. 사업장 없음 → not-found
 *   4. 소유자 · adminIds → 통과(역할 이름과 무관 — 관계로 본다)
 *   5. ownerOrAdminOnly → 거절(하위 관리자 금지 경계)
 *   6. 배정(두 필드) **그리고** 현재 멤버 행이 없으면 거절(notMemberMessage)
 *   7. perm(AND) · anyPerm(OR) 플래그
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장
 * @param {SrvBizDocs} docs 읽은 문서
 * @param {SrvBizAuthzOpts} opts 목적별 capability
 * @param {string} notMemberMessage 6 단계 거절 문구
 * @return {SrvBizAuthz} 관계와 문서
 */
function srvDecideBizAuthz(
  callerUid: string,
  businessId: string,
  docs: SrvBizDocs,
  opts: SrvBizAuthzOpts,
  notMemberMessage: string,
): SrvBizAuthz {
  const {callerData, bizData} = docs;
  if (isSuperAdmin(callerData)) return {relation: "superAdmin", callerData, bizData, memberData: undefined};
  const accountStatus = callerData?.accountStatus as string | undefined;
  if (accountStatus !== undefined && accountStatus !== "active") {
    throw new HttpsError("permission-denied", "계정 승인 대기 중입니다. 승인 후 이용 가능합니다.");
  }
  if (!docs.bizExists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
  const rel = srvBizRelationOf(callerUid, callerData, bizData);
  if (rel) return {relation: rel, callerData, bizData, memberData: undefined};
  if (opts.ownerOrAdminOnly) {
    throw new HttpsError("permission-denied", opts.ownerOrAdminOnlyMessage ?? "해당 사업장에 대한 권한이 없습니다.");
  }
  if (!srvAssignedSubAdminBusinessIds(callerData).includes(businessId) || !docs.memberExists) {
    throw new HttpsError("permission-denied", notMemberMessage);
  }
  const flags = (docs.memberData?.permissions as Record<string, boolean> | undefined) ?? {};
  for (const p of srvBizPermList(opts.perm)) {
    if (flags[p] !== true) throw new HttpsError("permission-denied", opts.deniedMessage ?? SRV_BIZ_PERM_DENIED[p]);
  }
  const any = opts.anyPerm ?? [];
  if (any.length > 0 && !any.some((p) => flags[p] === true)) {
    throw new HttpsError("permission-denied", opts.deniedMessage ?? SRV_BIZ_PERM_DENIED[any[0]]);
  }
  return {relation: "subAdmin", callerData, bizData, memberData: docs.memberData};
}

/**
 * 사업장 인가 — 거래 밖. 판정표는 srvDecideBizAuthz(대상 사업장 관계 + 목적별 capability).
 *   하위 관리자가 배정·멤버 행이 없으면 "해당 사업장에 대한 권한이 없습니다." · 플래그가 없으면 그 플래그 문구.
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장 — 대상 문서(공고·지원·근태)의 사업장이어야 한다
 * @param {SrvBizAuthzOpts} [opts] 목적별 capability
 * @return {Promise<SrvBizAuthz>} 관계와 읽은 문서
 */
async function authorizeBusiness(
  callerUid: string,
  businessId: string,
  opts: SrvBizAuthzOpts = {},
): Promise<SrvBizAuthz> {
  const bizRef = db.collection("businesses").doc(businessId);
  const [callerSnap, bizSnap, memberSnap] = await Promise.all([
    db.collection("users").doc(callerUid).get(),
    bizRef.get(),
    bizRef.collection("members").doc(callerUid).get(),
  ]);
  return srvDecideBizAuthz(callerUid, businessId, {
    callerData: callerSnap.data(), bizExists: bizSnap.exists, bizData: bizSnap.data(),
    memberExists: memberSnap.exists, memberData: memberSnap.data(),
  }, opts, "해당 사업장에 대한 권한이 없습니다.");
}

/**
 * 거래 밖 인가를 판정/null 로 — 여러 사업장을 한 번에 훑는 집계(홈 묶음 등)용. 인가 거절(permission-denied ·
 * not-found)만 null 로 바꾸고 운영 오류(Firestore 실패 등)는 그대로 던진다(실패를 "권한 없음"으로 삼키지 않는다).
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장
 * @param {SrvBizAuthzOpts} [opts] 목적별 capability
 * @return {Promise<SrvBizAuthz | null>} 통과면 판정, 거절이면 null
 */
async function checkBusiness(
  callerUid: string,
  businessId: string,
  opts: SrvBizAuthzOpts = {},
): Promise<SrvBizAuthz | null> {
  try {
    return await authorizeBusiness(callerUid, businessId, opts);
  } catch (e) {
    if (e instanceof HttpsError && (e.code === "permission-denied" || e.code === "not-found")) return null;
    throw e;
  }
}

/**
 * 사업장 인가 — 거래 안(같은 read-set 에 users·businesses·members 를 넣는다). 판정표는 거래 밖과 같다(J03 —
 *   계정 상태·사업장 없음·현재 멤버 행까지 같은 거래 문서로 본다). 거래 안 판정은 반드시 capability 를 묻는다.
 *   하위 관리자가 배정·멤버 행이 없을 때의 문구는 지금처럼 그 플래그 문구(deniedMessage)다.
 * @param {FirebaseFirestore.Transaction} tx 진행 중인 거래
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장
 * @param {SrvBizAuthzOpts} opts 목적별 capability(perm · anyPerm · ownerOrAdminOnly 중 하나 필수)
 * @return {Promise<SrvBizAuthz>} 관계와 읽은 문서
 */
async function authorizeBusinessInTx(
  tx: FirebaseFirestore.Transaction,
  callerUid: string,
  businessId: string,
  opts: SrvBizAuthzOpts,
): Promise<SrvBizAuthz> {
  const perms = srvBizPermList(opts.perm);
  const any = opts.anyPerm ?? [];
  // 거래 안 판정은 플래그로 멤버 행을 확인한다 — 플래그 없이 배정만으로 통과시키지 않는다.
  if (perms.length === 0 && any.length === 0 && !opts.ownerOrAdminOnly) {
    throw new Error("authorizeBusinessInTx: perm 이 필요합니다.");
  }
  const bizRef = db.collection("businesses").doc(businessId);
  const [callerSnap, bizSnap, memberSnap] = await Promise.all([
    tx.get(db.collection("users").doc(callerUid)),
    tx.get(bizRef),
    tx.get(bizRef.collection("members").doc(callerUid)),
  ]);
  const first = perms[0] ?? any[0];
  return srvDecideBizAuthz(callerUid, businessId, {
    callerData: callerSnap.data(), bizExists: bizSnap.exists, bizData: bizSnap.data(),
    memberExists: memberSnap.exists, memberData: memberSnap.data(),
  }, opts, opts.deniedMessage ?? (first ? SRV_BIZ_PERM_DENIED[first] : "해당 사업장에 대한 권한이 없습니다."));
}

/**
 * 호출자 문서가 슈퍼관리자인가 — 역할 이름 비교의 한 곳(사업장과 무관한 관리 도구의 인가).
 * @param {FirebaseFirestore.DocumentData | undefined} callerData users/{uid} 문서
 * @return {boolean} 슈퍼관리자면 true
 */
function isSuperAdmin(callerData: FirebaseFirestore.DocumentData | undefined): boolean {
  return callerData?.role === "SUPER_ADMIN";
}

/**
 * 슈퍼관리자 전용 callable 의 인가. users/{uid} 를 읽어 슈퍼관리자가 아니면 `permission-denied`(deniedMessage).
 *   missingMessage 를 주면 호출자 문서가 없을 때 그 문구로 `not-found` 를 먼저 던진다(지금 그렇게 하던 호출부 그대로).
 * @param {string} callerUid 호출자
 * @param {string} deniedMessage 거절 문구(지금 호출부 문구 그대로 — 통일은 판정 J07)
 * @param {{missingMessage?: string}} [opts] 문서 없음 처리
 * @return {Promise<FirebaseFirestore.DocumentData | undefined>} 호출자 문서
 */
async function requireSuperAdmin(
  callerUid: string,
  deniedMessage: string,
  opts: {missingMessage?: string} = {},
): Promise<FirebaseFirestore.DocumentData | undefined> {
  const snap = await db.collection("users").doc(callerUid).get();
  if (opts.missingMessage !== undefined && !snap.exists) throw new HttpsError("not-found", opts.missingMessage);
  const data = snap.data();
  if (!isSuperAdmin(data)) throw new HttpsError("permission-denied", deniedMessage);
  return data;
}


/**
 * 이 호출자가 지원자 서류를 볼 수 있는가 — canManageTo AND canManageWage.
 *
 * 둘 다 필요하다. canManageTo는 "이 사람을 채용 검토할 자격"이고
 * canManageWage는 "민감 급여서류에 접근할 자격"이다. 하나만으로 열면
 * 업무 권한자 전원에게 통장이 보이거나, 채용과 무관한 급여 담당자가
 * 지원자 신분증을 보게 된다.
 *
 * @param {string} callerUid 호출자
 * @param {string} businessId 사업장
 * @return {Promise<boolean>} 열람 자격 여부
 */
async function srvCanReviewApplicantDocuments(
  callerUid: string, businessId: string
): Promise<boolean> {
  const [bizSnap, userSnap] = await Promise.all([
    db.collection("businesses").doc(businessId).get(),
    db.collection("users").doc(callerUid).get(),
  ]);
  if (!bizSnap.exists) return false;
  const biz = bizSnap.data() ?? {};
  const role = userSnap.data()?.["role"] as string | undefined;
  const adminIds = (biz["adminIds"] as string[] | undefined) ?? [];
  // 사업장 소유자·관리자는 두 권한을 모두 가진 것으로 본다.
  if (role === "BUSINESS_ADMIN" &&
      (biz["ownerId"] === callerUid || adminIds.includes(callerUid))) {
    return true;
  }
  if (role === "SUPER_ADMIN") return true;
  const member = await db.collection("businesses").doc(businessId)
    .collection("members").doc(callerUid).get();
  const perms = (member.data()?.["permissions"] as Record<string, boolean>) ?? {};
  return perms.canManageTo === true && perms.canManageWage === true;
}

// [SYSTEM-INTEGRATION-R2.2] 지원 검토·초대 후보가 함께 쓰는 job-relevant allowlist.
//   두 목적 모두 "이 사람을 이번 근무에 쓸지" 판단이고 capability도 canManageTo로
//   같다. 목록이 두 벌이면 한쪽만 늘어나 민감 필드가 새어 나간다.
const APPLICANT_REVIEW_ALLOWED = new Set([
  // 신원 표시 — 누구인지
  //
  // [R7-PRE1A.2] username 을 뺐다. 그것은 **로그인 ID** 다 — 자격증명의
  //   절반을 모든 사업장에 실어 보낼 이유가 없었다. 읽는 곳을 전수로 찾아
  //   보니 본인 프로필(@아이디 표시)·로그인·슈퍼어드민 전용 CF 뿐이고,
  //   사업장 범위 조회 결과에서 이 값을 쓰는 화면은 하나도 없었다.
  //   사람을 가르는 일은 personNo 가 한다.
  "name", "koreanName", "legalName", "profileImageUrl",
  "gender", "birthDate", "bio",
  "phone", "contactPhone", "authPhone",
  "role", "accountStatus",
  // 신뢰도 — 주의할 사건이 있는지
  "isBlacklisted", "blacklistReason", "restrictedUntil", "trustScore",
  "noShowCount", "lateCount", "recentNoShowCount", "recentLateCount",
  "totalPenaltyDays", "consecutiveDays",
  // 업무 경험 — 이번 근무에 맞는지
  "totalWorkDays", "totalWorkHours", "workTypeStats",
  "preferredWorkTypes", "skills", "badges",
  "isAvailable", "availableFrom", "unavailableReason",
  // 품질
  "averageRating", "reviewCount", "rehireRate",
  // 통근 — 시/군/구 수준
  "homeRegion", "preferredJobRegions",
]);

// ═══════════════════════════════════════════════════════════
// 🔒 공통 권한 헬퍼 — SUPER_ADMIN / adminIds / ownerId / subAdminBusinessIds
// ═══════════════════════════════════════════════════════════

// [server_299 §8 · AUD-9 T1 공용화] 하위 관리자 판정 — users 배정 필드(subAdminBusinessIds · 옛 subAdminOf)는 **후보**일 뿐이다.
//   그 사업장의 **현재 멤버 행**(businesses/{bid}/members/{uid})이 있어야 하위 관리자다. 배정 필드는 해제와 경합한 trigger·
//   옛 자료로 남을 수 있지만(되살아난 배정), 멤버 행은 해제가 지우는 권위 원천이다. 권한 필드(permissions)는 여기서 보지 않는다 —
//   capability 는 각 callable 이 판정한다. assertBizAdmin 과 인라인 판정(GetUserByPhone · ReportLate · CleanupApplicationData ·
//   LogResidentNumberCopy)이 같은 판정을 쓴다.
function srvAssignedSubAdminBusinessIds(callerData: FirebaseFirestore.DocumentData | undefined): string[] {
  const ok = (x: unknown): x is string => typeof x === "string" && x.length > 0 && !x.includes("/");
  const ids = Array.isArray(callerData?.subAdminBusinessIds) ? (callerData!.subAdminBusinessIds as unknown[]).filter(ok) : [];
  const legacy = callerData?.subAdminOf;
  if (ok(legacy) && !ids.includes(legacy)) ids.push(legacy);
  return ids;
}
async function srvIsCurrentSubAdminOf(
  uid: string, businessId: string, callerData: FirebaseFirestore.DocumentData | undefined
): Promise<boolean> {
  if (!srvAssignedSubAdminBusinessIds(callerData).includes(businessId)) return false;
  const m = await db.collection("businesses").doc(businessId).collection("members").doc(uid).get();
  return m.exists;
}

async function assertBizAdmin(
  callerUid: string,
  businessId: string,
): Promise<{ callerData: FirebaseFirestore.DocumentData | undefined; bizData: FirebaseFirestore.DocumentData | undefined }> {
  const [callerSnap, bizSnap] = await Promise.all([
    db.collection("users").doc(callerUid).get(),
    db.collection("businesses").doc(businessId).get(),
  ]);
  const callerData = callerSnap.data();
  const isSuperAdmin = (callerData?.role as string | undefined) === "SUPER_ADMIN";
  if (isSuperAdmin) return { callerData, bizData: bizSnap.data() };
  // [HIGH-AUTH] pending 외국인 관리자 차단 — accountStatus 필드 존재 시 active만 허용
  const accountStatus = callerData?.accountStatus as string | undefined;
  if (accountStatus !== undefined && accountStatus !== "active") {
    throw new HttpsError("permission-denied", "계정 승인 대기 중입니다. 승인 후 이용 가능합니다.");
  }
  if (!bizSnap.exists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
  const adminIds = (bizSnap.data()?.adminIds as string[] | undefined) ?? [];
  const ownerId = bizSnap.data()?.ownerId as string | undefined;
  // [SubAdmin-PARITY] subAdminOf(레거시 단수 필드)도 후보 — [server_299 · AUD-9 T1] 하위 관리자는 현재 멤버 행이 있어야 한다(공용 판정).
  const isMember = adminIds.includes(callerUid) || ownerId === callerUid ||
    await srvIsCurrentSubAdminOf(callerUid, businessId, callerData);
  if (!isMember) {
    throw new HttpsError("permission-denied", "해당 사업장에 대한 권한이 없습니다.");
  }
  return { callerData, bizData: bizSnap.data() };
}

/**
 * 이미 읽은 호출자 문서로 여러 사업장을 같은 판정표(srvDecideBizAuthz)로 — 사업장 문서·멤버 행만 읽는다.
 *   결과: bid → 판정(통과) 또는 그 거절(HttpsError). 읽기 실패(Firestore 오류)는 그대로 던진다(거절로 삼키지 않는다).
 * @param {string} callerUid 호출자
 * @param {FirebaseFirestore.DocumentData | undefined} callerData users/{uid}
 * @param {string[]} businessIds 대상 사업장들
 * @param {SrvBizAuthzOpts} [opts] 목적별 capability
 * @return {Promise<Map<string, SrvBizAuthz | HttpsError>>} 사업장별 판정
 */
async function srvAuthorizeBusinesses(
  callerUid: string,
  callerData: FirebaseFirestore.DocumentData | undefined,
  businessIds: string[],
  opts: SrvBizAuthzOpts = {},
): Promise<Map<string, SrvBizAuthz | HttpsError>> {
  const out = new Map<string, SrvBizAuthz | HttpsError>();
  await Promise.all(businessIds.map(async (bid) => {
    const bizRef = db.collection("businesses").doc(bid);
    const [b, m] = await Promise.all([bizRef.get(), bizRef.collection("members").doc(callerUid).get()]);
    try {
      out.set(bid, srvDecideBizAuthz(callerUid, bid, {
        callerData, bizExists: b.exists, bizData: b.data(), memberExists: m.exists, memberData: m.data(),
      }, opts, "해당 사업장에 대한 권한이 없습니다."));
    } catch (e) {
      if (e instanceof HttpsError) out.set(bid, e); else throw e;
    }
  }));
  return out;
}

/**
 * 관리자 홈·집계의 사업장 범위(판정 J01). 서버가 정한다(클라이언트가 보낸 목록을 믿지 않는다).
 *   후보 = 관리 목록(managedBusinessIds · 클라이언트가 쓰는 값이라 후보일 뿐) ∪ 두 배정 필드(subAdminBusinessIds · 옛 subAdminOf).
 *   후보마다 **그 사업장과의 관계**로 따로 인가한다 — A 의 소유자이면서 B 의 하위 관리자면 A 는 소유자 규칙,
 *   B 는 현재 멤버 행 + opts 의 capability. 거절된 후보는 범위에서 뺀다.
 *   빈 후보: 관리자 계정(BUSINESS_ADMIN · 슈퍼관리자)은 빈 범위, 그 밖은 "관리자만 접근 가능합니다." — 역할은
 *   빈 범위의 응답 꼴만 고르고 사업장 인가에는 쓰지 않는다.
 *   selectedBusinessId: 관리 목록이 없는(하위 관리자 전용) 계정만 후보 안의 한 사업장으로 좁힌다(소유자 범위는 인자 무시 — 기존 그대로).
 * @param {string} callerUid 호출자
 * @param {FirebaseFirestore.DocumentData} userData users/{uid}
 * @param {unknown} selectedBusinessId 요청의 좁힐 사업장
 * @param {SrvBizAuthzOpts} [opts] 범위에 넣을 최소 capability(섹션별 capability 는 srvBizHasPerm 으로 따로)
 * @return {Promise<{businessIds: string[], authz: Map<string, SrvBizAuthz>}>} 인가된 범위
 */
async function srvAdminScope(
  callerUid: string,
  userData: FirebaseFirestore.DocumentData,
  selectedBusinessId: unknown,
  opts: SrvBizAuthzOpts = {},
): Promise<{businessIds: string[]; authz: Map<string, SrvBizAuthz>}> {
  const okId = (x: unknown): x is string => typeof x === "string" && x.length > 0 && !x.includes("/");
  const managed = Array.isArray(userData.managedBusinessIds) ?
    (userData.managedBusinessIds as unknown[]).filter(okId) : [];
  let ids = [...new Set([...managed, ...srvAssignedSubAdminBusinessIds(userData)])];
  if (ids.length === 0) {
    if (userData.role === "BUSINESS_ADMIN" || isSuperAdmin(userData)) return {businessIds: [], authz: new Map()};
    throw new HttpsError("permission-denied", "관리자만 접근 가능합니다.");
  }
  if (managed.length === 0 && typeof selectedBusinessId === "string" && selectedBusinessId.trim().length > 0) {
    const t = selectedBusinessId.trim();
    if (!ids.includes(t)) throw new HttpsError("permission-denied", "해당 사업장에 대한 접근 권한이 없습니다.");
    ids = [t];
  }
  const res = await srvAuthorizeBusinesses(callerUid, userData, ids, opts);
  const authz = new Map<string, SrvBizAuthz>();
  const businessIds: string[] = [];
  for (const b of ids) {
    const r = res.get(b);
    if (r && !(r instanceof HttpsError)) {
      authz.set(b, r);
      businessIds.push(b);
    }
  }
  return {businessIds, authz};
}

// 특정 권한을 가진 서브어드민 UID 목록 반환 (수신자 집합 구성용)
async function getSubAdminsWithPermission(
  businessId: string,
  permission: string
): Promise<string[]> {
  const usersSnap = await db
    .collection("users")
    .where("subAdminBusinessIds", "array-contains", businessId)
    .get();
  if (usersSnap.empty) return [];

  const uids = usersSnap.docs.map((d) => d.id);
  const memberSnaps = await Promise.all(
    uids.map((uid) =>
      db.collection("businesses").doc(businessId).collection("members").doc(uid).get()
    )
  );
  // 권한은 members 문서의 'permissions' 서브맵 안에 있음
  return uids.filter((_, i) => (memberSnaps[i].data()?.permissions as Record<string, unknown> | undefined)?.[permission] === true);
}

// ── 세무 identity 검토 — 권한/관계 공통 가드 ───────────────────
/**
 * [PII-B4-R1 §26·§27] 이 호출자가 이 사업장에서 세무 identity를 다룰 수 있는가.
 *
 *   canonical business authority를 쓴다. `users.businessId`는 legacy hint다 —
 *   소유자는 그 필드가 비어 있어서, 그 값만 보던 기존 경로에서는 자기
 *   사업장 근로자인데도 403이 났다(R0 실측).
 *
 * @param {string} callerUid 호출자
 * @param {string} businessId 사업장
 * @return {Promise<void>} 권한 없으면 throw
 */
/**
 * [R5-D1] 급여·임금 도메인 권한.
 *
 *   firestore.rules 의 payroll_summaries 게이트와 **같은 모양**이다:
 *     SUPER_ADMIN → owner/adminIds → members.permissions.canManageWage
 *   CF 로 읽든 직접 읽든 같은 답이 나와야 한다. 한쪽만 조이면 UI 만 막히고
 *   문은 열려 있다.
 *
 *   assertBizAdmin 은 "이 사업장 사람인가"까지만 본다. 급여는 그 위에
 *   capability 가 하나 더 필요하다.
 *
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장 — target entity 기준이어야 한다
 * @return {Promise<void>} 권한이 없으면 throw
 */
async function srvAssertWageAuthority(
  callerUid: string, businessId: string
): Promise<void> {
  const {callerData} = await assertBizAdmin(callerUid, businessId);
  const role = callerData?.role as string | undefined;
  if (role === "SUPER_ADMIN") return;
  const bizSnap = await db.collection("businesses").doc(businessId).get();
  const biz = bizSnap.data() ?? {};
  const ownerId = biz["ownerId"] as string | undefined;
  const adminIds = (biz["adminIds"] as string[] | undefined) ?? [];
  if (ownerId === callerUid || adminIds.includes(callerUid)) return;
  const m = await db.collection("businesses").doc(businessId)
    .collection("members").doc(callerUid).get();
  const perms = (m.data()?.permissions as Record<string, boolean>) ?? {};
  if (perms.canManageWage !== true) {
    throw new HttpsError("permission-denied", "급여 관리 권한이 없습니다.");
  }
}

/**
 * [R5-D1] TO·인력 운영 권한 — wage 쪽과 대칭.
 *
 *   SUPER_ADMIN → owner/adminIds → members.permissions.canManageTo
 *   TO 생성·수정 경로가 인라인으로 쓰던 판정과 같은 규칙이다. 타인의
 *   초대를 건드리는 일도 같은 자격을 요구한다.
 *
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장 — target entity 기준이어야 한다
 * @return {Promise<void>} 권한이 없으면 throw
 */
async function srvAssertToAuthority(
  callerUid: string, businessId: string
): Promise<void> {
  const {callerData} = await assertBizAdmin(callerUid, businessId);
  const role = callerData?.role as string | undefined;
  if (role === "SUPER_ADMIN") return;
  const bizSnap = await db.collection("businesses").doc(businessId).get();
  const biz = bizSnap.data() ?? {};
  const ownerId = biz["ownerId"] as string | undefined;
  const adminIds = (biz["adminIds"] as string[] | undefined) ?? [];
  if (ownerId === callerUid || adminIds.includes(callerUid)) return;
  const m = await db.collection("businesses").doc(businessId)
    .collection("members").doc(callerUid).get();
  const perms = (m.data()?.permissions as Record<string, boolean>) ?? {};
  if (perms.canManageTo !== true) {
    throw new HttpsError("permission-denied", "TO 관리 권한이 없습니다.");
  }
}

/**
 * [R7-PAYROLL-POLICY.4B] 정책 채택을 결정할 수 있는 **사업장 측 행위자**인가.
 *
 *   두 writer(사업장 기준 확인 · 지원서 기준 확인)가 같은 경계를 쓴다.
 *   하나만 넓어지면 "사업장이 확인했다" 는 말의 뜻이 두 가지가 된다.
 *
 *   경계는 firestore.rules `isAdminOf` 와 같다 — `ownerId` 또는 `adminIds`.
 *   · SubAdmin 제외: 기준을 **수정**할 수 없는 사람의 확인은 책임 근거가
 *     되지 못한다. 새 capability 도 만들지 않는다.
 *   · SUPER_ADMIN 제외: 플랫폼 운영자다. 운영지원·복구 권한이 있다는 것과
 *     사업장을 대신해 정책을 채택한다는 것은 다르다. 위임 근거가 제품에
 *     없으므로(현행 writer 중 사업장 identity 를 운영자로 대체하는 것이
 *     하나도 없다) 같은 의미로 취급하지 않는다. 막힌 사업장의 복구 경로는
 *     **관리자를 복구하는 것**이고, 그 뒤 사업장이 직접 확인한다.
 *
 * @param {string} callerUid 호출자
 * @param {string | undefined} callerRole 호출자 role
 * @param {FirebaseFirestore.DocumentData} bizData 사업장 문서
 * @return {void} 사업장 측 행위자가 아니면 throw
 */
function srvAssertBusinessPolicyActor(
  callerUid: string,
  callerRole: string | undefined,
  bizData: FirebaseFirestore.DocumentData
): void {
  const adminIds = (bizData["adminIds"] as string[] | undefined) ?? [];
  const ownerId = bizData["ownerId"] as string | undefined;
  if (adminIds.includes(callerUid) || ownerId === callerUid) return;
  if (callerRole === "SUPER_ADMIN") {
    // 운영자에게 "권한이 없다" 고만 말하면 버그로 읽힌다 — 왜인지 말한다.
    throw new HttpsError(
      "permission-denied",
      "근태·급여 기준 확인은 사업장 관리자만 할 수 있습니다. " +
        "플랫폼 운영자 확인은 사업장의 정책 채택으로 기록되지 않습니다.",
      {reason: "PLATFORM_ACTOR_NOT_BUSINESS_ACKNOWLEDGEMENT"}
    );
  }
  throw new HttpsError(
    "permission-denied", "사업장 관리자만 기준을 확인할 수 있습니다.");
}


// [Phase 6 완료] callableGetLegacyBankCleanupStatus 삭제 — diagnostic CF, 역할 완료.

// ── [POSTING-AUTH-43] 공고 권한(canManageTo) 확인을 건너뛰는 사람 ─────────────────
// 역할 이름(BUSINESS_ADMIN)이 아니라 **이 사업장**과의 관계로 본다: SA · 소유자 · adminIds.
//   다른 소유자의 사업장에 서브관리자로 배정된 BUSINESS_ADMIN 은 여기 들지 않는다 → members 권한을 본다.
function srvBypassesPostingPermission(
  callerData: FirebaseFirestore.DocumentData | undefined,
  bizData: FirebaseFirestore.DocumentData | undefined,
  callerUid: string,
): boolean {
  if (callerData?.role === "SUPER_ADMIN") return true;
  const adminIds = (bizData?.adminIds as string[] | undefined) ?? [];
  return bizData?.ownerId === callerUid || adminIds.includes(callerUid);
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  requireAuth,
  isSuperAdmin,
  requireSuperAdmin,
  SRV_BIZ_PERM_DENIED,
  srvBizRelationOf,
  srvBizHasPerm,
  srvDecideBizAuthz,
  authorizeBusiness,
  checkBusiness,
  srvAuthorizeBusinesses,
  srvAdminScope,
  authorizeBusinessInTx,
  SrvBizPerm,
  SrvBizRelation,
  SrvBizAuthz,
  SrvBizAuthzOpts,
  srvCanReviewApplicantDocuments,
  APPLICANT_REVIEW_ALLOWED,
  srvAssignedSubAdminBusinessIds,
  srvIsCurrentSubAdminOf,
  assertBizAdmin,
  getSubAdminsWithPermission,
  srvAssertWageAuthority,
  srvAssertToAuthority,
  srvAssertBusinessPolicyActor,
  srvBypassesPostingPermission,
};
