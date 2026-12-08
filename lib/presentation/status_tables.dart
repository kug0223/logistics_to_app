// [A7 표시 공통 · 2026-12-03] 도메인별 상태 → 표시 표. **상태 문구·색·아이콘은 여기에만 쓴다.**
//
//   정본 고르는 기준(A7_design.md §3): ① 이미 정해진 판정(PP-STATUS-PAIR · PP-WORKERDETAIL · 디자인 기준 C3 ·
//   R8 계약 색 소유자) ② 그다음 앱에서 가장 많이 쓰는 말 ③ 같은 사건은 도메인이 달라도 같은 톤(거절·취소·만료 = neutral).
//   표의 값이 지금 화면과 다른 곳은 A7_design.md §5 '바뀌는 문구·색' 목록 — ③ 이전 때 판정 뒤 적용한다.
//   표에 없는 값은 [StatusPresentation.unknown]('확인 필요').
import 'package:flutter/material.dart';

import '../models/core/application_model.dart' show AppStatus, ApplicationModel;
import '../models/core/attendance_model.dart' show AttendanceModel;
import '../models/core/employment_contract_model.dart' show ContractStatus, ContractStatusX;
import '../models/core/id_card_access_request_model.dart' show IdCardAccessStatus;
import '../models/core/schedule_change_request_model.dart' show RequestStatus;
import '../models/core/to_model.dart' show TOStatus;
import '../utils/slot_status_util.dart' show SlotDisplayStatus;
import 'status_presentation.dart';

typedef _P = StatusPresentation;
typedef _T = StatusTone;

abstract final class StatusPresentations {
  // ───────────────────────── 행동 결과(상태 이름 아님) ─────────────────────────
  /// [12-07 U5 · J31] 근로자가 이미 지원서를 냈다는 **행동 결과** — 지원 버튼 자리·일자리 카드·공고 상세 관계 칩 공용.
  ///   상태 이름('대기 중')과 다른 말이며(판정 J31 보존), 색은 info(안내) 짝 한 벌 — 예전 화면마다 info · infoDark · infoDeep 로 갈렸다.
  static const StatusPresentation applied = _P('지원완료', _T.info, icon: Icons.check_circle_outline);

  // ───────────────────────── 지원(applications.status) ─────────────────────────

  /// 관리자 화면 기준. 근로자에게 다르게 말하는 값은 [applicationWorker].
  static const Map<String, StatusPresentation> application = {
    AppStatus.pending: _P('대기 중', _T.warning, short: '대기', icon: Icons.schedule),
    // R8(PP-WORKERDETAIL-COLOR): 관리자에겐 확정 뒤 서명만 남은 상태 — 확정 짝.
    AppStatus.contractPending: _P('계약 대기', _T.success, icon: Icons.assignment_outlined),
    AppStatus.confirmed: _P('확정', _T.success, icon: Icons.check_circle),
    AppStatus.rejected: _P('거절', _T.neutral, icon: Icons.cancel),
    AppStatus.canceled: _P('취소', _T.neutral, icon: Icons.remove_circle_outline),
    AppStatus.autoCanceled: _P('자동 취소', _T.neutral, icon: Icons.block),
    AppStatus.invited: _P('초대 중', _T.brand, icon: Icons.mail_outline),
    AppStatus.expired: _P('초대 만료', _T.neutral, short: '만료'),
  };

  /// 근로자 화면에서 관리자와 다르게 말하는 값(PP-STATUS-PAIR: 계약 진행 중·근무 초대 = brand).
  ///   [J34 · 판정 2026-12-04] 거절 = 근로자에겐 '지원 종료'(관리자 표는 '거절') · 같은 neutral 짝.
  static const Map<String, StatusPresentation> applicationWorker = {
    AppStatus.contractPending: _P('계약 진행 중', _T.brand, icon: Icons.assignment_outlined),
    AppStatus.rejected: _P('지원 종료', _T.neutral, icon: Icons.cancel),
    AppStatus.invited: _P('근무 초대', _T.brand, icon: Icons.mail_outline),
  };

  static StatusPresentation ofApplication(String? raw, {StatusAudience audience = StatusAudience.admin}) =>
      (audience == StatusAudience.worker ? applicationWorker[raw] : null) ??
      application[raw] ??
      StatusPresentation.unknown;

  /// [12-06 표시 E] 근로자에게 상태 값만으로는 정할 수 없는 맥락 이름 — 내 지원 · 공고 상세 · 어디서나 같은 판정.
  ///   ① 근무일 지난 계약 대기 = '계약 미완료'(서버 상태 그대로 · 이름만 사실대로)
  ///   ② 내가 거절한 초대(REJECTED + invitedAt) = '초대 거절'(거절당함으로 읽히지 않게)
  ///   ③ 제안 수락으로 접힌 지원 = '다른 업무로 확정됨'(취소 아님 · 판정은 isReassignedAway)
  ///   해당 없으면 null → [ofApplication](근로자 표).
  static StatusPresentation? workerApplicationContext(ApplicationModel app, DateTime now) {
    switch (app.status) {
      case AppStatus.contractPending:
        if (app.isContractPendingPastWorkAt(now)) return const _P('계약 미완료', _T.warning);
      case AppStatus.rejected:
        if (app.invitedAt != null) return const _P('초대 거절', _T.neutral);
      case AppStatus.autoCanceled:
        if (app.isReassignedAway) return const _P('다른 업무로 확정됨', _T.success);
    }
    return null;
  }

  /// 근로자 화면의 지원 상태 — 맥락 이름 먼저, 없으면 근로자 표.
  static StatusPresentation ofWorkerApplication(ApplicationModel app, DateTime now) =>
      workerApplicationContext(app, now) ?? ofApplication(app.status, audience: StatusAudience.worker);

  // ───────────────────────── 퇴사·계약 해지(resignStatus · terminationStatus) ─────────────────────────

  static const Map<String, StatusPresentation> resign = {
    AppStatus.pending: _P('퇴사 승인 대기 중', _T.warning, short: '승인 대기', icon: Icons.schedule),
    AppStatus.approved: _P('퇴사 승인됨', _T.success, short: '승인됨', icon: Icons.check_circle_outline),
    AppStatus.autoApproved: _P('퇴사 자동 승인됨', _T.success, short: '자동 승인', icon: Icons.check_circle_outline),
    AppStatus.rejected: _P('퇴사 요청 거절됨', _T.neutral, short: '거절됨', icon: Icons.cancel_outlined),
  };

  static StatusPresentation ofResign(String? raw) => resign[raw] ?? StatusPresentation.unknown;

  // ───────────────────────── 근태(attendance.status) ─────────────────────────

  /// 저장 값 6 + 화면 전용 '근태 확인 필요'. 모르는 값도 '근태 확인 필요'(결근으로 접지 않는다).
  static const Map<String, StatusPresentation> attendance = {
    AttendanceModel.statusPresent: _P('출근', _T.success),
    AttendanceModel.statusLate: _P('지각', _T.warning),
    AttendanceModel.statusEarlyLeave: _P('조퇴', _T.warning),
    AttendanceModel.statusAbsent: _P('결근', _T.error),
    AttendanceModel.statusNoShow: _P('노쇼', _T.error),
    AttendanceModel.statusMissedCheckout: _P('퇴근 미확인', _T.check),
    // [P2-귀책] 사업주 원인으로 출근이 막혔을 수 있는 근무 — 노쇼로 단정하지 않는다(확인 필요 purple 짝).
    AttendanceModel.statusNoShowReview: _P('출근 확인 필요', _T.check, short: '확인 필요', icon: Icons.help_outline),
    AttendanceModel.statusUnconfirmed: _P('근태 확인 필요', _T.check, short: '확인 필요', icon: Icons.help_outline),
  };

  static StatusPresentation ofAttendance(String? raw) =>
      attendance[raw] ?? attendance[AttendanceModel.statusUnconfirmed]!;

  /// [12-07 U4] 근로자에게 보이는 결과 문장 '노쇼 처리됨' · '결근 처리됨' — 홈 오늘 카드와 출퇴근 화면이 같은 말을 쓴다.
  static String attendanceOutcome(String raw) => '${ofAttendance(raw).label} 처리됨';

  // ───────────────────────── 급여 단계(attendance.wageStatus) ─────────────────────────

  /// 관리자 기준. [J4 · DEVICE6 감사 §4] calculated = '계산 완료'(근로자 비공개) · confirmed = '마감'(근로자 공개).
  ///   상태로 옮기는 작업 이름(급여 계산 · 계산 취소 · 마감 · 마감 취소)은 WageStageText.
  static const Map<String, StatusPresentation> wage = {
    AttendanceModel.wagePending: _P('미계산', _T.neutral),
    // PP-STATUS-PAIR: 정상 진행 = 중립.
    AttendanceModel.wageCalculated: _P('계산 완료', _T.neutral),
    AttendanceModel.wageConfirmed: _P('마감', _T.neutral), // [A7 P5] '마감' = 공고 마감과 같은 톤(같은 문구 = 같은 톤)
    AttendanceModel.wageTransferred: _P('이체 완료', _T.success),
  };

  /// 근로자 기준(P3 유지) — 계산 완료는 공개 전이라 '정산 중', 마감 = '지급 예정'(아직 받지 않은 돈).
  static const Map<String, StatusPresentation> wageWorker = {
    AttendanceModel.wageCalculated: _P('정산 중', _T.neutral),
    AttendanceModel.wageConfirmed: _P('지급 예정', _T.brand),
  };

  static StatusPresentation ofWage(String? raw, {StatusAudience audience = StatusAudience.admin}) =>
      (audience == StatusAudience.worker ? wageWorker[raw] : null) ?? wage[raw] ?? StatusPresentation.unknown;

  // ───────────────────────── 근로계약서(ContractStatus) ─────────────────────────

  /// 관리자 기준. 색은 R8 소유자(contract_status_visual.dart)와 같다 — 사업주 차례 warning · 근로자 차례 brand(진행 · 대표 12-04 J36).
  static const Map<ContractStatus, StatusPresentation> contract = {
    ContractStatus.pendingEmployer: _P('사업주 서명 대기', _T.warning, short: '관리자 서명', icon: Icons.draw_outlined),
    ContractStatus.pendingWorker: _P('근무자 서명 대기', _T.brand, short: '서명 대기', icon: Icons.draw_outlined),
    ContractStatus.completed: _P('계약 완료', _T.success, short: '완료', icon: Icons.task_alt_outlined),
    ContractStatus.voided: _P('무효', _T.neutral, icon: Icons.block_outlined),
  };

  /// 근로자 기준 — 내가 서명할 차례만 warning(PP-MYAPPLICATIONS · 실제 서명할 일).
  static const Map<ContractStatus, StatusPresentation> contractWorker = {
    ContractStatus.pendingEmployer: _P('계약서 준비 중', _T.brand, short: '준비 중'),
    ContractStatus.pendingWorker: _P('서명 필요', _T.warning, icon: Icons.draw_outlined),
  };

  static StatusPresentation ofContract(ContractStatus s, {StatusAudience audience = StatusAudience.admin}) =>
      (audience == StatusAudience.worker ? contractWorker[s] : null) ?? contract[s]!;

  /// 문자열 저장 값('pending_worker' 등) 입구 — 모르는 값은 '확인 필요'.
  static StatusPresentation ofContractRaw(String? raw, {StatusAudience audience = StatusAudience.admin}) {
    for (final s in ContractStatus.values) {
      if (s.value == raw) return ofContract(s, audience: audience);
    }
    return StatusPresentation.unknown;
  }

  // ───────────────────────── 공고(TOStatus · SlotDisplayStatus) ─────────────────────────

  /// 색 소유자 slot_status_badge.dart 와 같은 의미 — 모집 중 brand(진행 · 대표 12-04 J36) · 채움 success · 끝남 neutral · 예약 scheduled.
  static const Map<String, StatusPresentation> posting = {
    TOStatus.active: _P('모집중', _T.brand, icon: Icons.campaign),
    TOStatus.full: _P('모집 완료', _T.success, icon: Icons.check_circle),
    TOStatus.closed: _P('마감', _T.neutral, icon: Icons.lock),
    TOStatus.expired: _P('공고 만료', _T.neutral, icon: Icons.lock),
    TOStatus.scheduled: _P('예약 공개', _T.scheduled, icon: Icons.schedule),
    TOStatus.draft: _P('미공개', _T.neutral, icon: Icons.edit_note, outlined: true),
  };

  static StatusPresentation ofPosting(String? raw) => posting[raw] ?? StatusPresentation.unknown;

  static const Map<SlotDisplayStatus, String> _slotToPosting = {
    SlotDisplayStatus.draft: TOStatus.draft,
    SlotDisplayStatus.closed: TOStatus.closed,
    SlotDisplayStatus.scheduled: TOStatus.scheduled,
    SlotDisplayStatus.recruiting: TOStatus.active,
  };

  static StatusPresentation ofSlot(SlotDisplayStatus s) => posting[_slotToPosting[s]]!;

  // ───────────────────────── 신분증 열람 요청(IdCardAccessStatus) ─────────────────────────

  static const Map<IdCardAccessStatus, StatusPresentation> idCardAccess = {
    IdCardAccessStatus.pending: _P('승인 대기', _T.warning, icon: Icons.schedule),
    IdCardAccessStatus.approved: _P('승인됨', _T.success, icon: Icons.check_circle_outline),
    IdCardAccessStatus.rejected: _P('거절됨', _T.neutral),
    IdCardAccessStatus.expired: _P('만료됨', _T.neutral),
    IdCardAccessStatus.revoked: _P('열람 권한 폐기됨', _T.neutral, short: '폐기됨'),
  };

  static StatusPresentation ofIdCardAccess(IdCardAccessStatus s) => idCardAccess[s]!;

  // ───────────────────────── 일정 변경 요청(RequestStatus) ─────────────────────────

  static const Map<RequestStatus, StatusPresentation> scheduleRequest = {
    RequestStatus.PENDING: _P('대기 중', _T.warning, short: '대기'),
    RequestStatus.APPROVED: _P('승인됨', _T.success),
    RequestStatus.REJECTED: _P('거절됨', _T.neutral),
    RequestStatus.CANCELED: _P('취소됨', _T.neutral),
  };

  static StatusPresentation ofScheduleRequest(RequestStatus s) => scheduleRequest[s]!;
}
