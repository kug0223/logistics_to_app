// common/noshow.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {db} from "./firebase";
import {kstYmdStartMs, srvNoShowDayKey} from "./kst";

function srvAlreadyNoShowPenalizedForDay(
  appData: FirebaseFirestore.DocumentData | undefined,
  dayKey: string | null
): boolean {
  if (dayKey == null) return false;
  const days = appData?.noShowPenaltyDays;
  if (days && typeof days === "object" && (days as Record<string, unknown>)[dayKey]) return true;
  if (appData?.noShowPenaltyAppliedAt) {
    const primary = srvNoShowDayKey(appData.workDate as admin.firestore.Timestamp | undefined);
    if (primary != null && primary === dayKey) return true;
  }
  return false;
}
function srvLedgerKey(applicationId: string, kstDayKey: string): string {
  return `${applicationId}__${kstDayKey}`;
}
interface NsLedgerEntry { at?: admin.firestore.Timestamp; source?: string; day?: string; applicationId?: string; att?: string }
function srvDeriveFromLedger(
  ledger: Record<string, NsLedgerEntry> | undefined
): {count: number; recent: number; dates: admin.firestore.Timestamp[]} {
  const entries = ledger && typeof ledger === "object" ? Object.values(ledger) : [];
  const valid = entries.filter((e) => e && e.at && typeof e.at.toMillis === "function") as Required<Pick<NsLedgerEntry, "at">>[];
  const cutoff = Date.now() - 90 * 24 * 60 * 60 * 1000;
  return {
    count: valid.length,
    recent: valid.filter((e) => e.at.toMillis() >= cutoff).length,
    dates: valid.map((e) => e.at),
  };
}
// [RESTRICTION-PARTS] 제한은 두 성분으로 기록한다. restrictedUntil 은 reader 호환용 '유효값' = 두 성분 중 더 늦은 시각.
//   base : 수동·영구·출처 불명(레거시) 제한. 자동 경로(노쇼 writer·리셋)는 만들지도 지우지도 않는다 — 명시적 해제만.
//   auto : 최근 90일 3건 이상의 자동 제한. 원장 writer(add/remove)와 리셋만 소유한다.
//   KST 9999-01-01 이후 시각은 restrictionSource 가 없어도 영구로 판정한다(CheckIn 00075 와 같은 경계).
const SRV_PERMANENT_RESTRICTION_MS = kstYmdStartMs(9999, 1, 1);
function srvIsPermanentRestrictionMs(ms: number): boolean {
  return ms >= SRV_PERMANENT_RESTRICTION_MS;
}
interface RestrictionParts {
  base?: admin.firestore.Timestamp; baseSource?: string; auto?: admin.firestore.Timestamp;
  lastMismatch?: {observedUntil: admin.firestore.Timestamp | null; recordedUntil: admin.firestore.Timestamp | null; at: admin.firestore.Timestamp};
}
// restrictedUntil 하나만 있던 문서(레거시)나 콘솔에서 restrictedUntil 을 고친 문서를 성분으로 해석한다.
function srvBasePartFromUntil(ru: admin.firestore.Timestamp, source: string | undefined): RestrictionParts {
  if (source != null && source !== "auto") return {base: ru, baseSource: source};
  if (srvIsPermanentRestrictionMs(ru.toMillis())) return {base: ru, baseSource: "permanent"};
  if (source === "auto") return {auto: ru};
  return {base: ru, baseSource: "legacy"};
}
function srvEffectiveRestriction(p: RestrictionParts): {until: admin.firestore.Timestamp | null; source: string | null} {
  const b = p.base ? p.base.toMillis() : null;
  const a = p.auto ? p.auto.toMillis() : null;
  if (b == null && a == null) return {until: null, source: null};
  if (a == null || (b != null && b >= a)) return {until: p.base!, source: p.baseSource ?? "legacy"};
  return {until: p.auto!, source: "auto"};
}
function srvReadRestrictionParts(user: FirebaseFirestore.DocumentData): RestrictionParts {
  const ru = user["restrictedUntil"] as admin.firestore.Timestamp | undefined;
  const source = user["restrictionSource"] as string | undefined;
  const stored = user["restrictionParts"] as RestrictionParts | undefined;
  if (stored && typeof stored === "object") {
    const parts: RestrictionParts = {};
    if (stored.base) { parts.base = stored.base; parts.baseSource = stored.baseSource ?? "legacy"; }
    if (stored.auto) parts.auto = stored.auto;
    if (stored.lastMismatch) parts.lastMismatch = stored.lastMismatch;
    const eff = srvEffectiveRestriction(parts);
    const ruMs = ru ? ru.toMillis() : null;
    const effMs = eff.until ? eff.until.toMillis() : null;
    if (ruMs === effMs) return parts;
    // [UNVERIFIED-EDIT] 기록된 성분과 restrictedUntil 이 다르다 = CF 밖(콘솔 등)에서 고쳤다. 출처를 확정할 수 없으므로
    //   자동 경로(정정·리셋·새 벌점)는 그 제한을 지우거나 단축하지 않는다.
    //   · 관찰값이 더 늦다 → base 로 채택(명시 출처가 auto 외면 그 출처, KST 9999 이후면 permanent, 그 외 'unverified').
    //   · 관찰값이 더 이르거나 지워졌다 → 받아들이지 않는다(기록 유지). 해제·단축은 감사 가능한 명시적 경로로만.
    //   어느 경우든 불일치를 lastMismatch 로 남긴다(진단).
    if (ruMs != null && (effMs == null || ruMs > effMs) && (!parts.base || parts.base.toMillis() < ruMs)) {
      const permanent = srvIsPermanentRestrictionMs(ruMs);
      parts.base = ru!;
      parts.baseSource = source != null && source !== "auto" ? source : (permanent ? "permanent" : "unverified");
    }
    parts.lastMismatch = {observedUntil: ru ?? null, recordedUntil: eff.until ?? null, at: admin.firestore.Timestamp.now()};
    return parts;
  }
  return ru ? srvBasePartFromUntil(ru, source) : {};
}
function srvRestrictionUpdates(p: RestrictionParts): Record<string, unknown> {
  const eff = srvEffectiveRestriction(p);
  const stored: Record<string, unknown> = {};
  if (p.base) { stored.base = p.base; stored.baseSource = p.baseSource ?? "legacy"; }
  if (p.auto) stored.auto = p.auto;
  if (p.lastMismatch) stored.lastMismatch = p.lastMismatch;
  return {
    restrictionParts: stored,
    restrictedUntil: eff.until ?? admin.firestore.FieldValue.delete(),
    restrictionSource: eff.source ?? admin.firestore.FieldValue.delete(),
  };
}
// [F1] 원장 → 파생 사용자 필드 + 자동 성분. 새 벌점(add)과 정정(remove)을 분리한다. base 성분은 어느 쪽도 건드리지 않는다.
//   add    : 최근 90일 3건 이상이면 auto = now+1일(배포본과 같음 — 매 노쇼 갱신). 3건 미만이면 auto 불변.
//   remove : 정정은 auto 를 새로 연장하지 않는다. 정정 후 3건 이상 → auto 그대로. 3건 미만 → auto 해제.
function srvLedgerUserUpdates(
  curUser: FirebaseFirestore.DocumentData,
  newLedger: Record<string, NsLedgerEntry>,
  mode: "add" | "add-at-event" | "remove"
): Record<string, unknown> {
  const d = srvDeriveFromLedger(newLedger);
  const parts = srvReadRestrictionParts(curUser);
  if (mode === "add-at-event") {
    // [NS-TRIGGER-RETRY] 원장의 각 사건 E: [E−90일, E] 에 3건 이상이면 제한 [E, E+1일] (저장된 at 그대로 읽음 — 옛 항목을 고쳐 쓰지 않는다)
    //   늦게 온 앞선 사건이 이미 반영된 뒤 사건의 3건째가 될 수 있어 새 사건만이 아니라 아직 안 끝난 사건 전부를 본다(도착 순서 무관).
    //   제한 = 지금 남은 부분만(보류 재적용과 같은 식) · 더 긴 자동 제한은 줄이지 않는다
    const DAY_MS = 24 * 60 * 60 * 1000;
    const all = d.dates.map((t) => t.toMillis());
    let until: number | null = null;
    for (const at of all) {
      if (at + DAY_MS <= Date.now()) continue;
      const inWin = all.filter((m) => m <= at && m >= at - 90 * DAY_MS).length;
      if (inWin >= 3 && (until == null || at + DAY_MS > until)) until = at + DAY_MS;
    }
    if (until != null && (parts.auto == null || parts.auto.toMillis() < until)) parts.auto = admin.firestore.Timestamp.fromMillis(until);
  } else if (mode === "add") {
    const autoRestriction = _compute90dRestriction(d.dates, false);
    if (autoRestriction !== null) parts.auto = admin.firestore.Timestamp.fromDate(autoRestriction);
  } else if (d.recent < 3) {
    delete parts.auto;
  }
  const out: Record<string, unknown> = {
    noShowCount: d.count,
    recentNoShowCount: d.recent,
    noShowDates: d.dates,
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    ...srvRestrictionUpdates(parts),
  };
  // [NS-LEDGER-MIGRATION] 저장된 원장과 다른 항목(이관·흡수로 생긴 항목, 구 writer 가 지운 항목)을 점 표기로 맞춘다.
  //   호출부가 자기 항목을 다시 쓰는 것은 같은 키·같은 값이라 충돌하지 않는다.
  const stored = (curUser.noShowPenaltyLedger as Record<string, NsLedgerEntry> | undefined) ?? {};
  for (const [k, e] of Object.entries(newLedger)) if (!(k in stored)) out["noShowPenaltyLedger." + k] = e;
  for (const k of Object.keys(stored)) if (!(k in newLedger)) out["noShowPenaltyLedger." + k] = admin.firestore.FieldValue.delete();
  // 동기화 값 — 다음 writer 가 구 writer 의 끼어듦(구 필드 변화)을 알아보는 기준
  out.noShowLedgerSync = {count: d.count, datesMs: d.dates.map((t) => t.toMillis()).sort((a, b) => a - b)};
  if (curUser.noShowLedgerMigratedAt == null) out.noShowLedgerMigratedAt = admin.firestore.FieldValue.serverTimestamp();
  return out;
}


// ═══════════════════════════════════════════════════════════
// [NS-LEDGER-MIGRATION] 구 벌점(원장 이전) → 원장 이관 · 혼합 구간 흡수
// ═══════════════════════════════════════════════════════════
//   구 writer(트리거·확정취소·apply)는 users.noShowCount +1 · noShowDates arrayUnion(ts) 만 남긴다(원장 없음).
//     트리거: 같은 ts 를 근태 noShowPenaltyTimestamp 에도 쓴다 → (지원서, 근태 workDate 날) 로 되짚을 수 있다.
//     확정취소·apply: 지원서에 noShowPenaltyAppliedAt(serverTimestamp, ts 와 수 ms 차이) → ±10초로 대응.
//     구 리셋: 횟수 0·제한 해제, 날짜는 남긴다.
//   원장 writer 는 횟수·날짜를 원장만으로 다시 계산하므로, 이관 전 사용자에게 쓰면 구 벌점이 사라진다(측정 M5).
//   그래서 모든 원장 writer 는 쓰기 전에 같은 TX 에서 srvNsLedgerForWrite 를 거친다:
//     · 이관 표시 + 동기화 값(noShowLedgerSync)이 구 필드와 같다 → 저장된 원장 그대로(평상시, 추가 읽기 없음).
//     · 이관 전이거나 구 필드가 동기화 값과 다르다(= 구 writer 가 끼어듦) → 구 필드를 기준으로 원장을 맞춘다:
//         원장에 없는 구 날짜 = 구 writer 가 넣은 벌점 → 출처에 대응해 넣는다(대응 못 하면 출처 미상 legacy 항목 — 추측하지 않는다).
//         동기화 때 있었는데 지금 구 날짜에 없는 원장 항목 = 구 writer 가 지운 벌점(정정) → 원장에서도 뺀다.
//         동기화 뒤 구 횟수만 0 이 됨(날짜 그대로) = 구 리셋 → 원장을 비운다.
//     · 그 밖에 구 횟수와 날짜 수가 맞지 않으면 불명확 → ok:false. writer 는 원장을 바꾸지 않고 보류 기록을 남긴다(경보).
const SRV_NS_LEGACY_APPLY_TOLERANCE_MS = 10 * 1000;

type NsLedgerPlan = {ok: boolean; reason?: string; ledger: Record<string, NsLedgerEntry>; changed: boolean;
  attributed: number; unattributed: number; removed: number; legacyReset: boolean};

function srvNsMsList(v: unknown): number[] {
  if (!Array.isArray(v)) return [];
  return (v as unknown[]).map((t) => (t as {toMillis?: () => number})?.toMillis?.()).filter((x): x is number => typeof x === "number").sort((a, b) => a - b);
}
function srvNsSameMs(a: number[], b: number[]): boolean {
  if (a.length !== b.length) return false;
  const x = [...a].sort((p, q) => p - q), y = [...b].sort((p, q) => p - q);
  return x.every((v, i) => v === y[i]);
}

// 구 날짜(ms) → 원장 항목. 출처에 대응되지 않으면 legacy__{ms}.
async function srvNsAttributeLegacyDates(
  tx: FirebaseFirestore.Transaction | null, uid: string, msList: number[], usedKeys: Set<string>
): Promise<Record<string, NsLedgerEntry>> {
  const out: Record<string, NsLedgerEntry> = {};
  if (msList.length === 0) return out;
  const run = (q: FirebaseFirestore.Query) => (tx ? tx.get(q) : q.get());
  const attByMs = new Map<number, {id: string; data: FirebaseFirestore.DocumentData}>();
  for (let i = 0; i < msList.length; i += 30) {
    const chunk = msList.slice(i, i + 30).map((ms) => admin.firestore.Timestamp.fromMillis(ms));
    const s = await run(db.collection("attendance").where("userId", "==", uid).where("noShowPenaltyTimestamp", "in", chunk));
    for (const d of s.docs) {
      const ms = (d.data()["noShowPenaltyTimestamp"] as admin.firestore.Timestamp | undefined)?.toMillis();
      if (ms != null && !attByMs.has(ms)) attByMs.set(ms, {id: d.id, data: d.data()});
    }
  }
  const apps = (await run(db.collection("applications").where("uid", "==", uid).where("noShowPenaltyAppliedAt", "!=", null))).docs;
  for (const ms of msList) {
    const at = admin.firestore.Timestamp.fromMillis(ms);
    const att = attByMs.get(ms);
    const appHit = apps.some((a) => {
      const m = (a.data()["noShowPenaltyAppliedAt"] as admin.firestore.Timestamp | undefined)?.toMillis();
      return m != null && Math.abs(m - ms) <= SRV_NS_LEGACY_APPLY_TOLERANCE_MS;
    });
    if (att && appHit) {
      // 같은 시각이 근태(트리거)와 지원서(취소·apply) 두 출처에 다 맞는다 — 어느 쪽인지 추측하지 않는다(출처 미상으로 보존)
      out[`legacy__${ms}`] = {at, source: "legacy"}; usedKeys.add(`legacy__${ms}`);
      continue;
    }
    if (att) {
      const appId = att.data["applicationId"] as string | undefined;
      const day = srvNoShowDayKey(att.data["workDate"] as admin.firestore.Timestamp | undefined);
      const key = appId && day ? srvLedgerKey(appId, day) : null;
      if (key && !usedKeys.has(key)) { usedKeys.add(key); out[key] = {at, source: "trigger", day: day!, applicationId: appId, att: att.id}; continue; }
    }
    const app = apps.find((a) => {
      const m = (a.data()["noShowPenaltyAppliedAt"] as admin.firestore.Timestamp | undefined)?.toMillis();
      return m != null && Math.abs(m - ms) <= SRV_NS_LEGACY_APPLY_TOLERANCE_MS;
    });
    if (app) {
      const day = srvNoShowDayKey(app.data()["workDate"] as admin.firestore.Timestamp | undefined);
      const key = day ? srvLedgerKey(app.id, day) : null;
      if (key && !usedKeys.has(key)) {
        usedKeys.add(key);
        out[key] = {at, source: app.data()["cancelReason"] === "SAME_DAY_CANCEL" ? "cancel" : "apply", day: day!, applicationId: app.id};
        continue;
      }
    }
    out[`legacy__${ms}`] = {at, source: "legacy"}; // 출처 미상 — 날짜·횟수 보존용, 어느 날로도 추측하지 않는다
    usedKeys.add(`legacy__${ms}`);
  }
  return out;
}

async function srvNsLedgerForWrite(
  tx: FirebaseFirestore.Transaction | null, uid: string, u: FirebaseFirestore.DocumentData
): Promise<NsLedgerPlan> {
  const stored = {...((u["noShowPenaltyLedger"] as Record<string, NsLedgerEntry> | undefined) ?? {})};
  const legacyMs = srvNsMsList(u["noShowDates"]);
  const legacyCount = Number(u["noShowCount"] ?? 0);
  const sync = u["noShowLedgerSync"] as {count?: number; datesMs?: number[]} | undefined;
  const migrated = u["noShowLedgerMigratedAt"] != null;
  const base = {ledger: stored, changed: false, attributed: 0, unattributed: 0, removed: 0, legacyReset: false};
  if (migrated && sync && Number(sync.count ?? -1) === legacyCount && srvNsSameMs(sync.datesMs ?? [], legacyMs)) return {ok: true, ...base};
  // 이미 원장으로 기록된 사용자(이관 표시 도입 전 원장 writer) — 원장이 구 횟수와 맞고 구 날짜와 어긋나지 않으면 원장을 믿는다
  if (!migrated && Object.keys(stored).length > 0) {
    const sd = srvDeriveFromLedger(stored);
    if (sd.count === legacyCount && (legacyMs.length === 0 || srvNsSameMs(sd.dates.map((t) => t.toMillis()), legacyMs))) return {ok: true, ...base, changed: true};
  }
  // 구 리셋(동기화 뒤 횟수만 0, 날짜 그대로)
  if (migrated && sync && legacyCount === 0 && srvNsSameMs(sync.datesMs ?? [], legacyMs) && Number(sync.count ?? 0) > 0) {
    return {ok: true, ...base, ledger: {}, changed: true, removed: Object.keys(stored).length, legacyReset: true};
  }
  // 날짜 필드가 없거나 배열이 아니면 구 reader(_countRecentNoShows90d)는 저장된 recentNoShowCount 로 폴백한다 —
  //   그 값이 0 보다 크면 원장으로 옮길 날짜가 없어 최근 90일이 조용히 줄어든다 → 불명확, 건너뛴다.
  if (!migrated && !Array.isArray(u["noShowDates"]) && Number(u["recentNoShowCount"] ?? 0) > 0) {
    return {ok: false, ...base, reason: "LEGACY_RECENT_WITHOUT_DATES"};
  }
  if (legacyCount !== legacyMs.length) {
    return {ok: false, ...base, reason: legacyCount === 0 ? "LEGACY_RESET_DATES_REMAIN" : "LEGACY_COUNT_DATES_MISMATCH"};
  }
  const ledger: Record<string, NsLedgerEntry> = {...stored};
  const legacySet = new Set(legacyMs);
  const syncSet = new Set(sync?.datesMs ?? []);
  let removed = 0;
  // 동기화 때 있었는데 구 날짜에서 사라진 항목 = 구 writer 가 지운 벌점
  for (const [k, e] of Object.entries(stored)) {
    const ms = e.at?.toMillis?.();
    if (ms != null && !legacySet.has(ms) && (migrated ? syncSet.has(ms) : true)) { delete ledger[k]; removed++; }
  }
  const ledgerMs = new Set(Object.values(ledger).map((e) => e.at?.toMillis?.()).filter((x): x is number => x != null));
  const missing = legacyMs.filter((ms) => !ledgerMs.has(ms));
  const add = await srvNsAttributeLegacyDates(tx, uid, missing, new Set(Object.keys(ledger)));
  Object.assign(ledger, add);
  const unattributed = Object.keys(add).filter((k) => k.startsWith("legacy__")).length;
  // 이관 뒤 값이 구 필드와 같은가(횟수·날짜) — 다르면 쓰지 않는다
  const d = srvDeriveFromLedger(ledger);
  if (d.count !== legacyCount || !srvNsSameMs(d.dates.map((t) => t.toMillis()), legacyMs)) {
    return {ok: false, ...base, reason: "MIGRATION_EQUALITY_FAILED"};
  }
  return {ok: true, ledger, changed: removed > 0 || missing.length > 0 || !migrated, attributed: Object.keys(add).length - unattributed, unattributed, removed, legacyReset: false};
}

// 원장을 바꾸지 못한 변경 — 조용히 버리지 않고 남긴다(경보·수동 정리 대상)
function srvNsRecordLedgerPending(tx: FirebaseFirestore.Transaction, uid: string, reason: string, detail: Record<string, unknown>): void {
  const key = `${uid}__${String(detail["applicationId"] ?? "-")}__${String(detail["day"] ?? "-")}__${String(detail["cause"] ?? "-")}`;
  tx.set(db.collection("noshow_ledger_pending").doc(key), {uid, reason, ...detail, status: "OPEN", at: admin.firestore.FieldValue.serverTimestamp()}, {merge: true});
  console.error(`[NS-LEDGER-MIGRATION][ALERT] 원장 보류 uid=${uid} reason=${reason} ${JSON.stringify(detail)}`);
}

function _compute90dRestriction(
  noShowDates: admin.firestore.Timestamp[],
  includeCurrentEvent: boolean
): Date | null {
  const cutoff = new Date(Date.now() - 90 * 24 * 60 * 60 * 1000);
  const recent = noShowDates.filter((t) => t.toDate() >= cutoff).length +
    (includeCurrentEvent ? 1 : 0);
  if (recent < 3) return null;
  return new Date(Date.now() + 24 * 60 * 60 * 1000); // 1일 고정
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvAlreadyNoShowPenalizedForDay,
  srvLedgerKey,
  NsLedgerEntry,
  srvDeriveFromLedger,
  SRV_PERMANENT_RESTRICTION_MS,
  srvIsPermanentRestrictionMs,
  RestrictionParts,
  srvEffectiveRestriction,
  srvReadRestrictionParts,
  srvRestrictionUpdates,
  srvLedgerUserUpdates,
  srvNsMsList,
  srvNsLedgerForWrite,
  srvNsRecordLedgerPending,
};
