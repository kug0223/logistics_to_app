// lib/screens/business_admin/widgets/today_scope_sheet.dart
//
// [BUNDLE1 · 다중 사업장] 관리자 홈 `오늘의 근무` → `업무별 현황` / `근무자 명단` 범위 시트.
//
//   카드 숫자는 **전체 사업장 합계**다. 상세 다이얼로그는 한 번에 한 사업장을 보이므로, 여러 사업장이면 먼저
//   같은 D·같은 원천의 사업장별 숫자와 합계(= 카드 숫자)를 보이고, 고른 사업장으로 연다.
//   숫자는 호출부(홈)가 이미 가진 값만 쓴다 — 이 시트는 새 조회·판정을 하지 않는다.
//   못 읽은 사업장은 0 으로 말하지 않고 '확인하지 못했어요'라고 한다.
import 'package:flutter/material.dart';

import '../../../theme/app_colors.dart';
import '../../../theme/app_text_styles.dart';
import '../../../theme/concept_tokens.dart';
import '../../../utils/text_layout.dart';

class TodayScopeRow {
  const TodayScopeRow({required this.businessId, required this.name, this.detail});
  final String businessId;
  final String name;

  /// 그 사업장 숫자 한 줄. null = 확인하지 못함(0 아님).
  final String? detail;
}

class TodayScopeSheet extends StatelessWidget {
  const TodayScopeSheet({
    super.key,
    required this.title,
    required this.scope,
    required this.total,
    required this.rows,
    this.partial = false,
  });

  final String title;

  /// `{M월 D일} · {HH:mm} 기준 · 전체 {n}개 사업장`
  final String scope;

  /// 합계 한 줄(= 카드 숫자). null = 합계를 확인하지 못함.
  final String? total;
  final List<TodayScopeRow> rows;

  /// 일부 사업장을 못 읽어 합계가 조회된 곳 기준이다.
  final bool partial;

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.sizeOf(context).height * 0.8;
    final totalText = total == null
        ? '합계를 확인하지 못했어요'
        : partial
            ? '조회된 사업장 합계 · $total'
            : '합계 · $total';
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxH),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          key: const ValueKey('today-scope-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(TextLayout.keepWords(title), semanticsLabel: title, style: AppTextStyles.roleSection()),
            const SizedBox(height: 4),
            Text(TextLayout.phrases(scope), semanticsLabel: scope, style: AppTextStyles.roleSupport()),
            const SizedBox(height: 12),
            Semantics(
              key: const ValueKey('today-scope-total'),
              container: true,
              label: totalText,
              excludeSemantics: true,
              child: Text(TextLayout.phrases(totalText), style: AppTextStyles.roleCardTitle()),
            ),
            const SizedBox(height: 4),
            Text(TextLayout.keepWords('사업장을 고르면 그 사업장 상세가 열려요'),
                style: AppTextStyles.roleSupport()),
            const SizedBox(height: 8),
            const Divider(height: 1, color: AppColors.conceptDivider),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: rows.length,
                separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.conceptDivider),
                itemBuilder: (context, i) {
                  final r = rows[i];
                  final detail = r.detail ?? '확인하지 못했어요';
                  void pick() => Navigator.of(context).pop(r.businessId);
                  return Semantics(
                    key: ValueKey('today-scope-row-${r.businessId}'),
                    container: true,
                    button: true,
                    label: '${r.name}, $detail',
                    excludeSemantics: true,
                    onTap: pick,
                    child: InkWell(
                      onTap: pick,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: ConceptSpace.minTouch),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(TextLayout.keepWords(r.name), style: AppTextStyles.roleCardTitle()),
                                  const SizedBox(height: 2),
                                  Text(TextLayout.phrases(detail), style: AppTextStyles.roleSupport()),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Icon(Icons.chevron_right, size: 18, color: AppColors.conceptChevron),
                          ]),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
