// posting/flex_slots.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {
  srvAssertToAuthority,
  authorizeBusinessInTx,
  isSuperAdmin,
  requireAuth,
  authorizeBusiness,
} from "../common/guard";
import {srvAssertBizOpenInTx} from "../common/business";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {srvAssertPayScheduleValid} from "../common/payroll";
import {srvIsRealCalendarDate, kstDayKey, parseStrictHhmmInput} from "../common/kst";
import {
  ARCHIVE_REOPEN_MESSAGE,
  _dispatchToMatchNotifications,
  assertNoPostingRelations,
  assertWorkTypesInBusiness,
  generateWdId,
  srvAssertUniqueWorkDetailIds,
  srvAssertWorkDetailTimesStrict,
  srvAssertValidRequiredCount,
  srvBindWorkTypeIds,
  srvNormalizeWorkDetailTimestamps,
  srvWorkTypeCatalog,
} from "./shared";
import type {_ToMatchSlot} from "./shared";

// ── [FLEX-INITIAL-ONLY] 최초 생성 전용 관문 ───────────────────────────────
//   8월 30일 제품 결정: 기존 공고에 날짜를 추가하는 기능은 쓰지 않는다(앱 호출자 0 — 1.0.1+5 이후
//   배포본 전부, 최초 생성 함수 한 곳에서만 부른다). 그런데 서버는 공고 상태를 보지 않아, 인증된
//   관리자가 직접 부르면 공개 중·완성된 공고에도 날짜가 붙었다. 이 callable 은 이제 두 경우만 받는다.
//     ① 최초 등록: 미공개 SCHEDULED/DRAFT · totalSlots 0 · 진행 표식 없음 · 슬롯 문서 0
//     ② 같은 요청의 이어 쓰기: 진행 표식 IN_PROGRESS + 같은 요청 지문(아래)
//   완료(COMPLETE) 뒤 **같은 지문**이면 원장을 바꾸지 않고 완료 결과를 돌려준다(응답 유실 복구).
//   그 밖(완료 후 다른 내용·공개·종료·삭제·표식 없는 레거시의 기존 슬롯)은 FLEX_NOT_INITIAL 로 거절하고,
//   래퍼는 이 거절을 롤백하지 않는다.
//   지문 = 날짜 집합(정렬) + 업무 내용 + 마감·공개 설정 + 제목의 sha256. 슬롯 문서가 있다는 사실만으로
//   같은 요청으로 보지 않는다 — 같은 날짜에 업무·인원이 다르면 지문이 다르다.
const FLEX_NOT_INITIAL_CODE = "FLEX_NOT_INITIAL";

/** 키를 정렬해 직렬화(객체 키 순서와 무관한 지문). */
function srvStableStringify(v: unknown): string {
  if (v === null || typeof v !== "object") return JSON.stringify(v ?? null);
  if (Array.isArray(v)) return `[${v.map(srvStableStringify).join(",")}]`;
  const o = v as Record<string, unknown>;
  return `{${Object.keys(o).filter((k) => o[k] !== undefined).sort()
    .map((k) => `${JSON.stringify(k)}:${srvStableStringify(o[k])}`).join(",")}}`;
}

/**
 * [FLEX-INITIAL-ONLY] 이 묶음 트랜잭션에서 공고가 받아도 되는 상태인가 — 쓰기 전에 부른다.
 *
 * @param {FirebaseFirestore.Transaction} tx 묶음 트랜잭션
 * @param {FirebaseFirestore.DocumentReference} toRef 공고
 * @param {string} fp 이 요청의 지문
 * @param {boolean} isFirst 첫 묶음인가
 * @return {Promise<"WRITE" | "ALREADY_COMPLETE">} 쓸지, 이미 같은 요청이 끝났는지
 */
async function srvFlexInitialGateInTx(
  tx: FirebaseFirestore.Transaction, toRef: FirebaseFirestore.DocumentReference, fp: string, isFirst: boolean
): Promise<"WRITE" | "ALREADY_COMPLETE"> {
  const no = (why: string): never => {
    throw new HttpsError("failed-precondition",
      "이 공고에는 날짜를 추가할 수 없습니다. 날짜는 공고를 처음 등록할 때만 정할 수 있습니다.",
      {code: FLEX_NOT_INITIAL_CODE, why});
  };
  const snap = await tx.get(toRef);
  if (!snap.exists) no("TO_MISSING");
  const d = snap.data()!;
  const w = d["slotWrite"] as {state?: unknown; requestFp?: unknown} | undefined;
  if (w?.state === "COMPLETE") {
    if (isFirst && w.requestFp === fp) return "ALREADY_COMPLETE";
    no("COMPLETE_OTHER_REQUEST");
  }
  if (d["isDeleted"] === true) no("DELETED");
  if (d["isPublished"] === true) no("PUBLISHED");
  if (!["SCHEDULED", "DRAFT"].includes(d["status"] as string)) no("STATUS_" + String(d["status"]));
  if (w?.state === "IN_PROGRESS") {
    if (w.requestFp !== fp) no("IN_PROGRESS_OTHER_REQUEST");
    return "WRITE";
  }
  if (!isFirst) no("MARKER_LOST");
  if (typeof d["totalSlots"] === "number" ? d["totalSlots"] !== 0 : true) no("NOT_FRESH_TOTAL");
  const any = await tx.get(toRef.collection("slots").limit(1));
  if (!any.empty) no("LEGACY_SLOTS_EXIST");
  return "WRITE";
}

// ── callableCreateFlexSlots ───────────────────────────────
// flex TO 슬롯 생성 + applicationDeadline 서버 계산 (KST 기준, 기기 타임존 무관)
// [TZ-FIX] startTime("09:00")은 항상 KST — 클라이언트 DateTime(y,m,d,h,m)은 기기 로컬로 해석되어
// UTC 에뮬레이터에서 생성하면 마감시간이 +9h 오차 발생. 서버에서 KST→UTC 명시 변환으로 해결.
// Input:  { toId, businessId, dates: ["YYYY-MM-DD",...], workDetails,
//           deadlineType, hoursBeforeStart, fixedDeadlineMs?,
//           publishMode?, publishDaysBefore?, publishTime?, slotTitle? }
// Output: { slotCount: number }
//
// [INVITE-DELETE-GUARD] 슬롯 생성이 실패하면 **서버가** 방금 만든 공고를 롤백한다.
//   이전에는 앱이 부분 슬롯과 공고를 직접 지웠다(rules 직접 삭제). rules 는 과거
//   관계(거절·철회·만료 지원서)의 부재를 증명할 수 없어 그 권한을 닫았다 — 그래서
//   구 앱의 직접 삭제는 거부되고, 새 앱은 callableDeleteTO 를 부른다. 이 래퍼가
//   두 앱 모두에게 같은 결과(관계 0 확인 후 soft delete)를 준다. 원래 오류를 그대로
//   다시 던진다(롤백 실패가 원인을 가리지 않는다).
export const callableCreateFlexSlots = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    try {
      return await srvCreateFlexSlotsBody(request);
    } catch (e) {
      // [FLEX-INITIAL-ONLY] 최초 생성이 아니라서 거절한 요청은 "생성 실패"가 아니다 — 그 공고는 이미
      //   완성됐거나(예약·임시저장 포함) 공개·종료·삭제됐다. 롤백(soft delete)으로 보내면 완성된 미공개
      //   예약 공고가 지워진다.
      if (e instanceof HttpsError && (e.details as {code?: unknown} | undefined)?.code === FLEX_NOT_INITIAL_CODE) throw e;
      await srvRollbackFailedFlexCreate(request).catch((re) =>
        console.error("[createFlexSlots] 서버 롤백 실패 — 원래 오류를 그대로 던진다:", re));
      throw e;
    }
  }
);

/**
 * [INVITE-DELETE-GUARD] 슬롯 생성 실패 뒤 **방금 만든** 공고만 soft delete 한다.
 *
 *   모두 맞을 때만: 호출자가 그 사업장의 공고 관리자(owner/admin, 또는 canManageTo
 *   SubAdmin)이고 공고 작성자, 공고가 미공개 SCHEDULED/DRAFT · 대기·확정 합계 0 ·
 *   생성 15분 안 · 삭제 전, 그리고 **서버가 지원서 관계를 상태 무관하게 0건으로
 *   확인**(assertNoPostingRelations — callableDeleteTO 와 같은 가드). 하나라도
 *   아니면 아무것도 하지 않는다. 쓰기는 callableDeleteTO 의 soft delete 와 같다.
 *
 * @param {CallableRequest} request 원래 요청
 * @return {Promise<boolean>} 롤백했으면 true
 */
async function srvRollbackFailedFlexCreate(request: CallableRequest): Promise<boolean> {
  // srv-common-ok: 생성 실패 뒤 롤백 판단 — 인증이 없으면 거절이 아니라 false(아무것도 안 함)
  const uid = request.auth?.uid;
  const {toId, businessId} = (request.data ?? {}) as {toId?: string; businessId?: string};
  if (!uid || typeof toId !== "string" || !toId || typeof businessId !== "string" || !businessId) {
    return false;
  }
  const toRef = db.collection("tos").doc(toId);
  const toSnap = await toRef.get();
  if (!toSnap.exists) return false;
  const d = toSnap.data()!;
  if (d["businessId"] !== businessId || d["creatorUID"] !== uid) return false;
  if (d["isDeleted"] === true || d["isPublished"] === true) return false;
  if (!["SCHEDULED", "DRAFT"].includes(d["status"] as string)) return false;
  if (((d["totalPending"] as number | undefined) ?? 0) !== 0 ||
      ((d["totalConfirmed"] as number | undefined) ?? 0) !== 0) return false;
  const createdAt = d["createdAt"] as admin.firestore.Timestamp | undefined;
  if (!createdAt || typeof createdAt.toMillis !== "function" ||
      Date.now() - createdAt.toMillis() > 15 * 60 * 1000) return false;
  try {
    await srvAssertToAuthority(uid, businessId);
  } catch (_) {
    return false;
  }
  // 관계 조회 실패는 blocked(RELATION_CHECK_FAILED)로 돌아온다 — "관계 없음"으로 보지 않는다.
  const rel = await assertNoPostingRelations(toId, businessId);
  if (rel.blocked) return false;
  // 확인과 쓰기 사이에 공개·초대·삭제가 끼어들 수 있다 — 쓰기 직전에 문서 조건을 다시 본다.
  //   (지원서 삽입은 트랜잭션이 막지 못한다: 미공개·합계 0 재확인이 그 창을 좁힌다.)
  const done = await db.runTransaction(async (tx) => {
    const fresh = await tx.get(toRef);
    const f = fresh.data();
    if (!fresh.exists || !f) return false;
    if (f["isDeleted"] === true || f["isPublished"] === true) return false;
    if (!["SCHEDULED", "DRAFT"].includes(f["status"] as string)) return false;
    if (((f["totalPending"] as number | undefined) ?? 0) !== 0 ||
        ((f["totalConfirmed"] as number | undefined) ?? 0) !== 0) return false;
    tx.update(toRef, {
      isDeleted: true,
      deletedAt: admin.firestore.FieldValue.serverTimestamp(),
      deletedBy: uid,
      deleteReason: "CREATE_ROLLBACK",
      isPublished: false,
      postingCapacityScopeKey: admin.firestore.FieldValue.delete(),
    });
    return true;
  });
  if (done) console.warn(`[createFlexSlots] 생성 실패 롤백 — ${toId} soft delete`);
  return done;
}
const SRV_FLEX_DATES_MAX = 366;

async function srvCreateFlexSlotsBody(request: CallableRequest): Promise<{slotCount: number}> {
  {
    const callerUid = requireAuth(request);
    const {
      toId,
      businessId,
      dates,
      workDetails,
      deadlineType,
      hoursBeforeStart,
      fixedDeadlineMs,
      publishMode,
      publishDaysBefore,
      publishTime,
      slotTitle,
    } = request.data as {
      toId: string;
      businessId: string;
      dates: string[];
      workDetails: Record<string, unknown>[];
      deadlineType: string;
      hoursBeforeStart: number;
      fixedDeadlineMs?: number;
      publishMode?: string;
      publishDaysBefore?: number;
      publishTime?: string;
      slotTitle?: string;
    };

    if (!toId || !businessId) throw new HttpsError("invalid-argument", "toId, businessId 필요");
    if (!Array.isArray(dates) || dates.length === 0) throw new HttpsError("invalid-argument", "dates 필요");
    if (!Array.isArray(workDetails) || workDetails.length === 0) throw new HttpsError("invalid-argument", "workDetails 필요");
    // [AUD-1 A6] 날짜 개수 상한 · [AUD-1 A4] 정원 정수 1–999
    if (dates.length > SRV_FLEX_DATES_MAX) {
      throw new HttpsError("invalid-argument", `한 번에 등록할 수 있는 날짜는 최대 ${SRV_FLEX_DATES_MAX}일입니다.`,
        {code: "TOO_MANY_DATES"});
    }
    for (const wd of workDetails) {
      if (!wd || typeof wd !== "object") throw new HttpsError("invalid-argument", "workDetails 형식 오류");
      srvAssertValidRequiredCount((wd as Record<string, unknown>).requiredCount, String((wd as Record<string, unknown>).workType ?? ""));
    }
    // [R2.4.1 §5] 슬롯 생성에도 같은 고유성 계약을 적용한다.
    srvAssertUniqueWorkDetailIds(workDetails);
    // [R6.2] 슬롯 workDetail 이 실제 급여 계산의 source 다 — 같은 기준으로 검증한다.
    srvAssertPayScheduleValid(workDetails, {require: true});
    srvAssertWorkDetailTimesStrict(workDetails); // [J08] 새 입력 엄격 HH:MM
    // [J08] 공개 시각(publishTime)도 새 입력 — 값이 있으면 엄격 00:00–23:59.
    if (publishTime !== undefined && publishTime !== null && parseStrictHhmmInput(publishTime) === null) {
      throw new HttpsError("invalid-argument", "공개 시각은 HH:MM(예: 09:00) 형식이어야 합니다.", {code: "PUBLISH_TIME_INVALID"});
    }
    // [R6.5] 서버가 마감을 계산하지 않는 조합에서는 클라이언트 값이 그대로
    //   남는다. 남더라도 canonical 타입이어야 한다.
    const normalizedFlexWDs = srvNormalizeWorkDetailTimestamps(workDetails);
    // [TO-M-05] dates 입력 검증: YYYY-MM-DD 포맷 · 과거날짜 차단 · 중복 제거
    {
      // srv-common-ok: 입력 형식 검사(공백 거절 · 형식 오류와 없는 날짜를 다른 문구로 알린다)
      const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
      const todayStr = kstDayKey(Date.now());
      for (const dateStr of dates) {
        if (typeof dateStr !== "string" || !DATE_RE.test(dateStr)) {
          throw new HttpsError("invalid-argument", `날짜 포맷 오류: ${dateStr} (YYYY-MM-DD 형식 필요)`);
        }
        if (!srvIsRealCalendarDate(dateStr)) {
          throw new HttpsError("invalid-argument", `없는 날짜입니다: ${dateStr}`, {code: "INVALID_CALENDAR_DATE"});
        }
        if (dateStr < todayStr) {
          throw new HttpsError("invalid-argument", `과거 날짜는 등록할 수 없습니다: ${dateStr}`);
        }
      }
    }
    const uniqueDates: string[] = [...new Set(dates as string[])];
    // [FLEX-INITIAL-ONLY] 이 요청의 지문 — 같은 요청의 이어 쓰기·완료 재조회를 증명한다.
    const flexRequestFp = crypto.createHash("sha256").update(srvStableStringify({
      dates: [...uniqueDates].sort(), workDetails, deadlineType, hoursBeforeStart, fixedDeadlineMs,
      publishMode, publishDaysBefore, publishTime, slotTitle,
    })).digest("hex");
    // TO-M-01: FIXED_TIME 타입인데 fixedDeadlineMs 미전달 시 마감 없는 슬롯 생성 방지
    if (deadlineType === "FIXED_TIME" && (fixedDeadlineMs == null || fixedDeadlineMs === undefined)) {
      throw new HttpsError("invalid-argument", "deadlineType=FIXED_TIME 일 때 fixedDeadlineMs 필수입니다.");
    }
    // TO-L-01: hoursBeforeStart 범위 검증 (HOURS_BEFORE 전용)
    if (deadlineType === "HOURS_BEFORE" && (hoursBeforeStart <= 0 || hoursBeforeStart > 168)) {
      throw new HttpsError("invalid-argument", "hoursBeforeStart는 1~168 사이여야 합니다.");
    }
    // [F005] FIXED_TIME: fixedDeadline이 슬롯 시작 시간 이후면 마감이 무의미 — 차단
    if (deadlineType === "FIXED_TIME" && fixedDeadlineMs != null) {
      for (const dateStr of uniqueDates) {
        const [fy, fmo, fd] = dateStr.split("-").map(Number);
        for (const wd of workDetails) {
          if (typeof wd.startTime === "string") {
            const [fh, fm] = (wd.startTime as string).split(":").map(Number);
            const slotStartUtcMs = Date.UTC(fy, fmo - 1, fd, fh - 9, fm);
            if (fixedDeadlineMs >= slotStartUtcMs) {
              throw new HttpsError("invalid-argument",
                `fixedDeadline이 슬롯 시작 시간(${dateStr} ${wd.startTime} KST) 이후입니다.`);
            }
          }
        }
      }
    }

    // 관리자 검증 + TO 소유권 검증 병렬 조회
    // [Phase 8.1C] bizSnap 추가 — toMatch dispatch용 city/name
    const [callerSnap, toSnap, bizSnapForMatch] = await Promise.all([
      db.collection("users").doc(callerUid).get(),
      db.collection("tos").doc(toId).get(),
      db.collection("businesses").doc(businessId).get(),
    ]);
    const callerData = callerSnap.data();
    // [PERM-TO-01 · FLEX-OWNERSHIP · J01] 대상 사업장 관계 + canManageTo — 소유자·adminIds·슈퍼관리자는 관계로,
    //   하위 관리자는 두 배정 필드 + 현재 멤버 행 + 플래그. role 만 보고 통과시키면 스스로 BUSINESS_ADMIN 가입한
    //   계정이 남의 사업장 TO 에 슬롯을 만들 수 있었다 — 역할 이름으로 건너뛰지 않는다 · 계정 상태.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});
    if (!toSnap.exists || toSnap.data()?.businessId !== businessId) {
      throw new HttpsError("not-found", "공고를 찾을 수 없거나 소속 사업장이 아닙니다.");
    }
    // [ARCHIVE-CASCADE-PAGINATION] 운영 종료 사업장에 열린 슬롯을 만들지 않는다 — 예전에는 사업장도
    //   공고 상태도 보지 않아, 종료된 공고에 open 슬롯이 생겼다. 슬롯은 batch 로 쓰므로 이 확인은
    //   트랜잭션 밖이다(종료와 같은 순간에 겹치는 경합은 남는다 — 공고 생성 자체가 이미 종료를 본다).
    if (!bizSnapForMatch.exists || bizSnapForMatch.get("deactivatedAt") != null) {
      throw new HttpsError("failed-precondition", ARCHIVE_REOPEN_MESSAGE, {code: "BUSINESS_CLOSED"});
    }

    // [L57 r7] 이 요청의 업무유형 목록 — 이름 검증·id 결합이 같이 쓴다(지연 1회).
    const flexWtCatalog = srvWorkTypeCatalog(businessId);
    // [WORKTYPE-SCOPE] 슬롯 생성 시 submitted workType이 해당 business의 active workType인지 검증 (SUPER_ADMIN 면제)
    if (!isSuperAdmin(callerData)) {
      const flexSlotWorkTypeNames = (workDetails as Record<string, unknown>[])
        .map((wd) => wd["workType"] as string)
        .filter((n): n is string => typeof n === "string" && n.length > 0);
      await assertWorkTypesInBusiness(businessId, flexSlotWorkTypeNames, flexWtCatalog);
    }
    // [WORKTYPE-IDENTITY] 슬롯 근무에도 업무유형 id — 최초 생성 전용이므로 기존 근무는 없다.
    await srvBindWorkTypeIds(businessId, normalizedFlexWDs, [], isSuperAdmin(callerData), flexWtCatalog);

    // KST startTime("HH:MM") → UTC Timestamp 변환
    // Date.UTC의 hour에 h-9를 넣으면 음수도 자동으로 전날로 롤오버됨
    // ex) "09:00" KST, 1h 전 → Date.UTC(y,m,d, 9-9, 0) - 1h = 23:00 UTC 전날 = 08:00 KST
    function calcDeadlineMs(dateStr: string, startTime: string, hoursBefore: number): number {
      const [y, mo, d] = dateStr.split("-").map(Number);
      const [h, m] = startTime.split(":").map(Number);
      const startUtcMs = Date.UTC(y, mo - 1, d, h - 9, m);
      return startUtcMs - hoursBefore * 60 * 60 * 1000;
    }

    // publishTime("HH:MM") KST → UTC, daysBefore일 전
    function calcVisibleFromMs(dateStr: string, daysBefore: number, pubTime: string): number {
      const [y, mo, d] = dateStr.split("-").map(Number);
      const [ph, pm] = pubTime.split(":").map(Number);
      const pubDateMs = Date.UTC(y, mo - 1, d, ph - 9, pm);
      return pubDateMs - daysBefore * 24 * 60 * 60 * 1000;
    }

    const fixedDeadline = fixedDeadlineMs != null
      ? admin.firestore.Timestamp.fromMillis(fixedDeadlineMs)
      : null;

    const toRef = db.collection("tos").doc(toId);
    // [ARCHIVE-WRITER-FENCE] 슬롯은 batch 로 썼고 사업장 확인은 트랜잭션 밖이었다 — 확인과 쓰기
    //   사이에 운영 종료가 커밋되면 종료 사업장에 open 슬롯이 생겼다. 쓰기를 모아 두었다가 청크마다
    //   사업장 문서를 읽는 트랜잭션으로 커밋한다(종료 트랜잭션과 직렬화된다).
    const slotWrites: Array<[FirebaseFirestore.DocumentReference, Record<string, unknown>]> = [];
    let totalNewSlots = 0;
    let totalNewRequired = 0;

    // [SYSTEM-INTEGRATION-R1.1] 이미 있는 날짜는 다시 만들지 않는다.
    //
    //   슬롯 ref가 auto-id(`.doc()`)라 같은 payload로 다시 호출하면 같은 날짜에
    //   슬롯 문서가 하나 더 생긴다. 네트워크 재시도나 중복 탭이면 그 날짜의
    //   필요 인원이 두 배로 집계되고(staffing이 두 슬롯을 모두 더한다),
    //   지원자에게도 같은 날이 두 번 보인다.
    //
    //   날짜가 이 컬렉션의 자연 키다 — 같은 TO의 같은 날짜에 슬롯은 하나다.
    //   기존 날짜를 건너뛰면 재호출이 무해해지고(집계도 움직이지 않는다),
    //   새 날짜만 추가하는 정상 경로는 그대로 동작한다.
    const existingSlotsSnap =
      await toRef.collection("slots").select("date").get();
    const existingDateMs = new Set<number>(
      existingSlotsSnap.docs
        .map((s) => (s.get("date") as admin.firestore.Timestamp | undefined))
        .filter((t): t is admin.firestore.Timestamp => !!t)
        .map((t) => t.toMillis())
    );
    let skippedExisting = 0;

    for (const dateStr of uniqueDates) {
      const [y, mo, d] = dateStr.split("-").map(Number);
      // 날짜는 KST 자정 = UTC 전날 15:00
      const slotDate = admin.firestore.Timestamp.fromMillis(Date.UTC(y, mo - 1, d, -9, 0));
      if (existingDateMs.has(slotDate.toMillis())) {
        skippedExisting++;
        continue;
      }
      // [ARCHIVE-FLEX-PARTIAL] 날짜가 슬롯의 자연 키다 — id 도 날짜에서 만든다. 같은 요청이 동시에
      //   두 번 오거나 응답 유실 뒤 재시도돼도 같은 날짜에 문서가 둘 생기지 않는다(아래 트랜잭션이
      //   이미 있는 문서를 건너뛴다). 예전 auto-id 슬롯은 위의 날짜 skip 이 맡는다.
      const slotRef = toRef.collection("slots").doc(`d${dateStr.replace(/-/g, "")}`);

      // 업무별 마감 계산 (KST 기준 서버 계산)
      const wdsWithDeadlines = normalizedFlexWDs.map((wd) => {
        const newWd = {...wd};
        if (deadlineType === "HOURS_BEFORE" && typeof wd.startTime === "string") {
          newWd.applicationDeadline = admin.firestore.Timestamp.fromMillis(
            calcDeadlineMs(dateStr, wd.startTime as string, hoursBeforeStart)
          );
        } else if (deadlineType === "FIXED_TIME" && fixedDeadline) {
          newWd.applicationDeadline = fixedDeadline;
        }
        totalNewRequired += (wd.requiredCount as number ?? 0);
        return newWd;
      });

      // 슬롯 레벨 마감 = 가장 이른 업무 마감
      let slotDeadline: admin.firestore.Timestamp | null = null;
      for (const wd of wdsWithDeadlines) {
        const dl = wd.applicationDeadline as admin.firestore.Timestamp | null;
        if (dl && (!slotDeadline || dl.toMillis() < slotDeadline.toMillis())) {
          slotDeadline = dl;
        }
      }

      // visibleFrom (publishTime도 KST → UTC 서버 변환)
      let visibleFrom: admin.firestore.Timestamp | null = null;
      if (publishMode === "scheduled" && publishDaysBefore != null && publishTime) {
        visibleFrom = admin.firestore.Timestamp.fromMillis(
          calcVisibleFromMs(dateStr, publishDaysBefore, publishTime)
        );
      }

      // [8.1E.1] wdId 주입 — 슬롯별 독립 immutable ID 생성 (클라이언트 전달값 무시)
      const wdsWithIds = wdsWithDeadlines.map((wd) => ({
        ...wd,
        wdId: generateWdId(),
      })) as Record<string, unknown>[];

      // [Phase 8.1E.5] workDetailCounts (canonical) 만 초기화 — workTypeCounts 제거
      const workDetailCounts: Record<string, unknown> = {};
      for (const wd of wdsWithIds) {
        const wdId = wd["wdId"] as string;
        workDetailCounts[wdId] = {confirmedCount: 0, pendingCount: 0};
      }

      const slotData: Record<string, unknown> = {
        toId,
        date: slotDate,
        workDetails: wdsWithIds,
        workDetailCounts,
        status: "open",
        confirmedCount: 0,
        pendingCount: 0,
        isManualClosed: false,
        closedBy: null,
        reopenedBy: null,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        editRevision: 0, // [STALE-EDIT] 낙관적 동시성 버전 토큰
      };
      if (slotDeadline) slotData.applicationDeadline = slotDeadline;
      if (visibleFrom) slotData.visibleFrom = visibleFrom;
      if (slotTitle) slotData.title = slotTitle;

      slotWrites.push([slotRef, slotData]);
      totalNewSlots++;
    }

    // TO 카운터 업데이트를 마지막 배치에 포함 (원자적 커밋)
    // [SYSTEM-INTEGRATION-R1.1] 새로 만든 슬롯만큼만 더한다 — 건너뛴 날짜는
    //   totalNewSlots/totalNewRequired에 들어가지 않으므로 재호출이 집계를
    //   움직이지 않는다.
    // [R7-P4.4D §10] 날짜 목록을 같은 커밋에 싣는다.
    //
    //   지원자 목록은 `dates`로 "이 공고는 지난 날짜뿐인가"를 판정한다
    //   (TOModel.slotDatesLookComplete / isVisibleToWorkerFlex). 그런데 이
    //   필드를 쓰는 writer가 코드 어디에도 없었다 — 클라이언트가 CF에 날짜를
    //   넘기기만 하고 문서에는 남기지 않았다. 그래서 판정이 항상 "모른다"로
    //   떨어져, 지난 날짜만 남은 공고도 계속 목록에 떠 있었다.
    //
    //   날짜가 슬롯의 자연 키이므로(위 skip 로직과 같은 전제) 요청된 날짜
    //   전체를 union 한다. 건너뛴 기존 날짜도 이미 슬롯이 있으니 집합에
    //   들어가야 맞다. 이러면 `dates`의 크기가 `totalSlots`와 같아져
    //   `slotDatesLookComplete`가 의미를 갖는다.
    // [ARCHIVE-FLEX-PARTIAL] 부분 저장·재시도·동시 실행 경계.
    //   예전에는 마지막 청크가 totalSlots·totalRequired 를 **이번에 만든 수만큼 increment** 했다.
    //   앞 청크가 커밋된 뒤 뒤 청크가 실패(종료·오류·시간 초과)하고 같은 요청을 다시 보내면, 이미
    //   있는 날짜는 건너뛰므로 남은 날짜 수만 더해져 totalSlots 가 실제보다 적게 남았다(801 → 401).
    //   그리고 날짜 skip 은 트랜잭션 밖이라 같은 요청 두 개가 동시에 오면 같은 날짜가 둘 생겼다.
    //   이제:
    //     · 슬롯 id 는 날짜(d+YYYYMMDD) — 청크 트랜잭션이 이미 있는 문서는 쓰지 않는다
    //     · 여러 청크면 첫 청크가 slotWrite.state = IN_PROGRESS 를 남긴다(완성 판정이 INCOMPLETE 로 본다)
    //     · 마지막 청크가 슬롯을 **트랜잭션 안에서 다시 세어** totalSlots·totalRequired 를 절대값으로
    //       쓰고 slotWrite.state = COMPLETE — 재시도·동시 추가에도 실제 문서 수와 같다
    //   종료가 청크 사이에 커밋되면 뒤 청크는 거절된다(srvAssertBizOpenInTx). 앞서 저장된 슬롯은
    //   지우지 않는다 — 공고는 IN_PROGRESS(=공개 불가)로 남고, 래퍼가 미공개·관계 0 이면 soft
    //   delete 하고, 공개 공고라면 종료 연쇄가 CLOSED 로 닫는다.
    const FLEX_TX_CHUNK = 400;
    const chunkCount = Math.max(1, Math.ceil(slotWrites.length / FLEX_TX_CHUNK));
    let createdSlots = 0;
    for (let c = 0; c < chunkCount; c++) {
      const chunk = slotWrites.slice(c * FLEX_TX_CHUNK, (c + 1) * FLEX_TX_CHUNK);
      const isFirst = c === 0;
      const isLast = c === chunkCount - 1;
      const step = await db.runTransaction(async (tx): Promise<number | "ALREADY_COMPLETE"> => {
        // ── 읽기
        // [FLEX-INITIAL-ONLY] 최초 생성·같은 요청의 이어 쓰기만 — 묶음마다 공고를 다시 읽는다.
        if (await srvFlexInitialGateInTx(tx, toRef, flexRequestFp, isFirst) === "ALREADY_COMPLETE") {
          return "ALREADY_COMPLETE";
        }
        await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_REOPEN_MESSAGE);
        // [POSTING-AUTH-44] 묶음마다 권한도 같은 커밋에서 — 회수가 먼저 커밋되면 이 묶음은 쓰지 않는다.
        await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"});
        const existing = chunk.length > 0 ? await tx.getAll(...chunk.map(([ref]) => ref)) : [];
        const allSlots = isLast ? await tx.get(toRef.collection("slots").select("date", "workDetails")) : null;
        // ── 쓰기
        const fresh = chunk.filter((_, k) => !existing[k].exists);
        for (const [ref, data] of fresh) tx.set(ref, data);
        const reqOf = (wds: unknown): number => (Array.isArray(wds) ? wds : []).reduce((sum: number, w) =>
          sum + (typeof (w as Record<string, unknown>)?.["requiredCount"] === "number" ?
            ((w as Record<string, unknown>)["requiredCount"] as number) : 0), 0);
        if (isLast) {
          const committedReq = (allSlots?.docs ?? []).reduce((sum, d) => sum + reqOf(d.get("workDetails")), 0);
          const freshReq = fresh.reduce((sum, [, data]) => sum + reqOf(data["workDetails"]), 0);
          tx.update(toRef, {
            totalSlots: (allSlots?.size ?? 0) + fresh.length,
            totalRequired: committedReq + freshReq,
            dates: admin.firestore.FieldValue.arrayUnion(...uniqueDates),
            slotWrite: {state: "COMPLETE", requested: uniqueDates.length, requestFp: flexRequestFp,
              at: admin.firestore.FieldValue.serverTimestamp()},
          });
        } else if (isFirst) {
          tx.update(toRef, {
            slotWrite: {state: "IN_PROGRESS", requested: uniqueDates.length, requestFp: flexRequestFp,
              at: admin.firestore.FieldValue.serverTimestamp()},
          });
        }
        return fresh.length;
      });
      if (step === "ALREADY_COMPLETE") {
        // 같은 요청이 이미 끝났다(응답 유실) — 원장을 바꾸지 않고 완료로 돌려준다(알림도 보내지 않는다).
        return {slotCount: 0, alreadyComplete: true} as {slotCount: number};
      }
      createdSlots += step;
    }
    void totalNewRequired; // 절대값으로 바뀌었다 — 슬롯별 합은 마지막 청크가 원장에서 다시 센다
    totalNewSlots = createdSlots;
    if (skippedExisting > 0) {
      console.log(
        `[createFlexSlots] ${toId}: 이미 있는 날짜 ${skippedExisting}건 건너뜀 ` +
        `(새로 만든 슬롯 ${totalNewSlots}건)`
      );
    }

    // [Phase 8.1C] toMatch dispatch: ACTIVE TO에 슬롯 생성 시 matching 근로자에게 알림
    // [FLEX-INITIAL-ONLY] 이제 이 callable 은 미공개 공고에만 쓰므로 아래 분기는 도달하지 않는다
    //   (매칭 알림은 공개 시점에 callablePublishTO 가 보낸다). 공용 알림 코드는 그대로 둔다.
    {
      const toStatus = toSnap.data()?.status as string | undefined;
      const toIsPublished = toSnap.data()?.isPublished as boolean | undefined;
      if (toStatus === "ACTIVE" && toIsPublished === true) {
        const bizCity = bizSnapForMatch.data()?.city as string | undefined;
        const bizName = bizSnapForMatch.data()?.name as string | undefined;
        if (bizCity && bizName) {
          const slotsForDispatch: _ToMatchSlot[] = uniqueDates.map(dateKey => ({
            dateKey,
            workDetails: (workDetails as Record<string, unknown>[]).map(wd => ({
              workType: wd.workType as string,
              startTime: wd.startTime as string,
              endTime: wd.endTime as string,
              requiredCount: (wd.requiredCount as number) ?? 1,
              confirmedCount: 0, // 신규 슬롯: confirmedCount = 0
            })),
          }));
          try {
            await _dispatchToMatchNotifications(toId, businessId, bizCity, bizName, slotsForDispatch);
          } catch (dispatchErr) {
            console.error("[Phase 8.1C] createFlexSlots toMatch dispatch 실패 (무시):", dispatchErr);
          }
        }
      }
    }

    return {slotCount: totalNewSlots};
  }
}
