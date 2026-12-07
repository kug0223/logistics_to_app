import '../models/core/attendance_model.dart';

/// [B7 공용 계약 · 개념 지도 판정 §1 · 2026-12-07] 확정 급여 실수령 **합** — 금액 누락을 0 으로 숨기지 않는다.
///
///   건별 금액은 [AttendanceModel.settledNet] 하나다(알려진 wageDetail 실수령 → 옛 확정 기록 finalWage).
///   확정([AttendanceModel.isWageSettled])인데 금액이 없으면 [missing] 으로 세고 [known] 에 더하지 않는다 —
///   화면은 '확인 필요 N건 · 부분합'을 붙인다. net 으로 gross 를 만들지 않는다. 확정 전 건은 세지 않는다.
///   표시용이다 — 이체/export 의 내역·계좌·권한 검증(transfer_export_plan 의 dataError 등)을 대신하지 않는다.
class SettledNetSum {
  /// 금액을 아는 확정 건의 실수령 합.
  final int known;

  /// 확정인데 금액이 없는 건수.
  final int missing;

  const SettledNetSum._(this.known, this.missing);

  factory SettledNetSum.of(Iterable<AttendanceModel> records) {
    var known = 0;
    var missing = 0;
    for (final r in records) {
      if (!r.isWageSettled) continue;
      final n = r.settledNet;
      if (n == null) {
        missing++;
      } else {
        known += n;
      }
    }
    return SettledNetSum._(known, missing);
  }

  /// 금액 누락이 있어 [known] 이 부분합인가.
  bool get isPartial => missing > 0;

  /// 누락 안내 — 없으면 null.
  String? get missingNote => missing > 0 ? '부분합 · 확인 필요 $missing건' : null;

  /// 건별 금액 표기 — 확정인데 금액이 없으면 '확인 필요'.
  static const String missingAmountLabel = '확인 필요';
}
