import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/core/business_work_type_model.dart';
import '../../utils/toast_helper.dart';
import '../../utils/labor_standards.dart';
import '../../utils/responsive_helper.dart';
import '../../models/work_detail_input.dart';
import '../../models/core/insurance_rate_model.dart';
import '../../models/core/deduction_policy.dart';
import '../work_type_icon.dart';
import '../../utils/format_helper.dart';
import '../../utils/text_layout.dart';
import '../../models/core/work_detail_data.dart';
import '../../theme/app_colors.dart';
import '../../utils/wage_calculator.dart';
import '../app_select_field.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/server_reject_codes.dart';
import '../../time/time.dart';
import '../../presentation/money_format.dart';

part 'create_edit_work_detail_editor.dart';
part 'create_edit_work_detail_pay_sections.dart';

// ============================================================
// 🎨 업무 추가 다이얼로그 (세련된 디자인)
// ============================================================

class WorkDetailDialog {
  /// ✨ 업무 추가 다이얼로그 표시
  static Future<WorkDetailInput?> showAddDialog({
    required BuildContext context,
    required List<BusinessWorkTypeModel> businessWorkTypes,
    Iterable<int> workYears = const [], // [12-06] 근무 연도(KST) — 최저시급 사전검사 기준(없으면 오늘 연도)
  }) {
    return Navigator.of(context, rootNavigator: true).push<WorkDetailInput>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _WorkDetailEditorScreen(
          isEdit: false,
          businessWorkTypes: businessWorkTypes,
          workYears: workYears.toList(),
        ),
      ),
    );
  }
  /// ✨ 업무 수정 다이얼로그 표시
  /// [businessWorkTypes] 전달 시 업무 유형 변경 가능 (TO 생성 시)
  static Future<Map<String, dynamic>?> showEditDialog({
    required BuildContext context,
    required WorkDetailData work,
    List<BusinessWorkTypeModel>? businessWorkTypes,
    int currentCount = 0,
    Iterable<int> workYears = const [], // [12-06] 근무 연도(KST) — 최저시급 사전검사 기준
  }) {
    return Navigator.of(context, rootNavigator: true).push<Map<String, dynamic>>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _WorkDetailEditorScreen(
          isEdit: true,
          businessWorkTypes: businessWorkTypes ?? const [],
          existingWork: work,
          currentCount: currentCount,
          workYears: workYears.toList(),
        ),
      ),
    );
  }

  /// ✨ 수정 헤더
  /// ⚠️ 업무유형 변경 불가 안내 카드
  static Widget _buildEditWarningCard(BuildContext context) {
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.warningLight),
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline,
            color: AppColors.warningDark,
            size: ResponsiveHelper.iconSize(context, 20),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '업무유형 변경 불가',
                  style: ResponsiveHelper.bodyStyle(context).copyWith(
                    fontWeight: FontWeight.bold,
                    color: AppColors.warningDeep,
                  ),
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                Text(
                  '업무유형을 변경하려면 삭제 후 재등록해주세요.\n지원자가 있는 경우 지원이 자동 취소됩니다.',
                  style: ResponsiveHelper.smallStyle(context).copyWith(
                    color: AppColors.warningDark,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// ✨ 수정용 인원 섹션 (현재 확정 인원 표시)
  static Widget _buildEditCountSection(
    BuildContext context,
    ThemeData theme,
    TextEditingController countController,
    int currentCount,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.people,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text(
              '필요 인원',
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        TextFormField(
          controller: countController,
          keyboardType: TextInputType.number,
          style: ResponsiveHelper.bodyStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            fontSize: ResponsiveHelper.getFontSize(context, 16),
          ),
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            filled: true,
            fillColor: AppColors.grey50,
            hintText: '필요한 인원 수를 입력하세요',
            hintStyle: ResponsiveHelper.bodyStyle(
              context,
              color: AppColors.grey400,
            ),
            suffixText: '명',
            suffixStyle: ResponsiveHelper.bodyStyle(context).copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.purpleDark,
            ),
            helperText: currentCount > 0
                ? '현재 $currentCount명 확정됨 (최소 $currentCount명 이상)'
                : null,
            helperStyle: ResponsiveHelper.smallStyle(context).copyWith(
              color: AppColors.warningDark,
            ),
            prefixIcon: Icon(
              Icons.group_add,
              color: theme.primaryColor,
              size: ResponsiveHelper.iconSize(context, 24),
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: AppColors.grey300),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: AppColors.grey300),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: theme.primaryColor, width: 2),
            ),
          ),
        ),
      ],
    );
  }

  // ============================================================
  // 🎨 UI 섹션 빌더들
  // ============================================================

  /// ✨ 업무 유형 선택 섹션 (콜백 추가)
  static Widget _buildWorkTypeSection(
    BuildContext context,
    ThemeData theme,
    List<BusinessWorkTypeModel> businessWorkTypes,
    BusinessWorkTypeModel? selectedWorkType,
    StateSetter setDialogState,
    Function(BusinessWorkTypeModel?) onWorkTypeChanged,  // ⭐ 콜백 추가
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.category,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text(
              '업무 유형',
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        AppSelectField<BusinessWorkTypeModel>(
          value: selectedWorkType,
          hintText: '업무를 선택하세요',
          sheetTitle: '업무 유형 선택',
          items: businessWorkTypes,
          labelOf: (wt) => wt.name,
          leadingOf: (wt) => Container(
            width: ResponsiveHelper.iconSize(context, 36),
            height: ResponsiveHelper.iconSize(context, 36),
            decoration: BoxDecoration(
              color: FormatHelper.parseColor(wt.backgroundColor ?? '#2196F3'),
              borderRadius: BorderRadius.circular(8),
              boxShadow: [
                BoxShadow(
                  color: FormatHelper.parseColor(wt.color ?? '#FFFFFF')
                      .withValues(alpha: 0.3),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Center(
              child: WorkTypeIcon.build(
                wt,
                size: ResponsiveHelper.iconSize(context, 16),
              ),
            ),
          ),
          onChanged: (wt) => setDialogState(() => onWorkTypeChanged(wt)),
        ),
      ],
    );
  }

  /// ✨ 급여 타입 선택 섹션 (수정됨)
  static Widget _buildWageTypeSection(
    BuildContext context,
    ThemeData theme,
    String selectedWageType,
    StateSetter setDialogState,
    Function(String) onWageTypeChanged,  // ⭐ 콜백 추가
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.payments,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text(
              '급여 타입',
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        Row(
          children: [
            Expanded(
              child: _buildWageTypeButton(
                context: context,
                theme: theme,
                label: '시급',
                value: 'hourly',
                icon: Icons.access_time,
                selectedValue: selectedWageType,
                onTap: () {
                  setDialogState(() {
                    onWageTypeChanged('hourly');
                  });
                },
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              child: _buildWageTypeButton(
                context: context,
                theme: theme,
                label: '일급',
                value: 'daily',
                icon: Icons.today,
                selectedValue: selectedWageType,
                onTap: () {
                  setDialogState(() {
                    onWageTypeChanged('daily');
                  });
                },
              ),
            ),
            // 🔥 월급 버튼 제거됨
          ],
        ),
      ],
    );
  }

  /// ✨ 근무 시간 섹션 — 바텀시트 스크롤 피커
  static Widget _buildTimeSection(
    BuildContext context,
    ThemeData theme,
    String? startTime,
    String? endTime,
    int breakMinutes,
    StateSetter setDialogState,
    Function(String?) onStartTimeChanged,
    Function(String?) onEndTimeChanged,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.schedule,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text(
              '근무 시간',
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        Column(
          children: [
            // 시작/종료 시간 — 2열 수평 레이아웃
            Row(
              children: [
                Expanded(
                  child: _buildTimePickerTile(
                    context: context,
                    theme: theme,
                    value: startTime,
                    hintText: '시작 시간',
                    prefixIcon: Icons.play_arrow,
                    onTap: () async {
                      final selected = await _showTimePickerSheet(
                        context, theme, startTime, '시작 시간',
                      );
                      if (selected != null && context.mounted) {
                        setDialogState(() => onStartTimeChanged(selected));
                      }
                    },
                  ),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 8),
                  ),
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    color: theme.primaryColor,
                    size: ResponsiveHelper.iconSize(context, 18),
                  ),
                ),
                Expanded(
                  child: _buildTimePickerTile(
                    context: context,
                    theme: theme,
                    value: endTime,
                    hintText: '종료 시간',
                    prefixIcon: Icons.stop,
                    onTap: () async {
                      final selected = await _showTimePickerSheet(
                        context, theme, endTime, '종료 시간',
                      );
                      if (selected != null && context.mounted) {
                        setDialogState(() => onEndTimeChanged(selected));
                      }
                    },
                  ),
                ),
              ],
            ),
            // 총 근무시간 요약
            if (startTime != null && endTime != null) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 10)),
              Builder(builder: (_) {
                // [실기기6 P8 · B5] 시작 = 종료는 24시간 근무가 아니라 무효 회차다 — 저장 차단과 같은 판정·같은 안내.
                if (Kst.isScheduledShiftInvalid(startTime, endTime)) {
                  return _buildShiftInvalidNotice(context);
                }
                final s = Kst.parseMinutesLooseOrThrow(startTime);
                final e = Kst.scheduledEndMinutes(s, Kst.parseMinutesLooseOrThrow(endTime))!;
                final total = (e - s - breakMinutes).clamp(0, 1440);
                final h = total ~/ 60;
                final m = total % 60;
                final timeStr = h > 0
                    ? (m > 0 ? '$h시간 $m분' : '$h시간')
                    : '$m분';
                final breakNote = breakMinutes > 0
                    ? ' (휴게 $breakMinutes분 제외)'
                    : '';
                return Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 14),
                    vertical: ResponsiveHelper.spacing(context, 10),
                  ),
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: theme.primaryColor.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.timer_outlined,
                          size: ResponsiveHelper.iconSize(context, 16),
                          color: theme.primaryColor),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                      Text(
                        '총 $timeStr 근무$breakNote',
                        style: ResponsiveHelper.smallStyle(context).copyWith(
                          color: theme.primaryColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ],
    );
  }

  /// [실기기6 P8 · B5] 시작 = 종료 회차 안내 — 시간 요약칸 자리. 저장 차단 안내(_kShiftTimeEqualMessage)와 같은 말.
  static Widget _buildShiftInvalidNotice(BuildContext context) {
    return Container(
      key: const ValueKey('work-detail-shift-invalid-notice'),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.warningLight),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded,
              size: ResponsiveHelper.iconSize(context, 16), color: AppColors.warningDark),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              _kShiftTimeEqualMessage,
              style: ResponsiveHelper.smallStyle(context).copyWith(
                color: AppColors.warningDark,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 시간 선택 타일 — 탭하면 바텀시트 피커 열림
  static Widget _buildTimePickerTile({
    required BuildContext context,
    required ThemeData theme,
    required String? value,
    required String hintText,
    required IconData prefixIcon,
    required VoidCallback onTap,
  }) {
    final hasValue = value != null;
    return Material(
      color: AppColors.grey50,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 10),
            vertical: ResponsiveHelper.spacing(context, 11),
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: hasValue ? theme.primaryColor : AppColors.grey300,
              width: hasValue ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                prefixIcon,
                color: hasValue ? theme.primaryColor : AppColors.grey400,
                size: ResponsiveHelper.iconSize(context, 16),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              Expanded(
                child: Text(
                  value ?? hintText,
                  style: hasValue
                      ? ResponsiveHelper.smallStyle(context).copyWith(
                          fontWeight: FontWeight.bold,
                        )
                      : ResponsiveHelper.smallStyle(context).copyWith(
                          color: AppColors.grey400,
                        ),
                ),
              ),
              Icon(
                Icons.expand_more,
                color: hasValue ? theme.primaryColor : AppColors.grey400,
                size: ResponsiveHelper.iconSize(context, 16),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 바텀시트 스크롤 피커 — 시간 선택
  static Future<String?> _showTimePickerSheet(
    BuildContext context,
    ThemeData theme,
    String? currentValue,
    String title,
  ) async {
    final times = FormatHelper.generateTimeList();
    int initialIndex;
    if (currentValue != null) {
      initialIndex = times.indexOf(currentValue);
      if (initialIndex < 0) initialIndex = 0;
    } else {
      // 값이 없을 때 현재 시각 기준 가장 가까운 30분 단위로 초기화 (00:00 방지)
      final now = AppClock.now();
      final roundedMinute = (now.minute / 30).round() * 30;
      final hour = roundedMinute >= 60 ? (now.hour + 1) % 24 : now.hour;
      final minute = roundedMinute >= 60 ? 0 : roundedMinute;
      final nowStr = '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
      initialIndex = times.indexOf(nowStr);
      if (initialIndex < 0) initialIndex = 16; // 없으면 08:00
    }
    String selectedTime = times[initialIndex];

    // builder 내부에서 외부 context로 InheritedWidget 조회 시 _dependents 잘못 등록 방지 —
    // showModalBottomSheet 호출 전에 스타일을 미리 캡처해 builder 내부에서 재사용한다.
    final capturedTitleStyle = ResponsiveHelper.subtitleStyle(context)
        .copyWith(fontWeight: FontWeight.bold);
    final capturedConfirmStyle = ResponsiveHelper.bodyStyle(context,
            color: theme.primaryColor)
        .copyWith(fontWeight: FontWeight.bold);
    final capturedItemStyle = ResponsiveHelper.subtitleStyle(context)
        .copyWith(fontWeight: FontWeight.w500);
    final safeBottom = MediaQuery.of(context).padding.bottom;

    return showModalBottomSheet<String>(
      context: context,
      // useSafeArea:true + backgroundColor:transparent 조합 시 홈 인디케이터 높이만큼
      // 흰 컨테이너 아래 투명 갭 발생 → 수동 padding으로 대응
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Container(
          decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          constraints: BoxConstraints(maxHeight: 280 + safeBottom),
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.only(top: 12, bottom: 4),
                width: 40, height: 4,
                decoration: BoxDecoration(
                  color: AppColors.grey300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(title, style: capturedTitleStyle),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, selectedTime),
                      child: Text('확인', style: capturedConfirmStyle),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: AppColors.grey200),
              Expanded(
                child: CupertinoPicker(
                  scrollController: FixedExtentScrollController(
                    initialItem: initialIndex,
                  ),
                  itemExtent: 48,
                  selectionOverlay: CupertinoPickerDefaultSelectionOverlay(
                    background: theme.primaryColor.withValues(alpha: 0.08),
                  ),
                  onSelectedItemChanged: (i) {
                    selectedTime = times[i];
                  },
                  children: times
                      .map(
                        (t) => Center(
                          child: Text(t, style: capturedItemStyle),
                        ),
                      )
                      .toList(),
                ),
              ),
              SizedBox(height: safeBottom),
            ],
          ),
        );
      },
    );
  }

  /// ✨ 급여 입력 섹션
  static Widget _buildWageSection(
    BuildContext context,
    ThemeData theme,
    String selectedWageType,
    TextEditingController wageController,
    String? startTime,
    String? endTime,
    int breakMinutes, {
    int? minWageYear, // [12-06] 판정 기준 연도(근무 연도 중 가장 엄한 해) — 없으면 오늘 연도
  }) {
    final mwYear = minWageYear ?? WageCalculator.currentKstYear;
    final mwWage = WageCalculator.minimumWageForYear(mwYear) ?? WageCalculator.currentMinimumWage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.currency_exchange,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text(
              _getWageLabelFromType(selectedWageType),
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        TextFormField(
          controller: wageController,
          keyboardType: TextInputType.number,
          style: ResponsiveHelper.bodyStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            fontSize: ResponsiveHelper.getFontSize(context, 16),
          ),
          inputFormatters: [
            NumberInputFormatter(),
          ],
          decoration: InputDecoration(
            filled: true,
            fillColor: AppColors.grey50,
            hintText: '금액을 입력하세요',
            hintStyle: ResponsiveHelper.bodyStyle(
              context,
              color: AppColors.grey400,
            ),
            suffixText: '원',
            suffixStyle: ResponsiveHelper.bodyStyle(context).copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.successDark,
            ),
            prefixIcon: Icon(
              Icons.attach_money,
              color: theme.primaryColor,
              size: ResponsiveHelper.iconSize(context, 24),
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: AppColors.grey300),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: AppColors.grey300),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: theme.primaryColor, width: 2),
            ),
          ),
        ),
        if (selectedWageType == 'hourly') ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 6)),
          Row(
            children: [
              Icon(Icons.info_outline,
                  size: ResponsiveHelper.iconSize(context, 13),
                  color: AppColors.grey400),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              // [DU1 구현56] 320·2.0 에서 0.7px 넘쳤다 — 남은 폭 안에서 단어 단위 줄바꿈(접근성 이름은 원문)
              Expanded(
                child: Text(
                  TextLayout.keepWords('$mwYear년 최저시급 ${LaborStandards.formatCurrencyWithUnit(mwWage)}'),
                  semanticsLabel: '$mwYear년 최저시급 ${LaborStandards.formatCurrencyWithUnit(mwWage)}',
                  style: ResponsiveHelper.captionStyle(context,
                      color: AppColors.grey500),
                ),
              ),
            ],
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: wageController,
            builder: (context, value, _) {
              final wage = int.tryParse(value.text.replaceAll(',', ''));
              final minWage = mwWage;
              if (wage == null || wage <= 0 ||
                  WageCalculator.minimumWageViolation(wageType: 'hourly', wage: wage, minimumWage: minWage,
                          startTime: '', endTime: '', breakMinutes: 0) ==
                      null) {
                return const SizedBox.shrink();
              }
              return Column(children: [
                SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                Container(
                  padding: ResponsiveHelper.cardPadding(context),
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.warningLight),
                  ),
                  child: Row(children: [
                    Icon(Icons.warning_amber_rounded,
                        size: ResponsiveHelper.iconSize(context, 16),
                        color: AppColors.warningDark),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Expanded(
                      child: Text(
                        '최저시급(${LaborStandards.formatCurrencyWithUnit(minWage)})보다 낮습니다. 실제 지급 시 법적 문제가 발생할 수 있습니다.',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.warningDeep),
                      ),
                    ),
                  ]),
                ),
              ]);
            },
          ),
        ],
        // 일급: 환산시급 최저임금 충족 여부
        // [실기기6 P8 · B5] 시작 = 종료(무효 회차)면 24시간 기준 최저임금·8시간 초과 힌트를 내지 않는다(시간 요약칸이 안내).
        if (selectedWageType == 'daily' &&
            startTime != null &&
            endTime != null &&
            !Kst.isScheduledShiftInvalid(startTime, endTime)) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: wageController,
            builder: (context, value, _) {
              final wage = int.tryParse(value.text.replaceAll(',', ''));
              if (wage == null || wage <= 0) return const SizedBox.shrink();

              final s = Kst.parseMinutesLooseOrThrow(startTime);
              final e = Kst.scheduledEndMinutes(s, Kst.parseMinutesLooseOrThrow(endTime))!;
              final workMins = (e - s - breakMinutes).clamp(1, 1440);
              final minWage = mwWage;
              // [SA-MINWAGE.51] 서버와 같은 판정(최저일급 올림). 반올림 환산시급 비교는 450분·77,399원을 통과시켰다.
              final minDaily = WageCalculator.minimumDailyWage(minWage, workMins);
              final isMet = WageCalculator.minimumWageViolation(
                    wageType: 'daily', wage: wage, minimumWage: minWage,
                    startTime: startTime, endTime: endTime, breakMinutes: breakMinutes) ==
                  null;

              // [Phase 6] 8시간 초과 일급 힌트 — 절대 금지 표현 없음
              final showLongShiftHint = workMins > 480;
              final excessMins = workMins - 480;

              String fmtMinsLocal(int m) {
                final h = m ~/ 60;
                final rem = m % 60;
                if (h == 0) return '$rem분';
                if (rem == 0) return '$h시간';
                return '$h시간 $rem분';
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: ResponsiveHelper.cardPadding(context),
                    decoration: BoxDecoration(
                      color: isMet ? AppColors.infoBg : AppColors.warningBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isMet
                            ? AppColors.infoLight
                            : AppColors.warningLight,
                      ),
                    ),
                    child: Row(children: [
                      Icon(
                        isMet
                            ? Icons.check_circle_outline
                            : Icons.warning_amber_rounded,
                        size: ResponsiveHelper.iconSize(context, 16),
                        color: isMet ? AppColors.infoDark : AppColors.warningDark,
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                      Expanded(
                        child: Text(
                          isMet
                              ? '이 근무시간 최저일급 ${Money.won(minDaily)} — 충족'
                              : '이 근무시간 최저일급 ${Money.won(minDaily)} — 미달',
                          style: ResponsiveHelper.smallStyle(context,
                              color: isMet
                                  ? AppColors.infoDeep
                                  : AppColors.warningDeep),
                        ),
                      ),
                    ]),
                  ),
                  if (showLongShiftHint) ...[
                    SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.warningBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppColors.warningLight),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '계약 유급시간 ${fmtMinsLocal(workMins)}  ·  '
                            '8시간 초과 예정 ${fmtMinsLocal(excessMins)}',
                            style: ResponsiveHelper.captionStyle(context),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '일급은 위 계약시간 전체의 지급액으로 사용됩니다. '
                            '8시간 초과 구간의 추가 지급분을 포함한 금액을 입력해 주세요.',
                            style: ResponsiveHelper.captionStyle(context),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ],
    );
  }

  /// ✨ 필요 인원 섹션
  static Widget _buildCountSection(
    BuildContext context,
    ThemeData theme,
    TextEditingController countController,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.people,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text(
              '필요 인원',
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        TextFormField(
          controller: countController,
          keyboardType: TextInputType.number,
          style: ResponsiveHelper.bodyStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            fontSize: ResponsiveHelper.getFontSize(context, 16),
          ),
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            filled: true,
            fillColor: AppColors.grey50,
            hintText: '필요한 인원 수를 입력하세요',
            hintStyle: ResponsiveHelper.bodyStyle(
              context,
              color: AppColors.grey400,
            ),
            suffixText: '명',
            suffixStyle: ResponsiveHelper.bodyStyle(context).copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.purpleDark,
            ),
            prefixIcon: Icon(
              Icons.group_add,
              color: theme.primaryColor,
              size: ResponsiveHelper.iconSize(context, 24),
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: AppColors.grey300),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: AppColors.grey300),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: theme.primaryColor, width: 2),
            ),
          ),
        ),
      ],
    );
  }

  /// ✨ 업무 설명 섹션 — V1 비노출, schema/data 보존 (v2 재노출 예비)
  // ignore: unused_element
  static Widget _buildDescriptionField(
    BuildContext context,
    ThemeData theme,
    TextEditingController controller,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.description_outlined,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text(
              '업무 설명 (선택)',
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        TextFormField(
          controller: controller,
          maxLines: 2,
          maxLength: 200,
          style: ResponsiveHelper.bodyStyle(context),
          decoration: InputDecoration(
            filled: true,
            fillColor: AppColors.grey50,
            hintText: '업무에 대한 간단한 설명을 입력하세요',
            hintStyle: ResponsiveHelper.bodyStyle(context, color: AppColors.grey400),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: theme.primaryColor, width: 2),
            ),
            counterStyle: ResponsiveHelper.smallStyle(context, color: AppColors.grey400),
          ),
        ),
      ],
    );
  }

  /// 일급제 통상시급 섹션 — 연장·야간 계산 기준 시급 입력
  /// wageType == 'daily' 일 때만 호출할 것
  static Widget _buildBaseHourlyWageSection(
    BuildContext context,
    ThemeData theme,
    TextEditingController wageController,
    TextEditingController baseHourlyWageController,
    String? startTime,
    String? endTime,
    int breakMinutes, {
    int? minWageYear, // [12-06] 판정 기준 연도(근무 연도 중 가장 엄한 해) — 없으면 오늘 연도
  }) {
    final mwYear = minWageYear ?? WageCalculator.currentKstYear;
    final mwWage = WageCalculator.minimumWageForYear(mwYear) ?? WageCalculator.currentMinimumWage;
    final dailyWage =
        int.tryParse(wageController.text.replaceAll(',', '')) ?? 0;
    final hasWageAndTimes =
        dailyWage > 0 && startTime != null && endTime != null;
    final minimumWage = mwWage;
    final rawOrdinaryHourly = hasWageAndTimes
        ? WageCalculator.computeOrdinaryHourlyWage(
            scheduledStart: startTime,
            scheduledEnd: endTime,
            breakMinutes: breakMinutes,
            dailyWage: dailyWage,
          )
        : null;
    // 통상임금 < 최저임금이면 최저임금 기준으로 표시
    final effectiveOrdinaryHourly = rawOrdinaryHourly != null
        ? (rawOrdinaryHourly < minimumWage ? minimumWage : rawOrdinaryHourly)
        : null;
    final isUsingMinimumWage =
        rawOrdinaryHourly != null && rawOrdinaryHourly < minimumWage;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.calculate_outlined,
                  size: ResponsiveHelper.iconSize(context, 18),
                  color: AppColors.grey500),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '통상시급',
                    style: ResponsiveHelper.subtitleStyle(context)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '연장·야간 계산 기준',
                    style: ResponsiveHelper.smallStyle(
                        context, color: AppColors.grey500),
                  ),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        if (!hasWageAndTimes) ...[
          Container(
            padding: ResponsiveHelper.cardPadding(context),
            decoration: BoxDecoration(
              color: AppColors.infoBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.infoLight),
            ),
            child: Row(children: [
              Icon(Icons.info_outline,
                  size: ResponsiveHelper.iconSize(context, 16),
                  color: AppColors.infoDark),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: Text(
                  '일급과 근무 시간을 먼저 입력하면\n통상임금이 자동 계산됩니다.',
                  style: ResponsiveHelper.smallStyle(context,
                      color: AppColors.infoDeep),
                ),
              ),
            ]),
          ),
        ] else ...[
          TextFormField(
            controller: baseHourlyWageController,
            keyboardType: TextInputType.number,
            style: ResponsiveHelper.bodyStyle(context).copyWith(
              fontWeight: FontWeight.bold,
              fontSize: ResponsiveHelper.getFontSize(context, 16),
            ),
            inputFormatters: [NumberInputFormatter()],
            decoration: InputDecoration(
              filled: true,
              fillColor: AppColors.grey50,
              hintText: effectiveOrdinaryHourly != null
                  ? '미입력 시 통상임금기준(${Money.won(effectiveOrdinaryHourly)})'
                  : '통상시급을 입력하세요',
              hintStyle: ResponsiveHelper.smallStyle(
                  context, color: AppColors.grey400),
              suffixText: '원/시간',
              suffixStyle: ResponsiveHelper.bodyStyle(context).copyWith(
                fontWeight: FontWeight.bold,
                color: AppColors.amberDark,
              ),
              prefixIcon: Icon(Icons.calculate_outlined,
                  color: theme.primaryColor,
                  size: ResponsiveHelper.iconSize(context, 24)),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.grey300)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.grey300)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide:
                      BorderSide(color: theme.primaryColor, width: 2)),
            ),
          ),
          if (effectiveOrdinaryHourly != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            Container(
              padding: ResponsiveHelper.cardPadding(context),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                    colors: [AppColors.infoBg, AppColors.infoExtraLight]),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(children: [
                Icon(Icons.info_outline,
                    size: ResponsiveHelper.iconSize(context, 16),
                    color: AppColors.infoDark),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: Text(
                    isUsingMinimumWage
                        ? '당해년도 최저임금 기준: ${Money.won(effectiveOrdinaryHourly)}/시간'
                        : '통상시급 기준: ${Money.won(effectiveOrdinaryHourly)}/시간',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.infoDeep),
                  ),
                ),
              ]),
            ),
          ],
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: baseHourlyWageController,
            builder: (context, value, _) {
              final entered = int.tryParse(value.text.replaceAll(',', ''));
              if (entered == null ||
                  entered <= 0 ||
                  effectiveOrdinaryHourly == null ||
                  entered >= effectiveOrdinaryHourly) {
                return const SizedBox.shrink();
              }
              return Column(children: [
                SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                Container(
                  padding: ResponsiveHelper.cardPadding(context),
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.warningLight),
                  ),
                  child: Row(children: [
                    Icon(Icons.warning_amber_rounded,
                        size: ResponsiveHelper.iconSize(context, 16),
                        color: AppColors.warningDark),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Expanded(
                      child: Text(
                        '입력한 통상시급(${Money.won(entered)})이 기준(${Money.won(effectiveOrdinaryHourly)})보다 낮습니다. 수당 미달 분쟁 소지가 있습니다.',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.warningDeep),
                      ),
                    ),
                  ]),
                ),
              ]);
            },
          ),
        ],
      ],
    );
  }

  /// 야간수당 설정 섹션
  ///
  /// - 야간수당 적용 ON/OFF 토글 (모든 급여 유형)
  /// - 일급 + 야간수당 적용 ON: 근무시간대(주간/석간/야간) 칩 + 야간포함 여부 토글
  static Widget _buildShiftAndNightSection(
    BuildContext context,
    ThemeData theme,
    String wageType,
    String? shiftType,
    bool nightAllowanceApplied,
    bool nightIncluded,
    StateSetter setDialogState,
    Function(String?) onShiftChanged,
    Function(bool) onNightAllowanceChanged,
    Function(bool) onNightIncludedChanged,
  ) {
    const shifts = ['주간', '석간', '야간'];
    final showDailyOptions = nightAllowanceApplied && wageType == 'daily';
    final showNightIncluded = showDailyOptions && (shiftType == '석간' || shiftType == '야간');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── 야간수당 적용 헤더 + 토글 ──────────────────────
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.nights_stay_outlined, size: ResponsiveHelper.iconSize(context, 18), color: AppColors.grey500),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('야간수당 설정', style: ResponsiveHelper.subtitleStyle(context).copyWith(fontWeight: FontWeight.bold)),
                  Text('22:00~06:00 구간 0.5배 가산', style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500)),
                ],
              ),
            ),
            Switch(
              value: nightAllowanceApplied,
              onChanged: (v) => setDialogState(() => onNightAllowanceChanged(v)),
              activeThumbColor: theme.primaryColor,
            ),
          ],
        ),

        // ── 일급 전용: 근무시간대 + 야간포함 ──────────────
        if (showDailyOptions) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 14)),
          Text('근무 시간대', style: ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.w600, color: AppColors.grey700)),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          Row(
            children: shifts.map((s) {
              final isSelected = shiftType == s;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: s != '야간' ? ResponsiveHelper.spacing(context, 8) : 0),
                  child: GestureDetector(
                    onTap: () => setDialogState(() {
                      onShiftChanged(s);
                      // 석간/야간 선택 시 야간수당 일급 포함 자동 ON
                      // (일급에 야간수당이 포함된 것이 일반적이므로 기본값 true)
                      if (s == '주간') {
                        onNightIncludedChanged(false);
                      } else {
                        onNightIncludedChanged(true);
                      }
                    }),
                    child: Container(
                      padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 11)),
                      decoration: BoxDecoration(
                        color: isSelected ? theme.primaryColor : AppColors.surface,
                        border: Border.all(color: isSelected ? theme.primaryColor : AppColors.grey300, width: isSelected ? 2 : 1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        s,
                        textAlign: TextAlign.center,
                        style: ResponsiveHelper.bodyStyle(context).copyWith(
                          color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          if (showNightIncluded) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 14),
                vertical: ResponsiveHelper.spacing(context, 8),
              ),
              decoration: BoxDecoration(
                color: AppColors.grey50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.grey200),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('야간수당 일급 포함', style: ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.w600)),
                        SizedBox(height: 2),
                        Text('일급에 야간수당 이미 포함 시 ON\n(초과분에만 추가 적용)', style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500)),
                      ],
                    ),
                  ),
                  Switch(
                    value: nightIncluded,
                    onChanged: (v) => setDialogState(() => onNightIncludedChanged(v)),
                    activeThumbColor: theme.primaryColor,
                  ),
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  // ============================================================
  // 🛠️ 헬퍼 함수들
  // ============================================================

  /// 급여 타입에 따른 라벨 반환
  static String _getWageLabelFromType(String wageType) => Money.wageTypeLabelOrNull(wageType) ?? '급여';

  /// ✨ 급여 타입 선택 버튼 — compact segmented tab
  static Widget _buildWageTypeButton({
    required BuildContext context,
    required ThemeData theme,
    required String label,
    required String value,
    required IconData icon,
    required String selectedValue,
    required VoidCallback onTap,
  }) {
    final isSelected = value == selectedValue;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          vertical: ResponsiveHelper.spacing(context, 9),
        ),
        decoration: BoxDecoration(
          color: isSelected
              ? theme.primaryColor
              : AppColors.textOnDark,
          border: Border.all(
            color: isSelected ? theme.primaryColor : AppColors.grey300,
            width: 1,
          ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              color: isSelected ? AppColors.textOnDark : AppColors.grey500,
              size: ResponsiveHelper.iconSize(context, 16),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 5)),
            Text(
              label,
              style: ResponsiveHelper.bodyStyle(context).copyWith(
                color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
