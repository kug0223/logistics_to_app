// profile/users.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import {getFirestore, type Firestore} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {srvPersonRef} from "../common/application";
import {
  APPLICANT_REVIEW_ALLOWED,
  assertBizAdmin,
  srvAssignedSubAdminBusinessIds,
  isSuperAdmin as isSuperAdminData,
  requireAuth,
  requireSuperAdmin,
  authorizeBusiness,
  srvBizHasPerm,
} from "../common/guard";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";

// ═══════════════════════════════════════════════════════════
// 🔧 사업장/TO 주소 필드 마이그레이션 (1회성)
// ═══════════════════════════════════════════════════════════

/**
 * 주소 문자열에서 시/군/구 추출
 * @param {string | undefined} address 전체 주소 문자열
 * @return {string | null} 시/군/구 문자열 또는 null
 */
function parseAddressCity(address: string | undefined): string | null {
  if (!address) return null;
  const parts = address.split(" ");
  if (parts.length < 2) return null;
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    const isCityLike = part.endsWith("시") ||
      part.endsWith("구") || part.endsWith("군");
    if (isCityLike) {
      const isTopLevel = part.includes("특별") ||
        part.includes("광역") || part.endsWith("도");
      if (i > 0 || !isTopLevel) return part;
    }
  }
  return parts.length > 1 ? parts[1] : null;
}

/**
 * 주소 문자열에서 읍/면/동 추출
 * @param {string | undefined} address 전체 주소 문자열
 * @return {string | null} 읍/면/동 문자열 또는 null
 */
function parseAddressDistrict(address: string | undefined): string | null {
  if (!address) return null;
  const parts = address.split(" ");
  for (const part of parts) {
    const isDistrictLike = part.endsWith("동") ||
      part.endsWith("읍") || part.endsWith("면") || part.endsWith("리");
    if (isDistrictLike && !/\d/.test(part)) return part;
  }
  return null;
}

export const migrateAddressFields = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    // SUPER_ADMIN만 호출 가능
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    // [PERF-GUARD] 이미 완료된 마이그레이션 재실행 방지 — 전체 컬렉션 스캔(고비용) 차단
    const migrationStatus = await db.collection("admin_settings").doc("migration_status").get();
    if (migrationStatus.data()?.addressFieldsMigratedAt != null) {
      return {
        bizUpdated: 0,
        toUpdated: 0,
        skipped: true,
        completedAt: migrationStatus.data()!.addressFieldsMigratedAt,
        message: "마이그레이션이 이미 완료되었습니다.",
      };
    }

    const db2: Firestore = getFirestore();
    const BATCH_LIMIT = 499;
    let bizUpdated = 0;
    let toUpdated = 0;

    /**
     * 누적된 업데이트를 500개 단위로 나눠 커밋
     * @param {Array} ops - 업데이트 대상 목록
     */
    async function commitInChunks(
      ops: Array<{
        ref: FirebaseFirestore.DocumentReference;
        fields: Record<string, string>;
      }>
    ): Promise<void> {
      for (let i = 0; i < ops.length; i += BATCH_LIMIT) {
        const chunk = ops.slice(i, i + BATCH_LIMIT);
        const batch = db2.batch();
        for (const op of chunk) batch.update(op.ref, op.fields);
        await batch.commit();
      }
    }

    // 1. businesses 마이그레이션 — 500건 단위 페이지네이션 (전체 스캔 메모리 초과 방지)
    let lastBizDoc: FirebaseFirestore.DocumentSnapshot | null = null;
    while (true) {
      let bizQuery: FirebaseFirestore.Query = db2.collection("businesses").limit(500);
      if (lastBizDoc) bizQuery = bizQuery.startAfter(lastBizDoc);
      const bizSnap = await bizQuery.get();
      if (bizSnap.empty) break;
      const bizOps: Array<{
        ref: FirebaseFirestore.DocumentReference;
        fields: Record<string, string>;
      }> = [];
      for (const doc of bizSnap.docs) {
        const data = doc.data();
        if (data.city || data.district) continue;
        const address = data.address as string | undefined;
        const city = parseAddressCity(address);
        const district = parseAddressDistrict(address);
        if (city || district) {
          bizOps.push({
            ref: doc.ref,
            fields: {
              ...(city ? {city} : {}),
              ...(district ? {district} : {}),
            },
          });
          bizUpdated++;
        }
      }
      await commitInChunks(bizOps);
      if (bizSnap.size < 500) break;
      lastBizDoc = bizSnap.docs[bizSnap.docs.length - 1];
    }

    // 2. tos 마이그레이션 — 500건 단위 페이지네이션
    let lastTosDoc: FirebaseFirestore.DocumentSnapshot | null = null;
    while (true) {
      let tosQuery: FirebaseFirestore.Query = db2.collection("tos").limit(500);
      if (lastTosDoc) tosQuery = tosQuery.startAfter(lastTosDoc);
      const tosSnap = await tosQuery.get();
      if (tosSnap.empty) break;
      const tosOps: Array<{
        ref: FirebaseFirestore.DocumentReference;
        fields: Record<string, string>;
      }> = [];
      for (const doc of tosSnap.docs) {
        const data = doc.data();
        if (data.businessCity || data.businessDistrict) continue;
        const address = data.businessAddress as string | undefined;
        const city = parseAddressCity(address);
        const district = parseAddressDistrict(address);
        if (city || district) {
          tosOps.push({
            ref: doc.ref,
            fields: {
              ...(city ? {businessCity: city} : {}),
              ...(district ? {businessDistrict: district} : {}),
            },
          });
          toUpdated++;
        }
      }
      await commitInChunks(tosOps);
      if (tosSnap.size < 500) break;
      lastTosDoc = tosSnap.docs[tosSnap.docs.length - 1];
    }

    // 완료 마커 저장 — 다음 호출 시 fast-fail
    await db.collection("admin_settings").doc("migration_status").set({
      addressFieldsMigratedAt: admin.firestore.FieldValue.serverTimestamp(),
      updatedBy: callerUid,
      bizUpdated,
      toUpdated,
    }, {merge: true});

    console.log(`✅ 마이그레이션 완료: businesses=${bizUpdated}, tos=${toUpdated}`);
    return {bizUpdated, toUpdated};
  }
);

// ── callableMigratePhoneFields ──────────────────────────────
// phone → authPhone 마이그레이션 (SUPER_ADMIN 전용)
// 기존 사용자의 phone 필드를 authPhone으로 복사 + phoneVerificationLevel 추론 설정
// passVerifiedAt이 있으면 identity_verified, 없으면 otp_verified
//
// Input:  { dryRun?: boolean, startAfter?: string }
//   - dryRun: true면 write 없이 건수만 반환
//   - startAfter: 이전 응답의 nextCursor (pagination용 문서 ID)
// Output: { scanned, targets, migrated, skipped, alreadyMigrated, hasMore, nextCursor, dryRun }
//
// [설계 원칙] Firestore where("authPhone","==",null)은 필드가 명시적으로 null인 문서만 반환하며
//             authPhone 필드 자체가 없는 기존 문서를 탐색하지 않음.
//             cursor pagination으로 전체 users 컬렉션을 읽고 애플리케이션 레벨에서
//             !data.authPhone && data.phone 조건을 판정하여 누락 없이 처리함.
//             dryRun=true로 먼저 scanned/targets 건수를 확인한 후 실제 migration 실행 권장.
export const callableMigratePhoneFields = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");

    const {dryRun: dryRunParam, startAfter} =
      (request.data as {dryRun?: boolean; startAfter?: string}) ?? {};
    const isDryRun = !!dryRunParam;
    const BATCH_SIZE = 500;

    // cursor pagination — startAfter 문서 ID 기준으로 다음 배치 시작
    let query = db.collection("users").orderBy("__name__").limit(BATCH_SIZE);
    if (startAfter && typeof startAfter === "string") {
      const cursorDoc = await db.collection("users").doc(startAfter).get();
      if (cursorDoc.exists) {
        query = query.startAfter(cursorDoc);
      }
    }
    const snap = await query.get();

    let scanned = 0;
    let targets = 0;
    let migrated = 0;
    let skipped = 0;
    let alreadyMigrated = 0;
    const writeBatch = db.batch();

    for (const doc of snap.docs) {
      scanned++;
      const data = doc.data();

      // authPhone이 이미 있는 문서는 마이그레이션 완료 (필드 존재 여부 앱 레벨 판정)
      if (data["authPhone"]) {
        alreadyMigrated++;
        continue;
      }

      // phone 필드가 없으면 마이그레이션 불필요 (phone-없는 계정)
      const phone = data["phone"] as string | undefined;
      if (!phone) {
        skipped++;
        continue;
      }

      // !authPhone && phone → 마이그레이션 대상
      targets++;
      const passVerifiedAt = data["passVerifiedAt"];
      const level = passVerifiedAt ? "identity_verified" : "otp_verified";

      if (!isDryRun) {
        writeBatch.update(doc.ref, {
          authPhone: phone,
          phoneVerificationLevel: level,
        });
        migrated++;
      }
    }

    if (!isDryRun && migrated > 0) await writeBatch.commit();

    const hasMore = snap.docs.length === BATCH_SIZE;
    const nextCursor = hasMore ? snap.docs[snap.docs.length - 1].id : null;

    return {scanned, targets, migrated, skipped, alreadyMigrated, hasMore, nextCursor, dryRun: isDryRun};
  }
);

// 👥 사용자 배치 조회 (서버 사이드 소속 검증)
// ═══════════════════════════════════════════════════════════
/**
 * 관리자가 자신의 사업장 소속 근무자 정보를 일괄 조회하는 CF.
 *
 * 보안:
 *   - 호출자 역할(BUSINESS_ADMIN / SUB_ADMIN / SUPER_ADMIN) 서버 검증
 *   - 요청 UID 중 해당 businessId 소속 아닌 것 제외 (SUPER_ADMIN 예외)
 *   - ci, residentNumber, foreignIdNumber, idCardImageUrl,
 *     signatureBase64, sealBase64, bankbookImageUrl 필드 제거
 *   - accountNumber는 민감 필드로 제거하여 반환하지 않음
 *
 * 입력: { uids: string[], businessId: string }  (uids 최대 30개)
 * 출력: { users: Record<uid, SafeUserData> }
 */
export const callableGetUsersBatch = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  srvHandleGetUsersBatch
);
/**
 * [bundle3 · 읽기 묶음] callableGetUsersBatch 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetUsersBatch(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);

    const uids = request.data.uids as string[] | undefined;
    const businessId = request.data.businessId as string | undefined;
    // [R1.2.1] purpose-scoped projection.
    //   "applicantReview" = 지원 검토 단계에서 지원자를 판단하기 위한 조회.
    //   permission(누가 볼 수 있는가)과 purpose limitation(무엇을 위해 보는가)은
    //   다른 문제다. 급여 담당 권한을 가진 BUSINESS_ADMIN이라도 아직 확정되지
    //   않은 지원자의 계좌를 '지원 검토' 목적으로 받을 이유는 없다.
    //   purpose 미지정 = 기존 semantics 그대로 — 확정명단·급여 화면 영향 없음.
    //
    // [PII-DOC-R0.1 / INV-1] "workerDirectory" = 목록·운영 화면이 사람을
    //   **식별하고 연락하기 위한** 조회다. 지원자 목록·근태 현황·퇴사/일정
    //   요청·계약 만료 목록이 전부 여기에 속한다.
    //
    //   이 화면들이 쓰는 것은 이름·나이·성별·연락처·평점 정도인데, 지금까지는
    //   같은 CF가 계좌 3필드까지 함께 실어 보냈다. UI가 그리지 않는다는 것은
    //   데이터가 가지 않았다는 뜻이 아니다 — payload에 실리면 이미 나간 것이다.
    //
    //   applicantReview와 달리 **추가 권한을 요구하지 않는다.** 이 목적은
    //   기존 membership 검증으로 충분하고, 여기서 canManageTo를 요구하면
    //   근태·계약 담당자가 이름조차 못 읽는 regression이 된다.
    //   좁히는 것은 permission이 아니라 payload다.
    const purpose = request.data.purpose as string | undefined;
    const isApplicantReview = purpose === "applicantReview";
    const isWorkerDirectory = purpose === "workerDirectory";
    if (purpose !== undefined && !isApplicantReview && !isWorkerDirectory) {
      throw new HttpsError(
        "invalid-argument", `허용되지 않는 purpose 값: ${purpose}`);
    }

    if (!uids || !Array.isArray(uids) || uids.length === 0) return {users: {}};
    if (uids.length > 30) {
      throw new HttpsError("invalid-argument", "uid는 최대 30개까지 요청 가능합니다.");
    }
    if (!uids.every((u) => typeof u === "string" && u.length > 0)) {
      throw new HttpsError("invalid-argument", "uids 배열의 모든 요소는 비어있지 않은 문자열이어야 합니다.");
    }
    if (!businessId) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // 호출자 인가 — [J05] 사업장 관계(소유자·adminIds·슈퍼관리자) 또는 하위 관리자(두 배정 필드 + 현재 멤버 행) ·
    //   계정 상태. 역할 이름으로 경로를 가르지 않는다(다른 사업장 소유자도 이 사업장 하위 관리자면 플래그를 본다).
    //   users.managedBusinessIds 는 인가 근거가 아니다(H-07 · businesses 문서가 단일 진실 소스).
    //   [R1.2.1] 지원 검토(applicantReview)의 canonical capability 는 canManageTo — 목록·승인/거절과 같은 경계.
    const callerSnap = await db.collection("users").doc(callerUid).get();
    if (!callerSnap.exists) {
      throw new HttpsError("not-found", "호출자 정보를 찾을 수 없습니다.");
    }
    const ubAuthz = await authorizeBusiness(callerUid, businessId, isApplicantReview ? {perm: "canManageTo"} : {});
    const isSuperAdmin = ubAuthz.relation === "superAdmin";

    // [SEC-BANK-FILTER] 계좌정보 필드는 관계 + canManageWage — 소유자·adminIds·슈퍼관리자는 급여 지급 목적으로
    //   허용(SEC-41), 하위 관리자는 canManageWage 플래그(UI 에서도 숨기지만 CF 응답에서도 제외 · data-level 보호).
    const callerCanManageWage = srvBizHasPerm(ubAuthz, "canManageWage");

    // [P1-UB-01] non-SUPER_ADMIN에 대해 요청 UID를 business-scoped application으로 검증
    // members 컬렉션은 SubAdmin/Admin 전용 → 일반 근로자 커버 안 됨
    // applications = worker-business canonical relation (status 필터 없음 — historical worker 포함)
    // uid in [...] 단일 필드 auto-index 사용 → businessId+uid composite index 불필요
    // in-memory businessId 필터로 cross-business 관계 제외 (Firestore 쿼리 실패 시 예외 전파 = fail-closed)
    const uniqueUids = [...new Set(uids)];

    let validUids: Set<string>;
    if (isSuperAdmin) {
      // SUPER_ADMIN은 arbitrary uid lookup 가능 — 기존 semantics 유지 (SupportReviewQueue 등)
      validUids = new Set(uniqueUids);
    } else {
      const appSnap = await db.collection("applications")
        .where("uid", "in", uniqueUids)
        .get();
      validUids = new Set(
        appSnap.docs
          .map((d) => {
            const appData = d.data();
            return appData.businessId === businessId
              ? (appData.uid as string | undefined)
              : undefined;
          })
          .filter((u): u is string => typeof u === "string")
      );
    }

    // Admin SDK 배치 조회 (Firestore 보안 규칙 우회 — 서버 검증으로 대체)
    // uniqueUids 사용 — 중복 uid 입력 시 불필요한 읽기 방지
    const refs = uniqueUids.map((uid) => db.collection("users").doc(uid));
    const snaps = await db.getAll(...refs);

    // 반환 제외 민감 필드 (FCM 토큰은 서버 전송 전용 — 클라이언트 노출 금지)
    // SEC-41 수정: accountNumber는 관리자(급여 지급 목적)에게만 허용
    // — 이 CF는 이미 사업장 인가(authorizeBusiness) 통과 후에만 실행됨
    const SENSITIVE_FIELDS = new Set([
      "ci", "residentNumber", "foreignIdNumber",
      // [PII-B4-R1 §44] 원본 경로도 generic DTO 에 싣지 않는다.
      //   Storage는 소유자만 읽을 수 있지만, 경로 자체가 문서 존재와
      //   명명 규칙을 드러낸다. 원본 접근은 전용 callable 만 한다.
      "idCardImageUrl", "idCardImagePath",
      "signatureBase64", "sealBase64", "bankbookImageUrl",
      // [R7-P4.4E.11B.1A §30] 통장사본 cleanup 제어 상태 — internal server
      //   state 다. 어떤 화면에도 Storage 경로를 내보내지 않는다.
      "bankbookCleanupPendingPaths",
      "fcmToken", "fcmTokens",
      "passwordHistory",  // 비밀번호 해시 이력 — 오프라인 딕셔너리 공격에 활용 가능
      "ciHash",           // CI 해시 — 개인식별정보
      "phoneHash",        // 전화번호 해시 — 개인정보
      // accountNumber/bankName/accountHolder/bankVerificationStatus:
      // BUSINESS_ADMIN/SUPER_ADMIN 허용 (SEC-41), SubAdmin은 canManageWage 여부로 분기 (아래 BANK_ONLY_FIELDS 참고)
    ]);
    // SubAdmin canManageWage=false 시 추가 필터링 대상 — 급여 운영 전용 필드
    const BANK_ONLY_FIELDS = new Set(["accountNumber", "bankName", "accountHolder", "bankVerificationStatus"]);

    // [R1.2.1] 지원 검토 목적의 **allowlist**.
    //
    //   denylist가 아니라 allowlist다. users 문서에 필드가 새로 생길 때
    //   denylist는 그 필드를 조용히 통과시키지만 allowlist는 막는다.
    //   "이 목적에 필요한 것"을 적는 편이 "이 목적에 위험한 것"을 빠짐없이
    //   적는 것보다 안전하다.
    //
    //   기준: 관리자가 '이 지원자를 이번 근무에 쓸지' 판단하는 데 쓰는 정보.
    //   급여 계좌·통장사본·신분증·주민/외국인등록번호·PASS 상세·서명/인감은
    //   호출자가 canManageWage를 가졌더라도 이 목적에서는 나가지 않는다.
    //   정확한 주거 주소 대신 homeRegion(시/군/구)만 나간다.
    // allowlist는 모듈 레벨 APPLICANT_REVIEW_ALLOWED 한 벌을 쓴다.

    const users: Record<string, Record<string, unknown>> = {};
    for (const snap of snaps) {
      if (!snap.exists) continue;
      // [P1-UB-01] cross-business / 무관 UID 차단 — application relation 없는 UID 응답 제외
      // valid uid → 반환, outsider uid → 제외 (batch semantics 보존 — stale uid 1개로 전체 실패 없음)
      if (!validUids.has(snap.id)) continue;
      const data = snap.data()!;

      // 민감 필드 제거 후 반환
      const safeData: Record<string, unknown> = {};
      for (const [key, value] of Object.entries(data)) {
        if (SENSITIVE_FIELDS.has(key)) continue;
        // [SEC-BANK-FILTER] canManageWage=false SubAdmin은 계좌정보 제외 (data minimization)
        if (!callerCanManageWage && BANK_ONLY_FIELDS.has(key)) continue;
        // [CONSENT-R4] 목적 미지정(generic) 조회는 역할과 무관하게 계좌 3필드를 싣지 않는다.
        //   계좌·통장사본 열람은 목적·관계·판본·30일 상한을 보는 전용 경로만 한다.
        if (purpose === undefined && BANK_ONLY_FIELDS.has(key)) continue;
        // [R1.2.1] purpose limitation — 역할과 무관하게 적용된다.
        if (isApplicantReview && !APPLICANT_REVIEW_ALLOWED.has(key)) continue;
        // [PII-DOC-R0.1 / INV-1] 목록·운영 조회 — 계좌는 어떤 역할에도 안 나간다.
        if (isWorkerDirectory && !WORKER_DIRECTORY_ALLOWED.has(key)) continue;
        safeData[key] = value;
      }
      users[snap.id] = safeData;
    }

    // [R7-PRE1A.1] 사업장 안에서 사람을 가리키는 번호.
    //   여기가 유일한 배포 지점이다 — 지원자 목록·당일명단·계약·급여·근태·
    //   Excel·PDF 가 전부 이 CF 로 사람을 읽는다. 각 화면이 따로 조회하면
    //   어느 한 곳은 빠지고, 빠진 곳에서 동명이인이 합쳐진다.
    //
    // [R7-PRE1A.2] **읽기만 한다.** 없는 번호를 여기서 만들지 않는다 —
    //   조회가 상태를 바꾸면 번호가 "누가 먼저 화면을 열었는가"로 정해진다.
    const personNos = await srvPersonNosFor(
      businessId, Object.keys(users).filter((u) => validUids.has(u)));
    for (const [uid, no] of Object.entries(personNos)) {
      if (users[uid]) users[uid]["personNo"] = no;
    }

    return {users};
}

/**
 * callableGetAllUsers — 슈퍼관리자 전용 전체 사용자 목록 조회
 *
 * Firestore rules M-3: users list는 슈퍼어드민만 허용하나,
 * 클라이언트 직접 쿼리 대신 CF 경유로 민감 필드 제거 후 반환.
 *
 * 보안:
 *   - 슈퍼어드민 역할 커스텀 클레임 서버 검증
 *   - ci, residentNumber, foreignIdNumber, idCardImageUrl,
 *     signatureBase64, sealBase64, bankbookImageUrl 필드 제거
 *   - fcmToken, passwordHistory, ciHash, phoneHash, accountNumber 제거
 *
 * 입력: 없음
 * 출력: { users: SafeUserData[] }  (createdAt 내림차순, 최대 500개)
 */
export const callableGetAllUsers = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    // [SEC-ALLUSER-ROLE] Firestore 재확인 — JWT claims가 아닌 실시간 role 검증
    //   callableGetForeignWorkerUsers와 일관성 유지 (권한 제거 즉시 차단)
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");

    const SENSITIVE_FIELDS = new Set([
      "ci", "residentNumber", "foreignIdNumber",
      // [PII-B4-R1 §44] 원본 경로도 generic DTO 에 싣지 않는다.
      //   Storage는 소유자만 읽을 수 있지만, 경로 자체가 문서 존재와
      //   명명 규칙을 드러낸다. 원본 접근은 전용 callable 만 한다.
      "idCardImageUrl", "idCardImagePath",
      "signatureBase64", "sealBase64", "bankbookImageUrl",
      // [R7-P4.4E.11B.1A §30] 통장사본 cleanup 제어 상태 — internal server
      //   state 다. 어떤 화면에도 Storage 경로를 내보내지 않는다.
      "bankbookCleanupPendingPaths",
      "fcmToken", "fcmTokens",
      "passwordHistory", "ciHash", "phoneHash", "accountNumber",
    ]);

    const snap = await db.collection("users")
      .orderBy("createdAt", "desc")
      .limit(500)
      .get();

    const users: Array<Record<string, unknown>> = [];
    for (const doc of snap.docs) {
      const data = doc.data();
      const safeData: Record<string, unknown> = {uid: doc.id};
      for (const [key, value] of Object.entries(data)) {
        if (!SENSITIVE_FIELDS.has(key)) safeData[key] = value;
      }
      users.push(safeData);
    }

    return {users};
  }
);

/**
 * 여러 사람의 personNo 를 **읽는다**. 없으면 없는 대로 둔다.
 *
 * [R7-PRE1A.2] 예전에는 여기서 없는 번호를 발급했다. 조회가 상태를 바꾼 것이다.
 *   목록을 여는 것만으로 문서가 생기면, 누가 언제 번호를 받았는지가
 *   "누가 화면을 열었는가"에 달린다 — 같은 데이터에서 실행 순서에 따라
 *   다른 번호가 나가고, 그 번호는 이미 Excel 로 사업장 밖에 있다.
 *
 *   발급은 관계를 만드는 writer 만 한다(지원·초대). 그 이전에 생긴 관계는
 *   결정적 backfill 로 복구한다 — scripts/backfill-person-no-dev.js 는
 *   가장 이른 관계 시각 순으로 주므로 언제 돌려도 같은 결과가 나온다.
 *
 * @param {string} businessId 사업장
 * @param {string[]} uids 사람들
 * @return {Promise<Record<string, number>>} uid → 번호 (없는 사람은 키 없음)
 */
async function srvPersonNosFor(
  businessId: string,
  uids: string[],
): Promise<Record<string, number>> {
  if (uids.length === 0) return {};
  const out: Record<string, number> = {};
  const refs = uids.map((u) => srvPersonRef(businessId, u));
  const snaps = await db.getAll(...refs);
  snaps.forEach((s, i) => {
    const no = s.data()?.personNo as number | undefined;
    if (typeof no === "number") out[uids[i]] = no;
  });
  return out;
}

// [PII-DOC-R0.1 / INV-1] 목록·운영 화면의 조회 allowlist.
//
//   지원자 목록·근태 현황·퇴사/일정 요청·계약 만료·인력 운영 뷰가 쓰는 것은
//   "누구인지 / 어떻게 연락하는지 / 주의할 이력이 있는지"까지다.
//   급여계좌는 그 어느 것도 아니다.
//
//   두 벌을 따로 적지 않고 지원 검토 allowlist에서 파생한다 — 목록이 둘이면
//   한쪽만 늘어나고, 늘어나는 쪽은 항상 덜 검토된 쪽이다.
//   여기서 더하는 것은 화면이 실제로 읽는 한 가지뿐이다:
//   subAdminBusinessIds — 지원자가 이 사업장의 관리자인지(이해충돌) 표시용.
const WORKER_DIRECTORY_ALLOWED = new Set([
  ...APPLICANT_REVIEW_ALLOWED,
  "subAdminBusinessIds",
]);
// 사업장을 특정하지 않는 판정(전화번호 검색 등) — 배정 후보 중 하나라도 현재 멤버 행이 있어야 한다(최대 30곳 · 읽기 1회).
async function srvHasAnyCurrentSubAdminMembership(
  uid: string, callerData: FirebaseFirestore.DocumentData | undefined
): Promise<boolean> {
  const ids = srvAssignedSubAdminBusinessIds(callerData).slice(0, 30);
  if (ids.length === 0) return false;
  const snaps = await db.getAll(...ids.map((b) => db.collection("businesses").doc(b).collection("members").doc(uid)));
  return snaps.some((x) => x.exists);
}

// ═══════════════════════════════════════════════════════════
// 👥 전화번호로 근무자 검색 (멤버 초대용 — users list CF 이전)
// ═══════════════════════════════════════════════════════════
// 이전: member_service.dart findUserByPhone — users 직접 list 쿼리
//       allow list: if isSuperAdmin() 변경(M-3) 후 BUSINESS_ADMIN PERMISSION_DENIED 발생
// 현재: Admin SDK 경유 — 호출자 역할 서버 검증 후 조회 결과 반환
export const callableGetUserByPhone = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const phone = request.data.phone as string | undefined;
    if (!phone || typeof phone !== "string" || phone.trim().length === 0) {
      throw new HttpsError("invalid-argument", "phone이 필요합니다.");
    }

    // 호출자 권한 검증: BUSINESS_ADMIN, SubAdmin, SUPER_ADMIN만 허용
    const callerSnap = await db.collection("users").doc(callerUid).get();
    const callerData = callerSnap.data();
    if (!callerData) throw new HttpsError("not-found", "호출자 정보를 찾을 수 없습니다.");

    const callerRole = callerData.role as string | undefined;
    const isSuperAdmin = isSuperAdminData(callerData);
    const isAdmin = callerRole === "BUSINESS_ADMIN"; // srv-common-ok: 계정 종류 확인(사업장과 무관한 멤버 검색) — 사업장 인가 아님
    // [server_299 §8] 배정 필드가 비어 있지 않다는 것만으로 하위 관리자로 보지 않는다 — 배정 사업장 중 하나라도 현재 멤버 행이 있어야 한다.
    const isSubAdmin = !isSuperAdmin && !isAdmin && callerRole === "USER" && // srv-common-ok: 계정 종류 확인 — 사업장 인가 아님
      await srvHasAnyCurrentSubAdminMembership(callerUid, callerData);

    if (!isSuperAdmin && !isAdmin && !isSubAdmin) {
      throw new HttpsError("permission-denied", "멤버 검색 권한이 없습니다.");
    }

    // 전화번호 정규화: 숫자만 추출 후 두 형식으로 시도
    const digits = phone.replace(/[^0-9]/g, "");
    const formatted = digits.length === 11
      ? `${digits.slice(0, 3)}-${digits.slice(3, 7)}-${digits.slice(7)}`
      : digits.length === 10
        ? `${digits.slice(0, 2)}-${digits.slice(2, 6)}-${digits.slice(6)}`
        : digits;

    // [BUG-AUTH-10 FIX] authPhone/contactPhone/phone 3-way 탐색
    // 단일 필드 쿼리(복합 인덱스 불필요) 후 코드에서 role=USER 필터링
    // 임의 첫 번째 User 반환 금지 — 복수 후보 발견 시 uid:null 반환
    const phoneValues = [...new Set([digits, formatted].filter(Boolean))];
    const fieldQueries: Promise<FirebaseFirestore.QuerySnapshot>[] = [];
    for (const pv of phoneValues) {
      for (const field of ["authPhone", "contactPhone", "phone"]) {
        fieldQueries.push(db.collection("users").where(field, "==", pv).limit(5).get());
      }
    }
    const allSnaps = await Promise.all(fieldQueries);

    // uid 기준 deduplicate + role=USER 필터링(코드에서 처리)
    const seen = new Set<string>();
    const candidates: Array<{uid: string; name: string; phone: string}> = [];
    for (const snap of allSnaps) {
      for (const doc of snap.docs) {
        if (seen.has(doc.id)) continue;
        seen.add(doc.id);
        const data = doc.data();
        if ((data["role"] as string) !== "USER") continue; // srv-common-ok: 검색 대상 자격(근로자 역할) — 인가 아님
        const effectivePhone = ((data["contactPhone"] ?? data["authPhone"] ?? data["phone"]) as string | undefined) ?? "";
        candidates.push({
          uid:   doc.id,
          name:  (data["name"] as string | undefined) ?? "",
          phone: effectivePhone,
        });
      }
    }

    if (candidates.length === 0) return {uid: null};
    if (candidates.length === 1) return candidates[0];
    // 동일 번호에 USER 복수 계정: 임의 선택 금지
    console.warn(
      `[callableGetUserByPhone] 동일 번호 USER 복수 발견(${candidates.length}명): ${digits.slice(0, 3)}****`
    );
    // [Q44 · 판정302 §3 · 12-05] 미가입과 구분되는 최소 사유만 — 후보 수·이름·uid 는 내보내지 않는다.
    //   옛 앱은 reason 을 모르므로 기존처럼 '없음'으로 본다(호환).
    return {uid: null, reason: "AMBIGUOUS"};
  }
);

// ═══════════════════════════════════════════════════════════
// 🔒 [SEC-FIX 2026-08-10] callableGetWorkerBasicProfile
//    관리자/서브관리자가 계약서 작성 등을 위해 근무자 기본 정보 조회
//    - assertBizAdmin(callerUid, businessId) 검증 (BUSINESS_ADMIN + SubAdmin 포함)
//    - 해당 근무자가 해당 사업장의 지원자인지 applications 컬렉션으로 재검증
//    - 민감 필드(residentNumber, ci, foreignIdNumber, accountNumber) 제외하고 반환
// ═══════════════════════════════════════════════════════════
export const callableGetWorkerBasicProfile = onCall(
  {region: "asia-northeast3"},
  async (request) => {
    const callerUid = requireAuth(request);
    const {workerUid, businessId} = request.data as {workerUid?: string; businessId?: string};

    if (!workerUid || !businessId) {
      throw new HttpsError("invalid-argument", "workerUid, businessId가 필요합니다.");
    }

    // 1. 권한 검증 — BUSINESS_ADMIN(ownerId/adminIds) + SubAdmin(subAdminBusinessIds) 모두 허용
    await assertBizAdmin(callerUid, businessId);

    // 2. 해당 근무자가 해당 사업장 지원자인지 확인 (applications 컬렉션)
    const appSnap = await db
      .collection("applications")
      .where("uid", "==", workerUid)
      .where("businessId", "==", businessId)
      .limit(1)
      .get();

    if (appSnap.empty) {
      throw new HttpsError(
        "permission-denied",
        "해당 사업장의 지원자 정보에 접근할 권한이 없습니다."
      );
    }

    // 3. 민감 필드 제외한 기본 정보만 반환
    const workerDoc = await db.collection("users").doc(workerUid).get();
    if (!workerDoc.exists) {
      throw new HttpsError("not-found", "근무자 정보를 찾을 수 없습니다.");
    }

    const wd = workerDoc.data()!;
    const birthDateTs = wd["birthDate"] as admin.firestore.Timestamp | undefined;

    return {
      name:          (wd["name"]          as string | undefined) ?? null,
      // [BUG-AUTH-11 FIX] contactPhone ?? authPhone ?? phone — 신규 가입자 전화번호 누락 방지
      phone:         ((wd["contactPhone"] ?? wd["authPhone"] ?? wd["phone"]) as string | undefined) ?? null,
      birthDateMs:   birthDateTs ? birthDateTs.toMillis() : null,
      address:       (wd["address"]       as string | undefined) ?? null,
      detailAddress: (wd["detailAddress"] as string | undefined) ?? null,
    };
  }
);

// ═══════════════════════════════════════════════════════════
// callableMigrateUserWorkHours
//
// 목적: totalWorkHours가 0으로 잘못 집계된 사용자 데이터 복구
//
// 원인: onAttendanceWageStatusChanged 트리거가 attendance.workHours(최상위 필드)를
//   읽는데, callableCalculateAndConfirmWage는 이 필드를 쓰지 않아
//   wageStatus 확정 시 workHours=undefined → 0 폴백 → totalWorkHours에 0이 누적됨.
//
// 마이그레이션 방식:
//   wageStatus가 'confirmed' 또는 'transferred'인 attendance 문서 전수 조회 →
//   workHours(최상위) 우선, 없으면 wageDetail.workMinutes / 60 fallback →
//   userId별 합산 → users 문서 totalWorkHours 일괄 덮어쓰기.
//
// 주의:
//   - totalWorkDays는 트리거가 (workHours 무관하게) 정상 집계하므로 건드리지 않는다.
//   - 노쇼(NO_SHOW) · 결근(absent)은 실제 근무가 아니므로 제외한다.
//   - SUPER_ADMIN 전용, 일회성 실행.
// ═══════════════════════════════════════════════════════════
export const callableMigrateUserWorkHours = onCall(
  { region: "asia-northeast3" },
  async (request) => {
    // SUPER_ADMIN 전용
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");

    // 1. wageStatus in ['confirmed', 'transferred'] 전체 attendance 조회
    const snap = await db.collection("attendance")
      .where("wageStatus", "in", ["confirmed", "transferred"])
      .get();

    // 2. userId별 workHours 합산 + workTypeStats 집계
    //    workHours(최상위) 없으면 wageDetail.workMinutes / 60 fallback
    const userHoursMap = new Map<string, number>();
    // userId → workType → 근무일수
    const userWorkTypeMap = new Map<string, Map<string, number>>();

    for (const doc of snap.docs) {
      const data = doc.data();
      // [BUG-FIX] uid → userId (AttendanceModel.toMap() 실제 필드명)
      const userId = data["userId"] as string | undefined;
      const docStatus = (data["status"] as string | undefined) ?? "";

      // 노쇼·결근은 실제 근무가 아니므로 제외 (트리거와 동일 조건)
      if (!userId || docStatus === "NO_SHOW" || docStatus === "absent") continue;

      // --- totalWorkHours 합산 ---
      const rawWorkHours = data["workHours"] as number | undefined;
      const wdWorkMinutes =
        (data["wageDetail"] as Record<string, unknown> | undefined)
          ?.workMinutes as number | undefined;

      const hours =
        rawWorkHours != null
          ? Math.round(rawWorkHours)
          : wdWorkMinutes != null
            ? Math.round(wdWorkMinutes / 60)
            : 0;

      userHoursMap.set(userId, (userHoursMap.get(userId) ?? 0) + hours);

      // --- workTypeStats 집계 ---
      const workType = data["workType"] as string | undefined;
      if (workType) {
        if (!userWorkTypeMap.has(userId)) {
          userWorkTypeMap.set(userId, new Map<string, number>());
        }
        const typeMap = userWorkTypeMap.get(userId)!;
        typeMap.set(workType, (typeMap.get(workType) ?? 0) + 1);
      }
    }

    // 3. users 문서 일괄 업데이트 (Firestore batch 최대 500건)
    //    totalWorkHours + workTypeStats 동시 복구
    const allUserIds = Array.from(
      new Set([
        ...Array.from(userHoursMap.keys()),
        ...Array.from(userWorkTypeMap.keys()),
      ])
    );
    const BATCH_SIZE = 400;
    let updatedCount = 0;

    for (let i = 0; i < allUserIds.length; i += BATCH_SIZE) {
      const batch = db.batch();
      for (const uid of allUserIds.slice(i, i + BATCH_SIZE)) {
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
        const updateData: Record<string, any> = {};

        // totalWorkHours 복구
        if (userHoursMap.has(uid)) {
          updateData["totalWorkHours"] = userHoursMap.get(uid) ?? 0;
        }

        // workTypeStats 복구 — 확정된 attendance 전체 재집계로 덮어쓰기
        const typeMap = userWorkTypeMap.get(uid);
        if (typeMap) {
          for (const [wt, count] of typeMap.entries()) {
            updateData[`workTypeStats.${wt}`] = count;
          }
        }

        if (Object.keys(updateData).length > 0) {
          batch.update(db.collection("users").doc(uid), updateData);
          updatedCount++;
        }
      }
      await batch.commit();
    }

    console.log(
      `✅ [callableMigrateUserWorkHours] 완료: ${updatedCount}명 업데이트, ` +
      `대상 attendance ${snap.size}건`
    );
    return {
      updatedUsers: updatedCount,
      scannedAttendances: snap.size,
    };
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetUsersBatch,
};
