part of 'create_edit_work_detail_dialog.dart';

// 업무 상세 — 급여 지급 일정 · 월 날짜 선택 · 휴게 · 세금 공제 섹션(정적 빌더)
//   WorkDetailDialog 의 정적 빌더를 옮겼다(본문 그대로) — 부르는 쪽은 `_WorkDetailPaySections.` 로 부른다.
abstract final class _WorkDetailPaySections {

  // ── 급여 지급 일정 섹션 ──────────────────────────────────────────

  static const _weekdays = ['월', '화', '수', '목', '금', '토', '일'];

  static Widget _buildPayScheduleSection(
    BuildContext context,
    ThemeData theme,
    String? payScheduleType,
    int? payScheduleDay,
    String? payScheduleTime,
    StateSetter setDialogState,
    Function(String) onTypeChanged,
    Function(int) onDayChanged,
    Function(String?) onTimeChanged,
  ) {
    final types = [
      ('same_day', '당일', Icons.wb_sunny_outlined),
      ('next_day', '익일', Icons.brightness_3),
      ('weekly',   '주급', Icons.date_range),
      ('monthly',  '월급', Icons.calendar_month),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 헤더
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 6)),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.account_balance_wallet_outlined,
                  size: ResponsiveHelper.iconSize(context, 18),
                  color: AppColors.grey500),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Text('급여 지급 일정',
                style: ResponsiveHelper.subtitleStyle(context)
                    .copyWith(fontWeight: FontWeight.bold)),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),

        // 유형 칩 4개 — compact segmented
        Row(
          children: types.map((t) {
            final (value, label, icon) = t;
            final isSelected = payScheduleType == value;
            final isLast = value == 'monthly';
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                    right: isLast ? 0 : ResponsiveHelper.spacing(context, 5)),
                child: GestureDetector(
                  onTap: () => setDialogState(() => onTypeChanged(value)),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                        vertical: ResponsiveHelper.spacing(context, 8)),
                    decoration: BoxDecoration(
                      color: isSelected ? AppColors.successDark : AppColors.surface,
                      border: Border.all(
                        color: isSelected ? AppColors.successDark : AppColors.grey300,
                        width: 1,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    // [DU1 구현56] 320·2.0 에서 네 칸 각각 아이콘+글이 1.1~5.4px 넘쳤다 — 폭이 모자라면 글을 아이콘 아래 줄로(Wrap)
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: ResponsiveHelper.spacing(context, 4),
                      children: [
                        Icon(icon,
                            size: ResponsiveHelper.iconSize(context, 14),
                            color: isSelected ? AppColors.textOnDark : AppColors.grey500),
                        Text(label,
                            style: ResponsiveHelper.smallStyle(context).copyWith(
                              color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                            )),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),

        // 주급: 요일 선택
        if (payScheduleType == 'weekly') ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          Text('지급 요일',
              style: ResponsiveHelper.bodyStyle(context)
                  .copyWith(fontWeight: FontWeight.w600, color: AppColors.grey700)),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          Row(
            children: List.generate(7, (i) {
              final day = i + 1; // 1=월 ~ 7=일
              final isSelected = payScheduleDay == day;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                      right: i < 6 ? ResponsiveHelper.spacing(context, 4) : 0),
                  child: GestureDetector(
                    onTap: () => setDialogState(() => onDayChanged(day)),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 10)),
                      decoration: BoxDecoration(
                        color: isSelected ? AppColors.successDark : AppColors.surface,
                        border: Border.all(
                          color: isSelected ? AppColors.successDark : AppColors.grey300,
                          width: isSelected ? 2 : 1,
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(_weekdays[i],
                          textAlign: TextAlign.center,
                          style: ResponsiveHelper.smallStyle(context).copyWith(
                            color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                          )),
                    ),
                  ),
                ),
              );
            }),
          ),
        ],

        // 월급: 날짜 선택 (피커)
        if (payScheduleType == 'monthly') ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          Text('지급일',
              style: ResponsiveHelper.bodyStyle(context)
                  .copyWith(fontWeight: FontWeight.w600, color: AppColors.grey700)),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          GestureDetector(
            onTap: () async {
              final selected = await _showMonthlyDatePicker(context, theme, payScheduleDay);
              if (selected != null && context.mounted) setDialogState(() => onDayChanged(selected));
            },
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 16),
                vertical: ResponsiveHelper.spacing(context, 14),
              ),
              decoration: BoxDecoration(
                color: AppColors.grey50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: payScheduleDay != null ? AppColors.successDark : AppColors.grey300,
                  width: payScheduleDay != null ? 2 : 1,
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.event,
                      color: payScheduleDay != null ? AppColors.successDark : AppColors.grey400,
                      size: ResponsiveHelper.iconSize(context, 20)),
                  SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                  Expanded(
                    child: Text(
                      payScheduleDay != null
                          ? (payScheduleDay == 31 ? '매월 말일' : '매월 $payScheduleDay일')
                          : '날짜를 선택하세요',
                      style: payScheduleDay != null
                          ? ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.bold)
                          : ResponsiveHelper.bodyStyle(context)
                              .copyWith(color: AppColors.grey400),
                    ),
                  ),
                  Icon(Icons.expand_more,
                      color: payScheduleDay != null ? AppColors.successDark : AppColors.grey400,
                      size: ResponsiveHelper.iconSize(context, 20)),
                ],
              ),
            ),
          ),
        ],

        // 입금 예정 시간 (공통, 선택)
        if (payScheduleType != null) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          GestureDetector(
            onTap: () async {
              final selected =
                  await WorkDetailDialog._showTimePickerSheet(context, theme, payScheduleTime, '입금 예정 시간');
              if (selected != null && context.mounted) setDialogState(() => onTimeChanged(selected));
            },
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 16),
                vertical: ResponsiveHelper.spacing(context, 12),
              ),
              decoration: BoxDecoration(
                color: AppColors.grey50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: payScheduleTime != null
                      ? AppColors.successDark
                      : AppColors.grey200,
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.access_time,
                      size: ResponsiveHelper.iconSize(context, 18),
                      color: payScheduleTime != null
                          ? AppColors.successDark
                          : AppColors.grey400),
                  SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                  Expanded(
                    child: Text(
                      payScheduleTime != null
                          ? '입금 예정 $payScheduleTime'
                          : '입금 예정 시간 선택 (선택사항)',
                      style: ResponsiveHelper.smallStyle(context).copyWith(
                        color: payScheduleTime != null
                            ? AppColors.grey800
                            : AppColors.grey400,
                        fontWeight: payScheduleTime != null
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                  if (payScheduleTime != null)
                    GestureDetector(
                      onTap: () => setDialogState(() => onTimeChanged(null)),
                      child: Icon(Icons.close,
                          size: ResponsiveHelper.iconSize(context, 16),
                          color: AppColors.grey400),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  static Future<int?> _showMonthlyDatePicker(
    BuildContext context,
    ThemeData theme,
    int? current,
  ) async {
    // 1~30 + 말일(31)
    final items = [
      ...List.generate(30, (i) => i + 1),
      31,
    ];
    final labels = [...List.generate(30, (i) => '${i + 1}일'), '말일'];
    int initialIndex = current != null ? items.indexOf(current) : 0;
    if (initialIndex < 0) initialIndex = 0;
    int selected = items[initialIndex];

    // builder 내부에서 외부 context로 InheritedWidget 조회 시 _dependents 잘못 등록 방지
    final capturedTitleStyle = ResponsiveHelper.subtitleStyle(context)
        .copyWith(fontWeight: FontWeight.bold);
    final capturedConfirmStyle = ResponsiveHelper.bodyStyle(context,
            color: theme.primaryColor)
        .copyWith(fontWeight: FontWeight.bold);
    final capturedItemStyle = ResponsiveHelper.subtitleStyle(context)
        .copyWith(fontWeight: FontWeight.w500);
    final safeBottom = MediaQuery.of(context).padding.bottom;

    return showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        constraints: BoxConstraints(maxHeight: 340 + safeBottom),
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12, bottom: 4),
              width: 40, height: 4,
              decoration: BoxDecoration(
                  color: AppColors.grey300,
                  borderRadius: BorderRadius.circular(2)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('지급일 선택', style: capturedTitleStyle),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, selected),
                    child: Text('확인', style: capturedConfirmStyle),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: AppColors.grey200),
            Expanded(
              child: CupertinoPicker(
                scrollController:
                    FixedExtentScrollController(initialItem: initialIndex),
                itemExtent: 48,
                selectionOverlay: CupertinoPickerDefaultSelectionOverlay(
                    background: theme.primaryColor.withValues(alpha: 0.08)),
                onSelectedItemChanged: (i) => selected = items[i],
                children: labels
                    .map((l) => Center(
                          child: Text(l, style: capturedItemStyle),
                        ))
                    .toList(),
              ),
            ),
            SizedBox(height: safeBottom),
          ],
        ),
      ),
    );
  }

  /// 무급 휴게시간 섹션
  static Widget _buildBreakMinutesSection(
    BuildContext context,
    ThemeData theme,
    int breakMinutes,
    StateSetter setDialogState,
    Function(int) onChanged,
  ) {
    const presets = [0, 30, 60, 90];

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
              child: Icon(Icons.coffee, size: ResponsiveHelper.iconSize(context, 18), color: AppColors.grey500),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('무급 휴게시간', style: ResponsiveHelper.subtitleStyle(context).copyWith(fontWeight: FontWeight.bold)),
                Text('임금에서 공제되는 시간', style: ResponsiveHelper.captionStyle(context).copyWith(color: AppColors.grey500)),
              ],
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        Row(
          children: presets.map((min) {
            final isSelected = breakMinutes == min;
            final label = min == 0 ? '없음' : '$min분';
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: min != 90 ? ResponsiveHelper.spacing(context, 8) : 0),
                child: GestureDetector(
                  onTap: () => setDialogState(() => onChanged(min)),
                  child: Container(
                    padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 10)),
                    decoration: BoxDecoration(
                      color: isSelected ? theme.primaryColor : AppColors.surface,
                      border: Border.all(color: isSelected ? theme.primaryColor : AppColors.grey300, width: isSelected ? 2 : 1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: ResponsiveHelper.smallStyle(context).copyWith(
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
      ],
    );
  }

  /// 공제 방식 선택 섹션
  static Widget _buildTaxDeductionSection(
    BuildContext context,
    ThemeData theme,
    String taxDeductionType,
    StateSetter setDialogState,
    void Function(String) onChanged,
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
                Icons.account_balance_outlined,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey500,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            // [DU1 구현56] 320·2.0 에서 제목·설명 Column 이 줄지 않아 오른쪽으로 99px 넘쳤다 — 남은 폭 안에서 단어 단위 줄바꿈
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 짧은 제목은 원문 그대로(한 줄에 들어간다 — 시험 문자열 계약 유지, 구현46 원칙)
                  Text(
                    '공제 방식',
                    style: ResponsiveHelper.subtitleStyle(context)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    TextLayout.keepWords('임금에서 차감할 세금·보험 방식'),
                    semanticsLabel: '임금에서 차감할 세금·보험 방식',
                    style: ResponsiveHelper.captionStyle(context)
                        .copyWith(color: AppColors.grey500),
                  ),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        ...InsuranceRateModel.allTypes.map((type) {
          final isSelected = taxDeductionType == type;
          return GestureDetector(
            onTap: () => setDialogState(() => onChanged(type)),
            child: Container(
              margin: EdgeInsets.only(
                  bottom: ResponsiveHelper.spacing(context, 6)),
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 12),
                vertical: ResponsiveHelper.spacing(context, 8),
              ),
              decoration: BoxDecoration(
                color: isSelected
                    ? theme.primaryColor.withValues(alpha: 0.08)
                    : AppColors.textOnDark,
                border: Border.all(
                  color: isSelected ? theme.primaryColor : AppColors.grey300,
                  width: isSelected ? 2 : 1,
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(
                    isSelected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: ResponsiveHelper.iconSize(context, 20),
                    color: isSelected ? theme.primaryColor : AppColors.grey400,
                  ),
                  SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          InsuranceRateModel.typeLabel(type),
                          style: ResponsiveHelper.bodyStyle(context).copyWith(
                            fontWeight: FontWeight.w600,
                            color: isSelected
                                ? theme.primaryColor
                                : AppColors.grey800,
                          ),
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                        Text(
                          InsuranceRateModel.typeDescription(type),
                          style: ResponsiveHelper.captionStyle(context)
                              .copyWith(color: AppColors.grey500),
                        ),
                        // [12-05] 선택한 방식의 상세 규칙(첫 달·하루 상한·이월) — 문구는 DeductionPolicy 한 곳
                        if (isSelected && DeductionPolicy.employerGuide(type) != null) ...[
                          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                          Text(
                            DeductionPolicy.employerGuide(type)!,
                            style: ResponsiveHelper.captionStyle(context)
                                .copyWith(color: AppColors.textSecondary),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }
}
