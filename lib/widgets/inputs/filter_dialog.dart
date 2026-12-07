import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/core/to_model.dart';
import '../../theme/app_colors.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../pickers/date_picker_bottom_sheet.dart';
import '../dialogs/styled_dialog.dart';
import '../../time/kst.dart';

class FilterDialog extends StatefulWidget {
  // [PATCH-IDENTITY] selectedBusinessId / businessOptions는 businessId 기반.
  // display label은 businessOptions[id] (businessName).
  // onBusinessChanged 콜백도 businessId를 반환한다.
  final String? selectedBusinessId;
  final DateTimeRange? selectedDateRange;
  final String? selectedTOType;        // null / 'flex' / 'contract'
  final String? selectedPublishStatus; // null / 'published' / 'unpublished' / 'pending'
  /// 사업장 옵션: key=businessId, value=businessName.
  /// 1개 이하이면 사업장 필터 섹션을 숨긴다.
  final Map<String, String> businessOptions;
  final Function(String?) onBusinessChanged;
  final Function(DateTimeRange?) onDateRangeChanged;
  final Function(String?)? onTOTypeChanged;
  final Function(String?)? onPublishStatusChanged;
  final bool isUserMode;
  final bool showTOTypeFilter;
  final bool showPublishStatusFilter;

  const FilterDialog({
    super.key,
    this.selectedBusinessId,
    this.selectedDateRange,
    this.selectedTOType,
    this.selectedPublishStatus,
    required this.businessOptions,
    required this.onBusinessChanged,
    required this.onDateRangeChanged,
    this.onTOTypeChanged,
    this.onPublishStatusChanged,
    this.isUserMode = false,
    this.showTOTypeFilter = false,
    this.showPublishStatusFilter = false,
  });

  @override
  State<FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<FilterDialog> {
  String? _tempBusiness;
  DateTimeRange? _tempDateRange;
  String? _tempTOType;
  String? _tempPublishStatus;

  @override
  void initState() {
    super.initState();
    _tempBusiness = widget.selectedBusinessId;
    _tempDateRange = widget.selectedDateRange;
    _tempTOType = widget.selectedTOType;
    _tempPublishStatus = widget.selectedPublishStatus;
  }

  int get _activeCount {
    int c = 0;
    if (_tempBusiness != null) c++;
    if (_tempDateRange != null) c++;
    if (_tempTOType != null) c++;
    if (_tempPublishStatus != null) c++;
    return c;
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).primaryColor;

    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * AppDialogSize.subSheetHeightRatio,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildDragHandle(),
          _buildHeader(context, primary),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 14),
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 4),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.businessOptions.length > 1) ...[
                    _buildSection(
                      context,
                      label: '사업장',
                      icon: Icons.business_outlined,
                      child: _buildBusinessChips(context, primary),
                    ),
                    _buildDivider(),
                  ],
                  if (widget.showTOTypeFilter) ...[
                    _buildSection(
                      context,
                      label: '공고 유형',
                      icon: Icons.category_outlined,
                      child: _buildTOTypeChips(context, primary),
                    ),
                    _buildDivider(),
                  ],
                  if (widget.showPublishStatusFilter) ...[
                    _buildSection(
                      context,
                      label: '공개 상태',
                      icon: Icons.visibility_outlined,
                      child: _buildPublishStatusChips(context, primary),
                    ),
                    _buildDivider(),
                  ],
                  _buildSection(
                    context,
                    label: '날짜',
                    icon: Icons.calendar_today_outlined,
                    child: _buildDateChips(context, primary),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                ],
              ),
            ),
          ),
          _buildBottomBar(context, primary),
        ],
      ),
    );
  }

  Widget _buildDragHandle() {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: AppColors.grey300,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  // ─── Header ───────────────────────────────────────────────

  Widget _buildHeader(BuildContext context, Color primary) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 14),
        ResponsiveHelper.spacing(context, 8),
        ResponsiveHelper.spacing(context, 14),
      ),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.grey100)),
      ),
      child: Row(
        children: [
          Icon(Icons.tune, size: ResponsiveHelper.iconSize(context, 18), color: primary),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Text(
            '필터',
            style: ResponsiveHelper.subtitleStyle(context).copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
            ),
          ),
          if (_activeCount > 0) ...[
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 7),
                vertical: ResponsiveHelper.spacing(context, 2),
              ),
              decoration: BoxDecoration(
                color: primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$_activeCount',
                style: ResponsiveHelper.tinyStyle(context, color: primary)
                    .copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ],
          const Spacer(),
          TextButton(
            onPressed: _resetFilters,
            // [DU294 FD3] 초기화 grey500(2.68) → 보조색, 최소 높이 48
            style: TextButton.styleFrom(
              foregroundColor: AppColors.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 48),
            ),
            child: Text(
              '초기화',
              style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
            ),
          ),
          IconButton(
            tooltip: '닫기',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close, size: 20),
            // [DU294 FD4] 닫기 grey400(1.88) → 보조색, 누름 48
            color: AppColors.textSecondary,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          ),
        ],
      ),
    );
  }

  // ─── Section ──────────────────────────────────────────────

  Widget _buildSection(
    BuildContext context, {
    required String label,
    required IconData icon,
    required Widget child,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            // [DU294 FD1] 구역 제목 16 bold 본문색(DU289 와 같다), 아이콘 grey500(2.68) → 보조색
            Icon(icon, size: ResponsiveHelper.iconSize(context, 15), color: AppColors.textSecondary),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        child,
      ],
    );
  }

  Widget _buildDivider() {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12),
      height: 1,
      color: AppColors.grey100,
    );
  }

  // ─── 사업장 Chips ─────────────────────────────────────────

  // [PATCH-IDENTITY] 내부값(key) = businessId, 표시(value) = businessName.
  // 동명 사업장이 있어도 businessId가 다르면 별개 chip으로 표시.
  // ⚠️ P3_DEFERRED: 동명 사업장 chip 시각 구분(예: "물류센터 · 평택") 미구현.
  Widget _buildBusinessChips(BuildContext context, Color primary) {
    final sortedEntries = widget.businessOptions.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return Wrap(
      spacing: ResponsiveHelper.spacing(context, 8),
      runSpacing: ResponsiveHelper.spacing(context, 8),
      children: [
        _chip(
          context,
          label: '전체',
          isSelected: _tempBusiness == null,
          primary: primary,
          onTap: () => setState(() => _tempBusiness = null),
        ),
        ...sortedEntries.map((entry) => _chip(
              context,
              label: entry.value, // businessName (display only)
              identity: true, // [DU294 FD6] 사업장명 — 식별 단위 줄바꿈
              isSelected: _tempBusiness == entry.key, // compare by businessId
              primary: primary,
              onTap: () => setState(() =>
                  _tempBusiness = _tempBusiness == entry.key ? null : entry.key),
            )),
      ],
    );
  }

  // ─── 공고 유형 Chips ──────────────────────────────────────

  Widget _buildTOTypeChips(BuildContext context, Color primary) {
    return Wrap(
      spacing: ResponsiveHelper.spacing(context, 8),
      runSpacing: ResponsiveHelper.spacing(context, 8),
      children: [
        _chip(context, label: '전체', isSelected: _tempTOType == null, primary: primary,
            onTap: () => setState(() => _tempTOType = null)),
        _chip(context, label: '단기', icon: Icons.bolt_outlined, isSelected: _tempTOType == TOType.flex,
            primary: primary, onTap: () => setState(() => _tempTOType = TOType.flex)),
        _chip(context, label: '장기', icon: Icons.calendar_month_outlined, isSelected: _tempTOType == TOType.contract,
            primary: primary, onTap: () => setState(() => _tempTOType = TOType.contract)),
      ],
    );
  }

  // ─── 공개 상태 Chips ──────────────────────────────────────

  Widget _buildPublishStatusChips(BuildContext context, Color primary) {
    return Wrap(
      spacing: ResponsiveHelper.spacing(context, 8),
      runSpacing: ResponsiveHelper.spacing(context, 8),
      children: [
        _chip(context, label: '전체', isSelected: _tempPublishStatus == null, primary: primary,
            onTap: () => setState(() => _tempPublishStatus = null)),
        _chip(context, label: '공개중', icon: Icons.public_outlined,
            isSelected: _tempPublishStatus == 'published', primary: AppColors.success,
            onTap: () => setState(() => _tempPublishStatus = 'published')),
        _chip(context, label: '미공개', icon: Icons.lock_outline,
            isSelected: _tempPublishStatus == 'unpublished', primary: AppColors.grey600,
            onTap: () => setState(() => _tempPublishStatus = 'unpublished')),
        _chip(context, label: '예약공개', icon: Icons.schedule_outlined,
            isSelected: _tempPublishStatus == 'pending', primary: AppColors.warning,
            onTap: () => setState(() => _tempPublishStatus = 'pending')),
      ],
    );
  }

  // ─── 날짜 Chips ───────────────────────────────────────────

  Widget _buildDateChips(BuildContext context, Color primary) {
    // [R6-B J27 · A6-D11] 프리셋 = KST 오늘 근무일 키(DateTime.utc 성분) 기준 — 소비부는 성분(연·월·일)·toKstDate 로 읽는다.
    final today = Kst.today();

    final presets = <_DatePreset>[
      _DatePreset('전체', null),
      _DatePreset('오늘', DateTimeRange(start: today, end: today)),
      _DatePreset('이번 주', _thisWeekRange(today)),
      _DatePreset('다음 주', _nextWeekRange(today)),
      _DatePreset('이번 달', _thisMonthRange(today)),
    ];

    final isCustom = _tempDateRange != null &&
        !presets.any((p) => p.range != null && _rangeEquals(p.range!, _tempDateRange!));

    return Wrap(
      spacing: ResponsiveHelper.spacing(context, 8),
      runSpacing: ResponsiveHelper.spacing(context, 8),
      children: [
        ...presets.map((p) => _chip(
              context,
              label: p.label,
              isSelected: p.range == null
                  ? _tempDateRange == null
                  : _tempDateRange != null && _rangeEquals(p.range!, _tempDateRange!),
              primary: primary,
              onTap: () => setState(() => _tempDateRange = p.range),
            )),
        _chip(
          context,
          label: isCustom
              ? '${DateFormat('MM/dd').format(_tempDateRange!.start)} ~ ${DateFormat('MM/dd').format(_tempDateRange!.end)}'
              : '직접 선택',
          icon: isCustom ? Icons.edit_calendar_outlined : Icons.add_outlined,
          isSelected: isCustom,
          primary: primary,
          onTap: _pickCustomRange,
        ),
      ],
    );
  }

  DateTimeRange _thisWeekRange(DateTime today) {
    final monday = Kst.weekStart(today); // [SAME 12-07] today = KST 근무일 키 → 같은 월요일 키
    return DateTimeRange(start: monday, end: monday.add(const Duration(days: 6)));
  }

  DateTimeRange _nextWeekRange(DateTime today) {
    final nextMonday = Kst.addDays(Kst.weekStart(today), 7);
    return DateTimeRange(start: nextMonday, end: nextMonday.add(const Duration(days: 6)));
  }

  DateTimeRange _thisMonthRange(DateTime today) {
    // [R6-B J27] KST 오늘 키의 달 1일 ~ 말일 키(성분).
    final first = Kst.monthStartDay(today);
    final last = Kst.addDays(first, Kst.lastDayOfMonth(today.year, today.month) - 1);
    return DateTimeRange(start: first, end: last);
  }

  bool _rangeEquals(DateTimeRange a, DateTimeRange b) =>
      a.start.year == b.start.year &&
      a.start.month == b.start.month &&
      a.start.day == b.start.day &&
      a.end.year == b.end.year &&
      a.end.month == b.end.month &&
      a.end.day == b.end.day;

  Future<void> _pickCustomRange() async {
    // [R6-B J27] 고를 수 있는 범위 = KST 오늘 키 기준 civil 키(달력 칸과 같은 성분 공간).
    final today = Kst.today();

    final picked = await DateRangePickerBottomSheet.show(
      context: context,
      initialStart: _tempDateRange?.start,
      initialEnd: _tempDateRange?.end,
      title: '날짜 범위 선택',
      subtitle: '조회할 기간을 선택해주세요',
      allowPastDates: !widget.isUserMode,
      minDate: widget.isUserMode ? today : DateTime.utc(2024),
      maxDate: DateTime.utc(today.year + 2),
    );

    if (picked != null) {
      if (!mounted) return;
      setState(() => _tempDateRange = picked);
    }
  }

  // ─── 공통 Chip ────────────────────────────────────────────

  Widget _chip(
    BuildContext context, {
    required String label,
    required bool isSelected,
    required Color primary,
    required VoidCallback onTap,
    IconData? icon,
    bool identity = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        // [DU294 FD2] 칩 터치 48(전에는 약 30)
        constraints: const BoxConstraints(minHeight: 48),
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 10),
          vertical: ResponsiveHelper.spacing(context, 5),
        ),
        decoration: BoxDecoration(
          color: isSelected ? primary.withValues(alpha: 0.1) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? primary : AppColors.grey300,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: ResponsiveHelper.iconSize(context, 13), color: isSelected ? primary : AppColors.textSecondary),
              const SizedBox(width: 4),
            ],
            // [DU294 FD6] 칩 글이 칸보다 길면(큰 글자의 긴 사업장명) 칸 안에서 줄을 바꾼다 — 전에는 오른쪽으로 109px 넘쳤다.
            Flexible(
              child: Text(
                identity ? TextLayout.identity(label) : label,
                semanticsLabel: identity ? label : null,
                style: ResponsiveHelper.smallStyle(
                  context,
                  color: isSelected ? primary : AppColors.grey700,
                ).copyWith(
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── Bottom Bar ───────────────────────────────────────────

  Widget _buildBottomBar(BuildContext context, Color primary) {
    final navBarHeight = MediaQuery.of(context).viewPadding.bottom;
    return Container(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 10),
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 14) + navBarHeight,
      ),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.grey100)),
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => Navigator.pop(context),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.grey700,
                side: BorderSide(color: AppColors.grey300),
                minimumSize: const Size.fromHeight(52), // [DU294 FD5]
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              child: Text('취소', style: ResponsiveHelper.bodyStyle(context)),
            ),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 10)),
          Expanded(
            flex: 2,
            child: ElevatedButton(
              onPressed: _applyFilters,
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: AppColors.textOnDark,
                elevation: 0,
                minimumSize: const Size.fromHeight(52), // [DU294 FD5]
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              child: Text(
                _activeCount > 0 ? '적용 ($_activeCount)' : '적용',
                style: ResponsiveHelper.bodyStyle(context, color: AppColors.textOnDark).copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _resetFilters() {
    setState(() {
      _tempBusiness = null;
      _tempDateRange = null;
      _tempTOType = null;
      _tempPublishStatus = null;
    });
  }

  void _applyFilters() {
    widget.onBusinessChanged(_tempBusiness);
    widget.onDateRangeChanged(_tempDateRange);
    widget.onTOTypeChanged?.call(_tempTOType);
    widget.onPublishStatusChanged?.call(_tempPublishStatus);
    Navigator.pop(context);
  }
}

class _DatePreset {
  final String label;
  final DateTimeRange? range;
  const _DatePreset(this.label, this.range);
}
