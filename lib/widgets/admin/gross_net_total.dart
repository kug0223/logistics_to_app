import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/settled_pay_sum.dart';
import '../common/amount_text.dart';

/// [LABOR1 · 대표 12-08 "총인건비는 세전 세후 둘다"] 관리자 비용 합계의 세전·실수령 두 줄 — 화면마다 따로 그리지 않는다.
///
///   세전  1,234,000원
///   실수령 1,100,000원
///   세전 부분합 · 확인 필요 2건   ← 일부 누락일 때만
///
///   각 줄은 Wrap(라벨, 금액) — 좁은 폭·큰 글자에서 금액이 라벨 아래로 내려가고, 금액은 쉼표 뒤에서만 줄을 바꾼다.
///   [unavailable] 이면 두 줄 모두 '확인 불가'(읽기 실패·권한 없음을 0 으로 말하지 않는다).
class GrossNetTotal extends StatelessWidget {
  const GrossNetTotal({
    super.key,
    required this.sum,
    required this.format,
    required this.amountStyle,
    this.labelStyle,
    this.unavailable = false,
    this.alignEnd = false,
    this.netAmountStyle,
  });

  final SettledPaySum sum;
  final String Function(int) format;
  final TextStyle amountStyle;

  /// 실수령 줄 금액 글꼴(없으면 [amountStyle]).
  final TextStyle? netAmountStyle;
  final TextStyle? labelStyle;
  final bool unavailable;
  final bool alignEnd;

  static const String unavailableText = '확인 불가';

  @override
  Widget build(BuildContext context) {
    final label = labelStyle ?? ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary);
    final note = ResponsiveHelper.tinyStyle(context, color: AppColors.warningDark, fontWeight: FontWeight.w600);
    final grossNote = unavailable ? null : sum.grossNote;
    final netNote = unavailable ? null : sum.netNote;
    return Column(
      crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _row(context, SettledPaySum.grossLabel, unavailable ? unavailableText : sum.grossText(format), label, amountStyle),
        _row(context, SettledPaySum.netLabel, unavailable ? unavailableText : sum.netText(format), label,
            netAmountStyle ?? amountStyle),
        if (grossNote != null) Text(grossNote, textAlign: alignEnd ? TextAlign.end : TextAlign.start, style: note),
        if (netNote != null) Text(netNote, textAlign: alignEnd ? TextAlign.end : TextAlign.start, style: note),
      ],
    );
  }

  Widget _row(BuildContext context, String name, String amount, TextStyle label, TextStyle style) => Wrap(
        key: ValueKey('gross-net-$name'),
        alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: ResponsiveHelper.spacing(context, 6),
        children: [
          Text(name, style: label),
          AmountText(amount, style: style, textAlign: alignEnd ? TextAlign.end : TextAlign.start),
        ],
      );
}
