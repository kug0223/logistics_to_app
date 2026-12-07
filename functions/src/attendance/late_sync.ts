/**
 * [B4 판정 (b) · 12-07] 지각 횟수(lateCount · lateDates · recentLateCount) 정합화 — 서버 한 벌.
 *
 *   예전: 관리자 일괄 출근 2곳·일괄 시간 정정 1곳이 저장 뒤 앱에서 callableReportLate(mode late/late_canceled)를
 *   따로 불렀다. 새로 만든 근태는 id 를 몰라 빠졌고, 서버가 건너뛴 건·실패한 건도 앱 판단대로 증감 요청이 갔고,
 *   앱이 죽으면 반영이 사라졌다. 지각+조퇴는 status 가 early_leave 라 status 만으로는 지각을 놓친다.
 *
 *   이제: 그 관리자 경로의 서버 writer(BatchCheckIn · BatchAdjustAttendanceTime)가 같은 거래에서 근태를
 *   **추적 대상**으로 원장(late_sync_ledger/{근태 id} · 서버 전용 · rules 기본 거부)에 표시하고, 근태 쓰기 트리거
 *   (onAttendanceLateSync)가 **저장된 현재 상태**에서 지각 여부를 다시 판정해 원장의 반영 상태와 맞춘다.
 *   callableReportLate(구 앱 호환)도 같은 함수를 부르며 mode 는 판정에 쓰지 않는다.
 *
 *   판정(서버): 근태의 출근 시각(checkIn · 관리자 입력/정정 값) vs 약속 시작(srvCommittedStartTime: 지원서 → 계약 snapshot)
 *     + 근무일(workDate · KST). 분 단위로 1분이라도 늦으면 지각(앱 AttendanceStatusHelper.isLate 와 같은 뜻 · 유예 없음).
 *     밤샘: 시작이 20:00 이후이고 같은 근무일 날짜에 08:00 이전으로 기록된 출근은 다음 날 출근으로 본다(앱 isNextDayCheckIn).
 *     취소(canceledWithApplication) · 노쇼/결근/예정 · 출근 없음(초기화) · 문서 삭제 = 지각 아님.
 *   증감: 정시→지각 +1 · 지각→정시/출근 제거/삭제 = 적용된 1건 취소 · 지각→다른 지각 시각/조퇴만 변경 = 유지.
 *   멱등: 원장·근태·사용자 문서를 한 거래에서 읽고 현재 상태로만 맞춘다 — 중복·지연·역순 이벤트, 자기 표식 갱신,
 *     구 callable 과의 동시 호출은 재증감하지 않는다. 삭제는 원장이 남아 있어 취소가 한 번만 일어난다.
 *   범위: 근로자 직접 출근은 추적하지 않는다(새 확대 0). 과거 누락분 전수 backfill 0. 옛 표식(latePenaltyApplied=true)만
 *     있는 근태는 원장 없이도 추적 대상으로 보아 그 뒤 정정·초기화·삭제 때 취소가 따라간다.
 *   값의 의미: trustScore 쓰기 0 · lateDates 는 지금처럼 처리 시각 · 최근 90일 계산 그대로.
 */
import {onDocumentWritten} from "firebase-functions/v2/firestore";
import * as admin from "firebase-admin";
import {srvCommittedStartTime} from "../common/attendance";
import {srvAckPermanentTriggerError, srvEventDocRef} from "../common/errors";
import {db} from "../common/firebase";
import {srvKstDayStartMs} from "../common/kst";

/** 서버 전용 원장(rules 의 명시되지 않은 컬렉션 = 읽기·쓰기 거부). 문서 id = 근태 id. */
const LATE_SYNC_LEDGER = "late_sync_ledger";
const SRV_LATE_DAY_MS = 24 * 60 * 60 * 1000;
const SRV_LATE_NOT_WORK_STATUSES = ["NO_SHOW", "NO_SHOW_REVIEW", "absent", "scheduled"];
/** 재시도 트리거가 영구 실패를 끝없이 되풀이하지 않게 — 이보다 오래된 이벤트는 기록만 남기고 넘긴다. */
const SRV_LATE_MAX_EVENT_AGE_MS = 24 * 60 * 60 * 1000;

type SrvLateSyncResult = {result: "inc" | "dec" | "none"; applied: boolean; reason: string};

/**
 * 출근 시각이 약속 시작보다 늦은가(분 단위 · 유예 없음 · 밤샘 보정).
 * @param {number} workDateMs 근무일(KST 자정 ms)
 * @param {string} startHhmm 약속 시작 "HH:MM"
 * @param {number} checkInMs 저장된 출근 시각
 * @return {boolean} 지각이면 true
 */
function srvLateIsLateCheckIn(workDateMs: number, startHhmm: string, checkInMs: number): boolean {
  const dayStart = srvKstDayStartMs(workDateMs);
  const [h, m] = startHhmm.split(":").map(Number);
  const startMin = h * 60 + m;
  const startMs = dayStart + startMin * 60000;
  let ci = checkInMs;
  const ciDayStart = srvKstDayStartMs(checkInMs);
  const ciMinOfDay = Math.floor((checkInMs - ciDayStart) / 60000);
  if (ciDayStart === dayStart && startMin >= 20 * 60 && ciMinOfDay <= 8 * 60) ci += SRV_LATE_DAY_MS;
  return Math.floor((ci - startMs) / 60000) > 0;
}

/**
 * 저장된 근태 상태의 지각 여부. 모르면 null(약속 시작·근무일을 알 수 없음) — 모를 때는 증감하지 않는다.
 * @param {FirebaseFirestore.Transaction} tx 거래(지원서 읽기)
 * @param {FirebaseFirestore.DocumentData} att 근태
 * @return {Promise<boolean | null>} 지각 여부
 */
async function srvLateVerdictInTx(
  tx: FirebaseFirestore.Transaction, att: FirebaseFirestore.DocumentData
): Promise<boolean | null> {
  if (att["canceledWithApplication"] === true) return false;
  if (SRV_LATE_NOT_WORK_STATUSES.includes(String(att["status"] ?? ""))) return false;
  const ci = att["checkIn"] as admin.firestore.Timestamp | null | undefined;
  if (!ci || typeof ci.toMillis !== "function") return false;
  const wd = att["workDate"] as admin.firestore.Timestamp | undefined;
  const appId = att["applicationId"];
  if (!wd || typeof wd.toMillis !== "function" || typeof appId !== "string" || appId.length === 0) return null;
  const appSnap = await tx.get(db.collection("applications").doc(appId));
  if (!appSnap.exists) return null;
  let start: string;
  try {
    start = await srvCommittedStartTime(appId, appSnap.data()!);
  } catch (_e) {
    return null;
  }
  return srvLateIsLateCheckIn(wd.toMillis(), start, ci.toMillis());
}

/**
 * 관리자 writer 가 같은 거래에서 근태를 추적 대상으로 표시한다(쓰기만 · 읽기 0 · merge 라 반영 상태는 보존).
 * @param {FirebaseFirestore.Transaction} tx 거래
 * @param {string} attendanceId 근태 id
 * @param {string} userId 근태 근로자
 * @param {string} source 표시한 경로
 */
function srvLateSyncTrackInTx(
  tx: FirebaseFirestore.Transaction, attendanceId: string, userId: string, source: string
): void {
  tx.set(db.collection(LATE_SYNC_LEDGER).doc(attendanceId), {
    tracked: true, attendanceId, userId, trackedBy: source,
    trackedAt: admin.firestore.FieldValue.serverTimestamp(),
  }, {merge: true});
}

/**
 * 근태 정정 직전 상태가 지각이 아니었는가(정정 경로의 추적 시작 조건 · 지각→다른 지각은 추적을 새로 열지 않는다).
 * @param {FirebaseFirestore.Transaction} tx 거래(읽기 단계에서 부른다)
 * @param {FirebaseFirestore.DocumentData} att 정정 전 근태
 * @return {Promise<boolean>} 지각이 아니었으면 true(모르면 false)
 */
async function srvLateWasNotLateInTx(
  tx: FirebaseFirestore.Transaction, att: FirebaseFirestore.DocumentData
): Promise<boolean> {
  const v = await srvLateVerdictInTx(tx, att);
  return v === false;
}

/**
 * 공용 정합화 — 트리거와 callable 이 같은 함수를 쓴다. 저장된 현재 상태로만 맞추고, 던진 오류는 호출자가 처리한다.
 * @param {string} attendanceId 근태 id
 * @param {object} opts track = 추적 대상으로 표시(구 callable) · deleted = 삭제 전 근태 · hint = 이벤트 값(사전 거름)
 * @return {Promise<SrvLateSyncResult>} 결과
 */
async function srvReconcileLateCount(
  attendanceId: string,
  opts: {track?: boolean; deleted?: FirebaseFirestore.DocumentData; hint?: FirebaseFirestore.DocumentData; cause: string}
): Promise<SrvLateSyncResult> {
  const ledgerRef = db.collection(LATE_SYNC_LEDGER).doc(attendanceId);
  const attRef = db.collection("attendance").doc(attendanceId);
  // 사전 거름(읽기 1) — 추적 대상이 아닌 근태(근로자 직접 출근 등)는 거래를 열지 않는다.
  if (!opts.track) {
    const pre = await ledgerRef.get();
    if (!pre.exists && (opts.hint ?? opts.deleted)?.["latePenaltyApplied"] !== true) {
      return {result: "none", applied: false, reason: "NOT_TRACKED"};
    }
  }
  return db.runTransaction(async (tx): Promise<SrvLateSyncResult> => {
    const [attSnap, ledSnap] = await Promise.all([tx.get(attRef), tx.get(ledgerRef)]);
    const att = attSnap.exists ? attSnap.data()! : null;
    const led = ledSnap.exists ? ledSnap.data()! : null;
    const legacy = att ?? opts.deleted ?? null;
    const tracked = opts.track === true || led?.["tracked"] === true ||
      (led == null && legacy?.["latePenaltyApplied"] === true);
    if (!tracked) return {result: "none", applied: false, reason: "NOT_TRACKED"};
    const applied = led ? led["applied"] === true : legacy?.["latePenaltyApplied"] === true;
    const lateTs = (led ? led["lateTimestamp"] : legacy?.["latePenaltyTimestamp"]) as admin.firestore.Timestamp | undefined;
    const userId = (att?.["userId"] ?? led?.["userId"] ?? opts.deleted?.["userId"]) as unknown;
    if (typeof userId !== "string" || userId.length === 0 || userId.includes("/")) {
      console.error(`[LateSync] 근로자를 알 수 없음 — 반영 0 (${attendanceId})`);
      return {result: "none", applied, reason: "USER_UNKNOWN"};
    }
    const desired = att ? await srvLateVerdictInTx(tx, att) : false;
    const markTracked = opts.track === true && led?.["tracked"] !== true;
    const now = admin.firestore.FieldValue.serverTimestamp();
    if (desired === null || desired === applied) {
      if (markTracked) {
        tx.set(ledgerRef, {tracked: true, attendanceId, userId, applied, trackedBy: opts.cause, trackedAt: now}, {merge: true});
      }
      if (desired === null) console.warn(`[LateSync] 약속 시작·근무일을 알 수 없어 그대로 둔다 (${attendanceId})`);
      return {result: "none", applied, reason: desired === null ? "START_UNKNOWN" : "IN_SYNC"};
    }
    const userRef = db.collection("users").doc(userId);
    const userSnap = await tx.get(userRef);
    if (!userSnap.exists) {
      console.warn(`[LateSync] 사용자 문서 없음 — 반영 0 (${attendanceId})`);
      return {result: "none", applied, reason: "USER_MISSING"};
    }
    const u = userSnap.data()!;
    const currentLateCount = (u["lateCount"] ?? 0) as number;
    if (desired) {
      const nowTs = admin.firestore.Timestamp.now();
      const lateDates = (u["lateDates"] as admin.firestore.Timestamp[] | undefined) ?? [];
      const cutoff = new Date(Date.now() - 90 * SRV_LATE_DAY_MS);
      tx.update(userRef, {
        lateCount: currentLateCount + 1,
        lateDates: admin.firestore.FieldValue.arrayUnion(nowTs),
        recentLateCount: lateDates.filter((t) => t.toDate() >= cutoff).length + 1,
      });
      tx.set(ledgerRef, {tracked: true, attendanceId, userId, applied: true, lateTimestamp: nowTs,
        syncedAt: now, lastCause: opts.cause}, {merge: true});
      if (att) tx.update(attRef, {latePenaltyApplied: true, latePenaltyTimestamp: nowTs});
      return {result: "inc", applied: true, reason: "LATE"};
    }
    const userUpd: Record<string, unknown> = {
      lateCount: Math.max(0, currentLateCount - 1),
      recentLateCount: Math.max(0, ((u["recentLateCount"] as number | undefined) ?? 0) - 1),
    };
    if (lateTs != null) userUpd["lateDates"] = admin.firestore.FieldValue.arrayRemove(lateTs);
    tx.update(userRef, userUpd);
    tx.set(ledgerRef, {tracked: true, attendanceId, userId, applied: false,
      lateTimestamp: admin.firestore.FieldValue.delete(), syncedAt: now, lastCause: opts.cause}, {merge: true});
    if (att) tx.update(attRef, {latePenaltyApplied: false});
    return {result: "dec", applied: false, reason: att ? "NOT_LATE" : "DELETED"};
  });
}

/**
 * 지각 판정이 달라질 수 있는 근태 쓰기 — 생성·삭제·출근 시각·상태·근무일·지원서·취소 표식. 반영 표식만 바뀐 쓰기는 제외.
 * @param {FirebaseFirestore.DocumentData | undefined} before 이전 값
 * @param {FirebaseFirestore.DocumentData | undefined} after 이후 값
 * @return {boolean} 다시 판정할 쓰기면 true
 */
function srvLateEventRelevant(
  before: FirebaseFirestore.DocumentData | undefined, after: FirebaseFirestore.DocumentData | undefined
): boolean {
  if (!before || !after) return true;
  const sig = (v: unknown): string => {
    const t = v as {toMillis?: () => number} | null | undefined;
    if (t && typeof t.toMillis === "function") return "ts:" + t.toMillis();
    return JSON.stringify(v ?? null);
  };
  return ["checkIn", "status", "workDate", "applicationId", "userId", "canceledWithApplication"]
    .some((k) => sig(before[k]) !== sig(after[k]));
}

// 근태 쓰기 트리거 — 추적 대상 근태만 정합화한다. 재시도(retry) 켬: 판정기는 멱등·무변화 무쓰기다.
//   일시 오류는 재전파(재시도) · 영구 오류는 trigger_failures 에 남기고 ACK · 하루 넘은 이벤트는 기록만.
export const onAttendanceLateSync = onDocumentWritten(
  {document: "attendance/{attendanceId}", region: "asia-northeast3", retry: true},
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    if (!srvLateEventRelevant(before, after)) return null;
    const attId = srvEventDocRef([event.data?.after, event.data?.before],
      `attendance/${event.params.attendanceId}`, "지각 연동", event.params.attendanceId).id;
    const t = event.time ? Date.parse(event.time) : NaN;
    if (Number.isFinite(t) && Date.now() - t > SRV_LATE_MAX_EVENT_AGE_MS) {
      console.error(`[LateSync] 오래된 근태 이벤트 — 판정하지 않고 기록만 (${attId}, ${event.time})`);
      return null;
    }
    try {
      const r = await srvReconcileLateCount(attId, {
        deleted: after ? undefined : before, hint: after ?? before, cause: after ? "TRIGGER_WRITTEN" : "TRIGGER_DELETED",
      });
      if (r.result !== "none") console.log(`[LateSync] ${r.result} (${attId} · ${r.reason})`);
    } catch (e) {
      await srvAckPermanentTriggerError("onAttendanceLateSync", attId, e, {attendanceId: attId});
    }
    return null;
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvReconcileLateCount,
  srvLateSyncTrackInTx,
  srvLateWasNotLateInTx,
  srvLateIsLateCheckIn,
};
