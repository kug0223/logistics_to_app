import 'package:flutter/material.dart';
import '../../utils/responsive_helper.dart';  // ⭐ 추가
import '../../theme/app_colors.dart';
/// 공통 스타일 컨테이너 위젯 모음
/// 
/// 반복되는 Container + BoxDecoration 패턴을 공통화합니다.

/// 배지 스타일 컨테이너
/// 
/// 사용 예:
/// ```dart
/// StyledBadge(
///   label: '단기',
///   backgroundColor: AppColors.infoExtraLight!,
///   textColor: AppColors.infoDark!,
/// )
/// ```
class StyledBadge extends StatelessWidget {
  final String label;
  final Color backgroundColor;
  final Color textColor;
  final IconData? icon;
  final double? fontSize;  // ⭐ nullable로 변경
  final EdgeInsets? padding;
  final double borderRadius;
  
  const StyledBadge({
    super.key,
    required this.label,
    required this.backgroundColor,
    required this.textColor,
    this.icon,
    this.fontSize,  // ⭐ 기본값 제거
    this.padding,
    this.borderRadius = 12,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveFontSize = fontSize ?? ResponsiveHelper.getFontSize(context, 12);
    
    return Container(
      padding: padding ?? EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon, 
              size: ResponsiveHelper.iconSize(context, effectiveFontSize + 2), 
              color: textColor
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: effectiveFontSize,
              fontWeight: FontWeight.bold,
              color: textColor,
            ),
          ),
        ],
      ),
    );
  }
}

/// 상태별 배지 (미리 정의된 색상)
/// 
/// 사용 예:
/// ```dart
/// StatusBadge.success(label: '승인됨')
/// StatusBadge.error(label: '거절됨')
/// StatusBadge.warning(label: '대기중')
/// StatusBadge.info(label: '진행중')
/// ```
class StatusBadge extends StatelessWidget {
  final String label;
  final Color backgroundColor;
  final Color textColor;
  final IconData? icon;
  
  const StatusBadge({
    super.key,
    required this.label,
    required this.backgroundColor,
    required this.textColor,
    this.icon,
  });

  /// 성공 (녹색)
  factory StatusBadge.success({
    required String label,
    IconData? icon,
  }) {
    return StatusBadge(
      label: label,
      backgroundColor: AppColors.successBg,
      textColor: AppColors.successDark,
      icon: icon ?? Icons.check_circle,
    );
  }

  /// 에러 (빨간색)
  factory StatusBadge.error({
    required String label,
    IconData? icon,
  }) {
    return StatusBadge(
      label: label,
      backgroundColor: AppColors.errorBg,
      textColor: AppColors.errorDark,
      icon: icon ?? Icons.error,
    );
  }

  /// 경고 (오렌지)
  factory StatusBadge.warning({
    required String label,
    IconData? icon,
  }) {
    return StatusBadge(
      label: label,
      backgroundColor: AppColors.warningBg,
      textColor: AppColors.warningDark,
      icon: icon ?? Icons.warning,
    );
  }
  /// 정보 (파란색)
  factory StatusBadge.info({
    required String label,
    IconData? icon,
  }) {
    return StatusBadge(
      label: label,
      backgroundColor: AppColors.infoBg,
      textColor: AppColors.infoDark,
      icon: icon ?? Icons.info,
    );
  }

  /// 중립 (회색)
  factory StatusBadge.neutral({
    required String label,
    IconData? icon,
  }) {
    return StatusBadge(
      label: label,
      backgroundColor: AppColors.grey200,
      textColor: AppColors.grey700,
      icon: icon,
    );
  }

  @override
  Widget build(BuildContext context) {
    return StyledBadge(
      label: label,
      backgroundColor: backgroundColor,
      textColor: textColor,
      icon: icon,
    );
  }
}