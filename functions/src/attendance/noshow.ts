// attendance/noshow.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentUpdated, onDocumentWritten} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {_resolveAttendanceWorkContext} from "./shared";
import {srvIsLongTermApplication, srvLongTermEligibleOnDay} from "../common/application";
import {onCall} from "../common/callable";
import {srvEventDocRef} from "../common/errors";
import {db} from "../common/firebase";
import {
  SRV_PERMANENT_RESTRICTION_MS,
  srvDeriveFromLedger,
  srvEffectiveRestriction,
  srvIsPermanentRestrictionMs,
  srvLedgerKey,
  srvLedgerUserUpdates,
  srvNsLedgerForWrite,
  srvNsMsList,
  srvNsRecordLedgerPending,
  srvReadRestrictionParts,
  srvRestrictionUpdates,
} from "../common/noshow";
import type {NsLedgerEntry, RestrictionParts} from "../common/noshow";
import {kstYmdStartMs, srvKstDateNum, srvNoShowDayKey} from "../common/kst";
import {KST_WEEKDAY_KO} from "../kst_core";
import {ATTENDANCE_STATUS_NO_SHOW_REVIEW, srvLoadNoShowEmployerCause} from "./noshow_cause";
import {requireAuth, requireSuperAdmin} from "../common/guard";

// ── callableResetPenalty ──────────────────────────────────
// 노쇼 제재 해제 + noShowCount 초기화 (슈퍼어드민 전용)
// noShowCount·restrictedUntil은 CF Admin SDK 전용 필드 (규칙에서 클라이언트 차단)
// Input:  { targetUid: string }
// Output: { success: true }
// [NS-CUTOVER-RESET-GUARD] 전환 운영용 시험 계정 — 이관·확인용 SUPER_ADMIN 이지만 노쇼 리셋은 할 수 없다.
//   uid 로 판정한다(불변). users 문서 표시 필드는 그 계정이 스스로 지울 수 있어 근거가 되지 못한다.
const SRV_CUTOVER_OPERATOR_UIDS: ReadonlySet<string> = new Set(["qa-cutover-sa-20261023"]);
export const callableResetPenalty = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    if (SRV_CUTOVER_OPERATOR_UIDS.has(callerUid)) {
      console.error(`[NS-CUTOVER-RESET-GUARD][ALERT] 전환 운영 계정의 리셋 시도 거절 caller=${callerUid}`);
      throw new HttpsError("permission-denied", "전환 운영 계정은 노쇼 리셋을 할 수 없습니다.", {code: "CUTOVER_OPERATOR_NO_RESET"});
    }
    const {targetUid} = request.data as {targetUid: string};
    if (!targetUid || typeof targetUid !== "string") {
      throw new HttpsError("invalid-argument", "targetUid가 올바르지 않습니다.");
    }
    const userRef = db.collection("users").doc(targetUid);
    const auditRef = db.collection("penalty_reset_audit_log").doc();
    let noop = false;
    // [F2 · NS-LEDGER] 사용자 문서를 트랜잭션에서 읽고 쓴다 — 동시에 도착한 벌점 writer 와 직렬화(충돌 시 재시도).
    await db.runTransaction(async (tx) => {
      const targetSnap = await tx.get(userRef);
      if (!targetSnap.exists) {
        throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
      }
      const data = targetSnap.data()!;
      if (!data.restrictedUntil) {
        throw new HttpsError("failed-precondition", "제재 상태가 아닙니다.");
      }
      const previousNoShowCount = (data.noShowCount ?? 0) as number;
      const resetMig = await srvNsLedgerForWrite(tx, targetUid, data); // [NS-LEDGER-MIGRATION]
      const active = resetMig.ok ? resetMig.ledger : ((data.noShowPenaltyLedger as Record<string, NsLedgerEntry> | undefined) ?? {});
      const resetOpenPending = await srvNsOpenPending(tx, targetUid); // [A-FIRST]
      // [RESET-POLICY] 리셋은 활성 노쇼 벌점·최근 90일 집계·그에 따른 자동 제한(auto 성분)만 초기화한다.
      //   수동·영구·출처 불명(base 성분) 제한은 별도 명시적 해제 없이는 유지한다.
      const partsBefore = srvReadRestrictionParts(data);
      // [.57] 리셋할 것이 없으면 쓰지 않는다(재전송·남은 버튼이 감사를 겹쳐 쓰고 restrictionReleasedAt 을 밀지 않게).
      if (!partsBefore.auto && Object.keys(active).length === 0 && previousNoShowCount === 0 &&
        Number(data.recentNoShowCount ?? 0) === 0 &&
        !(Array.isArray(data.noShowDates) && data.noShowDates.length > 0) &&
        resetOpenPending.length === 0) {
        noop = true;
        return;
      }
      const partsAfter: RestrictionParts = {...partsBefore};
      delete partsAfter.auto;
      const userUpdates: Record<string, unknown> = {
        ...srvRestrictionUpdates(partsAfter),
        noShowCount: 0,
        recentNoShowCount: 0,
        noShowDates: [],
        noShowLedgerSync: {count: 0, datesMs: []},
        noShowLedgerMigratedAt: data.noShowLedgerMigratedAt ?? admin.firestore.FieldValue.serverTimestamp(),
        restrictionReleasedBy: callerUid,
        restrictionReleasedAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      for (const k of Object.keys(active)) {
        userUpdates["noShowPenaltyLedger." + k] = admin.firestore.FieldValue.delete();
      }
      tx.update(userRef, userUpdates);
      srvNsResolvePending(tx, resetOpenPending, "reset"); // [A-FIRST]
      // [M-3 수정 2026-07-15] 패널티 초기화 감사 로그 — Trust Boundary Charter: 타인 데이터 영향 시 감사 필수
      //   [F2] 리셋된 원장 항목 원문을 함께 보존(활성 집계에서는 제외).
      tx.set(auditRef, {
        targetUid,
        callerUid,
        previousNoShowCount,
        resetLedger: active,
        resetLedgerKeys: Object.keys(active),
        autoRestrictionCleared: partsBefore.auto ?? null,
        baseRestrictionKept: partsBefore.base ?? null,
        baseRestrictionSource: partsBefore.baseSource ?? null,
        resetAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });
    return noop ? {success: true, noop: true} : {success: true};
  }
);

// callableAdjustTrustScore — 신뢰도점수 시스템 제거로 폐기 (5A.2A)

// ── callableRevertNoShowPenaltyDay ───────────────────────
// [NOSHOW-SINGLE-DAY-REVERT] 단일 (지원서 × KST 근무일) 벌점만 안전하게 되돌린다.
//   callableResetPenalty 는 noShowCount 를 통째로 0 으로 만들고 noShowDates·일별 마커를 남겨 단건 환불에
//   쓸 수 없다. 이 CF 는 관리자가 per-record 증거(reconcile)로 확인한 **정확한 한 건**만:
//     count−1(floor 0) · 그 날짜의 정확한 noShowDates 엔트리(penaltyTimestampMs) arrayRemove ·
//     recentNoShowCount·restrictedUntil 90일 재계산 · noShowPenaltyDays/Owner.{day} 삭제 · 감사 로그.
//   penaltyTimestampMs 가 사용자 noShowDates 에 실재할 때만 동작(없으면 no-op 거절 — 음수·추측 금지).
//   Input: { targetUid, applicationId, kstDayKey, penaltyTimestampMs }  Output: { success, newNoShowCount }
export const callableRevertNoShowPenaltyDay = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const {targetUid, applicationId, kstDayKey, attendanceId, mode, reason} = request.data as {
      targetUid?: string; applicationId?: string; kstDayKey?: string;
      attendanceId?: string; mode?: string; reason?: string;
    };
    if (!targetUid || !applicationId || !kstDayKey) {
      throw new HttpsError("invalid-argument", "targetUid·applicationId·kstDayKey 필요");
    }
    // [NS-SINGLE-REVERT] 자격 모드. 트리거가 올린 벌점의 되돌림엔 둘 중 하나가 필요:
    //   'REQUIRE_CORRECTED'(기본): 실제 근태 정정 완료(status != NO_SHOW) 를 attendanceId 로 확인.
    //   'WAIVE_KEEPING_NOSHOW': 근태를 NO_SHOW 로 둔 채 벌점만 면제하는 관리자 정책 — reason 필수, 별도 감사 kind.
    const revertMode = mode === "WAIVE_KEEPING_NOSHOW" ? "WAIVE_KEEPING_NOSHOW" : "REQUIRE_CORRECTED";
    const userRef = db.collection("users").doc(targetUid);
    const appRef = db.collection("applications").doc(applicationId);
    let newNoShowCount = 0; let resolvedMs = 0; let ownerKind = "unknown";
    await db.runTransaction(async (tx) => {
      const [uSnap, appSnap] = await Promise.all([tx.get(userRef), tx.get(appRef)]);
      if (!uSnap.exists) throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
      if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      const u = uSnap.data()!; const app = appSnap.data()!;
      if ((app.uid as string | undefined) !== targetUid) {
        throw new HttpsError("permission-denied", "지원서가 대상 사용자 소유가 아닙니다.");
      }
      // [NS-SINGLE-REVERT] 요청자가 ts 를 고르지 않는다 — 서버가 (지원서·근무일)의 소유 기록에서 대상을 찾는다.
      //   noShowPenaltyDays.{day} = 그 날 벌점의 noShowDates 엔트리 ts(마커=엔트리 통일). 소유자는 noShowPenaltyDayOwner.{day}.
      const dayMarker = (app["noShowPenaltyDays"] as Record<string, admin.firestore.Timestamp> | undefined)?.[kstDayKey];
      const owner = (app["noShowPenaltyDayOwner"] as Record<string, {k?: string}> | undefined)?.[kstDayKey];
      if (!dayMarker || typeof dayMarker.toMillis !== "function") {
        // 일별 소유 기록이 없다(레거시 noShowPenaltyAppliedAt 또는 미부과) → 이 상설 경로로 자동 정정하지 않는다.
        throw new HttpsError("failed-precondition",
          "이 지원서·근무일에 일별 벌점 소유 기록이 없습니다(레거시/미부과) — 별도 레거시 정정 절차 대상.");
      }
      ownerKind = owner?.k ?? "unknown";
      resolvedMs = dayMarker.toMillis();
      // [ELIGIBILITY] 트리거가 올린 벌점은 근태 NO_SHOW 와 1:1 연동 — 근태를 그대로 둔 채 마커만 환불하면 원장↔근태 모순.
      //   REQUIRE_CORRECTED: 실제 근태 정정(status != NO_SHOW)을 attendanceId 로 확인. WAIVE_KEEPING_NOSHOW: 근태 유지·벌점만 면제(별도 기록).
      //   cancel/apply 소유 벌점은 '확정 취소'에서 비롯 — attendance NO_SHOW 연동 없음 → 근태 확인 불필요.
      if (ownerKind === "trigger") {
        if (revertMode === "WAIVE_KEEPING_NOSHOW") {
          if (!reason || typeof reason !== "string" || reason.trim().length === 0) {
            throw new HttpsError("invalid-argument", "WAIVE_KEEPING_NOSHOW 는 사유(reason) 필수입니다.");
          }
        } else {
          if (!attendanceId) {
            throw new HttpsError("invalid-argument", "트리거 벌점 되돌림(REQUIRE_CORRECTED)엔 attendanceId 필요(또는 WAIVE_KEEPING_NOSHOW).");
          }
          const attSnap = await tx.get(db.collection("attendance").doc(attendanceId));
          const ad = attSnap.exists ? attSnap.data()! : null;
          if (!ad || ad.applicationId !== applicationId || ad.userId !== targetUid) {
            throw new HttpsError("failed-precondition", "attendanceId 가 이 지원서·근로자의 근태가 아닙니다.");
          }
          if (srvNoShowDayKey(ad.workDate as admin.firestore.Timestamp | undefined) !== kstDayKey) {
            throw new HttpsError("failed-precondition", "attendance 의 근무일이 kstDayKey 와 다릅니다.");
          }
          if ((ad.status as string | undefined) === "NO_SHOW") {
            throw new HttpsError("failed-precondition", "근태가 아직 NO_SHOW 입니다 — 먼저 근태를 정정하거나 WAIVE_KEEPING_NOSHOW 모드로 면제하세요.");
          }
        }
      }
      // [NS-LEDGER] 원장 키(applicationId__day)로 그 벌점만 삭제 — 같은 ms 다른 벌점과 독립, 순서 무관.
      const ledgerKey = srvLedgerKey(applicationId, kstDayKey);
      // [SERVER-MERGE-1] DEV 10-23 원장 모델(이관·흡수·제한 성분)과 맞춘다 — 이관이 불명확하면 단건 정정도 하지 않는다
      //   (다른 writer 처럼 원장을 추측으로 바꾸지 않는다 · 보류 해소는 callableMigrateNoShowLedger 경로).
      const revMig = await srvNsLedgerForWrite(tx, targetUid, u);
      if (!revMig.ok) {
        throw new HttpsError("failed-precondition",
          "원장 이관 상태를 확인할 수 없어 단건 정정을 하지 않았습니다 — 노쇼 원장 보류 해소 뒤 다시 시도해 주세요.",
          {code: "LEDGER_MIGRATION_PENDING", reason: revMig.reason ?? null});
      }
      const curLedger = revMig.ledger;
      const entry = curLedger[ledgerKey];
      if (!entry) {
        throw new HttpsError("failed-precondition",
          "원장에 이 (지원서·근무일) 벌점 엔트리가 없습니다 — 되돌릴 대상 없음(이미 정정/레거시).");
      }
      resolvedMs = entry.at && typeof entry.at.toMillis === "function" ? entry.at.toMillis() : 0;
      const curCount = Object.keys(curLedger).length;
      const newLedger: Record<string, NsLedgerEntry> = {...curLedger};
      delete newLedger[ledgerKey];
      // count·recent·dates·자동제한(출처 기준: 자동만 해제, 수동·영구 보존) 파생.
      const userUpdates = srvLedgerUserUpdates(u, newLedger, "remove");
      userUpdates["noShowPenaltyLedger." + ledgerKey] = admin.firestore.FieldValue.delete();
      newNoShowCount = (userUpdates.noShowCount as number | undefined) ?? 0;
      tx.update(userRef, userUpdates);
      tx.update(appRef, {
        ["noShowPenaltyDays." + kstDayKey]: admin.firestore.FieldValue.delete(),
        ["noShowPenaltyDayOwner." + kstDayKey]: admin.firestore.FieldValue.delete(),
      });
      tx.set(db.collection("penalty_reset_audit_log").doc(), {
        kind: revertMode === "WAIVE_KEEPING_NOSHOW" ? "SINGLE_DAY_WAIVE_KEEP_NOSHOW" : "SINGLE_DAY_REVERT",
        targetUid, callerUid, applicationId, kstDayKey, attendanceId: attendanceId ?? null,
        resolvedPenaltyMs: resolvedMs, ownerKind, reason: reason ?? null,
        previousNoShowCount: curCount, newNoShowCount,
        resetAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });
    return {success: true, newNoShowCount, resolvedPenaltyMs: resolvedMs, ownerKind, mode: revertMode};
  }
);
function srvAsDateNs(v: unknown): Date | undefined {
  const t = v as {toDate?: () => Date} | undefined;
  if (!t || typeof t.toDate !== "function") return undefined;
  const d = t.toDate();
  return d instanceof Date && !isNaN(d.getTime()) ? d : undefined;
}

// [RESTRICTION-ADMIN] 수동·영구 제한의 설정·해제 — 노쇼 리셋과 분리된, 대상·사유·실행자·변경 전후를 남기는 명시적 경로.
//   슈퍼관리자 전용. 리셋은 base 를, 이 경로는 auto·원장을 건드리지 않는다. 감사: restriction_audit_log(CF 전용).
async function srvAssertSuperAdminCallerNs(uid: string): Promise<void> {
  await requireSuperAdmin(uid, "슈퍼관리자 권한이 필요합니다.");
}
function srvRestrictionAuditView(data: FirebaseFirestore.DocumentData | null, p: RestrictionParts | null): Record<string, unknown> {
  if (p) {
    const eff = srvEffectiveRestriction(p);
    return {restrictedUntil: eff.until ?? null, restrictionSource: eff.source ?? null,
      base: p.base ?? null, baseSource: p.baseSource ?? null, auto: p.auto ?? null};
  }
  return {restrictedUntil: data?.["restrictedUntil"] ?? null, restrictionSource: data?.["restrictionSource"] ?? null,
    parts: data?.["restrictionParts"] ?? null};
}
function srvRequireReasonNs(reason: unknown): string {
  if (typeof reason !== "string" || reason.trim().length < 2 || reason.trim().length > 500) {
    throw new HttpsError("invalid-argument", "사유(2~500자)가 필요합니다.");
  }
  return reason.trim();
}
// 호출 단위 멱등 키. 감사 문서 id 가 되므로 같은 요청을 다시 보내도(네트워크 재시도) 감사·변경이 한 번만 남는다.
function srvRequireRequestIdNs(requestId: unknown): string {
  if (typeof requestId !== "string" || !/^[A-Za-z0-9_-]{8,128}$/.test(requestId)) {
    throw new HttpsError("invalid-argument", "requestId(8~128자, 영숫자·_·-)가 필요합니다.");
  }
  return requestId;
}
// 기대한 현재 base 만료 시각. null = '지금 수동·영구 제한이 없다'고 보고 설정한다.
function srvExpectedBaseMatches(before: RestrictionParts, expected: number | null): void {
  const cur = before.base ? before.base.toMillis() : null;
  if (cur !== expected) {
    throw new HttpsError("failed-precondition", "제한이 그 사이 바뀌었습니다. 다시 확인해주세요.",
      {code: "BASE_RESTRICTION_CHANGED", currentBaseUntilMs: cur});
  }
}
// 같은 requestId 의 감사 문서가 이미 있으면: 같은 대상·실행자·동작이면 재생(아무것도 쓰지 않음), 다르면 거절.
function srvAuditReplay(
  snap: FirebaseFirestore.DocumentSnapshot, targetUid: string, actorUid: string, action: string
): boolean {
  if (!snap.exists) return false;
  const d = snap.data()!;
  if (d["targetUid"] === targetUid && d["actorUid"] === actorUid && d["action"] === action) return true;
  throw new HttpsError("already-exists", "이미 다른 요청에 쓰인 requestId 입니다.");
}
export const callableSetManualRestriction = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await srvAssertSuperAdminCallerNs(callerUid);
    const raw = (request.data ?? {}) as Record<string, unknown>;
    const {targetUid, untilMs, permanent, reason, ticketId} = raw as
      {targetUid?: string; untilMs?: number; permanent?: boolean; reason?: string; ticketId?: string};
    if (!targetUid || typeof targetUid !== "string") throw new HttpsError("invalid-argument", "targetUid가 올바르지 않습니다.");
    const why = srvRequireReasonNs(reason);
    const requestId = srvRequireRequestIdNs(raw["requestId"]);
    const expected = raw["expectedBaseUntilMs"];
    if (!(expected === null || (typeof expected === "number" && Number.isFinite(expected)))) {
      throw new HttpsError("invalid-argument", "현재 수동·영구 제한의 만료 시각(expectedBaseUntilMs, 없으면 null)이 필요합니다.");
    }
    const isPermanent = permanent === true ||
      (typeof untilMs === "number" && srvIsPermanentRestrictionMs(untilMs));
    if (!isPermanent && (typeof untilMs !== "number" || !Number.isFinite(untilMs) || untilMs <= Date.now())) {
      throw new HttpsError("invalid-argument", "untilMs(미래 시각) 또는 permanent:true 가 필요합니다.");
    }
    const until = admin.firestore.Timestamp.fromMillis(isPermanent ? SRV_PERMANENT_RESTRICTION_MS : untilMs!);
    const userRef = db.collection("users").doc(targetUid);
    const auditRef = db.collection("restriction_audit_log").doc(requestId);
    let replayed = false;
    const transitionRef = db.collection("ops_state").doc("noShowTransition");
    await db.runTransaction(async (tx) => {
      const [auditSnap, snap, trSnap] = await Promise.all([tx.get(auditRef), tx.get(userRef), tx.get(transitionRef)]);
      replayed = srvAuditReplay(auditSnap, targetUid, callerUid, "SET_MANUAL_RESTRICTION");
      if (replayed) return;
      // [X5-GATE] 전환 창(구 writer 가 남아 있을 수 있는 동안)에는 새 수동·영구 제한을 만들지 않는다 —
      //   구 writer 가 restrictedUntil 을 낮춰도 판정이 봉인값을 즉시 읽지 않으므로(판정 보호 미구현) 10분 틈이 생긴다.
      //   전환 완료 표시(이관 callable 의 transitionComplete)가 기록되기 전에는 거절한다. 문서가 없어도 거절(기본 동결).
      if (trSnap.data()?.["phase"] !== "COMPLETE") {
        throw new HttpsError("failed-precondition", "노쇼 원장 전환 중에는 수동 제한을 새로 설정할 수 없습니다(전환 완료 후 다시 시도).", {code: "TRANSITION_IN_PROGRESS"});
      }
      if (!snap.exists) throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
      const data = snap.data()!;
      const before = srvReadRestrictionParts(data);
      srvExpectedBaseMatches(before, expected as number | null);
      const after: RestrictionParts = {...before, base: until, baseSource: isPermanent ? "permanent" : "manual"};
      delete after.lastMismatch; // 명시적 설정이 불일치를 해소한다(이전 값은 감사 before 에 남는다)
      tx.update(userRef, {...srvRestrictionUpdates(after), updatedAt: admin.firestore.FieldValue.serverTimestamp()});
      tx.set(auditRef, {
        targetUid, actorUid: callerUid, action: "SET_MANUAL_RESTRICTION", reason: why, ticketId: ticketId ?? null,
        requestId, before: srvRestrictionAuditView(data, null), after: srvRestrictionAuditView(null, after),
        at: admin.firestore.FieldValue.serverTimestamp(),
      });
    });
    return {success: true, auditId: auditRef.id, replayed};
  }
);
export const callableReleaseManualRestriction = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await srvAssertSuperAdminCallerNs(callerUid);
    const raw = (request.data ?? {}) as Record<string, unknown>;
    const {targetUid, expectedBaseUntilMs, reason, ticketId} = raw as
      {targetUid?: string; expectedBaseUntilMs?: number; reason?: string; ticketId?: string};
    if (!targetUid || typeof targetUid !== "string") throw new HttpsError("invalid-argument", "targetUid가 올바르지 않습니다.");
    const why = srvRequireReasonNs(reason);
    const requestId = srvRequireRequestIdNs(raw["requestId"]);
    if (typeof expectedBaseUntilMs !== "number" || !Number.isFinite(expectedBaseUntilMs)) {
      throw new HttpsError("invalid-argument", "해제할 제한의 현재 만료 시각(expectedBaseUntilMs)이 필요합니다.");
    }
    const userRef = db.collection("users").doc(targetUid);
    const auditRef = db.collection("restriction_audit_log").doc(requestId);
    let replayed = false;
    await db.runTransaction(async (tx) => {
      const [auditSnap, snap] = await Promise.all([tx.get(auditRef), tx.get(userRef)]);
      replayed = srvAuditReplay(auditSnap, targetUid, callerUid, "RELEASE_MANUAL_RESTRICTION");
      if (replayed) return;
      if (!snap.exists) throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
      const data = snap.data()!;
      const before = srvReadRestrictionParts(data);
      if (!before.base) {
        throw new HttpsError("failed-precondition", "해제할 수동·영구 제한이 없습니다.", {code: "NO_BASE_RESTRICTION"});
      }
      srvExpectedBaseMatches(before, expectedBaseUntilMs);
      const after: RestrictionParts = {...before};
      delete after.base; delete after.baseSource; delete after.lastMismatch;
      tx.update(userRef, {...srvRestrictionUpdates(after), updatedAt: admin.firestore.FieldValue.serverTimestamp()});
      tx.set(auditRef, {
        targetUid, actorUid: callerUid, action: "RELEASE_MANUAL_RESTRICTION", reason: why, ticketId: ticketId ?? null,
        requestId, releasedBase: before.base, releasedBaseSource: before.baseSource ?? null,
        before: srvRestrictionAuditView(null, before), after: srvRestrictionAuditView(null, after),
        at: admin.firestore.FieldValue.serverTimestamp(),
      });
    });
    return {success: true, auditId: auditRef.id, replayed};
  }
);


// ═══════════════════════════════════════════════════════════
// [NS-RECONCILE] 장기 근무 (지원서 × 근무일) 단위 노쇼 판정기 — 수렴형
// ═══════════════════════════════════════════════════════════
//   전이(→NO_SHOW / NO_SHOW→) 대신 '지금 값'으로 그 날의 목표 상태를 계산하고 거기로 맞춘다.
//   TX 안에서 지원서·그 날의 근태 전부·보관 기록·사용자를 읽으므로, 이벤트가 늦거나 거꾸로 오거나 두 번 와도 결과가 같다.
//   이벤트 스냅샷은 '어느 날을 다시 볼지'를 정하는 데만 쓴다. 같은 날 근태가 둘 이상(레거시 id)이어도 날 단위로 한 번에 판정한다.
//
//   목표 상태
//     · 근무 대상 아님(승인된 휴무 LEAVE / 퇴사·해지 효력일 뒤 AFTER_RESIGN)
//         → 출근 기록 없는 NO_SHOW·absent·scheduled 근태는 원본을 attendance_exemptions/{attId} 에 보관하고
//           같은 TX 에서 활성 문서를 삭제한다. 그 날 트리거 소유 벌점은 제거. 출근 기록이 있는 근태는 그대로(일한 날 유지).
//     · 퇴사·해지 대기 중이고 제안 효력일 다음 날 이후 → 보류(벌점 없음, 근태 noShowPenaltyHold 표시).
//         단, 요청 시각 전에 이미 매겨진 벌점은 '요청 이후'가 아니므로 유지한다.
//     · 근무일 + NO_SHOW + 그날 출근 기록 없음 + 보류 아님 → 그 날짜 1회(키 {app}__{day}).
//     · 그 밖(근무일 아님 등) → 벌점 없음.
//   보관된 날이 다시 근무 대상이 되면(휴무 취소 등) 그날이 지났고 출근 기록이 없을 때만 원본을 NO_SHOW 로 복원한다.
//   cancel·apply 소유 벌점은 어떤 경우에도 건드리지 않는다. 바뀔 것이 없으면 아무것도 쓰지 않는다(자기 재발화 정지).
//   감사: 보관 문서(원본·사유·원인·세대·이력) = 원본 보존, 원장 엔트리·소유 = 판정 결과, attendance_reconcile_log = 결정 행위.
const SRV_NS_EXEMPT_REASONS = ["LEAVE", "AFTER_RESIGN"];
const SRV_NS_EXEMPTABLE_STATUSES = ["NO_SHOW", "absent", "scheduled", "NO_SHOW_REVIEW"]; // [P2-귀책] 휴무가 된 날은 확인 필요도 보관
const SRV_NS_WORKED_STATUSES = ["present", "late", "early_leave"];
const SRV_NS_PAGE = 300;
const SRV_NS_MAX_EVENT_AGE_MS = 24 * 60 * 60 * 1000;

function srvNsDayParts(dayKey: string): {num: number; wkd: string; startMs: number} {
  const y = Number(dayKey.slice(0, 4)), m = Number(dayKey.slice(4, 6)), d = Number(dayKey.slice(6, 8));
  const utcMid = Date.UTC(y, m - 1, d);
  return {num: Number(dayKey), wkd: KST_WEEKDAY_KO[new Date(utcMid).getUTCDay()], startMs: kstYmdStartMs(y, m, d)};
}
function srvNsDayKeyOfAtt(attId: string, data: FirebaseFirestore.DocumentData | undefined): string | null {
  const k = srvNoShowDayKey(data?.["workDate"] as admin.firestore.Timestamp | undefined);
  if (k) return k;
  const m = /_(\d{8})$/.exec(attId);
  return m ? m[1] : null;
}
// 재시도가 켜진 트리거가 영구 실패를 끝없이 되풀이하지 않게 — 오래된 이벤트는 정합 스캔 몫으로 넘긴다.
function srvNsEventTooOld(event: {time?: string}): boolean {
  const t = event.time ? Date.parse(event.time) : NaN;
  return Number.isFinite(t) && Date.now() - t > SRV_NS_MAX_EVENT_AGE_MS;
}

// 퇴사·해지 대기 — 제안 효력일(KST 일)과 요청 시각
function srvNsPendingExit(app: FirebaseFirestore.DocumentData): {effNum: number; requestedAtMs: number; reason: string} | null {
  const pick = (statusKey: string, dateKey: string, reqKey: string, reason: string) => {
    if (app[statusKey] !== "PENDING") return null;
    const eff = srvAsDateNs(app[dateKey]);
    if (!eff) return null;
    const req = srvAsDateNs(app[reqKey]);
    return {effNum: srvKstDateNum(eff), requestedAtMs: req ? req.getTime() : 0, reason};
  };
  return pick("resignStatus", "resignRequestDate", "resignRequestedAt", "RESIGN_PENDING") ??
    pick("terminationStatus", "terminationEffectiveDate", "terminationRequestedAt", "TERMINATION_PENDING");
}

// 지원서의 문서 전부(페이지 단위로 끝까지) — 500건 제한에 걸려 날짜가 빠지지 않게
async function srvNsListByApp(coll: string, applicationId: string): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> {
  const out: FirebaseFirestore.QueryDocumentSnapshot[] = [];
  let last: FirebaseFirestore.QueryDocumentSnapshot | null = null;
  for (;;) {
    let q = db.collection(coll).where("applicationId", "==", applicationId)
      .orderBy(admin.firestore.FieldPath.documentId()).limit(SRV_NS_PAGE);
    if (last) q = q.startAfter(last);
    const snap = await q.get();
    out.push(...snap.docs);
    if (snap.docs.length < SRV_NS_PAGE) break;
    last = snap.docs[snap.docs.length - 1];
  }
  return out;
}

type NsReconcileResult = "SHORT_TERM" | "NO_APP" | "DONE";

async function srvReconcileLongTermNoShowDay(
  applicationId: string,
  dayKey: string,
  opts: {extraAttIds?: string[]; allowCreate?: boolean; cause: string}
): Promise<NsReconcileResult> {
  if (!/^\d{8}$/.test(dayKey)) return "DONE";
  const appRef = db.collection("applications").doc(applicationId);
  const pre = await appRef.get();
  if (!pre.exists) return "NO_APP";
  if (!srvIsLongTermApplication(pre.data()!)) return "SHORT_TERM";
  const uid = (pre.data()!["uid"] ?? pre.data()!["userId"]) as string | undefined;
  if (!uid) return "NO_APP";
  const userRef = db.collection("users").doc(uid);
  const day = srvNsDayParts(dayKey);
  const detId = `${applicationId}_${dayKey}`;
  // 그 날의 근태·보관 후보 id — 결정적 id + 이벤트가 알려 준 id + 같은 날 workDate 근태 + 같은 날 보관 기록
  const [attQ, exQ] = await Promise.all([
    db.collection("attendance").where("applicationId", "==", applicationId)
      .where("workDate", "==", admin.firestore.Timestamp.fromMillis(day.startMs)).get(),
    db.collection("attendance_exemptions").where("applicationId", "==", applicationId).where("day", "==", dayKey).get(),
  ]);
  const ids = new Set<string>([detId, ...(opts.extraAttIds ?? []), ...attQ.docs.map((d) => d.id), ...exQ.docs.map((d) => d.id)]);
  const idList = [...ids].sort();
  const logRef = db.collection("attendance_reconcile_log").doc();
  // [P2-귀책 · 판정302 §2-2] 지난 근무일을 새로 만들거나 복원할 때도 사업주 원인이면 NO_SHOW 대신 확인 필요.
  //   판정 재료를 못 읽으면(UNKNOWN) 만들기·복원 단계에서 멈춘다(throw → 스캔 재시도·보류 목록).
  //   읽기 비용: 그 날 근태가 이미 있으면(만들기·복원 불가) 읽지 않는다 — 거래 안에서 달라졌으면 UNKNOWN 으로 멈추고 재시도.
  const dayCause = attQ.empty && (opts.extraAttIds ?? []).length === 0 ?
    await srvLoadNoShowEmployerCause(applicationId, pre.data()!, "long_term", srvNsDayParts(dayKey).num) : "UNKNOWN" as const;
  const reviewOf = (doc: FirebaseFirestore.DocumentData): FirebaseFirestore.DocumentData => {
    if (dayCause === null) return doc;
    if (dayCause === "UNKNOWN") throw new Error("NS_CAUSE_UNKNOWN");
    const r: FirebaseFirestore.DocumentData = {...doc, status: ATTENDANCE_STATUS_NO_SHOW_REVIEW, noShowReviewCause: dayCause,
      noShowReviewAt: admin.firestore.FieldValue.serverTimestamp()};
    delete r["finalWage"]; delete r["wageStatus"]; delete r["autoNoShowAt"];
    return r;
  };

  await db.runTransaction(async (tx) => {
    const [appSnap, userSnap, ...rest] = await Promise.all([
      tx.get(appRef), tx.get(userRef),
      ...idList.map((id) => tx.get(db.collection("attendance").doc(id))),
      ...idList.map((id) => tx.get(db.collection("attendance_exemptions").doc(id))),
    ]);
    if (!appSnap.exists || !userSnap.exists) return;
    const app = appSnap.data()!;
    const nsMig = await srvNsLedgerForWrite(tx, uid, userSnap.data()!); // [NS-LEDGER-MIGRATION] 쓰기 전에(트랜잭션은 쓰기 뒤 읽기 불가)
    const attSnaps = rest.slice(0, idList.length);
    const exSnaps = rest.slice(idList.length);
    // 그 날짜의 활성 근태(다른 날짜 문서가 id 로 섞이면 제외)
    const atts = new Map<string, FirebaseFirestore.DocumentData>();
    attSnaps.forEach((s, i) => { if (s.exists && srvNsDayKeyOfAtt(idList[i], s.data()) === dayKey) atts.set(idList[i], s.data()!); });
    const exs = new Map<string, FirebaseFirestore.DocumentData>();
    exSnaps.forEach((s, i) => { if (s.exists && s.data()!["day"] === dayKey) exs.set(idList[i], s.data()!); });

    const nowMs = Date.now();
    const elig = srvLongTermEligibleOnDay(app, day.num, day.wkd);
    const exemptReason = !elig.eligible && SRV_NS_EXEMPT_REASONS.includes(elig.reason) ? elig.reason : null;
    const pending = srvNsPendingExit(app);
    const dayOver = nowMs >= day.startMs + 30 * 60 * 60 * 1000; // 스케줄러 자동 노쇼 시각(다음 날 06:00 KST) 이후
    const worked = [...atts.values()].some((a) => a["checkIn"] != null || SRV_NS_WORKED_STATUSES.includes(String(a["status"] ?? "")));
    const actions: string[] = [];

    // ── 1. 근태 목표 ─────────────────────────────────────
    const deleted = new Set<string>();
    const created = new Map<string, FirebaseFirestore.DocumentData>();
    const histOf = (e: FirebaseFirestore.DocumentData) =>
      ({generation: e["generation"] ?? 1, reason: e["reason"] ?? null, cause: e["cause"] ?? null, original: e["original"] ?? null,
        archivedAt: e["archivedAt"] ?? null, restoredAt: e["restoredAt"] ?? null, restoreCause: e["restoreCause"] ?? null});
    if (exemptReason) {
      for (const [id, a] of atts) {
        if (a["checkIn"] != null || !SRV_NS_EXEMPTABLE_STATUSES.includes(String(a["status"] ?? ""))) continue;
        // 보관 + 삭제 — 한 TX. 보관 id = 근태 id → 재시도·중복 이벤트에도 보관 기록은 하나. 이전 보관분은 history 로.
        const ex = exs.get(id);
        tx.set(db.collection("attendance_exemptions").doc(id), {
          applicationId, userId: uid, businessId: a["businessId"] ?? app["businessId"] ?? null,
          day: dayKey, reason: exemptReason, cause: opts.cause, original: a, generation: ex ? Number(ex["generation"] ?? 1) + 1 : 1,
          archivedAt: admin.firestore.FieldValue.serverTimestamp(), restoredAt: null,
          history: ex ? [...((ex["history"] as unknown[]) ?? []), histOf(ex)] : [],
        });
        tx.delete(db.collection("attendance").doc(id));
        deleted.add(id); actions.push(`ARCHIVE:${id}`);
      }
      for (const [id, ex] of exs) {
        if (!atts.has(id) && ex["restoredAt"] == null && ex["reason"] !== exemptReason) {
          tx.update(db.collection("attendance_exemptions").doc(id), {reason: exemptReason}); actions.push(`REASON:${id}`);
        }
      }
    } else if (atts.size === 0 && elig.eligible && dayOver) {
      for (const [id, ex] of exs) {
        const orig = ex["restoredAt"] == null ? (ex["original"] as FirebaseFirestore.DocumentData | undefined) : undefined;
        if (!orig || orig["checkIn"] != null) continue;
        // 다시 근무 대상(휴무 취소 등) — 출근 기록이 없는 지난 근무일만 NO_SHOW 로 복원
        const doc: FirebaseFirestore.DocumentData = {...orig, status: "NO_SHOW", finalWage: 0, wageStatus: "confirmed",
          restoredFromExemptionAt: admin.firestore.FieldValue.serverTimestamp(), updatedAt: admin.firestore.FieldValue.serverTimestamp()};
        delete doc["noShowPenaltyHold"]; delete doc["noShowPenaltyTimestamp"];
        created.set(id, reviewOf(doc));
        tx.update(db.collection("attendance_exemptions").doc(id), {restoredAt: admin.firestore.FieldValue.serverTimestamp(), restoreCause: opts.cause});
        actions.push(`RESTORE:${id}`);
      }
      if (created.size === 0 && exs.size === 0 && opts.allowCreate) {
        // 보관 기록도 근태도 없는 지난 근무일(미리 승인된 휴무가 지난 뒤 취소) — 스케줄러와 같은 모양으로 생성
        created.set(detId, reviewOf({
          applicationId, userId: uid, businessId: app["businessId"] ?? null, businessName: app["businessName"] ?? "",
          workDate: admin.firestore.Timestamp.fromMillis(day.startMs), yearMonth: `${dayKey.slice(0, 4)}-${dayKey.slice(4, 6)}`,
          workType: app["selectedWorkType"] ?? "", status: "NO_SHOW", finalWage: 0, wageStatus: "confirmed",
          isModified: false, modifyRequested: false, autoNoShowAt: admin.firestore.FieldValue.serverTimestamp(),
          createdByReconcile: opts.cause, createdAt: admin.firestore.FieldValue.serverTimestamp(),
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        }));
        actions.push(`CREATE:${detId}`);
      }
    }
    // 판정 뒤의 그 날 근태
    const cur = new Map<string, FirebaseFirestore.DocumentData>();
    for (const [id, a] of atts) if (!deleted.has(id)) cur.set(id, a);
    for (const [id, a] of created) cur.set(id, a);
    const noShowIds = [...cur.entries()].filter(([, a]) => a["status"] === "NO_SHOW" && a["checkIn"] == null).map(([id]) => id).sort();
    const ownerAtt = noShowIds.includes(detId) ? detId : (noShowIds[0] ?? null);

    // ── 2. 벌점 목표 ─────────────────────────────────────
    const ledgerKey = srvLedgerKey(applicationId, dayKey);
    const curLedger = nsMig.ok ? nsMig.ledger : ((userSnap.data()!["noShowPenaltyLedger"] as Record<string, NsLedgerEntry> | undefined) ?? {});
    const entry = curLedger[ledgerKey];
    const owner = (app["noShowPenaltyDayOwner"] as Record<string, {k?: string; att?: string | null}> | undefined)?.[dayKey];
    const triggerOwned = entry != null && (owner ? owner.k === "trigger" : entry.source === "trigger");
    const isNoShow = !worked && noShowIds.length > 0;
    const inHoldWindow = pending != null && day.num > pending.effNum;
    const entryBeforeRequest = entry?.at != null && pending != null && entry.at.toMillis() < pending.requestedAtMs;
    const held = inHoldWindow && isNoShow && elig.eligible && !entryBeforeRequest;
    // 근태가 사라진 이유가 면제(보관)가 아니면 — 클라이언트·콘솔 삭제 등 — 벌점을 지우지 않는다.
    //   벌점 제거는 '판정할 수 있는 상태'(면제·보류·정정된 근태)에서만 일어난다(정정 CF 우회 차단, B 규칙과 같은 원칙).
    const vanished = cur.size === 0 && !exemptReason;
    let want: boolean;
    if (entry != null && !triggerOwned) want = true;          // cancel·apply 소유 — 손대지 않음
    else if (entryBeforeRequest && inHoldWindow) want = true; // 요청 전 이미 확정된 벌점은 보류 대상 아님
    else if (entry != null && vanished && !inHoldWindow) want = true; // 근거 없는 삭제로는 정정되지 않음
    else want = isNoShow && elig.eligible && !held;

    const appUpdates: Record<string, unknown> = {};
    const attUpdates = new Map<string, Record<string, unknown>>();
    const upd = (id: string) => { if (!attUpdates.has(id)) attUpdates.set(id, {}); return attUpdates.get(id)!; };
    // [A-FIRST] 원장을 알 수 없으면(불명확) NO_SHOW 근태가 있는 날은 구 벌점이 있을 수 있다 — 지우지도 못하니 보류로 드러낸다
    if (!nsMig.ok && ((want && entry == null) || (!want && entry != null && triggerOwned) || (!want && noShowIds.length > 0))) {
      srvNsRecordLedgerPending(tx, uid, nsMig.reason ?? "UNKNOWN", {cause: "reconcile:" + opts.cause, applicationId, day: dayKey, want});
      actions.push("LEDGER_PENDING");
    } else if (want && entry == null) {
      const atTs = admin.firestore.Timestamp.now();
      const e: NsLedgerEntry = {at: atTs, source: "trigger", day: dayKey, applicationId};
      const u = srvLedgerUserUpdates(userSnap.data()!, {...curLedger, [ledgerKey]: e}, "add");
      u["noShowPenaltyLedger." + ledgerKey] = e;
      tx.update(userRef, u);
      appUpdates["noShowPenaltyDays." + dayKey] = atTs;
      appUpdates["noShowPenaltyDayOwner." + dayKey] = {k: "trigger", att: ownerAtt};
      if (ownerAtt) upd(ownerAtt)["noShowPenaltyTimestamp"] = atTs;
      actions.push("PENALTY_ADD");
    } else if (!want && entry != null && triggerOwned) {
      const nl = {...curLedger}; delete nl[ledgerKey];
      const u = srvLedgerUserUpdates(userSnap.data()!, nl, "remove");
      u["noShowPenaltyLedger." + ledgerKey] = admin.firestore.FieldValue.delete();
      tx.update(userRef, u);
      appUpdates["noShowPenaltyDays." + dayKey] = admin.firestore.FieldValue.delete();
      appUpdates["noShowPenaltyDayOwner." + dayKey] = admin.firestore.FieldValue.delete();
      for (const [id, a] of cur) if (a["noShowPenaltyTimestamp"] != null && !created.has(id)) upd(id)["noShowPenaltyTimestamp"] = admin.firestore.FieldValue.delete();
      actions.push("PENALTY_REMOVE");
    }
    // 보류 표시(근태) — 화면·감사용
    const holdReason = held && pending ? pending.reason : null;
    for (const [id, a] of cur) {
      const has = a["noShowPenaltyHold"] != null;
      const should = holdReason != null && a["status"] === "NO_SHOW" && a["checkIn"] == null;
      if (should && !has) { upd(id)["noShowPenaltyHold"] = {reason: holdReason}; actions.push(`HOLD:${id}`); }
      if (!should && has && !created.has(id)) { upd(id)["noShowPenaltyHold"] = admin.firestore.FieldValue.delete(); actions.push(`UNHOLD:${id}`); }
    }
    if (Object.keys(appUpdates).length > 0) tx.update(appRef, appUpdates);
    for (const [id, doc] of created) tx.set(db.collection("attendance").doc(id), {...doc, ...(attUpdates.get(id) ?? {})});
    for (const [id, u] of attUpdates) if (!created.has(id) && Object.keys(u).length > 0) tx.update(db.collection("attendance").doc(id), u);
    // 결정 행위 감사 — 무언가 바꾼 판정만 남긴다(무변화 판정은 쓰기 0)
    if (actions.length > 0) {
      tx.set(logRef, {applicationId, userId: uid, day: dayKey, cause: opts.cause, actions,
        verdict: {eligible: elig.eligible, reason: elig.reason, held, want, worked}, at: admin.firestore.FieldValue.serverTimestamp()});
    }
  });
  return "DONE";
}

// 지원서 쪽 변경(퇴사·해지 상태, 효력일, 휴무·추가근무, 상태, 근무요일·기간)은 근태 이벤트를 만들지 않는다.
// 그래서 지원서 갱신 이벤트 하나가 그 지원서의 근태·보관 기록이 있는 모든 날 + 휴무에서 빠진 날을 다시 판정한다.
// 지원서 커밋 뒤에 실행되므로, 그 전에 생긴 근태는 여기서 보고, 그 뒤에 생긴 근태는 자기 생성 이벤트가 새 상태를 본다.
const SRV_NS_APP_SCHEDULE_FIELDS = [
  "status", "type", "workDays", "workDate", "desiredStartDate", "workEndDate", "confirmedAt",
  "leaveDates", "extraWorkDates", "actualResignDate",
  "resignStatus", "resignRequestDate", "resignRequestedAt",
  "terminationStatus", "terminationEffectiveDate", "terminationRequestedAt",
];
function srvNsFieldSig(v: unknown): string {
  if (v == null) return "null";
  const t = v as {toMillis?: () => number};
  if (typeof t.toMillis === "function") return "ts:" + t.toMillis();
  if (Array.isArray(v)) return "[" + v.map(srvNsFieldSig).sort().join(",") + "]";
  return JSON.stringify(v);
}
function srvNsDayKeysOf(v: unknown): string[] {
  if (!Array.isArray(v)) return [];
  const out: string[] = [];
  for (const t of v) { const d = srvAsDateNs(t); if (d) out.push(String(srvKstDateNum(d))); }
  return out;
}
export const onApplicationNoShowScheduleChanged = onDocumentUpdated(
  {document: "applications/{applicationId}", region: "asia-northeast3", retry: true},
  async (event) => {
    if (srvNsEventTooOld(event)) {
      console.error("[NS-RECONCILE] 오래된 지원서 이벤트 — 정합 스캔으로 넘김:", event.params.applicationId, event.time);
      return null;
    }
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    if (!before || !after) return null;
    if (!srvIsLongTermApplication(after) && !srvIsLongTermApplication(before)) return null;
    const changed = SRV_NS_APP_SCHEDULE_FIELDS.filter((k) => srvNsFieldSig(before[k]) !== srvNsFieldSig(after[k]));
    if (changed.length === 0) return null;
    // 휴무에서 빠진 날(휴무 취소) — 근태·보관 기록이 없어도 그 날을 판정한다(지난 날이면 생성 가능)
    const afterLeave = new Set(srvNsDayKeysOf(after["leaveDates"]));
    const removedLeave = srvNsDayKeysOf(before["leaveDates"]).filter((k) => !afterLeave.has(k));
    // [N2 · D296-FCM-01] 지원서 id 는 본문 ref 에서(장기 지원 docId 에 업무명 한글·공백·콜론이 들어간다).
    const nsAppId = srvEventDocRef([event.data?.after, event.data?.before],
      `applications/${event.params.applicationId}`, "지원서 노쇼 재판정", event.params.applicationId).id;
    await srvNsReconcileApplication(nsAppId, "APPLICATION_CHANGED:" + changed.join(","), removedLeave);
    return null;
  }
);

// ── 지원서 단위 재판정(지원서 트리거·정합 스캔 공용) ──
//   그 지원서의 근태가 있는 날 + 보관 기록이 있는 날 + (호출자가 준) 휴무에서 빠졌을 수 있는 날을 하나씩 판정한다.
//   allowCreateDays 에 든 날만 '근태·보관 기록이 없어도' 지난 근무일이면 NO_SHOW 를 만들 수 있다(휴무 취소 재판정).
async function srvNsReconcileApplication(
  applicationId: string, cause: string, allowCreateDays: string[]
): Promise<{days: number}> {
  const [atts, exs] = await Promise.all([srvNsListByApp("attendance", applicationId), srvNsListByApp("attendance_exemptions", applicationId)]);
  const days = new Set<string>(allowCreateDays);
  for (const d of atts) { const k = srvNsDayKeyOfAtt(d.id, d.data()); if (k) days.add(k); }
  for (const d of exs) { const k = d.data()["day"] as string | undefined; if (k) days.add(k); }
  for (const k of [...days].sort()) {
    await srvReconcileLongTermNoShowDay(applicationId, k, {allowCreate: allowCreateDays.includes(k), cause});
  }
  return {days: days.size};
}

// [NS-RECONCILE] 장기 근태 판정 전용 트리거 — 재시도를 켠다(판정기는 멱등·무변화 무쓰기).
//   기존 onAttendanceWageStatusChanged(단기 노쇼 전이·근무일 카운터)는 재시도 정책을 바꾸지 않고, 장기 노쇼만 이쪽에 넘긴다.
export const onAttendanceNoShowReconcile = onDocumentWritten(
  {document: "attendance/{attendanceId}", region: "asia-northeast3", retry: true},
  async (event) => {
    if (srvNsEventTooOld(event)) {
      console.error("[NS-RECONCILE] 오래된 근태 이벤트 — 정합 스캔으로 넘김:", event.params.attendanceId, event.time);
      return null;
    }
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    // [N2 · D296-FCM-01] 근태 id(날짜 key 가 id 끝)는 본문 ref 에서 — 삭제 이벤트는 값이 있는 before.ref(after.ref 는 헤더 경로).
    const attId = srvEventDocRef([event.data?.after, event.data?.before],
      `attendance/${event.params.attendanceId}`, "근태 노쇼 재판정", event.params.attendanceId).id;
    const appId = (after?.["applicationId"] ?? before?.["applicationId"]) as string | undefined;
    const day = srvNsDayKeyOfAtt(attId, after ?? before);
    if (!appId || !day) return null;
    if (!srvNsAttEventRelevant(before, after)) return null;
    await srvReconcileLongTermNoShowDay(appId, day, {extraAttIds: [attId], cause: after ? "ATTENDANCE_WRITTEN" : "ATTENDANCE_DELETED"});
    return null;
  }
);
// 그 날 판정이 달라질 수 있는 근태 쓰기 — 생성·삭제·상태·출근 기록 변화·판정 표시·재판정 요청. 급여 금액만 바뀐 쓰기는 제외.
function srvNsAttEventRelevant(
  before: FirebaseFirestore.DocumentData | undefined, after: FirebaseFirestore.DocumentData | undefined
): boolean {
  if (!before || !after) return true;
  const st = ["NO_SHOW", "absent", "scheduled"];
  return st.includes(String(after["status"] ?? "")) || st.includes(String(before["status"] ?? "")) ||
    before["status"] !== after["status"] || (before["checkIn"] != null) !== (after["checkIn"] != null) ||
    after["noShowPenaltyHold"] != null || before["noShowPenaltyHold"] != null ||
    srvNsFieldSig(before["exitReconcileRequestedAt"]) !== srvNsFieldSig(after["exitReconcileRequestedAt"]);
}

// 열린 보류(읽기 전용 — 트랜잭션의 쓰기 전에 부른다)
async function srvNsOpenPending(tx: FirebaseFirestore.Transaction, uid: string): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> {
  const s = await tx.get(db.collection("noshow_ledger_pending").where("uid", "==", uid));
  return s.docs.filter((d) => d.data()["status"] !== "RESOLVED");
}

// 보류 재적용 — 이관이 확정된 원장에 보류된 변경을 현재 상태 기준으로 반영한다(읽기만, 쓰기는 호출부).
//   취소·패널티: 보류 때 만든 항목을 원장에 없을 때만 추가(되돌리는 writer 가 없는 부과).
//   트리거: 근태를 지금 다시 읽어 NO_SHOW 면 항목을 두고, 아니면 트리거 소유 항목을 지운다(부과·정정 순서와 무관).
//   판정기: 정합 스캔이 그 날을 매 바퀴 다시 판정하므로 해소만 한다.
async function srvNsReplayPending(
  tx: FirebaseFirestore.Transaction, open: FirebaseFirestore.QueryDocumentSnapshot[], ledger: Record<string, NsLedgerEntry>
): Promise<{ledger: Record<string, NsLedgerEntry>; added: number; removed: number; addedEntries: NsLedgerEntry[]}> {
  const out = {...ledger}; let added = 0; let removed = 0; const addedEntries: NsLedgerEntry[] = [];
  for (const p of open) {
    const v = p.data(); const cause = String(v["cause"] ?? "");
    const appId = v["applicationId"] as string | null; const day = v["day"] as string | null;
    const key = appId && day ? srvLedgerKey(appId, day) : null;
    if (!key) continue;
    if (cause === "apply" || cause === "cancel") {
      const e = v["entry"] as NsLedgerEntry | undefined;
      if (e && !(key in out)) { out[key] = e; added++; addedEntries.push(e); }
    } else if (cause === "trigger-on" || cause === "trigger-off") {
      const attId = v["attendanceId"] as string | null;
      const att = attId ? await tx.get(db.collection("attendance").doc(attId)) : null;
      const want = !!att && att.exists && att.data()!["status"] === "NO_SHOW";
      if (want && !(key in out)) { const e: NsLedgerEntry = {at: (v["at"] as admin.firestore.Timestamp | undefined) ?? admin.firestore.Timestamp.now(), source: "trigger", day: day ?? undefined, applicationId: appId ?? undefined, att: attId ?? undefined}; out[key] = e; added++; addedEntries.push(e); }
      else if (!want && out[key]?.source === "trigger") { delete out[key]; removed++; }
    }
  }
  return {ledger: out, added, removed, addedEntries};
}
function srvNsResolvePending(tx: FirebaseFirestore.Transaction, open: FirebaseFirestore.QueryDocumentSnapshot[], by: string): void {
  // [NS-PENDING-ALERT] 해소는 그 '발생'을 닫는다. 같은 키가 다시 열리면 occurrence 가 다른 새 발생이다 —
  //   경보 문서 id 가 발생마다 달라 이전 발생의 읽음 상태를 물려받지 않는다.
  for (const p of open) tx.update(p.ref, {status: "RESOLVED", resolvedBy: by, resolvedAt: admin.firestore.FieldValue.serverTimestamp(), firstSeenAt: admin.firestore.FieldValue.delete(),
    occurrence: admin.firestore.FieldValue.increment(1), alert: admin.firestore.FieldValue.delete()});
}

// [NS-LEDGER-PENDING] 불명확 사용자의 건별 해소 — 슈퍼관리자가 원인에 맞는 해석을 고르되, 선택만으로는 실행되지 않는다.
//   각 해소는 원본 기록에서 근거를 같은 TX 안에서 확인하고, 모자라면 사용자 문서를 바꾸지 않고 보류를 유지한 채
//   '수동 조사' 로 표시한다(EVIDENCE_INSUFFICIENT). 제한을 새로 거는 해소는 없다(근거 없는 벌점에 자동 제한을 추정하지 않는다).
//   · COUNT_FROM_DATES  날짜가 사실   — 남은 날짜 하나하나가 근태(NO_SHOW·벌점 시각)·취소·apply(표시 ±10s) 중 정확히 한 원본과 맞아야 한다.
//                                      리셋 기록이 날짜 뒤에 있으면 '날짜가 사실' 이 아니다 → 근거 부족.
//   · CLEAR_STALE_DATES 리셋이 사실   — 리셋 감사 기록(penalty_reset_audit_log)이 있어야 한다. 마지막 리셋 시각 이후의 날짜는
//                                      유효 벌점으로 보존하고(원본과 하나씩 맞아야 함), 그 이전 날짜만 비운다.
//   · RECENT_STALE      최근 90일 낡음 — 최근 90일에 그 사용자의 NO_SHOW 근태·취소/apply 벌점 표시·원장 항목이 하나도 없어야 한다.
type NsEvidence = {ok: true; fix: Record<string, unknown>; requireAllAttributed: boolean; note: string} | {ok: false; why: string};
const SRV_NS_90D_MS = 90 * 24 * 60 * 60 * 1000;
async function srvNsResetLogs(tx: FirebaseFirestore.Transaction, uid: string): Promise<number[]> {
  const s = await tx.get(db.collection("penalty_reset_audit_log").where("targetUid", "==", uid));
  return s.docs.map((d) => (d.data()["resetAt"] as admin.firestore.Timestamp | undefined)?.toMillis()).filter((m): m is number => typeof m === "number").sort((a, b) => a - b);
}
const SRV_NS_RESOLUTIONS: Record<string, {reasons: string[]; meaning: string;
  evidence: (tx: FirebaseFirestore.Transaction, uid: string, u: FirebaseFirestore.DocumentData) => Promise<NsEvidence>}> = {
  COUNT_FROM_DATES: {reasons: ["LEGACY_COUNT_DATES_MISMATCH", "LEGACY_RESET_DATES_REMAIN"], meaning: "날짜가 사실 — 횟수를 원본과 맞는 날짜 수로",
    evidence: async (tx, uid, u) => {
      if (!Array.isArray(u["noShowDates"])) return {ok: false, why: "날짜 필드가 배열이 아님"};
      const dates = srvNsMsList(u["noShowDates"]); if (dates.length === 0) return {ok: false, why: "남은 날짜가 없음"};
      const resets = await srvNsResetLogs(tx, uid);
      const lastReset = resets.length ? resets[resets.length - 1] : null;
      if (lastReset != null && dates.some((m) => m <= lastReset)) return {ok: false, why: `리셋 기록(${new Date(lastReset).toISOString()})보다 앞선 날짜가 있음 — '날짜가 사실' 이 아님`};
      return {ok: true, fix: {noShowCount: dates.length}, requireAllAttributed: true, note: `날짜 ${dates.length}개`};
    }},
  CLEAR_STALE_DATES: {reasons: ["LEGACY_RESET_DATES_REMAIN", "LEGACY_COUNT_DATES_MISMATCH"], meaning: "리셋이 사실 — 마지막 리셋 이전 날짜만 비우고 이후 벌점은 보존",
    evidence: async (tx, uid, u) => {
      const resets = await srvNsResetLogs(tx, uid);
      if (resets.length === 0) return {ok: false, why: "리셋 감사 기록이 없음(2026-07-15 이전 리셋이거나 리셋 아님)"};
      const lastReset = resets[resets.length - 1];
      const raw = Array.isArray(u["noShowDates"]) ? (u["noShowDates"] as unknown[]) : [];
      const kept = raw.filter((t): t is admin.firestore.Timestamp => !!t && typeof (t as admin.firestore.Timestamp).toMillis === "function" && (t as admin.firestore.Timestamp).toMillis() > lastReset);
      return {ok: true, fix: {noShowDates: kept, noShowCount: kept.length, recentNoShowCount: kept.filter((t) => t.toMillis() >= Date.now() - SRV_NS_90D_MS).length},
        requireAllAttributed: true, note: `리셋 ${new Date(lastReset).toISOString()} · 비운 날짜 ${raw.length - kept.length} · 보존 ${kept.length}`};
    }},
  RECENT_STALE: {reasons: ["LEGACY_RECENT_WITHOUT_DATES"], meaning: "최근 90일 값이 낡음 — 실제 벌점이 없다는 독립 근거가 있을 때만 0",
    evidence: async (tx, uid, u) => {
      if (Number(u["noShowCount"] ?? 0) !== 0) return {ok: false, why: "횟수가 0 이 아님"};
      if (Object.keys((u["noShowPenaltyLedger"] as Record<string, unknown> | undefined) ?? {}).length) return {ok: false, why: "원장 항목이 있음"};
      const cutoff = Date.now() - SRV_NS_90D_MS;
      const atts = await tx.get(db.collection("attendance").where("userId", "==", uid).where("status", "==", "NO_SHOW"));
      const recentAtt = atts.docs.filter((d) => { const w = d.data()["workDate"] as admin.firestore.Timestamp | undefined; return !w || w.toMillis() >= cutoff; }).length;
      if (recentAtt) return {ok: false, why: `최근 90일(또는 날짜 없음) NO_SHOW 근태 ${recentAtt}건`};
      const apps = await tx.get(db.collection("applications").where("uid", "==", uid));
      const marked = apps.docs.filter((d) => { const m = d.data()["noShowPenaltyAppliedAt"] as admin.firestore.Timestamp | undefined; return m != null && m.toMillis() >= cutoff; }).length;
      if (marked) return {ok: false, why: `최근 90일 취소·apply 벌점 표시 ${marked}건`};
      return {ok: true, fix: {noShowDates: [], recentNoShowCount: 0}, requireAllAttributed: false, note: `NO_SHOW 근태 ${atts.size}건(모두 90일 전) · 지원서 ${apps.size}건 표시 없음`};
    }},
};

// 일괄 이관(슈퍼관리자) — 기본 dryRun. 사용자별 TX, 같은 srvNsLedgerForWrite. 불명확한 사용자는 건너뛰고 기록한다.
export const callableMigrateNoShowLedger = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 540, maxInstances: 20},
  async (request) => {
    const authUid = requireAuth(request);
    await requireSuperAdmin(authUid, "슈퍼관리자 권한이 필요합니다.");
    const {uids, cursor, limit, dryRun, resolution, reason: resolveReason, requestId, sealRestrictions, includePending, expectedOpenPending} = (request.data ?? {}) as
      {uids?: string[]; cursor?: string; limit?: number; dryRun?: boolean; resolution?: string; reason?: string; requestId?: string; sealRestrictions?: boolean;
        includePending?: boolean; expectedOpenPending?: unknown};
    // [NS-PENDING-DEST] 처리 화면 — 사용자 1명일 때만 보류 요약을 싣는다.
    const wantPending = includePending === true;
    if (wantPending && (!Array.isArray(uids) || uids.length !== 1)) {
      throw new HttpsError("invalid-argument", "보류 조회는 사용자 1명씩만 가능합니다(uids 1개).");
    }
    // [NS-PENDING-SET] 해소는 사용자 단위로 그 사용자의 열린 보류를 모두 닫는다 — 그래서 처리 대상 전부를 요청이 밝혀야 한다.
    //   expectedOpenPending = 확인한 열린 보류 {id, occurrence} 전부(정렬·중복 없음으로 정규화). 해소 분기에서 없으면 거절.
    let expSet: Array<{id: string; occurrence: number}> | null = null;
    if (expectedOpenPending != null) {
      if (!Array.isArray(expectedOpenPending) || expectedOpenPending.length > 50) {
        throw new HttpsError("invalid-argument", "expectedOpenPending 은 열린 보류 {id, occurrence} 0~50개 배열입니다(열린 보류가 없으면 빈 배열).");
      }
      const seenIds = new Set<string>();
      expSet = expectedOpenPending.map((x) => {
        const o = (x ?? {}) as {id?: unknown; occurrence?: unknown};
        const id = String(o.id ?? ""); const occ = Number(o.occurrence);
        if (id.length === 0 || id.length > 400 || id.includes("/") || !Number.isInteger(occ) || occ < 0 || seenIds.has(id)) { // Firestore 문서 id 규칙(보류 키에 ":" 가 들어간다)
          throw new HttpsError("invalid-argument", "expectedOpenPending 항목은 서로 다른 {id, occurrence(0 이상 정수)} 입니다.");
        }
        seenIds.add(id); return {id, occurrence: occ};
      }).sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
    }
    const srvNsSetKey = (xs: Array<{id: string; occurrence: number}>) => xs.map((x) => `${x.id}#${x.occurrence}`).join("|");
    const isDry = dryRun !== false;
    // [X5-GATE] 전환 단계 표시 — ops_state/noShowTransition.phase. 'COMPLETE' 전에는 callableSetManualRestriction 이 새 제한을 거절한다.
    //   COMPLETE 는 서버가 확인할 수 있는 것(열린 보류 0 · 명시 출처 제한이 봉인값보다 낮은 계정 0 · 봉인 전 영구 손상 흔적 0)을
    //   확인한 뒤에만 기록한다. 구 리비전 드레인과 post 게이트 PASS 는 서버가 볼 수 없으므로 운영자 진술(postGateVerdict·drainedAtMs)로 남긴다.
    const tp = (request.data ?? {})["transitionPhase"] as string | undefined;
    if (tp != null) {
      if (tp !== "IN_PROGRESS" && tp !== "COMPLETE") throw new HttpsError("invalid-argument", "transitionPhase 는 IN_PROGRESS|COMPLETE 입니다.");
      const why = srvRequireReasonNs(resolveReason); const rid = srvRequireRequestIdNs(requestId);
      const att = (request.data ?? {}) as {postGateVerdict?: string; drainedAtMs?: number};
      const blockers: string[] = [];
      if (tp === "COMPLETE") {
        if (att.postGateVerdict !== "PASS") blockers.push("post 게이트 PASS 진술 없음(postGateVerdict)");
        if (typeof att.drainedAtMs !== "number" || att.drainedAtMs > Date.now()) blockers.push("구 리비전 드레인 확인 시각 진술 없음(drainedAtMs)");
        const open = await db.collection("noshow_ledger_pending").where("status", "==", "OPEN").limit(1).get();
        if (!open.empty) blockers.push("열린 원장 보류 있음");
        const sealed = await db.collection("users").where("restrictionParts.baseSource", "in", SRV_RESTRICTION_GUARD_SOURCES).limit(500).get();
        const lowered = sealed.docs.filter((d) => { const u = d.data(); const e = srvEffectiveRestriction(srvReadRestrictionParts(u)).until?.toMillis() ?? null;
          const o = (u["restrictedUntil"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? null; return e != null && e > Date.now() && (o == null || o < e); }).length;
        if (lowered) blockers.push(`명시 출처 제한이 봉인값보다 낮은 계정 ${lowered}명(감시 복구 전)`);
        const perm = await db.collection("users").where("restrictionSource", "==", "permanent").limit(500).get();
        const damaged = perm.docs.filter((d) => { const u = d.data(); if ((u["restrictionParts"] as RestrictionParts | undefined)?.base) return false;
          const r = (u["restrictedUntil"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? null; return r == null || !srvIsPermanentRestrictionMs(r); }).length;
        if (damaged) blockers.push(`봉인 전 영구 제한 손상 흔적 ${damaged}명`);
      }
      if (blockers.length) {
        console.error(`[X5-GATE][ALERT] 전환 완료 거절 — ${blockers.join(" · ")}`);
        throw new HttpsError("failed-precondition", `전환 완료를 기록할 수 없습니다: ${blockers.join(" · ")}`, {code: "TRANSITION_GATE_BLOCKED", blockers});
      }
      if (isDry) return {dryRun: true, mode: "transitionPhase", phase: tp, wouldRecord: true};
      const ref = db.collection("ops_state").doc("noShowTransition");
      let replay = false;
      await db.runTransaction(async (tx) => {
        const cur = await tx.get(ref);
        const hist = (cur.data()?.["history"] as unknown[] | undefined) ?? [];
        // [NS-RID] 재전송은 같은 단계·실행자·사유일 때만 재생. 다른 요청이 '기록됐다'는 응답을 받지 않게 거절한다.
        const prevH = hist.find((h) => (h as {requestId?: string}).requestId === rid) as {phase?: string; by?: string; reason?: string} | undefined;
        if (prevH) {
          const diff = [prevH.phase !== tp ? "phase" : "", prevH.by !== authUid ? "caller" : "", prevH.reason !== why ? "reason" : ""].filter(Boolean);
          if (diff.length) throw new HttpsError("already-exists", "이 requestId 는 다른 전환 기록에 이미 쓰였습니다.", {code: "REQUEST_ID_REUSED", differs: diff});
          replay = true; return;
        }
        tx.set(ref, {phase: tp, updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          history: [...hist, {phase: tp, requestId: rid, reason: why, by: authUid, at: admin.firestore.Timestamp.now(),
            postGateVerdict: att.postGateVerdict ?? null, drainedAtMs: att.drainedAtMs ?? null}].slice(-50)}, {merge: true});
      });
      return {dryRun: false, mode: "transitionPhase", phase: tp, ...(replay ? {replay: true} : {})};
    }
    // [X5-GUARD] 봉인 전용: 원장과 무관하게 활성 제한의 성분만 기록(값 그대로). 열린 보류가 있어도 실행한다(보호 조치).
    if (sealRestrictions === true) {
      if (!Array.isArray(uids) || uids.length === 0) throw new HttpsError("invalid-argument", "봉인할 uids 가 필요합니다(전환 전 명단).");
      const sealed: Array<Record<string, unknown>> = [];
      for (const uid of uids.slice(0, 200)) {
        sealed.push(await db.runTransaction(async (tx) => {
          const ref = db.collection("users").doc(uid); const s = await tx.get(ref); if (!s.exists) return {uid, status: "NO_USER"};
          const u = s.data()!; if (u["restrictedUntil"] == null) return {uid, status: "NO_RESTRICTION"};
          if ((u["restrictionParts"] as RestrictionParts | undefined)?.base || (u["restrictionParts"] as RestrictionParts | undefined)?.auto) return {uid, status: "ALREADY_SEALED"};
          const parts = srvReadRestrictionParts(u);
          if (!isDry) tx.update(ref, srvRestrictionUpdates(parts));
          return {uid, status: isDry ? "WOULD_SEAL" : "SEALED", baseSource: parts.baseSource ?? null, untilMs: srvEffectiveRestriction(parts).until?.toMillis() ?? null};
        }));
      }
      return {dryRun: isDry, mode: "sealRestrictions", report: sealed};
    }
    // [NS-LEDGER-PENDING] 열린 보류가 있으면 일괄 이관을 멈춘다(전환 중 발생 → 해소 전 진행 금지). 건별 해소·dryRun 은 허용.
    if (resolution == null && !isDry) {
      const openAny = await db.collection("noshow_ledger_pending").where("status", "==", "OPEN").limit(5).get();
      if (!openAny.empty) {
        console.error(`[NS-LEDGER-PENDING][ALERT] 열린 원장 보류 ${openAny.size}건+ — 해소 전 일괄 이관 중단`);
        return {dryRun: false, halted: true, reason: "OPEN_LEDGER_PENDING", openPending: openAny.docs.map((d) => d.id), report: []};
      }
    }
    // 건별 해소: 사용자 1명 · 정해진 해소 · 사유 · requestId(재전송 멱등)
    let res0: {name: string; def: typeof SRV_NS_RESOLUTIONS[string]; reason: string; requestId: string} | null = null;
    if (resolution != null) {
      const def = SRV_NS_RESOLUTIONS[resolution];
      if (!def) throw new HttpsError("invalid-argument", `resolution 은 ${Object.keys(SRV_NS_RESOLUTIONS).join("|")} 중 하나입니다.`);
      if (!Array.isArray(uids) || uids.length !== 1) throw new HttpsError("invalid-argument", "해소는 사용자 1명씩만 가능합니다(uids 1개).");
      if (!expSet) {
        throw new HttpsError("invalid-argument", "해소할 열린 보류 전부(expectedOpenPending)를 명시해야 합니다 — 검토하지 않은 보류를 함께 닫지 않습니다.",
          {code: "EXPECTED_SET_REQUIRED"});
      }
      res0 = {name: resolution, def, reason: srvRequireReasonNs(resolveReason), requestId: srvRequireRequestIdNs(requestId)};
    }
    let targets: string[];
    let next: string | null = null;
    if (Array.isArray(uids) && uids.length > 0) targets = uids.slice(0, 200);
    else {
      let q = db.collection("users").orderBy(admin.firestore.FieldPath.documentId()).limit(Math.min(Math.max(Number(limit ?? 100), 1), 300));
      if (cursor) q = q.startAfter(cursor);
      const s = await q.get(); targets = s.docs.map((d) => d.id);
      next = s.docs.length > 0 && s.docs.length === Math.min(Math.max(Number(limit ?? 100), 1), 300) ? s.docs[s.docs.length - 1].id : null;
    }
    const report: Array<Record<string, unknown>> = [];
    for (const uid of targets) {
      const r = await db.runTransaction(async (tx) => {
        const ref = db.collection("users").doc(uid); const s = await tx.get(ref);
        if (!s.exists) return {uid, status: "NO_USER"};
        const u0 = s.data()!;
        const before = {count: Number(u0["noShowCount"] ?? 0), datesMs: srvNsMsList(u0["noShowDates"]), recent: Number(u0["recentNoShowCount"] ?? 0),
          restriction: srvEffectiveRestriction(srvReadRestrictionParts(u0)).until?.toMillis() ?? null};
        // 건별 해소: 원인 확인 → 원본 근거 확인 → 구 필드 바로잡기(메모리) → 바로잡힌 문서로 이관
        let fix: Record<string, unknown> | null = null; let planReason0: string | null = null; let evNote: string | null = null;
        const resLogRef = res0 ? db.collection("noshow_ledger_resolution_log").doc(res0.requestId) : null;
        let insufficient: string | null = null; let openForRes: FirebaseFirestore.QueryDocumentSnapshot[] = []; let requireAll = false;
        if (res0 && resLogRef) {
          const prev = await tx.get(resLogRef);
          if (prev.exists) {
            // [NS-PENDING-SET][NS-RID] 재전송은 같은 사용자·대상 집합·해소·실행자·사유(앞뒤 공백 제외)일 때만 REPLAY.
            //   하나라도 다르면 다른 요청이다 — 성공으로 돌려주지 않고 거절한다. 최초 감사 기록(사유·실행자)은 바꾸지 않는다.
            const pd = prev.data()!;
            const diff: string[] = [];
            if (pd["uid"] !== uid) diff.push("uid");
            if (pd["resolution"] !== res0.name) diff.push("resolution");
            if (typeof pd["targetPendingKey"] !== "string" || pd["targetPendingKey"] !== srvNsSetKey(expSet!)) diff.push("targetPending");
            if (pd["callerUid"] !== authUid) diff.push("caller");
            if (pd["reason"] !== res0.reason) diff.push("reason");
            if (diff.length) {
              throw new HttpsError("already-exists", "이 requestId 는 다른 요청에 이미 쓰였습니다. 새 결정이면 새 requestId 로 보내세요.", {code: "REQUEST_ID_REUSED", differs: diff});
            }
            return {uid, status: "REPLAY", result: pd["status"], resolution: pd["resolution"], requestId: res0.requestId};
          }
          // [NS-PENDING-SET] 지금 열린 보류 집합 == 확인한 집합. 하나라도 새로 열림·해소·재발(발생 번호 변화)이면 아무것도 쓰지 않고 거절.
          const openNow = await srvNsOpenPending(tx, uid);
          const nowSet = openNow.map((p) => ({id: p.id, occurrence: Number(p.data()["occurrence"] ?? 0)}))
            .sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
          if (srvNsSetKey(nowSet) !== srvNsSetKey(expSet!)) {
            throw new HttpsError("failed-precondition", "열린 보류가 그 사이 바뀌었습니다. 다시 확인해주세요.",
              {code: "PENDING_CHANGED", current: nowSet, expected: expSet});
          }
          const p0 = await srvNsLedgerForWrite(tx, uid, u0);
          if (p0.ok) throw new HttpsError("failed-precondition", "불명확 상태가 아닙니다(해소할 것이 없음).");
          planReason0 = p0.reason ?? "UNKNOWN";
          if (!res0.def.reasons.includes(planReason0)) throw new HttpsError("failed-precondition", `해소 ${res0.name} 은 ${planReason0} 에 쓸 수 없습니다(허용: ${res0.def.reasons.join(",")}).`);
          openForRes = openNow;
          // [NS-PENDING-SET] 열린 보류마다 그 원인에 이 해소를 쓸 수 있어야 한다. 하나라도 아니면 일부만 닫지 않고 전체를 수동 조사로 남긴다.
          const foreign = openForRes.filter((p) => !res0!.def.reasons.includes(String(p.data()["reason"] ?? "UNKNOWN")));
          if (foreign.length > 0) {
            insufficient = `원인이 다른 보류가 섞여 있음(${foreign.map((p) => `${p.id}:${String(p.data()["reason"] ?? "UNKNOWN")}`).join(", ")}) — ${res0.name} 은 ${res0.def.reasons.join("/")} 에만 쓸 수 있습니다`;
          } else {
            const ev = await res0.def.evidence(tx, uid, u0);
            if (!ev.ok) insufficient = ev.why; else { fix = ev.fix; evNote = ev.note; requireAll = ev.requireAllAttributed; }
          }
        }
        const u = fix ? {...u0, ...fix} : u0;
        const plan = insufficient ? null : await srvNsLedgerForWrite(tx, uid, u);
        if (res0 && !insufficient && plan) {
          if (!plan.ok) insufficient = `바로잡은 뒤에도 이관할 수 없음(${plan.reason})`;
          else if (requireAll && plan.unattributed > 0) insufficient = `원본과 맞지 않는 날짜 ${plan.unattributed}개(근태·취소·apply 어느 것과도 하나로 대응되지 않음)`;
        }
        if (res0 && resLogRef && insufficient) {
          // 근거 부족 — 사용자 문서는 그대로, 보류 유지 + 수동 조사 표시(같은 requestId 재전송은 이 결과를 돌려준다)
          if (!isDry) {
            for (const p of openForRes) tx.update(p.ref, {manualInvestigation: {resolution: res0.name, why: insufficient, requestId: res0.requestId, at: admin.firestore.FieldValue.serverTimestamp()}});
            tx.set(resLogRef, {uid, requestId: res0.requestId, resolution: res0.name, status: "EVIDENCE_INSUFFICIENT", why: insufficient, reason: res0.reason,
              targetPending: expSet, targetPendingKey: srvNsSetKey(expSet!),
              planReason: planReason0, callerUid: authUid, before, at: admin.firestore.FieldValue.serverTimestamp()});
          }
          console.error(`[NS-LEDGER-PENDING][ALERT] 해소 근거 부족 uid=${uid} ${res0.name}: ${insufficient} — 보류 유지·수동 조사`);
          return {uid, status: "EVIDENCE_INSUFFICIENT", why: insufficient, resolution: res0.name, pendingOpen: openForRes.length};
        }
        if (!plan) throw new HttpsError("internal", "plan 없음");
        if (!plan.ok) {
          // [X5-GUARD] 원장과 무관하게 활성 제한의 성분을 봉인한다(값은 그대로) — 구 writer 가 restrictedUntil 을 덮어써도 원래 값이 남는다
          const sealNeeded = u0["restrictedUntil"] != null && u0["restrictionParts"] == null;
          if (!isDry) {
            if (sealNeeded) tx.update(ref, srvRestrictionUpdates(srvReadRestrictionParts(u0)));
            tx.set(db.collection("noshow_ledger_migration_log").doc(uid), {uid, status: "SKIPPED", reason: plan.reason, before, restrictionSealed: sealNeeded, at: admin.firestore.FieldValue.serverTimestamp()});
          }
          return {uid, status: "SKIPPED", reason: plan.reason, before, restrictionSealed: sealNeeded && !isDry};
        }
        // 보류 재적용(읽기 단계) — 이관이 불명확해 보류됐던 새 writer 의 변경을 이제 확정된 원장에 반영
        const open = await srvNsOpenPending(tx, uid);
        const rp = await srvNsReplayPending(tx, open, plan.ledger);
        const replayed = rp.added + rp.removed > 0;
        const d = srvDeriveFromLedger(rp.ledger);
        const parts = srvReadRestrictionParts(u);
        const after = {count: d.count, datesMs: d.dates.map((t) => t.toMillis()).sort((a, b) => a - b), recent: d.recent,
          restriction: srvEffectiveRestriction(parts).until?.toMillis() ?? null};
        // [.56] 미리보기도 해소와 같은 자동 제한 예측(replayUpd 와 같은 규칙) — 처리 효과를 확인 전에 보인다.
        if (replayed) {
          const pp = srvReadRestrictionParts(u);
          if (d.recent < 3) delete pp.auto;
          const allMs = Object.values(rp.ledger).filter((e) => e.at != null).map((e) => e.at!.toMillis());
          for (const e of rp.addedEntries) {
            const at = e.at?.toMillis();
            if (at == null) continue;
            const inWin = allMs.filter((m) => m <= at && m >= at - 90 * 24 * 60 * 60 * 1000).length;
            const until = at + 24 * 60 * 60 * 1000;
            if (inWin >= 3 && until > Date.now() && (pp.auto == null || pp.auto.toMillis() < until)) {
              pp.auto = admin.firestore.Timestamp.fromMillis(until);
            }
          }
          after.restriction = srvEffectiveRestriction(pp).until?.toMillis() ?? null;
        }
        const status = u["noShowLedgerMigratedAt"] != null && !plan.changed && open.length === 0 && !fix ? "ALREADY" : "MIGRATED";
        if (!isDry && status === "MIGRATED") {
          // 재적용이 횟수를 바꾸면 원장 writer 와 같은 공용 갱신(파생 횟수·날짜·자동 제한 + 차이 쓰기 + 동기화)
          //   자동 제한은 '그 벌점이 났을 때 + 1일'(_compute90dRestriction 과 같은 규칙)이다 — 재적용 시각이 아니라
          //   재적용한 항목의 시각으로 판정해, 이미 끝났어야 할 제한을 새로 만들지 않는다.
          const replayUpd = (): Record<string, unknown> => {
            const o = srvLedgerUserUpdates(u, rp.ledger, "remove"); const p = srvReadRestrictionParts(u);
            if (d.recent < 3) delete p.auto;
            const all = Object.values(rp.ledger).filter((e) => e.at != null).map((e) => e.at!.toMillis());
            for (const e of rp.addedEntries) {
              const at = e.at?.toMillis(); if (at == null) continue;
              const inWin = all.filter((m) => m <= at && m >= at - 90 * 24 * 60 * 60 * 1000).length;
              const until = at + 24 * 60 * 60 * 1000;
              if (inWin >= 3 && until > Date.now() && (p.auto == null || p.auto.toMillis() < until)) p.auto = admin.firestore.Timestamp.fromMillis(until);
            }
            return {...o, ...srvRestrictionUpdates(p)};
          };
          const upd: Record<string, unknown> = replayed ?
            {...replayUpd(), noShowLedgerMigratedAt: admin.firestore.FieldValue.serverTimestamp()} :
            {...srvRestrictionUpdates(parts), recentNoShowCount: d.recent, noShowLedgerSync: {count: d.count, datesMs: after.datesMs}, noShowLedgerMigratedAt: admin.firestore.FieldValue.serverTimestamp()};
          for (const [k, e] of Object.entries(rp.ledger)) upd["noShowPenaltyLedger." + k] = e;
          if (replayed) for (const k of Object.keys(plan.ledger)) if (!(k in rp.ledger)) upd["noShowPenaltyLedger." + k] = admin.firestore.FieldValue.delete();
          tx.update(ref, fix ? {...fix, ...upd} : upd); // 해소로 바로잡은 구 필드(재적용이 있으면 파생값이 덮는다)
          srvNsResolvePending(tx, open, fix ? "resolution" : "migration");
          if (res0 && resLogRef) {
            tx.set(resLogRef, {uid, requestId: res0.requestId, resolution: res0.name, status: "RESOLVED", evidence: evNote, meaning: res0.def.meaning, reason: res0.reason, planReason: planReason0,
              targetPending: expSet, targetPendingKey: srvNsSetKey(expSet!),
              callerUid: authUid, fix, before, after, replayedPending: open.map((p) => p.id), at: admin.firestore.FieldValue.serverTimestamp()});
          }
          tx.set(db.collection("noshow_ledger_migration_log").doc(uid), {uid, status, before, after, attributed: plan.attributed, unattributed: plan.unattributed,
            replayedPending: open.map((p) => p.id), replayAdded: rp.added, replayRemoved: rp.removed,
            keys: Object.keys(rp.ledger), at: admin.firestore.FieldValue.serverTimestamp()});
        }
        return {uid, status, before, after, attributed: plan.attributed, unattributed: plan.unattributed, replayAdded: rp.added, replayRemoved: rp.removed, pendingOpen: open.length};
      });
      report.push(r);
    }
    // [NS-PENDING-DEST] 보류 요약(읽기만) — 해소 결과를 반영한 뒤의 현재 값. 원장 항목 원문(entry)은 싣지 않는다.
    if (wantPending && Array.isArray(uids) && uids.length === 1) {
      const ms = (t: unknown) => (t && typeof (t as admin.firestore.Timestamp).toMillis === "function" ? (t as admin.firestore.Timestamp).toMillis() : null);
      const ps = await db.collection("noshow_ledger_pending").where("uid", "==", uids[0]).limit(50).get();
      const pending = ps.docs.map((d) => { const v = d.data(); const mi = v["manualInvestigation"] as Record<string, unknown> | undefined;
        return {id: d.id, status: v["status"] ?? null, occurrence: Number(v["occurrence"] ?? 0), reason: v["reason"] ?? null, cause: v["cause"] ?? null,
          applicationId: v["applicationId"] ?? null, day: v["day"] ?? null, atMs: ms(v["at"]), firstSeenAtMs: ms(v["firstSeenAt"]),
          resolvedAtMs: ms(v["resolvedAt"]), resolvedBy: v["resolvedBy"] ?? null,
          manualInvestigation: mi ? {resolution: mi["resolution"] ?? null, why: mi["why"] ?? null, atMs: ms(mi["at"])} : null}; });
      return {dryRun: isDry, count: report.length, nextCursor: next, report, pending};
    }
    return {dryRun: isDry, count: report.length, nextCursor: next, report};
  }
);

// ═══════════════════════════════════════════════════════════
// [NS-RECONCILE-SCAN] 정합 스캔 — 이벤트가 끝내 처리되지 않은 날(재시도 소진·24시간 컷·전환 공백·트리거 미배포)을 찾아 복구
// ═══════════════════════════════════════════════════════════
//   대상 = 트리거와 같은 분류 함수(srvIsLongTermApplication)가 장기로 보는 지원서 전부.
//     세 출처를 차례로 돈다 — type=='long_term' / workDays!=null / workEndDate!=null — 각 출처에서 분류 함수로 다시 거르고,
//     앞 출처가 이미 다룬 지원서는 뒤 출처에서 건너뛴다(중복 판정 없음).
//   지원서마다 다시 판정하는 날 = 근태가 있는 날 + 보관 기록이 있는 날 + 휴무·휴무취소·추가근무 요청의 대상 날
//     (지금 휴무가 아닌 요청 날은 생성 허용 — 휴무 취소 재판정). 이 집합 밖의 날은 판정을 바꿀 근거가 없다.
//   체크포인트 = (출처, 지원서, 그 지원서 안에서 마지막으로 끝낸 날). 시간 예산은 날 단위로 확인한다.
//   실패한 날은 건너뛰지 않는다: 그 날에서 멈추고 다음 실행이 그 날부터 다시 한다. 같은 날이 3번 실패하면
//     attendance_reconcile_stuck 에 남겨(경보) 다음 날로 넘어가고, 보류된 날은 매 실행 앞에서 다시 시도한다(성공하면 삭제).
//   동시 실행은 리스로 막는다. 지표(한 바퀴 시작·소요·실행 수·보류 수)를 남기고 지연·보류는 console.error 경보로 낸다.
const SRV_NS_SCAN_BUDGET_MS = 400 * 1000;
const SRV_NS_SCAN_LEASE_MS = 15 * 60 * 1000;
const SRV_NS_SCAN_PAGE = 100;
const SRV_NS_SCAN_FAIL_LIMIT = 3;
const SRV_NS_SCAN_PASS_ALERT_MS = 24 * 60 * 60 * 1000;
const SRV_NS_SCAN_SOURCES = ["type", "workDays", "workEndDate"] as const;
type NsScanSource = typeof SRV_NS_SCAN_SOURCES[number];

function srvNsScanSourceQuery(src: NsScanSource): FirebaseFirestore.Query {
  const col = db.collection("applications");
  if (src === "type") return col.where("type", "==", "long_term").orderBy(admin.firestore.FieldPath.documentId());
  return col.where(src, "!=", null).orderBy(src).orderBy(admin.firestore.FieldPath.documentId());
}
// 앞 출처가 이미 다룬 지원서인가(뒤 출처에서 건너뛰기 위한 판정 — 앞 출처의 쿼리 조건과 같다)
function srvNsScanOwnedByEarlier(src: NsScanSource, a: FirebaseFirestore.DocumentData): boolean {
  if (src === "type") return false;
  if (a["type"] === "long_term") return true;
  if (src === "workEndDate") return a["workDays"] != null;
  return false;
}
async function srvNsScanDaysOf(applicationId: string, a: FirebaseFirestore.DocumentData): Promise<{days: string[]; createDays: string[]}> {
  const leaveNow = new Set(srvNsDayKeysOf(a["leaveDates"]));
  const createDays = await srvNsLeaveRequestDays(applicationId, leaveNow);
  const [atts, exs] = await Promise.all([srvNsListByApp("attendance", applicationId), srvNsListByApp("attendance_exemptions", applicationId)]);
  const days = new Set<string>(createDays);
  for (const d of atts) { const k = srvNsDayKeyOfAtt(d.id, d.data()); if (k) days.add(k); }
  for (const d of exs) { const k = d.data()["day"] as string | undefined; if (k) days.add(k); }
  return {days: [...days].sort(), createDays};
}
async function srvNsLeaveRequestDays(applicationId: string, leaveNow: Set<string>): Promise<string[]> {
  const q = await db.collection("schedule_change_requests").where("applicationId", "==", applicationId).get();
  const out = new Set<string>();
  for (const d of q.docs) {
    const t = String(d.data()["requestType"] ?? "");
    if (!["LEAVE", "NO_WORK", "CANCEL_LEAVE", "EXTRA_WORK"].includes(t)) continue;
    const td = srvAsDateNs(d.data()["targetDate"]);
    if (!td) continue;
    const k = String(srvKstDateNum(td));
    if (!leaveNow.has(k)) out.add(k);
  }
  return [...out];
}

type NsScanState = {src?: NsScanSource; appId?: string | null; dayDone?: string | null; failKey?: string | null; failCount?: number};
// ─── [X5-GUARD] 명시 출처 제한 감시 ─────────────────────────────────────
//   구 writer(배포 64397 의 트리거·취소·apply·리셋)는 restrictedUntil 만 덮어쓰거나 지우고 restrictionSource·restrictionParts 는
//   건드리지 않는다(X5: 영구·수동 제한 소실). 성분이 봉인된 사용자는 원래 값이 restrictionParts.base 에 남으므로,
//   restrictedUntil 이 그보다 낮거나 없으면 되돌린다(감사 기록 + 경보). 대상 출처: 수동·영구·확인되지 않은 연장.
//   'legacy' base 는 대상이 아니다 — 실제로는 구 자동 제한이라, 구 writer 가 지운 것을 되살리면 안 된다.
//   봉인 전(성분 없음) 영구 제한이 낮아진 흔적(출처 permanent 인데 9999 미만)은 원래 값을 모르므로 감지·경보만 한다.
const SRV_RESTRICTION_GUARD_SOURCES = ["manual", "permanent", "unverified"];
type NsGuardResult = {checked: number; repaired: number; unsealedLowered: number; failed: number};

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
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
};
