// posting/to_write.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  BIZ_IMAGE_STATE_COL,
  TO_IMAGE_FIELDS,
  bizImageCreateFields,
  bizImageUpdateFields,
} from "../business_image_thumb";
import {srvAttendancePolicyBlock} from "../common/attendance";
import {authorizeBusinessInTx, isSuperAdmin, requireAuth, authorizeBusiness} from "../common/guard";
import {
  dbReadinessReader,
  evaluateContractCapability,
  hasValidBusinessLicense,
  postingNotReadyMessage,
  srvAssertBizOpenInTx,
} from "../common/business";
import type {PostingReadinessReader} from "../common/business";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {srvAssertPayScheduleValid, srvMinWageSlotViolations52} from "../common/payroll";
import {
  assertWorkTypesInBusiness,
  getEffectiveActivePostingCountTx,
  isEffectiveActiveTOForQuota,
  resolvePostingCapacityContextTx,
  srvAssertUniqueWorkDetailIds,
  srvAssertWorkDetailTimesStrict,
  srvAssertValidRequiredCount,
  srvBindWorkTypeIds,
  srvNormalizeTimestampField,
  srvNormalizeWorkDetailTimestamps,
  srvSlotEntries52,
  srvThrowMinWage52,
  srvWorkTypeCatalog,
} from "./shared";
import type {SrvWorkTypeCatalog} from "./shared";
import {kstDayKey} from "../common/kst";

/** [ARCHIVE-WRITER-FENCE] 운영 종료 사업장의 새 공고·공개 거절 문구. */
const ARCHIVE_NEW_POSTING_MESSAGE =
  "운영을 종료한 사업장에서는 공고를 만들거나 공개할 수 없습니다.";

// ═══════════════════════════════════════════════════════════
// 📦 예약 공개 처리
// ═══════════════════════════════════════════════════════════

/** 슬롯 공고 완성 판정 결과. COMPLETE 만 공개할 수 있다. */
type SrvFlexSlotCompleteness = "COMPLETE" | "INCOMPLETE" | "UNVERIFIED";

/**
 * [CREATE-ROLLBACK] 슬롯 공고의 슬롯 생성이 **끝났다고 증명되는가**.
 *
 *   callableCreateTO 가 flex 공고에 totalSlots=0 을 심고, callableCreateFlexSlots 는
 *   **마지막 커밋에서만** totalSlots 를 늘린다. 그래서 슬롯 생성이 실패·중단(앱 종료,
 *   중간 배치 실패, 서버 롤백 실패, 이전 Functions + 직접 삭제가 막힌 Rules)한 공고는
 *   totalSlots 가 0 으로 남는다 → INCOMPLETE.
 *
 *   필드가 **없는** 옛 문서는 완성 증거가 아니다. 관계 자료로 증명을 시도한다:
 *   요청 날짜 목록(`dates`)이 있고 그 날짜마다 슬롯이 있으면 COMPLETE. 날짜 목록이
 *   없거나 빠진 날짜가 있으면 UNVERIFIED — 공개하지 않는다(모름 ≠ 완성).
 *
 * @param {FirebaseFirestore.DocumentReference} toRef 공고
 * @param {FirebaseFirestore.DocumentData} d 공고 데이터
 * @param {FirebaseFirestore.Transaction} [tx] 있으면 트랜잭션 안에서 슬롯을 읽는다
 * @return {Promise<SrvFlexSlotCompleteness>} 판정
 */
async function srvFlexSlotCompleteness(
  toRef: FirebaseFirestore.DocumentReference,
  d: FirebaseFirestore.DocumentData,
  tx?: FirebaseFirestore.Transaction
): Promise<SrvFlexSlotCompleteness> {
  if (d.type !== "flex") return "COMPLETE";
  // [ARCHIVE-FLEX-PARTIAL] 여러 청크 저장이 끝나지 않았다 — totalSlots 가 앞선 저장의 값이어도 미완성.
  if ((d.slotWrite as {state?: unknown} | undefined)?.state === "IN_PROGRESS") return "INCOMPLETE";
  if (typeof d.totalSlots === "number") return d.totalSlots > 0 ? "COMPLETE" : "INCOMPLETE";
  const dates = Array.isArray(d.dates) ? (d.dates as unknown[]).filter((x) => typeof x === "string") as string[] : null;
  if (!dates || dates.length === 0) return "UNVERIFIED";
  const q = toRef.collection("slots").select("date");
  const snap = tx ? await tx.get(q) : await q.get();
  if (snap.empty) return "UNVERIFIED";
  const have = new Set(snap.docs.map((s) => {
    const v = s.get("date") as admin.firestore.Timestamp | undefined;
    return v && typeof v.toMillis === "function" ?
      kstDayKey(v) : "";
  }));
  return dates.every((x) => have.has(x)) ? "COMPLETE" : "UNVERIFIED";
}

// ── [POSTING-QUOTA-42] 이 공고가 지금 한도를 차지하는가 ─────────────────────
// getEffectiveActivePostingCountTx 가 세는 것과 같은 술어(status ACTIVE/FULL + 유효).
function srvCountsTowardPostingQuota(
  data: FirebaseFirestore.DocumentData | undefined,
  nowMs: number,
): boolean {
  if (!data) return false;
  return ["ACTIVE", "FULL"].includes(data.status as string) &&
    isEffectiveActiveTOForQuota(data, nowMs);
}

// ── [POSTING-QUOTA-42] 편집 결과 미리보기 — 한도 판정용(최상위 필드만) ────────
// FieldValue.delete() 는 필드 제거로, serverTimestamp 등 다른 sentinel 은 판정과 무관해 그대로 둔다.
function srvPreviewTOUpdate(
  fresh: FirebaseFirestore.DocumentData,
  updates: Record<string, unknown>,
): FirebaseFirestore.DocumentData {
  const out: Record<string, unknown> = {...fresh};
  const del = admin.firestore.FieldValue.delete();
  for (const [k, v] of Object.entries(updates)) {
    if (v instanceof admin.firestore.FieldValue && v.isEqual(del)) delete out[k];
    else out[k] = v;
  }
  return out;
}

// 슬롯 생성은 클라이언트가 반환된 toId로 직접 처리 (flex TO의 복잡한 배치 커밋 유지)
// Input:  { toData: object }  — TOModel.toMap() 결과 (createdAt/statusUpdatedAt 제외)
// Output: { toId: string }
export const callableCreateTO = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {toData} = request.data as {toData: Record<string, unknown>};

    if (!toData || typeof toData !== "object" || Array.isArray(toData)) {
      throw new HttpsError("invalid-argument", "toData가 필요합니다.");
    }

    const businessId = String(toData.businessId ?? "");
    const creatorUID = String(toData.creatorUID ?? "");
    const publishMode = String(toData.publishMode ?? "immediate");
    // [M-1-FIX] publishMode 화이트리스트 — 임의 값으로 isPublished 강제화 우회 차단
    if (!["draft", "scheduled", "immediate", "deferred"].includes(publishMode)) {
      throw new HttpsError("invalid-argument", "publishMode는 draft/scheduled/immediate/deferred 중 하나여야 합니다.");
    }

    if (!businessId) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    // 호출자와 creatorUID 일치 검증 — 타인 명의 TO 생성 차단
    if (callerUid !== creatorUID) {
      throw new HttpsError("permission-denied", "creatorUID 불일치.");
    }

    // [PERF] 관리자 검증 + 사업장 검증 병렬 조회
    // assertBizAdmin과 동일 로직, deactivatedAt 추가 체크
    const [callerSnap, bizAuthSnap] = await Promise.all([
      db.collection("users").doc(callerUid).get(),
      db.collection("businesses").doc(businessId).get(),
    ]);
    const callerData = callerSnap.data();
    // [M-2-FIX · TO-01 · HIGH-AUTH · J01] 공고 생성 = 대상 사업장 관계 + canManageTo — 소유자·adminIds·슈퍼관리자는
    //   관계로, 하위 관리자(다른 사업장 소유자인 BUSINESS_ADMIN 포함)는 두 배정 필드 + 현재 멤버 행 + 플래그.
    //   역할 이름으로 건너뛰지 않는다 · 계정 상태(승인 대기 차단) · 사업장 없음 → not-found.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    // 소속 사업장 교차검증 (슈퍼어드민 예외)
    // [HIGH-04-FIX] managedBusinessIds는 클라이언트가 arrayUnion으로 임의 businessId 추가 가능
    //   → 타 사업장 TO 생성 권한 탈취 위험. businesses 문서의 adminIds/ownerId로 서버 검증 교체.
    // [L57 r7] 이 요청의 업무유형 목록 — 준비 판정·이름 검증·id 결합이 같이 쓴다(지연 1회 · 읽기는 처음 쓰는 곳에서).
    const createWtCatalog = srvWorkTypeCatalog(businessId);
    if (!isSuperAdmin(callerData)) {
      // 비활성화 사업장에서는 신규 공고 생성 불가
      if (bizAuthSnap.data()?.deactivatedAt) {
        throw new HttpsError("failed-precondition", "비활성화된 사업장에서는 공고를 생성할 수 없습니다.");
      }
      // [5D.1A] Business Posting Readiness gate (isApproved / license / workTypes)
      await assertBusinessPostingReady(businessId, bizAuthSnap.data(), {workTypeCatalog: createWtCatalog});
    }

    // [CAPACITY-STAGE3B] immediate ACTIVE: TX atomic capacity check + create (아래 add() 교체)
    // DRAFT/SCHEDULED/deferred 초기 생성: quota 소비 없음 — 기존 add() 경로 유지

    // totalRequired 음수 차단
    const totalRequired = toData.totalRequired as number | undefined;
    if (typeof totalRequired === "number" && totalRequired < 0) {
      throw new HttpsError("invalid-argument", "totalRequired는 0 이상이어야 합니다.");
    }

    // [5D.1A] workDetails 최소 1개 강제 (빈 공고 생성 방지)
    const toWorkDetailsCreate = Array.isArray(toData.workDetails) ? (toData.workDetails as unknown[]) : [];
    if (toWorkDetailsCreate.length < 1) {
      throw new HttpsError("failed-precondition", "공고에 최소 1개의 업무가 필요합니다.");
    }
    // [R2.4.1 §5] 생성 시점부터 composite identity 고유성을 강제한다.
    srvAssertUniqueWorkDetailIds(toWorkDetailsCreate);
    // [AUD-1 A4] 정원 정수 1–999(공고 생성 경로도 같은 helper)
    for (const wd of toWorkDetailsCreate as Record<string, unknown>[]) {
      if (wd && typeof wd === "object" && "requiredCount" in wd) {
        srvAssertValidRequiredCount(wd.requiredCount, String(wd.workType ?? ""));
      }
    }
    // [R6.2] 신규 공고는 지급 일정을 반드시 갖는다 — 나중에 급여를 못 닫는 공고를 만들지 않는다.
    srvAssertPayScheduleValid(toWorkDetailsCreate, {require: true});
    srvAssertWorkDetailTimesStrict(toWorkDetailsCreate); // [J08] 새 입력 엄격 HH:MM

    // [WORKTYPE-SCOPE] submitted workType이 해당 business의 active workType인지 검증
    // assertBusinessPostingReady는 active count >= 1만 확인 — 이름 교차검증은 별도 (SUPER_ADMIN 면제)
    if (!isSuperAdmin(callerData)) {
      const createWorkTypeNames = (toWorkDetailsCreate as Record<string, unknown>[])
        .map((wd) => wd["workType"] as string)
        .filter((n): n is string => typeof n === "string" && n.length > 0);
      await assertWorkTypesInBusiness(businessId, createWorkTypeNames, createWtCatalog);
    }
    // [WORKTYPE-IDENTITY] 근무마다 업무유형 문서 id 를 남긴다(안내는 이 id 로 최신본을 읽는다).
    await srvBindWorkTypeIds(businessId, toWorkDetailsCreate as Record<string, unknown>[], [], isSuperAdmin(callerData), createWtCatalog);

    // TO 문서 생성 — serverTimestamp 강제, 클라이언트 전달 timestamp 필드 사용
    const serverTime = admin.firestore.FieldValue.serverTimestamp();
    const finalData: Record<string, unknown> = {
      ...toData,
      createdAt: serverTime,         // 클라이언트 전달값 오버라이드
      statusUpdatedAt: serverTime,   // 클라이언트 전달값 오버라이드
    };
    // 클라이언트가 Timestamp → millisecondsSinceEpoch로 변환하여 전달한 날짜 필드를 복원
    // [R6.5] 숫자면 바꾸고 아니면 통과가 아니라, 틀린 타입은 거절한다.
    for (const field of ["rangeStart", "rangeEnd", "applicationDeadline", "publishAt", "workStartAvailableFrom", "workStartAvailableUntil"]) {
      if (!(field in finalData)) continue;
      const norm = srvNormalizeTimestampField(finalData[field], field);
      if (norm === undefined) delete finalData[field];
      else finalData[field] = norm;
    }
    // [HIGH-1 수정 2026-07-17] rangeStart < rangeEnd 역전 검증
    //   역전된 날짜가 계약서·임금 계산 전체로 전파됨 (workEndDate = rangeEnd)
    // [SYSTEM-INTEGRATION-POSTING-1] 같은 날은 역전이 아니다.
    //   FLEX는 rangeStart=min(선택날짜), rangeEnd=max(선택날짜)로 보낸다.
    //   날짜를 하나만 고르면 두 값이 같아지는데, 그것이 가장 흔한 하루짜리
    //   단기 공고다. >= 로 막으면 그 공고를 아예 등록할 수 없다.
    const rsTs = finalData.rangeStart as admin.firestore.Timestamp | undefined;
    const reTs = finalData.rangeEnd as admin.firestore.Timestamp | undefined;
    if (rsTs && reTs && rsTs.toMillis() > reTs.toMillis()) {
      throw new HttpsError("invalid-argument", "rangeEnd는 rangeStart보다 이후여야 합니다.");
    }
    // workDetails 내부 날짜 필드도 복원
    if (Array.isArray(finalData.workDetails)) {
      finalData.workDetails =
        srvNormalizeWorkDetailTimestamps(finalData.workDetails);
    }
    // creatorUID 재확인 (callerUid 기준으로 고정)
    finalData.creatorUID = callerUid;
    // [S5-FIX] 서버 전용 집계 카운터 — 클라이언트 주입 값 무시하고 0으로 강제
    finalData.totalConfirmed = 0;
    finalData.totalPending = 0;
    // [AUD-1 A3] 생성도 서버 소유 필드는 클라이언트 값을 쓰지 않는다(지운다) · 점/슬래시 키는 거절.
    //   postingCapacityScopeKey 는 활성 생성 거래가 다시 정하고, 미공개·예약 생성은 공개 때 정한다(클라 값이 한도 집계를 흔들지 않게).
    for (const k of Object.keys(finalData)) {
      if (k.includes(".") || k.includes("/")) {
        throw new HttpsError("invalid-argument", `허용되지 않는 항목 이름입니다: ${k.slice(0, 60)}`,
          {code: "TO_FIELD_NOT_ALLOWED", field: k.slice(0, 60)});
      }
    }
    for (const k of ["postingCapacityScopeKey", "workTypeConfirmedCounts", "workTypePendingCounts", "isDeleted", "deletedAt",
      "closedAt", "closedBy", "closedReason", "reopenedAt", "reopenedBy", "postingExpiryDate", "statsUpdatedAt",
      // [SRVFIX1] 공개 시각은 서버 소유(공개 경로가 적는다) — 클라 값이 'N분 전' 표시 근거가 되지 않게.
      "publishedAt",
      // [IMG1] 공고 카드 사진 스냅샷은 서버 소유 — 아래 거래에서 사업장 상태 문서로만 채운다(복제·구 앱 주입 0).
      ...TO_IMAGE_FIELDS]) {
      delete finalData[k];
    }
    // [server_297 §12-5] 사업장명은 서버 소유(사업장 문서 name) — 예전: 클라 값을 그대로 저장해 공고·알림에 다른 사업장명이 실렸다.
    //   사업장 문서에 이름이 없으면 저장하지 않는다(클라 값 0).
    {
      const bn = bizAuthSnap.get("name");
      if (typeof bn === "string" && bn.length > 0) finalData.businessName = bn;
      else delete finalData.businessName;
    }
    // [R7-P4.4D §10] 슬롯 날짜 목록도 슬롯 컬렉션에서 파생되는 값이다.
    //   클라이언트가 실어 보내면 `slotDatesLookComplete`(totalSlots <= 길이)가
    //   흔들려 지원자 목록의 노출 판정이 바뀐다. 씨앗을 서버가 지운다 —
    //   값을 채우는 주체는 슬롯을 만드는 callableCreateFlexSlots 하나다.
    delete finalData.dates;
    // [SYSTEM-INTEGRATION-R1/R1.1] FLEX의 슬롯 파생 집계는 서버 전용이다.
    //
    //   클라이언트가 두 값을 모두 계산해 보낸다 (to_firestore.dart):
    //     totalSlots:    dates.length
    //     totalRequired: perSlotRequired * dates.length
    //   그 값이 여기 저장된 뒤 callableCreateFlexSlots가 **같은 양을 다시**
    //   increment 한다 → 정확히 2배.
    //
    //   DEV 실측이 공식과 일치한다:
    //     CW31vrJx  totalSlots 12 (슬롯 6)   9Ewc7PK5  10 (5)   UXEL6mLl  8 (4)
    //     필요 3명 × 2일 공고의 totalRequired 12 (Σslot 6)
    //   각 공고의 슬롯 createdAt이 모두 동일해 createFlexSlots는 1회만
    //   실행됐다 — 재실행이 아니라 이중 전송이 원인이다.
    //
    //   totalRequired는 syncTOStats의 FULL 판정 기준이므로
    //   (totalRequired > 0 && confirmedCnt >= totalRequired), 부풀려진 값은
    //   자리를 다 채워도 FULL이 되지 않게 만든다.
    //
    //   FLEX에서 이 둘의 canonical source는 slots 컬렉션이다. 슬롯을 만들 때
    //   증가하고 고칠 때 delta로 조정되므로 생성 시점의 씨앗은 0이어야 한다.
    //   CONTRACT는 슬롯이 없고 workDetails 합이 곧 필요 인원이므로 유지한다.
    if (finalData.type === "flex") {
      finalData.totalRequired = 0;
      finalData.totalSlots = 0;
    }
    // [STALE-EDIT] 낙관적 동시성 버전 토큰 초기화
    finalData.editRevision = 0;
    // [H-2-FIX] 보안 민감 필드 서버 강제 덮어쓰기 — toData spread로 status/isPublished 주입 차단
    switch (publishMode) {
      case "draft":
        finalData.status = "DRAFT";
        finalData.isPublished = false;
        break;
      case "scheduled":
        // [LOW-PUB-02] publishAt 미설정 시 SCHEDULED 영구 잠김 방지
        if (!finalData.publishAt) {
          throw new HttpsError("invalid-argument", "scheduled 모드에서는 publishAt이 필요합니다.");
        }
        finalData.status = "SCHEDULED";
        finalData.isPublished = false;
        break;
      case "deferred":
        // flex 즉시공개 TO — 슬롯 생성 완료 전까지 비공개로 생성 (노출 창 최소화)
        // 슬롯 생성 완료 후 클라이언트가 callablePublishTO를 호출하여 ACTIVE 전환
        // [CAPACITY-STAGE3A] 직접 rules 전환 제거 — callablePublishTO TX atomic 보장
        // publishAt 없어도 됨 — 스케줄 공개가 아니라 슬롯 생성 완료 시점 공개
        finalData.status = "SCHEDULED";
        finalData.isPublished = false;
        break;
      default: // "immediate"
        // [CAPACITY-STAGE3B] postingCapacityScopeKey는 TX resolver에서 확정 — 아래 TX 참조
        finalData.status = "ACTIVE";
        finalData.isPublished = true;
        break;
    }
    finalData.isManualClosed = false;
    delete finalData.closedAt;
    delete finalData.closedBy;

    // 장기 TO 게시 만료일 서버 계산 (draft 제외 — 게시 시점 미확정)
    if (finalData.type === "contract" && typeof finalData.postingDurationDays === "number") {
      if (publishMode !== "draft") {
        const baseMs = finalData.publishAt
          ? (finalData.publishAt as admin.firestore.Timestamp).toMillis()
          : Date.now(); // immediate: createdAt ≈ 현재 서버시각
        finalData.postingExpiryDate = admin.firestore.Timestamp.fromMillis(
          baseMs + (finalData.postingDurationDays as number) * 24 * 60 * 60 * 1000
        );
      }
    }

    // [CAPACITY-STAGE3B] immediate ACTIVE: TX atomic capacity check + create
    // DRAFT/SCHEDULED/deferred: 개수 제한 없음 (비공개 상태) — 기존 add() 경로 유지
    if (publishMode === "immediate") {
      const newToRef = db.collection("tos").doc();
      await db.runTransaction(async (tx) => {
        // [ARCHIVE-WRITER-FENCE] 종료 판정은 트랜잭션 밖(SUPER_ADMIN 은 면제)뿐이었다 — 사전 확인 뒤
        //   운영 종료가 커밋되면 종료 사업장에 ACTIVE 공고가 생겼다. 역할과 무관하게 여기서 본다.
        await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_NEW_POSTING_MESSAGE);
        // [POSTING-QUOTA-42] 권한도 같은 트랜잭션에서 — 사전 검사 뒤 회수·역할 우회를 막는다.
        await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"});
        const nowMsCreate = Date.now();
        const {scopeKey, activePostingCapacity} =
          await resolvePostingCapacityContextTx(tx, businessId);
        const effectiveCount = await getEffectiveActivePostingCountTx(tx, scopeKey, nowMsCreate);
        if (effectiveCount >= activePostingCapacity) {
          throw new HttpsError("resource-exhausted", `MAX_ACTIVE_TO_LIMIT:${activePostingCapacity}`);
        }
        // postingCapacityScopeKey: TX resolver 확정값으로 덮어씀 (owner-scope 보장)
        // [IMG1] 사업장 대표사진 썸네일 상태를 같은 거래에서 읽는다(사진 교체 반영과 경합해도 옛 버전으로 남지 않음).
        const imgState = await tx.get(db.collection(BIZ_IMAGE_STATE_COL).doc(businessId));
        // [SRVFIX1] 생성 즉시 공개 = 공개 시각 기록(callablePublishTO · 예약 공개 스케줄러와 같은 필드).
        tx.set(newToRef, {...finalData, postingCapacityScopeKey: scopeKey,
          publishedAt: admin.firestore.FieldValue.serverTimestamp(), ...bizImageCreateFields(imgState.data())});
      });
      return {toId: newToRef.id};
    }
    // DRAFT / SCHEDULED / deferred: 개수 제한 미적용, scopeKey 불필요
    // [ARCHIVE-WRITER-FENCE] add() 는 사업장을 읽지 않았다 — 같은 사업장 문서를 읽는 트랜잭션으로 쓴다.
    const toRef = db.collection("tos").doc();
    await db.runTransaction(async (tx) => {
      await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_NEW_POSTING_MESSAGE);
      await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"}); // [POSTING-QUOTA-42]
      const imgState = await tx.get(db.collection(BIZ_IMAGE_STATE_COL).doc(businessId)); // [IMG1]
      tx.set(toRef, {...finalData, ...bizImageCreateFields(imgState.data())});
    });
    return {toId: toRef.id};
  }
);

/**
 * 거래 안 작업 접수 — **읽기 구간에서** 부른 `tx.get(jobRef)` 결과를 받아 쓰기 구간에서 쓴다.
 *   없으면 create · `failed` 면 pending 으로 재접수(재공개 등이 재구동 경로) · 그 밖(pending/running/done)은 그대로.
 * @return {boolean} 이번 거래에서 접수(또는 재접수)했는가
 */
function srvEnqueueNotificationJobInTx(
  tx: FirebaseFirestore.Transaction, jobRef: FirebaseFirestore.DocumentReference,
  existing: FirebaseFirestore.DocumentSnapshot, kind: string, fields: Record<string, unknown>
): boolean {
  if (!existing.exists) {
    tx.create(jobRef, srvNotificationJobDoc(kind, fields));
    return true;
  }
  if (existing.data()?.status === "failed") {
    tx.update(jobRef, {status: "pending", attempts: 0, leaseUntil: null, lastError: null,
      requeuedAt: admin.firestore.FieldValue.serverTimestamp()});
    return true;
  }
  return false;
}

// ── callablePublishTO ─────────────────────────────────────
// draft/scheduled TO를 즉시공개로 전환 — maxActiveTOs 서버 강제
// 이전 이유:
//   - 클라이언트 assertActiveTOLimit() 우회 시 TO 개수 제한 무력화
//   - updateTO() 직접 호출로 isPublished:true 주입 가능 (REST API)
// Input:  { toId: string }
// Output: { success: true, alreadyPublished?: true }
export const callablePublishTO = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {toId} = request.data as {toId?: string};
    if (!toId || typeof toId !== "string" || toId.trim() === "") {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }

    const toRef = db.collection("tos").doc(toId);
    const toSnap = await toRef.get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;
    // [M-2 FIX] 소프트 삭제된 TO는 재공개 불가 — callableDeleteTO가 status를 유지하므로
    // PUBLISHABLE_STATUSES(DRAFT/SCHEDULED) 검사만으로는 차단 불가 (isDeleted:true + status:DRAFT 조합)
    // 스테일 클라이언트 재시도 또는 캐시 오작동으로 삭제 TO에 신규 지원서 유입 방지
    if (toData.isDeleted === true) throw new HttpsError("not-found", "삭제된 공고입니다.");
    const businessId = toData.businessId as string | undefined;
    if (!businessId) throw new HttpsError("invalid-argument", "공고에 businessId가 없습니다.");

    // 권한 검증 (사업장 관리자 또는 SUPER_ADMIN) — callerData 재사용으로 users 중복 read 제거
    // [PERM-TO-01 · J01] 대상 사업장 관계 + canManageTo(역할 이름으로 건너뛰지 않는다).
    const { callerData: authCallerData, bizData: authBizDataPub } =
      await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    // [5D.1A] Business Posting Readiness 재검증 (publish 시점 — draft 생성 후 사업장 상태 변경 가능)
    // SUPER_ADMIN은 면제
    if (!isSuperAdmin(authCallerData)) {
      // [D4] 초안 공개는 이미 만든 공고다.
      await assertBusinessPostingReady(businessId, authBizDataPub, {existingPosting: true});
    }

    // 이미 공개된 경우 멱등 응답 (빠른 early-return)
    if (toData.isPublished === true) {
      return {success: true, alreadyPublished: true};
    }

    // [MEDIUM-4-FIX] status 화이트리스트 — CLOSED/EXPIRED TO의 ACTIVE 전환 차단
    const PUBLISHABLE_STATUSES = ["DRAFT", "SCHEDULED"];
    const toStatusNow = toData.status as string | undefined;
    if (toStatusNow && !PUBLISHABLE_STATUSES.includes(toStatusNow)) {
      throw new HttpsError("failed-precondition", `공개 전환 불가 상태입니다: ${toStatusNow}`);
    }

    // [CAPACITY-STAGE3B] TX 내 owner scope-total 검증 — pre-TX actor-based limit 제거
    // [HIGH-TO-PUB-FIX] 쿼터 확인 + update를 트랜잭션으로 묶어 동시 공개 TOCTOU 차단
    let alreadyPublished = false;
    await db.runTransaction(async (tx) => {
      const freshTo = await tx.get(toRef);
      if (!freshTo.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
      // [INVITE-DELETE-GUARD] 위 사전 검사와 이 트랜잭션 사이에 soft delete 가
      //   commit 될 수 있다 — 쓰기 직전에 다시 본다.
      if (freshTo.data()!.isDeleted === true) {
        throw new HttpsError("not-found", "삭제된 공고입니다.");
      }
      if (freshTo.data()!.isPublished === true) { alreadyPublished = true; return; }
      // [N5R · 판정303r E1] 공개 이력이 있는 장기 공고의 보존 만료가 이미 지났으면 다시 공개하지 않는다(쓰기 0 · 새 기간 자동 부여 0).
      {
        const e1 = freshTo.data()!;
        const e1Exp = e1.postingExpiryDate as admin.firestore.Timestamp | undefined;
        if (e1.type === "contract" && e1.unpublishedAt != null && e1Exp && typeof e1Exp.toMillis === "function" &&
            e1Exp.toMillis() <= Date.now()) {
          throw new HttpsError("failed-precondition",
            "게시 기간이 끝난 공고라 다시 공개할 수 없어요. 다시 모집하려면 새로 모집해 주세요.",
            {code: "POSTING_PERIOD_ENDED"});
        }
      }
      // [ARCHIVE-WRITER-FENCE] 공개 판정(readiness)은 트랜잭션 밖이었다 — 같은 사업장 문서를 여기서 읽는다.
      await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_NEW_POSTING_MESSAGE);
      await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"}); // [POSTING-QUOTA-42]
      // [CREATE-ROLLBACK] 슬롯 생성이 끝나지 않은 슬롯 공고는 공개하지 않는다(예약 공개와 같은 판정).
      const slotVerdict = await srvFlexSlotCompleteness(freshTo.ref, freshTo.data()!, tx);
      if (slotVerdict !== "COMPLETE") {
        throw new HttpsError("failed-precondition",
          slotVerdict === "INCOMPLETE" ?
            "근무 날짜 등록이 끝나지 않은 공고라 공개할 수 없습니다. 공고를 삭제한 뒤 다시 등록해 주세요." :
            "근무 날짜가 모두 등록됐는지 확인할 수 없어 공개하지 않았습니다. 날짜를 확인하거나 공고를 다시 등록해 주세요.");
      }

      // [MW-52] 공개는 모집을 여는 쓰기 — 열린 슬롯의 날짜(KST 연도)·업무 임금으로 본다. 슬롯·설정을 이 트랜잭션에서 읽는다.
      //   [SERVER-MERGE-1] DEV .75 PUB(d5978832) 호출 자리.
      if (freshTo.data()!.type !== "contract") {
        const [mwCfgSnap, mwSlotSnap] = await Promise.all([
          tx.get(db.collection("settings").doc("wage_config")), tx.get(toRef.collection("slots"))]);
        srvThrowMinWage52(srvMinWageSlotViolations52(mwCfgSnap.data() ?? {}, srvSlotEntries52(mwSlotSnap.docs, false)),
          " 업무 임금을 고친 뒤 다시 공개해 주세요.");
      }

      // [CAPACITY-STAGE3B] owner scope-total TX capacity check
      const nowMsPub = Date.now();
      const {scopeKey: pubScopeKey, activePostingCapacity: pubCapacity} =
        await resolvePostingCapacityContextTx(tx, businessId);
      const effectivePubCount = await getEffectiveActivePostingCountTx(tx, pubScopeKey, nowMsPub);
      if (effectivePubCount >= pubCapacity) {
        throw new HttpsError("resource-exhausted", `MAX_ACTIVE_TO_LIMIT:${pubCapacity}`);
      }

      // [L56] toMatch 알림 작업 — 읽기 구간(쓰기 전)에서 작업 문서를 읽고, 공개와 같은 거래에 접수한다.
      //   사업장 도시·이름은 공개 판정에서 읽은 값(예전 커밋 뒤 dispatch 와 같은 입력).
      const pubBizCity = authBizDataPub?.city as string | undefined;
      const pubBizName = authBizDataPub?.name as string | undefined;
      const toMatchJobRef = (pubBizCity && pubBizName) ?
        db.collection(NOTIF_JOB_COL).doc(`toMatch__${toId}`) : null;
      const toMatchJobSnap = toMatchJobRef ? await tx.get(toMatchJobRef) : null;
      // [IMG1] 공개 때 사업장 대표사진 상태를 다시 맞춘다(반영 누락·옛 문서 치유 · 상태 없으면 건드리지 않음).
      const pubImgFields = bizImageUpdateFields(
        (await tx.get(db.collection(BIZ_IMAGE_STATE_COL).doc(businessId))).data(), admin.firestore.FieldValue.delete());

      const publishUpdates: Record<string, unknown> = {
        ...(pubImgFields ?? {}),
        isPublished: true,
        publishMode: "immediate",
        status: "ACTIVE",
        statusUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
        // [LOW-PUB-01 수정 2026-07-15] 예약 공개(scheduled) → 즉시 공개 전환 시 publishAt 잔류 방지
        publishAt: admin.firestore.FieldValue.delete(),
        // [CAPACITY-STAGE3B] TX resolver 확정 scopeKey (owner-scope 보장)
        postingCapacityScopeKey: pubScopeKey,
        // [SRVFIX1 · defect1 §5b] 공개 시각 — 예약 공개 스케줄러(processScheduledPublish)와 같은 필드.
        //   앱 TOModel.postedAt()('N분 전' 표시)의 첫 근거. 매 공개마다 갱신한다(숨김 → 재공개면 다시 공개된 시각 ·
        //   스케줄러도 예약 재공개 때 그 시각으로 덮는다). 게시 기간(postingExpiryDate)은 이 필드와 무관 — D296-PUB-01 그대로.
        publishedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      // 장기 TO: draft 공개 시 게시 만료일 계산 (발행 시점 = now)
      //   [N5S · D296-PUB-01] 비공개로 바꿨다가 다시 공개(unpublishedAt 있음)하면 기존 게시 만료를 유지한다 — 숨김/재공개로 게시 무제한 연장 0.
      //   최초 공개(이력 없음)·만료일 없는 옛 문서는 예전처럼 지금 + 기간.
      if (toData.type === "contract" && typeof toData.postingDurationDays === "number") {
        const pubFresh = freshTo.data()!;
        const keptExpiry = pubFresh.unpublishedAt != null ?
          (pubFresh.postingExpiryDate as admin.firestore.Timestamp | undefined) : undefined;
        if (!(keptExpiry && typeof keptExpiry.toMillis === "function")) {
          publishUpdates.postingExpiryDate = admin.firestore.Timestamp.fromMillis(
            Date.now() + (toData.postingDurationDays as number) * 24 * 60 * 60 * 1000
          );
        }
      }
      tx.update(toRef, publishUpdates);
      if (toMatchJobRef && toMatchJobSnap) {
        srvEnqueueNotificationJobInTx(tx, toMatchJobRef, toMatchJobSnap, "toMatch",
          {toId, businessId, businessCity: pubBizCity, businessName: pubBizName});
      }
    });

    if (alreadyPublished) return {success: true, alreadyPublished: true};
    console.log(`✅ [publishTO] TO ${toId} 공개 전환 완료 (businessId: ${businessId})`);

    // [L56 · 판정291 B5] toMatch 알림은 공개 거래가 접수한 작업(notification_jobs/toMatch__{toId})을
    //   onNotificationJobCreated(재시도 선언)·notificationJobSweeper 가 실행한다. 응답은 fan-out 을 기다리지 않는다.
    //   응답 성공 = 공개 커밋 + 작업 접수(푸시 전달 완료가 아님).

    return {success: true};
  }
);

/**
 * [P4.4C.1] 공고를 **새로 낼 수 있는** 상태인가 — Firestore 축만.
 *
 * 계약 능력([evaluateContractCapability])에 **활성 업무**를 더한 것이다.
 * 새 공고는 고를 업무가 있어야 만들어지지만, 이미 만들어진 공고의 계약은
 * 그렇지 않다(위 함수 주석 참조). 두 질문을 한 함수로 합치지 않는다.
 *
 * 사업자등록증은 여기 없다 — Storage 객체 존재까지 보므로 Firestore
 * read-set 에 넣을 수 없다. 호출자가 transaction 밖에서 본다.
 *
 * @param {string} bizId 대상 사업장 id
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서 데이터
 * @param {PostingReadinessReader} reader db 또는 transaction 기반 reader
 * @return {Promise<string | null>} 막힌 이유 코드, 통과면 null
 */
async function evaluatePostingReadinessFirestore(
  bizId: string,
  bizData: FirebaseFirestore.DocumentData | undefined,
  reader: PostingReadinessReader,
  opts: {existingPosting?: boolean; workTypeCatalog?: SrvWorkTypeCatalog} = {},
): Promise<string | null> {
  if (!bizData?.isApproved) return "BUSINESS_NOT_APPROVED";

  // [WORKTYPE-IDENTITY · D4] 활성 업무유형은 **새 공고를 만들 때** 고를 업무가 있느냐는 질문이다.
  //   이미 만들어 둔 공고(예약·초안 공개, 재개)는 자기 근무(workDetails)를 들고 있다 — 업무유형을
  //   비활성화해도 그 공고를 자동으로 막거나 바꾸지 않는다. 다른 공개 조건(승인·계약 준비·근태 기준·
  //   사업자등록증)은 그대로 본다.
  if (opts.existingPosting !== true) {
    // [L57 r7] 같은 요청의 업무유형 목록을 받으면 그것으로 본다(활성 = isActive === true · 쿼리 `== true` 와 같은 뜻).
    //   거래 reader 경로는 목록을 넘기지 않는다 — 거래 read-set 그대로.
    if (opts.workTypeCatalog) {
      const wtAll = await opts.workTypeCatalog();
      if (![...wtAll.values()].some((d) => d["isActive"] === true)) return "NO_ACTIVE_WORK_TYPE";
    } else {
      const wtSnap = await reader.getQuery(
        db.collection("businesses").doc(bizId)
          .collection("workTypes")
          .where("isActive", "==", true)
          .limit(1)
      );
      if (wtSnap.empty) return "NO_ACTIVE_WORK_TYPE";
    }
  }

  const contractReason =
    await evaluateContractCapability(bizId, bizData, reader);
  if (contractReason) return contractReason;

  // [R7-PAYROLL-POLICY.4] 공고는 **근태·급여 기준이 확인된 뒤** 낸다.
  //   이 기준은 지원자의 인정 근로시간과 금액을 결정한다. 사업장이 자기
  //   기준으로 확인하지 않은 값으로 모집을 시작하면, 그 정책의 책임이
  //   누구에게도 귀속되지 않은 상태로 약속이 만들어진다.
  //   **기존 공고와 기존 약속은 건드리지 않는다** — 새로 내는 것만 막는다.
  return srvAttendancePolicyBlock(bizData);
}

async function assertBusinessPostingReady(
  bizId: string,
  bizData: FirebaseFirestore.DocumentData | undefined,
  opts: {existingPosting?: boolean; workTypeCatalog?: SrvWorkTypeCatalog} = {},
): Promise<void> {
  // E. 사업자등록증 — [LICENSE-GATE] Storage provenance 검증.
  //   [P4.4C.1] 이 축만 여기 남는다. Storage 객체 존재까지 보는 판정이라
  //   Firestore transaction read-set 에 넣을 수 없다 — scheduler 도
  //   transaction **밖에서** 이 축을 본다. 나머지 네 축은 아래 evaluator 가
  //   보고, 그쪽은 transaction 안에서도 쓸 수 있다.
  const validLicense = await hasValidBusinessLicense(bizId, bizData);
  if (!validLicense) {
    throw new HttpsError(
      "failed-precondition",
      "POSTING_NOT_READY:BUSINESS_LICENSE_NOT_READY " +
        "사업자등록증을 먼저 등록해 주세요."
    );
  }

  // D/F/G/H — 승인 · 활성 업무 · 계약서 템플릿 · 고용주 날인.
  //   판정 코드는 한 벌이다. 예전에는 scheduler 가 자기 버전을 따로 갖고
  //   있었고 그 버전에는 템플릿·날인이 빠져 있었다(등록증도 약한 판정).
  const reason = await evaluatePostingReadinessFirestore(
    bizId, bizData, dbReadinessReader, opts
  );
  if (reason) {
    throw new HttpsError(
      "failed-precondition",
      "POSTING_NOT_READY:" + reason + " " + postingNotReadyMessage(reason)
    );
  }
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  SrvFlexSlotCompleteness,
  srvFlexSlotCompleteness,
  evaluatePostingReadinessFirestore,
  srvCountsTowardPostingQuota,
  srvPreviewTOUpdate,
  assertBusinessPostingReady,
};
