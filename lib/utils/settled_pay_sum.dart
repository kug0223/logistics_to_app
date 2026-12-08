import '../models/core/attendance_model.dart';

/// [LABOR1 · 대표 12-08 "총인건비는 세전 세후 둘다"] 확정 급여 **세전·실수령 합** — 관리자 비용 합계 자리의 하나뿐인 식.
///
///   건별 세전 = [AttendanceModel.settledGross](wageDetail.totalAmount · 숫자로 있을 때만 · 노쇼/결근 0원 = 0).
///   건별 실수령 = [AttendanceModel.settledNet](effectiveNetWage → 옛 확정 finalWage).
///   모집단 = 확정(마감·이체 완료 = [AttendanceModel.isWageSettled]). 확정 전 건은 세지 않는다.
///   금액이 없는 건은 0 으로 더하지 않고 누락 건수로 센다 — 화면은 '확인 필요'·'부분합 · 확인 필요 N건'.
///   net 으로 gross 를 만들지 않는다(B7). 사업주 부담 보험료는 계산하지 않는다(LABOR1 Q1).
///   이체 실행값·export 검증을 대신하지 않는다 — 이체 쪽 표시 합은 SettledNetSum 그대로.
class SettledPaySum {
  /// 확정 건수(금액 유무와 무관).
  final int count;

  /// 금액을 아는 확정 건의 실수령 합 · 실수령 누락 건수.
  final int netKnown;
  final int netMissing;

  /// 금액을 아는 확정 건의 세전 합. null = 세전 합 자체를 모름(세전 필드가 없는 옛 서버 요약 문서).
  final int? grossKnown;

  /// 세전 누락 건수.
  final int grossMissing;

  const SettledPaySum({
    required this.count,
    required this.netKnown,
    this.netMissing = 0,
    required this.grossKnown,
    this.grossMissing = 0,
  });

  static const SettledPaySum empty = SettledPaySum(count: 0, netKnown: 0, grossKnown: 0);

  factory SettledPaySum.of(Iterable<AttendanceModel> records) {
    var count = 0, net = 0, netMissing = 0, gross = 0, grossMissing = 0;
    for (final r in records) {
      if (!r.isWageSettled) continue;
      count++;
      final n = r.settledNet;
      if (n == null) {
        netMissing++;
      } else {
        net += n;
      }
      final g = r.settledGross;
      if (g == null) {
        grossMissing++;
      } else {
        gross += g;
      }
    }
    return SettledPaySum(count: count, netKnown: net, netMissing: netMissing, grossKnown: gross, grossMissing: grossMissing);
  }

  /// 서버 급여 요약(payroll_summaries) — `totalGross` 가 없는 옛 문서면 [grossTotal] null → 세전 '확인 필요'(0 아님).
  factory SettledPaySum.fromSummary({
    required int count,
    required int netTotal,
    required int? grossTotal,
    int grossMissing = 0,
  }) =>
      SettledPaySum(count: count, netKnown: netTotal, grossKnown: grossTotal, grossMissing: grossMissing);

  /// 금액 칸 글 — 확정 0건 '-' · 전부 모름 '확인 필요' · 알려진 0 '0원' · 그 밖 [format].
  static String amountText({
    required int? known,
    required int missing,
    required int count,
    required String Function(int) format,
  }) {
    if (count == 0) return '-';
    if (known == null || missing >= count) return missingAmountLabel;
    if (known == 0) return '0원';
    return format(known);
  }

  String grossText(String Function(int) format) =>
      amountText(known: grossKnown, missing: grossMissing, count: count, format: format);

  String netText(String Function(int) format) =>
      amountText(known: netKnown, missing: netMissing, count: count, format: format);

  /// 부분합 안내 — 일부만 모를 때만(전부 모르면 금액 칸이 이미 '확인 필요'다).
  String? get grossNote => (grossKnown != null && grossMissing > 0 && grossMissing < count)
      ? '$grossLabel 부분합 · 확인 필요 $grossMissing건'
      : null;
  String? get netNote =>
      (netMissing > 0 && netMissing < count) ? '$netLabel 부분합 · 확인 필요 $netMissing건' : null;

  static const String grossLabel = '세전';
  static const String netLabel = '실수령';
  static const String missingAmountLabel = '확인 필요';
}
