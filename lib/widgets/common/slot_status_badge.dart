import 'package:flutter/material.dart';

import '../../presentation/presentation.dart';
import '../../theme/app_colors.dart';
import '../../time/time.dart';
import '../../utils/format_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/slot_status_util.dart';
import '../../models/core/to_model.dart' show TOStatus;

/// 슬롯/공고 상태 배지 공통 위젯
///
/// [compact] true = 개별 슬롯 카드·다이얼로그용 (작은 크기)
/// [compact] false = 그룹 카드용 (기본 크기)
/// [closedLabel] closed 상태일 때 '마감' 대신 표시할 레이블
///   예: '종료'(수동 종료), '지원 마감'(TIME_EXPIRED), '공고 만료'(POSTING_EXPIRED)
/// [recruitmentComplete] closed의 원인이 **인원 충족**인가 — 모집 종료와 근무 종료는 다른 축이다.
///   인원이 다 찬 것은 모집 흐름의 성공이지 공고가 끝난 것이 아니다(내일 근무일 수도 있다).
class SlotStatusBadge extends StatelessWidget {
  static const String recruitmentCompleteLabel = '모집 완료';

  final SlotDisplayStatus status;
  final DateTime? scheduledAt;
  final bool compact;
  final String? closedLabel;
  final bool recruitmentComplete;

  const SlotStatusBadge({
    super.key,
    required this.status,
    this.scheduledAt,
    this.compact = false,
    this.closedLabel,
    this.recruitmentComplete = false,
  });

  @override
  Widget build(BuildContext context) {
    switch (status) {
      // presentation-ok: J32 테두리형 그리기 값(투명 바탕 · grey300 테두리 = 표 outlined) — 이름·아이콘·글자색은 공고 표
      case SlotDisplayStatus.draft:
        // 아직 준비 중이지 취소된 것이 아니다 — 취소와 같은 회색 면으로 보이지 않게 테두리형으로 그린다.
        //   [R6-B J32 · A7 §5-26] 글자색 grey700 → 표 neutral fg(textSecondary).
        final d = StatusPresentations.ofSlot(status);
        return _badge(
          context,
          icon: d.icon!,
          label: d.label,
          color: d.fg,
          bgColor: Colors.transparent,
          borderColor: AppColors.grey300,
        );
      // presentation-ok: J32 원인별 마감 문구는 호출부 closedLabel(A7 §4 맥락 문장) — 이름·아이콘·색은 공고 표
      case SlotDisplayStatus.closed:
        // 인원 충족은 모집 흐름의 성공이다 — 자물쇠·회색("더 이상 못 한다")을 쓰지 않는다.
        //   [R6-B J32 · A7 §5-26] 모집 완료 successDeep → 표 FULL(successDark) · 마감 grey700 → 표 neutral(textSecondary).
        if (recruitmentComplete) {
          final full = StatusPresentations.ofPosting(TOStatus.full);
          return _badge(
            context,
            icon: full.icon!,
            label: closedLabel ?? recruitmentCompleteLabel,
            color: full.fg,
            bgColor: full.bg,
          );
        }
        // 실제로 끝난 상태(수동 종료 · 지원 마감 · 공고 만료) — 원인별 문구는 호출부의 closedLabel, 없으면 표 '마감'.
        final c = StatusPresentations.ofSlot(status);
        return _badge(
          context,
          icon: c.icon!,
          label: closedLabel ?? c.label,
          color: c.fg,
          bgColor: c.bg,
        );
      // presentation-ok: 예약 시각 맥락 문장('공개 대기' · '<시각> 공개 예정') — 상태 이름·색·아이콘은 공고 표
      case SlotDisplayStatus.scheduled:
        final p = StatusPresentations.ofSlot(status);
        // 공개 시각이 지났는데 아직 예약 상태 = 예약 공개 처리 지연 또는 한도 초과.
        final isOverdue = scheduledAt != null && scheduledAt!.isBefore(AppClock.now());
        final label = isOverdue
            ? '공개 대기'
            : (scheduledAt != null
                ? '${FormatHelper.formatDateTime(scheduledAt!)} 공개 예정'
                : p.label);
        return _badge(
          context,
          icon: isOverdue ? Icons.hourglass_empty : p.icon!,
          label: label,
          color: p.fg,
          bgColor: p.bg,
        );
      case SlotDisplayStatus.recruiting:
        // 모집중(아직 채워야 함)과 모집 완료(채워짐)는 관리자가 할 일이 달라 색을 나눈다 —
        //   진행 중 모집 = brand 짝(대표 12-04 J36 · 앱 브랜드 조화 · 공고 표 '모집중'과 같은 토큰).
        final r = StatusPresentations.ofSlot(SlotDisplayStatus.recruiting);
        return _badge(
          context,
          icon: r.icon!,
          label: r.label,
          color: r.fg,
          bgColor: r.bg,
        );
    }
  }

  Widget _badge(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color color,
    required Color bgColor,
    Color? borderColor,
  }) {
    final hPad = compact
        ? ResponsiveHelper.spacing(context, 6)
        : ResponsiveHelper.spacing(context, 8);
    final vPad = compact
        ? ResponsiveHelper.spacing(context, 3)
        : ResponsiveHelper.spacing(context, 4);
    final iconSize = compact
        ? ResponsiveHelper.iconSize(context, 10)
        : ResponsiveHelper.iconSize(context, 12);
    final textStyle = compact
        ? ResponsiveHelper.tinyStyle(context, color: color)
            .copyWith(fontWeight: FontWeight.w600)
        : ResponsiveHelper.smallStyle(context, color: color);
    final radius = compact ? 6.0 : 12.0;

    return Container(
      padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(radius),
        // 테두리는 미공개만 — 채운 마감 배지와 면 처리가 달라야 구별된다.
        border: borderColor == null
            ? null
            : Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: iconSize, color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, compact ? 3 : 4)),
          // Flexible 이 없으면 긴 라벨(`9/20 14:00 공개 예정`)이 말줄임 없이 같은 Row 의 날짜를 0폭으로 민다.
          Flexible(
            child: Text(label,
                style: textStyle,
                overflow: TextOverflow.ellipsis,
                maxLines: 1),
          ),
        ],
      ),
    );
  }
}
