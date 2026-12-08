// wage/wage_finalize.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · wage/wage_confirm.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {requireAuth, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {
  BIZ_DOC_REVIEW_COL,
  srvBizReviewId,
} from "../common/documents";
import {srvNormalizeIdList} from "../common/errors";
import {db} from "../common/firebase";
import {_sendReviewRequestNotification, srvPersistNotificationWithId} from "../common/notify";
import {
  PAY_SOURCE_AUTO,
  srvIsActualFinalizedWork,
  srvResolvePayrollReadiness,
} from "../common/payroll";
import type {SrvPayrollReadiness} from "../common/payroll";
import {srvKstMonthDay, kstWall, kstYearMonthLoose} from "../common/kst";
import {srvWriteMoneyAudit} from "./shared";
import {srvAssertBreakBreakdown} from "./break_validation";
import {
  srvMoneyAuditWageDiff,
  PAYROLL_CORRECTION_STATES,
  srvEnsurePayrollCorrection,
  srvSuspendReviewEligibility,
  srvReconcileReviewEligibility,
  srvReviewRequestKeyOf,
  srvResolvePromisedPaySchedule,
  srvGetMinimumWage,
} from "./wage_confirm";
import {srvDailyDeductionCap} from "./deduction_carry";
import {
  SRV_DEDUCTION_FIELDS,
  srvExpectedAdjustmentDeductions,
  srvInsuranceRatesUnavailableError,
  srvRatesFromCfg,
} from "./wage_calculate";

// ─── 지급 예정일 계산 헬퍼 (PaymentDueDateCalculator Dart → TS 포팅) ─────────
function srvNextWeekday(from: Date, targetWeekday: number): Date {
  // Dart weekday: 1=월...7=일. JS getDay(): 0=일,1=월...6=토 → 1=월...7=일로 변환
  const jsDay = from.getDay() === 0 ? 7 : from.getDay();
  // [CF-MED-4-FIX] 동일 요일(diff=0)이면 다음 주 해당 요일(+7일) 반환 — 당일 반환은 same_day와 구분 불가
  const diff = ((targetWeekday - jsDay) + 7) % 7 || 7;
  const d = new Date(from);
  d.setDate(d.getDate() + diff);
  return d;
}
function srvNextMonthlyDay(from: Date, targetDay: number): Date {
  const lastOfMonth = new Date(from.getFullYear(), from.getMonth() + 1, 0).getDate();
  const clampedDay = Math.min(targetDay, lastOfMonth);
  const thisMonthDue = new Date(from.getFullYear(), from.getMonth(), clampedDay);
  if (thisMonthDue >= from) return thisMonthDue;
  const nextMonth = new Date(from.getFullYear(), from.getMonth() + 1, 1);
  const lastOfNext = new Date(nextMonth.getFullYear(), nextMonth.getMonth() + 1, 0).getDate();
  return new Date(nextMonth.getFullYear(), nextMonth.getMonth(), Math.min(targetDay, lastOfNext));
}
function srvCalculatePaymentDueDate(
  payScheduleType: string | undefined,
  payScheduleDay: number | undefined,
  workDate: Date
): Date | null {
  // workDate는 KST 자정이 UTC로 저장됨 (예: KST 2025-01-15 = UTC 2025-01-14T15:00:00Z)
  // getFullYear/Month/Date는 UTC 기준이므로 KST +9h 보정 필요
  // 런타임(Cloud Functions = UTC) 지역 시각으로 KST 달력일을 만든다 — 아래 setDate 계산과 같은 축.
  const kw = kstWall(workDate.getTime());
  const base = new Date(kw.year, kw.month - 1, kw.day);
  switch (payScheduleType) {
    case "same_day": return base;
    case "next_day": { const d = new Date(base); d.setDate(d.getDate() + 1); return d; }
    case "weekly": return srvNextWeekday(base, Math.max(1, Math.min(7, payScheduleDay ?? 5)));
    case "monthly": return srvNextMonthlyDay(base, Math.max(1, Math.min(31, payScheduleDay ?? 25)));
    default: return null;
  }
}

// ─── callableConfirmFinalWage ─────────────────────────────────────────────────
// [V5-FIX] 급여 마감 CF 이전 — confirmedAt serverTimestamp 강제, confirmedBy 서버 강제
// 클라이언트 _closeWages 트랜잭션에서 confirmedAt: DateTime.now() 클라이언트 시계 위조 가능 차단.
// paymentDueDate 계산도 서버에서 처리 (클라이언트 시각 기반 계산 제거).
/**
 * [R8-P3B.2] 급여 마감/마감취소 알림 — 근무자 본인에게.
 *
 *   예전에는 마감 CF 가 끝난 뒤 **클라이언트가** 확정된 건 수만큼
 *   createNotification 을 다시 불렀다. 20명을 마감하면 왕복이 20번 더
 *   붙었고(급여 확정 화면은 그걸 await 했다), 응답 직후 앱이 죽으면
 *   그만큼의 알림이 사라졌다.
 *
 *   같은 이벤트를 급여 화면과 근태 화면이 **각각** 만들고 있어서 문구
 *   생성 로직도 두 벌이었다. 여기로 모은다.
 *
 *   수신자는 그대로 근무자 본인 한 명이다(이 type 들은 서브어드민 팬아웃
 *   대상이 아니다). 문서 id 를 근태·수신자로 고정해 재시도에도 두 번
 *   쌓이지 않는다. FCM 은 onNotificationCreated 트리거가 보낸다.
 *
 * @param {string} kind "wageConfirmed" | "wageCancelConfirmed"
 * @param {string} businessId 사업장
 * @param {Array} rows 확정/취소된 근태들
 * @return {Promise<void>} 실패해도 마감 결과에는 영향이 없다
 */
async function srvNotifyWageEvent(
  kind: "wageConfirmed" | "wageCancelConfirmed",
  businessId: string,
  rows: {attendanceId: string; userId: string;
    workDateMs: number | null; amount?: number}[],
): Promise<void> {
  const targets = rows.filter((r) => r.userId);
  if (targets.length === 0) return;
  const bizSnap = await db.collection("businesses").doc(businessId).get();
  const businessName = (bizSnap.data()?.name as string | undefined) ?? "";
  const idPrefix = kind === "wageConfirmed" ?
    "wage_confirmed" : "wage_cancel_confirmed";

  const results = await Promise.allSettled(targets.map((r) => {
    const when = r.workDateMs ? srvKstMonthDay(r.workDateMs) : "";
    const head = `${businessName} ${when} 근무`;
    const body = kind === "wageConfirmed" ?
      `${head} 급여 내역이 공개되었습니다. 앱에서 금액과 지급 상태를 확인하세요.` :
      `${head} 급여가 정산 중으로 변경되었습니다. 급여 조정 후 다시 안내드릴 예정입니다.`;
    return srvPersistNotificationWithId(r.userId, `${idPrefix}_${r.attendanceId}_${r.userId}`, {
      userId: r.userId,
      type: kind,
      title: kind === "wageConfirmed" ? "급여 내역 공개" : "급여 재정산 안내",
      body,
      data: {
        attendanceId: r.attendanceId,
        businessId,
        action: "wageDetail",
      },
      category: "personal",
      isRead: false,
      createdAt: admin.firestore.Timestamp.now(),
    });
  }));
  results.forEach((r, i) => {
    if (r.status !== "rejected") return;
    if ((r.reason as {code?: number})?.code === 6) return;
    console.error(
      `⚠️ [${kind}] 알림 저장 실패 uid=${targets[i].userId} ` +
      `attendance=${targets[i].attendanceId}:`, r.reason);
  });
}

export const callableConfirmFinalWage = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, attendanceIds} = request.data as {businessId: string; attendanceIds: string[]};
    if (!businessId || !Array.isArray(attendanceIds) || attendanceIds.length === 0) {
      throw new HttpsError("invalid-argument", "businessId와 attendanceIds가 필요합니다.");
    }
    if (attendanceIds.length > 100) {
      throw new HttpsError("invalid-argument", "한 번에 최대 100건까지 처리 가능합니다.");
    }
    // [판정293] 입력 고유화 — 같은 id 두 번이면 응답 수치(처리 수 등)가 틀렸다.
    const cfIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});
    // [PERM-WAGE-02] 서브어드민 canManageWage 세부 권한 검증

    console.log(`[confirmFinalWage] businessId=${businessId} ids=${JSON.stringify(cfIds)}`);

    const now = admin.firestore.FieldValue.serverTimestamp();
    let successCount = 0;
    const skipped: string[] = [];
    const alreadyClosed: string[] = []; // [12-06 감사8 F2]
    const skippedReasons: Record<string, string> = {}; // [12-06 감사8 F2]

    // [BATCH-1A] 급여 이체 계좌 스냅샷 준비
    // attendanceIds → userId 수집 → 배치 조회 → 스냅샷 맵 구성
    // CF에는 ENCRYPT_KEY 없으므로 accountNumber AES 암호문 그대로 복사 (복호화 불가)
    const attendanceSnapMap: Record<string, {
      wageAccountBankName?: string;
      wageAccountNumberEncrypted?: string;
      wageAccountHolder?: string;
      // [Phase 6] wageAccountVerificationStatus 제거 — V3 스냅샷 4필드 완전성으로 이체 판단
    }> = {};
    // [PII-DOC-R1.6] 준비되지 않은 이유를 급여 기록에 남기기 위한 맵.
    //   ready=false 하나로 원인을 뭉개면 관리자도 근로자도 무엇을 해야 할지
    //   알 수 없다.
    const attendanceReadinessMap: Record<string, SrvPayrollReadiness> = {};
    // 마감 이후 보완 요청을 만들 때 attendanceId → userId 가 필요하다.
    const attSnapById = new Map<string, FirebaseFirestore.DocumentData>();
    {
      // attendanceIds 배치 조회로 userId 수집 (최대 100건 — 위에서 제한)
      const attSnaps = await Promise.all(
        cfIds.map((id) => db.collection("attendance").doc(id).get())
      );
      const userIdSet = new Set<string>();
      attSnaps.forEach((s) => {
        const uid = s.data()?.userId as string | undefined;
        if (uid) userIdSet.add(uid);
      });
      // user 문서 배치 조회
      const userSnaps = await Promise.all(
        Array.from(userIdSet).map((uid) => db.collection("users").doc(uid).get())
      );
      const userBankMap: Record<string, {
        bankName?: string;
        accountNumber?: string;
        accountHolder?: string;
      }> = {};
      // [BLOCKER-BANK-REVIEW-PAYMENT-SNAPSHOT-CONTINUITY]
      //
      //   지원 검토에서 계좌 A를 확인하고 확정했는데, 그 뒤 근로자가 B로
      //   바꾸면 여기서 조용히 B가 스냅샷됐다. 검토한 계좌와 지급 계좌가
      //   다른데 아무도 모른다 — 돈이 나가는 자리에서 가장 나쁜 종류의 침묵이다.
      //
      //   그래서 스냅샷 직전에 이 사업장의 현재 검토를 fresh read한다.
      //   바뀐 것이 없으면 지원 검토 때의 판단을 그대로 재사용한다 —
      //   이것이 "급여 단계에서 다시 처음부터 확인하지 않는다"의 실현이다.
      //   바뀌었으면 스냅샷을 만들지 않는다. 금액은 그대로 두고 확인만 요구한다.
      // [PII-DOC-R1.6] 여기서 묻는 것은 Payroll Readiness다.
      //
      //   예전에는 사업장의 **수동 검토**가 REVIEWED_OK일 때만 계좌를
      //   실었다. 그래서 아무 문제 없는 근로자도 급여 때마다 누군가
      //   통장사본을 열어봐야 했다. 이제 현재 통장사본이 현재 계좌와
      //   맞는다는 자동 판정이 있으면 그것으로 통과한다. 사람 검토는
      //   자동이 못 하는 경우의 fallback으로 남는다.
      const payReadinessByUid = new Map<string, SrvPayrollReadiness>();
      {
        const uids = userSnaps.filter((s) => s.exists).map((s) => s.id);
        const reviewSnaps = uids.length > 0 ?
          await db.getAll(...uids.map((uid) =>
            db.collection(BIZ_DOC_REVIEW_COL).doc(srvBizReviewId(businessId, uid)))) :
          [];
        uids.forEach((uid, i) => {
          const userDoc = userSnaps.find((s) => s.id === uid);
          payReadinessByUid.set(uid, srvResolvePayrollReadiness(
            userDoc?.data(), reviewSnaps[i]?.data()));
        });
      }

      userSnaps.forEach((s) => {
        if (!s.exists) return;
        const d = s.data()!;
        // 준비되지 않았으면 계좌를 싣지 않는다 — 아래에서 스냅샷 자체가 막힌다.
        if (payReadinessByUid.get(s.id)?.ready !== true) return;
        userBankMap[s.id] = {
          bankName: d.bankName as string | undefined,
          accountNumber: d.accountNumber as string | undefined, // AES 암호문 그대로
          accountHolder: d.accountHolder as string | undefined,
          // [Phase 6] bankVerificationStatus 제거 — wageAccountVerificationStatus 스냅샷 불필요
        };
      });
      // attendanceId → 스냅샷 매핑
      attSnaps.forEach((s) => {
        const sd = s.data();
        if (sd) attSnapById.set(s.id, sd);
        const userId = sd?.userId as string | undefined;
        if (!userId) return;
        const pr = payReadinessByUid.get(userId);
        if (pr) attendanceReadinessMap[s.id] = pr;
        if (!userBankMap[userId]) return;
        const ub = userBankMap[userId];
        attendanceSnapMap[s.id] = {
          wageAccountBankName: ub.bankName,
          wageAccountNumberEncrypted: ub.accountNumber,
          wageAccountHolder: ub.accountHolder,
          // [Phase 6] wageAccountVerificationStatus 스냅샷 제거
        };
      });

      // [P0.1] PREVALIDATE — 기존 attSnaps 재사용 (추가 Firestore 읽기 없음)
      // write 시작 전 전수 검증: calculated 대상 중 paymentDueDate 계산 불가가 1건이라도 있으면
      // confirmed write 0건 보장 후 failed-precondition 반환 → partial confirmation 제거
      const preValidErrors: string[] = [];
      for (const pvSnap of attSnaps) {
        if (!pvSnap.exists) continue;
        const pvd = pvSnap.data()!;
        // businessId 불일치·비정상 status·이미 마감은 transaction에서 skip 대상 → 검증 제외
        if (pvd.businessId !== businessId) continue;
        if (pvd.wageStatus === "confirmed" || pvd.wageStatus === "transferred") continue;
        if (pvd.wageStatus !== "calculated") continue;
        const pvWd = (pvd.wageDetail ?? {}) as Record<string, unknown>;
        const pvWorkDate = (pvd.workDate as admin.firestore.Timestamp)?.toDate?.() ?? new Date();
        const pvPst = pvWd.payScheduleType as string | undefined;
        const pvPsd = pvWd.payScheduleDay as number | undefined;
        if (srvCalculatePaymentDueDate(pvPst, pvPsd, pvWorkDate) === null) {
          preValidErrors.push(pvSnap.id);
        }
      }
      if (preValidErrors.length > 0) {
        console.warn(
          `[confirmFinalWage] PREVALIDATION FAILED — paymentDueDate 계산 불가, confirmed write 0건: ids=${JSON.stringify(preValidErrors)}`
        );
        throw new HttpsError(
          "failed-precondition",
          "급여 지급일을 확인할 수 없습니다. 해당 공고의 급여 지급 설정을 확인해주세요."
        );
      }
    }

    // [PERF-2026-07-16] attendance 항목별 독립 트랜잭션 → chunk-20 병렬화
    // 각 트랜잭션이 서로 다른 attendance/{id}만 접근하므로 contention 없음
    const CHUNK = 20;
    // [R8-P3B.2] 실제로 마감된 건만 알림 대상이다.
    const confirmedIds: string[] = [];
    for (let ci = 0; ci < cfIds.length; ci += CHUNK) {
      const chunk = cfIds.slice(ci, ci + CHUNK);
      const chunkResults = await Promise.allSettled(
        chunk.map(async (id) => {
          const ref = db.collection("attendance").doc(id);
          return db.runTransaction(async (tx) => {
            const snap = await tx.get(ref);
            if (!snap.exists) {
              console.warn(`[confirmFinalWage] skip ${id}: 문서 없음`);
              return "notFound";
            }
            const data = snap.data()!;
            // [SEC] businessId 교차검증
            if (data.businessId !== businessId) {
              console.warn(`[confirmFinalWage] skip ${id}: businessId 불일치 (doc=${data.businessId})`);
              return "otherBusiness";
            }
            // 이미 마감됐거나 송금완료이면 멱등 skip (클라이언트와 동일 동작)
            if (data.wageStatus === "confirmed" || data.wageStatus === "transferred") {
              console.log(`[confirmFinalWage] skip ${id}: 이미 마감 (${data.wageStatus})`);
              return "already_closed";
            }
            // wageCalculated 상태만 마감 가능
            if (data.wageStatus !== "calculated") {
              console.warn(`[confirmFinalWage] skip ${id}: wageStatus=${data.wageStatus} (calculated 아님)`);
              return "notCalculated";
            }

            const existingWd = (data.wageDetail ?? {}) as Record<string, unknown>;
            const confirmedWageDetail = {
              ...existingWd,
              confirmedBy: callerUid,
              // serverTimestamp는 wageDetail 맵 내부에 사용할 수 없어 ISO 문자열로 저장
              // (Firestore: 배열·맵 내부 serverTimestamp 미지원 — D-M1 주석 참고)
              // CF 서버 시각(admin SDK)으로 고정 → 클라이언트 시계 위조 차단
              confirmedAt: admin.firestore.Timestamp.now(),
            };

            // paymentDueDate 서버 계산 (Dart PaymentDueDateCalculator 재구현)
            const workDate = (data.workDate as admin.firestore.Timestamp)?.toDate?.() ?? new Date();
            const payScheduleType = existingWd.payScheduleType as string | undefined;
            const payScheduleDay = existingWd.payScheduleDay as number | undefined;
            const paymentDueDate = srvCalculatePaymentDueDate(payScheduleType, payScheduleDay, workDate);

            // [P0.1] 동시성 방어 — prevalidation 이후 payScheduleType이 변경된 race condition
            // 정상 경로는 prevalidation에서 차단됨; 여기 도달 = 극히 드문 동시 수정 케이스
            if (paymentDueDate === null) {
              console.warn(
                `[confirmFinalWage] CONCURRENT: prevalidation 통과 후 payScheduleType 변경 감지 — skip: id=${id}, payScheduleType=${String(payScheduleType)}`
              );
              return "no_due_date";
            }

            const updateData: Record<string, unknown> = {
              wageStatus: "confirmed",
              finalConfirmedAt: now,
              confirmedBy: callerUid,
              wageDetail: confirmedWageDetail,
              updatedAt: now,
            };
            if (paymentDueDate !== null) {
              updateData["paymentDueDate"] = admin.firestore.Timestamp.fromDate(paymentDueDate);
            }

            // [BATCH-1A / V3] 급여 이체 계좌 스냅샷 삽입
            // [V3 DESIGN] wageAccountSnapshotVersion=1 은 callableConfirmFinalWage가 처리한
            //   모든 Attendance에 항상 기록한다 (hasFullAccount 여부 무관).
            //   이를 통해 callableMarkTransferredBatch가 version=1 레코드를 식별하고
            //   4개 필드 완전성 invariant를 강제할 수 있다.
            //
            //   version=1 + complete snapshot  → 이체 허용
            //   version=1 + snapshot 필드 누락 → invariant error → 이체 불가 (legacy fallthrough 금지)
            //   version 없음                    → legacy compatibility (bankGate 기존 로직 사용)
            const accountSnap = attendanceSnapMap[id];
            const payReadiness = attendanceReadinessMap[id];
            // [V3] V3 방식으로 처리한 Attendance임을 항상 마킹 (계좌 존재 여부 무관)
            updateData["wageAccountSnapshotVersion"] = 1;
            const hasFullAccount = !!(
              accountSnap?.wageAccountBankName &&
              accountSnap?.wageAccountNumberEncrypted &&
              accountSnap?.wageAccountHolder
            );
            // [R1.2] 계좌 검토가 낡아 스냅샷을 만들지 못한 경우를 **말한다**.
            //   급여 금액은 그대로 확정된다 — 일한 사실은 바뀌지 않았다.
            //   이체만 막히고(4필드 미충족), 관리자에게 할 일로 남는다.
            //   Money Error ≠ Zero.
            //
            // [PII-DOC-R1.5.5] 조건을 "스냅샷 객체가 있는가"에서
            //   "계좌가 실제로 다 있는가"로 바꿨다.
            //   근로자가 계좌를 지우면 이 map에 **빈 객체**가 들어왔고,
            //   그것이 truthy라서 "검토 통과"로 읽혀 할 일 표시가 지워졌다.
            //   계좌 없음은 검토 통과가 아니다.
            if (!hasFullAccount) {
              updateData["wageAccountReviewRequired"] = true;
              // [PII-DOC-R1.6 §31] bool 하나로 MISSING·MISMATCH·STALE을
              //   같은 말로 만들지 않는다. 무엇을 해야 하는지가 달라진다.
              updateData["wageAccountReadinessReason"] =
                payReadiness?.state ?? "UNKNOWN";
              // [§13] 준비되지 않았는데 이전 스냅샷이 남아 이체가 열리면 안 된다.
              //   재확정·취소 후 재확정 경로에서 실제로 남을 수 있다.
              for (const k of [
                "wageAccountBankName", "wageAccountNumberEncrypted",
                "wageAccountHolder", "wageAccountSnapshotAt",
                "wageAccountSourceBankAccountVersion",
                "wageAccountSourceBankbookDocumentVersion",
                "wagePaymentReadinessSource",
              ]) {
                updateData[k] = admin.firestore.FieldValue.delete();
              }
            } else {
              updateData["wageAccountReviewRequired"] =
                admin.firestore.FieldValue.delete();
              updateData["wageAccountReadinessReason"] =
                admin.firestore.FieldValue.delete();
              const snapOk = accountSnap ?? {};
              updateData["wageAccountBankName"] = snapOk.wageAccountBankName;
              updateData["wageAccountNumberEncrypted"] =
                snapOk.wageAccountNumberEncrypted;
              updateData["wageAccountHolder"] = snapOk.wageAccountHolder;
              updateData["wageAccountSnapshotAt"] =
                admin.firestore.FieldValue.serverTimestamp();
              // [PII-DOC-R1.6 §12] 이 스냅샷이 **어느 시점의 어느 계좌**를
              //   근거로 만들어졌는지 남긴다. 이체 직전에 이 값으로 낡음을
              //   판정한다 — 확정 뒤 계좌가 바뀌면 옛 계좌로 조용히 보내지
              //   않기 위해서다.
              updateData["wageAccountSourceBankAccountVersion"] =
                payReadiness?.accountVersion ?? 0;
              updateData["wageAccountSourceBankbookDocumentVersion"] =
                payReadiness?.bankbookVersion ?? 0;
              updateData["wagePaymentReadinessSource"] =
                payReadiness?.source ?? PAY_SOURCE_AUTO;
            }

            tx.update(ref, updateData);
            return "ok";
          });
        })
      );
      chunkResults.forEach((r, j) => {
        if (r.status === "fulfilled" && r.value === "ok") {
          successCount++;
          confirmedIds.push(chunk[j]); // [R8-P3B.2] 알림 대상
        } else if (r.status === "fulfilled" && r.value === "already_closed") {
          // [12-06 감사8 F2] 이미 마감·이체된 건 = 멱등 성공(시간 초과 뒤 재시도 포함) — 실패(skipped)로 세지 않는다.
          alreadyClosed.push(chunk[j]);
        } else {
          if (r.status === "rejected") console.error(`마감 실패 (${chunk[j]}):`, r.reason);
          // [P0.1] no_due_date = prevalidation 통과 후 race condition — skip 처리
          skipped.push(chunk[j]);
          // [12-06 감사8 F2] 왜 건너뛰었는지 — 화면이 '다시 시도'로 뭉개지 않게.
          skippedReasons[chunk[j]] = r.status === "fulfilled" ? String(r.value) : "error";
        }
      });
    }

    // [PII-DOC-R1.6.1 §10] 지급이 막혔고 근로자가 고칠 수 있으면 보완 요청을
    //   연다. 임금은 이미 확정됐다 — 이 요청은 **지급을 푸는 일**이지
    //   근무나 임금을 되돌리는 일이 아니다.
    //
    //   실패해도 마감 결과를 바꾸지 않는다. 마감은 끝났고, 요청은 다음
    //   마감이나 지급 화면에서 다시 열 수 있다.
    let correctionsOpened = 0;
    try {
      const need = new Map<string, SrvPayrollReadiness>();
      const srcAtt = new Map<string, string>();
      for (const [attId, pr] of Object.entries(attendanceReadinessMap)) {
        if (pr.ready) continue;
        if (!PAYROLL_CORRECTION_STATES.includes(pr.state)) continue;
        const s = attSnapById.get(attId);
        const uid = s?.userId as string | undefined;
        if (!uid || need.has(uid)) continue;
        need.set(uid, pr);
        srcAtt.set(uid, attId);
      }
      const opened = await Promise.all(Array.from(need.entries()).map(
        ([uid, pr]) => srvEnsurePayrollCorrection(
          businessId, uid, pr, srcAtt.get(uid) ?? "")));
      correctionsOpened = opened.filter(Boolean).length;
    } catch (e) {
      console.error("[confirmFinalWage] 보완 요청 생성 실패(마감은 유지):", e);
    }

    // [R8-P3B.2 §20] 마감은 이미 끝났다 — 알림이 실패해도 마감 결과는 그대로다.
    try {
      await srvNotifyWageEvent("wageConfirmed", businessId,
        confirmedIds.map((attId) => {
          const d = attSnapById.get(attId) ?? {};
          const wd = (d.wageDetail ?? {}) as Record<string, unknown>;
          return {
            attendanceId: attId,
            userId: (d.userId as string | undefined) ?? "",
            workDateMs:
              (d.workDate as admin.firestore.Timestamp | undefined)
                ?.toMillis() ?? null,
            // 화면이 쓰던 값과 같은 순서: 실수령액 우선, 없으면 확정 금액.
            amount: (wd.netWage as number | undefined) ?? (d.finalWage as number | undefined) ?? 0,
          };
        }));
    } catch (e) {
      console.error("[confirmFinalWage] 마감 알림 실패(마감은 유지):", e);
    }

    return {
      success: true, processed: successCount, skipped,
      correctionsOpened,
      alreadyClosed, skippedReasons, // [12-06 감사8 F2]
    };
  }
);

// 마감 취소 — wageConfirmed → wageCalculated (트랜잭션으로 transferred 경합 방어)
export const callableCancelFinalConfirmation = onCall(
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
    // [판정293] 입력 고유화 — 같은 id 두 번이면 응답 수치(처리 수 등)가 틀렸다.
    const ccIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});
    // [PERM-WAGE-03] 서브어드민 canManageWage 세부 권한 검증

    const now = admin.firestore.FieldValue.serverTimestamp();
    let successCount = 0;
    const skipped: string[] = [];
    const ccAlreadyReopened: string[] = []; // [12-06 감사8 F3]
    const ccSkippedReasons: Record<string, string> = {}; // [12-06 감사8 F3]

    // [R7-RER.2 §3B·§4] 마감 취소보다 **먼저** 리뷰 자격을 보류한다.
    //
    //   리뷰 요청은 발급 시점의 자격을 담은 토큰이고, 발급 뒤 자격을 다시
    //   확인하는 자리는 없었다. 그래서 그 달의 마지막 확정 근무를 여기서
    //   되돌리면 근거 없는 리뷰가 그대로 제출될 수 있었다.
    //
    //   순서가 핵심이다. 취소를 먼저 하면 "근무는 이미 풀렸는데 토큰은 살아
    //   있는" 구간이 남고 그 구간의 제출은 막을 근거가 없다. 먼저 보류하면
    //   반대 방향으로만 틀린다 — 아직 자격이 있는 달을 잠깐 막는 것이고,
    //   아래 복구 단계가 같은 호출 안에서 되돌린다.
    //
    //   보류 대상은 **실제 근무로 세어지던 건**뿐이다. NO_SHOW·결근은
    //   confirmed 라도 자격에 들어가지 않았으므로 취소해도 자격이 변하지 않는다.
    const eligibilityTargets = new Map<string,
      {businessId: string; workerId: string; yearMonth: string}>();
    for (let gi = 0; gi < ccIds.length; gi += 100) {
      const refs = ccIds.slice(gi, gi + 100)
        .map((id) => db.collection("attendance").doc(id));
      const snaps = await db.getAll(...refs);
      for (const snap of snaps) {
        if (!snap.exists) continue;
        const d = snap.data()!;
        if (d.businessId !== businessId) continue;
        if (!srvIsActualFinalizedWork(d.status, d.wageStatus)) continue;
        const workerId = (d.userId as string | undefined) ?? "";
        const workDate = (d.workDate as Timestamp | undefined)?.toDate();
        if (!workerId || !workDate) continue;
        const {requestKey, yearMonth} =
          srvReviewRequestKeyOf(businessId, workerId, workDate);
        eligibilityTargets.set(requestKey, {businessId, workerId, yearMonth});
      }
    }
    // 보류에 실패하면 취소를 시작하지 않는다 — 막지 못한 창을 만들지 않는다.
    await srvSuspendReviewEligibility(new Set(eligibilityTargets.keys()));

    // [PERF-2026-07-16] attendance 항목별 독립 트랜잭션 → chunk-20 병렬화
    // runTransaction: 읽기-쓰기 원자성 보장 — 동시 transferred 전환 경합 방어 (변경 없음)
    const CHUNK = 20;
    // [R8-P3B.2] 실제로 취소된 건만 알림 대상이다.
    const canceledRows: {attendanceId: string; userId: string;
      workDateMs: number | null}[] = [];
    for (let ci = 0; ci < ccIds.length; ci += CHUNK) {
      const chunk = ccIds.slice(ci, ci + CHUNK);
      const chunkResults = await Promise.allSettled(
        chunk.map(async (id) => {
          const ref = db.collection("attendance").doc(id);
          return db.runTransaction(async (tx) => {
            const snap = await tx.get(ref);
            // [12-06 감사8 F3] 건너뛰는 이유를 돌려준다(예전: null 하나 — 화면이 사유 없이 '실패'만 셌다).
            if (!snap.exists) return "notFound" as const;
            const data = snap.data()!;
            // [SEC] businessId 교차검증 — 다른 사업장 근태 조작 차단
            if (data.businessId !== businessId) return "otherBusiness" as const;
            // [PAY-08] 중간정산 APPROVED lock — 마감 취소 차단
            if (data.activeInterimSettlementId) return "settlementLocked" as const;
            if (data.wageStatus === "transferred") return "transferred" as const;
            if (data.wageStatus === "calculated") return "already_reopened" as const;
            if (data.wageStatus !== "confirmed") return "notConfirmed" as const;
            // [R8-P3B.2] 알림에 쓸 사실을 트랜잭션 안에서 읽은 값으로 담는다.
            const cancelNotifyRow = {
              attendanceId: id,
              userId: (data.userId as string | undefined) ?? "",
              workDateMs:
                (data.workDate as admin.firestore.Timestamp | undefined)
                  ?.toMillis() ?? null,
            };

            const existingDetail = (data.wageDetail ?? {}) as Record<string, unknown>;
            const updatedDetail: Record<string, unknown> = {...existingDetail};
            delete updatedDetail.confirmedBy;
            delete updatedDetail.confirmedAt;

            tx.update(ref, {
              wageStatus: "calculated",
              wageDetail: Object.keys(updatedDetail).length > 0 ? updatedDetail : admin.firestore.FieldValue.delete(),
              finalConfirmedAt: admin.firestore.FieldValue.delete(),
              // [V3-FIX] paymentDueDate 삭제 — 클라이언트 _reverseCloseWages와 불일치 해소
              paymentDueDate: admin.firestore.FieldValue.delete(),
              // [CF-MED-1-FIX] 최상위 confirmedBy 필드 삭제 — callableConfirmFinalWage가 저장한 confirmedBy 잔류 방지
              // wageDetail 내부 confirmedBy는 위에서 JS delete로 처리했으나 Firestore 최상위 필드는 별도 삭제 필요
              confirmedBy: admin.firestore.FieldValue.delete(),
              // [PHASE4.1-CLEANUP] 계좌 스냅샷 5개 필드 삭제
              // wageAccountSnapshot*는 confirmed/transferred 상태에서만 유효한 snapshot.
              // calculated로 취소 시 stale snapshot을 제거해 snapshot semantics 보장.
              // re-confirm(callableConfirmFinalWage) 시 최신 계좌 정보로 새로 생성됨.
              // Flutter 클라이언트 calculated 상태 reader 없음 (전수 grep 확인).
              wageAccountSnapshotVersion: admin.firestore.FieldValue.delete(),
              wageAccountBankName: admin.firestore.FieldValue.delete(),
              wageAccountNumberEncrypted: admin.firestore.FieldValue.delete(),
              wageAccountHolder: admin.firestore.FieldValue.delete(),
              wageAccountSnapshotAt: admin.firestore.FieldValue.delete(),
              // [PII-DOC-R0.2] 재확인 표시도 스냅샷과 같은 생애를 가진다.
              //   남겨 두면 calculated 상태의 기록이 "확인 필요"를 달고 있게 되고,
              //   재확정 시 새로 판정될 값을 미리 주장하는 셈이 된다.
              wageAccountReviewRequired: admin.firestore.FieldValue.delete(),
              updatedAt: now,
            });
            // [R5-H] 위에서 confirmedBy·finalConfirmedAt 을 지운다. 그래서
            //   누가 확정을 되돌렸는지가 어디에도 남지 않았다. 여기 남긴다.
            srvWriteMoneyAudit(tx, ref, {
              eventType: "WAGE_REOPENED",
              businessId,
              workerId: (data.userId as string | undefined) ?? "",
              actorUid: callerUid,
              beforeWageStatus: "confirmed",
              afterWageStatus: "calculated",
              beforeFinalWage: (data.finalWage as number | undefined) ?? null,
            });
            return cancelNotifyRow;
          });
        })
      );
      chunkResults.forEach((r, j) => {
        if (r.status === "fulfilled" && typeof r.value === "object" && r.value) {
          successCount++;
          canceledRows.push(r.value);
        } else if (r.status === "fulfilled" && r.value === "already_reopened") {
          // [12-06 감사8 F3] 이미 마감 취소된 건 = 멱등 성공(시간 초과 뒤 재시도 포함).
          ccAlreadyReopened.push(chunk[j]);
        } else {
          if (r.status === "rejected") console.error(`마감 취소 실패 (${chunk[j]}):`, r.reason);
          skipped.push(chunk[j]);
          ccSkippedReasons[chunk[j]] = r.status === "fulfilled" ? String(r.value) : "error";
        }
      });
    }

    // [R7-RER.2 §3B·§3C] 취소가 끝난 뒤 **다시 센다**.
    //
    //   같은 달에 다른 확정 근무가 남아 있으면 자격은 유지돼야 한다(§3B).
    //   위에서 보류를 먼저 했으므로 여기서 풀어 주지 않으면 정상 월이
    //   막힌 채 남는다. 복구는 근거 attendance 문서를 transaction 안에서
    //   다시 읽고 판정한다 — 늦게 도착한 복구가 이미 취소된 근무를 근거로
    //   토큰을 되살리지 않는다.
    //
    //   deadline 은 그대로 둔다(§3C) — 자격이 돌아왔다는 것이 기한이
    //   늘어난다는 뜻은 아니다.
    //
    //   [R7-RER.2A §2] **풀기만 하면 안 된다.** 사전 보류는 쓸 토큰이 있을
    //   때만 유효하고, 토큰이 없던 달에 지연된 생성 트리거가 끼어들면 보류
    //   표시 없는 활성 토큰이 남는다. 그래서 여기서 다시 세고 양방향으로
    //   맞춘다 — 근거가 남았으면 풀고, 하나도 없으면 세운다.
    for (const [requestKey, t] of eligibilityTargets) {
      try {
        await srvReconcileReviewEligibility(
          requestKey, t.businessId, t.workerId, t.yearMonth);
      } catch (e) {
        // 취소는 이미 커밋됐다 — 되돌리지 않는다. 다만 조용히 넘기지 않는다:
        //   이 쓰기를 잃으면 토큰이 낡은 상태로 남는다. 그 경우의 최종
        //   권위는 `onReviewCreated` 의 월 자격 재확인이다(§4) — 응답
        //   형태는 기존 계약 그대로 두고, 사실은 로그에 남긴다.
        console.error(
          `[리뷰 자격 재집계] 실패 — 토큰 상태가 낡을 수 있다 (${requestKey}):`,
          e);
      }
    }

    // [R8-P3B.2 §20] 취소는 이미 커밋됐다 — 알림 실패가 되돌리지 않는다.
    try {
      await srvNotifyWageEvent("wageCancelConfirmed", businessId, canceledRows);
    } catch (e) {
      console.error("[cancelFinalConfirmation] 취소 알림 실패(취소는 유지):", e);
    }

    return {success: true, processed: successCount, skipped,
      alreadyReopened: ccAlreadyReopened, skippedReasons: ccSkippedReasons}; // [12-06 감사8 F3]
  }
);

// ─── callableWageCancel ──────────────────────────────────────────────────────
// [WAGE-CANCEL-FIX] 급여 확정 취소 CF — wageCalculated → wagePending
// 클라이언트 _processWageCancel 트랜잭션을 CF Admin SDK로 이전.
// 이전 이유:
//  1. 클라이언트 트랜잭션에 assertBizAdmin 없음 — rules만으로 사업장 교차검증
//  2. wageStatus: pending 직접 write → CF 이전으로 서버 강제 가능
export const callableWageCancel = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, attendanceId} = request.data as {businessId: string; attendanceId: string};
    if (!businessId || !attendanceId) {
      throw new HttpsError("invalid-argument", "businessId와 attendanceId가 필요합니다.");
    }

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});
    // [PERM-WAGE-04] 서브어드민 canManageWage 세부 권한 검증 — callableConfirmFinalWage·callableCancelFinalConfirmation과 대칭

    const attRef = db.collection("attendance").doc(attendanceId);
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(attRef);
      if (!snap.exists) throw new HttpsError("not-found", "출근 기록을 찾을 수 없습니다.");
      const data = snap.data()!;
      // [SEC] businessId 교차검증 — 다른 사업장 근태 조작 차단
      if (data.businessId !== businessId) {
        throw new HttpsError("permission-denied", "접근 권한이 없습니다.");
      }
      // wageConfirmed/wageTransferred 상태는 취소 불가
      if (data.wageStatus === "confirmed" || data.wageStatus === "transferred") {
        throw new HttpsError("failed-precondition", "이미 마감된 급여입니다. 마감 취소 기능을 사용하세요.");
      }
      if (data.wageStatus !== "calculated") {
        throw new HttpsError("failed-precondition", `현재 상태(${data.wageStatus})에서는 취소할 수 없습니다.`);
      }

      tx.update(attRef, {
        wageStatus: "pending",
        finalWage: admin.firestore.FieldValue.delete(),
        wageDetail: admin.firestore.FieldValue.delete(),
        // [12-05 이월] 이 근태가 받아 온/넘긴 이월을 함께 지운다 — 남은 이월(살아 있는 근태 합)이 자동으로 맞는다.
        deductionCarryDelta: admin.firestore.FieldValue.delete(),
        // yearMonth 삭제 — pending 복귀 시 _getPrevGrossTotal 집계 제외, stale 필드 방지
        yearMonth: admin.firestore.FieldValue.delete(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });

    return {success: true};
  }
);

// ─── callableUpdateWageDetail ─────────────────────────────────────────────────
// [M11-FIX] 급여 수정 CF 이전 — calculatedAt 서버 타임스탬프 강제 + wageConfirmed/transferred 차단
// 클라이언트 wage_confirm_dialog._processWageUpdate의 Firestore 직접 write를 CF Admin SDK로 이전.
// 이전 이유:
//  1. calculatedAt을 DateTime.now()로 설정 → 클라이언트 시계 조작으로 계산 시각 위조 가능
//  2. 트랜잭션 내 권한 검증 없이 businessId 기반 관리자 검증 → assertBizAdmin으로 강화
export const callableUpdateWageDetail = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);

    const {attendanceId, wageDetailMap} = request.data as {
      attendanceId: string;
      wageDetailMap: Record<string, unknown>;
    };

    if (!attendanceId) throw new HttpsError("invalid-argument", "attendanceId 필수");
    if (!wageDetailMap || typeof wageDetailMap !== "object") {
      throw new HttpsError("invalid-argument", "wageDetailMap 필수");
    }

    // 음수 additionalAmount/deductionAmount 차단 (클라이언트 유효성 검사 서버 재검증)
    const additionalAmount = Number(wageDetailMap.additionalAmount ?? 0);
    const deductionAmount = Number(wageDetailMap.deductionAmount ?? 0);
    if (additionalAmount < 0) throw new HttpsError("invalid-argument", "추가수당은 0 이상이어야 합니다.");
    if (deductionAmount < 0) throw new HttpsError("invalid-argument", "추가공제는 0 이상이어야 합니다.");
    // [V4-FIX] totalAmount/netWage 정수 범위 검증 — 클라이언트 임의 주입 방어
    const clientTotalAmount = Number(wageDetailMap.totalAmount ?? 0);
    const clientNetWage = Number(wageDetailMap.netWage ?? 0);
    if (!Number.isInteger(clientTotalAmount) || clientTotalAmount < 0 || clientTotalAmount > 999_999_999) {
      throw new HttpsError("invalid-argument", "totalAmount 값이 유효 범위(0~999,999,999)를 벗어났습니다.");
    }
    if (!Number.isInteger(clientNetWage) || clientNetWage < 0 || clientNetWage > clientTotalAmount) {
      throw new HttpsError("invalid-argument", "netWage 값이 유효 범위(0~totalAmount)를 벗어났습니다.");
    }
    // [DEDUCTION-RANGE-FIX] 보험료 공제 필드 음수·비수치 차단 — 음수 전달 시 finalWage 무제한 증폭 가능
    const INS_FIELDS = [
      "employmentInsuranceDeduction", "nationalPensionDeduction",
      "healthInsuranceDeduction", "ltcInsuranceDeduction",
      "incomeTaxDeduction", "retroactiveDeduction",
    ];
    for (const insField of INS_FIELDS) {
      const v = Number((wageDetailMap as Record<string, unknown>)[insField] ?? 0);
      if (!isFinite(v) || v < 0 || v > 999_999_999) {
        throw new HttpsError("invalid-argument", `${insField}은 0 이상 유효 범위 내여야 합니다.`);
      }
    }

    // [AUD-3 M2 · AUD-1 A1] 숫자 필드는 **숫자로만** 받는다 — 문자열("50000")·NaN·Infinity·소수 원·음수 거절.
    //   예전: 검사는 Number(v) 로 하고 저장은 원값(문자열)이라, 중간정산 합계가 문자열을 이어 붙였다(0+"50000"+30000).
    //   이제 통과한 값만 저장한다(같은 숫자 그대로 — 정상 입력 결과 동일).
    {
      const wdm0 = wageDetailMap as Record<string, unknown>;
      const bad = (f: string) => new HttpsError("invalid-argument", `${f} 값이 올바르지 않습니다.`, {code: "WAGE_FIELD_INVALID", field: f});
      const AMOUNT_FIELDS = ["baseAmount", "overtimeAmount", "nightAmount", "additionalAmount", "deductionAmount",
        "weeklyHolidayAmount", "totalAmount", "netWage", "earlyArrivalAmount", "employmentInsuranceDeduction",
        "nationalPensionDeduction", "healthInsuranceDeduction", "ltcInsuranceDeduction", "incomeTaxDeduction",
        "retroactiveDeduction"];
      const MINUTE_FIELDS = ["scheduledMinutes", "scheduledBreakMinutes", "actualMinutes", "breakMinutes", "workMinutes",
        "overtimeMinutes", "nightMinutes", "appliedScheduledBreakMinutes", "additionalBreakMinutes", "earlyArrivalMinutes"];
      const RATE_FIELDS = ["baseWage", "appliedMinimumWage", "appliedSupplementWage"];
      for (const f of AMOUNT_FIELDS) {
        if (!(f in wdm0) || wdm0[f] === null) continue;
        const v = wdm0[f];
        if (typeof v !== "number" || !Number.isInteger(v) || v < 0 || v > 999_999_999) throw bad(f);
      }
      for (const f of MINUTE_FIELDS) {
        if (!(f in wdm0) || wdm0[f] === null) continue;
        const v = wdm0[f];
        if (typeof v !== "number" || !Number.isInteger(v) || v < 0 || v > 100_000) throw bad(f);
      }
      for (const f of RATE_FIELDS) {
        if (!(f in wdm0) || wdm0[f] === null) continue;
        const v = wdm0[f];
        if (typeof v !== "number" || !Number.isFinite(v) || v < 0 || v > 10_000_000) throw bad(f);
      }
      if ("nightAllowanceApplied" in wdm0 && wdm0.nightAllowanceApplied !== null &&
          typeof wdm0.nightAllowanceApplied !== "boolean") throw bad("nightAllowanceApplied");
      for (const f of ["wageType", "taxDeductionType"]) {
        if (f in wdm0 && wdm0[f] !== null && (typeof wdm0[f] !== "string" || (wdm0[f] as string).length > 40)) throw bad(f);
      }
      if ("memo" in wdm0 && wdm0.memo !== null && (typeof wdm0.memo !== "string" || (wdm0.memo as string).length > 2000)) {
        throw bad("memo");
      }
      // [AUD-3 M2] 금액 불변식 — 앱(WageDetailDialog · TaxDeductionService.recomputeForAdjustment)·서버 계산(srvWageCalculate)과 같은 식.
      //   세전 = 기본 + 연장 + 야간 + 추가수당 − 추가공제 + 주휴(항목이 실려 왔을 때) · 실수령 = 세전 − 보험·세금 공제 6항목.
      //   T-01 레거시(실수령 0 · 세전 > 0)는 서버가 실수령을 계산하므로 실수령 식은 보지 않는다(기존 폴백 그대로).
      const num = (k: string) => (typeof wdm0[k] === "number" ? wdm0[k] as number : 0);
      if (typeof wdm0.baseAmount === "number") {
        const expectTotal = num("baseAmount") + num("overtimeAmount") + num("nightAmount") + num("additionalAmount") -
          num("deductionAmount") + num("weeklyHolidayAmount");
        if (num("totalAmount") !== expectTotal) {
          throw new HttpsError("invalid-argument", "세전 금액이 항목 합과 다릅니다. 다시 계산해 주세요.",
            {code: "WAGE_TOTAL_MISMATCH", expected: expectTotal, received: num("totalAmount")});
        }
      }
      const dedSum = num("employmentInsuranceDeduction") + num("nationalPensionDeduction") + num("healthInsuranceDeduction") +
        num("ltcInsuranceDeduction") + num("incomeTaxDeduction") + num("retroactiveDeduction");
      const legacyNetFallback = num("netWage") === 0 && num("totalAmount") > 0;
      // [12-05 이월] 실수령 = 세전 − 공제 6항목 − 받아 온 이월 + 넘긴 이월(이월 값은 트랜잭션에서 저장값으로 다시 맞춘다).
      const expNet = Math.max(0, num("totalAmount")) - dedSum - num("carriedInDeduction") + num("deferredDeduction");
      if (!legacyNetFallback && num("netWage") !== expNet) {
        throw new HttpsError("invalid-argument", "실수령 금액이 세전에서 공제를 뺀 값과 다릅니다. 다시 계산해 주세요.",
          {code: "WAGE_NET_MISMATCH", expected: expNet, received: num("netWage")});
      }
    }

    // [Phase 3.1] 휴게 breakdown 불변식 검증 (필드가 존재할 때만)
    const rawWDM = wageDetailMap as Record<string, unknown>;
    srvAssertBreakBreakdown(rawWDM); // [12-06] 급여 확정과 같은 공용 검사(break_validation.ts)

    // [.60] 이 수정의 기준이 된 저장 버전 — 지금 저장값과 다르면 덮지 않는다(다른 관리자 수정·서버 재계산·앱의 낡은 공제).
    //   값이 없으면(구 앱) 기존 동작. 비교하는 것은 화면이 저장값에서 가져온 숫자뿐이다.
    //   [SERVER-MERGE-1] DEV 11-04 .81 배포 후보(c71/cand/UPD ca162302)의 변경을 옮겼다. 앱 wage_confirm_dialog 가 보내고 WAGE_CHANGED 를 처리한다.
    const UPD_KEYS = ["netWage", "totalAmount", "additionalAmount", "deductionAmount", "nationalPensionDeduction",
      "healthInsuranceDeduction", "ltcInsuranceDeduction", "employmentInsuranceDeduction", "incomeTaxDeduction", "retroactiveDeduction"];
    const rawExpectedCurrent = (request.data as Record<string, unknown>)["expectedCurrent"];
    let expectedCurrent: Record<string, number> | null = null;
    if (rawExpectedCurrent !== undefined && rawExpectedCurrent !== null) {
      if (typeof rawExpectedCurrent !== "object") throw new HttpsError("invalid-argument", "expectedCurrent 형식이 올바르지 않습니다.");
      expectedCurrent = {};
      for (const k of UPD_KEYS) {
        const v = (rawExpectedCurrent as Record<string, unknown>)[k] ?? 0;
        if (typeof v !== "number" || !Number.isFinite(v)) throw new HttpsError("invalid-argument", `expectedCurrent.${k} 값이 올바르지 않습니다.`);
        expectedCurrent[k] = v;
      }
    }

    // 1. attendance 사전 읽기 (businessId 추출 → assertBizAdmin)
    const attRef = db.collection("attendance").doc(attendanceId);
    const attSnap = await attRef.get();
    if (!attSnap.exists) throw new HttpsError("not-found", "출근 기록을 찾을 수 없습니다.");
    const attData = attSnap.data()!;

    // 2. 관리자 권한 검증 (트랜잭션 외부 — assertBizAdmin은 Firestore 2회 read)
    // [PERM-WAGE-05 · J01] 대상 근태의 사업장 관계 + canManageWage(역할 이름으로 건너뛰지 않는다).
    await authorizeBusiness(callerUid, attData.businessId as string, {perm: "canManageWage"});
    // [R6.3] 관리자 급여내역 수정도 지급일정 약속을 바꾸지 못한다.
    const updWageAppId = attData.applicationId as string | undefined;
    const updWageAppSnap = updWageAppId ?
      await db.collection("applications").doc(updWageAppId).get() : null;
    const updWagePaySchedule = await srvResolvePromisedPaySchedule(
      updWageAppSnap?.exists ? updWageAppSnap.data()! : null,
      updWageAppId,
      (attData.wageDetail ?? {}) as Record<string, unknown>);

    // [판정296 §2-4 M2] 약속 유형·단가·기본금이 빠지거나(null) 유형이 바뀌어 검사가 생략되거나 맵에서 사라지지 않게 한다.
    //   · wageType 은 저장된 약속 유형(근태 wageDetail → 없으면 지원서)과 같아야 한다 — 시급/일급은 TO 레벨 고정(변경 불가).
    //   · 저장 맵에 있던 wageType/baseWage/baseAmount 를 빼거나 null 로 보내면 거절한다(맵 통째 교체로 소실 · 최저임금/세전 검사 생략).
    //   · 저장 맵에 유형이 없고 지원서에 있으면 그 유형으로 채운다(최저임금 검사가 유형을 본다).
    {
      const wdmT = wageDetailMap as Record<string, unknown>;
      const storedWd = (attData.wageDetail ?? {}) as Record<string, unknown>;
      const appWageType = updWageAppSnap?.exists ? updWageAppSnap.get("wageType") : undefined;
      const promisedType = typeof storedWd.wageType === "string" ? storedWd.wageType as string :
        (typeof appWageType === "string" ? appWageType as string : null);
      for (const f of ["wageType", "baseWage", "baseAmount"]) {
        if ((wdmT[f] === undefined || wdmT[f] === null) && storedWd[f] !== undefined && storedWd[f] !== null) {
          throw new HttpsError("invalid-argument", `${f} 값이 빠졌습니다. 다시 불러온 뒤 수정해 주세요.`,
            {code: "WAGE_FIELD_MISSING", field: f});
        }
      }
      if (promisedType && wdmT.wageType != null && wdmT.wageType !== promisedType) {
        throw new HttpsError("invalid-argument", "급여 유형(시급/일급)은 바꿀 수 없습니다.",
          {code: "WAGE_TYPE_CHANGED", promised: promisedType});
      }
      if (promisedType && wdmT.wageType == null) wdmT.wageType = promisedType;
    }

    // [AUD-3 M2] 시급제 정정은 그 근무 연도 최저임금 미만으로 저장하지 않는다(계산 확정 WAG-02 와 같은 판정 · 같은 출처).
    {
      const wdm1 = wageDetailMap as Record<string, unknown>;
      if (wdm1.wageType === "hourly" && typeof wdm1.baseWage === "number") {
        const cfgSnapU = await db.collection("settings").doc("wage_config").get();
        const cfgU = cfgSnapU.data() ?? {};
        const wdTsU = attData.workDate as admin.firestore.Timestamp | undefined;
        const yrU = kstWall(wdTsU?.toMillis() ?? Date.now()).year;
        const minU = srvGetMinimumWage(yrU, cfgU);
        if (minU > 0 && (wdm1.baseWage as number) < minU) {
          throw new HttpsError("invalid-argument", `시급(${wdm1.baseWage}원)이 ${yrU}년 최저임금(${minU}원) 미만입니다.`,
            {code: "WAGE_BELOW_MINIMUM", minimumWage: minU});
        }
      }
    }

    // [12-05 급여·세금 전수] 공제 6항목은 서버가 그 근무 연도 요율로 다시 계산한 값과 같아야 한다.
    //   (세전이 그대로면 저장 공제 그대로 · 공제 방식은 저장값 · 규칙은 앱 recomputeForAdjustment 와 같다.)
    const cfgDed = (await db.collection("settings").doc("wage_config").get()).data() ?? {};
    const yrDed = kstWall((attData.workDate as admin.firestore.Timestamp | undefined)?.toMillis() ?? Date.now()).year;
    const ratesDed = srvRatesFromCfg(yrDed, cfgDed);

    // 3. 트랜잭션 (wageStatus 재확인 + 업데이트 — race condition 방어)
    await db.runTransaction(async (tx) => {
      const freshSnap = await tx.get(attRef);
      if (!freshSnap.exists) throw new HttpsError("not-found", "출근 기록을 찾을 수 없습니다.");
      const freshData = freshSnap.data()!;

      const wageStatus = freshData.wageStatus as string;
      if (wageStatus === "transferred") {
        throw new HttpsError("failed-precondition", "이미 이체된 급여는 수정할 수 없습니다.");
      }
      if (wageStatus === "confirmed") {
        throw new HttpsError("failed-precondition", "이미 확정된 급여는 수정할 수 없습니다.");
      }
      // [12-06 같은 유형 점검] 허용 목록 — 계산된(확정 대기) 급여만 정정한다. 예전에는 이체·확정만 막아 미계산(pending)
      //   근태에도 finalWage·wageDetail 이 써졌다(급여 취소 callableWageCancel 은 이미 calculated 만 받는다).
      if (wageStatus !== "calculated") {
        throw new HttpsError("failed-precondition", "급여를 먼저 계산(확정)한 뒤 수정해 주세요.",
          {code: "WAGE_NOT_EDITABLE", wageStatus: wageStatus ?? null});
      }
      if (expectedCurrent) {
        const stored = (freshData.wageDetail ?? {}) as Record<string, unknown>;
        const cur: Record<string, number> = {};
        for (const k of UPD_KEYS) cur[k] = Number(stored[k] ?? 0);
        if (UPD_KEYS.some((k) => cur[k] !== expectedCurrent![k])) {
          throw new HttpsError("failed-precondition",
            "이 급여가 그 사이 바뀌었습니다. 다시 불러온 내용을 확인한 뒤 수정해 주세요.",
            {code: "WAGE_CHANGED", current: cur});
        }
      }
      // [12-06] 공제 검증은 상태·변경 확인(이체·확정·WAGE_CHANGED) 뒤 — 낡은 화면이면 "그 사이 바뀜"을 먼저 알린다.
      // [F2] 아래 블록이 저장된 이월 값으로 검증한 실수령 — finalWage 는 이 값을 그대로 쓴다(정상 0원 포함).
      let verifiedNet: number | null = null;
      {
        const storedDed = (freshData.wageDetail ?? {}) as Record<string, unknown>;
        const wdmD = wageDetailMap as Record<string, unknown>;
        if (typeof storedDed.taxDeductionType === "string" && wdmD.taxDeductionType != null &&
            wdmD.taxDeductionType !== storedDed.taxDeductionType) {
          throw new HttpsError("invalid-argument", "공제 방식은 정정에서 바꿀 수 없습니다.",
            {code: "WAGE_DEDUCTION_TYPE_CHANGED"});
        }
        // [12-05 이월] 이월을 받아 왔거나 넘긴 근태는 금액 정정 대신 계산 취소 후 재계산(이월 사슬이 같이 움직여야 한다).
        const sNum = (k: string) => (typeof storedDed[k] === "number" ? storedDed[k] as number : 0);
        const amountChanged = Number(wdmD.totalAmount ?? 0) !== sNum("totalAmount");
        if (amountChanged && (sNum("carriedInDeduction") !== 0 || sNum("deferredDeduction") !== 0)) {
          throw new HttpsError("failed-precondition",
            "이월 공제가 걸린 급여는 금액을 고칠 수 없습니다. 급여 계산을 취소한 뒤 다시 계산해 주세요.",
            {code: "WAGE_CARRY_LOCKED"});
        }
        for (const k of ["carriedInDeduction", "deferredDeduction", "firstMonthExempt", "dailyDeductionCap"]) {
          if (k in storedDed) wdmD[k] = storedDed[k]; else delete wdmD[k];
        }
        const exp = srvExpectedAdjustmentDeductions(storedDed, Number(wdmD.totalAmount ?? 0), ratesDed);
        if (exp === "RATES_MISSING") throw srvInsuranceRatesUnavailableError(yrDed);
        const got = (k: string) => (typeof wdmD[k] === "number" ? wdmD[k] as number : 0);
        const diff = SRV_DEDUCTION_FIELDS.filter((k) => got(k) !== exp[k]);
        if (diff.length > 0) {
          throw new HttpsError("invalid-argument",
            "세금·보험 공제가 기준과 다릅니다. 화면을 다시 불러온 뒤 수정해 주세요.",
            {code: "WAGE_DEDUCTION_MISMATCH", fields: diff, expected: exp});
        }
        // [12-05 이월] 실수령은 저장된 이월 값으로 다시 본다(앱이 보낸 이월 값은 쓰지 않는다).
        const expSum = SRV_DEDUCTION_FIELDS.reduce((a, k) => a + exp[k], 0);
        const totalD = Math.max(0, Number(wdmD.totalAmount ?? 0));
        const netByStored = totalD - expSum - sNum("carriedInDeduction") + sNum("deferredDeduction");
        const legacyNet0 = got("netWage") === 0 && totalD > 0;
        if (!legacyNet0 && got("netWage") !== netByStored) {
          throw new HttpsError("invalid-argument", "실수령 금액이 세전에서 공제를 뺀 값과 다릅니다. 다시 계산해 주세요.",
            {code: "WAGE_NET_MISMATCH", expected: netByStored, received: got("netWage")});
        }
        verifiedNet = netByStored;
        // [F2 · 기존 표시 잔여] 초과근무 설명(연장·가산 분)은 계산 writer 가 저장한다. 앱 값은 믿지 않고,
        //   근무·예정 분이 저장본과 같으면 저장본 값을 유지 · 달라졌으면 지운다(화면은 기존 표시로 돌아간다).
        const sameMinutes = ["workMinutes", "scheduledMinutes", "scheduledBreakMinutes"]
          .every((k) => Number(wdmD[k] ?? 0) === sNum(k));
        for (const k of ["contractExcessMinutes", "premiumOvertimeMinutes"]) {
          if (sameMinutes && k in storedDed) wdmD[k] = storedDed[k]; else delete wdmD[k];
        }
        // 일용 8일 규칙: 정정한 공제가 하루 상한·세전을 넘으면 이월이 필요하다 — 계산 취소 후 재계산으로.
        if (amountChanged && storedDed.taxDeductionType === "daily_auto_8" &&
            expSum > Math.min(totalD, srvDailyDeductionCap(cfgDed))) {
          throw new HttpsError("failed-precondition",
            "고친 금액으로는 하루 공제 한도를 넘어 다음 근무로 넘겨야 합니다. 급여 계산을 취소한 뒤 다시 계산해 주세요.",
            {code: "WAGE_CARRY_LOCKED"});
        }
      }

      // effectiveNetWage 계산 (Dart WageDetailModel.effectiveNetWage getter 재구현)
      // CF는 항상 calculatedAt=serverTimestamp 설정 → isCalculated=true → netWage 우선 사용
      // T-01 마이그레이션 폴백: netWage==0 && totalAmount>0 → 수식으로 재계산
      const totalAmount = Number(wageDetailMap.totalAmount ?? 0);
      const totalInsuranceDeduction =
        Number(wageDetailMap.employmentInsuranceDeduction ?? 0) +
        Number(wageDetailMap.nationalPensionDeduction ?? 0) +
        Number(wageDetailMap.healthInsuranceDeduction ?? 0) +
        Number(wageDetailMap.ltcInsuranceDeduction ?? 0) +
        Number(wageDetailMap.incomeTaxDeduction ?? 0) +
        Number(wageDetailMap.retroactiveDeduction ?? 0);
      const netWage = Number(wageDetailMap.netWage ?? 0);
      let finalWage: number;
      if (verifiedNet != null) {
        // [F2] 새 이월 제도에서 0원은 정상 실수령일 수 있다 — 이월을 뺀 옛 폴백식으로 바꾸지 않는다.
        finalWage = Math.max(0, Math.min(verifiedNet, 999999999));
      } else if (netWage === 0 && totalAmount > 0) {
        finalWage = Math.max(0, Math.min(totalAmount - totalInsuranceDeduction, 999999999));
      } else {
        finalWage = Math.max(0, Math.min(netWage, 999999999));
      }

      // yearMonth 추출 (YYYY-MM 형식 통일). [KST-FIX] workDate = KST 자정 UTC ms → getFullYear() UTC 오차
      const wdTimestamp = freshData.workDate as admin.firestore.Timestamp | undefined;
      const yearMonth = kstYearMonthLoose(wdTimestamp?.toMillis() ?? Date.now());

      // [WAGE-DETAIL-WHITELIST-FIX] 허용 필드 화이트리스트 — deny-list는 신규 민감 필드 추가 시 자동 노출 위험
      // calculatedBy/calculatedAt은 아래에서 CF가 강제 덮어씀
      const WAGE_DETAIL_ALLOW_FIELDS = [
        "wageType", "baseWage", "scheduledMinutes", "scheduledBreakMinutes", "actualMinutes",
        "breakMinutes", "workMinutes", "overtimeMinutes", "nightMinutes",
        // [Phase 3.1] breakdown 필드 — 없으면 wageDetail 맵 교체 시 Firestore에서 자연 삭제됨
        "appliedScheduledBreakMinutes", "additionalBreakMinutes",
        "baseAmount", "overtimeAmount", "nightAmount", "additionalAmount",
        "deductionAmount", "weeklyHolidayAmount", "totalAmount",
        "nightAllowanceApplied", "appliedMinimumWage", "taxDeductionType",
        "netWage", "earlyArrivalMinutes", "earlyArrivalAmount",
        "appliedSupplementWage", "employmentInsuranceDeduction",
        "nationalPensionDeduction", "healthInsuranceDeduction",
        "ltcInsuranceDeduction", "incomeTaxDeduction", "retroactiveDeduction",
        "payScheduleType", "payScheduleDay",
        // [M11-MEMO-FIX] memo 미포함 시 wageDetail 전체 map replacement에서 삭제됨
        "memo",
        // [F2] 이월 메타 — 위 공제 검증 블록이 저장본 값으로 되돌려 둔 것(앱 값 아님). 빠지면 맵 교체로 지워졌다.
        "carriedInDeduction", "deferredDeduction", "firstMonthExempt", "dailyDeductionCap",
        // [F2 · 기존 표시 잔여] 초과근무 설명 — 위 블록에서 저장본 값 유지 또는 삭제로 정리됨
        "contractExcessMinutes", "premiumOvertimeMinutes",
      ];
      const safeWageDetailMap: Record<string, unknown> = {};
      const rawWDMap = wageDetailMap as Record<string, unknown>;
      for (const f of WAGE_DETAIL_ALLOW_FIELDS) {
        if (f in rawWDMap) safeWageDetailMap[f] = rawWDMap[f];
      }
      // [R6.3] 지급일정은 이 경로로도 바뀌지 않는다 — 약속이 이긴다.
      if (updWagePaySchedule.payScheduleType != null) {
        safeWageDetailMap["payScheduleType"] = updWagePaySchedule.payScheduleType;
        if (updWagePaySchedule.payScheduleDay != null) {
          safeWageDetailMap["payScheduleDay"] = updWagePaySchedule.payScheduleDay;
        } else {
          delete safeWageDetailMap["payScheduleDay"];
        }
      }

      tx.update(attRef, {
        finalWage,
        wageDetail: {
          ...safeWageDetailMap,
          calculatedBy: callerUid,
          // [M11-FIX] calculatedAt 서버 타임스탬프 강제 — 클라이언트 DateTime.now() 조작 차단
          calculatedAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        yearMonth,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      // [R5-H] 이전 wageDetail 은 통째로 덮어써진다. 금액에 영향을 준 항목만
      //   before → after 로 남긴다 — 스냅샷을 복제하지 않는다.
      const prevWageDetail =
        (freshData.wageDetail ?? {}) as Record<string, unknown>;
      const prevFinalWage = (freshData.finalWage as number | undefined) ?? null;
      const wageChanged =
        srvMoneyAuditWageDiff(prevWageDetail, safeWageDetailMap);
      // 금액이 실제로 달라진 것이 없으면 사건을 만들지 않는다.
      if (Object.keys(wageChanged).length > 0 || prevFinalWage !== finalWage) {
        srvWriteMoneyAudit(tx, attRef, {
          eventType: "WAGE_ADJUSTED",
          businessId: (freshData.businessId as string | undefined) ?? "",
          workerId: (freshData.userId as string | undefined) ?? "",
          actorUid: callerUid,
          beforeWageStatus: wageStatus,
          afterWageStatus: wageStatus,
          beforeFinalWage: prevFinalWage,
          afterFinalWage: finalWage,
          changed: wageChanged,
        });
      }
    });

    return {success: true};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님 · 12-07 parity 시험이 읽는다).
export {srvCalculatePaymentDueDate};
