import 'package:flutter/material.dart';
import '../../../../theme/app_colors.dart';
import '../../../../utils/responsive_helper.dart';

/// ✨ TO 섹션 공통 컨테이너
/// create_to_screen, edit_to_screen에서 공통으로 사용하는 카드 컨테이너
class TOSectionContainer extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final Color? backgroundColor;

  const TOSectionContainer({
    super.key,
    required this.child,
    this.padding,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding ?? ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: backgroundColor ?? AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          // [PERF] blurRadius 15→8: 스크롤 중 8~9개 카드 동시 페인트 부하 경감
          BoxShadow(
            color: AppColors.grey500.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: child,
    );
  }
}