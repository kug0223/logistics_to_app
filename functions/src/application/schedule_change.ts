// application/schedule_change.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {authorizeBusiness, requireAuth} from "../common/guard";
import {ARCHIVE_NEW_WORK_MESSAGE, srvAssertBizOpenInTx} from "../common/business";
import {onCall} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {srvKstDateKey, srvKstDateNum, kstDayStartMs, kstWall} from "../common/kst";

// ─── callableGetScheduleChangeRequests ───────────────────────────────────────
// 스케줄 변경 요청 목록 조회 — Admin SDK server-side 권한 검증
// [RULE-FIX-CF 2026-07-13] schedule_change_requests admin list 규칙 근본 해결
// Input : businessId (필수), pendingOnly? (기본 false), limit? (기본 2000, 최대 5000)
// Output: { items: [{id: string, ...requestFields}], count: number }
export const callableGetScheduleChangeRequests = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, pendingOnly, limit: rawLimit} =
      (request.data ?? {}) as {
        businessId?: string;
        pendingOnly?: boolean;
        limit?: number;
      };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});

    // [CROSS-DOMAIN-R5.1C] 일정변경 요청 read = canManageWorkers.
    //
    //   같은 일을 두고 판정이 셋이었다:
    //     승인/거절 writer  canManageWorkers
    //     알림 라우트       canManageWorkers
    //     이 reader        membership만
    //   그래서 권한이 하나도 없는 SubAdmin이 근로자 이름·현재 일정·
    //   요청 일정·사유가 담긴 목록을 통째로 읽을 수 있었다.
    //
    //   살아 있는 소비자는 ScheduleRequestManagementDialog 하나이고
    //   그 화면의 일이 승인/거절이다 — 읽기와 처리가 같은 권한이어야 한다.
    //   (날짜 단위 변형 callableGetScheduleChangeRequestsForDate는
    //    고정근무 관리에서 계약 맥락으로 쓰여 여기서 건드리지 않는다.)

    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 2000,
      5000
    );

    let q: admin.firestore.Query = db
      .collection("schedule_change_requests")
      .where("businessId", "==", businessId);

    if (pendingOnly === true) q = q.where("status", "==", "PENDING");

    q = q.orderBy("requestedAt", "desc").limit(cap);

    const snap = await q.get();
    const items = snap.docs.map(d => ({id: d.id, ...serializeFirestoreData(d.data())}));
    return {items, count: items.length};
  }
);

// ─── callableGetScheduleChangeRequestsForDate ────────────────────────────────
// 여러 사업장의 특정 날짜 스케줄 변경 요청 조회 (CF 이전 2026-07-13)
// 기존: Flutter에서 사업장별 isEqualTo 쿼리를 병렬 실행 → Security Rules PERMISSION_DENIED
// 수정: CF에서 Admin SDK로 쿼리 → 규칙 우회, 서버측 권한 검증
export const callableGetScheduleChangeRequestsForDate = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessIds, dateMs} = (request.data ?? {}) as {
      businessIds?: string[];
      dateMs?: number;
    };

    if (!Array.isArray(businessIds) || businessIds.length === 0 || businessIds.length > 20) {
      throw new HttpsError("invalid-argument", "businessIds는 1~20개 사이여야 합니다.");
    }
    if (!Number.isFinite(dateMs)) {
      throw new HttpsError("invalid-argument", "dateMs(날짜 Unix ms)가 필요합니다.");
    }

    // 권한 검증: 요청한 **모든** businessId 에 대해 사업장 관계로 인가(J02) — 하나라도 거절이면 전체 거절(지금 그대로).
    //   [CROSS-DOMAIN-R5.1D] 이 목록을 보는 화면(고정근무 관리)은 같은 자리에서 승인·거절까지 한다. 그 writer 는
    //   canManageWorkers 를 요구하므로 읽기도 같은 권한이다 — 하위 관리자는 두 배정 필드 + 현재 멤버 행 + canManageWorkers.
    //   (화면은 이 거절을 '표시 없음'으로 받아 목록 자체는 뜬다.)
    for (const bid of businessIds) {
      await authorizeBusiness(callerUid, bid, {perm: "canManageWorkers"});
    }

    // [M-8 수정 2026-07-15] targetDate 날짜 범위 필터를 Firestore 쿼리에 추가 — 전체 PENDING 조회 방지
    // KST 기준 하루 범위 계산 (UTC = KST - 9h)
    const startOfDayUTC = new Date(kstDayStartMs(dateMs!));
    const endOfDayUTC = new Date(startOfDayUTC.getTime() + 86400000);
    const startTs = admin.firestore.Timestamp.fromDate(startOfDayUTC);
    const endTs = admin.firestore.Timestamp.fromDate(endOfDayUTC);

    // 사업장별 병렬 쿼리 (복합 인덱스: businessId + targetDate + status)
    // [R7-CROSSCUT-TIME.1C] 클라이언트가 보낸 날짜도 같은 자(尺)로 읽는다.
    const requestedDayNum = srvKstDateNum(new Date(dateMs!));
    const snaps = await Promise.all(
      businessIds.map((bid) =>
        db.collection("schedule_change_requests")
          .where("businessId", "==", bid)
          .where("status", "==", "PENDING")
          .where("targetDate", ">=", startTs)
          .where("targetDate", "<", endTs)
          .get()
      )
    );

    const items: Record<string, unknown>[] = [];
    for (const snap of snaps) {
      for (const doc of snap.docs) {
        const data = doc.data();
        // targetDate 날짜 매칭 (Firestore 쿼리에서 필터됐으나 KST 경계 이중 확인)
        //
        // [R7-CROSSCUT-TIME.1C] 이중 확인이 **런타임 로컬 성분**으로 되어
        //   있었다. 위 쿼리 경계는 KST 하루로 정확히 잡아 놓고, 그 뒤의
        //   확인이 다른 자(尺)를 쓰면 경계일의 요청이 조용히 사라진다.
        //   쓰기 경로와 같은 `srvKstDateNum` 으로 맞춘다.
        const td = data["targetDate"] as admin.firestore.Timestamp | null | undefined;
        if (!td) continue;
        if (srvKstDateNum(td.toDate()) === requestedDayNum) {
          items.push({id: doc.id, ...serializeFirestoreData(data)});
        }
      }
    }

    return {items};
  }
);

// ─── callableApproveScheduleChangeRequest ────────────────────────────────────
// [H3-FIX] 스케줄 변경 요청 승인/거절 CF 이전 — respondedByUid 서버 기록 + 원자적 배열 처리
// 클라이언트 approveScheduleChangeRequest/rejectScheduleChangeRequest의 Firestore 직접 write를 CF Admin SDK로 이전.
// 이전 이유:
//  1. respondedByUid를 클라이언트가 임의 설정 → 다른 관리자 UID 위조 가능 (M5 취약점)
//     CF 이전으로 callerUid를 CF가 직접 기록 → 위조 차단
//  2. 트랜잭션 내 businessId 권한 검증 없이 rules에만 의존 → CF assertBizAdmin으로 강화
// rules에서 관리자 PENDING→APPROVED/REJECTED 직접 전환 브랜치 삭제 완료
/**
 * [L56 r5] 스케줄 변경 승인/거절 알림 문구 — 예전 커밋 뒤 블록과 같은 식(표시용 월/일 · KST).
 *   승인 거래 안에서 작업을 만들 때 쓴다. 승인 판정 본문의 날짜 비교(KST 날짜 번호)와 섞이지 않게 함수로 뺐다.
 * @param {FirebaseFirestore.DocumentData} scrData 요청 문서
 * @param {string} action APPROVED | REJECTED
 * @param {string | undefined} rejectReason 거절 사유
 * @return {{title: string, body: string}} 제목·본문
 */
function srvScheduleDecisionNotice(
  scrData: FirebaseFirestore.DocumentData, action: string, rejectReason: string | undefined
): {title: string; body: string} {
  const targetDateKST = kstWall(scrData.targetDate as admin.firestore.Timestamp);
  const dateStr = `${targetDateKST.month}월 ${targetDateKST.day}일`;
  const title = action === "APPROVED" ? "스케줄 변경 승인" : "스케줄 변경 거절";
  const body = action === "APPROVED"
    ? `${dateStr} 스케줄 변경 요청이 승인되었습니다.`
    : `${dateStr} 스케줄 변경 요청이 거절되었습니다.${rejectReason ? ` 사유: ${rejectReason}` : ""}`;
  return {title, body};
}

export const callableApproveScheduleChangeRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {requestId, action, rejectReason} = request.data as {
      requestId: string;
      action: "APPROVED" | "REJECTED";
      rejectReason?: string;
    };

    if (!requestId) throw new HttpsError("invalid-argument", "requestId 필수");
    if (action !== "APPROVED" && action !== "REJECTED") {
      throw new HttpsError("invalid-argument", "action은 APPROVED 또는 REJECTED만 허용됩니다.");
    }
    // [BUG-3 수정 2026-07-14] rejectReason 길이 제한 — callableRequestTermination(500자)과 일관성
    // 미적용 시 무제한 텍스트가 Firestore 저장 + FCM 알림 본문에 그대로 노출
    if (rejectReason && rejectReason.length > 500) {
      throw new HttpsError("invalid-argument", "rejectReason은 최대 500자까지 입력 가능합니다.");
    }

    // 1. 요청 문서 사전 읽기 (businessId·applicationId·applicantUid·requestType·targetDate 추출)
    const requestRef = db.collection("schedule_change_requests").doc(requestId);
    const requestSnap = await requestRef.get();
    if (!requestSnap.exists) throw new HttpsError("not-found", "요청을 찾을 수 없습니다.");
    const scrData = requestSnap.data()!;

    // 2. 요청 문서의 사업장으로 인가 — 하위 관리자는 canManageWorkers.
    const scrBusinessId = scrData.businessId as string;
    await authorizeBusiness(callerUid, scrBusinessId, {perm: "canManageWorkers"});

    // 3. 사전 상태 확인 (트랜잭션 전 조기 차단)
    if ((scrData.status as string) !== "PENDING") {
      throw new HttpsError("failed-precondition", `이미 처리된 요청입니다 (${scrData.status as string}).`);
    }

    // 4. 트랜잭션 (상태 재확인 + 업데이트 + application 배열 처리 — race condition 방어)
    await db.runTransaction(async (tx) => {
      // [SCR-FIX] Firestore 트랜잭션 규칙: 모든 read를 write 이전에 수행
      // [ARCHIVE-WRITER-FENCE] 추가 근무(EXTRA_WORK) 승인은 새 근무일을 만든다 — 사업장을 보지 않았다.
      //   휴무·취소처럼 근무를 줄이는 요청은 종료 뒤에도 처리할 수 있어야 하므로 막지 않는다.
      if (scrData.requestType === "EXTRA_WORK") {
        await srvAssertBizOpenInTx(tx, scrBusinessId, ARCHIVE_NEW_WORK_MESSAGE);
      }
      const freshSnap = await tx.get(requestRef);
      if (!freshSnap.exists) throw new HttpsError("not-found", "요청을 찾을 수 없습니다.");
      if ((freshSnap.data()!.status as string) !== "PENDING") {
        throw new HttpsError("failed-precondition", "이미 처리된 요청입니다 (동시 처리 충돌).");
      }

      // [판정297 승인 callable · F296-56 CH1] 지원서 대조·생성 주체별 유형 검증을 **승인과 거절 모두**에서 한다.
      //   예전: 거절 갈래는 지원서를 읽지 않아, 관계없는 사용자(applicantUid)를 넣은 요청 문서를 '거절'하면 그 사용자에게
      //   거절 알림이 갔다. 어긋난 기존 문서는 처리하지 않고(PENDING 보류) 알림도 만들지 않는다 — 확인 필요 코드로 거절한다.
      const freshScr = freshSnap.data()!;
      const scrAppId = freshScr.applicationId;
      if (typeof scrAppId !== "string" || scrAppId.length === 0 || scrAppId.includes("/")) {
        throw new HttpsError("failed-precondition", "요청의 지원서 연결을 확인할 수 없습니다.",
          {code: "SCR_RELATION_MISMATCH", reason: "APPLICATION_ID"});
      }
      {
        // 앱 모델과 같은 해석: requestedBy 없음 = APPLICANT(옛 문서) · requestedByUid 는 있으면 applicantUid 와 같아야 한다.
        const by = freshScr.requestedBy == null ? "APPLICANT" : freshScr.requestedBy;
        const t = freshScr.requestType;
        const okType = by === "APPLICANT" ?
          ((freshScr.requestedByUid == null || freshScr.requestedByUid === freshScr.applicantUid) &&
            ["LEAVE", "CANCEL_LEAVE", "CANCEL_EXTRA"].includes(t)) :
          by === "ADMIN" ? ["NO_WORK", "EXTRA_WORK"].includes(t) : false;
        if (!okType) {
          throw new HttpsError("failed-precondition", "요청을 만든 사람과 요청 종류가 맞지 않습니다. 확인이 필요합니다.",
            {code: "SCR_TYPE_INVALID"});
        }
      }
      const appRef: admin.firestore.DocumentReference = db.collection("applications").doc(scrAppId);
      const appSnap = await tx.get(appRef); // read-before-write: write 이전에 read
      if (action === "APPROVED" && !appSnap.exists) {
        // [SCR-02] application 미존재 시 throw — SCR만 APPROVED되고 날짜 미갱신 silent fail 방지
        throw new HttpsError("not-found", "연결된 지원서를 찾을 수 없습니다. 스케줄 변경을 적용할 수 없습니다.");
      }
      // [M1-FIX] 교차검증도 write 이전에 수행 — 거절도 같은 대조(지원서 없음 = 확인 필요)
      if (!appSnap.exists || appSnap.get("businessId") !== freshScr.businessId ||
          appSnap.get("businessId") !== scrBusinessId) {
        throw new HttpsError("permission-denied", "애플리케이션이 해당 사업장에 속하지 않습니다.",
          {code: "SCR_RELATION_MISMATCH", reason: "BUSINESS"});
      }
      if (appSnap.get("uid") !== freshScr.applicantUid) {
        throw new HttpsError("permission-denied", "애플리케이션 소유자가 요청자와 일치하지 않습니다.",
          {code: "SCR_RELATION_MISMATCH", reason: "APPLICANT"});
      }
      if (action === "APPROVED") {
        const appDataPre = appSnap.data()!;

        // [5B.3A.2-APPROVE-RANGE] targetDate effectiveRange 재검증
        // create 이후 actualResignDate 지정 / workEndDate 변경 등으로 범위가 좁아질 수 있음
        {
          const targetTs = scrData.targetDate as admin.firestore.Timestamp;
          const effectiveStart = (appDataPre.desiredStartDate ?? appDataPre.workDate) as admin.firestore.Timestamp;
          const effectiveEnd = (appDataPre.actualResignDate ?? appDataPre.workEndDate ?? null) as admin.firestore.Timestamp | null;
          // [R7-CROSSCUT-TIME.1C] 달력일 비교는 **KST 날짜 수**로 한다.
          //
          //   예전에는 KST 성분을 뽑은 뒤 로컬 날짜 생성자로 다시 ms 를
          //   만들어 비교했다. 그 생성자는 **런타임 로컬** 이어서, 업무 날짜의
          //   진실이 서버 프로세스 시간대에 달려 있었다. CF 가 UTC 로 돌 때는
          //   답이 맞았지만 그것은 우연이다.
          //
          //   `srvKstDateNum` 은 instant → KST `YYYYMMDD` 정수다. 비교는
          //   정수 하나로 끝나고 양끝 포함(inclusive) 의미도 그대로다.
          const targetNum = srvKstDateNum(targetTs.toDate());
          const startNum = srvKstDateNum(effectiveStart.toDate());
          if (targetNum < startNum) {
            throw new HttpsError("failed-precondition", "targetDate가 계약 시작일 이전입니다.");
          }
          if (effectiveEnd != null) {
            const endNum = srvKstDateNum(effectiveEnd.toDate());
            if (targetNum > endNum) {
              throw new HttpsError("failed-precondition", "targetDate가 계약 종료일 이후입니다.");
            }
          }
        }

        // [LEAVE-GUARD] LEAVE/NO_WORK 승인 시 이미 출근한 날짜 서버 재검증 (read-before-write 원칙 준수)
        const requestTypeEarly = scrData.requestType as string;
        if (requestTypeEarly === "LEAVE" || requestTypeEarly === "NO_WORK") {
          const targetDateTs = scrData.targetDate as admin.firestore.Timestamp;
          // [R7-CROSSCUT-TIME.1B] 날짜 키를 여기서 다시 조립하지 않는다.
          //   attendance writer 와 **같은 canonical owner** 를 쓴다
          //   (`srvKstDateKey` → `srvKstDateNum`: KST 성분, instant 기반).
          //   예전에는 오프셋 덧셈·성분 추출·자리수 채우기를 이 자리에서 직접
          //   했다 — 식이 맞긴 했지만 writer 와 따로 사는 사본이었다.
          const leaveDateStr = srvKstDateKey(targetDateTs.toDate());
          const attRef = db.collection("attendance").doc(`${scrData.applicationId as string}_${leaveDateStr}`);
          const attSnap = await tx.get(attRef);
          if (attSnap.exists && attSnap.data()?.checkIn != null) {
            throw new HttpsError("failed-precondition", "이미 출근한 날짜는 휴무/미출근 처리를 할 수 없습니다.");
          }
        }
      }

      // 요청 상태 업데이트 (write 시작)
      const updateData: Record<string, unknown> = {
        status: action,
        // [H3-FIX] respondedByUid CF가 직접 기록 — 클라이언트 UID 위조 차단
        respondedByUid: callerUid,
        respondedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      if (action === "REJECTED" && rejectReason) {
        updateData.rejectReason = rejectReason;
      }
      tx.update(requestRef, updateData);

      // APPROVED 시 application 배열 원자적 업데이트
      // requestType별 처리 (Dart approveScheduleChangeRequest 로직 재구현):
      //   LEAVE/NO_WORK  → leaveDates 추가 (미출근 명단 등록)
      //   EXTRA_WORK     → extraWorkDates 추가 (비근무일 출근 허용)
      //   CANCEL_LEAVE   → leaveDates 제거 (출근 차단 해제, 미제거 시 근무자 출근 불가 상태 고착)
      //   CANCEL_EXTRA   → extraWorkDates 제거 (비근무일 명단 제거)
      if (action === "APPROVED" && appSnap && appRef) {
        const appData = appSnap.data()!;
        // [R7-CROSSCUT-TIME.1C] 배열의 "같은 날" 판정도 KST 날짜 수 하나로 한다.
        //
        //   예전에는 `getFullYear/getMonth/getDate` 로 런타임 로컬 성분을
        //   비교했다. 같은 순간이라도 서버 시간대가 바뀌면 다른 날이 된다.
        //   게다가 저장 관례가 섞여 있어(UTC 자정 / KST 자정) 로컬 성분
        //   비교는 두 관례를 같은 날로 읽지 못한다.
        //
        //   같은 자(尺)를 쓰는 것이 중요하다 — `targetDate` 와 배열 원소가
        //   모두 `srvKstDateNum` 을 지난다.
        const targetDayNum =
          srvKstDateNum((scrData.targetDate as admin.firestore.Timestamp).toDate());

        const sameDay = (ts: admin.firestore.Timestamp): boolean =>
          srvKstDateNum(ts.toDate()) === targetDayNum;

        const parseDates = (field: string): admin.firestore.Timestamp[] => {
          const arr = appData[field];
          return Array.isArray(arr) ? (arr as admin.firestore.Timestamp[]) : [];
        };

        const requestType = scrData.requestType as string;

        if (requestType === "LEAVE" || requestType === "NO_WORK") {
          // [P1-GUARD] leaveDates 추가 + extraWorkDates에서 같은 날짜 제거
          // 동일 날짜가 leaveDates ∩ extraWorkDates에 동시 존재하면 consumer(isWorkingOnDate,
          // _workDaysInMonth, attendance_firestore 등)의 우선순위 불일치로 근태·급여 판정이
          // 달라지는 P1 dual-state를 approve 시점에 차단한다.
          // [FUTURE_REVIEW_REQUIRED_IF_APPROVED_ADMIN_CANCEL_ACTIVATED]
          // 현재 Flutter UI에 ADMIN-created APPROVED request cancel 경로가 없으므로
          // 이 cleanup 이후 cancel = extraWorkDates 제거 → base schedule로 돌아가는 contract는
          // 사용자에게 노출되지 않는다. 향후 해당 UI가 활성화되면 rollback policy 재검토 필요.
          const leaveDates = parseDates("leaveDates");
          if (!leaveDates.some(sameDay)) leaveDates.push(scrData.targetDate as admin.firestore.Timestamp);
          const extraWorkDates = parseDates("extraWorkDates").filter((ts) => !sameDay(ts));
          tx.update(appRef, {leaveDates, extraWorkDates});
        } else if (requestType === "EXTRA_WORK") {
          // [P1-GUARD] extraWorkDates 추가 + leaveDates에서 같은 날짜 제거 (위와 대칭)
          const extraWorkDates = parseDates("extraWorkDates");
          if (!extraWorkDates.some(sameDay)) extraWorkDates.push(scrData.targetDate as admin.firestore.Timestamp);
          const leaveDates = parseDates("leaveDates").filter((ts) => !sameDay(ts));
          tx.update(appRef, {leaveDates, extraWorkDates});
        } else if (requestType === "CANCEL_LEAVE") {
          const leaveDates = parseDates("leaveDates").filter((ts) => !sameDay(ts));
          tx.update(appRef, {leaveDates});
        } else if (requestType === "CANCEL_EXTRA") {
          const extraWorkDates = parseDates("extraWorkDates").filter((ts) => !sameDay(ts));
          tx.update(appRef, {extraWorkDates});
        }
      }
      // [L56 r5] 신청자에게 승인/거절 알림 — 처리와 같은 거래의 작업(예전: 커밋 뒤 .catch 로 삼킴).
      {
        const applicantUid = scrData.applicantUid as string;
        const businessId = scrData.businessId as string;
        const {title: notifTitle, body: notifBody} = srvScheduleDecisionNotice(scrData, action, rejectReason);
        {
          const scaJobRef = db.collection(NOTIF_JOB_COL).doc();
          tx.create(scaJobRef, srvNotificationJobDoc("direct", {
            sourceKind: "scheduleChangeDecided",
            sourceId: requestId,
            recipientUid: applicantUid,
            notificationId: `scheduleChangeDecided_${requestId}_${scaJobRef.id}`,
            payload: {
            userId: applicantUid,
            type: action === "APPROVED" ? "scheduleChangeApproved" : "scheduleChangeRejected",
            title: notifTitle,
            body: notifBody,
            data: {requestId, businessId, action: "scheduleChangeDetail"},
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
          }));
        }
      }
    });

    // 5. 알림 전송 — [L56 r5] 신청자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true};
  }
);

// ─────────────────────────────────────────────────────────
// callableCreateScheduleChangeRequest — 스케줄 변경 요청 생성 (서버 원자화, P2 idempotency)
//
// 이전 이유:
//   - 클라이언트 collection.add()는 PENDING 중복 방어 불가 (TOCTOU)
//   - 관리자가 동일 날짜에 동일 requestType을 빠르게 두 번 탭하면 2개의 PENDING 문서 생성 가능
//   - CF Firestore 트랜잭션 내 tx.get(query)로 PENDING uniqueness 보장
//
// 호출자: BUSINESS_ADMIN 또는 SubAdmin(canManageWorkers) — 관리자만 생성 가능
// requestType 제한: EXTRA_WORK 또는 NO_WORK만 허용 (LEAVE는 클라이언트 전용, CANCEL_* 는 별도 CF)
// 반환값: { success: true, created: boolean, requestId: string }
//   - created=true  : 신규 문서 생성됨
//   - created=false : 동일 날짜·requestType의 PENDING이 이미 존재 (기존 requestId 반환)
// ─────────────────────────────────────────────────────────
export const callableCreateScheduleChangeRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      applicationId,
      businessId,
      targetDateMs,
      requestType,
      reason,
      wageAmount,
      applicantName,
    } = request.data as {
      applicationId: string;
      businessId: string;
      targetDateMs: number;
      requestType: string;
      reason?: string;
      wageAmount?: number;
      applicantName?: string;
    };

    // ── 입력값 기본 검증 ──────────────────────────────────
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId 필수");
    }
    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId 필수");
    }
    if (typeof targetDateMs !== "number" || !isFinite(targetDateMs)) {
      throw new HttpsError("invalid-argument", "targetDateMs는 유효한 숫자여야 합니다.");
    }
    if (requestType !== "EXTRA_WORK" && requestType !== "NO_WORK") {
      throw new HttpsError("invalid-argument", "requestType은 EXTRA_WORK 또는 NO_WORK만 허용됩니다.");
    }
    if (reason && reason.length > 500) {
      throw new HttpsError("invalid-argument", "reason은 최대 500자까지 입력 가능합니다.");
    }

    // ── 1. 관리자 권한 — 승인과 같은 판정(하위 관리자는 canManageWorkers) ──────────────
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});

    // ── 3. Application 소유권 검증 (Admin SDK가 Rules를 우회하므로 명시적 재구현) ──
    const appRef = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;
    if (appData.businessId !== businessId) {
      throw new HttpsError("permission-denied", "지원서가 해당 사업장에 속하지 않습니다.");
    }
    const applicantUid = appData.uid as string;
    if (!applicantUid) throw new HttpsError("internal", "지원서에 applicantUid가 없습니다.");

    // ── 4. 대상 날짜 계산 ─────────────────────────────────
    //   저장값은 클라이언트가 보낸 instant 그대로다(관례를 바꾸지 않는다).
    const targetDate = new Date(targetDateMs);

    // [R7-CROSSCUT-TIME.1C] 중복 판정도 **KST 업무일** 로 한다.
    //
    //   예전에는 UTC 성분을 비교했다. 런타임 시간대에 끌려가지는 않지만
    //   **저장 관례에 끌려간다** — 같은 KST 날을 UTC 자정으로 보낸 요청과
    //   KST 자정으로 보낸 요청이 다른 날로 읽혀 PENDING 이 둘 생긴다.
    //   승인·취소가 쓰는 자(尺)와 같은 것으로 맞춘다.
    const targetDayNum = srvKstDateNum(targetDate);

    const sameKstDay = (ts: admin.firestore.Timestamp): boolean =>
      srvKstDateNum(ts.toDate()) === targetDayNum;

    // ── 5. 트랜잭션: PENDING 중복 체크 → 신규 생성 ────────
    // [트랜잭션 규칙] 모든 read를 write 이전에 수행
    let resultRequestId: string;
    let created: boolean;

    const pendingQuery = db
      .collection("schedule_change_requests")
      .where("applicationId", "==", applicationId)
      .where("requestType", "==", requestType)
      .where("status", "==", "PENDING");

    await db.runTransaction(async (tx) => {
      const pendingSnap = await tx.get(pendingQuery);

      // 동일 날짜의 PENDING이 이미 있으면 idempotent return
      const existingDoc = pendingSnap.docs.find((doc) => {
        const td = doc.data().targetDate as admin.firestore.Timestamp | undefined;
        return td !== undefined && sameKstDay(td);
      });

      if (existingDoc) {
        resultRequestId = existingDoc.id;
        created = false;
        return; // write 없이 트랜잭션 종료 (idempotent)
      }

      // 신규 문서 생성 (auto-ID 보존 — deterministic ID 사용 금지)
      const newRef = db.collection("schedule_change_requests").doc();
      tx.set(newRef, {
        applicationId,
        businessId,
        applicantUid,
        applicantName: applicantName ?? null,
        targetDate: admin.firestore.Timestamp.fromDate(targetDate),
        requestType,
        requestedBy: "ADMIN",       // 서버 강제 — 클라이언트 위조 차단
        requestedByUid: callerUid,  // 서버 강제 — callerUid 직접 기록
        requestedAt: admin.firestore.FieldValue.serverTimestamp(),
        reason: reason ?? null,
        status: "PENDING",
        wageAmount: wageAmount ?? null,
      });

      resultRequestId = newRef.id;
      created = true;
      // [L56 r5] 근로자에게 스케줄 변경 요청 알림 — 요청 생성과 같은 거래의 작업(예전: 커밋 뒤 .catch 로 삼킴).
      {
        const targetDateKST = kstWall(targetDate.getTime());
        const dateStr = `${targetDateKST.month}월 ${targetDateKST.day}일`;
        const typeLabel = requestType === "EXTRA_WORK" ? "추가 근무" : "휴무";
        const notifBody = reason
          ? `${dateStr} ${typeLabel} 요청이 도착했습니다. 사유: ${reason}`
          : `${dateStr} ${typeLabel} 요청이 도착했습니다.`;
        {
          const scrJobRef = db.collection(NOTIF_JOB_COL).doc();
          tx.create(scrJobRef, srvNotificationJobDoc("direct", {
            sourceKind: "scheduleChangeRequest",
            sourceId: newRef.id,
            recipientUid: applicantUid,
            notificationId: `scheduleChangeRequest_${newRef.id}_${scrJobRef.id}`,
            payload: {
            userId: applicantUid,
            type: "scheduleChangeRequest",
            // [12-06 감사6 N-02] 받는 사람 = 근로자 — 앱이 관리자 전용 type 으로 접어도 '내 알림'으로 분류되게.
            category: "personal",
            title: "스케줄 변경 요청",
            body: notifBody,
            data: {requestId: newRef.id, businessId, action: "scheduleChangeDetail"},
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
          }));
        }
      }
    });

    // [L56 r5] 근로자 알림은 위 거래의 작업이 만든다(새로 만든 요청만) — 커밋 뒤 알림 쓰기 0.
    return {success: true, created: created!, requestId: resultRequestId!};
  }
);

// ─────────────────────────────────────────────────────────
// callableCancelScheduleChangeRequest — 스케줄 변경 요청 취소 (서버 원자화)
//
// 이전 이유:
//   - applications 문서의 leaveDates/extraWorkDates 업데이트가 rules에서 명시적으로
//     보호되지 않아 관리자가 임의 배열로 덮어쓸 수 있음 (MEDIUM 위험)
//   - CF Admin SDK로 이전 후 rules에서 이 필드를 denylist에 추가 가능
//
// 호출자: 근로자(본인 PENDING 취소) 또는 관리자(APPROVED 승인 취소)
// 반환값: { success: true }
// ─────────────────────────────────────────────────────────
export const callableCancelScheduleChangeRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {requestId} = request.data as {requestId?: string};
    if (!requestId || typeof requestId !== "string" || requestId.trim() === "") {
      throw new HttpsError("invalid-argument", "requestId가 필요합니다.");
    }

    // 1. 요청 문서 사전 읽기
    const requestRef = db.collection("schedule_change_requests").doc(requestId);
    const requestSnap = await requestRef.get();
    if (!requestSnap.exists) throw new HttpsError("not-found", "요청을 찾을 수 없습니다.");
    const scrData = requestSnap.data()!;
    const scrStatus = scrData.status as string;
    const requestedByUid = scrData.requestedByUid as string | undefined;
    const businessId = scrData.businessId as string | undefined;

    // 2. 권한 검증
    //    - 근로자 본인: requestedByUid == callerUid && status == PENDING만 허용
    //    - 관리자: assertBizAdmin 통과 && (PENDING 또는 APPROVED) 허용
    const isRequester = callerUid === requestedByUid;
    let isAdmin = false;
    if (businessId) {
      try {
        await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
        // [PERM-WORKERS-02] 서브어드민 canManageWorkers 세부 권한 검증
        isAdmin = true;
      } catch (e) {
        if (e instanceof HttpsError) {
          // permission-denied / not-found → 관리자 아님, isRequester 경로로 진행
        } else {
          throw e; // Firestore 타임아웃·네트워크 오류는 재throw
        }
      }
    }

    if (!isRequester && !isAdmin) {
      throw new HttpsError("permission-denied", "취소 권한이 없습니다.");
    }
    if (isRequester && !isAdmin) {
      // 본인은 PENDING만 취소 가능
      if (scrStatus !== "PENDING") {
        throw new HttpsError("failed-precondition", "이미 처리된 요청은 취소할 수 없습니다.");
      }
    } else {
      // 관리자는 PENDING 또는 APPROVED만 취소 가능
      if (scrStatus !== "PENDING" && scrStatus !== "APPROVED") {
        throw new HttpsError("failed-precondition", `취소 불가 상태입니다: ${scrStatus}`);
      }
    }

    const requestType = scrData.requestType as string | undefined;
    const applicationId = scrData.applicationId as string | undefined;
    const targetDateTs = scrData.targetDate as admin.firestore.Timestamp | undefined;
    const targetDate = targetDateTs?.toDate();

    // 3. 트랜잭션: 최종 상태 재확인 + applications 역산 + SCR 상태 업데이트
    await db.runTransaction(async (tx) => {
      const freshSnap = await tx.get(requestRef);
      if (!freshSnap.exists) throw new HttpsError("not-found", "요청을 찾을 수 없습니다.");
      const freshStatus = freshSnap.data()!.status as string;

      if (freshStatus !== "PENDING" && freshStatus !== "APPROVED") {
        throw new HttpsError("failed-precondition", `이미 처리된 요청입니다 (${freshStatus}).`);
      }
      if (isRequester && !isAdmin && freshStatus !== "PENDING") {
        throw new HttpsError("failed-precondition", "이미 처리된 요청은 취소할 수 없습니다.");
      }

      // APPROVED 상태 취소: applications 문서에서 날짜 역산
      if (freshStatus === "APPROVED" && applicationId && targetDate) {
        const appRef = db.collection("applications").doc(applicationId);
        const appSnap = await tx.get(appRef);

        if (appSnap.exists) {
          const appData = appSnap.data()!;
          // [R7-CROSSCUT-TIME.1C] 승인 경로와 **같은 자(尺)** 를 쓴다.
          //
          //   예전에는 로컬 달력 성분으로 Date 객체를 다시 만들어 그 ms 를
          //   비교 authority 로 썼다.
          //   그 생성자는 런타임 로컬이고, 저장 관례가 섞인 배열(UTC 자정 /
          //   KST 자정)에서는 같은 날을 다른 날로 읽는다. 제거가 조용히
          //   실패해도 `tx.update` 는 성공하므로 오류조차 남지 않는다.
          const toDayNum = (ts: admin.firestore.Timestamp) =>
            srvKstDateNum(ts.toDate());
          const targetDayNum = srvKstDateNum(targetDate);

          if (requestType === "LEAVE" || requestType === "NO_WORK") {
            // LEAVE/NO_WORK 승인 취소 → leaveDates에서 해당 날짜 제거
            const rawLeave = (appData["leaveDates"] as admin.firestore.Timestamp[] | undefined) ?? [];
            const filtered = rawLeave.filter((ts) => toDayNum(ts) !== targetDayNum);
            tx.update(appRef, {leaveDates: filtered});
          } else if (requestType === "EXTRA_WORK") {
            // EXTRA_WORK 승인 취소 → extraWorkDates에서 해당 날짜 제거
            const rawExtra = (appData["extraWorkDates"] as admin.firestore.Timestamp[] | undefined) ?? [];
            const filtered = rawExtra.filter((ts) => toDayNum(ts) !== targetDayNum);
            tx.update(appRef, {extraWorkDates: filtered});
          } else if (requestType === "CANCEL_LEAVE") {
            // CANCEL_LEAVE 승인 취소 → leaveDates에 날짜 복원
            const rawLeave = (appData["leaveDates"] as admin.firestore.Timestamp[] | undefined) ?? [];
            const alreadyExists = rawLeave.some((ts) => toDayNum(ts) === targetDayNum);
            if (!alreadyExists) {
              rawLeave.push(admin.firestore.Timestamp.fromDate(targetDate));
            }
            tx.update(appRef, {leaveDates: rawLeave});
          } else if (requestType === "CANCEL_EXTRA") {
            // CANCEL_EXTRA 승인 취소 → extraWorkDates에 날짜 복원
            const rawExtra = (appData["extraWorkDates"] as admin.firestore.Timestamp[] | undefined) ?? [];
            const alreadyExists = rawExtra.some((ts) => toDayNum(ts) === targetDayNum);
            if (!alreadyExists) {
              rawExtra.push(admin.firestore.Timestamp.fromDate(targetDate));
            }
            tx.update(appRef, {extraWorkDates: rawExtra});
          }
        }
      }

      // SCR 상태 업데이트
      tx.update(requestRef, {
        status: "CANCELED",
        // [H3-FIX] respondedByUid CF가 직접 기록 — 클라이언트 UID 위조 차단
        respondedByUid: callerUid,
        respondedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });

    console.log(`✅ [cancelScheduleChangeRequest] 취소 완료: ${requestId}`);
    return {success: true};
  }
);

// ─── callableGetMyScheduleChanges ────────────────────────────────────────────
// USER 본인 스케줄 변경 요청 목록 — applicantUid 서버 검증 강제
export const callableGetMyScheduleChanges = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const snap = await db.collection("schedule_change_requests")
      .where("applicantUid", "==", uid)
      .limit(200)
      .get();
    return {
      items: snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
    };
  }
);
