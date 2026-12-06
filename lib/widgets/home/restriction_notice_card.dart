// lib/widgets/home/restriction_notice_card.dart
//
// [P-제한A · 판정302 §2-1 · 대표 결정 12-01] 홈 이용 제한 안내 카드 — 유한 제한 중 로그인은 되므로,
//   언제(KST)까지 무엇이 막히고 무엇은 그대로 되는지를 홈 한 곳에서 말한다.
//   판정·문장은 RestrictionPolicy 하나에서 온다(로그인 관문 · 지원 준비 · 공고 상세와 같은 함수).
//   제한이 없거나 끝났으면(정각 = 해제 · 서버 `until > now` 와 같다) 높이 0 — 홈 리듬은 간격도 남기지 않는다.
//   누를 곳 없음(읽는 안내). 해제는 시간이 지나면 자동이다.

import 'package:flutter/material.dart';

import '../../services/auth/restriction_policy.dart';
import '../../theme/app_colors.dart';
import '../../utils/text_layout.dart';

class RestrictionNoticeCard extends StatelessWidget {
  const RestrictionNoticeCard({
    super.key,
    required this.restrictedUntil,
    this.restrictionSource,
    this.scale = 1.0,
    this.horizontalPadding = 0,
    this.now,
  });

  final DateTime? restrictedUntil;
  final String? restrictionSource;
  final double scale;
  final double horizontalPadding;

  /// 시험용 — 기본은 AppClock.now().
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final until = restrictedUntil;
    if (!RestrictionPolicy.isActive(until, now: now)) return const SizedBox.shrink();
    final end = RestrictionPolicy.endLabel(until!, restrictionSource);
    final s = scale;
    final title = end != null ? '$end(한국시간)까지 이용이 제한돼요' : '이용 제한(기한 없음) 상태예요';
    final body = end != null
        ? '${RestrictionPolicy.blockedLine}\n${RestrictionPolicy.stillAllowedLine}'
        : RestrictionPolicy.permanentLine;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
      child: Semantics(
        container: true,
        label: '$title. $body',
        excludeSemantics: true,
        child: Container(
          key: const ValueKey('home-restriction-notice'),
          padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
          decoration: BoxDecoration(
            color: AppColors.warningBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.warningLight),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.timer_off_outlined, size: 22 * s, color: AppColors.warningInk),
              SizedBox(width: 12 * s),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(TextLayout.keepWords(title),
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                    SizedBox(height: 4 * s),
                    Text(TextLayout.keepWords(body),
                        style: TextStyle(fontSize: 13, color: AppColors.textSecondary, height: 1.4)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
