// notification/jobs.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onSchedule} from "firebase-functions/v2/scheduler";
import {onDocumentCreated} from "firebase-functions/v2/firestore";
import * as admin from "firebase-admin";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvPersistNotificationWithId} from "../common/notify";
import {_dispatchToMatchNotifications} from "../posting/shared";
import type {_ToMatchSlot} from "../posting/shared";
import {kstDayKey} from "../common/kst";
const NOTIF_JOB_LEASE_MS = 9 * 60 * 1000;
const NOTIF_JOB_MAX_ATTEMPTS = 5;

type SrvNotifJobOutcome = "done" | "skipped" | "busy" | "retry" | "failed" | "missing";

/** 공개 TO 의 지금 open 슬롯 → toMatch dispatch 입력(공개 직후 읽던 것과 같은 변환). */
async function srvToMatchSlotsOf(toId: string): Promise<_ToMatchSlot[]> {
  const openSlotsSnap = await db.collection("tos").doc(toId).collection("slots")
    .where("status", "==", "open").get();
  return openSlotsSnap.docs.flatMap((slotDoc) => {
    const sd = slotDoc.data();
    const slotDateTs = sd["date"] as admin.firestore.Timestamp | undefined;
    if (!slotDateTs) return [];
    const dateKey = kstDayKey(slotDateTs);
    const wds = (sd["workDetails"] as Record<string, unknown>[] | undefined) ?? [];
    // [Phase 8.1E.5] workDetailCounts canonical source only
    const wdc = (sd["workDetailCounts"] as Record<string, {confirmedCount?: number}> | undefined) ?? {};
    return [{
      dateKey,
      workDetails: wds.map((wd) => {
        const wdId = wd["wdId"] as string | undefined;
        const confirmedCount = wdId ? (wdc[wdId]?.confirmedCount ?? 0) : 0;
        return {
          workType: wd.workType as string,
          startTime: wd.startTime as string,
          endTime: wd.endTime as string,
          requiredCount: (wd.requiredCount as number) ?? 1,
          confirmedCount,
        };
      }),
    }];
  });
}

/** 작업 점유 — 유효 lease 가 있으면 busy · 끝난 작업이면 그 상태 · 아니면 running 으로 잡는다. */
async function srvClaimNotificationJob(
  ref: FirebaseFirestore.DocumentReference, nowMs: number
): Promise<{state: "claimed" | "busy" | "done" | "failed" | "missing"; data?: FirebaseFirestore.DocumentData;
  leaseToken?: string}> {
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) return {state: "missing"};
    const d = snap.data()!;
    if (d.status === "done") return {state: "done"};
    if (d.status === "failed") return {state: "failed"};
    const lease = d.leaseUntil as admin.firestore.Timestamp | null | undefined;
    if (d.status === "running" && lease && lease.toMillis() > nowMs) return {state: "busy"};
    const leaseToken = `${nowMs}_${Math.random().toString(36).slice(2, 10)}`;
    tx.update(ref, {
      status: "running", attempts: Number(d.attempts ?? 0) + 1, leaseToken,
      leaseUntil: admin.firestore.Timestamp.fromMillis(nowMs + NOTIF_JOB_LEASE_MS),
      startedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    return {state: "claimed", data: {...d, attempts: Number(d.attempts ?? 0) + 1}, leaseToken};
  });
}

/** 같은 lease 소유일 때만 결과를 쓴다(lease 가 넘어간 뒤의 늦은 결과는 버린다). */
async function srvFinishNotificationJob(
  ref: FirebaseFirestore.DocumentReference, leaseToken: string, update: Record<string, unknown>
): Promise<boolean> {
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists || snap.data()?.leaseToken !== leaseToken) return false;
    tx.update(ref, {...update, leaseUntil: null, leaseToken: null});
    return true;
  });
}

/**
 * 작업 하나 실행. trigger·sweeper 가 같은 함수를 부른다.
 *   retry = 이번 실행 실패(재시도 대상) · failed = 최대 시도 초과(관측만) · busy = 다른 실행이 점유 중.
 */
async function srvRunNotificationJob(jobId: string): Promise<SrvNotifJobOutcome> {
  const ref = db.collection(NOTIF_JOB_COL).doc(jobId);
  const nowMs = Date.now();
  const claim = await srvClaimNotificationJob(ref, nowMs);
  if (claim.state === "missing") return "missing";
  if (claim.state === "busy") return "busy";
  if (claim.state === "done") return "done";
  if (claim.state === "failed") return "failed";
  const job = claim.data!;
  const leaseToken = claim.leaseToken!;
  try {
    let progress: Record<string, unknown> = {};
    let skippedReason: string | null = null;
    if (job.kind === "toMatch") {
      const toId = job.toId as string;
      // 공개 뒤 삭제·비공개·마감이면 알리지 않는다(실행 시점 재검증).
      const toSnap = await db.collection("tos").doc(toId).get();
      const td = toSnap.data();
      if (!toSnap.exists || td?.isDeleted === true || td?.isPublished !== true ||
          !["ACTIVE", "FULL"].includes(td?.status as string)) {
        skippedReason = "TO_NOT_PUBLISHED";
      } else {
        const slots = await srvToMatchSlotsOf(toId);
        const r = await _dispatchToMatchNotifications(toId, job.businessId as string,
          job.businessCity as string, job.businessName as string, slots);
        progress = {...r};
        if (r.failed > 0) throw new Error(`toMatch 부분 실패 ${r.failed}건(성공 ${r.created} · 이미 ${r.skipped})`);
      }
    } else if (job.kind === "direct") {
      // 도메인 거래가 정한 수신자·결정적 id·본문 그대로 — 알림 문서 1개(이미 있으면 skip).
      const recipientUid = job.recipientUid as string;
      try {
        const r = await srvPersistNotificationWithId(recipientUid, job.notificationId as string,
          job.payload as Record<string, unknown>);
        progress = {created: r.created ? 1 : 0, suppressed: r.suppressed ? 1 : 0};
      } catch (e) {
        if ((e as {code?: number})?.code !== 6) throw e; // ALREADY_EXISTS = 이미 만든 알림
        progress = {skipped: 1};
      }
    } else {
      // [판정293 directMany §4-3-2] 모르는 kind 를 done 으로 닫지 않는다 — 알림 0 인데 '끝남' 이 되면 유실이 숨는다.
      //   failed(재시도 0 · 관측) · lastError 에 kind 를 남긴다. 실패 작업은 기존 재접수 경로(srvEnqueueNotificationJobInTx)로 다시 연다.
      const unsupported = `UNSUPPORTED_KIND:${String(job.kind ?? "").slice(0, 60)}`;
      await srvFinishNotificationJob(ref, leaseToken, {
        status: "failed", progress: null, skippedReason: null, lastError: unsupported,
        finishedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      console.error(`❌ [notifJob] ${jobId} ${unsupported} — 이 실행기가 모르는 작업(done 아님)`);
      return "failed";
    }
    await srvFinishNotificationJob(ref, leaseToken, {
      status: "done", progress, skippedReason, lastError: null,
      finishedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    console.log(`✅ [notifJob] ${jobId} done ${JSON.stringify(progress)}${skippedReason ? " skip=" + skippedReason : ""}`);
    return skippedReason ? "skipped" : "done";
  } catch (e) {
    const attempts = Number(job.attempts ?? 1);
    const giveUp = attempts >= NOTIF_JOB_MAX_ATTEMPTS;
    await srvFinishNotificationJob(ref, leaseToken, {
      status: giveUp ? "failed" : "pending",
      lastError: String((e as Error)?.message ?? e).slice(0, 500),
      ...(giveUp ? {finishedAt: admin.firestore.FieldValue.serverTimestamp()} : {}),
    });
    console.error(`❌ [notifJob] ${jobId} ${giveUp ? "FAILED(최대 시도)" : "재시도 대기"} attempts=${attempts}:`, e);
    return giveUp ? "failed" : "retry";
  }
}

/** 작업 접수 trigger — 실패는 throw 해 platform 재시도(retry 선언). 최대 시도 초과는 throw 0. */
export const onNotificationJobCreated = onDocumentCreated(
  {document: `${NOTIF_JOB_COL}/{jobId}`, region: "asia-northeast3", retry: true},
  async (event) => {
    // 너무 오래된 이벤트의 재시도는 sweeper 가 맡는다(무한 재시도 방지).
    const ageMs = Date.now() - Date.parse(event.time ?? "");
    if (Number.isFinite(ageMs) && ageMs > 60 * 60 * 1000) {
      console.warn(`⚠️ [notifJob] ${event.params.jobId} 이벤트 1시간 초과 — sweeper 에 맡김`);
      return;
    }
    const outcome = await srvRunNotificationJob(event.params.jobId as string);
    if (outcome === "retry") throw new Error(`[notifJob] ${event.params.jobId} 재시도`);
  }
);

/** 재구동 — 접수 2분이 지난 pending · lease 만료 running 을 최대 20건(trigger 재시도 창 밖의 주인). */
async function srvSweepNotificationJobs(nowMs: number): Promise<Record<string, number>> {
  const snap = await db.collection(NOTIF_JOB_COL)
    .where("status", "in", ["pending", "running"]).limit(50).get();
  const due = snap.docs.filter((d) => {
    const x = d.data();
    const created = x.createdAt as admin.firestore.Timestamp | null | undefined;
    const lease = x.leaseUntil as admin.firestore.Timestamp | null | undefined;
    if (x.status === "running") return !lease || lease.toMillis() <= nowMs;
    return !created || created.toMillis() <= nowMs - 2 * 60 * 1000;
  }).slice(0, 20);
  const counts: Record<string, number> = {};
  for (const d of due) {
    const o = await srvRunNotificationJob(d.id);
    counts[o] = (counts[o] ?? 0) + 1;
  }
  if (due.length > 0) console.log(`🧹 [notifJobSweeper] ${JSON.stringify(counts)}`);
  return counts;
}

// ─── [판정293 directMany §4 · consumer 먼저] 여러 수신자 작업(notification_jobs_many) ─────────────
//
//   혼재 장벽: **새 컬렉션** — 구 trigger(onNotificationJobCreated)·구 sweeper 는 이 컬렉션을 보지 않는다.
//   그래서 구 실행기의 '모르는 kind → done' 경로가 이 작업에 닿을 길이 구조적으로 없다.
//   순서: ① 이 consumer 배포·관측(`notifJobMany consumer v1 ready`) ② 그 뒤에만 producer(7지점).
//   이 판에는 producer 가 없다(작업을 만드는 코드 0).
//   문서: {kind:"directMany", kindVersion:1, schemaVersion:1, sourceKind, sourceId, businessId,
//          mode:"items", items:[{recipientUid, notificationId, payload}], chunkIndex, chunkCount, chunkGroupId,
//          status/attempts/leaseUntil/leaseToken/lastError/progress/createdAt/startedAt/finishedAt}
//   실행: 항목마다 srvPersistNotificationWithId(탈퇴 barrier 보존 · 결정적 id create) · 동시 10 ·
//          ALREADY_EXISTS(6) = 이미 만든 알림(skip) · 한 건이라도 실패면 재시도 — 결정적 id 라 **빠진 항목만** 생긴다.
//   지원하지 않는 kind/kindVersion/mode 는 failed(UNSUPPORTED_*) — done 0. 클라 rules 0(catch-all 거부).
const NOTIF_JOB_MANY_COL = "notification_jobs_many";
const NOTIF_JOB_MANY_KIND_VERSION = 1;
const NOTIF_JOB_MANY_CONCURRENCY = 10;
const NOTIF_JOB_MANY_READY = "notifJobMany consumer v1 ready";

/** 같은 lease 소유일 때만 lease 를 늘린다 — 넘어갔으면 false(그 실행은 결과를 쓰지 않고 멈춘다). */
async function srvRenewNotificationJobLease(
  ref: FirebaseFirestore.DocumentReference, leaseToken: string, nowMs: number
): Promise<boolean> {
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists || snap.data()?.leaseToken !== leaseToken || snap.data()?.status !== "running") return false;
    tx.update(ref, {leaseUntil: admin.firestore.Timestamp.fromMillis(nowMs + NOTIF_JOB_LEASE_MS)});
    return true;
  });
}

/** 항목 모양 확인 — 결정적 id 가 없으면(무작위 id) 재시도 중복이 생기므로 받지 않는다. */
function srvNotifManyItemOk(it: unknown): it is {recipientUid: string; notificationId: string;
  payload: Record<string, unknown>} {
  if (!it || typeof it !== "object") return false;
  const x = it as Record<string, unknown>;
  const idOk = (v: unknown) => typeof v === "string" && v.length > 0 && v.length <= 1500 &&
    !v.includes("/") && v !== "." && v !== "..";
  return idOk(x.recipientUid) && idOk(x.notificationId) &&
    !!x.payload && typeof x.payload === "object" && !Array.isArray(x.payload);
}

/**
 * 여러 수신자 작업 하나 실행 — trigger·sweeper 가 같은 함수를 부른다(점유·결과 기록은 기존 helper 그대로).
 *   retry = 이번 실행 실패(재시도) · failed = 지원 밖이거나 최대 시도 초과 · busy = 다른 실행이 점유 중(또는 lease 를 잃음).
 */
async function srvRunNotificationJobMany(jobId: string): Promise<SrvNotifJobOutcome> {
  const ref = db.collection(NOTIF_JOB_MANY_COL).doc(jobId);
  const startMs = Date.now();
  const claim = await srvClaimNotificationJob(ref, startMs);
  if (claim.state === "missing") return "missing";
  if (claim.state === "busy") return "busy";
  if (claim.state === "done") return "done";
  if (claim.state === "failed") return "failed";
  const job = claim.data!;
  const leaseToken = claim.leaseToken!;
  // 지원 범위 — 모르는 것은 done 으로 닫지 않는다(failed · 관측 · 재시도 0).
  let unsupported: string | null = null;
  if (job.kind !== "directMany") unsupported = `UNSUPPORTED_KIND:${String(job.kind ?? "").slice(0, 60)}`;
  else if (job.kindVersion !== NOTIF_JOB_MANY_KIND_VERSION) {
    unsupported = `UNSUPPORTED_KIND:directMany@${String(job.kindVersion ?? "").slice(0, 20)}`;
  } else if ((job.mode ?? "items") !== "items") unsupported = `UNSUPPORTED_MODE:${String(job.mode).slice(0, 30)}`;
  else if (!Array.isArray(job.items)) unsupported = "INVALID_ITEMS:not-array";
  if (unsupported) {
    await srvFinishNotificationJob(ref, leaseToken, {
      status: "failed", progress: null, lastError: unsupported,
      finishedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    console.error(`❌ [notifJobMany] ${jobId} ${unsupported} — done 아님`);
    return "failed";
  }
  const items = job.items as unknown[];
  const tally = {total: items.length, created: 0, suppressed: 0, skipped: 0, failed: 0, invalid: 0};
  let leaseLost = false;
  try {
    let lastRenewMs = startMs;
    for (let i = 0; i < items.length; i += NOTIF_JOB_MANY_CONCURRENCY) {
      // 오래 걸리면 lease 를 늘린다 — 잃었으면 멈추고 결과를 쓰지 않는다(다른 실행이 이어 받는다 · 결정적 id 라 중복 0).
      const nowMs = Date.now();
      if (nowMs - lastRenewMs > NOTIF_JOB_LEASE_MS / 3) {
        if (!(await srvRenewNotificationJobLease(ref, leaseToken, nowMs))) { leaseLost = true; break; }
        lastRenewMs = nowMs;
      }
      const chunk = items.slice(i, i + NOTIF_JOB_MANY_CONCURRENCY);
      const rs = await Promise.allSettled(chunk.map(async (it) => {
        if (!srvNotifManyItemOk(it)) return "invalid" as const;
        try {
          const r = await srvPersistNotificationWithId(it.recipientUid, it.notificationId, it.payload);
          return r.created ? "created" as const : "suppressed" as const;
        } catch (e) {
          if ((e as {code?: number})?.code !== 6) throw e; // ALREADY_EXISTS = 이미 만든 알림
          return "skipped" as const;
        }
      }));
      for (const r of rs) {
        if (r.status === "fulfilled") tally[r.value]++;
        else {
          tally.failed++;
          console.error(`⚠️ [notifJobMany] ${jobId} 항목 실패:`, r.reason);
        }
      }
    }
    if (leaseLost) {
      console.warn(`⚠️ [notifJobMany] ${jobId} lease 를 잃음 — 결과 기록 0(다른 실행이 이어 받음) ${JSON.stringify(tally)}`);
      return "busy";
    }
    if (tally.failed > 0) {
      throw new Error(`directMany 부분 실패 ${tally.failed}건(생성 ${tally.created} · 이미 ${tally.skipped} · 억제 ${tally.suppressed})`);
    }
    // 모양이 틀린 항목은 다시 돌려도 고쳐지지 않는다 — 나머지는 만들고 작업은 failed(관측 · done 0).
    const bad = tally.invalid > 0;
    await srvFinishNotificationJob(ref, leaseToken, {
      status: bad ? "failed" : "done", progress: tally, lastError: bad ? `INVALID_ITEMS:${tally.invalid}` : null,
      finishedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    if (bad) {
      console.error(`❌ [notifJobMany] ${jobId} INVALID_ITEMS ${JSON.stringify(tally)}`);
      return "failed";
    }
    console.log(`✅ [notifJobMany] ${jobId} done ${JSON.stringify(tally)}`);
    return "done";
  } catch (e) {
    const attempts = Number(job.attempts ?? 1);
    const giveUp = attempts >= NOTIF_JOB_MAX_ATTEMPTS;
    await srvFinishNotificationJob(ref, leaseToken, {
      status: giveUp ? "failed" : "pending", progress: tally,
      lastError: String((e as Error)?.message ?? e).slice(0, 500),
      ...(giveUp ? {finishedAt: admin.firestore.FieldValue.serverTimestamp()} : {}),
    });
    console.error(`❌ [notifJobMany] ${jobId} ${giveUp ? "FAILED(최대 시도)" : "재시도 대기"} attempts=${attempts}:`, e);
    return giveUp ? "failed" : "retry";
  }
}

/** 여러 수신자 작업 접수 trigger — 실패는 throw 해 platform 재시도(retry 선언). 최대 시도 초과는 throw 0. */
export const onNotificationJobManyCreated = onDocumentCreated(
  {document: `${NOTIF_JOB_MANY_COL}/{jobId}`, region: "asia-northeast3", retry: true},
  async (event) => {
    console.log(`${NOTIF_JOB_MANY_READY} · trigger ${event.params.jobId}`);
    const ageMs = Date.now() - Date.parse(event.time ?? "");
    if (Number.isFinite(ageMs) && ageMs > 60 * 60 * 1000) {
      console.warn(`⚠️ [notifJobMany] ${event.params.jobId} 이벤트 1시간 초과 — sweeper 에 맡김`);
      return;
    }
    const outcome = await srvRunNotificationJobMany(event.params.jobId as string);
    if (outcome === "retry") throw new Error(`[notifJobMany] ${event.params.jobId} 재시도`);
  }
);

/** 여러 수신자 작업 재구동 — 기존 sweeper 와 같은 기준(접수 2분 지난 pending · lease 만료 running · 최대 20). */
async function srvSweepNotificationJobsMany(nowMs: number): Promise<Record<string, number>> {
  const snap = await db.collection(NOTIF_JOB_MANY_COL)
    .where("status", "in", ["pending", "running"]).limit(50).get();
  const due = snap.docs.filter((d) => {
    const x = d.data();
    const created = x.createdAt as admin.firestore.Timestamp | null | undefined;
    const lease = x.leaseUntil as admin.firestore.Timestamp | null | undefined;
    if (x.status === "running") return !lease || lease.toMillis() <= nowMs;
    return !created || created.toMillis() <= nowMs - 2 * 60 * 1000;
  }).slice(0, 20);
  const counts: Record<string, number> = {};
  for (const d of due) {
    const o = await srvRunNotificationJobMany(d.id);
    counts[o] = (counts[o] ?? 0) + 1;
  }
  if (due.length > 0) console.log(`🧹 [notifJobManySweeper] ${JSON.stringify(counts)}`);
  return counts;
}

export const notificationJobSweeper = onSchedule(
  {schedule: "every 10 minutes", region: "asia-northeast3", timeZone: "Asia/Seoul"},
  async () => {
    // [판정293 directMany] 두 컬렉션을 따로 돈다 — 한쪽 실패가 다른 쪽 재구동을 막지 않는다(실패는 끝에 다시 던진다).
    const nowMs = Date.now();
    const errs: unknown[] = [];
    try { await srvSweepNotificationJobs(nowMs); } catch (e) { errs.push(e); }
    try {
      await srvSweepNotificationJobsMany(nowMs);
      console.log(NOTIF_JOB_MANY_READY);
    } catch (e) { errs.push(e); }
    if (errs.length > 0) throw errs[0];
  }
);
