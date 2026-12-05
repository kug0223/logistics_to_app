// lib/screens/business_admin/widgets/home_target_pick_sheet.dart
//
// [U304b-B] 관리자 홈 처리할 일 → 대상이 여럿일 때 고르는 시트.
//
//   `시작 전 충원 확인`(날짜 여럿) · `예약 공개 확인`(공고 여럿) 에서 쓴다. 고르면 그 대상의
//   기존 화면(업무별 현황 · 공고 수정)으로 간다. 대상이 하나면 시트 없이 바로 간다(호출부).
//   단위·문구는 호출부가 정한다 — 이 시트는 고르기만 한다(새 수치·판정 0).
import 'package:flutter/material.dart';

import '../../../theme/app_colors.dart';
import '../../../theme/app_text_styles.dart';
import '../../../theme/concept_tokens.dart';
import '../../../utils/dialog_helper.dart';
import '../../../utils/text_layout.dart';

class HomeTargetPickItem {
  const HomeTargetPickItem({required this.id, required this.title, this.detail});
  final String id;
  final String title;
  final String? detail;
}

class HomeTargetPickSheet extends StatelessWidget {
  const HomeTargetPickSheet({
    super.key,
    required this.title,
    this.subtitle,
    required this.items,
  });

  final String title;
  final String? subtitle;
  final List<HomeTargetPickItem> items;

  /// 고른 항목의 id. 닫으면 null.
  static Future<String?> show(
    BuildContext context, {
    required String title,
    String? subtitle,
    required List<HomeTargetPickItem> items,
  }) {
    return DialogHelper.showSheet<String>(
      context,
      isScrollControlled: true,
      builder: (_) => HomeTargetPickSheet(title: title, subtitle: subtitle, items: items),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.sizeOf(context).height * 0.8;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxH),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(TextLayout.keepWords(title), semanticsLabel: title, style: AppTextStyles.roleSection()),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(TextLayout.keepWords(subtitle!), semanticsLabel: subtitle, style: AppTextStyles.roleSupport()),
            ],
            const SizedBox(height: 12),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: items.length,
                separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.conceptDivider),
                itemBuilder: (context, i) {
                  final it = items[i];
                  void pick() => Navigator.of(context).pop(it.id);
                  return Semantics(
                    container: true,
                    button: true,
                    label: [it.title, if (it.detail != null) it.detail!].join(', '),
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
                                  Text(TextLayout.keepWords(it.title), style: AppTextStyles.roleCardTitle()),
                                  if (it.detail != null) ...[
                                    const SizedBox(height: 2),
                                    Text(TextLayout.phrases(it.detail!), style: AppTextStyles.roleSupport()),
                                  ],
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
