import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../utils/responsive_helper.dart';
import '../../../../utils/toast_helper.dart';
import '../../../../theme/app_colors.dart';
import '../../../../widgets/pickers/date_picker_bottom_sheet.dart';
import '../../../../widgets/pickers/time_picker_bottom_sheet.dart';
import '../../../../widgets/app_select_field.dart';
import 'to_section_container.dart';
import '../../../../time/time.dart';
import '../../../../presentation/deadline_text.dart';

/// ✨ TO 마감 설정 섹션
/// create_to_screen, edit_to_screen에서 공통으로 사용
class TODeadlineSection extends StatelessWidget {
  /// 장기 근무 여부
  final bool isLongTerm;
  
  /// N시간 전 마감 (단기용)
  final int hoursBeforeStart;
  final void Function(int hours)? onHoursChanged;
  
  /// 고정 마감 시간 (장기용)
  final DateTime? fixedDeadline;
  final void Function(DateTime dateTime)? onFixedDeadlineChanged;
  
  /// 근무 시작일 (장기 TO 생성 시 마감일 유효성 검사용 — 마감일은 시작일 이전이어야 함)
  final DateTime? rangeStartDate;

  const TODeadlineSection({
    super.key,
    required this.isLongTerm,
    this.hoursBeforeStart = 2,
    this.onHoursChanged,
    this.fixedDeadline,
    this.onFixedDeadlineChanged,
    this.rangeStartDate,
  });

  @override
  Widget build(BuildContext context) {
    return TOSectionContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 섹션 헤더
          _buildSectionHeader(context),
          
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          
          if (isLongTerm)
            _buildFixedDeadline(context)
          else
            _buildHoursBeforeDeadline(context),
        ],
      ),
    );
  }

  /// 섹션 헤더
  Widget _buildSectionHeader(BuildContext context) {
    final theme = Theme.of(context);
    
    return Row(
      children: [
        Container(
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 8)),
          decoration: BoxDecoration(
            color: theme.primaryColor.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            Icons.timer_outlined,
            color: theme.primaryColor,
            size: ResponsiveHelper.iconSize(context, 20),
          ),
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 12)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '지원 마감 설정',
                style: ResponsiveHelper.subtitleStyle(context).copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 2)),
              Text(
                isLongTerm ? '고정 마감 시간' : '업무 시작 기준 자동 마감',
                style: ResponsiveHelper.smallStyle(
                  context,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 단기 TO: N시간 전 마감 안내 박스 제거 — 헤더 subtitle로 충분
  Widget _buildHoursBeforeDeadline(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppSelectField<int>(
          value: hoursBeforeStart,
          hintText: '마감 기준 시간 선택',
          sheetTitle: '마감 시간 선택',
          items: List.generate(24, (i) => i + 1),
          labelOf: (h) => '$h시간 전 마감',
          prefixIcon: Icons.schedule,
          enabled: onHoursChanged != null,
          showSearch: false,
          onChanged: (value) {
            if (value != null) onHoursChanged!(value);
          },
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 6)),
        Padding(
          padding: EdgeInsets.only(left: ResponsiveHelper.spacing(context, 4)),
          child: Text(
            '예: 09:00 시작 → ${_getExampleTime(hoursBeforeStart)} 마감 ($hoursBeforeStart시간 전)',
            style: ResponsiveHelper.smallStyle(
              context,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  /// 장기 TO: 고정 날짜/시간 마감
  Widget _buildFixedDeadline(BuildContext context) {
    final theme = Theme.of(context);
    
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 안내 메시지
        Container(
          padding: ResponsiveHelper.cardPadding(context),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                AppColors.warningBg,
                AppColors.warningBg.withValues(alpha: 0.5),
              ],
            ),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: AppColors.warningLight,
              width: 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.event_available,
                  color: AppColors.warningDark,
                  size: ResponsiveHelper.iconSize(context, 18),
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
              Expanded(
                child: Text(
                  '지원 마감 날짜와 시간을 직접 설정하세요',
                  style: ResponsiveHelper.smallStyle(context).copyWith(
                    color: AppColors.warningDark,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
        
        SizedBox(height: ResponsiveHelper.spacing(context, 20)),
        
        // 날짜/시간 선택 버튼
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _selectDateTime(context),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: ResponsiveHelper.cardPadding(context),
              decoration: BoxDecoration(
                color: fixedDeadline != null 
                    ? theme.primaryColor.withValues(alpha: 0.05)
                    : AppColors.grey50,
                border: Border.all(
                  color: fixedDeadline != null 
                      ? theme.primaryColor
                      : AppColors.border,
                  width: fixedDeadline != null ? 2 : 1,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  // 아이콘
                  Container(
                    padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
                    decoration: BoxDecoration(
                      color: fixedDeadline != null
                          ? theme.primaryColor.withValues(alpha: 0.15)
                          : AppColors.grey200,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.calendar_today,
                      color: fixedDeadline != null 
                          ? theme.primaryColor
                          : AppColors.textSecondary,
                      size: ResponsiveHelper.iconSize(context, 22),
                    ),
                  ),
                  
                  SizedBox(width: ResponsiveHelper.spacing(context, 16)),
                  
                  // 텍스트
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '지원 마감',
                          style: ResponsiveHelper.smallStyle(
                            context,
                            color: AppColors.textSecondary,
                          ),
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                        Text(
                          fixedDeadline != null
                              ? DateFormat('yyyy년 MM월 dd일 HH:mm', 'ko_KR').format(fixedDeadline!)
                              : '날짜와 시간을 선택하세요',
                          style: ResponsiveHelper.subtitleStyle(context).copyWith(
                            color: fixedDeadline != null 
                                ? AppColors.textPrimary
                                : AppColors.textHint,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  
                  // 화살표
                  Container(
                    padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 8)),
                    decoration: BoxDecoration(
                      color: theme.primaryColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      Icons.edit_calendar,
                      color: theme.primaryColor,
                      size: ResponsiveHelper.iconSize(context, 20),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        
        // 선택된 마감일이 있으면 남은 시간 표시
        if (fixedDeadline != null) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          _buildRemainingTime(context),
        ],
      ],
    );
  }

  /// 남은 시간 표시
  Widget _buildRemainingTime(BuildContext context) {
    final now = AppClock.now();
    final difference = fixedDeadline!.difference(now);
    // [B2 · 보조 계약] 남은 시간 문구는 공용 DeadlineText.remaining — 지났으면(null) 기존 '마감됨'. 색 단계는 그대로(Duration 비교).
    final remaining = DeadlineText.remaining(fixedDeadline!, now);

    String remainingText;
    Color statusColor;
    IconData statusIcon;

    if (remaining == null) {
      remainingText = '마감됨';
      statusColor = AppColors.error;
      statusIcon = Icons.timer_off;
    } else if (difference >= const Duration(days: 1)) {
      remainingText = remaining;
      statusColor = AppColors.success;
      statusIcon = Icons.timer;
    } else if (difference >= const Duration(hours: 1)) {
      remainingText = remaining;
      statusColor = AppColors.warning;
      statusIcon = Icons.timer;
    } else {
      remainingText = remaining;
      statusColor = AppColors.error;
      statusIcon = Icons.timer;
    }
    
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: statusColor.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            statusIcon,
            color: statusColor,
            size: ResponsiveHelper.iconSize(context, 16),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Text(
            remainingText,
            style: ResponsiveHelper.smallStyle(context).copyWith(
              color: statusColor,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  /// 예시 시간 계산
  String _getExampleTime(int hoursBefore) {
    // 시간대와 무관한 예시 계산 — UTC 로 만들어 기기 시간대(서머타임)의 영향을 받지 않는다(표시 HH:mm 동일).
    final example = DateTime.utc(2024, 1, 1, 9, 0).subtract(Duration(hours: hoursBefore));
    return DateFormat('HH:mm').format(example);
  }

  /// 날짜/시간 선택 (새 피커 사용)
  Future<void> _selectDateTime(BuildContext context) async {
    if (rangeStartDate == null && onFixedDeadlineChanged != null) {
      ToastHelper.showError('먼저 근무 시작일을 선택해주세요');
      return;
    }

    // 마감일은 오늘 이후 ~ 시작일 이전까지 선택 가능
    final maxDate = rangeStartDate ?? AppClock.now().add(const Duration(days: 365));

    // 1단계: 날짜 선택 (커스텀 바텀시트)
    final pickedDate = await DatePickerBottomSheet.show(
      context: context,
      // 과거 마감일이 저장된 경우 오늘로 초기값 설정 (과거 선택 방지)
      initialDate: (fixedDeadline != null && fixedDeadline!.isAfter(AppClock.now()))
          ? fixedDeadline!
          : AppClock.now(),
      title: '마감 날짜 선택',
      subtitle: '지원 마감일을 선택하세요 (시작일 이전)',
      minDate: AppClock.now(),
      maxDate: maxDate,
    );

    if (pickedDate != null && context.mounted) {
      // 2단계: 시간 선택 (커스텀 휠 피커)
      final pickedTime = await TimePickerBottomSheet.show(
        context: context,
        // [R6 J27 D6] 저장된 마감 시각은 KST 벽시계로 보여 준다(입력과 같은 기준).
        initialTime: fixedDeadline != null
            ? TimeOfDay.fromDateTime(Kst.wall(fixedDeadline!))
            : const TimeOfDay(hour: 18, minute: 0),
        title: '마감 시간 선택',
        subtitle: '지원 마감 시간을 선택하세요',
        minuteInterval: 5,
      );

      if (pickedTime != null && context.mounted && onFixedDeadlineChanged != null) {
        // [R6 J27 D6] 고른 날짜(달력 성분) + 고른 시각(KST 벽시계) → 저장 epoch(기기 시간대 무관).
        final dateTime = Kst.atMinutes(Kst.dayOfCivil(pickedDate), pickedTime.hour * 60 + pickedTime.minute);
        if (dateTime.isBefore(AppClock.now())) {
          ToastHelper.showError('마감 시간은 현재 시각 이후여야 합니다');
          return;
        }
        onFixedDeadlineChanged!(dateTime);
      }
    }
  }
}