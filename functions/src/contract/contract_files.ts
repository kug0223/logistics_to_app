// contract/contract_files.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · contract/contracts.ts 에서 나눔).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import {RESIGN_REQUEST_STATUSES} from "../common/statuses";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {requireAuth, requireSuperAdmin, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {
  srvIsOwnedContractPdfPath,
  srvContractPdfPathFromLegacyUrl,
  srvStripContractPdfUrl,
  srvIsContractPdfMigrationComplete,
  srvMigrateOneContractPdf,
  SRV_SIG_ROLES,
  SrvSigRole,
  srvSigFields,
  srvIsContractSigMigrationComplete,
  srvMigrateOneContractSignature,
  srvIsOwnedContractSigPath,
} from "./contracts";

// ─── 2-B-2c. 이관 대상 판정 ─────────────────────────────────────────────────
//
// [TARGET-DISCOVERY] 예전 일괄 탐색은 `orderBy("pdfUrl")` 이었다. 그런데
//   PDF 이관이 끝나면 ④단계가 `pdfUrl` 을 **지운다** — 그 순간 그 계약은
//   서명 URL 이 멀쩡히 남아 있어도 **검색에서 사라졌다**(QA Canary 계약이
//   정확히 그 상태가 됐다). "대상이 없다"와 "찾지 못했다"가 구별되지 않았다.
//
//   그래서 탐색을 **문서 id 순서**로 바꾸고, 계약마다 세 객체를 **각각**
//   판정한다. 문서 id 는 Firestore 가 항상 인덱싱하므로 **새 인덱스가 필요 없다**.

/** 계약 1건이 가진 토큰 객체 셋. */
type SrvArtifactKind = "pdf" | "employer" | "worker";
/** 그 객체의 이관 필요 여부. */
type SrvArtifactNeed = "NEEDED" | "DONE" | "NOT_APPLICABLE" | "UNKNOWN";

/**
 * 그 계약 상태에서 **있어야 하는** 아티팩트.
 *
 *   canonical writer 기준이다(실측):
 *     · `pending_worker` 전이 → `employerSignature{Url,StoragePath}` 를 쓴다.
 *       PDF 와 근로자 서명은 **아직 없다**.
 *     · `completed` 전이 → `workerSignature{Url,StoragePath}` +
 *       `pdfStoragePath` + `pdfUrl` + `pdfHash` 를 쓴다.
 *   `voided`·`expired` 는 **어느 시점에 무효화됐는지 모르므로** 필수로 보지 않는다 —
 *   사업주 서명 전에 무효가 된 계약도 있을 수 있다.
 *
 * @param {unknown} status 계약 status
 * @return {Set<SrvArtifactKind>} 그 상태에서 반드시 존재해야 하는 객체들
 */
function srvRequiredArtifacts(status: unknown): Set<SrvArtifactKind> {
  if (status === "completed") {
    return new Set<SrvArtifactKind>(["pdf", "employer", "worker"]);
  }
  if (status === "pending_worker") {
    return new Set<SrvArtifactKind>(["employer"]);
  }
  return new Set<SrvArtifactKind>();
}

/**
 * 객체 하나의 이관 필요성을 판정한다.
 *
 *   `pdfUrl` 이 없다고 **완료라고 보지 않는다** — 완료는 네 단계가 말한다.
 *   URL 도 경로도 없을 때는 두 경우를 **구별한다**:
 *     · 그 상태에서 원래 없는 것    → NOT_APPLICABLE
 *       (예: `pending_worker` 의 근로자 서명)
 *     · 있어야 하는데 없는 것        → UNKNOWN (필수 누락)
 *       (예: `completed` 인데 PDF 가 없다 — 데이터가 깨진 것이다)
 *   둘을 섞으면 **깨진 계약이 "할 일 없음"으로 숨는다.**
 *
 * @param {string} contractId 계약 id
 * @param {FirebaseFirestore.DocumentData} data 계약 문서
 * @param {SrvArtifactKind} kind "pdf" | "employer" | "worker"
 * @return {{need: SrvArtifactNeed, reason: string}} 판정과 사유
 */
function srvClassifyContractArtifact(
  contractId: string,
  data: FirebaseFirestore.DocumentData,
  kind: SrvArtifactKind,
): {need: SrvArtifactNeed; reason: string} {
  const isPdf = kind === "pdf";
  const role = (kind === "employer" ? "employer" : "worker") as SrvSigRole;
  const urlField = isPdf ? "pdfUrl" : srvSigFields(role).urlField;
  const pathField = isPdf ? "pdfStoragePath" : srvSigFields(role).pathField;

  const done = isPdf ?
    srvIsContractPdfMigrationComplete(data["pdfMigration"]) :
    srvIsContractSigMigrationComplete(data["signatureMigration"], role);
  if (done) return {need: "DONE", reason: "네 단계 완료"};

  const rawUrl = data[urlField];
  const rawPath = data[pathField];
  const hasUrl = typeof rawUrl === "string" && rawUrl.length > 0;
  const hasPath = typeof rawPath === "string" && rawPath.length > 0;
  if (!hasUrl && !hasPath) {
    // [SIG-QA-CANARY §2] NOT_APPLICABLE ≠ MISSING_REQUIRED.
    //   그 상태에서 있어야 할 것이 없으면 "할 일 없음"이 아니라 **모르는 것**이다.
    if (srvRequiredArtifacts(data["status"]).has(kind)) {
      return {need: "UNKNOWN",
        reason: `필수 아티팩트 누락 (status=${String(data["status"])})`};
    }
    return {need: "NOT_APPLICABLE", reason: "URL·경로 둘 다 없음"};
  }

  const path = hasPath ?
    (rawPath as string) : srvContractPdfPathFromLegacyUrl(rawUrl);
  if (path === null) {
    // URL 은 있는데 경로를 읽어 내지 못했다 — 모르는 상태다.
    return {need: "UNKNOWN", reason: "URL 에서 경로를 역산하지 못함"};
  }
  const owned = isPdf ?
    srvIsOwnedContractPdfPath(path, contractId) :
    srvIsOwnedContractSigPath(path, contractId, role);
  if (!owned) return {need: "UNKNOWN", reason: "경로 소유·역할 불일치"};

  return {need: "NEEDED", reason: hasPath ? "경로 기록됨" : "레거시 URL"};
}

/**
 * 계약 1건의 세 객체를 한꺼번에 판정한다.
 *
 * @param {string} contractId 계약 id
 * @param {FirebaseFirestore.DocumentData} data 계약 문서
 * @return {Record<string, {need: SrvArtifactNeed, reason: string}>} 판정표
 */
function srvClassifyContract(
  contractId: string,
  data: FirebaseFirestore.DocumentData,
): Record<SrvArtifactKind, {need: SrvArtifactNeed; reason: string}> {
  return {
    pdf: srvClassifyContractArtifact(contractId, data, "pdf"),
    employer: srvClassifyContractArtifact(contractId, data, "employer"),
    worker: srvClassifyContractArtifact(contractId, data, "worker"),
  };
}

/** 셋 중 하나라도 손댈 것이 있으면 이관 대상이다. */
const SRV_ARTIFACT_KINDS: SrvArtifactKind[] = ["pdf", "employer", "worker"];

/**
 * 그 계약이 이관 대상인가.
 *
 * @param {Record<SrvArtifactKind, {need: SrvArtifactNeed, reason: string}>} c 판정표
 * @return {boolean} NEEDED 가 하나라도 있으면 true
 */
function srvContractNeedsMigration(
  c: Record<SrvArtifactKind, {need: SrvArtifactNeed; reason: string}>,
): boolean {
  return SRV_ARTIFACT_KINDS.some((k) => c[k].need === "NEEDED");
}

// ─── 2-B-3. callableMigrateContractPdfPaths ─────────────────────────────────
//
// 입력: { limit?, dryRun?, contractIds? }
// 출력: { scanned, migrated, skipped, failed, complete, results }
//
// SUPER_ADMIN 전용. **기본은 dryRun** 이다 — 실제 회수는 `dryRun: false` 를
// 명시해야 일어난다. 실행 자체가 승인 사항이라 기본값을 안전한 쪽에 둔다.
//
// 멱등: 이미 끝난 계약은 건너뛴다. 중단되면 다음 호출이 그 자리에서 잇는다.
// 부분 실패는 전체를 멈추지 않는다 — 건별로 사유를 남기고 계속한다.
//
// [DEV-CANARY §4] **실제 회수는 QA Canary 단건 경로에서만 일어난다.**
//
//   이전 구현은 `dryRun: false` 하나로 실제 토큰 회수가 시작됐고, `contractIds`
//   를 주지 않으면 `orderBy("pdfUrl").limit(cap)` 이 **아무 계약이나 최대 400건**
//   을 잡았다. SUPER_ADMIN 이 실수로 한 번 호출하면 실사용자 계약이 이관된다.
//   `batchSize: 1` 은 "1건만 고른다"는 뜻일 뿐 "**그 1건이 QA 계약이다**"를
//   보장하지 않는다.
//
//   그래서 실제 회수에 세 가지를 **서버가** 요구한다:
//     ① DEV 프로젝트에서만    — 런타임 환경에서 읽으므로 입력으로 못 바꾼다
//     ② 정확히 1건의 contractId — 범위 질의로는 회수 자체가 불가능하다
//     ③ 그 계약에 QA 표식      — 합성 계약을 만들 때 Admin SDK 가 심는 시각
//
//   Stage D(실사용자 계약 일괄 이관)는 이 가드를 **명시적으로 완화하는 별도
//   승인**이 있을 때 연다. 그때까지 일괄 경로는 dryRun 으로만 돈다.
const SRV_QA_CANARY_PROJECT = "alfit-89567";
/** QA Canary 계약임을 서버가 알아보는 표식 — 이름 문자열로 판별하지 않는다. */
const SRV_QA_CANARY_FIELD = "qaCanaryAt";

export const callableMigrateContractPdfPaths = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 540},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");

    const {limit: rawLimit, dryRun: rawDryRun, contractIds, qaCanary,
      startAfterId} = (request.data ?? {}) as {
      limit?: number; dryRun?: boolean; contractIds?: string[];
      qaCanary?: boolean; startAfterId?: string;
    };
    // 이 페이지에서 **훑은** 문서와 다음 커서 — 대상 수와 별도로 센다.
    let scannedIds: string[] = [];
    let nextCursor: string | null = null;
    // 기본 dryRun — 실제 회수는 명시적으로 켜야 한다.
    const dryRun = rawDryRun !== false;
    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 50, 400);

    // [DEV-CANARY §4] 실제 회수의 문은 QA Canary 단건 경로 하나뿐이다.
    const isQaCanary = qaCanary === true;
    if (!dryRun && !isQaCanary) {
      throw new HttpsError("failed-precondition",
        "실제 이관은 QA Canary 단건 경로에서만 허용됩니다. " +
        "일괄 이관은 별도 승인이 필요합니다.");
    }
    if (isQaCanary) {
      // ① DEV 프로젝트 — 런타임이 알려 주는 값이라 입력으로 못 바꾼다.
      const projectId = process.env.GCLOUD_PROJECT ??
        process.env.GCP_PROJECT ?? "";
      if (projectId !== SRV_QA_CANARY_PROJECT) {
        throw new HttpsError("failed-precondition",
          "QA Canary 는 DEV 프로젝트에서만 실행할 수 있습니다.");
      }
      // ② 정확히 1건 — 범위 질의로는 회수가 시작될 수 없다.
      if (!Array.isArray(contractIds) || contractIds.length !== 1) {
        throw new HttpsError("invalid-argument",
          "QA Canary 는 contractId 정확히 1건을 요구합니다.");
      }
    }

    let docs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    if (Array.isArray(contractIds) && contractIds.length > 0) {
      if (contractIds.length > cap) {
        throw new HttpsError("invalid-argument",
          `contractIds 는 최대 ${cap}개까지 허용됩니다.`);
      }
      const snaps = await Promise.all(contractIds.map((id) =>
        db.collection("employment_contracts").doc(id).get()));
      docs = snaps.filter((s) => s.exists) as
        FirebaseFirestore.QueryDocumentSnapshot[];
    } else {
      // [TARGET-DISCOVERY] 문서 id 순서로 훑는다.
      //
      //   `orderBy("pdfUrl")` 은 그 필드가 **있는** 문서만 돌려준다. PDF 이관
      //   ④단계가 `pdfUrl` 을 지우는 순간, 서명이 남은 계약이 검색에서 빠졌다.
      //   문서 id 는 모든 문서가 가지므로 **누락이 생기지 않는다**.
      //   (문서 id 는 항상 인덱싱돼 있어 새 인덱스도 필요 없다.)
      //
      //   조건에 맞지 않는 문서도 **커서는 전진**한다 — 그래야 다음 페이지가
      //   같은 구간을 다시 읽지 않는다. 그래서 "스캔 수"와 "대상 수"를 따로 센다.
      let q = db.collection("employment_contracts")
        .orderBy(admin.firestore.FieldPath.documentId())
        .limit(cap);
      if (typeof startAfterId === "string" && startAfterId.length > 0) {
        q = db.collection("employment_contracts")
          .orderBy(admin.firestore.FieldPath.documentId())
          .startAfter(startAfterId)
          .limit(cap);
      }
      const snap = await q.get();
      scannedIds = snap.docs.map((d) => d.id);
      // 이 페이지의 **마지막 문서**가 커서다. 대상이 0건이어도 전진한다.
      nextCursor = snap.docs.length === cap ?
        (snap.docs[snap.docs.length - 1]?.id ?? null) : null;
      docs = snap.docs.filter((d) =>
        srvContractNeedsMigration(srvClassifyContract(d.id, d.data())));
    }

    const results: Record<string, unknown>[] = [];
    let migrated = 0;
    let skipped = 0;
    let failed = 0;
    for (const d of docs) {
      const data = d.data();
      // [DEV-CANARY §4] ③ 그 계약이 QA 용임을 **서버가** 확인한다.
      //   이름 문자열이 아니라 Admin SDK 가 심은 시각 필드를 본다.
      //   표식이 없으면 실사용자 계약일 수 있으므로 회수를 시작하지 않는다.
      if (isQaCanary && data[SRV_QA_CANARY_FIELD] == null) {
        throw new HttpsError("failed-precondition",
          "QA Canary 표식이 없는 계약입니다. 실사용자 계약일 수 있습니다.");
      }
      // [SIG-MIGRATION] 이관의 단위는 **계약 1건**이고, 그 안에 PDF 1개와
      //   서명 2개가 있다. 셋은 서로 다른 Storage 객체이므로 **각각** 상태를
      //   갖고 **각각** 실패할 수 있다 — 하나가 실패해도 나머지를 멈추지 않는다.
      // [TARGET-DISCOVERY] 객체마다 따로 판정한다 — "완료"와 "해당 없음"은
      //   다른 사실이다. `pending_worker` 의 근로자 서명은 아직 **없는** 것이지
      //   미완료가 아니다. 그걸 미완료로 세면 그 계약이 영영 대상으로 남는다.
      const cls = srvClassifyContract(d.id, data);
      if (!srvContractNeedsMigration(cls)) {
        skipped++;
        results.push({contractId: d.id, classification: cls,
          skipped: "이관할 것이 없다"});
        continue;
      }
      try {
        const parts: Record<string, unknown>[] = [];
        if (cls.pdf.need === "NEEDED") {
          parts.push(await srvMigrateOneContractPdf(d.id, data, dryRun));
        }
        for (const role of SRV_SIG_ROLES) {
          if (cls[role].need !== "NEEDED") continue;
          parts.push(
            await srvMigrateOneContractSignature(d.id, data, role, dryRun));
        }
        // 건별 판정: 하나라도 실패하면 그 계약은 완료가 아니다.
        //   전부 skip 이면 이관할 것이 없었다는 뜻이다.
        const anyFailed = parts.some((p) => p["error"] !== undefined);
        const allSkipped = parts.length > 0 &&
          parts.every((p) => p["skipped"] !== undefined);
        results.push({contractId: d.id, classification: cls, parts});
        if (anyFailed) failed++;
        else if (allSkipped) skipped++;
        else migrated++;
      } catch (e: unknown) {
        failed++;
        const msg = e instanceof Error ? e.message : String(e);
        console.error(`[migrateContractPdf] ${d.id} 실패: ${msg}`);
        results.push({contractId: d.id, error: "unexpected"});
      }
    }

    // [TARGET-DISCOVERY] "훑은 수"와 "대상 수"는 다른 사실이다 —
    //   둘을 한 숫자로 합치면 "대상이 없다"와 "못 찾았다"가 섞인다.
    console.log(
      `[migrateContractPdf] dryRun=${dryRun} scanned=${scannedIds.length} ` +
      `candidates=${docs.length} migrated=${migrated} skipped=${skipped} ` +
      `failed=${failed} more=${nextCursor !== null}`);
    return {
      // `scanned` 는 이 페이지에서 **대상으로 고른** 수다(기존 의미 유지).
      scanned: docs.length,
      candidates: docs.length,
      scannedDocs: scannedIds.length,
      migrated, skipped, failed, dryRun, results,
      nextCursor,
      hasMore: nextCursor !== null,
    };
  }
);

// ─── 2-C. callableGetContractPdfSignedUrl ───────────────────────────────────
//
// 입력: { contractId }   ← Storage 경로·사업장 id 를 **클라이언트에서 받지 않는다**
// 출력: { signedUrl, expiresInSeconds }
//
// 인가는 `firestore.rules` 의 employment_contracts get 과 **같은 의미**다:
//   계약 당사자(workerId) · 사업장 관리자(adminIds/ownerId) ·
//   canManageContract SubAdmin · SUPER_ADMIN
// 권한 판정은 `assertBizAdmin` + canManageContract 재확인으로,
// `callableGetContractsByBiz` 와 같은 한 벌을 쓴다.
//
// [수명] 15분. Signed URL 도 만료 전에는 링크를 가진 누구나 열 수 있다 —
//   이 callable 이 보장하는 것은 **발급 시점의 권한 확인과 만료 제한**이지
//   즉시 회수가 아니다. 즉시 회수는 토큰 회수(별도 단계)가 담당한다.
export const callableGetContractPdfSignedUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {contractId} = (request.data ?? {}) as {contractId?: string};
    if (!contractId || typeof contractId !== "string" ||
        contractId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "contractId가 필요합니다.");
    }

    const snap = await db.collection("employment_contracts")
      .doc(contractId).get();
    if (!snap.exists) {
      throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    }
    const data = snap.data() ?? {};

    // ── 인가 ────────────────────────────────────────────────
    //   PDF 와 서명 PNG 가 **같은 판정**을 쓴다(`srvAssertContractViewAccess`).
    //   같은 계약에서 한쪽만 열리는 상태가 생기지 않게 한 곳으로 모았다.
    const isParty = await srvAssertContractViewAccess(callerUid, data);

    // ── 경로 결정 ───────────────────────────────────────────
    //   canonical 은 `pdfStoragePath` 다. 없으면 레거시 `pdfUrl` 에서 경로만
    //   역산한다(토큰은 쓰지 않는다). 둘 다 없으면 PDF 가 아직 없는 계약이다.
    const storedPath = data["pdfStoragePath"];
    let storagePath: string | null =
      typeof storedPath === "string" && storedPath.length > 0 ?
        storedPath : null;
    let pathSource = "pdfStoragePath";
    if (storagePath === null) {
      storagePath = srvContractPdfPathFromLegacyUrl(data["pdfUrl"]);
      pathSource = "legacyPdfUrl";
    }
    if (storagePath === null) {
      throw new HttpsError(
        "failed-precondition", "아직 계약서 PDF가 생성되지 않았습니다.");
    }
    if (!srvIsOwnedContractPdfPath(storagePath, contractId)) {
      console.error(
        `[getContractPdfSignedUrl] 경로 소유 불일치 — contract=${contractId}` +
        ` source=${pathSource}`);
      throw new HttpsError(
        "failed-precondition", "계약서 파일 경로가 올바르지 않습니다.");
    }

    const file = admin.storage().bucket().file(storagePath);
    const [exists] = await file.exists();
    if (!exists) {
      // 권한 없음과 파일 없음을 다른 말로 돌려준다 — 운영자가 구별해야 한다.
      throw new HttpsError("not-found", "계약서 파일이 존재하지 않습니다.");
    }

    const ttlSeconds = 15 * 60;
    let signedUrl: string;
    try {
      const [url] = await file.getSignedUrl({
        action: "read",
        expires: Date.now() + ttlSeconds * 1000,
      });
      signedUrl = url;
    } catch (e: unknown) {
      const msg = e instanceof Error ? e.message : String(e);
      console.error(`[getContractPdfSignedUrl] getSignedUrl 실패: ${msg}`);
      throw new HttpsError("internal", "계약서 링크를 만들지 못했습니다.");
    }

    // URL·토큰은 로그에 남기지 않는다 — 누가 무엇을 열었는지만 남긴다.
    console.log(
      `[getContractPdfSignedUrl] uid=${callerUid} contract=${contractId}` +
      ` party=${isParty} source=${pathSource}`);
    return {signedUrl, expiresInSeconds: ttlSeconds};
  }
);

// [R8P6-SIG-CUTOVER] 서명 이미지의 **판(version)** — 클라이언트 캐시 키의 근거.
//
//   `_newContractAttemptPrefix` 가 요청마다 무작위 16바이트를 쓰므로 attempt 경로의
//   파일은 **불변**이다. 그래서 그 attempt 가 그대로 캐시 키가 된다.
//   반대로 `contractId + role` 만으로 키를 만들면 **재서명 뒤에도 옛 서명 이미지가
//   계속 보인다** — 같은 계약의 새 서명이 새 경로에 저장되기 때문이다.
//
//   경로 전체는 돌려주지 않는다(클라이언트는 경로를 알 필요가 없고, 알게 되면
//   다음에 그 경로를 서버로 보내려는 유혹이 생긴다). attempt 식별자만 보낸다.
//   레거시 경로(attempt 없음)는 지금의 writer 가 만들지 않으므로 더 이상 변하지
//   않는다 — 고정 문자열 하나로 충분하다.
const SRV_SIG_ATTEMPT_RE =
  /^contracts\/[A-Za-z0-9_-]{1,128}\/attempts\/([0-9a-f]{8,64})\//;

/**
 * 서명 이미지 경로에서 캐시 판 식별자를 뽑는다.
 *
 * @param {string} path 소유 검증을 **이미 통과한** Storage 경로
 * @return {string} attempt 식별자, 레거시 경로면 "legacy"
 */
function srvContractSigVersion(path: string): string {
  const m = SRV_SIG_ATTEMPT_RE.exec(path);
  return m !== null ? m[1] : "legacy";
}

/**
 * 계약 1건에 대한 열람 인가 — PDF·서명이 같은 판정을 쓴다.
 *
 *   당사자 본인이면 사업장 권한을 보지 않는다. 그 외에는 **지금의** 사업장
 *   관계와 계약 관리 권한을 확인한다 — 과거에 받은 링크가 근거가 되지 않는다.
 *
 * @param {string} callerUid 호출자
 * @param {FirebaseFirestore.DocumentData} data 계약 문서 데이터
 * @return {Promise<boolean>} 당사자면 true, 관리자 경로면 false (통과 시)
 */
async function srvAssertContractViewAccess(
  callerUid: string,
  data: FirebaseFirestore.DocumentData,
): Promise<boolean> {
  const workerId = data["workerId"] as string | undefined;
  const businessId = data["businessId"] as string | undefined;
  if (typeof workerId === "string" && workerId === callerUid) return true;
  if (!businessId) {
    // 사업장을 모르는 계약은 당사자 외에 열어 줄 근거가 없다.
    throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
  }
  // [J01] 대상 계약 사업장과의 관계 + canManageContract(역할 이름으로 건너뛰지 않는다 · 이 reader 의 기존 정책 그대로).
  await authorizeBusiness(callerUid, businessId, {perm: "canManageContract"});
  return false;
}

export const callableGetContractSignatureUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {contractId, role} = (request.data ?? {}) as {
      contractId?: string; role?: string;
    };
    if (!contractId || typeof contractId !== "string" ||
        contractId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "contractId가 필요합니다.");
    }
    if (role !== "employer" && role !== "worker") {
      throw new HttpsError("invalid-argument", "role이 올바르지 않습니다.");
    }

    const snap = await db.collection("employment_contracts")
      .doc(contractId).get();
    if (!snap.exists) {
      throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    }
    const data = snap.data() ?? {};
    const isParty = await srvAssertContractViewAccess(callerUid, data);

    // 경로 결정 — canonical 우선, 없으면 레거시 URL 에서 역산(토큰 미사용).
    const pathField = role === "employer" ?
      "employerSignatureStoragePath" : "workerSignatureStoragePath";
    const urlField = role === "employer" ?
      "employerSignatureUrl" : "workerSignatureUrl";
    const stored = data[pathField];
    let storagePath: string | null =
      typeof stored === "string" && stored.length > 0 ? stored : null;
    let pathSource = pathField;
    if (storagePath === null) {
      storagePath = srvContractPdfPathFromLegacyUrl(data[urlField]);
      pathSource = "legacyUrl";
    }
    if (storagePath === null) {
      throw new HttpsError(
        "failed-precondition", "아직 서명이 등록되지 않았습니다.");
    }
    if (!srvIsOwnedContractSigPath(storagePath, contractId, role)) {
      console.error(
        `[getContractSignatureUrl] 경로 소유 불일치 — contract=${contractId}` +
        ` role=${role} source=${pathSource}`);
      throw new HttpsError(
        "failed-precondition", "서명 파일 경로가 올바르지 않습니다.");
    }

    const file = admin.storage().bucket().file(storagePath);
    const [exists] = await file.exists();
    if (!exists) {
      throw new HttpsError("not-found", "서명 파일이 존재하지 않습니다.");
    }

    const ttlSeconds = 15 * 60;
    let signedUrl: string;
    try {
      const [url] = await file.getSignedUrl({
        action: "read",
        expires: Date.now() + ttlSeconds * 1000,
      });
      signedUrl = url;
    } catch (e: unknown) {
      const msg = e instanceof Error ? e.message : String(e);
      console.error(`[getContractSignatureUrl] getSignedUrl 실패: ${msg}`);
      throw new HttpsError("internal", "서명 링크를 만들지 못했습니다.");
    }

    // URL·토큰은 로그에 남기지 않는다.
    console.log(
      `[getContractSignatureUrl] uid=${callerUid} contract=${contractId}` +
      ` role=${role} party=${isParty} source=${pathSource}`);
    return {
      signedUrl,
      expiresInSeconds: ttlSeconds,
      // [R8P6-SIG-CUTOVER] 클라이언트 캐시 키의 근거 — URL 은 15분마다 바뀌므로
      //   URL 자체를 키로 쓰면 같은 서명을 매번 다시 내려받는다.
      signatureVersion: srvContractSigVersion(storagePath),
    };
  }
);

// ─── 3. callableGetContractsByBiz ────────────────────────────────────────────
export const callableGetContractsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetContractsByBiz
);
/**
 * [J10 · 읽기 묶음] callableGetContractsByBiz 의 handler 본문 — **옮기기만 했다**(개별 endpoint 와 callableGetReadBundle 이
 *   같은 함수를 부른다 · 권한·검증·응답이 갈라지지 않게). 쓰기 0(읽기·직렬화만).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetContractsByBiz(request: CallableRequest<any>) {
  const callerUid = requireAuth(request);

  const {
    businessId, applicationId, applicationIds, terminationStatus,
    status, toId, workDetailId, workerId, isLongTerm, limit: rawLimit,
    startAfterId,
  } = (request.data ?? {}) as {
    businessId?: string; applicationId?: string; applicationIds?: string[];
    terminationStatus?: string; status?: string; toId?: string;
    workDetailId?: string; workerId?: string; isLongTerm?: boolean; limit?: number;
    startAfterId?: string;
  };

  if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
    throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
  }
  if (applicationIds !== undefined && (!Array.isArray(applicationIds) || applicationIds.length === 0)) {
    throw new HttpsError("invalid-argument", "applicationIds가 비어있습니다.");
  }
  // [CONTRACT-DOS-FIX] applicationIds 배열 50개 초과 시 거부
  //   초과 시 병렬 Firestore 쿼리 폭발 → CF 메모리/타임아웃 소진 및 과금 급증
  if (Array.isArray(applicationIds) && applicationIds.length > 50) {
    throw new HttpsError("invalid-argument", "applicationIds는 최대 50개까지 허용됩니다.");
  }
  // [CONTRACT-WHITELIST] status/terminationStatus 허용 목록 — 임의 값 Firestore 쿼리 조작 차단
  const VALID_CONTRACT_STATUSES_SET = new Set(["pending_employer", "pending_worker", "active", "completed", "voided", "expired"]);
  const VALID_TERMINATION_STATUSES = new Set(RESIGN_REQUEST_STATUSES);
  if (status !== undefined && !VALID_CONTRACT_STATUSES_SET.has(status)) {
    throw new HttpsError("invalid-argument", `허용되지 않는 status 값입니다: ${status}`);
  }
  if (terminationStatus !== undefined && !VALID_TERMINATION_STATUSES.has(terminationStatus)) {
    throw new HttpsError("invalid-argument", `허용되지 않는 terminationStatus 값입니다: ${terminationStatus}`);
  }

  // [CF-CONTRACT-SERVER-PERM-GAP FIX · J01] 대상 사업장 관계 + canManageContract — 소유자·adminIds·슈퍼관리자는
  //   관계로 통과, 하위 관리자(다른 사업장 소유자 포함)는 플래그. 역할 이름으로 건너뛰지 않는다.
  await authorizeBusiness(callerUid, businessId, {perm: "canManageContract"});

  const cap = Math.min(
    typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 100,
    1000
  );

  const buildBase = (): admin.firestore.Query => {
    let q: admin.firestore.Query = db
      .collection("employment_contracts")
      .where("businessId", "==", businessId);
    if (terminationStatus) q = q.where("terminationStatus", "==", terminationStatus);
    if (status) q = q.where("status", "==", status);
    if (toId) q = q.where("toId", "==", toId);
    if (workDetailId) q = q.where("workDetailId", "==", workDetailId);
    if (workerId) q = q.where("workerId", "==", workerId);
    if (isLongTerm !== undefined) q = q.where("isLongTerm", "==", isLongTerm);
    return q;
  };

  let docs: admin.firestore.QueryDocumentSnapshot[];

  if (applicationIds && applicationIds.length > 0) {
    const snaps = await Promise.all(
      applicationIds.map((aid) =>
        // [PERF-05] applicationId:계약서 = 1:1 → limit(1)로 수정 (기존 limit(cap)은 최악 50×cap 읽기 과금)
        buildBase().where("applicationId", "==", aid).limit(1).get()
      )
    );
    const seen = new Set<string>();
    docs = [];
    for (const snap of snaps) {
      for (const d of snap.docs) {
        if (!seen.has(d.id)) {
          seen.add(d.id);
          docs.push(d);
        }
      }
    }
  } else {
    let q = buildBase();
    if (applicationId) q = q.where("applicationId", "==", applicationId);
    if (startAfterId) {
      const cursorSnap = await db.collection("employment_contracts").doc(startAfterId).get();
      // [CONTRACT-CURSOR-FIX] 커서 문서가 요청 사업장 소속인지 검증 — 타 사업장 커서로 페이지네이션 오동작 차단
      if (cursorSnap.exists && cursorSnap.data()?.businessId === businessId) {
        q = q.startAfter(cursorSnap);
      }
    }
    q = q.limit(cap);
    const snap = await q.get();
    docs = snap.docs;
  }

  return {
    // [R8P6-PDF-REMEDIATION] 목록에 영구 URL 을 싣지 않는다 — §getMyContracts 와 동일.
    contracts: docs.map((d) => srvStripContractPdfUrl(d.id, d.data())),
  };
}

// ─── callableGetHistoricalContracts ──────────────────────────────────────────
// [DATA-ARCH-CONTRACT-P3] 전(前) 사업장 오너 — 보존된 계약서 목록 조회
// 호출 가능 조건: request.auth.uid == historicalOwnerUid (자기 자신만)
// 반환: 요약 목록 (pdfUrl 미포함, pdfAvailable boolean만 포함)
// Input:  { lastDocId?: string, pageSize?: number }
// Output: { contracts: [...], lastDocId: string | null, hasMore: boolean }
export const callableGetHistoricalContracts = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    // ── 1. 인증 ────────────────────────────────────────────────────────────────
    const callerUid = requireAuth(request);

    // ── 2. 입력 검증 ───────────────────────────────────────────────────────────
    // [GAP-A] strict pageSize: coerce/clamp 금지 — 비정수·범위외·NaN·Infinity 즉시 거부
    const rawData = (request.data ?? {}) as Record<string, unknown>;
    // [GAP-C] strict lastDocId: 타입 오류/빈 문자열 즉시 거부 (C-I2 + C-I3 해소)
    const rawLastDocId = rawData.lastDocId;
    let lastDocId: string | undefined;
    if (rawLastDocId === undefined || rawLastDocId === null) {
      lastDocId = undefined;
    } else if (
      typeof rawLastDocId !== "string" ||
      rawLastDocId.trim().length === 0
    ) {
      throw new HttpsError("invalid-argument", "유효하지 않은 커서입니다.");
    } else {
      lastDocId = rawLastDocId;
    }
    const rawPageSize = rawData.pageSize;
    let pageSize: number;
    if (rawPageSize === undefined || rawPageSize === null) {
      pageSize = 20;
    } else if (
      typeof rawPageSize !== "number" ||
      !Number.isFinite(rawPageSize) ||
      !Number.isInteger(rawPageSize) ||
      rawPageSize < 1 ||
      rawPageSize > 100
    ) {
      throw new HttpsError("invalid-argument", "pageSize는 1 이상 100 이하의 정수여야 합니다.");
    } else {
      pageSize = rawPageSize;
    }

    // ── 3. 기본 쿼리 (status 필터 없음 — 모든 보존 기록 노출) ─────────────────
    let q: FirebaseFirestore.Query = db
      .collection("employment_contracts")
      .where("historicalOwnerUid", "==", callerUid)
      .orderBy("createdAt", "desc")
      .limit(pageSize + 1);

    // ── 4. 커서 (다른 소유자 문서 커서 우회 차단) ──────────────────────────────
    if (lastDocId) {
      const lastSnap = await db.collection("employment_contracts").doc(lastDocId).get();
      if (!lastSnap.exists) {
        throw new HttpsError("invalid-argument", "유효하지 않은 커서입니다.");
      }
      if (lastSnap.data()?.historicalOwnerUid !== callerUid) {
        throw new HttpsError("permission-denied", "접근 권한이 없는 커서입니다.");
      }
      // [GAP-B] createdAt Timestamp 검증 — orderBy 기준 필드 누락 시 커서 거부
      const cursorCreatedAt = lastSnap.data()?.createdAt;
      if (!(cursorCreatedAt instanceof Timestamp)) {
        throw new HttpsError("invalid-argument", "유효하지 않은 커서입니다.");
      }
      q = q.startAfter(lastSnap);
    }

    // ── 5. 쿼리 실행 ───────────────────────────────────────────────────────────
    const snap = await q.get();
    const hasMore = snap.docs.length > pageSize;
    const docs = hasMore ? snap.docs.slice(0, pageSize) : snap.docs;

    // ── 6. 요약 매핑 ───────────────────────────────────────────────────────────
    // snapshot에서 동결된 사업장명·근무자명 사용 — 삭제된 business/user 생존
    // 내부 필드(historicalOwnerUid, pdfUrl, 서명URL, 해시, ID참조 등) 미포함
    const contracts = docs.map((d) => {
      const data = d.data();
      const snapshotData = (
        typeof data.snapshot === "object" && data.snapshot !== null
          ? data.snapshot
          : {}
      ) as Record<string, unknown>;

      const summary: Record<string, unknown> = {
        contractId:      d.id,
        businessId:      data.businessId      ?? null,
        businessName:    snapshotData.businessName ?? null,
        workerId:        data.workerId         ?? null,
        workerName:      snapshotData.workerName   ?? null,
        status:          data.status           ?? null,
        isLongTerm:      data.isLongTerm       ?? null,
        createdAt:       data.createdAt        ?? null,
        employerSignedAt: data.employerSignedAt ?? null,
        workerSignedAt:  data.workerSignedAt   ?? null,
        contractVoidedAt: data.contractVoidedAt ?? null,
        voidReason:      data.voidReason       ?? null,
        // pdfUrl 직접 노출 금지 — boolean만 반환
        pdfAvailable:
          typeof data.pdfUrl === "string" &&
          (data.pdfUrl as string).trim().length > 0,
      };
      return serializeFirestoreData(summary);
    });

    return {
      contracts,
      lastDocId: docs.length > 0 ? docs[docs.length - 1].id : null,
      hasMore,
    };
  }
);

// ─── callableGetHistoricalContractById ───────────────────────────────────────
/**
 * [R8P6-PDF-REMEDIATION] 보존 계약서의 15분 Signed URL.
 *
 *   `callableGetHistoricalContractById` 는 사업장이 삭제된 뒤의 열람이라
 *   `assertBizAdmin` 이 성립하지 않는다. 그래서 그 CF 의 인가
 *   (`historicalOwnerUid === callerUid`)를 **그대로 둔 채** 여기서 링크만 만든다.
 *   호출 전에 인가가 끝났다는 전제이므로 이 함수는 권한을 보지 않는다.
 *
 *   실패는 null 로 돌려준다 — 상세 화면 전체를 못 열게 하지 않는다.
 *   파일이 없는 것과 PDF 가 아직 없는 것을 구별할 필요가 없는 자리다
 *   (호출부는 `null`이면 "PDF 없음"으로 그린다).
 *
 * @param {string} contractId 계약 id (인가 완료)
 * @param {FirebaseFirestore.DocumentData} data 계약 문서 데이터
 * @return {Promise<string | null>} Signed URL 또는 null
 */
async function srvHistoricalContractPdfSignedUrl(
  contractId: string,
  data: FirebaseFirestore.DocumentData,
): Promise<string | null> {
  const stored = data["pdfStoragePath"];
  const path = typeof stored === "string" && stored.length > 0 ?
    stored : srvContractPdfPathFromLegacyUrl(data["pdfUrl"]);
  if (path === null || !srvIsOwnedContractPdfPath(path, contractId)) return null;
  try {
    const file = admin.storage().bucket().file(path);
    const [exists] = await file.exists();
    if (!exists) return null;
    const [url] = await file.getSignedUrl({
      action: "read",
      expires: Date.now() + 15 * 60 * 1000,
    });
    return url;
  } catch (e: unknown) {
    const msg = e instanceof Error ? e.message : String(e);
    console.error(`[historicalContractPdf] Signed URL 실패 — ${contractId}: ${msg}`);
    return null;
  }
}

// [DATA-ARCH-CONTRACT-P3] 전(前) 사업장 오너 — 보존된 계약서 단건 상세 조회
// 호출 가능 조건: data.historicalOwnerUid == callerUid (자기 자신만)
// IDOR 방어: contractId 단독 보유는 접근 근거 아님 — historicalOwnerUid 일치 필수
// 반환: 상세 DTO (pdfUrl, snapshot, articles, slots 포함; 서명URL·내부필드 미포함)
// Input:  { contractId: string }
// Output: 계약서 상세 DTO
export const callableGetHistoricalContractById = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    // ── 1. 인증 ────────────────────────────────────────────────────────────────
    const callerUid = requireAuth(request);

    // ── 2. 입력 검증 ───────────────────────────────────────────────────────────
    const {contractId} = (request.data ?? {}) as {contractId?: string};
    if (
      !contractId ||
      typeof contractId !== "string" ||
      contractId.trim().length === 0
    ) {
      throw new HttpsError("invalid-argument", "contractId가 필요합니다.");
    }

    // ── 3. 문서 조회 ───────────────────────────────────────────────────────────
    const docSnap = await db
      .collection("employment_contracts")
      .doc(contractId.trim())
      .get();

    // ── 4. not-found 마스킹 (문서 미존재 + 소유자 불일치 동일 응답) ────────────
    // IDOR: contractId 단독으로 타인 계약 존재 여부 노출 방지
    if (!docSnap.exists) {
      throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    }
    const data = docSnap.data()!;
    if (
      typeof data.historicalOwnerUid !== "string" ||
      data.historicalOwnerUid !== callerUid
    ) {
      throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    }

    // ── 5. 상세 DTO 구성 ───────────────────────────────────────────────────────
    // snapshot/articles/slots: 계약 당시 동결 데이터 (live business/user 불필요)
    // 서명 이미지 URL 미포함: historical read UI는 PDF 중심 (raw 서명 이미지 불필요)
    // historicalOwnerUid 미포함: 내부 인가 필드, 호출자에게 반환 불필요
    const snapshotData = (
      typeof data.snapshot === "object" && data.snapshot !== null
        ? data.snapshot
        : {}
    ) as Record<string, unknown>;
    const articlesData = Array.isArray(data.articles) ? data.articles : [];
    // [GAP-D] applicationId 노출 차단 — 운영 참조 키는 historical archive DTO 미포함
    // 계약 내용(근무일/시간/임금)만 추출; 말폼 슬롯은 skip하지 않고 null-safe 처리
    const slotsData = (Array.isArray(data.slots) ? data.slots : [])
      .filter((s): s is Record<string, unknown> => typeof s === "object" && s !== null)
      .map((s) => ({
        workDate:  s["workDate"]  ?? null,
        startTime: s["startTime"] ?? null,
        endTime:   s["endTime"]   ?? null,
        wage:      s["wage"]      ?? null,
        wageType:  s["wageType"]  ?? null,
      }));

    const detail: Record<string, unknown> = {
      contractId:       docSnap.id,
      businessId:       data.businessId       ?? null,
      businessName:     snapshotData.businessName ?? null,
      workerId:         data.workerId          ?? null,
      workerName:       snapshotData.workerName   ?? null,
      status:           data.status            ?? null,
      isLongTerm:       data.isLongTerm        ?? null,
      createdAt:        data.createdAt         ?? null,
      employerSignedAt: data.employerSignedAt  ?? null,
      workerSignedAt:   data.workerSignedAt    ?? null,
      contractVoidedAt: data.contractVoidedAt  ?? null,
      voidReason:       data.voidReason        ?? null,
      snapshot:         snapshotData,
      articles:         articlesData,
      slots:            slotsData,
      // [R8P6-PDF-REMEDIATION] 영구 토큰 URL 을 그대로 돌려주지 않는다.
      //   이 CF 의 인가 근거는 `historicalOwnerUid === callerUid` 다 —
      //   사업장이 삭제된 뒤의 보존 열람이라 `assertBizAdmin` 이 성립하지 않는다.
      //   그래서 계약서용 Signed URL callable 로 보내지 않고, **여기서**
      //   같은 인가를 유지한 채 15분 Signed URL 을 만들어 준다.
      //   경로는 `pdfStoragePath`(신규) 우선, 없으면 레거시 URL 에서 역산한다.
      pdfUrl: await srvHistoricalContractPdfSignedUrl(contractId.trim(), data),
    };

    return serializeFirestoreData(detail);
  }
);

export {srvHandleGetContractsByBiz};
