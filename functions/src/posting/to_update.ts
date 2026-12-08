// posting/to_update.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · posting/to_write.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {
  authorizeBusiness,
  authorizeBusinessInTx,
  isSuperAdmin as isSuperAdminData,
  requireAuth,
} from "../common/guard";
import {srvAssertBizOpenInTx} from "../common/business";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {srvAssertPayScheduleValid} from "../common/payroll";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {
  ARCHIVE_REOPEN_MESSAGE,
  assertNoPostingRelations,
  assertWorkTypesInBusiness,
  getEffectiveActivePostingCountTx,
  postingRelationBlockMessage,
  resolvePostingCapacityContextTx,
  srvAssertUniqueWorkDetailIds,
  srvAssertWorkDetailTimesStrict,
  srvAssertValidRequiredCount,
  srvBindWorkTypeIds,
  srvNormalizeTimestampField,
  srvNormalizeWorkDetailTimestamps,
  srvPostingCleanupAll,
  srvRethrowPartialDenied,
  srvWorkTypeCatalog,
  syncGroupMasterStatus,
} from "./shared";
import {kstWall} from "../common/kst";
import {srvCountsTowardPostingQuota, srvPreviewTOUpdate, assertBusinessPostingReady} from "./to_write";

// ── callableUpdateTO ─────────────────────────────────────
// TO 내용 수정 — assertBizAdmin 검증 + 위험 필드 서버 차단 + 감사 로그(updatedBy/updatedAt) 강제
// 이전 이유:
//   - 클라이언트 직접 write 시 businessId/totalConfirmed/totalPending 임의 조작 가능
//   - reopenedBy/reopenedAt을 클라이언트 UID로 위조하는 감사 추적 우회
//   - updatedBy 감사 로그 없음
// Input:  { toId: string, updates: object }
//   - null 값: FieldValue.delete()로 변환 (필드 삭제)
//   - publishAt: ms epoch 정수 → Firestore Timestamp로 변환
//   - statusUpdatedAt, reopenedAt, updatedAt: 서버 강제 (클라이언트 전달값 무시)
//   - reopenedBy, updatedBy: 서버에서 callerUid로 강제
// Output: { success: true }
export const callableUpdateTO = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {toId, updates, expectedEditRevision} = request.data as {
      toId?: string;
      updates?: Record<string, unknown>;
      expectedEditRevision?: number;
    };

    if (!toId || typeof toId !== "string" || toId.trim() === "") {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }
    if (!updates || typeof updates !== "object" || Array.isArray(updates)) {
      throw new HttpsError("invalid-argument", "updates 객체가 필요합니다.");
    }
    // [STALE-EDIT] fail-closed: expectedEditRevision 누락 시 즉시 거부
    if (typeof expectedEditRevision !== "number") {
      throw new HttpsError("invalid-argument", "expectedEditRevision이 필요합니다.");
    }

    const toRef = db.collection("tos").doc(toId);
    const toSnap = await toRef.get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;
    const businessId = toData.businessId as string | undefined;
    if (!businessId) throw new HttpsError("invalid-argument", "공고에 businessId가 없습니다.");
    // [L57 r5] 이 요청의 업무유형 목록 — 이름 검증과 id 결합이 같이 쓴다(지연 1회 · 읽기는 처음 쓰는 곳에서).
    const updWtCatalog = srvWorkTypeCatalog(businessId);

    // callerData 재사용으로 users 중복 read 제거
    // [TO-01 · J01] 대상 사업장 관계 + canManageTo(역할 이름으로 건너뛰지 않는다).
    const { callerData: authCallerData, bizData: authBizDataUpdate } =
      await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    // [INVITE-CLOSURE-WRITER] `status: CLOSED` 는 **서버가 판정·기록**한다.
    //
    //   관리자 앱은 기기 시계로 "모든 날짜가 끝났다"고 보면 이 callable 에
    //   `{status: CLOSED}` 만 보냈고, 서버는 그대로 저장했다 — 사유·시각 없는
    //   CLOSED 가 생겼다(DEV 3건과 같은 모양). 초대 수명 판정은 사유 없는
    //   CLOSED 를 fail-closed 로 막으므로, 앱이 스케줄러보다 먼저 닫으면 유효한
    //   초대가 영구히 수락 불가가 됐다.
    //   이제 이 요청은 "마감 상태를 서버 기준으로 맞춰 달라"는 뜻이다.
    //   수동 마감은 callableCloseTOManually 가 맡는다(여기서 만들지 않는다).
    if (updates["status"] === "CLOSED") {
      if (Object.keys(updates).length !== 1) {
        throw new HttpsError("invalid-argument",
          "공고 마감은 다른 수정과 함께 보낼 수 없습니다.");
      }
      return await srvServerEvaluatedAutoClose(toRef);
    }
    // [H-M7 · 판정302 §3 C05] 업무 재오픈 뒤 '자동 마감된 공고를 다시 열어 달라'({status: ACTIVE} 단독)도 서버가 판정한다.
    //   예전에는 이 요청이 일반 편집 경로를 타서 closedReason·closedAt 이 남은 ACTIVE 가 생겼고,
    //   그보다 앞서 앱이 expectedEditRevision 을 빼먹어 100% 거부되고 있었다(화면엔 성공 토스트).
    //   수동 재오픈({isManualClosed:false, status:ACTIVE})과 편집 화면 재개(여러 키)는 이 분기에 오지 않는다.
    if (updates["status"] === "ACTIVE" && Object.keys(updates).length === 1) {
      return await srvServerEvaluatedAutoReopen(toRef, callerUid);
    }

    // 위험 필드 차단 — 클라이언트 전달값 무시
    const BLOCKED_FIELDS = [
      "businessId", "creatorUID",
      "totalConfirmed", "totalPending",
      "closedAt", "closedBy",         // closeTOManually CF 전용
      "closedReason",                 // [INVITE-CLOSURE-WRITER] 서버 writer 전용
      "isManualClosed",               // 아래에서 false만 허용 처리
      "createdAt",                    // TO 생성일 위변조 차단
      "updatedAt", "updatedBy",       // 서버 강제
      "reopenedAt", "reopenedBy",     // 서버 강제
      "statusUpdatedAt",              // 서버 강제
      "postingExpiryDate",            // CF 계산 전용 — 직접 주입 차단
    ];

    // [AUD-1 A3] 거부 목록 → **허용 목록**. 예전에는 위 목록에 없는 키를 그대로 update 했다 — postingCapacityScopeKey:null
    //   (활성 공고 한도 집계 이탈) · 'workTypeConfirmedCounts.wd1':-50(점 키 = 필드 경로 → 서버 카운터 위조) · businessName ·
    //   type · isDeleted 가 통과했다. 이제 관리자가 고칠 수 있는 공고 필드만 받는다. 점(.)·슬래시(/) 키와 서버 소유 필드(위 목록
    //   포함)는 무시하지 않고 거절한다(invalid-argument {code: TO_FIELD_NOT_ALLOWED, field}). 앱 수정 경로가 보내는 키는 모두 허용 목록 안이다.
    const ALLOWED_UPDATE_FIELDS = new Set([
      "title", "description", "workDetails", "totalRequired", "hoursBeforeStart",
      "publishMode", "publishAt", "isPublished", "publishDaysBefore", "publishTime", "postingDurationDays",
      "isManualClosed", "status", "applicationDeadline", "rangeStart", "rangeEnd",
      "workStartAvailableFrom", "workStartAvailableUntil", "groupTitle", "manageWorkDetails",
      // 계약형 공고 — 확정자 있으면 아래 LOCKED_FIELDS 가 막는다
      "workDetailId", "startDate", "endDate", "workDays", "workTypeIds",
    ]);
    for (const key of Object.keys(updates)) {
      if (key.includes(".") || key.includes("/") || !ALLOWED_UPDATE_FIELDS.has(key)) {
        throw new HttpsError("invalid-argument", `수정할 수 없는 항목입니다: ${key.slice(0, 60)}`,
          {code: "TO_FIELD_NOT_ALLOWED", field: key.slice(0, 60)});
      }
    }
    // [AUD-1 A4] 공고 수정의 업무 정원도 같은 helper(정수 1–999)
    if (Array.isArray((updates as Record<string, unknown>).workDetails)) {
      for (const wd of (updates as Record<string, unknown>).workDetails as Record<string, unknown>[]) {
        if (wd && typeof wd === "object" && "requiredCount" in wd) {
          srvAssertValidRequiredCount(wd.requiredCount, String(wd.workType ?? ""));
        }
      }
    }

    // status 화이트리스트
    // [SEC-FIX] EXPIRED는 스케줄러 전용 — 관리자 직접 설정 차단 (closedAt 등 연계 필드 누락 방지)
    const VALID_STATUSES = ["ACTIVE", "FULL", "CLOSED", "DRAFT", "SCHEDULED"];
    if ("status" in updates && !VALID_STATUSES.includes(updates.status as string)) {
      throw new HttpsError("invalid-argument", `status는 ${VALID_STATUSES.join("/")} 중 하나여야 합니다.`);
    }

    // isPublished: true 직접 전환 차단 — callablePublishTO 전용
    if (updates.isPublished === true && toData.isPublished !== true) {
      throw new HttpsError("permission-denied", "공고 공개는 callablePublishTO를 사용하세요.");
    }

    // workDetails 수정: totalConfirmed > 0 차단 (슈퍼어드민 예외) — assertBizAdmin 반환값 재사용
    const isSuperAdmin = isSuperAdminData(authCallerData);
    const totalConfirmed = (toData.totalConfirmed as number | undefined) ?? 0;
    // [POSTING-V2-03H.1] 이 판정의 canonical 위치는 아래 txEdit 안으로 옮겼다.
    //   여기서 쓰는 toData는 트랜잭션 밖 스냅샷이라, 확인한 직후 확정이 일어나도
    //   commit이 그대로 성공했다. 트랜잭션이 이미 읽는 freshData.totalConfirmed로
    //   다시 판단한다 — 추가 read는 없다.
    //   (toData.totalConfirmed는 아래 totalRequired 사전 검증에서 계속 쓴다.
    //    그쪽 canonical 판정도 이미 txEdit 안에 있다.)
    const mutatesWorkDetails = "workDetails" in updates;
    // [R6.2] 수정 경로 — 값이 있으면 반드시 유효해야 한다.
    //   레거시 문서에 없는 값을 새로 요구하지는 않는다(require=false).
    if (mutatesWorkDetails && Array.isArray(updates.workDetails)) {
      srvAssertPayScheduleValid(updates.workDetails as unknown[], {require: false});
      srvAssertWorkDetailTimesStrict(updates.workDetails); // [J08] 수정 입력 엄격 HH:MM
    }

    // [POSTING-V2-03H.1] identity guard가 볼 대상. 순수 비교 결과이므로
    //   트랜잭션 밖에서 계산해도 된다 — application 관계를 읽지 않는다.
    //   실제 지원자 조회는 txEdit 안에서 한다.
    //   [POSTING-V2-03J.3] 업무명만 들고 가면 같은 이름의 다른 시간대까지
    //   함께 잠긴다. **변경 전** compositeId를 함께 싣는다.
    const identityTargets: Array<
      {workType: string; compositeId: string}> = [];

    // [POSTING-V2-03J.1] 확정자가 있어도 무엇을 허용할지 가르는 분류.
    //
    // 이전에는 workDetails 키가 실렸다는 것만으로 전부 막았다. 그런데 기존
    // 근무자의 약속은 03I 스냅샷이 이미 지키고 있으므로, 그 잠금은 약속 보호가
    // 아니라 운영 차단이었다 — 확정자 한 명 때문에 앞으로 모집할 임금도 못 바꿨다.
    //
    // 여기서는 관계를 읽지 않는다. 클라이언트가 보낸 값과 기존 값을 비교해
    // "무엇이 바뀌었는가"만 분류하고, 실제 판정은 txEdit 안에서 한다.
    //
    // 약속 조건 — 기존 지원서는 스냅샷으로 보호되므로 앞으로의 모집 조건은 바꿀 수 있다.
    const COMPENSATION_FIELDS = [
      "wage", "wageType", "baseHourlyWage", "breakMinutes",
      "nightAllowanceApplied", "nightIncluded", "taxDeductionType",
    ];
    // 그중 03I.3 이전 지원서가 갖지 못한 것들 — 활성 레거시가 있으면 못 바꾼다.
    const LEGACY_UNKNOWN_FIELDS = [
      "baseHourlyWage", "breakMinutes",
      "nightAllowanceApplied", "nightIncluded", "taxDeductionType",
    ];
    // 순서는 업무를 더하거나 빼면 따라 움직이는 파생값이라 의도적 수정으로 보지 않는다.
    const NON_POLICY_FIELDS = ["order", "wdId"];

    /** 레거시 지원서가 모르는 조건이 바뀐 업무.
     *  [POSTING-V2-03J.4] compositeId까지 들고 가야 같은 업무명의 다른
     *  시간대에 걸린 레거시가 관계 없는 업무를 잠그지 않는다. */
    const legacyLockTargets: Array<
      {workType: string; compositeId: string}> = [];
    /** 필요인원을 줄인 업무. compositeId까지 들고 있어야 같은 workType의
     *  다른 시간대와 섞이지 않는다(03J.2). */
    const capacityReductions: Array<
      {workType: string; compositeId: string; next: number}> = [];
    /** 아직 정책을 검증하지 않은 필드가 바뀌었다 — 확정자가 있으면 막는다. */
    let touchesUnverifiedFields = false;

    // ── [R7-P1R.2] composite identity 고유성 — **역할과 무관하다** ──────────
    //
    //   이 검증은 아래 `!isSuperAdmin` 블록 안에 있었다. 그 블록의 다른
    //   검사들(identity guard, 정원 축소, 삭제 가드)은 **기존 지원자를
    //   보호하는 정책**이라 플랫폼 운영자가 넘어설 수 있게 둔 것이다.
    //
    //   그러나 composite 중복은 정책이 아니라 **키 계약**이다.
    //   CONTRACT의 canonical identity가
    //     toId × (workType_startTime_endTime)
    //   인 이상(wdId는 슬롯 경로에서만 발급된다), 같은 키를 가진 두 행은
    //   어떤 권한으로도 구분할 수 없다:
    //
    //     사무업무 06:00~08:00 시급 12,000 필요 2
    //     사무업무 06:00~08:00 시급 15,000 필요 1
    //
    //   지원·초대·확정·정원·계약 snapshot이 모두 이 키로 연결되므로,
    //   저장을 허용하면 사람과 돈이 잘못 묶인다. 권한이 높다고 해서
    //   두 행이 구별되지는 않는다.
    //
    //   그래서 역할 게이트 **밖**으로 꺼내고, 생성 경로와 같은 helper를
    //   쓴다(그동안 같은 규칙이 두 벌로 복사돼 있었다).
    if (mutatesWorkDetails && Array.isArray(updates.workDetails)) {
      srvAssertUniqueWorkDetailIds(updates.workDetails as unknown[]);
    }

    // [4H.0C-WORKDETAIL-VALIDATION] workDetails 변경 시 identity·delete 통합 검증
    if (!isSuperAdmin && mutatesWorkDetails) {
      const oldWDs = (toData.workDetails as unknown[] | undefined) ?? [];
      const newWDs = (updates.workDetails as unknown[]) ?? [];
      // 아래 identity guard가 "이 업무가 아직 남아 있는가"를 볼 때 쓰는 집합.
      //   고유성 자체는 위에서 이미 강제됐다(역할 무관).
      const newIdSet = new Set(
        (newWDs as Record<string, unknown>[]).map(
          (d) => `${d["workType"]}_${d["startTime"]}_${d["endTime"]}`
        )
      );

      // ── (A-2) 신규/변경 workType scope 검증 ──
      // 기존 unchanged compositeId의 workType은 면제 (나중에 inactive됐어도 regression 방지)
      // 신규 compositeId는 현재 business active workType이어야 함
      {
        const oldCompositeIds = new Set(
          (oldWDs as Record<string, unknown>[]).map(
            (wd) => `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`
          )
        );
        const newWorkTypeNames = (newWDs as Record<string, unknown>[])
          .filter((wd) => !oldCompositeIds.has(`${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`))
          .map((wd) => wd["workType"] as string)
          .filter((n): n is string => typeof n === "string" && n.length > 0);
        if (newWorkTypeNames.length > 0) {
          await assertWorkTypesInBusiness(businessId, newWorkTypeNames, updWtCatalog);
        }
      }

      // ── (B) identity 변경·삭제 시 활성 지원자 보호 ──
      // PENDING·INVITED·CONTRACT_PENDING 중 하나라도 참조 중이면 block
      // (totalConfirmed > 0 guard는 위에서 CONFIRMED+CONTRACT_PENDING를 막지만
      //  totalConfirmed=0인 경우에도 PENDING/INVITED를 여기서 추가 보호)
      // [POSTING-V2-03H.1] 조회는 여기서 하지 않는다.
      //   이전에는 이 자리에서 applications를 읽고 바로 판정했는데, 그 읽기는
      //   트랜잭션 밖이었고 재시도해도 다시 실행되지 않았다. 그래서
      //   "조회 → (지원 발생) → commit" 순서가 그대로 성립했다.
      //   대상 업무명만 모아 두고, 실제 판정은 txEdit 안에서 한다.
      for (const oldWd of oldWDs as Record<string, unknown>[]) {
        const oldId = `${oldWd["workType"]}_${oldWd["startTime"]}_${oldWd["endTime"]}`;
        const stillExists = newIdSet.has(oldId);
        if (!stillExists) {
          // 삭제·시간 변경·업무명 변경이 모두 여기로 온다. 어느 쪽이든
          //   보호 대상은 **변경 전** identity다(03J.3 §7).
          identityTargets.push(
            {workType: oldWd["workType"] as string, compositeId: oldId});
        }
      }

      // [POSTING-V2-03J.1] 남아 있는 업무(= identity가 그대로인 것)를 필드별로 본다.
      for (const oldWd of oldWDs as Record<string, unknown>[]) {
        const oldId =
          `${oldWd["workType"]}_${oldWd["startTime"]}_${oldWd["endTime"]}`;
        const newWd = (newWDs as Record<string, unknown>[]).find(
          (d) =>
            `${d["workType"]}_${d["startTime"]}_${d["endTime"]}` === oldId);
        // 사라진 업무는 위 identity guard가 본다
        if (!newWd) continue;
        const workType = oldWd["workType"] as string;

        // wdId 교체 — 같은 업무·같은 시간인데 식별자만 갈아끼우는 것은
        //   기존 지원서와의 연결을 끊는다. identity 파괴로 취급한다.
        //   (새 업무가 새 wdId를 갖는 것은 정상 — 여기 오지 않는다)
        //   [POSTING-V2-03J.3] CONTRACT에서는 사실상 no-op이다. wdId는
        //   generateWdId()로만 생기고 그 호출은 전부 슬롯 경로에 있다 —
        //   callableCreateTO도 이 함수도 wdId를 만들지 않으므로 oldWdId가
        //   비어 있다. 해롭지 않고 슬롯 payload가 섞여 들어올 때의 방어가
        //   되므로 남겨 둔다(§15).
        const oldWdId = oldWd["wdId"];
        const newWdId = newWd["wdId"];
        if (typeof oldWdId === "string" && oldWdId.length > 0 &&
            newWdId !== oldWdId) {
          identityTargets.push({workType, compositeId: oldId});
        }

        if (LEGACY_UNKNOWN_FIELDS.some(
          (f) => (oldWd[f] ?? null) !== (newWd[f] ?? null))) {
          legacyLockTargets.push({workType, compositeId: oldId});
        }

        const oldCount = (oldWd["requiredCount"] as number | undefined) ?? 0;
        const nextCount = (newWd["requiredCount"] as number | undefined) ?? 0;
        if (nextCount < oldCount) {
          capacityReductions.push(
            {workType, compositeId: oldId, next: nextCount});
        }

        // 위 어느 분류에도 속하지 않는 필드가 바뀌었는가.
        //   metadata(설명·색상·지급일·마감시각 등)는 downstream 의미를 아직
        //   검증하지 않았으므로, blanket을 좁힌다는 이유만으로 열지 않는다.
        const keys = new Set([...Object.keys(oldWd), ...Object.keys(newWd)]);
        for (const k of keys) {
          if (COMPENSATION_FIELDS.includes(k)) continue;
          if (NON_POLICY_FIELDS.includes(k)) continue;
          if (k === "requiredCount") continue;
          if (k === "workType" || k === "startTime") continue;
          if (k === "endTime") continue;
          if ((oldWd[k] ?? null) !== (newWd[k] ?? null)) {
            touchesUnverifiedFields = true;
          }
        }
      }
    }

    // CLOSED/EXPIRED TO: 핵심 운영 필드 변경 차단 (슈퍼어드민 예외)
    const currentStatus = toData.status as string | undefined;
    if (!isSuperAdmin && (currentStatus === "CLOSED" || currentStatus === "EXPIRED")) {
      const LOCKED_FIELDS = ["workDetailId", "totalRequired", "startDate", "endDate", "workDays", "workTypeIds"];
      const lockedChanged = LOCKED_FIELDS.some((f) => f in updates);
      if (lockedChanged) {
        throw new HttpsError("failed-precondition", "마감/만료된 공고의 핵심 필드는 수정할 수 없습니다.");
      }
    }

    // totalRequired: 0 이상, totalConfirmed 이상이어야 함 (0은 무제한)
    if (!isSuperAdmin && "totalRequired" in updates) {
      const newRequired = updates.totalRequired as number;
      if (newRequired < 0) {
        throw new HttpsError("invalid-argument", "totalRequired는 0 이상이어야 합니다.");
      }
      if (newRequired !== 0 && newRequired < totalConfirmed) {
        throw new HttpsError(
          "failed-precondition",
          `totalRequired(${newRequired})는 확정 인원(${totalConfirmed}) 이상이어야 합니다.`
        );
      }
    }

    // [HIGH-1 수정 2026-07-17] rangeStart/rangeEnd 날짜 역전 검증
    if ("rangeStart" in updates || "rangeEnd" in updates) {
      const newRs = (typeof updates.rangeStart === "number"
        ? admin.firestore.Timestamp.fromMillis(updates.rangeStart as number)
        : updates.rangeStart as admin.firestore.Timestamp | undefined)
        ?? (toData.rangeStart as admin.firestore.Timestamp | undefined);
      const newRe = (typeof updates.rangeEnd === "number"
        ? admin.firestore.Timestamp.fromMillis(updates.rangeEnd as number)
        : updates.rangeEnd as admin.firestore.Timestamp | undefined)
        ?? (toData.rangeEnd as admin.firestore.Timestamp | undefined);
      // [SYSTEM-INTEGRATION-POSTING-1] 생성 쪽과 같은 이유로 같은 날을 허용한다.
      if (newRs && newRe && newRs.toMillis() > newRe.toMillis()) {
        throw new HttpsError("invalid-argument", "rangeEnd는 rangeStart보다 이후여야 합니다.");
      }
      // [CONTRACT-DATE-GUARD] 통합 TX 내부로 이전 — 직렬화 보장
      // callableApplyToTO는 TX 안에서 toRef.totalPending을 증분하므로:
      //   apply가 먼저 commit → toRef 수정 → 이 TX가 Firestore 충돌로 retry
      //   → 재시도 시 아래 TX 내 dateActiveSnapshots가 PENDING Application을 포착 → REJECT
      // tx.get(Query)는 @google-cloud/firestore 7.x에서 완전 지원 (3-overload 확인)
    }
    // CONTRACT-DATE-GUARD를 통합 TX 내부에서 실행하기 위한 플래그 (TX 외부에서 미리 계산)
    const isDateChange = "rangeStart" in updates || "rangeEnd" in updates;

    // isManualClosed 처리: false만 허용 (true → closeTOManually CF 전용)
    const wantsReopen = updates.isManualClosed === false && toData.isManualClosed === true;
    if (updates.isManualClosed === true) {
      throw new HttpsError("permission-denied", "공고 수동 마감은 closeTOManually CF를 사용하세요.");
    }

    // 최종 업데이트 맵 구성
    const finalUpdates: Record<string, unknown> = {};

    const TIMESTAMP_FIELDS = ["rangeStart", "rangeEnd", "applicationDeadline", "publishAt", "workStartAvailableFrom", "workStartAvailableUntil"];
    for (const [key, value] of Object.entries(updates)) {
      if (BLOCKED_FIELDS.includes(key)) continue;  // 위험 필드 스킵
      if (value === null) {
        finalUpdates[key] = admin.firestore.FieldValue.delete();  // null → 삭제
      } else if (TIMESTAMP_FIELDS.includes(key)) {
        // [R6.5] 틀린 타입을 그대로 저장하지 않는다.
        const norm = srvNormalizeTimestampField(value, key);
        if (norm !== undefined) finalUpdates[key] = norm;
      } else if (key === "workDetails") {
        // [R6.5] workDetails 안의 날짜도 같은 기준. 이전에는 이 경로에서
        //   숫자조차 변환되지 않고 그대로 저장됐다.
        finalUpdates[key] = srvNormalizeWorkDetailTimestamps(value);
      } else {
        finalUpdates[key] = value;
      }
    }
    // [WORKTYPE-IDENTITY] 기존 근무의 업무유형 id 는 그대로, 새 근무만 검증·기록한다.
    if (Array.isArray(finalUpdates["workDetails"])) {
      await srvBindWorkTypeIds(businessId, finalUpdates["workDetails"] as Record<string, unknown>[],
        (Array.isArray(toData.workDetails) ? toData.workDetails : []) as Record<string, unknown>[],
        isSuperAdmin, updWtCatalog);
    }

    // isManualClosed false 처리 — 재개 관련 필드 서버 강제
    if (wantsReopen) {
      // [5D.1A] reopen Business Posting Readiness gate (SUPER_ADMIN 면제)
      if (!isSuperAdmin) {
        // [D4] 재개는 이미 만든 공고다.
        await assertBusinessPostingReady(businessId, authBizDataUpdate, {existingPosting: true});
      }
      // [5D.1A] 기존 TO workDetails 최소 1개 확인 (reopen 불가 조건)
      const reopenWorkDetails = Array.isArray(toData.workDetails) ? (toData.workDetails as unknown[]) : [];
      if (reopenWorkDetails.length < 1) {
        throw new HttpsError("failed-precondition", "공고에 최소 1개의 업무가 필요합니다.");
      }

      // [CAPACITY-STAGE3B] 재개: owner scope-total TX — 신선 TO 재읽기 + lifecycle 재계산
      // POSTING-MANUAL-REOPEN-TIMEBOUNDARY-01: OPEN / UNCHANGED (시간경계 소급 처리 미구현)
      await db.runTransaction(async (txReopen) => {
        const freshSnap = await txReopen.get(toRef);
        if (!freshSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
        const freshToData = freshSnap.data()!;
        // 신선 상태 재검증 — TX 사이에 다른 세션이 이미 재개했을 경우 방어
        if (freshToData.isManualClosed !== true) {
          throw new HttpsError("failed-precondition", "이미 재개된 공고입니다.");
        }
        // [ARCHIVE-CASCADE-PAGINATION] 재개 판정(readiness)은 트랜잭션 밖이었다 — 종료와 겹치면
        //   종료 뒤에 ACTIVE 가 커밋됐다. 같은 사업장 문서를 여기서 읽는다.
        await srvAssertBizOpenInTx(txReopen, freshToData.businessId as string, ARCHIVE_REOPEN_MESSAGE);
        await authorizeBusinessInTx(txReopen, callerUid, freshToData.businessId as string, {perm: "canManageTo"}); // [POSTING-QUOTA-42]
        // [STALE-EDIT] 낙관적 동시성 검증 (재개 경로)
        const freshRevisionRT = (freshToData.editRevision as number | undefined) ?? 0;
        if (expectedEditRevision !== freshRevisionRT) {
          throw new HttpsError(
            "failed-precondition",
            "다른 관리자가 공고를 수정했습니다. 최신 내용을 다시 확인해 주세요."
          );
        }

        const nowMsRT = Date.now();
        const freshPublishAt = freshToData.publishAt as admin.firestore.Timestamp | undefined;
        const freshPublishMode = freshToData.publishMode as string | undefined;
        // 신선 lifecycle 재계산 — stale toData 참조 제거
        const isScheduledAndFuture =
          freshPublishMode === "scheduled" &&
          freshPublishAt != null &&
          freshPublishAt.toMillis() > nowMsRT;

        // 클라이언트 sanitized updates + 서버 강제 재개 필드 병합
        const txReopenUpdates: Record<string, unknown> = {
          ...finalUpdates,
          isManualClosed: false,
          reopenedBy: callerUid,
          reopenedAt: admin.firestore.FieldValue.serverTimestamp(),
          closedAt: admin.firestore.FieldValue.delete(),
          closedBy: admin.firestore.FieldValue.delete(),
          statusUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          updatedBy: callerUid,
        };

        if (isScheduledAndFuture) {
          // 예약 발행 복원 — publishAt이 미래면 processScheduledPublish가 자동 공개 처리
          // SCHEDULED 분기: capacity 체크 불필요 (quota 미소비)
          txReopenUpdates.status = "SCHEDULED";
        } else {
          // ACTIVE 복원: owner scope-total TX capacity check
          const freshBizId = freshToData.businessId as string | undefined ?? businessId;
          const {scopeKey: rtScopeKey, activePostingCapacity: rtCapacity} =
            await resolvePostingCapacityContextTx(txReopen, freshBizId);
          const rtCount = await getEffectiveActivePostingCountTx(txReopen, rtScopeKey, nowMsRT);
          if (rtCount >= rtCapacity) {
            throw new HttpsError("resource-exhausted", `MAX_ACTIVE_TO_LIMIT:${rtCapacity}`);
          }
          txReopenUpdates.status = "ACTIVE";
          txReopenUpdates.isPublished = true;
          // [SRVFIX1] 비공개(마감·만료로 내려간) 공고가 다시 공개되는 순간 = 공개 시각 기록(다른 공개 경로와 같은 규칙 · 매 공개 갱신).
          //   이미 공개 중이던 공고의 재개는 공개 전환이 아니므로 그대로 둔다.
          if (freshToData.isPublished !== true) {
            txReopenUpdates.publishedAt = admin.firestore.FieldValue.serverTimestamp();
          }
          // [CAPACITY-STAGE3B] TX resolver 확정 scopeKey (owner-scope 보장)
          txReopenUpdates.postingCapacityScopeKey = rtScopeKey;
        }

        // 장기 TO: postingDurationDays 변경 시 postingExpiryDate 재계산 (신선 데이터 기반)
        if (
          freshToData.type === "contract" &&
          typeof txReopenUpdates.postingDurationDays === "number"
        ) {
          const newDays = txReopenUpdates.postingDurationDays as number;
          let baseMs: number;
          if (txReopenUpdates.publishAt instanceof admin.firestore.Timestamp) {
            baseMs = txReopenUpdates.publishAt.toMillis();
          } else if ("publishAt" in updates && (updates as Record<string, unknown>).publishAt === null) {
            baseMs = nowMsRT;
          } else {
            const freshExpiry = freshToData.postingExpiryDate as admin.firestore.Timestamp | undefined;
            const oldDays = (freshToData.postingDurationDays as number | undefined) ?? 0;
            if (freshExpiry && oldDays > 0) {
              baseMs = freshExpiry.toMillis() - oldDays * 24 * 60 * 60 * 1000;
            } else {
              const freshPAt = freshToData.publishAt as admin.firestore.Timestamp | undefined;
              const freshCAt = freshToData.createdAt as admin.firestore.Timestamp | undefined;
              baseMs = (freshPAt ?? freshCAt)?.toMillis() ?? nowMsRT;
            }
          }
          txReopenUpdates.postingExpiryDate = admin.firestore.Timestamp.fromMillis(
            baseMs + newDays * 24 * 60 * 60 * 1000,
          );
        }

        // [STALE-EDIT] 버전 토큰 증분
        txReopenUpdates.editRevision = freshRevisionRT + 1;
        txReopen.update(toRef, txReopenUpdates);
      });

      console.log(`✅ [callableUpdateTO] TO ${toId} 재개 완료 (by: ${callerUid})`);
      return {success: true};
    }

    // 재개 외 일반 편집: 기존 non-TX update 경로 유지
    // status 변경 시 statusUpdatedAt 서버 강제
    if ("status" in updates) {
      finalUpdates.statusUpdatedAt = admin.firestore.FieldValue.serverTimestamp();
    }

    // 장기 TO: postingDurationDays 변경 시 postingExpiryDate 재계산 — [N6 · D296-PUB-02] 아래 txEdit 안(fresh 문서)으로 옮겼다.

    // 감사 로그 강제
    finalUpdates.updatedAt = admin.firestore.FieldValue.serverTimestamp();
    finalUpdates.updatedBy = callerUid;

    // [STALE-EDIT+CAPACITY-RACE-GUARD+CONTRACT-DATE-GUARD] 통합 TX
    // - editRevision 불일치: 다른 관리자가 먼저 저장 → failed-precondition
    // - totalRequired < fresh totalConfirmed: 동시 confirm이 끼어든 경쟁 → failed-precondition
    // - [CONTRACT-DATE-GUARD TX] 날짜 변경 시 active Application 존재 검증 (SUPER_ADMIN 면제)
    //   callableApplyToTO가 toRef.totalPending을 TX 내 증분 → apply commit 시 이 TX retry
    //   → 재시도에서 dateActiveSnapshots가 신규 Application 포착 → REJECT
    // 모든 읽기(toRef + Query ×4)는 txEdit.update 이전에 완료 — Firestore read-before-write 준수
    // [N6 · D296-PUB-02] 거래 attempt 마다 finalUpdates 를 이 기준 사본으로 되돌린 뒤 fresh 문서로 만료·공개 기록을 정한다(재시도 안전).
    const finalUpdatesBase: Record<string, unknown> = {...finalUpdates};
    await db.runTransaction(async (txEdit) => {
      const freshSnap = await txEdit.get(toRef);
      if (!freshSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
      const freshData = freshSnap.data()!;
      const freshRevision = (freshData.editRevision as number | undefined) ?? 0;
      const freshConfirmed = (freshData.totalConfirmed as number | undefined) ?? 0;
      if (expectedEditRevision !== freshRevision) {
        throw new HttpsError(
          "failed-precondition",
          "다른 관리자가 공고를 수정했습니다. 최신 내용을 다시 확인해 주세요."
        );
      }
      // [ARCHIVE-CASCADE-PAGINATION] 일반 편집 경로로 status 를 모집 상태(ACTIVE·FULL·SCHEDULED)로
      //   되돌리면 사업장을 보지 않았다 — 운영 종료가 닫은 공고(closedReason BUSINESS_DEACTIVATED)가
      //   `{status: "ACTIVE"}` 한 줄로 다시 열렸고, 열린 공고에는 초대가 나갔다.
      // [ARCHIVE-WRITER-FENCE] 종료 사업장의 공고는 편집하지 않는다(마감은 위 CLOSED 경로가 먼저
      //   돌려준다). 편집을 통과시키면 구 앱의 저장 흐름이 CF 를 지난 뒤 슬롯 직접 쓰기(마감 시각
      //   재계산·자동 마감 슬롯 재오픈)에서 Rules 에 막혀 반쪽 저장이 된다.
      await srvAssertBizOpenInTx(txEdit, freshData.businessId as string, ARCHIVE_REOPEN_MESSAGE);
      await authorizeBusinessInTx(txEdit, callerUid, freshData.businessId as string, {perm: "canManageTo"}); // [POSTING-QUOTA-42]
      // [POSTING-V2-03H.1] 확정자 guard — 트랜잭션이 읽은 신선한 값으로 판단한다.
      //   editRevision은 지원·확정으로 올라가지 않으므로, 관리자 동시 편집만
      //   막을 뿐 지원 관계 변화는 잡지 못한다. 그 몫은 이 검사가 한다.
      //   apply·invite·confirm이 모두 toRef를 쓰므로, 이 트랜잭션이 읽은 toRef가
      //   충돌해 재시도되고, 재시도에서 freshData는 그 변화를 반영한다.
      //   [POSTING-V2-03J.1] 범위를 좁혔다. 기존 근무자의 약속은 03I 스냅샷이
      //   지키므로, 확정자가 있다는 것만으로 근무 조건 전체를 잠그지 않는다.
      //   임금·산정 조건·필요인원·새 업무 추가는 아래 개별 guard가 판정하고,
      //   여기서는 **아직 정책을 검증하지 않은 필드**만 막는다(§15).
      if (!isSuperAdmin && touchesUnverifiedFields && freshConfirmed > 0) {
        throw new HttpsError(
          "failed-precondition",
          "확정된 지원자가 있는 공고의 근무 조건은 수정할 수 없습니다."
        );
      }
      // [POSTING-V2-03J.4] 세 guard(capacity·identity·legacy)가 보는 관계를
      //   **한 번만, 자르지 않고** 읽는다.
      //
      //   이전에는 guard마다 limit(500)으로 읽고 메모리에서 걸렀다. 500을
      //   넘으면 보호 대상 관계를 놓치거나 occupied를 과소 계산한다 —
      //   수정을 허용해 버리는 fail-open이다. 잘라 읽은 결과는 완전한 결과가
      //   아니므로 판정 근거로 쓰지 않는다.
      //
      //   키를 쿼리에 넣어(workDetailId ==) 좁히는 방법은 쓸 수 없다.
      //   지원서의 workDetailId는 클라이언트가 보냈을 때만 저장되고
      //   (callableApplyToTO — `if (workDetailId && ...) setData[...]`),
      //   Firestore는 "필드가 없음"을 질의할 수 없다(== null은 명시적 null만
      //   매칭). 그런 지원서를 놓치면 그것이 곧 fail-open이다.
      //   selectedWorkType은 항상 저장되므로 그 축으로 완전히 읽고,
      //   어느 시간대인지는 코드에서 가른다.
      const ACTIVE_STATUSES =
        ["PENDING", "INVITED", "CONTRACT_PENDING", "CONFIRMED"];
      const OCCUPANCY_STATUSES_TO = ["CONFIRMED", "CONTRACT_PENDING"];
      const relationWorkTypes = [...new Set([
        ...capacityReductions.map((c) => c.workType),
        ...identityTargets.map((t) => t.workType),
        ...legacyLockTargets.map((t) => t.workType),
      ])];
      const relationDocs =
        new Map<string, FirebaseFirestore.QueryDocumentSnapshot[]>();
      if (relationWorkTypes.length > 0) {
        // 인덱스: toId + selectedWorkType + status (기존 index 재사용)
        const relationSnaps = await Promise.all(
          relationWorkTypes.map((wt) =>
            txEdit.get(
              db.collection("applications")
                .where("toId", "==", toId)
                .where("selectedWorkType", "==", wt)
                .where("status", "in", ACTIVE_STATUSES)
            )
          )
        );
        relationWorkTypes.forEach(
          (wt, i) => relationDocs.set(wt, relationSnaps[i].docs));
      }
      const relationsFor = (wt: string) => relationDocs.get(wt) ?? [];
      // 이 지원서가 대상 workDetail에 걸려 있는가.
      //   compositeId면 그 업무 하나. 업무명만 있거나 아예 없으면 어느
      //   시간대인지 복원할 근거가 없으므로 보수적으로 걸린 것으로 본다.
      const boundTo = (
        d: FirebaseFirestore.QueryDocumentSnapshot,
        t: {workType: string; compositeId: string}
      ): boolean => {
        const wdi = d.data().workDetailId;
        if (typeof wdi !== "string" || wdi.length === 0) return true;
        return wdi === t.compositeId || wdi === t.workType;
      };
      // [POSTING-V2-03J.2] 필요인원은 **그 업무에 실제로 자리를 잡은 사람**
      //   아래로 내릴 수 없다.
      //
      //   03J.1은 freshData.workTypeConfirmedCounts를 썼는데, 그 카운터는
      //   키가 selectedWorkType이라 같은 업무명의 다른 시간대가 합산된다.
      //   "포장 09-18"의 확정자가 "포장 18-22"의 인원 조정까지 막았다.
      //   TO 문서에는 workDetail 단위 카운터가 없다 —
      //   workDetailCounts는 슬롯 전용이고, CONTRACT workDetails에는 wdId조차
      //   생성되지 않는다(generateWdId는 슬롯 경로에서만 호출된다).
      //   그래서 관계를 직접 본다. 인원을 **줄이는** 업무에 대해서만 돈다.
      if (!isSuperAdmin && capacityReductions.length > 0) {
        for (const c of capacityReductions) {
          const occupied = relationsFor(c.workType).filter(
            (d) =>
              OCCUPANCY_STATUSES_TO.includes(d.data().status as string) &&
              boundTo(d, c)
          ).length;
          if (c.next < occupied) {
            throw new HttpsError(
              "failed-precondition",
              `'${c.workType}' 업무의 필요 인원(${c.next})은 ` +
              `현재 확정 인원(${occupied})보다 작게 설정할 수 없습니다.`
            );
          }
        }
      }
      // [POSTING-V2-03H.1] identity guard — date guard와 같은 방식으로
      //   txEdit.get(query)를 쓴다. 재시도 때 다시 실행되는 것이 핵심이다.
      // [POSTING-V2-03J.1] CONFIRMED 추가. blanket이 좁아지면서 이 guard가
      //   확정 근무자의 업무·시간 약속을 지키는 유일한 자리가 된다.
      //   FLEX의 ACTIVE_STATUSES_WITH_CONFIRMED와 같은 집합이 된다.
      // [POSTING-V2-03J.3] 업무명이 아니라 **그 업무**에 걸린 지원서만 본다.
      //   '포장 09-18'의 확정자가 관계 없는 '포장 18-22'의 삭제·시간 변경까지
      //   막던 것을 없앤다. status 집합은 capacity guard와 다르다 —
      //   여기는 PENDING·INVITED도 identity를 잠근다(§14).
      if (identityTargets.length > 0) {
        const blocked = identityTargets.filter(
          (t) => relationsFor(t.workType).some((d) => boundTo(d, t)));
        if (blocked.length > 0) {
          const wtList =
            [...new Set(blocked.map((t) => t.workType))].join(", ");
          throw new HttpsError(
            "failed-precondition",
            `'${wtList}' 업무에 활성 지원자가 있어 업무 구성을 변경할 수 없습니다. 해당 지원을 먼저 처리해주세요.`
          );
        }
      }
      // [POSTING-V2-03J.1] 03I.4의 FLEX legacy lock을 CONTRACT에도 맞춘다.
      //   스냅샷 이전 지원서는 휴게·야간·연장 단가·공제를 갖지 못해 공고의
      //   현재 값으로 계산된다. 과거 값을 복원할 근거가 없으므로 backfill하지
      //   않고, 그 사람이 관계를 갖고 있는 동안 변경만 막는다.
      //   금액·급여유형은 레거시도 갖고 있으므로 여기서 막지 않는다(§6).
      //   [POSTING-V2-03J.4] 잠금도 그 workDetail 단위다. 다른 시간대에 걸린
      //   스냅샷 없는 지원서 때문에 관계 없는 업무까지 잠그지 않는다.
      //   스냅샷 유무는 필드 **존재** 여부라 Firestore 질의로 표현할 수 없어
      //   완전히 읽은 결과에서 코드로 거른다(§7).
      if (!isSuperAdmin && legacyLockTargets.length > 0) {
        const hasLegacy = legacyLockTargets.some((t) =>
          relationsFor(t.workType).some(
            (d) =>
              typeof d.data().nightAllowanceApplied !== "boolean" &&
              boundTo(d, t)));
        if (hasLegacy) {
          throw new HttpsError(
            "failed-precondition",
            "이 공고에는 이전 버전의 지원 기록이 있어 일부 급여 산정 조건을 " +
            "변경할 수 없습니다. 해당 지원 관계가 종료된 후 변경해 주세요."
          );
        }
      }
      if (!isSuperAdmin && "totalRequired" in finalUpdates) {
        const newReq = finalUpdates.totalRequired as number;
        if (newReq !== 0 && newReq < freshConfirmed) {
          throw new HttpsError(
            "failed-precondition",
            `totalRequired(${newReq})는 확정 인원(${freshConfirmed}) 이상이어야 합니다.`
          );
        }
      }
      // [CONTRACT-DATE-GUARD TX] 날짜 변경 + 비SUPER_ADMIN 경우에만 실행
      // tx.get(Query): 읽힌 문서들이 TX read-set에 포함 → apply의 toRef write로 retry 보장
      if (isDateChange && !isSuperAdmin) {
        const DATE_ACTIVE_STATUSES = ["PENDING", "INVITED", "CONTRACT_PENDING", "CONFIRMED"];
        const dateActiveSnapshots = await Promise.all(
          DATE_ACTIVE_STATUSES.map((st) =>
            txEdit.get(
              db.collection("applications")
                .where("toId", "==", toId)
                .where("status", "==", st)
                .limit(1)
            )
          )
        );
        if (dateActiveSnapshots.some((s) => !s.empty)) {
          throw new HttpsError(
            "failed-precondition",
            "활성 지원자가 있는 공고의 계약 기간을 변경할 수 없습니다. 지원자를 먼저 처리해주세요."
          );
        }
      }
      // [N6 · D296-PUB-02] 게시 만료일은 이 거래가 읽은 문서(fresh)로 정한다. 거래 attempt 마다 기준 사본(finalUpdatesBase)으로 되돌린 뒤 계산한다(재시도 안전).
      //   공개 중 공고의 일반 편집(명시 비공개 전환이 아닌 저장)은 공개 기록을 바꾸지 않는다:
      //     · S2: publishAt 키(구앱은 늘 null 을 보낸다)를 무시한다 — 공개 기록 삭제 0 · 새 값으로 기준 이동 0.
      //     · S1: 기준 = 기존 만료일 − 기존 기간(원래 공개 시각). 기간이 같으면 만료 그대로, 기간을 바꾸면 원래 기준 + 새 기간.
      //   공개 전(예약 → 즉시 등) 문서는 예전과 같다(publishAt 새 값 기준 · null 이면 지금 기준). 재개는 위 재개 경로(기존 정책).
      for (const k of Object.keys(finalUpdates)) delete finalUpdates[k];
      Object.assign(finalUpdates, finalUpdatesBase);
      const editKeepsPublished = freshData.isPublished === true &&
        (updates as Record<string, unknown>).isPublished !== false &&
        (updates as Record<string, unknown>).status !== "DRAFT";
      if (editKeepsPublished && "publishAt" in finalUpdates) delete finalUpdates.publishAt;
      // [N5S · D296-PUB-01] 공개 → 비공개 명시 전환(이 거래가 읽은 문서가 공개 중 · 요청이 isPublished false 또는 DRAFT):
      //   상태 묶음을 서버가 한 번에 맞춘다 — 부분 payload 가 'ACTIVE + 비공개'(한도 차지·목록 숨김) 등 어긋남을 만들지 않게.
      //   unpublishedAt = 재공개 때 게시 기간을 새로 잡지 않는 근거(②). 지원·확정·초대·계약·출퇴근·급여는 건드리지 않는다.
      const editUnpublishes = freshData.isPublished === true && !editKeepsPublished;
      if (editUnpublishes) {
        finalUpdates.isPublished = false;
        finalUpdates.status = "DRAFT";
        finalUpdates.publishMode = "draft";
        finalUpdates.publishAt = admin.firestore.FieldValue.delete();
        finalUpdates.statusUpdatedAt = admin.firestore.FieldValue.serverTimestamp();
        finalUpdates.unpublishedAt = admin.firestore.FieldValue.serverTimestamp();
      }
      if (freshData.type === "contract" && typeof finalUpdates.postingDurationDays === "number") {
        const newDays = finalUpdates.postingDurationDays as number;
        const nowMsExp = Date.now();
        let baseMs: number;
        // [N5S] 아래 두 '새 기준' 갈래는 아직 공개된 적 없는(공개 중이 아닌) 문서만 — 비공개 전환 편집은 공개 기록 기준(else)을 쓴다.
        // [N5R · 판정303r A2] '현재 비공개' ≠ '최초 공개 전'. 공개 이력(unpublishedAt)이 있으면 숨김 중 null/예약 publishAt 저장도
        //   기존 공개 기준(else)을 쓴다 — 숨김 → 설명 재저장 반복으로 게시가 늘지 않게.
        const neverPublished = freshData.isPublished !== true && freshData.unpublishedAt == null;
        if (neverPublished && finalUpdates.publishAt instanceof admin.firestore.Timestamp) {
          // 공개 전 공고의 예약 시각 변경 → 새 예약시각 기준
          baseMs = finalUpdates.publishAt.toMillis();
        } else if (neverPublished && "publishAt" in updates && (updates as Record<string, unknown>).publishAt === null) {
          // 공개 전 공고의 publishAt 삭제(예약 → 즉시) → 지금 기준
          baseMs = nowMsExp;
        } else {
          // 공개 중 공고(또는 publishAt 변경 없음) → 기존 만료일에서 원래 공개 시각 역산
          const freshExpiry = freshData.postingExpiryDate as admin.firestore.Timestamp | undefined;
          const oldDays = (freshData.postingDurationDays as number | undefined) ?? 0;
          if (freshExpiry && typeof freshExpiry.toMillis === "function" && oldDays > 0) {
            baseMs = freshExpiry.toMillis() - oldDays * 24 * 60 * 60 * 1000;
          } else {
            const freshPAt = freshData.publishAt as admin.firestore.Timestamp | undefined;
            const freshCAt = freshData.createdAt as admin.firestore.Timestamp | undefined;
            baseMs = (freshPAt ?? freshCAt)?.toMillis() ?? nowMsExp;
          }
        }
        finalUpdates.postingExpiryDate = admin.firestore.Timestamp.fromMillis(baseMs + newDays * 24 * 60 * 60 * 1000);
      }
      // [POSTING-QUOTA-42] 일반 편집이 공고를 **새로** 한도 집계에 넣으면(상태 ACTIVE·마감일·게시 기간 변경)
      //   생성·공개·재개와 같은 한도를 이 트랜잭션에서 본다. 이전에는 그대로 저장돼 한도를 넘었다.
      const nowMsEdit = Date.now();
      if (!srvCountsTowardPostingQuota(freshData, nowMsEdit) &&
          srvCountsTowardPostingQuota(srvPreviewTOUpdate(freshData, finalUpdates), nowMsEdit)) {
        const {scopeKey: editScopeKey, activePostingCapacity: editCapacity} =
          await resolvePostingCapacityContextTx(txEdit, freshData.businessId as string);
        const editCount = await getEffectiveActivePostingCountTx(txEdit, editScopeKey, nowMsEdit);
        if (editCount >= editCapacity) {
          throw new HttpsError("resource-exhausted", `MAX_ACTIVE_TO_LIMIT:${editCapacity}`);
        }
        finalUpdates.postingCapacityScopeKey = editScopeKey;
      }
      txEdit.update(toRef, {...finalUpdates, editRevision: freshRevision + 1});
    });
    console.log(`✅ [callableUpdateTO] TO ${toId} 수정 완료 (by: ${callerUid})`);
    return {success: true};
  }
);

// [DECOMMISSIONED] _addMonthsKST, _kstDaysDiff, _fmtKST, computeContractEndDateMs 제거됨
// callableExtendTOPosting 전용 헬퍼 — 연장 기능 종료로 삭제
//
// [R7-CROSSCUT-TIME.1C] `_tsToKST` · `_kstToMs` · `_KST_OFFSET_MS` 제거.
//
//   주석은 `callableBatchAdjustAttendanceTime` 이 쓴다고 적혀 있었지만 실제
//   호출자는 schedule-change 승인의 범위 재검증 하나였고, 그 자리는
//   `srvKstDateNum` 으로 바뀌었다.
//
//   `_kstToMs` 를 남겨 두지 않는 이유: 본문이 `new Date(y, mo, d)` — **런타임
//   로컬 생성자**다. "UTC 서버에서는 자정 UTC" 라는 주석이 그 전제를 적어
//   두었지만, 업무 날짜의 진실이 프로세스 시간대에 달려 있으면 안 된다.
//   날짜 비교가 필요하면 `srvKstDateNum`, 문서 키가 필요하면 `srvKstDateKey` 다.

// ── callableExtendTOPosting ──────────────────────────────
// [DECOMMISSIONED] 게시기간 연장 기능 종료 — 동일 TO 재사용 폐기
// 새 모집 사이클은 다시 모집하기 → NEW TO ID 를 사용한다.
// export는 호환성 tombstone으로 유지 — Firestore 쓰기 없음
export const callableExtendTOPosting = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (_request) => {
    throw new HttpsError(
      "unimplemented",
      "게시기간 연장 기능이 종료되었습니다. 새 공고를 등록하여 다시 모집하기를 사용해 주세요."
    );
  }
);

/**
 * [INVITE-CLOSURE-WRITER] 앱의 "이 공고는 끝났다" 요청을 서버 기준으로 판정한다.
 *
 *   쓰는 것은 스케줄러(syncTOStatusFromSlots)와 **같은 모양**뿐이다:
 *   status CLOSED + closedReason ALL_SLOTS_EXPIRED + closedAt/statusUpdatedAt.
 *   조건도 같다 — 슬롯 공고이고, 수동 마감이 아니고, 활성 슬롯(open|full,
 *   수동 마감 아님)이 하나도 없을 때. 슬롯을 닫는 일(지원 마감 시각 판정,
 *   PENDING 자동취소·알림)은 스케줄러의 몫이라 여기서 하지 않는다 — 아직
 *   열린 슬롯이 있으면 아무것도 쓰지 않고, 다음 스케줄러가 닫는다.
 *   되돌리기(CLOSED→ACTIVE)는 하지 않는다. 슬롯 없는 공고는 스케줄러가
 *   게시 만료 알림까지 함께 처리하므로 여기서 닫지 않는다.
 *
 * @param {FirebaseFirestore.DocumentReference} toRef 공고
 * @return {Promise<{success: boolean, closed: boolean, reason: string}>} 결과
 */
async function srvServerEvaluatedAutoClose(
  toRef: FirebaseFirestore.DocumentReference
): Promise<{success: boolean; closed: boolean; reason: string}> {
  const result = await db.runTransaction(async (tx) => {
    const toSnap = await tx.get(toRef);
    if (!toSnap.exists) return {closed: false, reason: "NOT_FOUND", groupId: undefined};
    const d = toSnap.data()!;
    const groupId = d["groupId"] as string | undefined;
    const status = (d["status"] as string | undefined) ?? "";
    if (status !== "ACTIVE" && status !== "FULL") {
      return {closed: false, reason: "NOT_OPEN", groupId};
    }
    if (d["closedBy"] != null || d["isManualClosed"] === true) {
      return {closed: false, reason: "MANUAL", groupId};
    }
    const isFlex = d["type"] === "flex" || d["toType"] === "flex";
    if (!isFlex) return {closed: false, reason: "SCHEDULER_OWNED", groupId};
    const slots = await tx.get(toRef.collection("slots"));
    if (slots.empty) return {closed: false, reason: "NO_SLOTS", groupId};
    const hasActive = slots.docs.some((s) => {
      const x = s.data();
      return x["isManualClosed"] !== true &&
        (x["status"] === "open" || x["status"] === "full");
    });
    if (hasActive) return {closed: false, reason: "SLOTS_OPEN", groupId};
    const now = admin.firestore.Timestamp.now();
    tx.update(toRef, {
      status: "CLOSED",
      closedAt: now,
      closedReason: "ALL_SLOTS_EXPIRED",
      statusUpdatedAt: now,
    });
    return {closed: true, reason: "ALL_SLOTS_EXPIRED", groupId};
  });
  if (result.closed && result.groupId) {
    try {
      await syncGroupMasterStatus(db, result.groupId);
    } catch (e) {
      console.error(`[autoClose] 그룹 상태 동기화 실패 ${result.groupId}:`, e);
    }
  }
  return {success: true, closed: result.closed, reason: result.reason};
}

/**
 * [H-M7 · C05] 자동 마감(ALL_SLOTS_EXPIRED · 사람 마감 아님) 공고에 열린 슬롯이 다시 생겼으면 ACTIVE 로 되돌린다.
 *
 *   srvServerEvaluatedAutoClose 의 짝 · 스케줄러(syncTOStatusFromSlots)의 '열린 슬롯 있으면 ACTIVE' 와 같은 판정.
 *   사람이 닫은 공고(closedBy · isManualClosed)는 수동 재오픈(callableUpdateTO isManualClosed:false) 몫이라 건드리지 않는다.
 *   게시 만료(EXPIRED)·미공개(DRAFT/SCHEDULED)도 되돌리지 않는다 — 게시 기간 정책을 업무 재오픈으로 우회하지 않는다.
 *   운영 종료 사업장 · 활성 공고 한도는 수동 재개와 같은 관문. 마감 흔적(closedAt·closedReason)은 지운다(ACTIVE+사유 모순 0).
 *   revision 은 자동 마감과 같게 비교·증가하지 않는다(사람 편집이 아닌 상태 동기화).
 *
 * @param {FirebaseFirestore.DocumentReference} toRef 공고
 * @param {string} callerUid 호출자
 * @return {Promise<{success: boolean, reopened: boolean, reason: string}>} 결과
 */
async function srvServerEvaluatedAutoReopen(
  toRef: FirebaseFirestore.DocumentReference,
  callerUid: string,
): Promise<{success: boolean; reopened: boolean; reason: string}> {
  const result = await db.runTransaction(async (tx) => {
    const toSnap = await tx.get(toRef);
    if (!toSnap.exists) return {reopened: false, reason: "NOT_FOUND", groupId: undefined as string | undefined};
    const d = toSnap.data()!;
    const groupId = d["groupId"] as string | undefined;
    if (d["status"] !== "CLOSED") return {reopened: false, reason: "NOT_AUTO_CLOSED", groupId};
    if (d["closedBy"] != null || d["isManualClosed"] === true) return {reopened: false, reason: "MANUAL", groupId};
    const reason = d["closedReason"] as string | undefined;
    if (reason != null && reason !== "ALL_SLOTS_EXPIRED") return {reopened: false, reason: "NOT_AUTO_CLOSED", groupId};
    const slots = await tx.get(toRef.collection("slots"));
    const hasActive = slots.docs.some((sd) => {
      const x = sd.data();
      return x["isManualClosed"] !== true && (x["status"] === "open" || x["status"] === "full");
    });
    if (!hasActive) return {reopened: false, reason: "NO_OPEN_SLOT", groupId};
    const bizId = d["businessId"] as string;
    await srvAssertBizOpenInTx(tx, bizId, ARCHIVE_REOPEN_MESSAGE);
    await authorizeBusinessInTx(tx, callerUid, bizId, {perm: "canManageTo"});
    const nowMs = Date.now();
    const {scopeKey, activePostingCapacity} = await resolvePostingCapacityContextTx(tx, bizId);
    const count = await getEffectiveActivePostingCountTx(tx, scopeKey, nowMs);
    if (count >= activePostingCapacity) {
      throw new HttpsError("resource-exhausted", `MAX_ACTIVE_TO_LIMIT:${activePostingCapacity}`);
    }
    const now = admin.firestore.Timestamp.now();
    tx.update(toRef, {
      status: "ACTIVE",
      statusUpdatedAt: now,
      closedAt: admin.firestore.FieldValue.delete(),
      closedReason: admin.firestore.FieldValue.delete(),
    });
    return {reopened: true, reason: "SLOT_REOPENED", groupId};
  });
  if (result.reopened && result.groupId) {
    try {
      await syncGroupMasterStatus(db, result.groupId);
    } catch (e) {
      console.error(`[autoReopen] 그룹 상태 동기화 실패 ${result.groupId}:`, e);
    }
  }
  return {success: true, reopened: result.reopened, reason: result.reason};
}

// ─── 11. callableDeleteTO ─────────────────────────────────────────────────────
export const callableDeleteTO = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const toId = request.data.toId as string | undefined;
    if (!toId || typeof toId !== "string") {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }

    const toSnap = await db.collection("tos").doc(toId).get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;
    const businessId = toData.businessId as string;
    const businessName = (toData.businessName as string) ?? "";
    const toTitle = (toData.title as string) ?? "";

    // [PERM-TO-02] 서브어드민 canManageTo 세부 권한 검증
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-43]

    // [POSTING-V2-01C.1] 관계 guard — 모든 write 이전에 완료된다.
    // 이전 계약: status ∈ {ACTIVE, FULL} 이고 CONFIRMED/CONTRACT_PENDING 존재 시에만 차단.
    //   → CLOSED/EXPIRED는 확정 근로자가 있어도 통과했고,
    //     PENDING/INVITED/과거 REJECTED 기록은 어느 상태에서도 보호되지 않았다.
    //     그리고 전 슬롯을 callableDeleteSlots로 먼저 지우면 이 guard가 무력화됐다.
    // 새 계약: lifecycle status와 무관하게 관계가 하나라도 있으면 차단.
    const toRelation = await assertNoPostingRelations(toId, businessId);
    if (toRelation.blocked) {
      throw new HttpsError(
        "failed-precondition",
        postingRelationBlockMessage(toRelation.reason)
      );
    }

    // 이 지점 이후에만 mutation이 일어난다. 관계가 0으로 확인됐으므로 아래
    // application 처리 루프의 대상 문서는 0건이다(코드는 방어적으로 유지).
    const ACTIVE_STATUSES = ["PENDING", "CONFIRMED", "CONTRACT_PENDING"];
    const now = Timestamp.now();

    // [소프트 삭제 2026-08-10] slots·attendance·contracts 삭제 제거 — 모든 기록 보존
    // 1. applications 처리: 활성 → AUTO_CANCELED, 비활성은 보존 (지원 이력 유지)
    // [M-7 수정 2026-07-15] 무제한 .get() → while 루프 페이지네이션으로 교체
    const notifyTargets: Array<{
      uid: string;
      status: string;
      workDate?: admin.firestore.Timestamp;
    }> = [];
    const preservedAppIds = new Set<string>(); // [POSTING-RACE-46 · SERVER-MERGE-1] 정리에서 보존한 지원서(삭제 재확인에서 뺀다)
    {
      // [판정294 F294-DEL-01] 지원서별 한 거래(srvPostingCleanupAll): 지금 상태로 취소/실근무 보존/비활성 정리 +
      //   열람권 회수 + 미서명 계약 무효를 같이 한다. 예전에는 확정 계열을 srvLifecycleCancelBulk 로 먼저 취소하고
      //   열람권은 다른 커밋(srvCommitAppGroups)이었다 — 그 사이 실패하면 취소된 지원서의 열람권이 남았고,
      //   재실행은 비활성 지원서를 건너뛰어 회수하지 못했다. 이제 비활성 지원서의 남은 열람권도 회수해 재실행이 수렴한다.
      //   전체 대상을 먼저 모아 과대 묶음은 어떤 쓰기보다 먼저 거절한다. 정리가 끝나지 않으면 공고를 지우지 않고 알린다.
      const TO_DELETE_PAGE_LIMIT = 150;
      const toDelRefs: FirebaseFirestore.DocumentReference[] = [];
      let lastDelApp: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("applications")
          .where("toId", "==", toId)
          .where("businessId", "==", businessId)
          .limit(TO_DELETE_PAGE_LIMIT);
        if (lastDelApp) q = q.startAfter(lastDelApp);
        const pageSnap = await q.get();
        if (pageSnap.empty) break;
        for (const d of pageSnap.docs) toDelRefs.push(d.ref);
        if (pageSnap.docs.length < TO_DELETE_PAGE_LIMIT) break;
        lastDelApp = pageSnap.docs[pageSnap.docs.length - 1];
      }
      const toDelDone: Record<string, number> = {lateApplicationsCleaned: 0, contractsVoided: 0};
      const toDelOutcomes = await srvPostingCleanupAll(callerUid, toDelRefs, {
        toId, businessId,
        cancel: {status: "AUTO_CANCELED", canceledAt: now, cancelReason: "TO_DELETED"},
        revokeReason: "APPLICATION_AUTO_CANCELED", voidReason: "TO_DELETED", stamp: now, preserveActualWork: true,
        // [판정296 정책 P5] 취소와 같은 거래의 영속 알림 · 문구는 '공고 삭제로 지원/근무가 취소됨'(실제 취소 사실 — 공고 삭제가
        //   뒤에서 막혀도 이 지원서 취소는 이미 일어났다)
        notify: {event: "postingDeletedCancel", payload: (fd, appId, prior) => {
          if (typeof fd.uid !== "string") return null;
          const wd = fd.workDate as admin.firestore.Timestamp | undefined;
          const dKST = wd ? kstWall(wd) : null;
          const wasConfirmed = CONFIRMED_STATUSES.includes(prior);
          const statusText = wasConfirmed ? "확정된 근무가" : "지원이";
          return {
            userId: fd.uid, type: "workCanceled", title: wasConfirmed ? "확정 근무 취소" : "지원 취소",
            body: `${businessName}의 "${toTitle}" 공고가 삭제되어 ${statusText} 취소됐어요.` +
              (dKST ? `\n근무일: ${dKST.month}/${dKST.day}` : ""),
            data: {businessId, applicationId: appId, action: "toList", reason: "TO_DELETED"},
            isRead: false, createdAt: admin.firestore.FieldValue.serverTimestamp(),
          };
        }},
      }, toDelDone, {canceled: "lateApplicationsCleaned", contracts: "contractsVoided"});
      let revokedCount = 0;
      for (const o of toDelOutcomes) {
        revokedCount += o.grantsRevoked;
        if (o.outcome === "preserved") preservedAppIds.add(o.id);
        if (o.outcome === "canceled" && o.data && typeof o.data.uid === "string") {
          notifyTargets.push({
            uid: o.data.uid as string,
            status: o.priorStatus ?? "",
            workDate: o.data.workDate as admin.firestore.Timestamp | undefined,
          });
        }
      }
      if (revokedCount > 0) {
        console.info(`[deleteTO] ID-CONSENT grant ${revokedCount}개 revoked (toId=${toId})`);
      }
    }

    // [FIX-6] post-loop 에러 삼킴 personal grant revoke 제거 완료 — while 루프 batch에서 atomic 처리됨

    // 2. TO 소프트 삭제 — 문서 보존 + isDeleted 플래그 + isPublished 비활성화
    // [소프트 삭제 2026-08-10] Firestore 문서 삭제 → 플래그 업데이트로 전환
    // 이유: 지원자 지원 이력, 출근 기록, 임금 정산, 계약서 등 법적 기록 보존 (근로기준법 제42조)
    // attendance·schedule_change_requests·employment_contracts 완전 보존
    // [POSTING-AUTH-44] 삭제 결정은 권한 판정과 같은 커밋이다 — 회수가 먼저 커밋되면 공고는 그대로다.
    try {
      await db.runTransaction(async (txDelTo) => {
        await authorizeBusinessInTx(txDelTo, callerUid, businessId, {perm: "canManageTo"});
        // [POSTING-RACE-46 · SERVER-MERGE-1] 공고 문서를 먼저 읽는다. 지원 writer 는 같은 트랜잭션에서 이 문서를 읽고(삭제 확인)
        //   쓰므로(대기 수) 두 트랜잭션이 이 문서로 직렬화된다. 그 뒤 다시 조회해, 정리 조회 이후에 커밋된
        //   활성 지원서가 있으면 삭제하지 않는다(관계 0 계약 — 새 자동취소·알림을 만들지 않는다).
        //   DEV 11-01 배포(c47/deploy/P2race · lib 3c84d4d9)의 변경을 옮겼다.
        await txDelTo.get(db.collection("tos").doc(toId));
        const lateInTx = await txDelTo.get(db.collection("applications")
          .where("toId", "==", toId)
          .where("businessId", "==", businessId));
        if (lateInTx.docs.some((d) => ACTIVE_STATUSES.includes((d.get("status") as string) ?? "") &&
          !preservedAppIds.has(d.id))) {
          throw new HttpsError("failed-precondition", postingRelationBlockMessage("APPLICATION_EXISTS"),
            {code: "RELATION_AFTER_CHECK"});
        }
        txDelTo.update(db.collection("tos").doc(toId), {
          isDeleted: true,
          deletedAt: admin.firestore.FieldValue.serverTimestamp(),
          isPublished: false,
          // [CAPACITY-STAGE1] 소프트 삭제 시 파생 인덱스 키 제거
          // admin-total capacity query에서 삭제된 TO가 집계되지 않도록 보장
          postingCapacityScopeKey: admin.firestore.FieldValue.delete(),
        });
      });
    } catch (e) {
      srvRethrowPartialDenied(e, {lateApplicationsCleaned: notifyTargets.length});
    }

    // 3. 알림 — [판정296 정책 P5] 취소 거래가 만든 영속 작업(notification_jobs)이 보낸다. 커밋 뒤 fire-and-forget 0.
    void notifyTargets;

    return {success: true};
  }
);

// ═══════════════════════════════════════════════════════════
// 🔒 callableCloseTOManually — TO 수동 마감 CF
// ═══════════════════════════════════════════════════════════
/**
 * Trust Boundary Charter:
 *   - closedBy: 서버에서 request.auth.uid 사용 → 클라이언트 위조 불가 [M-2]
 *   - AUTO_CANCELED 법적 상태 전이: CF Admin SDK 전용 (rules bypass) [Charter]
 *
 * Input:  { toId: string }
 * Output: { success: true }
 *   기존 지원서(CONFIRMED/PENDING/CONTRACT_PENDING)는 변경하지 않음 — 신규 지원만 차단
 */
export const callableCloseTOManually = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {toId} = request.data as {toId?: string};
    if (!toId || typeof toId !== "string" || toId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }

    // 1. TO 조회 및 권한 검증
    const toSnap = await db.collection("tos").doc(toId).get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;
    const businessId = toData.businessId as string | undefined;
    if (!businessId) throw new HttpsError("internal", "businessId 누락");

    // [PERM-TO-03] 서브어드민 canManageTo 세부 권한 검증 — callableCloseSlots·callableDeleteSlots와 대칭
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-43]

    // [CLOSETO-FIX] 트랜잭션 + status 화이트리스트 + isPublished 해제
    // MEDIUM-5: TOCTOU 방지, MEDIUM-6: DRAFT/CLOSED 상태 마감 차단, MEDIUM-7: 쿼터 점유 해제
    const CLOSABLE_STATUSES = ["ACTIVE", "FULL", "SCHEDULED"];
    await db.runTransaction(async (tx) => {
      await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-43] 회수가 먼저 커밋되면 거절
      const freshSnap = await tx.get(db.collection("tos").doc(toId));
      if (!freshSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
      const freshData = freshSnap.data()!;

      if (freshData.isManualClosed === true) {
        throw new HttpsError("already-exists", "이미 수동 마감된 공고입니다.");
      }
      const freshStatus = freshData.status as string | undefined;
      if (freshStatus && !CLOSABLE_STATUSES.includes(freshStatus)) {
        throw new HttpsError("failed-precondition", `마감 불가 상태입니다: ${freshStatus}`);
      }

      tx.update(db.collection("tos").doc(toId), {
        isManualClosed: true,
        closedAt: admin.firestore.FieldValue.serverTimestamp(),
        closedBy: callerUid,
        status: "CLOSED",
        isPublished: false,
        statusUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });

    // 3. 기존 지원서는 변경하지 않음 — 마감은 신규 지원만 차단
    // CONFIRMED(확정) 근로자는 출퇴근 진행 중이므로 절대 취소 불가.
    // PENDING/CONTRACT_PENDING도 유지 — 관리자가 직접 처리.
    // TO.isManualClosed=true → 클라이언트에서 새 지원 버튼 비활성화로 신규 차단.

    console.log(`✅ [closeTOManually] TO ${toId} 마감 완료 (기존 지원서 유지)`);
    return {success: true};
  }
);
