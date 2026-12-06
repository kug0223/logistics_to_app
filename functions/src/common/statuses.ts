// common/statuses.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).

// 확정 상태 그룹 (CONFIRMED + CONTRACT_PENDING 동일 처리)
const CONFIRMED_STATUSES = ["CONFIRMED", "CONTRACT_PENDING"];

// ═══════════════════════════════════════════════════════════
// [R5.3E.1] 실제 근무 개시 경계 — 단일 정의
//
//   확정을 되돌리는 writer가 여럿이다(확정취소·리컨펌 거절·계약 무효화·
//   좌석 반납). 그 중 어느 것도 "이 사람이 이미 근무했는가"를 서버에서
//   묻지 않았다. 화면은 물었다 — attendance_firestore.loadHasWorkedMap이
//   그 판정을 갖고 있고 확정취소 버튼을 숨긴다. 그래서 막혀 있는 것처럼
//   보였지만, 같은 callable을 직접 부르면 이미 출근한 사람의 확정이
//   취소되고 좌석이 반납된다. UI가 숨기는 것은 authority가 아니다.
//
//   판정은 attendance row의 존재가 아니다. row는 NO_SHOW로도 만들어지고
//   absent로도 남는다 — 둘 다 "근무하지 않았다"는 기록이다. 순서가 중요하다:
//     1) status가 absent/NO_SHOW면 실근무 아님 (다른 무엇을 보기 전에)
//     2) checkIn이 있으면 실근무 시작
//     3) wageStatus가 calculated/confirmed/transferred면 실근무 (정산 개시)
//
//   1번이 2·3번보다 먼저다. callableBatchSetNoShow가 NO_SHOW에
//   wageStatus:"confirmed" + finalWage:0을 쓰기 때문이다. 순서를 바꾸면
//   모든 NO_SHOW가 "근무함"으로 판정되어 R5.1 대체충원 경로가 통째로
//   막힌다. 화면 쪽 사본(loadHasWorkedMap)은 status를 checkIn에만 걸고
//   wageConfirmed를 OR로 두므로 NO_SHOW를 "근무함"으로 본다 — 버튼을
//   더 숨기는 쪽이라 화면에서는 안전하지만, 서버 권위 판정으로는 틀렸다.
//
//   키는 applicationId다. 화면 사본의 키는 uid+날짜여서, 같은 날 같은
//   사업장에서 두 건을 가진 사람은 한 건만 근무해도 두 건 다 잠긴다.
// ═══════════════════════════════════════════════════════════

/** attendance.status 중 "근무하지 않았다"는 뜻의 terminal 기록. */
//   [P2-귀책 12-05] NO_SHOW_REVIEW(사업주 원인 의심 · 확인 필요)도 근무하지 않은 기록이다(급여 미확정 · 벌점 0).
const ATTENDANCE_NON_WORK_STATUSES = ["absent", "NO_SHOW", "NO_SHOW_REVIEW"];

/** 정산이 개시된 wageStatus — 이후 일반 확정취소는 허용하지 않는다. */
const WAGE_SETTLEMENT_STARTED_STATUSES = ["calculated", "confirmed", "transferred"];
const SRV_UNSIGNED_CONTRACT_STATUSES = ["pending_employer", "pending_worker", "draft"];

/** 검토 대상이 될 수 있는 지원 상태 — 직접 지원과 초대 모두. */
const APPLICANT_REVIEW_STATUSES = ["PENDING", "INVITED"];

/**
 * [12-06 핵심 흐름 점검] 관리자 확정·승인(→ CONTRACT_PENDING)으로 들어갈 수 있는 지원 상태 — 허용 목록.
 *   초대(INVITED)는 근로자 수락(callableAcceptTOInvitation)으로만 확정된다 · 만료(EXPIRED)·종료 상태는 확정 대상이 아니다.
 *   확정(confirm_application)과 승인 검토(confirm) 두 경로가 같은 목록을 쓴다(금지 목록 방식 금지 — 새 상태가 생겨도 열리지 않는다).
 */
const CONFIRMABLE_APPLICATION_STATUSES = ["PENDING"];

/**
 * [12-06] 확정 두 번째 쓰기(batch2: 이력·종료일·알림 작업) 미완료 표지 — 확정 트랜잭션이 true 로 쓰고 batch2 가 지운다.
 *   CONTRACT_PENDING 재호출은 이 표지가 있을 때만 batch2 재시도·실패 복구를 한다.
 *   (표지 없는 CONTRACT_PENDING = 이미 끝난 확정 또는 다른 경로(승인·초대 수락·재배치) → 멱등 성공 · 되돌리기 0)
 */
const CONFIRM_FINALIZE_PENDING_FIELD = "confirmFinalizePending";

/**
 * [12-06 같은 유형 점검] 관리자 지원 거절(callableRejectApplication → REJECTED)이 받는 상태 — 허용 목록.
 *   초대(INVITED)는 초대 취소 경로가 따로 있다(거절하면 초대 때 올린 대기 카운터가 남았다) · 만료·종료는 거절 대상 아님.
 */
const REJECTABLE_APPLICATION_STATUSES = ["PENDING"];

// ═══════════════════════════════════════════════════════════
// 📋 Review eligibility — canonical contract
// ═══════════════════════════════════════════════════════════
//
// [SYSTEM-INTEGRATION-R0.2] 근무 리뷰와 출결(reliability)은 다른 것이다.
//
//   실제 근무 경험      → quality / work review
//   NO_SHOW · 결근 · 취소 → attendance / reliability event
//
// 이전에는 emitter 둘이 서로 다른 정책을 실행했다. attendance trigger는
// NO_SHOW/absent를 제외했지만, scheduler는 `application.status ∈
// CONFIRMED_STATUSES + workDate 경과`만 보고 생성했다. NO_SHOW는 attendance
// 문서에 기록되고 application.status는 CONFIRMED로 남으므로, 근무하지 않은
// 사람에 대해 다음날 자정 scheduler가 사업자·지원자 양쪽에 `리뷰를
// 남겨주세요`를 보냈다. trigger가 "만들지 않기로 한" 결정을 scheduler가
// 사후에 덮어쓴 것이다.
//
// 이제 두 emitter가 같은 helper를 쓴다. scheduler는 두 번째 정책 엔진이
// 아니라 **trigger 누락분 복구**만 담당한다.

/** 실제로 근무가 일어난 attendance status (canonical). */
const ACTUAL_WORK_STATUSES = ["present", "late", "early_leave"];

/** 근태가 확정된 wageStatus (canonical — srvHomeUnclosed 마감 조건과 동일). */
const FINALIZED_WAGE_STATUSES = ["confirmed", "transferred"];

// ─── 계약 의무 canonical ─────────────────────────────────────────────────────
//
// [PREDEVICE-CONTRACT-OBLIGATION]
//   Application commitment state ≠ Contract lifecycle state.
//   좌석을 확정받은 사람(CONTRACT_PENDING 또는 CONFIRMED)은 근로계약서를
//   받아야 한다. 어떤 경로로 그 좌석에 도달했는지는 상관없다 — 지원 승인이든
//   초대 수락이든 자동연장이든 의무는 같다. 그래서 status 하나로 판단하지 않고
//   "좌석 있음 + 아직 유효한 계약서가 발송되지 않음"으로 판단한다.
//
//   이전 구현은 status === "CONTRACT_PENDING"만 셌다. callableAcceptTOInvitation은
//   INVITED → CONFIRMED로 바로 가므로, 초대를 수락한 근로자는 계약서 없이
//   확정되고도 홈에도 계약 관리 화면에도 나타나지 않았다.

/** 좌석을 차지하는(= 계약서를 받아야 하는) application 상태. */
const CONTRACT_SEAT_STATUSES = ["CONTRACT_PENDING", "CONFIRMED"];

/** 고용관계가 이미 끝나 계약서 발송이 더 이상 행동이 아닌 경우. */
const CONTRACT_ENDED_STATUSES = ["APPROVED", "AUTO_APPROVED"];

/**
 * [NOSHOW-CONTRACT-GUARD] 단기 근무일의 근태가 **노쇼·결근**이면 계약서를 보내지 않는다.
 *
 *   DEV 실측(10-20): 관리자 미발송 7건 중 6건이 지난 NO_SHOW 근무였다.
 *   발행 자격(srvAppEligibleForContractIssue)은 지원서만 보고 근태를 보지
 *   않았다 — 일하지 않은 근무일에 근로계약서를 권하고, 누르면 실제로 만들었다.
 *
 *   근태는 **그 지원서·그 근무일에 정확히 대응하는 문서 하나**만 본다 —
 *   `attendance/{appId}_{KST yyyyMMdd}`(노쇼·결근 writer 가 쓰는 결정적 id),
 *   그리고 문서의 applicationId 가 같은 지원서일 때만.
 *     · 근태가 없는 지난 근무는 막지 않는다 — 출근 누락이어도 실제로 일했을 수 있고
 *       사후 계약 교부 대상이다.
 *     · 장기 근무는 막지 않는다 — 하루의 노쇼가 계약 전체를 없애지 않는다.
 *     · 이미 보낸 계약·과거 원장은 건드리지 않는다(판정만 한다).
 *
 *   홈 집계·미발송 목록(srvNeedsContractIssue)과 발행 callable 이 같은 한 벌을 쓴다.
 */
const CONTRACT_BLOCKING_ATTENDANCE_STATUSES = ["NO_SHOW", "absent"];

// [12-06 상태 목록 공통화] 여러 파일에 같은 값으로 적혀 있던 지원 상태 묶음 — 이름 하나로.
/** 끝난 지원(취소·자동취소·거절) — 같은 자리 재지원 시 재활성화 · 미서명 계약 정리 대상. */
const ENDED_APPLICATION_STATUSES = ["CANCELED", "AUTO_CANCELED", "REJECTED"];
/** 끝난 지원 + 만료(초대·제안) — 재배치 원본 비활성 · 제안 대상 문서 재사용 판정. */
const ENDED_OR_EXPIRED_APPLICATION_STATUSES = [...ENDED_APPLICATION_STATUSES, "EXPIRED"];
/** applications.status 의 모든 값 — 조회 인자 허용 목록. */
const ALL_APPLICATION_STATUSES = [
  "PENDING", "CONTRACT_PENDING", "CONFIRMED", "REJECTED", "CANCELED", "AUTO_CANCELED", "INVITED", "EXPIRED",
];
/** 퇴사(resignStatus)·계약 해지(terminationStatus) 요청 상태의 모든 값 — 조회 인자 허용 목록. */
const RESIGN_REQUEST_STATUSES = ["PENDING", "APPROVED", "REJECTED", "AUTO_APPROVED"];

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  CONFIRMED_STATUSES,
  ATTENDANCE_NON_WORK_STATUSES,
  WAGE_SETTLEMENT_STARTED_STATUSES,
  SRV_UNSIGNED_CONTRACT_STATUSES,
  APPLICANT_REVIEW_STATUSES,
  CONFIRMABLE_APPLICATION_STATUSES,
  CONFIRM_FINALIZE_PENDING_FIELD,
  REJECTABLE_APPLICATION_STATUSES,
  ACTUAL_WORK_STATUSES,
  FINALIZED_WAGE_STATUSES,
  CONTRACT_SEAT_STATUSES,
  CONTRACT_ENDED_STATUSES,
  CONTRACT_BLOCKING_ATTENDANCE_STATUSES,
  ENDED_APPLICATION_STATUSES,
  ENDED_OR_EXPIRED_APPLICATION_STATUSES,
  ALL_APPLICATION_STATUSES,
  RESIGN_REQUEST_STATUSES,
};
