import 'package:flutter/material.dart';
import '../../../../utils/responsive_helper.dart';
import '../../../../theme/app_colors.dart';

/// ✨ TO 저장/생성 버튼
/// create_to_screen, edit_to_screen에서 공통으로 사용
class TOActionButton extends StatelessWidget {
  final String text;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool isLoading;
  final Color? backgroundColor;

  const TOActionButton({
    super.key,
    required this.text,
    this.icon = Icons.check_circle_outline,
    this.onPressed,
    this.isLoading = false,
    this.backgroundColor,
  });

  /// TO 생성 버튼
  factory TOActionButton.create({
    VoidCallback? onPressed,
    bool isLoading = false,
  }) {
    return TOActionButton(
      text: '공고 등록',
      icon: Icons.post_add,
      onPressed: onPressed,
      isLoading: isLoading,
    );
  }

  /// TO 저장 버튼
  factory TOActionButton.save({
    VoidCallback? onPressed,
    bool isLoading = false,
  }) {
    return TOActionButton(
      text: '저장하기',
      icon: Icons.check_circle_outline,
      onPressed: onPressed,
      isLoading: isLoading,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bgColor = backgroundColor ?? theme.primaryColor;

    // [DU1 구현54] 높이가 화면 폭 비례(spacing 56)라 320 폭 47.6 · 360 폭 50.4 — 주 버튼 기준 52 미달.
    //   최소 52 를 보장한다(넓은 화면은 기존 값 그대로).
    final h = ResponsiveHelper.spacing(context, 56);
    return Container(
      width: double.infinity,
      height: h < 52 ? 52 : h,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: isLoading ? null : onPressed,
          borderRadius: BorderRadius.circular(16),
          child: Center(
            child: isLoading
                ? const SizedBox(
                    height: 24,
                    width: 24,
                    child: CircularProgressIndicator(
                      color: AppColors.textOnDark,
                      strokeWidth: 3,
                    ),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        icon,
                        color: AppColors.textOnDark,
                        size: ResponsiveHelper.iconSize(context, 24),
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                      Text(
                        text,
                        style: ResponsiveHelper.titleStyle(context).copyWith(
                          color: AppColors.textOnDark,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}