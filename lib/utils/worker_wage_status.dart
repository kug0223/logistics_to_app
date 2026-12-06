import 'package:flutter/material.dart';

import '../models/core/attendance_model.dart';
import '../presentation/presentation.dart';
import '../time/time.dart';

/// 근로자에게 보이는 근무 한 건의 **지급 상태** — 월 근무 내역 행과 급여 상세가 같은 판정을 쓰게 하는 한 벌.
///
///   판정 순서:
///     transferred      → 이체 처리 완료(관리자가 앱에서 이체 처리)
///     NO_SHOW / 결근   → 노쇼 처리됨 / 결근 처리됨 — 금액이 아니라 **근태 상태**로 판정한다
///                        (노쇼로 0원이 된 근무도 급여 단계는 confirmed 라 '지급 예정'으로 보이면 안 된다)
///     confirmed        → 계좌 재확인 필요면 '지급정보 확인 필요'(이체가 막힌 건을 '지급 예정'이라 하지 않는다),
///                        아니면 '지급 예정'
///     calculated       → '정산 중'(관리자 확정 전 — 금액 없이 중립)
///     그 밖            → null(호출부가 근무 단계 문구를 정한다)
///   문구·색은 표시 공통 표(급여 근로자 표 · 근태 표)에서 온다.
class WorkerWageStatus {
  WorkerWageStatus._();

  static ({String label, Color color})? of(AttendanceModel att) {
    final wage = StatusPresentations.ofWage(att.wageStatus, audience: StatusAudience.worker);
    // [R6-B J31 · A7 §5-13] 이체 = 급여 표 '이체 완료'('이체 처리 완료' → 표 이름).
    if (att.wageStatus == AttendanceModel.wageTransferred) return (label: wage.label, color: wage.fg);
    // presentation-ok: 지급 문맥 문장('노쇼/결근 처리됨' · A7_design §4) — 상태 이름·색은 근태 표
    if (att.status == AttendanceModel.statusNoShow || att.status == AttendanceModel.statusAbsent) {
      final p = StatusPresentations.ofAttendance(att.status);
      return (label: '${p.label} 처리됨', color: p.fg);
    }
    // [P2-귀책] 출근 확인 필요 — 급여 미확정 · 지급 예정으로 말하지 않는다(상태 이름·색 = 근태 표).
    if (att.status == AttendanceModel.statusNoShowReview) {
      final p = StatusPresentations.ofAttendance(att.status);
      return (label: p.label, color: p.fg);
    }
    // presentation-ok: 지급정보 준비 안내 문장(표의 상태 이름이 아님)
    if (att.wageStatus == AttendanceModel.wageConfirmed && att.wageAccountReviewRequired == true) {
      return (label: '지급정보 확인 필요', color: StatusTone.warning.colors.solid);
    }
    // [12-06 감사8 F8] 중간정산으로 묶인 건은 정기 지급일에 나가지 않는다 — '지급 예정'(정기 예정일)으로 말하지 않는다.
    // presentation-ok: 지급 경로 안내 문장(표의 상태 이름이 아님)
    if (att.wageStatus == AttendanceModel.wageConfirmed && (att.activeInterimSettlementId ?? '').isNotEmpty) {
      return (label: '중간정산 진행 중', color: StatusTone.scheduled.colors.solid);
    }
    switch (att.wageStatus) {
      case AttendanceModel.wageConfirmed:
      case AttendanceModel.wageCalculated:
        return (label: wage.label, color: wage.fg);
      default:
        return null;
    }
  }

  /// 지급 예정일을 보여 줄 건인가 — 확정됐고 아직 이체 전이며, 노쇼·결근이 아닌 건.
  ///
  ///   이체가 끝난 건에 "예정"을 다시 말하지 않는다. 노쇼·결근은 지급할 돈이 아니다.
  static bool showsDueDate(AttendanceModel att) =>
      att.paymentDueDate != null &&
      att.wageStatus == AttendanceModel.wageConfirmed &&
      (att.activeInterimSettlementId ?? '').isEmpty && // [12-06 감사8 F8] 중간정산 건은 정기 예정일이 지급일이 아니다
      att.status != AttendanceModel.statusNoShow &&
      att.status != AttendanceModel.statusAbsent;

  /// 지급 예정일 표기 — 예: '10월 18일(일)'.
  ///
  ///   서버(`srvCalculatePaymentDueDate`)는 KST 달력일의 UTC 자정을 쓴다(UTC 00:00 = KST 09:00, 같은 날).
  ///   연체 판정(`PaymentDueDateCalculator`)도 KST 달력일로 읽으므로 화면과 판정이 같은 날을 가리킨다.
  static String dueDateLabel(DateTime paymentDueDate) {
    final d = Kst.dayOf(paymentDueDate);
    return '${d.month}월 ${d.day}일(${Kst.weekdayKo(paymentDueDate)})';
  }
}
