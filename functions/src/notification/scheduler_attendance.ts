// notification/scheduler_attendance.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {kstDateNum} from "../commitment_dates";
import {srvCommittedShiftEndMs} from "../attendance/checkin";
import type {SrvShiftEnd} from "../attendance/checkin";
import {srvLongTermEligibleOnDay} from "../common/application";
import {srvCommittedStartTime} from "../common/attendance";
import {srvDeletionBarrierExistsInTx} from "../common/callable";
import {db} from "../common/firebase";
import {srvActivationGeneration, srvPersistNotificationInTx} from "../common/notify";
import type {SrvInstant} from "../common/kst";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {
  srvKstDateNum,
  srvKstWeekdayKo,
  kstDayKey,
  kstDayNum,
  kstDayStartMs,
  kstMonthKey,
  kstNextMidnightMs,
  kstWall,
} from "../common/kst";
import {srvDropForeignFcmTokens, srvFilterOwnedFcmTokens, srvSchedulerEventNotificationId} from "./shared";
import {_syncTOCounters} from "../posting/to_stats";
import {ATTENDANCE_STATUS_NO_SHOW_REVIEW, srvLoadNoShowEmployerCause} from "../attendance/noshow_cause";

/**
 * [BUSINESS-ARCHIVE] 사업장별 운영 종료(비활성) 시작일(KST YYYYMMDD). 비활성이 아니면 0.
 * 읽기에 실패한 사업장은 -1(모름) — 호출자는 "닫혔을 수 있음" 으로 다룬다.
 *
 * @param {string[]} bizIds 사업장 id
 * @return {Promise<Map<string, number>>} id → 종료일 | 0 | -1
 */
async function srvBusinessClosureDayNums(bizIds: string[]): Promise<Map<string, number>> {
  const out = new Map<string, number>();
  const ids = [...new Set(bizIds.filter((x) => typeof x === "string" && x))];
  for (let i = 0; i < ids.length; i += 100) {
    const chunk = ids.slice(i, i + 100);
    try {
      const snaps = await db.getAll(...chunk.map((id) => db.collection("businesses").doc(id)));
      snaps.forEach((b, k) => {
        const at = b.exists ? (b.get("deactivatedAt") as admin.firestore.Timestamp | undefined) : undefined;
        out.set(chunk[k], at && typeof at.toMillis === "function" ? kstDateNum(at.toDate()) : 0);
      });
    } catch (e) {
      console.error("[사업장 종료일] 조회 실패 — 해당 사업장은 모름으로 둔다:", e);
      chunk.forEach((id) => out.set(id, -1));
    }
  }
  return out;
}

/**
 * [BUSINESS-ARCHIVE] 그 날(KST YYYYMMDD)에 사업장이 닫혀 있었는가(또는 모르는가).
 *
 * @param {Map<string, number>} m srvBusinessClosureDayNums 결과
 * @param {string} bizId 사업장
 * @param {number} dayNum 판정 날짜
 * @return {boolean} 닫혔거나 모르면 true
 */
function srvClosedOnDay(m: Map<string, number>, bizId: string, dayNum: number): boolean {
  const c = m.get(bizId);
  if (c === undefined || c === -1) return true;
  return c > 0 && dayNum >= c;
}

// ═══════════════════════════════════════════════════════════
// 🚪 계약 기간 만료 D+1 — 좌석 카운터 재조정
// ═══════════════════════════════════════════════════════════
/**
 * [R7-P1-2 DEVICE.1C] 기간이 끝난 장기 약속이 정원을 계속 막는 것을 푼다.
 *
 * 퇴사·해지는 `processExitEffectiveTransition` 이 status 를 바꾸고, 그
 * 변경이 `syncTOStats` 트리거를 깨워 카운터가 다시 계산된다. 그런데
 * **계약 기간이 그냥 끝난 경우**에는 아무 status 도 바뀌지 않는다 —
 * 취소된 것이 아니기 때문이다. 트리거는 `beforeStatus === afterStatus`
 * 면 skip 하므로 재계산이 영영 일어나지 않고, 확정 가드가 읽는
 * `workTypeConfirmedCounts` 가 끝난 관계를 영구히 세고 있었다.
 *
 * DEV 실측: 현재 좌석 0 인 공고가 `사무업무: 1` 을 들고 있어, 2명이
 * 필요한 자리에 1명만 확정할 수 있었다. 정원과 같은 수가 끝나 있으면
 * 대체 확정이 아예 막히고, 막히면 status 변경도 없어 스스로 풀리지
 * 않는다.
 *
 * 그래서 시간 축에서 한 번 깨워 준다. 여기서 바꾸는 것은 **카운터뿐**이고
 * 지원서·계약·근태·급여는 건드리지 않는다. 재계산 자체가 멱등이라
 * 중복 실행해도 같은 값이 된다.
 *
 * @param {Timestamp} now 스케줄러 기준 시각
 */
async function processExpiredSeatReconciliation(now: Timestamp): Promise<void> {
  const nowDateNum = srvKstDateNum(now.toDate());
  // 어제 끝난 약속만 본다 — 매일 돌므로 경계 하나면 충분하다.
  //   범위 하나짜리 쿼리라 복합 인덱스를 요구하지 않는다.
  const yStart = new Date(now.toDate().getTime() - 2 * 24 * 60 * 60 * 1000);
  const snap = await db.collection("applications")
    .where("workEndDate", ">=", admin.firestore.Timestamp.fromDate(yStart))
    .where("workEndDate", "<", now)
    .select("toId", "type", "status", "workEndDate", "actualResignDate")
    .limit(500)
    .get();

  const toIds = new Set<string>();
  for (const d of snap.docs) {
    if (d.get("type") !== "long_term") continue;
    if (!CONFIRMED_STATUSES.includes(d.get("status") as string)) continue;
    const end = (d.get("actualResignDate") ??
      d.get("workEndDate")) as Timestamp | undefined;
    if (!end || typeof end.toDate !== "function") continue;
    // D 당일은 아직 좌석이다 — 오늘이 D 보다 커야 한다.
    if (nowDateNum <= srvKstDateNum(end.toDate())) continue;
    const toId = d.get("toId") as string | undefined;
    if (toId) toIds.add(toId);
  }

  if (toIds.size === 0) return;
  console.log(`[좌석 재조정] 대상 TO ${toIds.size}건`);
  await Promise.allSettled([...toIds].map(async (toId) => {
    try {
      await _syncTOCounters(toId);
    } catch (e) {
      console.error(`[좌석 재조정] ${toId} 실패: ${e}`);
    }
  }));
}
// ─── 리컨펌 알림 발송 헬퍼 ──────────────────────────────────
// masterScheduler에서 매 정시 호출.
// H-2 윈도우: workDate가 now+2h ~ now+3h → 근로자에게 1회 리컨펌 알림
// H-1 윈도우: workDate가 now+1h ~ now+2h, reconfirmStatus=='pending' → 관리자 경고
async function sendReconfirmNotifications(now: admin.firestore.Timestamp): Promise<void> {
  const nowMs = now.toMillis();
  const h1ms = nowMs + 1 * 60 * 60 * 1000;
  const h2ms = nowMs + 2 * 60 * 60 * 1000;
  const h3ms = nowMs + 3 * 60 * 60 * 1000;

  const h2Start = admin.firestore.Timestamp.fromMillis(h2ms);
  const h3Start = admin.firestore.Timestamp.fromMillis(h3ms);
  const h1Start = admin.firestore.Timestamp.fromMillis(h1ms);
  const serverNow = admin.firestore.FieldValue.serverTimestamp();

  // ── H-2: 근로자 알림 ──────────────────────────────────────
  const h2Snap = await db.collection("applications")
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .where("type", "==", "short")
    .where("workDate", ">=", h2Start)
    .where("workDate", "<", h3Start)
    .get();

  let h2Count = 0;
  for (const doc of h2Snap.docs) {
    const data = doc.data();
    if (data.reconfirmSentAt != null) continue; // 이미 발송됨

    // [RETRY-OVERLAP 2026-10-27] claim·현재 자격 확인·알림 문서를 **한 거래**에.
    //   이전에는 거래 바깥 변수(shouldSend)를 callback 안에서 켰다 — 경합으로 callback 이 다시 돌아
    //   마지막 시도가 claim 을 못 해도 앞 시도의 true 가 남아 중복 알림이 났다(LOCAL 3/3 재현).
    //   보낼지 여부는 커밋된 시도의 반환값이고, 알림 문서도 그 커밋에 들어 있다.
    const sent = await db.runTransaction(async (tx) => {
      const fresh = await tx.get(doc.ref);
      const f = fresh.exists ? fresh.data() : undefined;
      if (!f || f.reconfirmSentAt != null ||
        !["CONFIRMED", "CONTRACT_PENDING"].includes(f.status as string) || f.type !== "short") {
        return false;
      }
      const workerUid = typeof f.uid === "string" ? f.uid : "";
      const suppressed = workerUid ? await srvDeletionBarrierExistsInTx(tx, workerUid) : true;
      tx.update(doc.ref, {
        reconfirmStatus: "pending",
        reconfirmSentAt: serverNow,
      });
      if (!suppressed) {
        const toTitle = (f.toTitle as string | undefined) ?? "근무";
        const startTime = (f.startTime as string | undefined) ?? "";
        // [SIM-RECONFIRM-DATE] 이 창은 workDate(KST 자정) 기준이라 **전날 밤**에 발송된다
        //   (10/20 근무 → 10/19 21:00). '오늘'이라는 상대 날짜는 틀린 날을 가리킨다 —
        //   저장된 근무일을 KST 절대 날짜로 쓴다. H-1 관리자 경고와 같은 식이다.
        const workDateLabel = srvKstMonthDayKo(f.workDate as admin.firestore.Timestamp);
        srvPersistNotificationInTx(tx, workerUid,
          srvSchedulerEventNotificationId("reconfirm_request", doc.id, `g${srvActivationGeneration(f)}`), {
            title: `${workDateLabel} 근무 확인`,
            body: `${toTitle}(${startTime}) 근무가 예정돼 있어요. 출근할 수 있는지 알려 주세요.`,
            type: "reconfirmRequest",
            data: {screen: "attendanceCheck", applicationId: doc.id},
            createdAt: serverNow,
          });
      }
      return true;
    });
    if (sent) h2Count++;
  }

  // ── H-1: 미응답자 관리자 경고 ─────────────────────────────
  const h1Snap = await db.collection("applications")
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .where("type", "==", "short")
    .where("reconfirmStatus", "==", "pending")
    .where("workDate", ">=", h1Start)
    .where("workDate", "<", h2Start)
    .get();

  let h1Count = 0;
  for (const doc of h1Snap.docs) {
    const data = doc.data();
    const businessId = (data.businessId as string | undefined) ?? "";
    if (!businessId) continue;

    try {
      const bizSnap = await db.collection("businesses").doc(businessId).get();
      if (!bizSnap.exists) continue;
      const bizData = bizSnap.data()!;
      const adminUids: string[] = [];
      if (bizData.ownerId) adminUids.push(bizData.ownerId as string);
      if (Array.isArray(bizData.adminIds)) adminUids.push(...(bizData.adminIds as string[]));

      const workerName = (data.applicantName as string | undefined) ?? "근로자";
      const toTitle = (data.toTitle as string | undefined) ?? "근무";
      const startTime = (data.startTime as string | undefined) ?? "";
      const workDateTs = data.workDate as admin.firestore.Timestamp;
      const dateStr = srvKstMonthDayKo(workDateTs);

      // [RETRY-OVERLAP 2026-10-27] 리컨펌 회차당 관리자 한 명에게 한 번. (작업트리 SIM-RECONFIRM-WARNING-ONCE 를 이어받는다)
      //
      //   이전에는 이 창(workDate ∈ [now+1h, now+2h))에 든 실행마다 새 id 로 알림을 만들었다 —
      //   응답 유실 재전달만으로 경고가 두 번 쌓였다(LOCAL 재현).
      //
      //   대상 확인(지금도 미응답·확정 상태인가)·발송 표식·알림 문서를 **한 트랜잭션**에서 한다.
      //   - 표식 `reconfirmAdminWarnedAt` 은 **그 회차의 reconfirmSentAt 이후**일 때만 '이미 경고함'이다 —
      //     새 리컨펌 회차(더 늦은 reconfirmSentAt)는 다시 경고를 받는다. 알림 id 도 회차로 가른다.
      //   - 표식은 서버 전용이다(live 규칙: 지원서 클라이언트 쓰기는 허용 목록뿐 — .10 에뮬레이터 17/17).
      //   - 탈퇴 barrier 는 `srvPersistNotificationInTx` 의 계약대로 **읽기 구간에서** 읽는다.
      //   [SIM-RECONFIRM-NOTIF-CONTRACT] 쓰기는 canonical in-TX writer 로만 한다 —
      //     알림 subcollection 을 직접 읽거나 쓰지 않는다(NOTIF-BYPASS 계약).
      const recipients = [...new Set(adminUids)].filter((u) =>
        typeof u === "string" && u.length > 0 && !u.includes("/") && !u.includes(".."));
      const warned = await db.runTransaction(async (tx) => {
        const fresh = await tx.get(doc.ref);
        const f = fresh.exists ? fresh.data() : undefined;
        if (!f || f.reconfirmStatus !== "pending" ||
            !["CONFIRMED", "CONTRACT_PENDING"].includes(f.status as string)) {
          return false;
        }
        const sentAt = f.reconfirmSentAt instanceof Timestamp ? f.reconfirmSentAt : null;
        const warnedAt = f.reconfirmAdminWarnedAt instanceof Timestamp ? f.reconfirmAdminWarnedAt : null;
        if (warnedAt && (!sentAt || warnedAt.toMillis() >= sentAt.toMillis())) return false;
        const blocked = await Promise.all(
          recipients.map((u) => srvDeletionBarrierExistsInTx(tx, u)));
        const warnId = srvSchedulerEventNotificationId(
          "reconfirm_admin_warning", doc.id, sentAt ? String(sentAt.toMillis()) : "legacy");
        recipients.forEach((u, i) => {
          if (blocked[i]) return;
          srvPersistNotificationInTx(tx, u, warnId, {
            title: "출근 확인 미응답",
            body: `${workerName}님이 ${dateStr} ${toTitle}(${startTime}) 출근 확인에 응답하지 않았어요.`,
            type: "reconfirmAdminWarning",
            data: {screen: "fixedWorker", applicationId: doc.id, businessId},
            createdAt: serverNow,
          });
        });
        tx.update(doc.ref, {reconfirmAdminWarnedAt: serverNow});
        return true;
      });
      if (warned) h1Count++;
    } catch (e) {
      console.error(`⚠️ [리컨펌 H-1] 관리자 알림 실패 appId=${doc.id}:`, e);
    }
  }

  if (h2Count > 0 || h1Count > 0) {
    console.log(`✅ [리컨펌] H-2 발송 ${h2Count}건, H-1 관리자 경고 ${h1Count}건`);
  }
}

// ─── 24시간 이상 미퇴근 자동 처리 ───────────────────────────
/**
 * 자정 실행: checkIn은 있으나 checkOut이 없고 24시간 이상 경과한
 * attendance 문서를 "missed_checkout" 상태로 마킹.
 * 실제 퇴근 시각은 null 유지 → 관리자가 수동 수정.
 */
async function processMissedCheckouts(now: Timestamp): Promise<void> {
  const cutoff = new Date(now.toDate().getTime() - 24 * 60 * 60 * 1000);
  // [A-1-1 수정] checkIn!=null 조건 제거 — Firestore는 inequality filter(!=, <=)를
  // 단일 필드에만 허용하므로 checkIn!=null + createdAt<= 복합 사용 시 FAILED_PRECONDITION.
  // checkIn==null인 문서(체크인 없는 출근기록)는 아래 JS 필터에서 걸러냄.
  const snap = await db
    .collection("attendance")
    .where("checkOut", "==", null)
    .where("createdAt", "<=", Timestamp.fromDate(cutoff))
    .limit(499) // [BUG-ATT-01 수정] break(>=499)와 limit 일치 — 500번째 문서가 매번 누락되는 현상 방지
    .get();

  if (snap.empty) return;

  let count = 0;
  for (const doc of snap.docs) {
    const data = doc.data();
    // checkIn이 없는 문서는 JS에서 후처리로 제외 (쿼리에서 !=null 조건 제거 보완)
    if (!data.checkIn) continue;
    if (data.status === "NO_SHOW" || data.status === "missed_checkout" || data.canceledWithApplication === true) continue;
    // [MISSED-CHECKOUT-RACE] 조회 스냅샷으로 덮지 않는다. 조회 뒤 퇴근이 먼저 저장되면 예전 batch 는
    //   checkOut 이 있는 문서를 missed_checkout 으로 만들었다(LOCAL 재현, live 00141). 문서마다 다시 본다.
    const changed = await db.runTransaction(async (tx) => {
      const cur = await tx.get(doc.ref);
      const c = cur.exists ? cur.data() : undefined;
      if (!c || c.checkOut != null || !c.checkIn || c.status !== data.status || c.canceledWithApplication === true) return false;
      tx.update(doc.ref, {
        status: "missed_checkout",  // 관리자 확인 필요 상태
        updatedAt: now,
      });
      return true;
    });
    if (changed) count++;
    if (count >= 499) break;
  }
  if (count > 0) {
    console.log(`⏰ [미퇴근 처리] ${count}건 missed_checkout 처리 완료`);
  }
}

// [SCHED-LEGACY-RETIRE 2026-10-27] processAutoAbsent(레거시 scheduled → absent) 제거 — 위 자정 실행 목록 주석 참조.

// ═══════════════════════════════════════════════════════════
// 🚫 자동 노쇼 처리 — applications 직접 조회 방식 (scheduled 레코드 불필요)
//   [NOSHOW-ATOMICITY 2026-10-27] 같은 근무(지원서 + KST 근무일)를 거래 안에서 다시 보고, 약속한 종료 뒤에만 판정한다.
//   어제·그제 두 근무일을 본다 — 06:00 뒤에 끝나는 야간 근무는 다음 06:00 실행이 한 번 처리한다.
//   TrustScore·노쇼 원장: onAttendanceWageStatusChanged 가 NO_SHOW 생성/전환 시 발화(지원서+근무일 멱등).
// ═══════════════════════════════════════════════════════════
type SrvNsDay = {startUTC: Date; dateStr: string; yearMonth: string; workDateTs: Timestamp};
async function processAutoNoShow(now: Timestamp): Promise<void> {
  const todayStartUTC = new Date(kstDayStartMs(now));
  const days: SrvNsDay[] = [2, 1].map((k) => {
    const startUTC = new Date(todayStartUTC.getTime() - k * 24 * 60 * 60 * 1000);
    return {startUTC, dateStr: String(kstDayNum(startUTC.getTime())), yearMonth: kstMonthKey(startUTC.getTime()),
      workDateTs: Timestamp.fromDate(startUTC)};
  });
  const windowStartUTC = days[0].startUTC;
  const stats: Record<string, number> = {};
  const tasks: Promise<string>[] = [];
  // ── 1. 단기 근무자 ── [PREDEVICE-NOSHOW-SEAT-PARITY] 좌석을 차지하는 상태는 CONFIRMED + CONTRACT_PENDING
  const shortSnap = await db.collection("applications")
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .where("workDate", ">=", Timestamp.fromDate(windowStartUTC))
    .where("workDate", "<", Timestamp.fromDate(todayStartUTC))
    .limit(499)
    .get();
  for (const appDoc of shortSnap.docs) {
    const d = appDoc.data();
    if (d.type !== "short") continue; // 장기 지원서 skip
    const day = days.find((x) => x.dateStr === srvNsYmdOf(d.workDate));
    if (!day) continue;
    tasks.push(srvAutoNoShowJudge(appDoc.ref, day, "short", now, stats));
  }
  // ── 2. 장기 근무자 ── [LONGTERM-DATE-ELIGIBILITY] 결근은 근무일에만 — 판정은 공용 resolver
  const longSnap = await db.collection("applications")
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .where("workEndDate", ">=", Timestamp.fromDate(windowStartUTC))
    .limit(499)
    .get();
  // [BUSINESS-ARCHIVE] 운영 종료한 사업장의 장기 근무는 **종료일부터** 자동 노쇼로 적지
  //   않는다 — 일하러 갈 곳이 닫힌 날의 결근은 근로자의 무단결근이 아니다(신뢰도 감점까지
  //   따라온다). 장기 근무를 어떻게 끝낼지(종료일·동의·정산)는 정해지지 않았으므로 여기서
  //   계약을 끝내지는 않는다. 사업장을 읽지 못하면 기록하지 않는다(모름 → 벌점 없음).
  //   [NOSHOW-ATOMICITY] 두 근무일 창이므로 근무일마다 본다.
  const nsClosure = await srvBusinessClosureDayNums(
    longSnap.docs.filter((x) => x.get("type") === "long_term").map((x) => x.get("businessId") as string));
  for (const appDoc of longSnap.docs) {
    const d = appDoc.data();
    if (d.type !== "long_term") continue;
    for (const day of days) {
      if (srvClosedOnDay(nsClosure, d.businessId as string, srvKstDateNum(day.startUTC))) continue;
      if (!srvLongTermEligibleOnDay(d, srvKstDateNum(day.startUTC), srvKstWeekdayKo(day.startUTC)).eligible) continue;
      tasks.push(srvAutoNoShowJudge(appDoc.ref, day, "long_term", now, stats));
    }
  }
  const settled = await Promise.allSettled(tasks);
  const failures = settled.filter((r): r is PromiseRejectedResult => r.status === "rejected");
  const made = (stats.CREATED ?? 0) + (stats.CONVERTED ?? 0);
  if (made > 0) {
    console.log(`🚫 [자동 노쇼] ${made}건 NO_SHOW 처리 완료 (단기: 어제 미출근, 장기: 무단결근)`);
  }
  const others = Object.entries(stats).filter(([k]) => k !== "CREATED" && k !== "CONVERTED" && k !== "EXISTS");
  if (others.length > 0 || (stats.CONVERTED ?? 0) > 0) {
    console.log(`ℹ️ [자동 노쇼] 판정 ${JSON.stringify(stats)} (대상 ${tasks.length}건)`);
  }
  if (failures.length > 0) {
    const f0 = failures[0].reason as {code?: string; message?: string} | undefined;
    throw new Error(`[자동 노쇼] ${failures.length}건 실패 — 첫 원인: ${f0?.code ?? ""} ${f0?.message ?? String(f0)}`);
  }
}
/**
 * KST 달력 '10월 20일' — toLocaleDateString("ko-KR", {month: "long", day: "numeric", timeZone: "Asia/Seoul"}) 와 같은 글자.
 * @param {SrvInstant} t 시각
 * @return {string} 월·일
 */
function srvKstMonthDayKo(t: SrvInstant): string {
  const w = kstWall(t);
  return `${w.month}월 ${w.day}일`;
}
// [NOSHOW-ATOMICITY] 결과 상태(출근 사실 또는 이미 내려진 판정) — 이게 있으면 새 노쇼를 만들지 않는다
const SRV_NS_OUTCOME_STATUSES = new Set(["present", "late", "early_leave", "missed_checkout", "absent", "NO_SHOW",
  ATTENDANCE_STATUS_NO_SHOW_REVIEW]); // [P2-귀책] 확인 필요도 판정이 내려진 상태 — 같은 근무에 새 NO_SHOW 0
function srvNsYmdOf(ts: unknown): string | null {
  const t = ts as {toMillis?: () => number} | null | undefined;
  if (!t || typeof t.toMillis !== "function") return null;
  return String(kstDayNum(t.toMillis()));
}
async function srvNsShiftEnd(
  appRef: FirebaseFirestore.DocumentReference,
  appData: FirebaseFirestore.DocumentData,
  workDateMs: number
): Promise<SrvShiftEnd | {ok: false; reason: "SHIFT_START_UNKNOWN"}> {
  let start: string;
  try {
    start = await srvCommittedStartTime(appRef.id, appData);
  } catch (e) {
    return {ok: false, reason: "SHIFT_START_UNKNOWN"};
  }
  return srvCommittedShiftEndMs(appRef.id, appData, workDateMs, start);
}
/** 근무 한 건 판정 — 결과 키를 stats 에 센다. 거래 안에는 쓰기만 있다. */
async function srvAutoNoShowJudge(
  appRef: FirebaseFirestore.DocumentReference,
  day: SrvNsDay,
  kind: "short" | "long_term",
  now: Timestamp,
  stats: Record<string, number>
): Promise<string> {
  const bump = (k: string) => { stats[k] = (stats[k] ?? 0) + 1; return k; };
  const pre = await appRef.get();
  if (!pre.exists) return bump("INELIGIBLE");
  const preData = pre.data() as FirebaseFirestore.DocumentData;
  // 종료 시각 — 약속(지원서 → 완료 계약) 해석. 거래 밖(계약 조회)에서 구하고, 거래 안에서 그 약속 시각이 그대로인지 본다.
  const end = await srvNsShiftEnd(appRef, preData, day.startUTC.getTime());
  if (!end.ok) return bump(end.reason === "SHIFT_TIME_INVALID" ? "SHIFT_TIME_INVALID" : "SHIFT_END_UNKNOWN");
  if (now.toMillis() < end.endMs) return bump("NOT_ENDED");
  // [P2-귀책 · 판정302 §2-2] 사업주 원인으로 출근이 막힌 근무면 NO_SHOW 대신 NO_SHOW_REVIEW(급여 미확정 · 벌점 0).
  //   판정 재료를 못 읽으면 쓰지 않는다(다음 실행 · 모름 → 벌점 없음).
  const cause = await srvLoadNoShowEmployerCause(appRef.id, preData, kind, srvKstDateNum(day.startUTC));
  if (cause === "UNKNOWN") return bump("CAUSE_UNKNOWN");
  const docId = `${appRef.id}_${day.dateStr}`;
  const attRef = db.collection("attendance").doc(docId);
  const result = await db.runTransaction(async (tx) => {
    const appSnap = await tx.get(appRef);
    const d = appSnap.exists ? appSnap.data() : undefined;
    if (!d || !["CONFIRMED", "CONTRACT_PENDING"].includes(d.status) || d.type !== kind) return "INELIGIBLE";
    if (kind === "short" && srvNsYmdOf(d.workDate) !== day.dateStr) return "INELIGIBLE";
    if (kind === "long_term" && !srvLongTermEligibleOnDay(d, srvKstDateNum(day.startUTC), srvKstWeekdayKo(day.startUTC)).eligible) return "INELIGIBLE";
    if (d.startTime !== preData.startTime || d.endTime !== preData.endTime) return "SHIFT_CHANGED";
    const cur = await tx.get(attRef);
    const sameWork = await tx.get(db.collection("attendance").where("applicationId", "==", appRef.id));
    if (cur.exists) return "EXISTS";
    const others = sameWork.docs.filter((x) => x.id !== docId && srvNsYmdOf(x.data().workDate) === day.dateStr);
    if (others.some((x) => x.data().checkIn != null || SRV_NS_OUTCOME_STATUSES.has(x.data().status))) return "OTHER_RECORD";
    if (others.length > 1 || others.some((x) => x.data().canceledWithApplication === true || x.data().status !== "scheduled")) return "AMBIGUOUS";
    const nsFields: Record<string, unknown> = cause ? {
      // [P2-귀책] 확인 필요 — wageStatus·finalWage 를 쓰지 않는다(확정 0원이면 급여·근무일·실근무 판정에 새어 든다).
      status: ATTENDANCE_STATUS_NO_SHOW_REVIEW,
      noShowReviewCause: cause,
      noShowReviewAt: admin.firestore.FieldValue.serverTimestamp(),
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    } : {
      status: "NO_SHOW",
      finalWage: 0,
      wageStatus: "confirmed",
      autoNoShowAt: admin.firestore.FieldValue.serverTimestamp(),
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    };
    if (others.length === 1) {
      // 같은 근무의 레거시 예정 문서 한 건 — 새 문서를 만들지 않고 그 사건을 노쇼로 확정한다(근태 1건 유지)
      tx.update(others[0].ref, nsFields);
      return cause ? "REVIEW_CONVERTED" : "CONVERTED";
    }
    tx.set(attRef, {
      applicationId: appRef.id,
      userId: (d.uid ?? d.userId) as string,
      businessId: d.businessId as string,
      businessName: (d.businessName ?? "") as string,
      workDate: day.workDateTs,
      yearMonth: day.yearMonth,
      workType: (d.selectedWorkType ?? "") as string,
      isModified: false,
      modifyRequested: false,
      ...nsFields,
      // [PREDEVICE-NOSHOW-VISIBLE] createdAt 필수 — 없으면 관리자 근태 목록에서 사라진다.
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    return cause ? "REVIEW_CREATED" : "CREATED";
  });
  return bump(result);
}

// ═══════════════════════════════════════════════════════════
// 📦 근무 리마인더 (NEW)
// ═══════════════════════════════════════════════════════════

/**
 * 내일 근무 예정자에게 리마인더 알림 전송
 * @param {Timestamp} now - 현재 시간
 */
async function sendWorkReminders(now: Timestamp): Promise<void> {
  console.log("  📢 [리마인더] 처리 중...");

  try {
    // workDate = 근무일 KST 자정 시각. 내일 KST 하루 [00:00, 23:59:59.999].
    const tomorrow = new Date(kstNextMidnightMs(now));
    const tomorrowEnd = new Date(kstNextMidnightMs(tomorrow.getTime()) - 1);

    // [BUG-ATT-03 수정] 단기+장기 근무자 모두 조회 — 기존엔 workDate==내일인 단기만 처리됨
    // 장기 근무자는 workDate가 계약 시작일로 고정되어 내일 날짜와 매칭되지 않음
    const KR_WEEKDAYS = ["일", "월", "화", "수", "목", "금", "토"];
    const tomorrowWeekday = KR_WEEKDAYS[kstWall(tomorrow.getTime()).weekday];

    const [applicationsSnapshot, longTermSnap] = await Promise.all([
      // 단기 근무자: workDate == 내일
      db.collection("applications")
        .where("status", "in", CONFIRMED_STATUSES)
        .where("workDate", ">=", Timestamp.fromDate(tomorrow))
        .where("workDate", "<=", Timestamp.fromDate(tomorrowEnd))
        .limit(500)
        .get(),
      // 장기 근무자: workEndDate >= 내일 (만료되지 않은 계약)
      // [특이사항] workEndDate=null 무기한 계약은 이 쿼리에서 제외됨 (Firestore null 필터 불가)
      db.collection("applications")
        .where("status", "in", CONFIRMED_STATUSES)
        .where("workEndDate", ">=", Timestamp.fromDate(tomorrow))
        .limit(2000)
        .get(),
    ]);

    if (longTermSnap.size >= 2000) {
      console.warn("  ⚠️ [리마인더] 장기 근무자 2000건 limit 도달 — 초과분은 리마인더 미발송. pagination 구현 필요.");
    }

    if (applicationsSnapshot.empty && longTermSnap.empty) {
      console.log("  ✅ [리마인더] 내일 근무 예정자 없음");
      return;
    }

    console.log(`  📋 [리마인더] 단기: ${applicationsSnapshot.size}건, 장기후보: ${longTermSnap.size}건`);

    // 오늘 KST 날짜 문자열 — applications.reminderSentDate 필드로 중복 방지
    // (collectionGroup("notifications") 전수 스캔 대신 이미 읽어온 applications 메모리 필터로 대체)
    const todayStr = kstDayKey(now);

    // userId별로 근무 목록 묶기 — 오늘 이미 발송된 application은 제외
    const userJobsMap = new Map<string, admin.firestore.QueryDocumentSnapshot[]>();
    for (const appDoc of applicationsSnapshot.docs) {
      if (appDoc.data().reminderSentDate === todayStr) continue; // 재시도 시 중복 방지
      const uid = appDoc.data().uid as string;
      if (!uid) continue;
      if (!userJobsMap.has(uid)) userJobsMap.set(uid, []);
      userJobsMap.get(uid)!.push(appDoc);
    }
    // 장기 근무자 후보 — workDays 포함 여부·계약 시작일·중복 방지 후처리
    // [BUSINESS-ARCHIVE] 운영 종료한 사업장에는 "내일 근무" 를 알리지 않는다.
    const remClosure = await srvBusinessClosureDayNums(
      longTermSnap.docs.map((x) => x.get("businessId") as string));
    const remDayNum = srvKstDateNum(tomorrowEnd);
    for (const appDoc of longTermSnap.docs) {
      const d = appDoc.data();
      if (srvClosedOnDay(remClosure, d.businessId as string, remDayNum)) continue;
      const workDays = d.workDays as string[] | undefined;
      if (!workDays || workDays.length === 0) continue; // 단기 근무자 제외
      if (!workDays.includes(tomorrowWeekday)) continue; // 내일 요일 불일치
      // [REMINDER-ELIGIBILITY · SERVER-MERGE-1] 승인된 휴무·퇴사/해지 효력일 뒤·시작 전이면 내일은 근무가 아니다 — 자동 노쇼·출근과 같은 판정식.
      //   DEV masterScheduler(10-22 CROSS-BUNDLE 307e 이후 · 현재 00148)에 있던 판정을 옮겼다.
      if (!srvLongTermEligibleOnDay(d, srvKstDateNum(tomorrow), tomorrowWeekday).eligible) continue;
      const contractStart = (d.workDate as Timestamp | undefined)?.toDate();
      if (!contractStart || contractStart > tomorrowEnd) continue; // 아직 시작 안 된 계약
      if (d.reminderSentDate === todayStr) continue; // 오늘 이미 발송됨
      const uid = d.uid as string | undefined;
      if (!uid) continue;
      if (!userJobsMap.has(uid)) userJobsMap.set(uid, []);
      userJobsMap.get(uid)!.push(appDoc);
    }

    if (userJobsMap.size === 0) {
      console.log("  ✅ [리마인더] 신규 발송 대상 없음 (모두 이미 발송됨)");
      return;
    }

    // user 문서 배치 읽기 (30개 단위 청크, 청크 간 병렬) — notifPrefs + fcmToken 동시 취득
    const userIds = [...userJobsMap.keys()];
    const userDataMap = new Map<string, admin.firestore.DocumentData>();
    const getChunks: admin.firestore.DocumentReference[][] = [];
    for (let i = 0; i < userIds.length; i += 30) {
      getChunks.push(userIds.slice(i, i + 30).map((uid) => db.collection("users").doc(uid)));
    }
    const chunkDocs = await Promise.all(getChunks.map((refs) => db.getAll(...refs)));
    for (const docs of chunkDocs) {
      for (const doc of docs) {
        if (doc.exists && doc.data()) userDataMap.set(doc.id, doc.data()!);
      }
    }

    // [PERF-2026-07-16] 순차 → chunk-20 병렬 처리 (user 간 독립적)
    const userEntries = [...userJobsMap.entries()];
    const CHUNK_WR = 20;
    let sentCount = 0;

    for (let ci = 0; ci < userEntries.length; ci += CHUNK_WR) {
      const chunk = userEntries.slice(ci, ci + CHUNK_WR);
      const chunkResults = await Promise.allSettled(
        chunk.map(async ([userId, jobs]): Promise<boolean> => {
          const userData = userDataMap.get(userId);

          // 알림 본문 구성 — 여러 근무가 있으면 모두 표시
          let notifBody: string;
          let fcmBody: string;
          if (jobs.length === 1) {
            const d = jobs[0].data();
            notifBody =
              `${d.businessName}에서 내일 ${d.selectedWorkType} ` +
              `근무가 있어요.\n시간: ${d.startTime}~${d.endTime}`;
            fcmBody = `${d.businessName}에서 내일 ${d.startTime}에 근무가 있어요.`;
          } else {
            notifBody =
              `내일 근무가 ${jobs.length}건 있어요.\n` +
              jobs
                .map((j) => `• ${j.data().businessName} ${j.data().startTime}~${j.data().endTime}`)
                .join("\n");
            fcmBody = `내일 근무가 ${jobs.length}건 있어요`;
          }

          // [STRUCT-02] Firestore 먼저 (알림 저장 + reminderSentDate 배치 통합) → FCM fire-and-forget
          // 수정 전: FCM await 성공 → Firestore 배치 실패 시 재실행에서 중복 알림 발송
          // 수정 후: Firestore 커밋 성공 후 FCM 발송 → 실패해도 앱 내 알림은 보존, 재실행 시 중복 없음
          // [R7-P4.4E.11C.0C.0a.5 §17·§24·§56·§57] batch → transaction.
          //
          //   알림과 `reminderSentDate` marker 는 **같은 원자 경계**에 있어야
          //   한다(중복 발송 방지). 그런데 batch 는 읽을 수 없으므로 수신자
          //   barrier 를 그 경계 안에 넣을 수 없다. 쓰기 수가 적어(한 사용자의
          //   내일 근무) transaction 으로 바꾸면 둘 다 지킬 수 있다.
          //
          //   [§56·§57] 수신자가 탈퇴 중이면 알림은 만들지 않지만 marker 는
          //   그대로 세운다 — 그러지 않으면 스케줄러가 매일 다시 시도한다.
          const notifRef = db.collection("users").doc(userId).collection("notifications").doc();
          const reminderSuppressed = await db.runTransaction(async (tx) => {
            const blocked = await srvDeletionBarrierExistsInTx(tx, userId);
            if (!blocked) {
              tx.set(notifRef, {
                userId,
                type: "workReminder",
                title: "내일 근무 안내",
                body: notifBody,
                data: { applicationId: jobs[0].id, action: "applicationDetail", businessId: jobs[0].data().businessId ?? "" },
                isRead: false,
                createdAt: now,
              });
            }
            for (const appDoc of jobs) {
              tx.update(appDoc.ref, {reminderSentDate: todayStr});
            }
            return blocked;
          }); // 원자적 기록 완료 → 이후 재실행 시 reminderSentDate 필터로 중복 방지

          // FCM 푸시 — fire-and-forget (실패해도 Firestore에 이미 기록됨)
          // workReminder 수신 설정 확인 (onNotificationCreated가 workReminder 스킵하므로 여기서 직접 처리)
          // [§47] 탈퇴 파괴 단계 수신자에게는 push 도 보내지 않는다.
          const notifPrefs = userData?.notifPrefs as Record<string, boolean> | undefined;
          if (!reminderSuppressed && notifPrefs?.["workReminder"] !== false) {
            // [G-001] fcmTokens 배열 우선 사용, 없으면 레거시 fcmToken 단일 필드 폴백
            const rawReminderTokens: string[] = [...new Set(
              (userData?.fcmTokens as string[] | undefined)?.filter(Boolean) ??
              (userData?.fcmToken ? [userData.fcmToken as string] : []))];
            // [N3 · AUD-11] 근무 리마인더도 같은 발송 직전 소유 검증 — 검증 실패는 이 사용자 푸시만 건너뛴다(fail-closed · 앱 내 알림은 이미 저장).
            let tokens: string[] = [];
            try {
              const reminderOwned = await srvFilterOwnedFcmTokens(userId, rawReminderTokens, "리마인더");
              await srvDropForeignFcmTokens(userId, reminderOwned.foreign, userData?.fcmToken as string | undefined);
              tokens = reminderOwned.send;
            } catch (e) {
              console.error(`    ❌ [리마인더] FCM 소유 확인 실패 — 푸시 생략 userId=${userId}:`, e);
            }
            if (tokens.length > 0) {
              // sendEachForMulticast: 단일 HTTP 요청으로 멀티 디바이스 발송
              admin.messaging().sendEachForMulticast({
                tokens,
                notification: {title: "내일 근무 안내", body: fcmBody},
                // [FCM-05 수정] screen 필드 추가 — 탭 시 _navigateByPayload가 mySchedule로 이동
                // 기존엔 screen 없어 default → 알림 목록으로만 이동했음
                // [12-06 감사6 N-06] 알림 문서 id — 앱이 푸시로 바로 열어도 그 문서를 읽음 처리한다.
                data: {type: "workReminder", applicationId: jobs[0].id, screen: "mySchedule", notificationId: notifRef.id,
                  businessId: jobs[0].data().businessId ?? "", recipientUid: userId}, // [AUD-5 ①-1]
                android: {priority: "high", notification: {channelId: "alfit_notifications", sound: "default"}},
                apns: {payload: {aps: {sound: "default", badge: 1}}},
              }).then((multicastResp) => {
                const expiredReminderTokens = tokens.filter((_, i) => {
                  const errCode = multicastResp.responses[i].error?.code ?? "";
                  return (
                    errCode === "messaging/invalid-registration-token" ||
                    errCode === "messaging/registration-token-not-registered"
                  );
                });
                if (expiredReminderTokens.length > 0) {
                  db.collection("users").doc(userId).update({
                    fcmTokens: admin.firestore.FieldValue.arrayRemove(...expiredReminderTokens),
                  }).catch((e) => console.error(`[리마인더] FCM 만료 토큰 정리 실패 userId=${userId}:`, e));
                }
              }).catch((e) => console.error(`    ❌ [리마인더] FCM 발송 실패 userId=${userId}:`, e));
            } else {
              console.log(`    ⚠️ FCM 토큰 없음 (리마인더 스킵): ${userId}`);
            }
          } else {
            console.log(`    ⚠️ 근무 리마인더 FCM 스킵 (수신 차단): ${userId}`);
          }
          return true;
        })
      ); // Promise.allSettled chunk
      chunkResults.forEach((r, idx) => {
        if (r.status === "fulfilled" && r.value === true) {
          sentCount++;
        } else if (r.status === "rejected") {
          console.error(`    ❌ [리마인더] userId ${chunk[idx][0]} 처리 실패:`, r.reason);
        }
      });
    } // for ci chunk loop

    console.log(`  ✅ [리마인더] ${sentCount}명에게 알림 전송 완료`);
  } catch (error) {
    console.error("❌ [리마인더] 실패:", error);
  }
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  processExpiredSeatReconciliation,
  sendReconfirmNotifications,
  processMissedCheckouts,
  processAutoNoShow,
  sendWorkReminders,
};
