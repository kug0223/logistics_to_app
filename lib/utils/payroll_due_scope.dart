import 'package:flutter/foundation.dart';

import '../models/core/attendance_model.dart';
import '../time/time.dart';
import 'payment_due_date_calculator.dart';

/// "오늘(KST)까지 지급 예정인 미이체" — 급여 탭 배너 숫자와 누르면 열리는 목록이 같은 조건을 쓰게 하는 한 벌.
///
///   배너는 `지급 예정일이 오늘 이하인 확정 급여 N건` 이라고 말한다. 숫자와 도착 목록이 다른 조건이면
///   기한이 지난 건이 목록에서 빠져 '2건 → 0명'이 된다. 그래서 **같은 조회 결과에 같은 조건**을 건다:
///     · 지급 대상(`isPayableForTransfer` — 확정이고, 노쇼·결근 0원이 아님)
///     · 지급 예정일이 있고, 그 KST 날짜가 오늘 KST 날짜 이하
///   지급 예정일이 없는 건·이체 완료 건·미래 예정 건은 들어가지 않는다.
///   관리자 홈의 `전체 미이체`(미래 예정 포함)는 이 조건을 쓰지 않는다.
abstract final class PayrollDueScope {
  @visibleForTesting
  static DateTime Function()? debugNow;

  /// 판정 기준 시각. 시험은 [debugNow] 로 KST 자정 전후를 고정한다(없으면 앱 시계).
  static DateTime now() => debugNow?.call() ?? AppClock.now();

  static bool isDueByToday(AttendanceModel r, DateTime now) =>
      r.isPayableForTransfer &&
      PaymentDueDateCalculator.isDueOnOrBefore(r.paymentDueDate, reference: now);

  static List<AttendanceModel> dueByToday(
          Iterable<AttendanceModel> records, DateTime now) =>
      records.where((r) => isDueByToday(r, now)).toList();
}
