part of 'user_job_tab.dart';

// 일자리 탭 — 통합 필터 바텀시트

// ── 통합 필터 바텀시트 ────────────────────────────────────────────────

class _JobFilterSheet extends StatefulWidget {
  const _JobFilterSheet({
    required this.initialFilter,
    required this.onApply,
    required this.availableCities,
    required this.districtMap,
    this.countOf,
    this.hasMore = false,
  });

  final TOFilterState initialFilter;
  final ValueChanged<TOFilterState> onApply;
  final List<String> availableCities;
  final Map<String, List<String>> districtMap;

  /// 시트를 연 순간 고정한 모집단 기준 예상 결과 수 (필터 변경 시 실시간 업데이트)
  /// null이면 "적용하기" 텍스트 사용 — 모르는 결과(로딩·성공 미확정·
  /// 서버조건 변경·읽을 페이지가 남은 0)도 null 이다. 0 은 알려진 '없음'뿐이다.
  final int? Function(TOFilterState)? countOf;

  /// 서버에 아직 로드 안 된 데이터가 있을 때 true → 카운트에 "이상" 표시
  final bool hasMore;

  @override
  State<_JobFilterSheet> createState() => _JobFilterSheetState();
}

class _JobFilterSheetState extends State<_JobFilterSheet> {
  late TOFilterState _local;

  @override
  void initState() {
    super.initState();
    _local = widget.initialFilter;
  }

  Future<void> _pickRegion() async {
    final result = await RegionPickerSheet.show(
      context: context,
      cities: widget.availableCities,
      districtOf: (city) => widget.districtMap[city] ?? [],
      selectedCity: _local.city,
      selectedDistrict: _local.district,
    );
    if (result != null && mounted) {
      setState(() => _local =
          _local.copyWith(city: result.city, district: result.district));
    }
  }

  Future<void> _pickDateRange() async {
    final now = AppClock.now();
    final picked = await DateRangePickerBottomSheet.show(
      context: context,
      initialStart: _local.dateRange?.start,
      initialEnd: _local.dateRange?.end,
      title: '날짜 범위 선택',
      minDate: now,
      maxDate: now.add(const Duration(days: 365)),
    );
    if (picked != null && mounted) {
      setState(() => _local = _local.copyWith(dateRange: picked));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 20),
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 20),
        ResponsiveHelper.spacing(context, 16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 드래그 핸들
          Center(
            child: Container(
              width: 40,
              height: 4,
              margin: EdgeInsets.only(
                  bottom: ResponsiveHelper.spacing(context, 12)),
              decoration: BoxDecoration(
                  color: AppColors.grey300,
                  borderRadius: BorderRadius.circular(2)),
            ),
          ),
          // 타이틀 + 초기화
          Row(
            children: [
              Text('필터',
                  style: ResponsiveHelper.titleStyle(context)
                      .copyWith(fontWeight: FontWeight.bold)),
              const Spacer(),
              TextButton(
                onPressed: () =>
                    setState(() => _local = const TOFilterState()),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 8)),
                ),
                // 초기화 글 grey500(2.68) → 보조색
                child: Text('초기화',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.textSecondary)),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),

          // 가운데 구역만 스크롤한다 — 큰 글자(320·2.0)에서 시트가 화면보다 길어 아래로 128px 넘치고
          //   적용 버튼이 화면 밖으로 나갔다. 손잡이·제목·초기화와 적용 버튼은 고정이다.
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ─ 즐겨찾기
                  _sectionLabel(context, '즐겨찾기'),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  _toggleItem(
                    context, theme,
                    label: '♥ 즐겨찾기만 보기',
                    isSelected: _local.showFavoritesOnly,
                    onTap: () => setState(() => _local = _local.copyWith(
                        showFavoritesOnly: !_local.showFavoritesOnly)),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                  // ─ 근무 유형
                  _sectionLabel(context, '근무 유형'),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  Row(children: [
                    _typeChip(context, theme, null, '전체'),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    _typeChip(context, theme, 'flex', '단기'),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    _typeChip(context, theme, 'contract', '장기'),
                  ]),
                  SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                  // ─ 지역
                  _sectionLabel(context, '지역'),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  _rowSelector(
                    context, theme,
                    label: _local.city != null
                        ? (_local.district != null
                            ? '${_local.city} ${_local.district}'
                            : _local.city!)
                        : '전체 지역',
                    isSet: _local.city != null,
                    onTap: _pickRegion,
                    onClear: _local.city != null
                        ? () => setState(() => _local = _local.clearRegion())
                        : null,
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                  // ─ 날짜 범위
                  _sectionLabel(context, '날짜 범위'),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  _rowSelector(
                    context, theme,
                    label: _local.dateRange != null
                        ? '${_fmt(_local.dateRange!.start)} ~ ${_fmt(_local.dateRange!.end)}'
                        : '전체 날짜',
                    isSet: _local.dateRange != null,
                    onTap: _pickDateRange,
                    onClear: _local.dateRange != null
                        ? () => setState(
                            () => _local = _local.copyWith(clearDateRange: true))
                        : null,
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                  // ─ 정렬
                  _sectionLabel(context, '정렬'),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  Row(children: [
                    _sortChip(context, theme, 'createdAt', '최신순'),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    _sortChip(context, theme, 'date', '마감임박순'),
                  ]),
                ],
              ),
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 20)),

          // ─ 적용 — 로컬 목록 기준 결과 수 실시간 표시
          // countOf가 있으면 "N개 일자리 보기", 없으면 "적용하기"
          // hasMore=true(미로드 페이지 있음)이면 "N개 이상" 표시
          () {
            final count = widget.countOf?.call(_local);
            final String label;
            if (count == null) {
              label = '적용하기';
            } else if (count == 0) {
              label = '조건에 맞는 공고 없음';
            } else if (widget.hasMore) {
              label = '$count개 이상의 일자리 보기';
            } else {
              label = '$count개 일자리 보기';
            }
            return SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: count == 0
                    ? null
                    : () {
                        Navigator.pop(context);
                        widget.onApply(_local);
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primaryColor,
                  foregroundColor: AppColors.textOnDark,
                  disabledBackgroundColor: AppColors.grey200,
                  // 비활성 글 grey500(#EEEEEE 위 2.31) → 보조색, 주 버튼 높이 52
                  disabledForegroundColor: AppColors.textSecondary,
                  minimumSize: const Size.fromHeight(52),
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 14)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  elevation: 0,
                ),
                child: Text(
                  label,
                  style: ResponsiveHelper.bodyStyle(context).copyWith(
                    fontWeight: FontWeight.bold,
                    color: count == 0 ? AppColors.textSecondary : AppColors.textOnDark,
                  ),
                ),
              ),
            );
          }(),
        ],
      ),
    );
  }

  // 구역 제목 — 다른 시트(DU268·269·272)와 같은 16 bold 본문색(글자만).
  Widget _sectionLabel(BuildContext context, String label) => Text(
        label,
        style: ResponsiveHelper.bodyStyle(context).copyWith(
          fontSize: 16,
          fontWeight: FontWeight.bold,
          color: AppColors.textPrimary,
        ),
      );

  Widget _toggleItem(
    BuildContext context,
    ThemeData theme, {
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) =>
      GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          // 터치 48(글은 세로 가운데), 비선택 글 grey600 → 보조색. 선택 모양(대표색 채움·흰 글)은 그대로.
          constraints: const BoxConstraints(minHeight: 48),
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 16),
            vertical: ResponsiveHelper.spacing(context, 9),
          ),
          decoration: BoxDecoration(
            color: isSelected ? theme.primaryColor : Colors.transparent,
            border: Border.all(
                color: isSelected ? theme.primaryColor : AppColors.grey300),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  style: ResponsiveHelper.smallStyle(context).copyWith(
                    color: isSelected ? AppColors.textOnDark : AppColors.textSecondary,
                    fontWeight:
                        isSelected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _typeChip(
      BuildContext context, ThemeData theme, String? value, String label) {
    final isSelected = _local.type == value;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() =>
            _local = _local.copyWith(type: value, clearType: value == null)),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          // 터치 48(글은 가운데), 비선택 글 grey600 → 보조색. 선택 모양은 그대로.
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(
              vertical: ResponsiveHelper.spacing(context, 10)),
          decoration: BoxDecoration(
            color: isSelected ? theme.primaryColor : Colors.transparent,
            border: Border.all(
                color:
                    isSelected ? theme.primaryColor : AppColors.grey300),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: ResponsiveHelper.smallStyle(context).copyWith(
              color: isSelected ? AppColors.textOnDark : AppColors.textSecondary,
              fontWeight:
                  isSelected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sortChip(
      BuildContext context, ThemeData theme, String value, String label) {
    final isSelected = _local.sortBy == value;
    return Expanded(
      child: GestureDetector(
        onTap: () =>
            setState(() => _local = _local.copyWith(sortBy: value)),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          // 터치 48(글은 가운데), 비선택 글 grey600 → 보조색. 선택 모양은 그대로.
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(
              vertical: ResponsiveHelper.spacing(context, 10)),
          decoration: BoxDecoration(
            color: isSelected ? theme.primaryColor : Colors.transparent,
            border: Border.all(
                color:
                    isSelected ? theme.primaryColor : AppColors.grey300),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: ResponsiveHelper.smallStyle(context).copyWith(
              color: isSelected ? AppColors.textOnDark : AppColors.textSecondary,
              fontWeight:
                  isSelected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Widget _rowSelector(
    BuildContext context,
    ThemeData theme, {
    required String label,
    required bool isSet,
    required VoidCallback onTap,
    VoidCallback? onClear,
  }) =>
      InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        // 행 최소 52. 빈 행 글 grey600(4.41) → 보조색, 꺾쇠 grey400(1.80) → textTertiary,
        //   지우기 '×' 16×16 → 48×48 누름(IconButton, 보조색). 지우기는 행(선택기 열기)과 따로 눌린다.
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: EdgeInsets.only(
            left: ResponsiveHelper.spacing(context, 14),
            right: ResponsiveHelper.spacing(context, onClear != null ? 2 : 14),
          ),
          decoration: BoxDecoration(
            color: isSet
                ? theme.primaryColor.withValues(alpha: 0.06)
                : AppColors.grey50,
            border: Border.all(
              color: isSet
                  ? theme.primaryColor.withValues(alpha: 0.4)
                  : AppColors.grey200,
            ),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 12)),
                  child: Text(
                    label,
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                      color: isSet ? theme.primaryColor : AppColors.textSecondary,
                      fontWeight:
                          isSet ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ),
              ),
              if (onClear != null)
                IconButton(
                  onPressed: onClear,
                  tooltip: '지우기',
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: const Icon(Icons.close,
                      size: 18, color: AppColors.textSecondary),
                )
              else
                const Icon(Icons.chevron_right,
                    size: 18, color: AppColors.textTertiary),
            ],
          ),
        ),
      );

  String _fmt(DateTime dt) => '${dt.month}/${dt.day}';
}
