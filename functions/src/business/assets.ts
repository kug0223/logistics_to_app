// business/assets.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentWritten} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {
  bizThumbPrefix,
  defaultThumbCodec,
  mainImageKey,
  syncBusinessPublicImage,
  type ThumbBucket,
  type ThumbSyncDeps,
} from "../business_image_thumb";
import {srvIsOwnedBusinessStoragePath} from "./shared";
import {requireAuth, requireSuperAdmin, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";

/**
 * Storage 경로가 그 사용자의 것인지.
 *
 * [BLOCKER-BANKBOOK-PATH-INJECTION-SIGNED-URL]
 *   `bankbookImagePath`는 rules 어디에도 없어 클라이언트가 직접 쓸 수 있었고,
 *   Signed URL 발급은 저장된 경로를 그대로 서명했다. 근로자가 그 값을 다른
 *   사람의 신분증 경로로 바꾸면, 관리자는 통장사본인 줄 알고 그 이미지를
 *   받는다. 감사 로그에도 통장사본 열람으로 남는다.
 *
 *   rules를 막는 것만으로는 부족하다 — 이미 심어진 값이 그대로 남는다.
 *   읽는 쪽에서 매번 확인한다.
 *
 * @param {string | undefined} path Storage 경로
 * @param {string} ownerUid 그 문서의 주인
 * @return {boolean} 소유 경로면 true
 */
function srvIsOwnedStoragePath(
  path: string | undefined, ownerUid: string
): boolean {
  if (!path || typeof path !== "string") return false;
  if (path.includes("..")) return false;
  return path.startsWith(`users/${ownerUid}/`);
}

// ── callableMarkBankbookVerified ─────────────────────────
// 통장사본 이미지 Storage 업로드 완료 후 호출 — 본인 경로 URL 검증 후 Firestore 업데이트
// isBankbookVerified/bankbookVerifiedAt은 CF Admin SDK로만 설정 — 클라이언트 직접 쓰기 차단
//
// [PRODUCT-POLICY] 함수명 "Verified"는 legacy naming — 실제 의미와 다르다.
//   이 함수는 "계좌가 실제 본인명의임이 검증되었다"는 의미가 아니다.
//   현재 역할: USER가 통장사본 업로드를 완료했음을 기록하고
//              bankVerificationStatus = review_required 로 전환하여
//              SUPER_ADMIN 검토 workflow에 진입시키는 것.
//
// [PRODUCT-POLICY][CURRENT] bankVerificationStatus 전환 정책 (2026-08-21 확정):
//   통장사본 업로드 직후 항상 review_required로 전환한다.
//   review_required = 정상 제출 완료 상태. 이 상태 사용자는 신규 지원 가능.
//   SUPER_ADMIN이 통장사본 이미지를 육안 확인 후 verified / mismatch로 전환.
//   mismatch만 지원 차단 사유 (관리자가 명시적으로 문제 발견한 경우).
//   이 CF는 지원 gate 제어가 아닌 관리자 background 검토 트리거 역할이다.
//
// [PRODUCT-TODO] 향후 금융기관 예금주 조회 API 도입 시:
//   PASS 본인인증 실명 ↔ 실제 금융기관 반환 예금주를 서버에서 비교하면
//   정상 본인명의 계좌는 자동 verified, 예외건만 review_required 처리 가능.
//   단, users.name을 accountHolder에 복사하거나 문자열 비교만으로
//   "본인계좌 verified" 처리하지 않는다 — 이는 금융기관 실명 검증이 아니다.
//
// Input:  { imageUrl: string }  — Storage 다운로드 URL (본인 경로만 허용)
// Output: { success: true }
// ── callableRegisterBusinessLicense ──────────────────────────
// [R8-P5.1] 사업자등록증(users 경로) 등록 — 서버 전용 writer.
//
//   이전에는 클라이언트가 업로드 후 users/{uid}.businessLicenseImageUrl 을
//   **직접** 썼다. 신분증·통장사본은 둘 다 CF 전용인데 여기만 열려 있었고,
//   그 값이 사업장 승인/공고 등록 선행조건(checkBusinessLicense)을 연다.
//   그래서 아무 이미지 URL 을 써 넣는 것만으로 gate 가 열렸다(DEV 실측).
//
//   이 callable 이 하는 일은 신분증/통장사본과 같다:
//     호출자 본인 경로인지 · Storage 에 실제로 있는지 확인하고
//     경로만 기록한다. 영구 download URL 을 만들지 않는다.
//
//   "이 이미지가 진짜 사업자등록증인가"는 여기서 판정하지 않는다 —
//   그건 SUPER_ADMIN 검토의 몫이고, 이 경로는 제출 사실만 기록한다.
export const callableRegisterBusinessLicense = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {storagePath} = request.data as {storagePath?: string};

    if (!storagePath || typeof storagePath !== "string" ||
        storagePath.length === 0 || storagePath.length > 500) {
      throw new HttpsError("invalid-argument", "storagePath가 필요합니다.");
    }
    // [§9] 본인 경로만. [§49] 타인 uid 경로 등록 불가.
    if (!srvIsOwnedStoragePath(storagePath, callerUid)) {
      throw new HttpsError("permission-denied", "본인 사업자등록증만 등록할 수 있습니다.");
    }
    // checkBusinessLicense 가 인정하는 경로 규칙과 같은 말을 한다.
    if (!storagePath.startsWith(`users/${callerUid}/businessLicense_`)) {
      throw new HttpsError("invalid-argument", "사업자등록증 경로가 아닙니다.");
    }

    // [§26·§27] BUSINESS_ADMIN 만. 가입 진행 중(registration_pending)도 허용 —
    //   서류를 먼저 올리는 흐름을 막으면 가입 자체가 막힌다.
    const licenseCallerSnap = await db.collection("users").doc(callerUid).get();
    if (!licenseCallerSnap.exists) {
      throw new HttpsError("not-found", "사용자 문서를 찾을 수 없습니다.");
    }
    const licenseRole = licenseCallerSnap.data()?.role as string | undefined;
    // srv-common-ok: J01 승인 예외 — 자기 users 경로 사업자등록증 업로드의 본인 역할 확인(대상 사업장 없음 · 사업장 인가 아님)
    if (licenseRole !== "BUSINESS_ADMIN" && licenseRole !== "SUPER_ADMIN") {
      throw new HttpsError("permission-denied", "사업자만 사업자등록증을 등록할 수 있습니다.");
    }

    // [§10] 실제 object 가 있어야 한다 — 임의 문자열 등록 차단.
    const [licenseExists] =
      await admin.storage().bucket().file(storagePath).exists();
    if (!licenseExists) {
      throw new HttpsError("not-found", "Storage에 해당 파일이 존재하지 않습니다.");
    }

    // [§7·§22] 경로만 기록하고, 남아 있던 영구 URL 은 지운다.
    //   재업로드 시 클라이언트가 옛 파일을 삭제하므로 옛 URL 은 빈 토큰이 된다.
    await db.collection("users").doc(callerUid).update({
      businessLicenseImagePath: storagePath,
      businessLicenseImageUrl: admin.firestore.FieldValue.delete(),
      businessLicenseUploadedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    console.info(`[registerBusinessLicense] uid=${callerUid} 등록 완료`);
    return {success: true};
  }
);

// ── callableMigrateBankVerificationStatus ───────────────────
// isBankbookVerified → bankVerificationStatus 마이그레이션 (SUPER_ADMIN 전용)
// 기존 isBankbookVerified=true 사용자를 bankVerificationStatus='review_required'로 전환
// (자동 'verified' 승격 금지 — SUPER_ADMIN 검토 필요)
// Input:  { dryRun?: boolean }
// Output: { migrated: number, skipped: number, alreadyMigrated: number, dryRun: boolean }
// 탐색 방식: where("isBankbookVerified","==",true) → 앱 레벨에서 bankVerificationStatus 존재 여부 검증
// dryRun=true로 먼저 대상 건수 확인 후 실제 migration 실행 권장
// [Phase 6] callableMigrateBankVerificationStatus, callableSuperAdminVerifyBankAccount,
// callableSuperAdminMarkBankMismatch, callableGetPendingBankVerification 제거 완료.
// bankVerificationStatus 시스템(review_required/verified/mismatch)은 V3에서 폐기됨.
// 통장사본 접근은 callableGetBankbookSignedUrl (Signed URL 1h) 경유.
// 계좌 검증은 급여 이체 시 wageAccount 스냅샷 4필드 완전성 invariant로 대체.

// ── callableDeleteBusinessImage ──────────────────────────
// [LOW-STORAGE] businesses/ 경로 삭제 소속 검증 — 로그인 사용자 누구나 삭제 가능한 취약점 차단
// Storage rules에서 Firestore 읽기 불가(프로젝트 특이사항)이므로 CF Admin SDK로 소속 검증 후 삭제
// Input:  { imageUrl: string }  — Firebase Storage download URL
// Output: { success: true }
export const callableDeleteBusinessImage = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {imageUrl} = request.data as {imageUrl?: string};

    if (!imageUrl || typeof imageUrl !== "string" || imageUrl.length > 2048) {
      throw new HttpsError("invalid-argument", "imageUrl이 필요합니다.");
    }

    // Storage 다운로드 URL에서 경로 추출
    const pathMatch = imageUrl.match(/\/o\/(.+?)(\?|$)/);
    if (!pathMatch) {
      // 다운로드 URL이 아닌 경우 이미 없거나 잘못된 URL — 무시
      return {success: true};
    }
    const filePath = decodeURIComponent(pathMatch[1]);

    // businesses/ 경로만 허용
    if (!filePath.startsWith("businesses/")) {
      throw new HttpsError("permission-denied", "businesses 이미지 경로만 삭제 가능합니다.");
    }

    // businessId 추출: businesses/{businessId}/...
    const parts = filePath.split("/");
    if (parts.length < 3) {
      throw new HttpsError("invalid-argument", "유효하지 않은 Storage 경로입니다.");
    }
    const businessId = parts[1];
    // [R7-P4.4E.11A §19] 접두 의미를 shared validator 로 통합한다.
    //   businessId 를 경로에서 뽑았으므로 접두는 항상 맞지만, 이 helper 는
    //   `..` 환원 같은 모양을 함께 거른다 — cascade 와 같은 말을 쓴다.
    if (!srvIsOwnedBusinessStoragePath(businessId, filePath)) {
      throw new HttpsError("permission-denied", "businesses 이미지 경로만 삭제 가능합니다.");
    }
    // [IMG1] 서버 파생 썸네일(businesses/{id}/public/)은 공고 카드가 참조한다 — 이 callable 로 지우지 않는다.
    //   교체·삭제 정리는 onBusinessMainImageWritten 이 공고 반영 뒤에 한다. 구 앱의 실패 처리 영향 0(성공 + skipped).
    if (filePath.startsWith(bizThumbPrefix(businessId))) {
      return {success: true, skipped: "SERVER_DERIVED_THUMB"};
    }

    // [H-1 수정 2026-07-15] managedBusinessIds 클라이언트 오염 취약 → businesses.adminIds 기반 검증
    // callableCreateTO HIGH-04-FIX와 동일 패턴: managedBusinessIds는 arrayUnion으로 임의 businessId 추가 가능
    // [J01 · 12-06 감사4 #3] 삭제 권한 = 올리기 권한과 같은 경계(callableUploadBusinessImage).
    //   사업자등록증(license/) = 소유자·공동관리자 · 그 밖 사업장 사진 = canManageTo(SubAdmin 은 권한 플래그까지).
    //   예전에는 일반 사진도 소유자·공동관리자만 지울 수 있어, canManageTo 서브관리자가 사진을 바꾸면
    //   옛 사진 삭제가 거절되고 앱은 그 실패를 삼켜 Storage 에 고아 파일이 쌓였다.
    const isLicensePath = filePath.startsWith(`businesses/${businessId}/license/`);
    await authorizeBusiness(callerUid, businessId, isLicensePath ? {
      ownerOrAdminOnly: true,
      ownerOrAdminOnlyMessage: "소속 사업장의 이미지만 삭제 가능합니다.",
    } : {perm: "canManageTo", deniedMessage: "사업장 이미지를 지울 권한이 없습니다."});

    // [WORKTYPE-IDENTITY] 업무유형 문서가 **지금 참조하는** 사진은 지우지 않는다(비활성 업무 포함).
    //   기존 공고·예정 근무는 그 업무의 최신 사진을 보여 준다. 이전 버전 앱은 업무를 비활성화한 뒤
    //   그 사진들을 이 함수로 지웠다 — 공고 화면의 사진이 끊겼다. 사진 교체는 문서를 새 사진으로 먼저
    //   고친 뒤 옛 사진을 지우므로(참조가 이미 빠졌다) 영향이 없다. 성공으로 돌려준다 — 구 앱은 실패를
    //   무시하고 계속 진행하고, 지우지 않은 것이 올바른 결과다.
    {
      const wtSnap = await db.collection("businesses").doc(businessId).collection("workTypes").get();
      // URL 문자열(토큰 포함)이 달라도 같은 객체면 참조로 본다 — 경로로 대조한다.
      const pathOf = (u: unknown): string | null => {
        if (typeof u !== "string") return null;
        const m = u.match(/\/o\/(.+?)(\?|$)/);
        if (!m) return null;
        try { return decodeURIComponent(m[1]); } catch (_) { return null; }
      };
      const referenced = wtSnap.docs.some((d) => {
        const x = d.data();
        const imgs = Array.isArray(x["images"]) ? (x["images"] as unknown[]) : [];
        return [x["thumbnailUrl"], ...imgs].some((u) => u === imageUrl || pathOf(u) === filePath);
      });
      if (referenced) {
        console.warn("[callableDeleteBusinessImage] 업무유형이 참조 중인 사진 — 삭제하지 않음 biz=" + businessId);
        return {success: true, skipped: "REFERENCED_BY_WORK_TYPE"};
      }
    }

    // Admin SDK로 삭제 — 404는 이미 없으므로 성공 처리
    try {
      await admin.storage().bucket().file(filePath).delete();
    } catch (e: any) {
      if (e.code === 404 || e.message?.includes("No such object")) {
        return {success: true};
      }
      throw new HttpsError("internal", `Storage 삭제 실패: ${e.message}`);
    }

    return {success: true};
  }
);

// ── callableUploadBusinessImage ──────────────────────────
// [SEC-BIZ-UPLOAD] businesses/ 이미지 업로드 → CF Admin SDK 이전
//   Storage rules에서 Firestore 읽기 불가(프로젝트 특이사항)로 소속 검증 불가.
//   → assertBizAdmin 검증 후 Admin SDK로 직접 저장 (클라이언트 직접 업로드 차단)
// Input:  { businessId: string, imageBase64: string, contentType?: string }
// Output: { downloadUrl: string, filePath: string }
export const callableUploadBusinessImage = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, imageBase64, contentType, fileType} = request.data as {
      businessId?: string; imageBase64?: string; contentType?: string; fileType?: string;
    };

    if (!businessId || typeof businessId !== "string" || businessId.length > 100) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!imageBase64 || typeof imageBase64 !== "string") {
      throw new HttpsError("invalid-argument", "imageBase64가 필요합니다.");
    }
    // 5MB base64 ≈ 6.87MB string
    if (imageBase64.length > 7 * 1024 * 1024) {
      throw new HttpsError("invalid-argument", "이미지 크기는 5MB 이하여야 합니다.");
    }

    const safeContentType = (typeof contentType === "string" && contentType.startsWith("image/"))
      ? contentType : "image/jpeg";

    // [M-32 · 판정302 §3 · 12-05] 관계 + 목적 capability(SubAdmin 은 권한 플래그까지) — assertBizAdmin 은 멤버십만 봤다.
    //   사업자등록증 = 사업장 문서와 같은 경계(소유자·공동관리자) · 일반 사진 = 업무 유형 사진도 올리므로 canManageTo(rules workTypes 와 같음).
    await authorizeBusiness(callerUid, businessId, fileType === "businessLicense" ?
      {ownerOrAdminOnly: true, deniedMessage: "사업자등록증은 사업장 소유자·공동관리자만 올릴 수 있습니다."} :
      {perm: "canManageTo", deniedMessage: "사업장 이미지를 올릴 권한이 없습니다."});

    const ext = safeContentType.includes("png") ? "png" : "jpg";
    const timestamp = Date.now();
    const token = crypto.randomBytes(16).toString("hex");

    // [REG-2 SEC] 사업자등록증: license/ 서브경로 + 다운로드 토큰 없이 저장
    //   → Storage rules `businesses/{bizId}/license/{allPaths=**} allow get: if false`와 조합
    //   → 직접 URL 접근 불가 (403). 조회: callableGetBusinessLicenseSignedUrl CF (Signed URL)
    // 일반 사업장 이미지: 기존 경로 + 토큰 URL (로그인 사용자 접근 허용)
    const isLicense = fileType === "businessLicense";
    const filePath = isLicense
      ? `businesses/${businessId}/license/${timestamp}.${ext}`
      : `businesses/${businessId}/${timestamp}.${ext}`;

    const imageBuffer = Buffer.from(imageBase64, "base64");
    const bucket = admin.storage().bucket();
    const file = bucket.file(filePath);

    await file.save(imageBuffer, {
      metadata: {
        contentType: safeContentType,
        // 사업자등록증은 다운로드 토큰 없이 저장 — 토큰 URL 우회 차단
        ...(isLicense ? {} : {metadata: {firebaseStorageDownloadTokens: token}}),
      },
    });

    const encodedPath = encodeURIComponent(filePath);
    if (isLicense) {
      // 토큰 없는 경로 URL: CachedNetworkImage 등 직접 접근 시 403
      // Firestore에 이 URL을 저장. 조회는 callableGetBusinessLicenseSignedUrl 경유
      const downloadUrl = `https://firebasestorage.googleapis.com/v0/b/${bucket.name}/o/${encodedPath}?alt=media`;
      return {downloadUrl, filePath};
    }
    const downloadUrl = `https://firebasestorage.googleapis.com/v0/b/${bucket.name}/o/${encodedPath}?alt=media&token=${token}`;
    return {downloadUrl, filePath};
  }
);

// ── [IMG1 · 판정302 §6] onBusinessMainImageWritten ──────────────────────
// 사업장 대표사진(mainImageUrl) 이 생기거나 바뀌거나 지워지거나 사업장이 삭제되면:
//   서버 검증(현재 bucket · businesses/{id}/<파일>.jpg 단일 단계 · 등록 객체 토큰 · JPEG decoder) → 256px 썸네일
//   → business_public_images/{id}(서버 전용 · version+1) → 그 사업장 공고 전부에 스냅샷 반영 → 옛 파생 파일 정리.
// writer 는 앱 수정 저장·신규 사업장 지연 업로드·SUPER_ADMIN 수정 어디서든 같은 한 곳(이 트리거)이다.
// 대표사진 키가 그대로인 사업장 수정은 읽기 0 으로 끝난다.
function srvBizThumbDeps(): ThumbSyncDeps {
  return {
    db,
    bucket: admin.storage().bucket() as unknown as ThumbBucket,
    codec: defaultThumbCodec(),
    deleteSentinel: admin.firestore.FieldValue.delete(),
    serverTimestamp: admin.firestore.FieldValue.serverTimestamp(),
    nowMs: () => Date.now(),
    log: (m: string) => console.log(m),
  };
}

export const onBusinessMainImageWritten = onDocumentWritten(
  {document: "businesses/{businessId}", region: "asia-northeast3", retry: true, memory: "512MiB", timeoutSeconds: 120},
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    const businessId = event.params.businessId;
    if (!before && !after) return;
    if (before && after && mainImageKey(before.mainImageUrl) === mainImageKey(after.mainImageUrl)) return;
    if (!before && after && mainImageKey(after.mainImageUrl) === "") return; // 사진 없는 신규 사업장 — 할 일 없음
    // 1시간 넘게 재시도 중이면 멈춘다(상태 문서에 실패가 남고, 다음 사진 변경·backfill 이 다시 만든다).
    const ageMs = Date.now() - Date.parse(String(event.time ?? ""));
    if (Number.isFinite(ageMs) && ageMs > 60 * 60 * 1000) {
      console.error(`[onBusinessMainImageWritten] ${businessId} 재시도 기한 지남 — 중단`);
      return;
    }
    const r = await syncBusinessPublicImage(srvBizThumbDeps(), businessId);
    console.log(`[onBusinessMainImageWritten] ${businessId} ${r.action} status=${r.status ?? "-"} v=${r.version ?? "-"} ` +
      `tos=${r.tosUpdated}/${r.tosScanned} gc=${r.gcDeleted}`);
    if (r.status === "failed") throw new Error(`BIZ_THUMB_FAILED:${r.reason}`); // 일시 오류 — 재시도
  }
);

// ═══════════════════════════════════════════════════════════
// 🔑 슈퍼어드민 — 사업자등록증 Signed URL 생성
// ═══════════════════════════════════════════════════════════
// [REG-2 SEC] businesses/{bizId}/license/ 경로: Storage rules allow get: if false
//   + 다운로드 토큰 없이 저장 → 클라이언트 직접 URL 접근 불가 (403)
//   SUPER_ADMIN이 검토 시 이 CF가 1시간 만료 Signed URL 발급
// Input:  { businessId: string }
// Output: { signedUrl: string }
export const callableGetBusinessLicenseSignedUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const {businessId} = request.data as {businessId?: string};
    if (!businessId || typeof businessId !== "string" || businessId.length > 100) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    // 사업장 문서에서 businessLicenseImageUrl 조회
    const bizSnap = await db.collection("businesses").doc(businessId).get();
    const licenseUrl = bizSnap.data()?.["businessLicenseImageUrl"] as string | undefined;
    if (!licenseUrl) {
      throw new HttpsError("not-found", "사업자등록증이 등록되지 않은 사업장입니다.");
    }
    // URL에서 Storage 경로 추출: .../o/{encodedPath}?...
    const match = licenseUrl.match(/\/o\/([^?]+)/);
    if (!match) throw new HttpsError("internal", "사업자등록증 경로를 파싱할 수 없습니다.");
    const filePath = decodeURIComponent(match[1]);
    // 경로 검증: businesses/{bizId}/license/ 하위여야만 Signed URL 발급
    if (!filePath.startsWith(`businesses/${businessId}/license/`)) {
      throw new HttpsError("invalid-argument", "유효하지 않은 사업자등록증 경로입니다.");
    }
    const bucket = admin.storage().bucket();
    const [signedUrl] = await bucket.file(filePath).getSignedUrl({
      action: "read",
      expires: Date.now() + 60 * 60 * 1000, // 1시간 만료
      version: "v4",
    });
    return {signedUrl};
  }
);
