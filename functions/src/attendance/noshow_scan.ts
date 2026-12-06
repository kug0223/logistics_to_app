// attendance/noshow_scan.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · attendance/noshow.ts 에서 나눔).
import {onSchedule} from "firebase-functions/v2/scheduler";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {_resolveAttendanceWorkContext, srvEffectiveAttendanceRules} from "./shared";
import {srvIsLongTermApplication, srvLongTermEligibleOnDay} from "../common/application";
import {
  srvActualWorkAttendanceRefs,
  srvAssertNoActualWorkInTx,
  srvAttendancePolicyValue,
  srvHasActualWorkStarted,
  srvShiftStartMsFrom,
} from "../common/attendance";
import {authorizeBusiness, requireAuth} from "../common/guard";
import {onCall, srvDeletionBarrierExistsInTx} from "../common/callable";
import {srvNormalizeIdList} from "../common/errors";
import {db} from "../common/firebase";
import {
  srvAlreadyNoShowPenalizedForDay,
  srvEffectiveRestriction,
  srvIsPermanentRestrictionMs,
  srvLedgerKey,
  srvLedgerUserUpdates,
  srvNsLedgerForWrite,
  srvNsRecordLedgerPending,
  srvReadRestrictionParts,
  srvRestrictionUpdates,
} from "../common/noshow";
import type {NsLedgerEntry, RestrictionParts} from "../common/noshow";
import {srvPersistNotificationInTx} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {
  srvKstDateNum,
  srvKstWeekdayKo,
  srvNoShowDayKey,
  kstDayStartMs,
  kstWallIso,
  kstYearMonthLoose,
  kstYmdCompact,
} from "../common/kst";
import {
  srvReconcileLongTermNoShowDay,
  SRV_NS_SCAN_BUDGET_MS,
  SRV_NS_SCAN_LEASE_MS,
  SRV_NS_SCAN_PAGE,
  SRV_NS_SCAN_FAIL_LIMIT,
  SRV_NS_SCAN_PASS_ALERT_MS,
  SRV_NS_SCAN_SOURCES,
  NsScanSource,
  srvNsScanSourceQuery,
  srvNsScanOwnedByEarlier,
  srvNsScanDaysOf,
  NsScanState,
  SRV_RESTRICTION_GUARD_SOURCES,
  NsGuardResult,
} from "./noshow";
async function srvRestrictionGuardRun(): Promise<NsGuardResult> {
  const out: NsGuardResult = {checked: 0, repaired: 0, unsealedLowered: 0, failed: 0};
  const sealed = await db.collection("users").where("restrictionParts.baseSource", "in", SRV_RESTRICTION_GUARD_SOURCES).limit(500).get();
  for (const d of sealed.docs) {
    out.checked++;
    try {
      const rep = await db.runTransaction(async (tx) => {
        const s = await tx.get(d.ref); if (!s.exists) return null;
        const u = s.data()!;
        const parts = srvReadRestrictionParts(u);
        const eff = srvEffectiveRestriction(parts);
        const effMs = eff.until?.toMillis() ?? null;
        const obsMs = (u["restrictedUntil"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? null;
        if (effMs == null || effMs <= Date.now() || (obsMs != null && obsMs >= effMs)) return null;
        tx.update(d.ref, srvRestrictionUpdates(parts));
        tx.set(db.collection("restriction_audit_log").doc(`guard__${d.id}__${effMs}__${obsMs ?? "none"}`), {
          targetUid: d.id, action: "GUARD_RESTORE_AFTER_LOWERING", callerUid: "SYSTEM", job: "scheduledNoShowReconcileScan.restrictionGuard",
          observedUntilMs: obsMs, restoredUntilMs: effMs, baseSource: parts.baseSource ?? null, at: admin.firestore.FieldValue.serverTimestamp(),
        });
        return {obsMs, effMs, src: parts.baseSource ?? null};
      });
      if (rep) { out.repaired++; console.error(`[X5-GUARD][ALERT] 제한 복구 uid=${d.id} source=${rep.src} observed=${rep.obsMs ?? "none"} → ${rep.effMs}`); }
    } catch (e) {
      out.failed++; console.error(`[X5-GUARD][ALERT] 제한 감시 실패 uid=${d.id} ${String((e as Error)?.message ?? e).slice(0, 200)}`);
    }
  }
  const perm = await db.collection("users").where("restrictionSource", "==", "permanent").limit(500).get();
  for (const d of perm.docs) {
    const u = d.data();
    if ((u["restrictionParts"] as RestrictionParts | undefined)?.base) continue; // 봉인됨 — 위에서 처리
    const ruMs = (u["restrictedUntil"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? null;
    if (ruMs != null && srvIsPermanentRestrictionMs(ruMs)) continue;
    out.unsealedLowered++;
    await db.collection("restriction_audit_log").doc(`guard_detect__${d.id}__${ruMs ?? "none"}`).set({
      targetUid: d.id, action: "GUARD_DETECTED_UNSEALED_PERMANENT_LOWERED", callerUid: "SYSTEM", observedUntilMs: ruMs,
      note: "봉인 전 영구 제한이 낮아짐 — 원래 값은 전환 전 명단으로 건별 복구(callableSetManualRestriction)", at: admin.firestore.FieldValue.serverTimestamp(),
    }, {merge: true});
    console.error(`[X5-GUARD][ALERT] 봉인 전 영구 제한 손상 흔적 uid=${d.id} observed=${ruMs ?? "none"} — 건별 복구 필요`);
  }
  return out;
}

// ─── [NS-LEDGER-PENDING] 원장 보류 — 정상 상태로 두지 않는다 ─────────────
//   발생: srvNsRecordLedgerPending 이 즉시 [ALERT] 로그(로그 기반 알림 대상)를 낸다.
//   첫 관측(다음 스캔, 최대 10분): firstSeenAt 기록. 앱 알림은 [NS-PENDING-ALERT] 규칙으로 보낸다:
//     · 단위 = (보류 키, 발생 occurrence, 슈퍼관리자). 알림 id = ledger_pending_{키}__o{발생} — 한 발생 안에서는 반복 스캔·
//       트리거 재전달·동시 스캔에도 수신자당 1건(TX 안에서 보류·알림을 함께 읽고 쓴다).
//     · 받을 수 있는 슈퍼관리자가 0명이면 발송 완료로 적지 않는다(alert.status=NO_RECIPIENT) — 다음 스캔에서 다시 본다.
//       나중에 생긴 수신자도 그 발생이 열려 있는 동안에는 받는다.
//     · 탈퇴 처리 중인 계정은 받지 않는다(그 사람만 건너뛴다). 보류가 해소됐으면 보내지 않는다(TX 안 재확인).
//   목표는 같은 날 건별 심사. 24시간이 지나도 열려 있으면 별도 장애로 상향([INCIDENT] + ops_state 장애 표시).
//   전환 중 보류가 생기면 해소 전까지 일괄 이관이 멈춘다(callableMigrateNoShowLedger). 근거 없는 벌점에 자동 제한을 추정해 걸지 않는다.
const SRV_NS_PENDING_INCIDENT_MS = 24 * 60 * 60 * 1000;
type NsPendingResult = {open: number; incident: number; oldestAgeH: number | null; notified: number; noRecipient: number};
type NsPendingAlert = {occurrence: number; status: "DELIVERED" | "NO_RECIPIENT"; deliveredTo: string[]; suppressed: string[];
  deliveredAt?: Record<string, admin.firestore.Timestamp>; lastAttemptAt: admin.firestore.Timestamp; eligible: number};
function srvNsPendingOccurrence(v: FirebaseFirestore.DocumentData | undefined): number {
  const n = Number((v ?? {})["occurrence"] ?? 0);
  return Number.isFinite(n) && n >= 0 ? n : 0;
}
// 그 발생의 경보 기록(다른 발생의 기록은 없는 것으로 본다)
function srvNsAlertOf(v: FirebaseFirestore.DocumentData | undefined, occ: number): NsPendingAlert | null {
  const a = (v ?? {})["alert"] as NsPendingAlert | undefined;
  return a && a.occurrence === occ ? a : null;
}
// 탈퇴 처리 중 — DEV 탈퇴 흐름은 callableDeleteAccountPreData 가 deleted_accounts(uid)를 먼저 남긴다. 그 기록이 있으면 받지 않는다.
async function srvNsAlertRecipientBlockedInTx(tx: FirebaseFirestore.Transaction, uid: string): Promise<boolean> {
  const s = await tx.get(db.collection("deleted_accounts").where("uid", "==", uid).limit(1));
  return !s.empty;
}
// 한 보류의 한 발생을 한 수신자에게 — 보류·알림·수신 자격을 같은 TX 에서 읽는다(동시 스캔에도 1건).
async function srvNsDeliverPendingAlert(pref: FirebaseFirestore.DocumentReference, sa: string, occ: number):
    Promise<"CREATED" | "ALREADY" | "SUPPRESSED" | "STALE"> {
  return db.runTransaction(async (tx) => {
    const cur = await tx.get(pref);
    const v = cur.data();
    if (!cur.exists || v?.["status"] !== "OPEN" || srvNsPendingOccurrence(v) !== occ) return "STALE"; // 해소됐거나 다른 발생
    const a = srvNsAlertOf(v, occ);
    if ((a?.deliveredTo ?? []).includes(sa)) return "ALREADY"; // 같은 발생에 이미 보냈다(동시 스캔·재시도)
    const notificationId = `ledger_pending_${pref.id}__o${occ}`;
    // [SERVER-MERGE-1 §6차] 수신 자격은 다른 알림 writer 와 같은 **정본 탈퇴 barrier**(tombstone · srvDeletionBarrierExistsInTx)를
    //   이 거래의 읽기 구간에서 읽는다. 배포판의 deleted_accounts 억제는 그대로 더한다(더 엄격). 쓰기는 canonical in-TX helper
    //   (srvPersistNotificationInTx · 결정적 id) — 알림 컬렉션을 직접 쓰지 않는다. 같은 발생에 이미 보냈는지는 위 deliveredTo 가 본다.
    const [isBarrier, isDeleted] = await Promise.all([srvDeletionBarrierExistsInTx(tx, sa), srvNsAlertRecipientBlockedInTx(tx, sa)]);
    const isBlocked = isBarrier || isDeleted;
    const deliveredTo = new Set(a?.deliveredTo ?? []); const suppressed = new Set(a?.suppressed ?? []);
    const deliveredAt: Record<string, admin.firestore.Timestamp> = {...(a?.deliveredAt ?? {})};
    let r: "CREATED" | "ALREADY" | "SUPPRESSED";
    if (isBlocked) { suppressed.add(sa); r = "SUPPRESSED"; }
    else {
      const payload = {
        title: "노쇼 원장 보류 — 건별 심사 필요",
        body: `사용자 ${String(v?.["uid"] ?? "-")}의 노쇼 기록을 자동으로 판정할 수 없어 보류했습니다(${String(v?.["reason"] ?? "-")}). 오늘 안에 확인해 주세요.`,
        type: "noShowLedgerPending", isRead: false,
        data: {pendingId: pref.id, occurrence: occ, uid: v?.["uid"] ?? null, reason: v?.["reason"] ?? null},
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      if (srvPersistNotificationInTx(tx, sa, notificationId, payload)) {
        r = "CREATED";
        deliveredTo.add(sa); suppressed.delete(sa); if (!deliveredAt[sa]) deliveredAt[sa] = admin.firestore.Timestamp.now();
      } else { suppressed.add(sa); r = "SUPPRESSED"; } // 수신자 id 를 특정할 수 없음(helper 가 쓰지 않음)
    }
    const alert: NsPendingAlert = {occurrence: occ, status: deliveredTo.size > 0 ? "DELIVERED" : "NO_RECIPIENT",
      deliveredTo: [...deliveredTo].sort(), suppressed: [...suppressed].sort(), deliveredAt, lastAttemptAt: admin.firestore.Timestamp.now(),
      eligible: Math.max(a?.eligible ?? 0, deliveredTo.size)};
    tx.update(pref, {alert});
    return r;
  });
}
// 받을 사람이 없었다는 사실을 그 발생에 남긴다(발송 완료로 적지 않는다) — 열린 같은 발생일 때만.
async function srvNsMarkNoRecipient(pref: FirebaseFirestore.DocumentReference, occ: number, candidates: number): Promise<void> {
  await db.runTransaction(async (tx) => {
    const cur = await tx.get(pref); const v = cur.data();
    if (!cur.exists || v?.["status"] !== "OPEN" || srvNsPendingOccurrence(v) !== occ) return;
    const a = srvNsAlertOf(v, occ);
    if (a && a.deliveredTo.length > 0) return; // 이미 누군가 받았다
    tx.update(pref, {alert: {occurrence: occ, status: "NO_RECIPIENT", deliveredTo: [], suppressed: a?.suppressed ?? [],
      deliveredAt: {}, lastAttemptAt: admin.firestore.Timestamp.now(), eligible: 0, candidates}});
  });
}
async function srvNsPendingDeadlineRun(): Promise<NsPendingResult> {
  const q = await db.collection("noshow_ledger_pending").where("status", "==", "OPEN").limit(500).get();
  const now = Date.now(); let incident = 0; let oldest: number | null = null; let notified = 0; let noRecipient = 0; const users = new Set<string>();
  // 받을 수 있는 사람 목록은 열린 보류가 있으면 매 스캔 읽는다 — 수신자 0→1 이나 새로 생긴 수신자를 다음 스캔에서 본다.
  const sas = q.size ? (await db.collection("users").where("role", "==", "SUPER_ADMIN").limit(20).get()).docs.map((d) => d.id).sort() : [];
  for (const p of q.docs) {
    const v = p.data();
    const occ = srvNsPendingOccurrence(v);
    const first = (v["firstSeenAt"] as admin.firestore.Timestamp | undefined)?.toMillis();
    if (first == null) await p.ref.update({firstSeenAt: admin.firestore.Timestamp.fromMillis(now)}); // 첫 관측 — 경과 판정은 다음 스캔부터(이전과 같다)
    const a = srvNsAlertOf(v, occ);
    const done = new Set([...(a?.deliveredTo ?? []), ...(a?.suppressed ?? [])]);
    const todo = sas.filter((sa) => !done.has(sa));
    let delivered = (a?.deliveredTo ?? []).length;
    for (const sa of todo) {
      const r = await srvNsDeliverPendingAlert(p.ref, sa, occ);
      if (r === "CREATED") notified++;
      if (r === "CREATED" || r === "ALREADY") delivered++;
      if (r === "STALE") break; // 그 사이 해소·재발 — 이 발생에는 더 보내지 않는다
    }
    if (delivered === 0) {
      noRecipient++;
      await srvNsMarkNoRecipient(p.ref, occ, sas.length);
      console.error(`[NS-LEDGER-PENDING][ALERT] 보류 ${p.id}(발생 ${occ}) 경보를 받을 슈퍼관리자가 없다(후보 ${sas.length}명) — 다음 스캔에서 다시 시도`);
    }
    if (first == null) continue;
    oldest = oldest == null ? first : Math.min(oldest, first);
    if (now - first > SRV_NS_PENDING_INCIDENT_MS) { incident++; users.add(String(v["uid"] ?? "-")); }
  }
  if (incident > 0) console.error(`[NS-LEDGER-PENDING][INCIDENT] ${SRV_NS_PENDING_INCIDENT_MS / 3600000}시간 넘게 해소되지 않은 원장 보류 ${incident}건 · 사용자 ${[...users].join(",")}`);
  return {open: q.size, incident, oldestAgeH: oldest == null ? null : Math.round((now - oldest) / 3600000), notified, noRecipient};
}

type NsScanRunResult = {leased: boolean; apps: number; days: number; failed: number; stuckRetried: number; passCompleted: boolean; stoppedOn?: string;
  guard?: NsGuardResult; pending?: NsPendingResult};

async function srvNsScanRun(startedMs: number, runId: string): Promise<NsScanRunResult> {
  const stateRef = db.collection("ops_state").doc("noShowReconcileScan");
  // ── 리스: 다른 실행이 돌고 있으면 바로 끝낸다 ──
  const leased = await db.runTransaction(async (tx) => {
    const s = await tx.get(stateRef);
    const until = (s.data()?.["leaseUntil"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? 0;
    if (until > Date.now() && s.data()?.["leaseHolder"] !== runId) return true;
    tx.set(stateRef, {leaseUntil: admin.firestore.Timestamp.fromMillis(Date.now() + SRV_NS_SCAN_LEASE_MS), leaseHolder: runId}, {merge: true});
    return false;
  });
  const res: NsScanRunResult = {leased, apps: 0, days: 0, failed: 0, stuckRetried: 0, passCompleted: false};
  if (leased) return res;
  const st0 = (await stateRef.get()).data() ?? {};
  const cur: NsScanState = {src: (st0["src"] as NsScanSource) ?? "type", appId: st0["appId"] ?? null, dayDone: st0["dayDone"] ?? null,
    failKey: st0["failKey"] ?? null, failCount: Number(st0["failCount"] ?? 0)};
  const passStartedMs = (st0["passStartedAt"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? startedMs;
  const overBudget = () => Date.now() - startedMs > SRV_NS_SCAN_BUDGET_MS;

  // ── 0. 명시 출처 제한 감시 · 원장 보류 기한(매 실행, 판정 순회보다 먼저) ──
  res.guard = await srvRestrictionGuardRun();
  res.pending = await srvNsPendingDeadlineRun();

  // ── 1. 보류된 날 재시도(건너뛴 날을 잊지 않는다) ──
  const stuckQ = await db.collection("attendance_reconcile_stuck").limit(50).get();
  for (const s of stuckQ.docs) {
    if (overBudget()) break;
    const sd = s.data();
    try {
      await srvReconcileLongTermNoShowDay(sd["applicationId"] as string, sd["day"] as string, {allowCreate: sd["allowCreate"] === true, cause: "SCAN_STUCK_RETRY"});
      await s.ref.delete(); res.stuckRetried++;
    } catch (e) {
      await s.ref.update({failures: admin.firestore.FieldValue.increment(1), lastError: String((e as Error)?.message ?? e).slice(0, 300),
        lastTriedAt: admin.firestore.FieldValue.serverTimestamp()});
    }
  }

  // ── 2. 본 순회(출처 → 지원서 → 날) ──
  let stop = false;
  outer:
  for (let si = SRV_NS_SCAN_SOURCES.indexOf(cur.src ?? "type"); si < SRV_NS_SCAN_SOURCES.length; si++) {
    const src = SRV_NS_SCAN_SOURCES[si];
    if (src !== cur.src) { cur.src = src; cur.appId = null; cur.dayDone = null; }
    for (;;) {
      if (overBudget()) { stop = true; break outer; }
      // 진행 중이던 지원서가 있으면 그 지원서부터(남은 날), 없으면 다음 페이지
      let docs: FirebaseFirestore.DocumentSnapshot[];
      if (cur.appId && cur.dayDone !== undefined && cur.dayDone !== null) {
        const s = await db.collection("applications").doc(cur.appId).get();
        if (!s.exists) { cur.dayDone = null; continue; } // 그 사이 지원서가 지워졌으면 같은 출처의 그 다음부터
        docs = [s];
      } else {
        let q = srvNsScanSourceQuery(src).limit(SRV_NS_SCAN_PAGE);
        if (cur.appId) {
          const last = await db.collection("applications").doc(cur.appId).get();
          q = last.exists ? q.startAfter(last) : (src === "type" ? q.startAfter(cur.appId) : q); // 커서 문서가 사라졌으면 출처 처음부터(멱등)
        }
        docs = (await q.get()).docs;
        if (docs.length === 0) { cur.appId = null; cur.dayDone = null; continue outer; }
      }
      for (const d of docs) {
        const a = d.data();
        const resumeAfter = d.id === cur.appId ? cur.dayDone : null;
        if (!a || !srvIsLongTermApplication(a) || srvNsScanOwnedByEarlier(src, a)) { cur.appId = d.id; cur.dayDone = null; continue; }
        const {days, createDays} = await srvNsScanDaysOf(d.id, a);
        for (const k of days) {
          if (resumeAfter && k <= resumeAfter) continue;
          if (overBudget()) { cur.appId = d.id; cur.dayDone = days[days.indexOf(k) - 1] ?? (resumeAfter ?? ""); stop = true; break outer; }
          try {
            await srvReconcileLongTermNoShowDay(d.id, k, {allowCreate: createDays.includes(k), cause: "SCAN"});
            res.days++;
            if (cur.failKey === `${d.id}_${k}`) { cur.failKey = null; cur.failCount = 0; }
          } catch (e) {
            res.failed++;
            const key = `${d.id}_${k}`;
            cur.failCount = cur.failKey === key ? (cur.failCount ?? 0) + 1 : 1; cur.failKey = key;
            if (cur.failCount >= SRV_NS_SCAN_FAIL_LIMIT) {
              // 같은 날이 계속 실패 — 보류 목록에 남기고(매 실행 재시도·경보) 다음 날로
              await db.collection("attendance_reconcile_stuck").doc(key).set({applicationId: d.id, day: k, allowCreate: createDays.includes(k),
                failures: cur.failCount, lastError: String((e as Error)?.message ?? e).slice(0, 300), parkedAt: admin.firestore.FieldValue.serverTimestamp()});
              cur.failKey = null; cur.failCount = 0;
              continue;
            }
            // 건너뛰지 않는다 — 이 날 바로 앞까지를 끝낸 것으로 두고 멈춘다(다음 실행이 이 날부터)
            cur.appId = d.id; cur.dayDone = days[days.indexOf(k) - 1] ?? (resumeAfter ?? ""); res.stoppedOn = key; stop = true;
            break outer;
          }
        }
        res.apps++; cur.appId = d.id; cur.dayDone = null;
      }
      if (docs.length < SRV_NS_SCAN_PAGE && !(cur.dayDone)) {
        // 진행 중 지원서 재개였거나 마지막 페이지 — 다음 페이지 시도(재개였다면 그 지원서 다음부터)
        if (docs.length === 1 && docs[0].id === cur.appId && cur.dayDone === null) {
          // 재개한 지원서를 끝냈다 → 같은 출처의 다음 페이지로 계속
          continue;
        }
        cur.appId = null; cur.dayDone = null; continue outer;
      }
    }
  }
  const passCompleted = !stop;
  res.passCompleted = passCompleted;
  const nowMs = Date.now();
  const stuckCount = (await db.collection("attendance_reconcile_stuck").limit(1000).get()).size;
  await stateRef.set({
    src: passCompleted ? "type" : cur.src, appId: passCompleted ? null : cur.appId ?? null, dayDone: passCompleted ? null : cur.dayDone ?? null,
    failKey: cur.failKey ?? null, failCount: cur.failCount ?? 0,
    passStartedAt: passCompleted ? admin.firestore.Timestamp.fromMillis(nowMs) : admin.firestore.Timestamp.fromMillis(passStartedMs),
    ...(passCompleted ? {lastPassCompletedAt: admin.firestore.FieldValue.serverTimestamp(), lastPassDurationMs: nowMs - passStartedMs,
      completedPasses: admin.firestore.FieldValue.increment(1)} : {}),
    runsThisPass: passCompleted ? 0 : admin.firestore.FieldValue.increment(1),
    lastRun: {runId, apps: res.apps, days: res.days, failed: res.failed, stuckRetried: res.stuckRetried, ms: nowMs - startedMs, stoppedOn: res.stoppedOn ?? null},
    stuckCount, leaseUntil: null, leaseHolder: null, lastRunAt: admin.firestore.FieldValue.serverTimestamp(),
    restrictionGuard: res.guard ?? null, ledgerPending: res.pending ?? null,
  }, {merge: true});
  // 경보 — 로그 기반 알림 대상(한 바퀴가 24시간을 넘김 / 보류된 날 존재 / 이번 실행 실패)
  if (!passCompleted && nowMs - passStartedMs > SRV_NS_SCAN_PASS_ALERT_MS) {
    console.error(`[NS-RECONCILE-SCAN][ALERT] 한 바퀴가 ${Math.round((nowMs - passStartedMs) / 3600000)}시간째 끝나지 않음`);
  }
  if (stuckCount > 0) console.error(`[NS-RECONCILE-SCAN][ALERT] 보류된 날 ${stuckCount}건`);
  if (res.failed > 0) console.error(`[NS-RECONCILE-SCAN][ALERT] 이번 실행 판정 실패 ${res.failed}건 (멈춘 날 ${res.stoppedOn ?? "-"})`);
  return res;
}
export const scheduledNoShowReconcileScan = onSchedule(
  {schedule: "*/10 * * * *", timeZone: "Asia/Seoul", region: "asia-northeast3", maxInstances: 1, timeoutSeconds: 540},
  async () => {
    const runId = `${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
    const r = await srvNsScanRun(Date.now(), runId);
    console.log(`[NS-RECONCILE-SCAN] ${JSON.stringify(r)}`);
  }
);

// ═══════════════════════════════════════════════════════════
// 📛 당일 취소 노쇼 패널티 — 본인 확정 취소 시 클라이언트에서 호출
//
// 설계 원칙:
//   - Firestore 규칙상 USER가 본인 noShowCount를 직접 write 불가
//   - Admin SDK로 noShowCount +1 + 단계별 restrictedUntil 설정
//   - 본인 applicationId만 처리 (userId == callerUid 검증)
// ═══════════════════════════════════════════════════════════
export const callableApplyNoShowPenalty = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId} = request.data as {applicationId: string};
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");

    const appSnap =
      await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원 정보를 찾을 수 없습니다.");
    const appData = appSnap.data()!;
    const userId = appData.uid as string;

    if (userId !== callerUid) {
      throw new HttpsError("permission-denied", "본인 지원만 처리할 수 있습니다.");
    }

    // [C-4 수정] CANCELED도 허용 — Dart 호출 순서: batch.commit(status=CANCELED) 후 CF 호출
    // 따라서 CF 도달 시점에 이미 CANCELED 상태. 본인 확인(callerUid)은 위에서 완료.
    // REJECTED/AUTO_CANCELED는 관리자/시스템 처리 — 본인이 직접 취소한 게 아니므로 패널티 미적용.
    const appStatus = appData.status as string;
    if (!["CONFIRMED", "CONTRACT_PENDING", "CANCELED"].includes(appStatus)) {
      throw new HttpsError(
        "failed-precondition",
        `노쇼 패널티 적용 불가한 상태입니다 (현재: ${appStatus})`
      );
    }
    // [LONGTERM-APPLY] 장기 지원서(활성·취소 모두)에는 지원서 단위 apply 벌점을 주지 않는다. 장기 근무의 노쇼는
    //   근무일마다 자동 노쇼·관리자 노쇼(트리거)가 지원서+KST 근무일 키로 세고, 늦은 확정 취소 벌점은 취소 writer 가 맡는다.
    //   지원서 시작일에 벌점을 더하는 경로를 열지 않는다(교차 감사 X4, 취소된 장기 포함).
    const apWorkDays = appData.workDays as unknown[] | undefined;
    const apWorkEnd = appData.workEndDate as admin.firestore.Timestamp | undefined;
    const apWorkDate = appData.workDate as admin.firestore.Timestamp | undefined;
    const apIsLongTerm = appData.type === "long_term" ||
      (Array.isArray(apWorkDays) && apWorkDays.length > 0) ||
      (apWorkEnd != null && apWorkDate != null && apWorkEnd.toMillis() !== apWorkDate.toMillis());
    if (apIsLongTerm) {
      throw new HttpsError(
        "failed-precondition",
        "장기 근무는 근무일별로만 노쇼가 처리됩니다.",
        {code: "LONG_TERM_APPLY_PENALTY_BLOCKED"}
      );
    }

    // [M-08-FIX] workDate 서버 재검증 — 클라이언트 shouldApplyPenalty 우회 차단
    //   당일 취소(24시간 이내) 여부를 서버 Firestore 데이터 기준으로 재확인
    const workDateTs = appData.workDate as admin.firestore.Timestamp | undefined;
    if (!workDateTs) {
      throw new HttpsError("failed-precondition", "근무 날짜 정보를 찾을 수 없습니다.");
    }
    // [M-02 수정 2026-07-14] Math.abs() 제거 — 미래 근무일에도 패널티 허용하는 방향성 버그 수정
    // 기존 Math.abs(): workDate 이전 48시간(이틀 후 근무)도 조건 통과 → 아직 시작 안 한 근무에 TrustScore 패널티
    // 상한 +48h: 야간근무 익일 종료 네트워크 지연 허용 / 하한 -24h: 당일 취소 판정 여유
    const diffMs = Date.now() - workDateTs.toMillis();
    if (diffMs < -(24 * 60 * 60 * 1000) || diffMs > 48 * 60 * 60 * 1000) {
      throw new HttpsError("failed-precondition", "당일 취소에만 노쇼 패널티가 적용됩니다.");
    }

    const userRef = db.collection("users").doc(userId);

    await db.runTransaction(async (tx) => {
      // [HIGH] 멱등성 가드 — 네트워크 재시도로 noShowCount 중복 증가 차단
      const applyDayKey = srvNoShowDayKey(workDateTs);
      const freshAppSnap = await tx.get(db.collection("applications").doc(applicationId));
      if (srvAlreadyNoShowPenalizedForDay(freshAppSnap.data(), applyDayKey)) return;

      const userSnap = await tx.get(userRef);
      if (!userSnap.exists) return;
      const userData = userSnap.data()!;

      // [NS-LEDGER] 원장에 (지원서·근무일) 고유 엔트리 추가 → count·recent·dates·자동제한 파생.
      const nowTs = admin.firestore.Timestamp.now();
      const applyKey = applyDayKey ? srvLedgerKey(applicationId, applyDayKey) : null;
      const apMig = await srvNsLedgerForWrite(tx, userId, userData); // [NS-LEDGER-MIGRATION]
      const curLedgerAp = apMig.ok ? apMig.ledger : ((userData.noShowPenaltyLedger as Record<string, NsLedgerEntry> | undefined) ?? {});
      const apEntry: NsLedgerEntry = {at: nowTs, source: "apply", day: applyDayKey ?? undefined, applicationId};
      const newLedgerAp: Record<string, NsLedgerEntry> = applyKey ? {...curLedgerAp, [applyKey]: apEntry} : curLedgerAp;
      if (!apMig.ok) {
        srvNsRecordLedgerPending(tx, userId, apMig.reason ?? "UNKNOWN", {cause: "apply", applicationId, day: applyDayKey ?? null, key: applyKey, entry: apEntry});
      } else {
        const updates = srvLedgerUserUpdates(userData, newLedgerAp, "add");
        if (applyKey) updates["noShowPenaltyLedger." + applyKey] = apEntry;
        tx.update(userRef, updates);
      }
      // 멱등성 플래그 기록 + [NOSHOW-OWNER] 명시 소유자(apply) — noshowOff 가 소유자 기록을 보고 되돌림 판정.
      const applyPenaltyMark: Record<string, unknown> = {
        noShowPenaltyAppliedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      if (applyDayKey) {
        applyPenaltyMark["noShowPenaltyDays." + applyDayKey] = admin.firestore.FieldValue.serverTimestamp();
        applyPenaltyMark["noShowPenaltyDayOwner." + applyDayKey] = {k: "apply"};
      }
      tx.update(db.collection("applications").doc(applicationId), applyPenaltyMark);
    });

    return {success: true};
  },
);

// ═══════════════════════════════════════════════════════════
// H-1: 출퇴근/노쇼/리셋/마감취소 CF 이전 (클라이언트 직접 쓰기 제거)
// ═══════════════════════════════════════════════════════════

interface NoShowEntry {
  applicationId: string;
  workDateMs: number;
  userId: string;
  businessName: string;
  workType: string;
  attendanceId?: string;
}

/**
 * [R7-NOSHOW-ADMIN-ELIGIBILITY] 관리자가 **미출근**을 확정할 수 있는 가장 이른 시각.
 *
 *   근로자의 직전 취소 정책(`callableCancelConfirmedApplication`: 예정 시작 5분
 *   **전**부터의 취소를 `SAME_DAY_CANCEL`로 분류하고, `callableApplyNoShowPenalty`가
 *   그 뒤 TrustScore를 매긴다)과 **다른 사건이다.** 그 쪽은 "약속을 스스로 깼다"를
 *   보고, 이 쪽은 "오기로 한 시간에 오지 않았다"를 본다.
 *
 *   앞선 수정은 그 5분 전 기준을 이 경로에 그대로 재사용했다 — 그러면 아직
 *   시작하지도 않은 근무를 관리자가 미출근으로 확정할 수 있다. 사건이 다르므로
 *   기준도 따로 둔다.
 *
 *   기준은 새로 만들지 않고 사업장이 이미 정한 **지각 유예(`lateGrace`)** 를 쓴다.
 *   유예 안에 도착하면 지각조차 아니다 — 그 시간 안에서는 "오지 않았다"가 아직
 *   성립하지 않는다. 규칙은 건별로 해석한다(`srvEffectiveAttendanceRules`:
 *   확정 시 snapshot 우선, 없으면 live 사업장 규칙).
 *
 * @param {number} startMs 예정 시작 절대시각(ms)
 * @param {Record<string, unknown>} rules 이 근무에 적용할 근태 규칙
 * @return {number} 이 시각 이후에만 수동 NO_SHOW 가 가능하다
 */
function srvNoShowJudgeableFromMs(
  startMs: number,
  rules: Record<string, unknown>
): number {
  return startMs + srvAttendancePolicyValue(rules, "lateGrace") * 60000;
}

/**
 * 한 지원서의 그 날 예정 시작 시각을 서버 권위 자료에서 해석한다.
 *
 *   우선순위는 callableCancelConfirmedApplication의 scheduled start resolution과 같다 —
 *   wdId exact match → workDetailId composite exact match. 둘 다 못 맞추면
 *   지원서에 snapshot된 startTime(근로자에게 제시된 그 시간)을 쓴다.
 *   "첫 번째 workDetail" 같은 추측은 하지 않는다.
 *
 * @param {FirebaseFirestore.DocumentData} appData 지원서 데이터
 * @param {number} workDateMs 판정 대상 근무일(KST 자정 ms)
 * @return {Promise<number | null>} 확정 못하면 null
 */
/**
 * [INVITE-START-GUARD] slot 스냅샷 **데이터만** 받는 순수 계산.
 *
 *   읽기를 하지 않으므로 `db.get` 과 `tx.get` 양쪽에서 같은 식을 쓸 수 있다.
 *   초대 수락 guard 는 트랜잭션 안에서 읽어야 해서 분리했다 —
 *   계산식을 두 벌로 만들면 한쪽만 고쳐지는 날이 온다.
 *
 * @param {Record<string, unknown>|undefined} slotData 슬롯 문서 데이터
 * @param {FirebaseFirestore.DocumentData} appData 지원서/초대 데이터
 * @param {number} workDateMs 근무일 KST 자정 instant
 * @return {number|null} 근무 시작 instant(ms). 알 수 없으면 null.
 */
function srvShiftStartFromSlotData(
  slotData: Record<string, unknown> | undefined,
  appData: FirebaseFirestore.DocumentData,
  workDateMs: number
): number | null {
  const wds = (slotData?.["workDetails"] as Array<Record<string, unknown>>
    | undefined) ?? [];
  const appWdId = appData["wdId"] as string | undefined;
  const appWorkDetailId = appData["workDetailId"] as string | undefined;
  let matched: Record<string, unknown> | undefined;
  if (appWdId) matched = wds.find((wd) => wd["wdId"] === appWdId);
  if (!matched && appWorkDetailId) {
    matched = wds.find((wd) =>
      `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}` === appWorkDetailId);
  }
  const fromWd = matched ?
    srvShiftStartMsFrom(workDateMs, matched["startTime"]) : null;
  if (fromWd != null) return fromWd;
  return srvShiftStartMsFrom(workDateMs, appData["startTime"]);
}

async function srvResolveShiftStartMs(
  appData: FirebaseFirestore.DocumentData,
  workDateMs: number
): Promise<number | null> {
  const toId = appData["toId"] as string | undefined;
  const slotId = appData["slotId"] as string | undefined;
  if (toId && slotId) {
    const slotSnap = await db.collection("tos").doc(toId)
      .collection("slots").doc(slotId).get();
    if (slotSnap.exists) {
      return srvShiftStartFromSlotData(slotSnap.data(), appData, workDateMs);
    }
  }
  return srvShiftStartMsFrom(workDateMs, appData["startTime"]);
}

// 노쇼 배치 처리 — 관리자가 미출근 근무자를 일괄 노쇼로 표시
export const callableBatchSetNoShow = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, entries} = request.data as {businessId: string; entries: NoShowEntry[]};
    if (!businessId || !Array.isArray(entries) || entries.length === 0) {
      throw new HttpsError("invalid-argument", "businessId와 entries가 필요합니다.");
    }
    if (entries.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200건까지 처리 가능합니다.");
    }

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    // [SUBADMIN-PERM-03] 서브어드민 canManageWorkers 세부 권한 검증
    const {bizData: nsBizData} = await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});

    const now = admin.firestore.FieldValue.serverTimestamp();
    const skippedSet = new Set<string>();
    // [12-06 FSM P11 · 판정 FSM_policy_bundle_decision_1 P11] 건너뛴 이유(추가 필드 skippedReasons) — 앱이 이유를 추측하지 않게.
    const skippedReasons: Record<string, string> = {};
    const skip = (id: string, why: string): void => { skippedSet.add(id); skippedReasons[id] = why; };
    // [판정294 F294-NOSHOW-01] 결과는 resolvedId(근태 id) 하나에 하나 — 처리(processed)와 건너뜀(skipped)이 겹치지 않는다.
    const processedSet = new Set<string>();
    // [판정294] 같은 근태(resolvedId)를 가리키는 항목이 여럿이면:
    //   · 내용(applicationId · workDateMs · userId · businessName · workType · attendanceId)이 같으면 첫 항목 하나로 합친다(같은 뜻).
    //   · 내용이 다르면 어느 쪽이 맞는지 서버가 정할 수 없다 — 요청 전체를 쓰기 전에 거절한다(NOSHOW_ENTRY_CONFLICT).
    const nsEntries: NoShowEntry[] = [];
    {
      const seen = new Map<string, string>();
      for (const e of entries as unknown[]) {
        if (!e || typeof e !== "object") throw new HttpsError("invalid-argument", "entries 형식이 올바르지 않습니다.");
        const en = e as NoShowEntry;
        const ds = kstYmdCompact(Number(en.workDateMs));
        const rid = en.attendanceId ?? `${en.applicationId}_${ds}`;
        const sig = JSON.stringify([en.applicationId ?? null, en.workDateMs ?? null, en.userId ?? null,
          en.businessName ?? null, en.workType ?? null, en.attendanceId ?? null]);
        const prev = seen.get(rid);
        if (prev === undefined) { seen.set(rid, sig); nsEntries.push(en); continue; }
        if (prev !== sig) {
          throw new HttpsError("invalid-argument", "같은 출근기록을 가리키는 항목의 내용이 서로 다릅니다. 한 번씩만 보내 주세요.",
            {code: "NOSHOW_ENTRY_CONFLICT", attendanceId: rid});
        }
      }
    }

    // [BATCH-RACE-FIX] TOCTOU 방지 — 항목별 개별 트랜잭션 사용
    // [PERF-2026-07-16] 순차 → chunk-20 병렬 트랜잭션
    // 각 트랜잭션: 최대 2 reads + 1 write = 3 ops → chunk-20 최대 60 ops(한도 500 이내)
    const CHUNK_NS = 20;
    for (let ci = 0; ci < nsEntries.length; ci += CHUNK_NS) {
      const chunk = nsEntries.slice(ci, ci + CHUNK_NS);
      await Promise.allSettled(
        chunk.map(async (entry) => {
      const {applicationId, workDateMs, userId, businessName, workType, attendanceId} = entry;
      const dateStr = kstYmdCompact(workDateMs);
      const resolvedId = attendanceId ?? `${applicationId}_${dateStr}`;
      const ref = db.collection("attendance").doc(resolvedId);
      const yearMonth = kstYearMonthLoose(workDateMs);

      // [NS-02-FIX] 미래 날짜 NO_SHOW 선제 생성 차단 — 오늘 KST 00:00 이후 날짜 skip
      const todayKSTStartMs = kstDayStartMs(Date.now());
      if (workDateMs > todayKSTStartMs) {
        skip(resolvedId, "before_judgeable");
        return undefined;
      }

      // [R7-NOSHOW-ADMIN-ELIGIBILITY] 아직 오지 않은 근무는 미출근이 아니다.
      //
      //   위의 날짜 guard는 **날짜**만 본다. 클라이언트의 노쇼 칩 노출 조건도
      //   `!_kstDay.isAfter(_todayKst)`로 날짜 단위였다. 그래서 근무일 00:00
      //   이후면 시작 전에도 노쇼를 확정할 수 있었다 — DEV 실측에서 23:50~23:59
      //   근무를 23:01에 NO_SHOW + finalWage 0으로 썼다(49분 전).
      //
      //   판정 시각은 `srvNoShowJudgeableFromMs` 한 곳에 있다 — 예정 시작 +
      //   사업장 지각 유예. 근로자 직전 취소의 5분 전 기준과는 다른 사건이므로
      //   그 값을 빌려 쓰지 않는다. 자동 노쇼(processAutoNoShow)는 06:00에
      //   전날만 훑으므로 처음부터 이 경계 안에 있었다 — 수동 경로만 밖에 있었다.
      //
      //   판정은 쓰기 전에 끝낸다. 시작 시각을 **확정할 수 없으면 처리하지
      //   않는다**(skip) — 모르는 시각을 유효하다고 보면 이 경계가 추측 위에
      //   서게 되고, 그 대가는 근로자의 급여 0·신뢰도·좌석이다. 배치의 나머지
      //   정상 항목은 계속 처리한다. 그런 기록은 다음날 06:00 자동 노쇼가
      //   같은 결과를 만든다(그 경로는 시작 시각을 요구하지 않는다).
      {
        let gateStartMs: number | null = null;
        let gateFrom: number | null = null;
        try {
          const gateAppSnap = applicationId ?
            await db.collection("applications").doc(applicationId).get() : null;
          if (gateAppSnap && gateAppSnap.exists) {
            const gateAppData = gateAppSnap.data()!;
            gateStartMs = await srvResolveShiftStartMs(gateAppData, workDateMs);
            if (gateStartMs != null) {
              gateFrom = srvNoShowJudgeableFromMs(
                gateStartMs,
                srvEffectiveAttendanceRules(gateAppData, nsBizData) as
                  Record<string, unknown>);
            }
          }
        } catch (gateErr) {
          console.warn("[batchSetNoShow] 시작 시각 확인 실패:", gateErr);
        }
        if (gateFrom == null || Date.now() < gateFrom) {
          skip(resolvedId, gateFrom == null ? "start_unknown" : "before_judgeable");
          console.warn("[batchSetNoShow] 미출근 확정 불가:", JSON.stringify({
            event: gateFrom == null ?
              "noShowStartTimeUnknown" : "noShowBeforeJudgeable",
            applicationId,
            businessId,
            startAtKst: gateStartMs != null ?
              kstWallIso(gateStartMs) : null,
            judgeableFromKst: gateFrom != null ?
              kstWallIso(gateFrom) : null,
            nowKst: kstWallIso(Date.now()),
          }));
          return undefined;
        }
      }

      // [판정294] 거래 재시도마다 이 시도의 결과만 남긴다(예전: 앞 시도의 건너뜀이 성공 시도 뒤에도 남았다).
      let txSkip: string | false = false;
      try {
        await db.runTransaction(async (tx) => {
          txSkip = false;
          const snap = await tx.get(ref);
          // [NS-01-FIX] calculated/confirmed 임금 0원 덮어쓰기 차단 — transferred·confirmed·calculated는 보호
          // [12-06 FSM P11] 보호 대상 중 이미 노쇼인 근태 = 멱등 — '급여 보호'와 구별해 이유만 돌려준다(건너뛰는 조건은 그대로).
          if (snap.exists && ["transferred", "confirmed", "calculated"].includes(snap.data()!.wageStatus as string)) {
            txSkip = snap.data()!.status === "NO_SHOW" ? "already_no_show" : "wage_locked";
            return;
          }
          // [CF-MED-3-FIX] 이미 출근 기록(checkIn)이 있는 문서를 NO_SHOW로 오염 방지
          // merge:true 사용 시 checkIn/checkOut/workHours가 남아있는 채로 status:NO_SHOW/wageStatus:confirmed 모순 문서 생성 가능
          // [NO_SHOW-FIX] attendanceId 경로도 동일 가드 적용 — 명시적 ID 전달 시에도 실제 checkIn 존재 여부 확인
          if (snap.exists && snap.data()!.checkIn != null) {
            txSkip = "checked_in";
            return;
          }

          // [L3-FIX] 신규 노쇼 생성 시 applicationId → userId 교차검증 (트랜잭션 내 원자적 검증)
          // [M-1 수정 2026-07-15] applicationId.businessId 교차검증 추가
          //   기존 [L-01 특이사항]: 악의적 관리자(A)가 타 사업장 applicationId + 자신의 businessId 조합 시
          //   허위 NO_SHOW 레코드 생성 가능 → onAttendanceWageStatusChanged가 해당 근로자 trustScore 패널티 부과
          if (!attendanceId) {
            const appSnap = await tx.get(db.collection("applications").doc(applicationId));
            if (!appSnap.exists || appSnap.data()!.uid !== userId) {
              txSkip = "not_eligible";
              return;
            }
            if (appSnap.data()!.businessId !== businessId) {
              txSkip = "not_eligible";
              return;
            }
            // [5A.1-P1-WF-05] wrong-date guard: Application canonical 근무일과 비교
            // future guard는 상단 NS-02-FIX에서 이미 처리됨 — wrong-date 추가 차단
            const nsWorkCtx = await _resolveAttendanceWorkContext(workDateMs, appSnap.data()!, db);
            if (!nsWorkCtx.valid) {
              console.warn(`노쇼 처리 건너뜀 — 유효하지 않은 근무 컨텍스트 (${applicationId}): ${nsWorkCtx.reason}`);
              txSkip = "not_eligible";
              return;
            }
          }

          if (attendanceId) {
            // [H-01 수정 2026-07-14] businessId 교차검증 — attendanceId 경로에서 타 사업장 레코드 접근 차단
            // 호출자가 bizA 관리자여도 bizB의 attendanceId를 알면 해당 레코드 finalWage를 0으로 덮어쓸 수 있었음
            if (!snap.exists || snap.data()!.businessId !== businessId) {
              txSkip = "not_eligible";
              return;
            }
            // [9868 · SERVER-MERGE-1 §3차] 근태 id 경로도 근무일 판정 — 장기 비근무일(휴무·퇴사 뒤·요일 밖)·단기 휴무일에는
            //   노쇼를 만들지 않는다. DEV 10-23 BatchSetNoShow(lib b081e097) 변경을 옮겼다.
            {
              const idAppId = snap.data()!.applicationId as string | undefined;
              const idWorkDate = snap.data()!.workDate as admin.firestore.Timestamp | undefined;
              const idAppSnap = idAppId ? await tx.get(db.collection("applications").doc(idAppId)) : null;
              if (!idAppSnap || !idAppSnap.exists || !idWorkDate) {
                txSkip = "not_eligible";
                return;
              }
              const idApp = idAppSnap.data()!;
              const idDay = idWorkDate.toDate();
              // [AUD-1 A10] 판정 시각 gate 를 **저장된** workDate·지원서로 다시 계산한다(거래 안). 예전: 위 gate 는 클라
              //   workDateMs 로 계산돼, 오늘(시작 전) 근태 id + workDateMs=어제를 보내면 시작 전 노쇼 0원이 됐다.
              //   클라 applicationId 가 있으면 저장값과 같아야 한다.
              if (applicationId && applicationId !== idAppId) { txSkip = "not_eligible"; return; }
              // [N7S · D296-ATT-01] 요청 근무일과 문서 근무일이 다르면 건너뛴다(오늘 행 조작이 다른 날 근태에 닿지 않게).
              if (srvKstDateNum(new Date(workDateMs)) !== srvKstDateNum(idDay)) { txSkip = "not_eligible"; return; }
              {
                if (idWorkDate.toMillis() > kstDayStartMs(Date.now())) { txSkip = "before_judgeable"; return; }
                const sStart = await srvResolveShiftStartMs(idApp, idWorkDate.toMillis());
                const sFrom = sStart == null ? null : srvNoShowJudgeableFromMs(sStart,
                  srvEffectiveAttendanceRules(idApp, nsBizData) as Record<string, unknown>);
                if (sFrom == null || Date.now() < sFrom) {
                  console.warn(`[batchSetNoShow] 미출근 확정 불가(근태 id 경로 · 저장 근무일 기준): ${resolvedId}`);
                  txSkip = "before_judgeable";
                  return;
                }
              }
              const idReason = idApp.type === "long_term" ?
                (srvLongTermEligibleOnDay(idApp, srvKstDateNum(idDay), srvKstWeekdayKo(idDay)).eligible ? null : "not_work_day") :
                (Array.isArray(idApp.leaveDates) && (idApp.leaveDates as admin.firestore.Timestamp[]).some((t) =>
                  srvKstDateNum(t.toDate()) === srvKstDateNum(idDay)) ? "leave_date" : null);
              if (idReason) {
                console.warn(`노쇼 처리 건너뜀 — 근무일 아님(근태 id 경로, ${resolvedId}): ${idReason}`);
                txSkip = "not_work_day";
                return;
              }
            }
            // [M-01 수정 2026-07-14] yearMonth를 서버 workDate에서 재파생 — 클라이언트 workDateMs 오염 방지
            // 기존: 클라이언트 workDateMs 기반 yearMonth → daily_auto_8 계산 오판 가능
            const serverWorkDate = snap.data()!.workDate as admin.firestore.Timestamp | undefined;
            const serverYearMonth = serverWorkDate
              ? kstYearMonthLoose(serverWorkDate.toMillis())
              : yearMonth; // workDate 없는 레코드(비정상 데이터) 폴백
            tx.update(ref, {
              status: "NO_SHOW",
              yearMonth: serverYearMonth,
              wageStatus: "confirmed",
              finalWage: 0,
              updatedAt: now,
            });
          } else {
            tx.set(ref, {
              applicationId,
              userId,
              businessId,
              businessName,
              workDate: admin.firestore.Timestamp.fromMillis(workDateMs),
              yearMonth,
              workType,
              status: "NO_SHOW",
              wageStatus: "confirmed",
              finalWage: 0,
              isModified: false,
              modifyRequested: false,
              createdAt: now,
              updatedAt: now,
            }, {merge: true});
          }
        });
        if (txSkip) skip(resolvedId, txSkip);
        else processedSet.add(resolvedId);
      } catch (e) {
        skip(resolvedId, "error");
      }
        }) // chunk.map async entry
      ); // Promise.allSettled
    } // for ci chunk loop

    const skipped = Array.from(skippedSet).filter((id) => !processedSet.has(id));
    const reasons: Record<string, string> = {};
    for (const id of skipped) reasons[id] = skippedReasons[id] ?? "error";
    return {success: true, processed: processedSet.size, skipped, skippedReasons: reasons};
  }
);

// ── callableReleaseNoshowSeat ───────────────────────────────────────────
// [R5.1] NO_SHOW된 확정 지원서의 모집 정원을 반납하여 당일 대체충원을 허용.
//
// 설계 원칙:
//  - status 변경 금지 (NO_SHOW 이력 보존) — application.status = CONFIRMED 유지
//  - staffingReleasedAt 마커로 "정원 미소모" 표시
//  - [SYSTEM-INTEGRATION-CROSS-SLICE-1] 이 자리의 원래 설계는
//    "status가 안 바뀌니 syncTOStats가 발동하지 않는다 → 수동 감소 안전"이었다.
//    그 말은 **이 지원서 자신의 write**에 대해서만 맞다. 같은 공고에 다른
//    지원서가 하나라도 쓰이면(대체 인력 초대가 바로 그것이다) 재계산이 돌고,
//    재계산은 status만 세므로 반납한 좌석을 다시 占有로 되돌렸다.
//    실측: 반납 직후 1/2 → 대체 초대 직후 2/2 → 대체 인력 수락 400.
//    [CROSS-SLICE-1A] 그래서 재계산(_syncTOCounters)이 확정 지원서를 직접 읽고
//    staffingReleasedAt이 있는 것을 빼고 센다. 표식은 이 필드 하나다 —
//    불리언을 따로 두면 그 필드가 없는 기존 반납 문서가 다시 좌석으로 세어진다.
//  - 단기/Flex TO 전용 (applicationType != 'long_term' 검증)
//  - TO.status: syncTOStats가 발동하지 않으므로 FULL → ACTIVE 전환을 명시적으로 처리
export const callableReleaseNoshowSeat = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId} = request.data as {applicationId: string};
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");


    // ── Step 1: Application 조회 ──────────────────────────────
    const appRef = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) {
      throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    }
    const appData = appSnap.data()!;
    const appBusinessId = appData.businessId as string | undefined;
    if (!appBusinessId) throw new HttpsError("internal", "지원서에 businessId가 없습니다.");

    // ── Step 2: 권한 검증 (assertBizAdmin + canManageTo) ─────
    await authorizeBusiness(callerUid, appBusinessId, {perm: "canManageTo"});

    // ── Step 3: 비즈니스 로직 검증 (TX 밖) ──────────────────
    // 멱등: 이미 반납된 경우 already-exists 반환 (클라이언트는 성공 처리)
    if (appData.staffingReleasedAt != null) {
      return {alreadyReleased: true, toId: appData.toId};
    }

    // 단기 전용 (장기 지원서는 이 기능 대상 아님)
    const appType = appData.type as string | undefined;
    if (appType === "long_term") {
      throw new HttpsError("failed-precondition", "장기 근무 지원서는 대체충원 좌석 반납 대상이 아닙니다.");
    }

    // [PREDEVICE-PAST-REPLACEMENT] 이미 지난 근무는 대체충원 대상이 아니다.
    //
    //   자동 노쇼는 06:00에 "어제" 근무를 NO_SHOW로 기록한다. 그 기록은 좌석을
    //   반납하지 않으므로 staffingReleasedAt이 비어 있고, 다른 조건(단기·확정·
    //   NO_SHOW 기록 존재)은 모두 만족한다. 날짜를 보지 않으면 끝난 근무의
    //   좌석이 반납되면서 totalConfirmed가 줄고 FULL이 ACTIVE로 돌아간다 —
    //   이미 지나간 날짜에 대해 다시 사람을 구하는 상태가 만들어진다.
    //
    //   근태 화면은 이미 당일 게이트를 갖고 있었지만 지원자 화면에는 없었고,
    //   근무 탭이 과거 날짜로 그 화면을 연다. UI 한쪽만 막는 것으로는 부족하다.
    //   과거 NO_SHOW 기록 자체는 그대로 보인다 — 막는 것은 action뿐이다.
    //
    //   조건은 "오늘"이다. 이 기능의 뜻이 "오늘 빈 좌석을 오늘 메운다"이고,
    //   두 client 화면도 같은 식을 쓴다. 미래 날짜는 애초에 NO_SHOW가 될 수
    //   없다 — NO_SHOW를 쓰는 writer는 둘뿐이고(callableBatchSetNoShow는
    //   [NS-02-FIX]로 미래를 skip, processAutoNoShow는 어제만 훑는다),
    //   그래서 미래를 허용해 둘 이유가 없다. 과거만 막고 미래를 열어 두면
    //   같은 action의 권위 판정이 화면과 서버에서 갈린다.
    {
      const relWorkDateTs = appData.workDate as admin.firestore.Timestamp | undefined;
      if (relWorkDateTs) {
        const todayKstStartMs = kstDayStartMs(Date.now());
        const wdKstStartMs = kstDayStartMs(relWorkDateTs.toMillis());
        if (wdKstStartMs !== todayKstStartMs) {
          throw new HttpsError(
            "failed-precondition",
            wdKstStartMs < todayKstStartMs ?
              "이미 지난 근무는 대체 인력을 충원할 수 없습니다." :
              "당일 근무만 대체 인력을 충원할 수 있습니다."
          );
        }
      }
    }

    // CONFIRMED_STATUSES 검증
    const appStatus = appData.status as string | undefined;
    if (!appStatus || !CONFIRMED_STATUSES.includes(appStatus)) {
      throw new HttpsError("failed-precondition", "확정된 지원서만 좌석 반납이 가능합니다.");
    }

    // NO_SHOW attendance 검증 — applicationId로 조회
    const noShowAttSnap = await db.collection("attendance")
      .where("applicationId", "==", applicationId)
      .where("status", "==", "NO_SHOW")
      .limit(1)
      .get();
    if (noShowAttSnap.empty) {
      throw new HttpsError("failed-precondition", "NO_SHOW 출근 기록이 없는 지원서입니다.");
    }

    // [R5.3E.1] 실제로 출근한 사람의 자리를 반납하지 않는다.
    //
    //   좌석 반납은 status를 바꾸지 않고 정원만 되돌린다 — 실근무자에게
    //   적용되면 그 사람은 여전히 CONFIRMED인데 자리는 비어 있어 대체
    //   인력이 들어오고, 같은 자리에 두 명이 근무한 기록이 남는다.
    //
    //   NO_SHOW 기록 요구가 이미 대부분을 막는다(callableBatchSetNoShow는
    //   checkIn이 있는 문서를 skip한다). 그래도 판정을 여기 명시한다 —
    //   NO_SHOW 기록의 존재는 "다른 row에 실근무가 없다"는 뜻이 아니고,
    //   무엇보다 이 경계의 정의가 writer마다 달라지면 안 된다.
    const releaseWorkRefs = await srvActualWorkAttendanceRefs(applicationId, appData);
    {
      const preVerdict = await srvHasActualWorkStarted(applicationId, appData);
      if (preVerdict.started) {
        throw new HttpsError(
          "failed-precondition",
          "이미 근무가 시작된 건은 좌석을 반납할 수 없습니다."
        );
      }
    }

    // ── Step 4: 참조 준비 ────────────────────────────────────
    const releaseToId = appData.toId as string | undefined;
    const releaseSlotId = (appData.slotId as string | undefined) ?? null;
    const releaseWdId = appData.wdId as string | undefined;
    const releaseToRef = releaseToId ? db.collection("tos").doc(releaseToId) : null;
    const releaseSlotRef = (releaseToId && releaseSlotId)
      ? db.collection("tos").doc(releaseToId).collection("slots").doc(releaseSlotId)
      : null;

    // [SYSTEM-INTEGRATION-CROSS-SLICE-1] 모집이 종료된 자리는 반납하지 않는다.
    //
    //   이 기능의 뜻은 "빈 자리를 오늘 안에 다시 채운다"이다. 그런데 날짜가
    //   마감돼 있으면 그 자리는 채울 수 없다 — 지원도(callableApplyToTO),
    //   초대도(callableInviteWorker), 초대 수락도(callableAcceptTOInvitation)
    //   전부 마감을 보고 거절한다. 반납만 보지 않았다.
    //
    //   실측한 결과: 오늘 날짜만 마감한 다중 날짜 공고에서 반납이 통과했고
    //   TO가 FULL에서 ACTIVE로 되살아났다. 그 날짜는 여전히 closed여서
    //   "모집 중인데 1명 부족, 그런데 아무도 넣을 수 없는" 상태가 됐다.
    //
    //   마감의 뜻을 여기서 새로 정하는 것이 아니라, 이미 있는 뜻을 빠져 있던
    //   한 곳에 적용한다. 되돌리는 길은 재오픈이고, 메시지로 그것을 알린다.
    //   NO_SHOW 기록은 건드리지 않는다 — 막는 것은 action뿐이다.
    if (releaseSlotRef) {
      const relSlotPre = await releaseSlotRef.get();
      const relSlotPreData = relSlotPre.data();
      if (relSlotPreData &&
        (relSlotPreData["isManualClosed"] === true ||
          relSlotPreData["status"] === "closed")) {
        throw new HttpsError(
          "failed-precondition",
          "종료된 근무일입니다. 대체 인력을 충원하려면 먼저 날짜를 재오픈해주세요.");
      }
    }
    if (releaseToRef) {
      const relToPre = await releaseToRef.get();
      const relToStatus = relToPre.data()?.["status"] as string | undefined;
      if (relToPre.data()?.["isManualClosed"] === true ||
        ["CLOSED", "POSTING_EXPIRED", "DELETED"].includes(relToStatus ?? "")) {
        throw new HttpsError(
          "failed-precondition",
          "종료된 공고입니다. 대체 인력을 충원하려면 먼저 공고를 재오픈해주세요.");
      }
    }

    // ── Step 5: 단일 TX ──────────────────────────────────────
    await db.runTransaction(async (tx) => {
      // 동일 Promise.all reads-before-writes
      const [releaseToSnap, releaseSlotSnap] = await Promise.all([
        releaseToRef ? tx.get(releaseToRef) : Promise.resolve(null as admin.firestore.DocumentSnapshot | null),
        releaseSlotRef ? tx.get(releaseSlotRef) : Promise.resolve(null as admin.firestore.DocumentSnapshot | null),
      ]);

      // [SEAT-IDEMPOTENT] 사전 확인 뒤 취소·리컨펌 거절 등이 먼저 좌석을 돌려줬으면 반납하지 않는다.
      const releaseAppFresh = (await tx.get(appRef)).data();
      if (!releaseAppFresh ||
          !CONFIRMED_STATUSES.includes((releaseAppFresh.status as string | undefined) ?? "") ||
          releaseAppFresh.staffingReleasedAt != null || releaseAppFresh.confirmedDecrementedAt != null) {
        throw new HttpsError(
          "failed-precondition",
          "이미 좌석이 반납되었거나 확정 상태가 아닌 지원서입니다.",
          {code: "SEAT_ALREADY_RELEASED"}
        );
      }

      // [R5.3E.1] release ‖ check-in canonical winner — cancel과 동일 규칙.
      await srvAssertNoActualWorkInTx(
        tx, releaseWorkRefs,
        "이미 근무가 시작된 건은 좌석을 반납할 수 없습니다."
      );

      const now = admin.firestore.FieldValue.serverTimestamp();

      // 5-a. Application에 좌석 반납 마커
      // [CROSS-SLICE-1A] 반납 표식은 staffingReleasedAt 하나다.
      //   불리언을 따로 두면 그 필드가 없는 기존 반납 문서가 재계산에서
      //   빠져 다시 좌석으로 세어진다 — 표식이 둘이면 정의가 둘이 된다.
      tx.update(appRef, {
        staffingReleasedAt: now,
        staffingReleaseReason: "NO_SHOW",
        updatedAt: now,
      });

      // 5-b. TO.totalConfirmed 감소 + FULL→ACTIVE 상태 전환
      if (releaseToRef && releaseToSnap && releaseToSnap.exists) {
        const toData = releaseToSnap.data()!;
        const currentTotalConfirmed = (toData.totalConfirmed as number) ?? 0;
        const totalRequired = (toData.totalRequired as number) ?? 0;
        const toUpdate: Record<string, unknown> = {};
        if (currentTotalConfirmed > 0) {
          toUpdate.totalConfirmed = admin.firestore.FieldValue.increment(-1);
        }
        // syncTOStats가 발동하지 않으므로 FULL→ACTIVE 전환 명시적 처리
        // 감소 후 totalConfirmed-1 < totalRequired 이면 더 이상 FULL 아님
        const toStatus = toData.status as string | undefined;
        if (toStatus === "FULL" && totalRequired > 0 && currentTotalConfirmed - 1 < totalRequired) {
          toUpdate.status = "ACTIVE";
        }
        if (Object.keys(toUpdate).length > 0) {
          tx.update(releaseToRef, toUpdate);
        }
      }

      // 5-c. slot.confirmedCount + workDetailCounts.{wdId}.confirmedCount 감소
      if (releaseSlotRef && releaseSlotSnap && releaseSlotSnap.exists) {
        const slotData = releaseSlotSnap.data()!;
        const slotConfirmedCount = (slotData.confirmedCount as number) ?? 0;
        if (slotConfirmedCount > 0) {
          const slotUpdate: Record<string, unknown> = {
            confirmedCount: admin.firestore.FieldValue.increment(-1),
          };
          // [Phase 8.1E.2D] new-schema guard: workDetailCounts 존재 + wdId 있을 때만 감소
          if (releaseWdId && slotData.workDetailCounts != null) {
            const wdcEntry = (slotData.workDetailCounts as Record<string, unknown>)[releaseWdId] as Record<string, unknown> | undefined;
            const wdcConfirmedCount = wdcEntry ? ((wdcEntry.confirmedCount as number) ?? 0) : 0;
            if (wdcConfirmedCount > 0) {
              slotUpdate[`workDetailCounts.${releaseWdId}.confirmedCount`] = admin.firestore.FieldValue.increment(-1);
            }
          }
          tx.update(releaseSlotRef, slotUpdate);
        }
      }
    });

    return {success: true, toId: releaseToId};
  }
);

// 노쇼 배치 취소 — wageTransferred 상태는 취소 불가
export const callableBatchCancelNoShow = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, attendanceIds} = request.data as {businessId: string; attendanceIds: string[]};
    if (!businessId || !Array.isArray(attendanceIds) || attendanceIds.length === 0) {
      throw new HttpsError("invalid-argument", "businessId와 attendanceIds가 필요합니다.");
    }
    if (attendanceIds.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200건까지 처리 가능합니다.");
    }
    // [판정293] 입력 고유화 — 같은 근태 두 번이면 좌석이 두 번 복원됐다.
    const cnIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    // [PERM-WORKERS-01] 서브어드민 canManageWorkers 세부 권한 검증 — callableBatchSetNoShow와 대칭

    const now = admin.firestore.FieldValue.serverTimestamp();

    // [판정294 F294-NOSHOW-01] 효과와 응답을 **최종 거래 시도**에서 정한다.
    //   · 근태 취소 대상 = 거래 안에서 지금 NO_SHOW · 같은 사업장 · 미이체인 근태(없는 근태는 skipped)
    //   · 좌석 복원 = 이번 거래에서 **실제로 취소한 근태**의 지원서만 · 지원서당 1회 · 지원서 표식은 거래 안 fresh 값으로
    //     (예전: 거래 밖에서 미리 모은 지원서로 복원했다 — 거래에서 취소가 건너뛰어진 근태의 좌석도 되돌릴 수 있었다)
    //   · processed/skipped 는 거래 재시도마다 새로 만들고 서로 겹치지 않는다(합 = 고유 입력 수).
    let cnProcessed: string[] = [];
    let cnSkipped: string[] = [];
    // [12-06 FSM P11] 건너뛴 이유(추가 필드) — 거래 재시도마다 새로.
    let cnReasons: Record<string, string> = {};
    const cnSkip = (id: string, why: string): void => { cnSkipped.push(id); cnReasons[id] = why; };
    await db.runTransaction(async (tx) => {
      cnProcessed = [];
      cnSkipped = [];
      cnReasons = {};
      const snaps = await Promise.all(
        cnIds.map((id) => tx.get(db.collection("attendance").doc(id)))
      );
      const toCancel: FirebaseFirestore.DocumentSnapshot[] = [];
      for (const snap of snaps) {
        if (!snap.exists) { cnSkip(snap.id, "not_found"); continue; }
        const data = snap.data()!;
        if (data.businessId !== businessId) { cnSkip(snap.id, "not_eligible"); continue; }
        if (data.wageStatus === "transferred") { cnSkip(snap.id, "wage_locked"); continue; }
        // [CF-HIGH-2-FIX] NO_SHOW 레코드만 처리 — 정규 confirmed 근태(status != NO_SHOW) 보호
        if (data.status !== "NO_SHOW") { cnSkip(snap.id, "not_no_show"); continue; }
        toCancel.push(snap);
      }
      // 좌석 복원 판정 — 실제 취소하는 근태의 지원서(고유) · 거래 안 fresh
      const cnAppIds = Array.from(new Set(toCancel
        .map((s) => s.get("applicationId") as string | undefined)
        .filter((x): x is string => typeof x === "string" && x.length > 0 && !x.includes("/"))));
      const cnAppSnaps = cnAppIds.length > 0 ?
        await tx.getAll(...cnAppIds.map((id) => db.collection("applications").doc(id))) : [];
      const restoreApps = cnAppSnaps.filter((a) => {
        if (!a.exists) return false;
        const ad = a.data()!;
        // [SEAT-IDEMPOTENT] 아직 확정이고 반납만 된 지원서만 좌석을 되돌린다.
        return ad.staffingReleasedAt != null && ad.confirmedDecrementedAt == null &&
          CONFIRMED_STATUSES.includes((ad.status as string | undefined) ?? "") &&
          ad.businessId === businessId;
      });
      const counterRefs = new Map<string, FirebaseFirestore.DocumentReference>();
      for (const a of restoreApps) {
        const ad = a.data()!;
        const tId = ad.toId as string | undefined;
        if (!tId) continue;
        counterRefs.set(`tos/${tId}`, db.collection("tos").doc(tId));
        const sId = ad.slotId as string | undefined;
        if (sId) counterRefs.set(`tos/${tId}/slots/${sId}`, db.collection("tos").doc(tId).collection("slots").doc(sId));
      }
      const counterSnaps = counterRefs.size > 0 ? await tx.getAll(...counterRefs.values()) : [];
      const counterByPath = new Map<string, FirebaseFirestore.DocumentSnapshot>();
      for (const c of counterSnaps) counterByPath.set(c.ref.path, c);

      // ── 쓰기(읽기 끝난 뒤) ──
      for (const snap of toCancel) {
        tx.update(snap.ref, {
          status: admin.firestore.FieldValue.delete(),
          wageStatus: "pending",
          wageDetail: admin.firestore.FieldValue.delete(),
          finalWage: admin.firestore.FieldValue.delete(),
          yearMonth: admin.firestore.FieldValue.delete(),
          updatedAt: now,
        });
        cnProcessed.push(snap.id);
      }
      // [R5.1.1 GAP-A+B] staffingReleasedAt 마커 삭제 + 카운터 +1 (Case F/G 공통 · predicate-counter parity §21)
      //   같은 공고/슬롯의 여러 지원서는 한 번에 더한다.
      const toDelta = new Map<string, number>();
      const slotDelta = new Map<string, {n: number; wd: Map<string, number>; hasWdc: boolean}>();
      for (const a of restoreApps) {
        const ad = a.data()!;
        tx.update(a.ref, {
          staffingReleasedAt: admin.firestore.FieldValue.delete(),
          // [CROSS-SLICE-1A] 한동안 함께 쓰던 불리언 표식이 남아 있을 수 있다.
          staffingReleased: admin.firestore.FieldValue.delete(),
          staffingReleaseReason: admin.firestore.FieldValue.delete(),
          updatedAt: now,
        });
        const tId = ad.toId as string | undefined;
        if (!tId) continue;
        const sId = ad.slotId as string | undefined;
        const toPath = `tos/${tId}`;
        if (counterByPath.get(toPath)?.exists) toDelta.set(toPath, (toDelta.get(toPath) ?? 0) + 1);
        if (sId) {
          const slotPath = `tos/${tId}/slots/${sId}`;
          const ss = counterByPath.get(slotPath);
          if (ss?.exists) {
            const cur = slotDelta.get(slotPath) ?? {n: 0, wd: new Map<string, number>(), hasWdc: ss.get("workDetailCounts") != null};
            cur.n++;
            const wdId = ad.wdId as string | undefined;
            if (wdId) cur.wd.set(wdId, (cur.wd.get(wdId) ?? 0) + 1);
            slotDelta.set(slotPath, cur);
          }
        }
        console.log(`[R5.1.1] correction appId=${a.id} wdId=${(ad.wdId as string | undefined) ?? "none"} → +1`);
      }
      for (const [path, n] of toDelta) {
        const ts = counterByPath.get(path)!;
        const toData = ts.data()!;
        const toUpdate: Record<string, unknown> = {totalConfirmed: admin.firestore.FieldValue.increment(n)};
        // [INVITE-CAPACITY] 슬롯 공고는 합계로 FULL 을 쓰지 않는다 — 슬롯 없는 공고만 여기서 쓴다.
        const slotless = !restoreApps.some((a) => `tos/${a.get("toId")}` === path && a.get("slotId"));
        const totalRequired = (toData.totalRequired as number) ?? 0;
        const totalConfirmed = (toData.totalConfirmed as number) ?? 0;
        if (slotless && totalRequired > 0 && totalConfirmed + n >= totalRequired) toUpdate.status = "FULL";
        tx.update(ts.ref, toUpdate);
      }
      for (const [path, sd] of slotDelta) {
        const slotUpdate: Record<string, unknown> = {confirmedCount: admin.firestore.FieldValue.increment(sd.n)};
        // [Phase 8.1E.2D] new-schema guard — wdId + workDetailCounts 존재 시만 wdCount +1
        if (sd.hasWdc) {
          for (const [wdId, k] of sd.wd) {
            slotUpdate[`workDetailCounts.${wdId}.confirmedCount`] = admin.firestore.FieldValue.increment(k);
          }
        }
        tx.update(counterByPath.get(path)!.ref, slotUpdate);
      }
    });
    return {success: true, processed: cnProcessed.length, skipped: cnSkipped, skippedReasons: cnReasons};
  }
);
