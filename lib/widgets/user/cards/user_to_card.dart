import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../models/core/to_model.dart';
import '../../../models/core/work_detail_model.dart';
import '../../../models/core/application_model.dart';
import '../../../models/core/slot_model.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/expected_daily_wage.dart';
import '../../../utils/navigation_helper.dart';
import '../../../utils/toast_helper.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_text_styles.dart';
import '../../../providers/user_provider.dart';
import '../../work_type_icon.dart';
import 'job_image_placeholder.dart';
import '../../common/tax_deduction_badge.dart';
import '../../common/first_line_icon.dart';
import '../../common/loading_widget.dart';
import '../../../screens/common/job_posting_screen.dart';
import '../../dialogs/apply/apply_work_dialog.dart';
import '../../dialogs/apply/application_relation.dart';
import '../../../utils/action_guard.dart';
import '../../../time/time.dart';
import '../../../presentation/money_format.dart';
import '../../../presentation/presentation.dart' show StatusPresentations;

part 'user_to_card_compact.dart';
part 'user_to_card_expanded.dart';
part 'user_to_card_navigation.dart';

/// 지원자용 TO 카드
///
/// [compact = false] 기본 모드:
///   접힌 상태: 급여·날짜+시간·위치·모집현황 한눈에
///   펼친 상태:
///     - flex TO → 날짜별 슬롯 목록 (슬롯별 지원 버튼)
///     - contract TO → 공고 설명 + 업무 목록
///   카드 상호 비활성화: isAnyOtherExpanded=true 시 반투명 처리
///
/// 탐색 전용 모드 (일자리 탭 목록):
///   왼쪽 컬러바·펼침 없음. 카드 전체 탭 → JobPostingScreen 이동.
///   selectedNotifier / onFetchWorkDetails / onFetchSlots 불필요.
class UserTOCard extends StatefulWidget {
  const UserTOCard({
    super.key,
    required this.to,
    required this.myApplications,
    required this.onApplySuccess,
    this.compact = false,
    this.showBusinessImage = false,
    this.selectedNotifier,
    this.onFetchWorkDetails,
    this.workDetails,
    this.slots,
    this.onFetchSlots,
    this.selectedDate,
  });

  final TOModel to;
  final List<ApplicationModel> myApplications;
  final VoidCallback onApplySuccess;

  /// true: 탐색 전용 컴팩트 카드 — 확장 없음, 카드 탭 시 상세 화면으로 이동
  final bool compact;

  /// [IMG1 · 판정302 §6] compact 카드 왼쪽 정사각 사업장 대표사진 칸(근로자 일자리 탭 목록만 켬).
  ///   사진 = 공고의 서버 썸네일 스냅샷(`TOModel.businessImageThumbnailUrl` · 256px) 하나뿐 —
  ///   원본·업무사진·다른 사업장 사진 대체 0. 없음/실패/불러오는 중 = 업무유형 아이콘 자리표시.
  final bool showBusinessImage;

  /// 목록이 고르고 있는 **하루**. 상세로 그대로 넘긴다.
  ///   상세는 이 날짜로 슬롯을 **다시 읽는다**(`_slot` 이 전달값보다 우선) —
  ///   넘기는 것은 "어느 날을 보고 있었는가"뿐이고 수치는 목적지가 만든다.
  final DateTime? selectedDate;

  /// 화면 전체 공유 선택 상태 — value == to.id 이면 이 카드가 펼쳐짐
  /// compact=false 일 때만 사용. ValueNotifier 방식: 탭 시 해당 카드 2개만 rebuild
  final ValueNotifier<String?>? selectedNotifier;

  // contract TO용 (compact=false)
  final List<WorkDetailModel>? workDetails;
  final Future<List<WorkDetailModel>> Function(String toId)? onFetchWorkDetails;

  // flex TO용 슬롯 (compact=false)
  final List<SlotModel>? slots;
  final Future<List<SlotModel>> Function(String toId)? onFetchSlots;

  @override
  State<UserTOCard> createState() => _UserTOCardState();
}

class _UserTOCardState extends State<UserTOCard> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  bool _isFetching = false;
  bool _isFetchingSlots = false;
  bool _isApplyLoading = false;
  DateTime _buildNow = AppClock.now();

  // 빌드마다 재계산 방지 — myApplications/to 변경 시에만 갱신
  late bool _cachedHasApplied;
  late String _cachedTimeAgo;
  // M3: _hasAppliedForSlot O(n) → O(1) 조회용 사전 계산 Set
  late Set<String> _appliedSlotIds;
  late Set<String> _appliedDateKeys;

  List<WorkDetailModel> get _workDetails => widget.workDetails ?? const [];
  bool get _showLoading => _isFetching && _workDetails.isEmpty;
  bool get _showSlotsLoading => _isFetchingSlots && (widget.slots == null || widget.slots!.isEmpty);

  // ValueNotifier 기반 선택 상태 — 탭 시 전체 화면 setState 없이 이 카드만 rebuild
  // compact=true 이면 selectedNotifier가 null → 항상 false
  bool get _isSelected =>
      widget.selectedNotifier?.value == widget.to.id;

  void _onSelectionChanged() {
    if (_isSelected) {
      // 이 카드가 선택됨 → 필요 시 데이터 fetch
      if (widget.to.isFlexType) {
        if (widget.slots == null) _fetchSlots();
      } else {
        if (widget.workDetails == null) _fetch();
      }
    }
    // ValueListenableBuilder가 rebuild를 처리하므로 setState 불필요
  }

  @override
  void initState() {
    super.initState();
    _cachedHasApplied = _computeHasApplied();
    _cachedTimeAgo    = _computeTimeAgo();
    _rebuildAppliedSets();
    // compact 모드에서는 selectedNotifier가 null — addListener 생략
    if (!widget.compact) {
      widget.selectedNotifier?.addListener(_onSelectionChanged);
    }
  }

  @override
  void dispose() {
    if (!widget.compact) {
      widget.selectedNotifier?.removeListener(_onSelectionChanged);
    }
    super.dispose();
  }

  // M3: 슬롯별 지원 여부를 O(1)로 조회하기 위한 Set 사전 계산
  void _rebuildAppliedSets() {
    final slotIds = <String>{};
    final dateKeys = <String>{};
    for (final app in widget.myApplications) {
      // [SIM-EXPIRED-JOB-CARD] 관계 판정은 공용 resolver 가 한다(EXPIRED·종료 결정 = 관계 아님).
      if (!ApplicationRelationResolver.holdsRelation(app)) continue;
      if (app.toId?.isNotEmpty == true && app.toId != widget.to.id) continue;
      if (app.slotId?.isNotEmpty == true) {
        slotIds.add(app.slotId!);
      } else {
        final d = app.workDate;
        dateKeys.add('${d.year}-${d.month}-${d.day}');
      }
    }
    _appliedSlotIds = slotIds;
    _appliedDateKeys = dateKeys;
  }

  bool _computeHasApplied() => widget.myApplications.any((app) {
        if (!ApplicationRelationResolver.holdsRelation(app)) return false;
        if (app.toId?.isNotEmpty == true) return app.toId == widget.to.id;
        return _legacyMatch(app);
      });

  String _computeTimeAgo() {
    // 공개된 시각 기준 — 초안으로 만든 뒤 늦게 공개한 공고가 '58분 전'으로 보였다(N 스모크).
    final now = AppClock.now();
    final diff = now.difference(widget.to.postedAt(now: now));
    if (diff.inMinutes < 60) return '${diff.inMinutes}분 전';
    if (diff.inHours < 24) return '${diff.inHours}시간 전';
    return '${diff.inDays}일 전';
  }

  // ── 위젯 업데이트 ────────────────────────────────────

  @override
  void didUpdateWidget(UserTOCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _buildNow = AppClock.now(); // 위젯 갱신 시 시간 캐시 동기화 — build() 내 상태 변이 방지
    // 지원 목록 또는 TO가 바뀌면 캐시 갱신
    // identical 비교 외 length도 확인 — 같은 List 객체에 항목이 추가/제거된 경우 포착
    if (!identical(widget.myApplications, oldWidget.myApplications) ||
        widget.myApplications.length != oldWidget.myApplications.length ||
        widget.to.id != oldWidget.to.id) {
      _cachedHasApplied = _computeHasApplied();
      _rebuildAppliedSets(); // M3
    }
    if (widget.to.createdAt != oldWidget.to.createdAt ||
        widget.to.postedAt() != oldWidget.to.postedAt()) {
      _cachedTimeAgo = _computeTimeAgo();
    }
    // 선택 상태 변경 시 fetch는 _onSelectionChanged 리스너에서 처리
    // 부모 캐시에서 데이터가 들어옴 → 로딩 종료
    if (widget.workDetails != null && oldWidget.workDetails == null && _isFetching) {
      setState(() => _isFetching = false);
    }
    if (widget.slots != null && oldWidget.slots == null && _isFetchingSlots) {
      setState(() => _isFetchingSlots = false);
    }
  }

  Future<List<WorkDetailModel>> _fetch() async {
    if (_isFetching) return widget.workDetails ?? const [];
    setState(() => _isFetching = true);
    try {
      return await widget.onFetchWorkDetails!(widget.to.id);
    } finally {
      if (mounted) setState(() => _isFetching = false);
    }
  }

  Future<List<SlotModel>> _fetchSlots() async {
    if (widget.onFetchSlots == null) return [];
    if (_isFetchingSlots) return widget.slots ?? [];
    setState(() => _isFetchingSlots = true);
    try {
      return await widget.onFetchSlots!(widget.to.id);
    } finally {
      if (mounted) setState(() => _isFetchingSlots = false);
    }
  }

  // ── 지원 상태 ─────────────────────────────────────────

  bool get _hasApplied => _cachedHasApplied;

  bool _legacyMatch(ApplicationModel app) {
    final to = widget.to;
    if (app.businessId != to.businessId || app.toTitle != to.title) return false;
    if (to.isLongTerm) return true;
    return app.workDate.year == to.date.year &&
        app.workDate.month == to.date.month &&
        app.workDate.day == to.date.day;
  }

  // M3: O(n) → O(1) — _rebuildAppliedSets()로 사전 계산된 Set 조회
  bool _hasAppliedForSlot(SlotModel slot) {
    if (_appliedSlotIds.contains(slot.id)) return true;
    final key = '${slot.date.year}-${slot.date.month}-${slot.date.day}';
    return _appliedDateKeys.contains(key);
  }

  ApplicationModel? _appForWork(WorkDetailModel work) {
    try {
      return widget.myApplications.firstWhere((app) {
        if (app.selectedWorkType != work.workType || app.startTime != work.startTime) {
          return false;
        }
        if (!ApplicationRelationResolver.holdsRelation(app)) return false;
        if (app.toId?.isNotEmpty == true) return app.toId == widget.to.id;
        return _legacyMatch(app);
      });
    } catch (_) {
      return null;
    }
  }

  // ── 마감 임박 ─────────────────────────────────────────

  bool get _isUrgent {
    // contract TO: TO 레벨 applicationDeadline 기준
    if (!widget.to.isFlexType) return widget.to.isDeadlineUrgent;
    // flex TO: 로드된 슬롯 중 24시간 내 마감 슬롯 존재 여부
    final slots = widget.slots;
    if (slots == null) return false;
    final now = _buildNow;
    return slots.any((s) {
      if (s.isEffectivelyClosed) return false;
      final dl = s.applicationDeadline;
      if (dl == null) return false;
      final diff = dl.difference(now);
      return diff.inSeconds > 0 && diff.inHours <= 24;
    });
  }

  // ── 표시 문자열 ───────────────────────────────────────

  String get _dateText {
    final to = widget.to;
    if (!to.isLongTerm) return FormatHelper.formatDateCompact(to.date);

    // custom: 관리자가 직접 지정한 고정 기간
    if (to.contractPeriodType == 'custom') {
      if (to.rangeStart != null && to.rangeEnd != null) {
        return '${FormatHelper.formatDateCompact(to.rangeStart!)} ~ '
            '${FormatHelper.formatDateCompact(to.rangeEnd!)}';
      }
      return FormatHelper.formatDateCompact(to.date);
    }

    // preset 신규 정책: 근무 시작 가능기간 표시
    if (to.hasWorkStartAvailableRange) {
      return '${FormatHelper.formatDateCompact(to.workStartAvailableFrom!)} ~ '
          '${FormatHelper.formatDateCompact(to.workStartAvailableUntil!)}';
    }

    // legacy: rangeStart ~ rangeEnd (구 데이터 호환)
    if (to.rangeStart != null && to.rangeEnd != null) {
      return '${FormatHelper.formatDateCompact(to.rangeStart!)} ~ '
          '${FormatHelper.formatDateCompact(to.rangeEnd!)}';
    }

    return FormatHelper.formatDateCompact(to.date);
  }

  // [F293-WAGE-01] 이 카드가 대표하는 업무 집합(to.workDetails — 기존 min/max 와 같은 집합) 각각을 환산한 범위.
  ExpectedWageRange get _expected => ExpectedWageRange.ofWorkDetails(widget.to.workDetails);

  /// 하루 예상 주금액 — 시급 업무가 있을 때만(아니면 null · 기존 표시).
  String? get _expectedDaily => ExpectedWageText.dailyRange(_expected);

  String get _wageLabel {
    final r = _expected;
    // 시급·다른 유형이 섞이면 첫 업무 유형으로 전체를 부르지 않는다.
    if (r.mixed) return '급여';
    if (_expectedDaily != null) return ExpectedWageText.rateRange(r) ?? '시급';
    return widget.to.wageType != null
        ? FormatHelper.getWageTypeLabel(widget.to.wageType!)
        : '급여';
  }

  String get _wageAmount {
    final to = widget.to;
    final daily = _expectedDaily;
    if (daily != null) return daily;
    if (to.maxWage == null) return '-';
    // 누락 단가(모델 0)를 '0원' 으로 말하지 않는다.
    if (to.maxWage! <= 0) return ExpectedWageText.wageUnknown;
    if (to.minWage == to.maxWage) return FormatHelper.formatWage(to.maxWage!);
    return '~${Money.won(to.maxWage!)}';
  }

  String get _location => FormatHelper.formatLocation(
        address: widget.to.businessAddress,
        city: widget.to.businessCity,
        district: widget.to.businessDistrict,
      );

  String get _timeAgo => _cachedTimeAgo;

  String? get _workHint {
    final list = widget.to.workDetails;
    if (list.isEmpty) return null;
    if (list.length == 1) return list.first.workType;
    return '${list.first.workType} 외 ${list.length - 1}개';
  }

  String? get _recruitText {
    // Flex TO: 인원 합산은 의미 없음 (날짜별 인원이 다를 수 있음)
    // → 공개된 날파 수로 표시
    if (widget.to.isFlexType) {
      final slots = widget.slots;
      if (slots != null && slots.isNotEmpty) {
        // 슬롯 로드됨: 현재 공개 + 비마감 날파 수
        final now = AppClock.now();
        final openCount = slots.where((s) =>
          !s.isEffectivelyClosed &&
          (s.visibleFrom == null || !s.visibleFrom!.isAfter(now))
        ).length;
        if (openCount > 0) return '$openCount개 날파';
      }
      // 슬롯 미로드: totalSlots(전체 날파 수) fallback
      final total = widget.to.totalSlots;
      return total > 0 ? '$total개 날파' : null;
    }
    // Contract TO: 기존 N/M명 표시
    final req = widget.to.totalRequired;
    if (req <= 0) return null;
    return '${widget.to.totalConfirmed}/$req명';
  }

  // ── compact 모드 전용 표시 ──────────────────────────────

  /// compact 모드 날짜 텍스트
  /// flex TO 복수 날파: "8/12(수) 외 9일"
  /// flex TO 단일: "8/12(수)"
  /// contract TO custom: "8/12(수) ~ 9/30(화)" (고정 기간)
  /// contract TO preset 신규: "8/12(수) ~ 9/30(화)" (시작 가능기간)
  /// contract TO legacy: "8/12(수) ~ 9/30(화)"
  String get _compactDateText {
    final to = widget.to;
    if (!to.isLongTerm) {
      // flex TO
      final total = to.totalSlots;
      final first = FormatHelper.formatDateCompact(to.date);
      if (total <= 1) return first;
      return '$first 외 ${total - 1}일';
    }

    // custom: 고정 기간
    if (to.contractPeriodType == 'custom') {
      if (to.rangeStart != null && to.rangeEnd != null) {
        return '${FormatHelper.formatDateCompact(to.rangeStart!)} ~ '
            '${FormatHelper.formatDateCompact(to.rangeEnd!)}';
      }
      return FormatHelper.formatDateCompact(to.date);
    }

    // preset 신규 정책: 근무 시작 가능기간
    if (to.hasWorkStartAvailableRange) {
      return '${FormatHelper.formatDateCompact(to.workStartAvailableFrom!)} ~ '
          '${FormatHelper.formatDateCompact(to.workStartAvailableUntil!)}';
    }

    // legacy
    if (to.rangeStart != null && to.rangeEnd != null) {
      return '${FormatHelper.formatDateCompact(to.rangeStart!)} ~ '
          '${FormatHelper.formatDateCompact(to.rangeEnd!)}';
    }

    return FormatHelper.formatDateCompact(to.date);
  }

  /// compact 모드 시간 텍스트
  /// 업무 없거나 모두 같은 시간 → "09:00 ~ 18:00" 반환
  /// 시간이 다르면 null → _compactWorkSuffix 사용
  String? get _compactTimeText {
    final wds = widget.to.workDetails;
    if (wds.isEmpty) {
      final tr = widget.to.timeRange;
      return tr.startsWith('--') ? null : tr;
    }
    if (wds.length == 1) return wds.first.timeRange;
    final first = wds.first;
    final allSame = wds.every(
        (wd) => wd.startTime == first.startTime && wd.endTime == first.endTime);
    if (allSame) return first.timeRange;
    return null;
  }

  /// 업무·시간이 여러 종류일 때 대체 문구 (ex. "업무 2종")
  String? get _compactWorkSuffix {
    final wds = widget.to.workDetails;
    if (wds.length <= 1) return null;
    final first = wds.first;
    final allSame = wds.every(
        (wd) => wd.startTime == first.startTime && wd.endTime == first.endTime);
    if (allSame) return null;
    return '업무 ${wds.length}종';
  }

  /// compact 모드 모집 현황 텍스트
  /// flex TO: null (날짜 텍스트가 날파 수 표현)
  /// contract TO: "잔여 N명" / "모집 마감"
  String? get _compactRecruitText {
    if (widget.to.isFlexType) return null;
    final req = widget.to.totalRequired;
    if (req <= 0) return null;
    final remaining = req - widget.to.totalConfirmed;
    if (remaining <= 0) return '모집 마감';
    return '잔여 $remaining명';
  }

  /// compact 모드 급여 표시
  /// 여러 업무 급여가 다르면 최솟값 기준 "70,000원~"
  String get _compactWageAmount {
    final to = widget.to;
    final daily = _expectedDaily;
    if (daily != null) return daily;
    if (to.maxWage == null) return '-';
    // 누락 단가(모델 0)를 '0원' · '0원~' 으로 말하지 않는다.
    if (to.maxWage! <= 0) return ExpectedWageText.wageUnknown;
    if (to.minWage == null || to.minWage == to.maxWage) {
      return FormatHelper.formatWage(to.maxWage!);
    }
    if (to.minWage! <= 0) return '~${Money.won(to.maxWage!)}';
    return '${Money.won(to.minWage!)}~';
  }

  // ── Build ──────────────────────────────────────────────

  // 탭 시 선택 토글 — selectedNotifier.value 변경만으로 ValueListenableBuilder가 rebuild 처리
  void _toggleSelection() {
    final id = widget.to.id;
    final notifier = widget.selectedNotifier!;
    notifier.value = notifier.value == id ? null : id;
  }

  @override
  Widget build(BuildContext context) {
    // compact 모드: 컴팩트 카드 바로 반환 (ValueListenableBuilder 불필요)
    if (widget.compact) return _buildCompactCard(context);

    // 일반 모드: ValueListenableBuilder — 선택 상태가 바뀔 때 이 카드(2개 최대)만 rebuild
    return ValueListenableBuilder<String?>(
      valueListenable: widget.selectedNotifier!,
      builder: (context, selectedId, _) {
        final isSelected = selectedId == widget.to.id;
        final isAnyOtherExpanded =
            selectedId != null && selectedId != widget.to.id;
        return _buildCard(context, isSelected, isAnyOtherExpanded);
      },
    );
  }

  // ── 일반 카드 (compact=false) ───────────────────────────────────────

  Widget _buildCard(
      BuildContext context, bool isSelected, bool isAnyOtherExpanded) {
    final theme = Theme.of(context);
    final to = widget.to;
    final barColor = to.isLongTerm ? AppColors.longTerm : AppColors.shortTerm;

    final card = Card(
        margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
        elevation: isSelected ? 2 : 0.5,
        shadowColor: AppColors.shadow08, // [R6-B J38] 그림자 검정 0.08 = 토큰
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: isSelected ? theme.primaryColor : AppColors.border,
            width: isSelected ? 1.5 : 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            // 왼쪽 컬러바
            Positioned(
              left: 0, top: 0, bottom: 0,
              child: Container(
                width: ResponsiveHelper.spacing(context, 5),
                color: barColor,
              ),
            ),
            Padding(
              padding: EdgeInsets.only(left: ResponsiveHelper.spacing(context, 5)),
              child: InkWell(
                onTap: _toggleSelection,
                child: Container(
                  color: isSelected
                      ? theme.primaryColor.withValues(alpha: 0.02)
                      : AppColors.surface,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 접힌 영역
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          ResponsiveHelper.spacing(context, 12),
                          ResponsiveHelper.spacing(context, 10),
                          ResponsiveHelper.spacing(context, 12),
                          0,
                        ),
                        child: _buildCollapsed(context, theme),
                      ),
                      // 펼치기 바
                      _buildExpandBar(context, isSelected),
                      // 펼친 영역
                      AnimatedSize(
                        duration: const Duration(milliseconds: 280),
                        curve: Curves.easeInOutCubic,
                        alignment: Alignment.topCenter,
                        clipBehavior: Clip.antiAlias,
                        child: isSelected
                            ? TweenAnimationBuilder<double>(
                                tween: Tween(begin: 0.0, end: 1.0),
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeIn,
                                builder: (context, opacity, child) =>
                                    Opacity(opacity: opacity, child: child!),
                                child: Column(children: [
                                  const Divider(height: 1, color: AppColors.grey100),
                                  _buildExpanded(context),
                                ]),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
    );
    if (!isAnyOtherExpanded) return card;
    return AnimatedOpacity(
      opacity: 0.5,
      duration: const Duration(milliseconds: 200),
      child: card,
    );
  }

  // ── 접힌 상태 ──────────────────────────────────────────

  Widget _buildCollapsed(BuildContext context, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTopRow(context, theme),
        SizedBox(height: ResponsiveHelper.spacing(context, 6)),
        // [DU450] B 에서 '물류센터 장기 근 / 무'처럼 음절에서 끊겼다 — 이름 규칙(낱말 단위 · 긴 낱말은 가운데에서만 · 읽기는 원문).
        Text(
          TextLayout.identity(widget.to.title),
          semanticsLabel: widget.to.title,
          style: ResponsiveHelper.titleStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            height: 1.3,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 6)),
        _buildDateTimeRow(context),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        Container(height: 1, color: AppColors.grey100),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        _buildWageRow(context),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        _buildActionRow(context, theme),
        SizedBox(height: ResponsiveHelper.spacing(context, 10)),
      ],
    );
  }

  Widget _buildTopRow(BuildContext context, ThemeData theme) {
    // 위치 · 사업장명 합치기 (단기/고정 공통 — 별도 사업장명 행 제거)
    final loc = _location.isNotEmpty ? _location : '위치 미정';
    final biz = widget.to.businessName;
    final locationBiz = biz.isNotEmpty ? '$loc · $biz' : loc;

    // [SCALE-BALANCE.34] 큰 글자에서 한 줄에 위치·등록시각·지원완료·찜을 다 넣어 위치가 '위치 …' 로 사라졌다(392·2.0 기기).
    //   기본 배치가 들어가지 않으면 위치 줄을 넓게 쓰고(낱말 단위 줄바꿈), 나머지는 다음 줄로.
    if (!_rowFits(context, 330)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _typeBadge(context),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          // [SCALE-BALANCE.34] 핀은 위치 첫 줄 높이 가운데에.
          Padding(padding: EdgeInsets.only(top: ((MediaQuery.textScalerOf(context).scale(13) * 1.4 - ResponsiveHelper.iconSize(context, 13)) / 2).clamp(0.0, 30.0)), child: Icon(Icons.location_on,
              size: ResponsiveHelper.iconSize(context, 13), color: theme.primaryColor)),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Expanded(
            child: Text(
              TextLayout.phrases(locationBiz),
              semanticsLabel: locationBiz,
              style: ResponsiveHelper.smallStyle(context).copyWith(
                fontWeight: FontWeight.w500, color: theme.primaryColor),
            ),
          ),
        ]),
        // [DU458] 게시 시각 grey400(1.88) → textTertiary — 같은 카드 인원 · 요약(DU450)과 같은 보조 글자.
        Row(children: [
          Flexible(
            child: Text(_timeAgo,
                style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary)),
          ),
          ..._statusBadgeWidgets(context),
          const Spacer(),
          _buildFavoriteButton(context),
        ]),
      ]);
    }

    return Row(
      children: [
        _typeBadge(context),
        SizedBox(width: ResponsiveHelper.spacing(context, 8)),
        Icon(Icons.location_on,
            size: ResponsiveHelper.iconSize(context, 13),
            color: theme.primaryColor),
        SizedBox(width: ResponsiveHelper.spacing(context, 3)),
        Expanded(
          child: Text(
            locationBiz,
            style: ResponsiveHelper.smallStyle(context).copyWith(
              fontWeight: FontWeight.w500,
              color: theme.primaryColor,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        // 등록 시간 — 헤더 우측 (사업장명 행 제거로 이동)
        // Flexible 필수: overflow:ellipsis는 bounded constraint에서만 동작
        SizedBox(width: ResponsiveHelper.spacing(context, 6)),
        Flexible(
          fit: FlexFit.loose,
          child: Text(
            _timeAgo,
            // [DU458] grey400(1.88) → textTertiary(좁은 배치와 같다).
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ..._statusBadgeWidgets(context),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        _buildFavoriteButton(context),
      ],
    );
  }

  /// 찜 — [receiver] 가 있으면 그 크기의 독립 터치 영역([D316 §4.2] compact 카드 48×48). 없으면 기존 36·s.
  Widget _buildFavoriteButton(BuildContext context, {double? receiver}) {
    return Selector<UserProvider, bool>(
      selector: (_, p) => p.isFavoriteTo(widget.to.id),
      builder: (ctx, isFav, _) => GestureDetector(
        onTap: () => ctx.read<UserProvider>().toggleFavoriteTo(widget.to.id),
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          key: receiver != null ? const ValueKey('compact-card-favorite') : null,
          width: receiver ?? ResponsiveHelper.spacing(ctx, 36),
          height: receiver ?? ResponsiveHelper.spacing(ctx, 36),
          child: Center(
            child: Icon(
              isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              size: ResponsiveHelper.iconSize(ctx, 18),
              // [DU458] 비활성 하트 grey300(누를 수 있는 아이콘인데 거의 안 보임) → textSecondary(DU310 user_job_tab 비활성 하트와 같다).
              color: isFav ? AppColors.error : AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _statusBadgeWidgets(BuildContext context) {
    return [
      if (_hasApplied) ...[
        SizedBox(width: ResponsiveHelper.spacing(context, 6)),
        // [DU457] success 채움 + 흰 글자(2.78) → 지원 대화 업무 카드(WorkSelectionCard · DU274 WC3)의 '지원완료'와 같은 infoBg/infoDeep(7.56).
        _pill(context, StatusPresentations.applied.short, StatusPresentations.applied.bg, StatusPresentations.applied.fg), // [12-07 U5]
      ],
      if (_isUrgent) ...[
        SizedBox(width: ResponsiveHelper.spacing(context, 6)),
        _pill(context, '마감임박', AppColors.warningDark, AppColors.textOnDark),
      ],
    ];
  }

  /// [SCALE-BALANCE.34] 기본 배치(한 줄)가 들어가는가 — 카드 일반·compact 가 같은 기준을 쓴다.
  ///   [IMG1] [inset] = 같은 줄 왼쪽을 사진 칸이 차지한 폭(compact 사진 칸 옆 줄).
  bool _rowFits(BuildContext context, double base, {double inset = 0}) =>
      TextLayout.fits(context, MediaQuery.sizeOf(context).width - 56 - inset, base);

  /// [SCALE-BALANCE.34] 아이콘 + 한 덩어리 글자(안에서는 줄을 바꾸지 않는다).
  Widget _chunk(BuildContext context, IconData? icon, String text, TextStyle style) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: ResponsiveHelper.iconSize(context, 13), color: AppColors.grey500),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        ],
        Flexible(child: Text(TextLayout.unit(text), semanticsLabel: text, style: style)),
      ]);

  /// [SCALE-BALANCE.34] 덩어리들을 한 줄에, 모자라면 덩어리째 다음 줄로 — 말줄임 없음.
  Widget _chunkWrap(BuildContext context, List<Widget> chunks) => Wrap(
        spacing: ResponsiveHelper.spacing(context, 10),
        runSpacing: ResponsiveHelper.spacing(context, 2),
        crossAxisAlignment: WrapCrossAlignment.center,
        children: chunks,
      );

  Widget _buildDateTimeRow(BuildContext context) {
    final timeRange = widget.to.timeRange;
    final showTime = !timeRange.startsWith('--');

    // [SCALE-BALANCE.34] 큰 글자에서 '09:00 ~ 13:…' 으로 시간이 잘렸다 — 날짜·시간·요일을 각각 한 덩어리로 두고
    //   한 줄에 안 들어가면 덩어리째 다음 줄로(말줄임 없음). 기본 배치가 들어가면 예전 그대로.
    if (!_rowFits(context, 300)) {
      final st = ResponsiveHelper.smallStyle(context, color: AppColors.grey700);
      return _chunkWrap(context, [
        _chunk(context, Icons.calendar_today, _dateText, st.copyWith(fontWeight: FontWeight.w500)),
        if (showTime) _chunk(context, Icons.schedule, timeRange, st),
        if (widget.to.isLongTerm && widget.to.workDays.isNotEmpty)
          _chunk(context, null, widget.to.workDaysLabel, ResponsiveHelper.smallStyle(context, color: AppColors.grey600)),
      ]);
    }

    return Row(
      children: [
        Icon(Icons.calendar_today,
            size: ResponsiveHelper.iconSize(context, 13),
            color: AppColors.grey500),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        Flexible(
          child: Text(
            _dateText,
            style: ResponsiveHelper.smallStyle(context,
                color: AppColors.grey700, fontWeight: FontWeight.w500),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (showTime) ...[
          _divider(context),
          Icon(Icons.schedule,
              size: ResponsiveHelper.iconSize(context, 13),
              color: AppColors.grey500),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Flexible(
            child: Text(
              timeRange,
              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
        if (widget.to.isLongTerm && widget.to.workDays.isNotEmpty) ...[
          _divider(context),
          Flexible(
            child: Text(
              widget.to.workDaysLabel,
              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );
  }

  // [DU450] B 에서 업무 요약이 '분…'으로 말줄임되고 인원 '0/9명'이 카드 끝에 걸렸다 — 옆 칸이 모자라면 두 줄(금액 / 요약 + 인원).
  //   요약 · 인원 grey500(2.68) → textTertiary, 인원 아이콘 grey400 → grey600. 넓으면 한 줄 그대로다.
  Widget _buildWageRow(BuildContext context) {
    final hint = _workHint;
    final recruit = _recruitText;
    final pill = _pill(context, _wageLabel, AppColors.brandSurface, AppColors.brand,
        border: AppColors.brandSurface);
    // 금액 글(하루 예상 범위 · '급여 확인 필요' · '업무별 급여 확인')은 말줄임하지 않는다.
    //   한 줄 배치는 금액 전체가 실제로 들어갈 때만(실측) — 아니면 두 줄 배치에서 금액이 쉼표 뒤에서만 줄을 바꾼다.
    final amountStyle = ResponsiveHelper.subtitleStyle(context).copyWith(
      color: AppColors.brand,
      fontWeight: FontWeight.bold,
    );
    final noteStyle = ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary);
    final wrapAmount = Text.rich(
      TextSpan(children: [
        TextSpan(text: TextLayout.amount(_wageAmount)),
        if (_expected.complete) TextSpan(text: '  ${ExpectedWageText.shortNote}', style: noteStyle),
      ]),
      semanticsLabel: _expected.complete ? '$_wageAmount ${ExpectedWageText.shortNote}' : _wageAmount,
      style: amountStyle,
    );
    final amount = Text.rich(
      TextSpan(children: [
        TextSpan(text: _wageAmount),
        // [F293-WAGE-01] 하루 예상 금액이면 카드의 짧은 말(예상·세전).
        if (_expected.complete)
          TextSpan(
            text: '  ${ExpectedWageText.shortNote}',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
          ),
      ]),
      style: ResponsiveHelper.subtitleStyle(context).copyWith(
        color: AppColors.brand,
        fontWeight: FontWeight.bold,
      ),
      overflow: TextOverflow.ellipsis,
    );
    final people = recruit == null
        ? const <Widget>[]
        : <Widget>[
            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
            Icon(Icons.people_outline,
                size: ResponsiveHelper.iconSize(context, 13),
                color: AppColors.grey600),
            SizedBox(width: ResponsiveHelper.spacing(context, 2)),
            Text(
              recruit,
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
              overflow: TextOverflow.ellipsis,
            ),
          ];
    return LayoutBuilder(builder: (_, box) {
      final base = DefaultTextStyle.of(context).style;
      final scaler = MediaQuery.textScalerOf(context);
      double natural(String s, TextStyle st) {
        final tp = TextPainter(
            text: TextSpan(text: s, style: base.merge(st)), textDirection: TextDirection.ltr, textScaler: scaler, maxLines: 1)
          ..layout();
        final w = tp.width;
        tp.dispose();
        return w;
      }

      final pillW = natural(_wageLabel, ResponsiveHelper.tinyStyle(context, fontWeight: FontWeight.bold)) +
          ResponsiveHelper.spacing(context, 7) * 2 + 2;
      final amountW = natural(_wageAmount, amountStyle) +
          (_expected.complete ? natural('  ${ExpectedWageText.shortNote}', noteStyle) : 0);
      final peopleW = recruit == null
          ? 0.0
          : ResponsiveHelper.spacing(context, 6) +
              ResponsiveHelper.iconSize(context, 13) +
              natural(recruit, ResponsiveHelper.tinyStyle(context));
      // 한 줄에 금액 전체 + 인원 + 요약 최소 폭(40 · 배율) + 여유 4 가 들어갈 때만 한 줄.
      final oneLine = pillW + ResponsiveHelper.spacing(context, 6) + amountW + peopleW +
              (hint != null ? 40 * scaler.scale(14) / 14 : 0) + 4 <=
          box.maxWidth;
      if (TextLayout.fits(context, box.maxWidth, 300) && oneLine) {
        return Row(
          children: [
            pill,
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Flexible(flex: 0, child: amount),
            if (hint != null) ...[
              Padding(
                padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 6)),
                child: Text('·',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.grey300)),
              ),
              Expanded(
                child: Text(
                  hint,
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ] else
              const Spacer(),
            ...people,
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [pill, SizedBox(width: ResponsiveHelper.spacing(context, 6)), Flexible(child: wrapAmount)],
          ),
          if (hint != null || recruit != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hint != null)
                  Expanded(
                    child: Text(
                      TextLayout.keepWords(hint),
                      semanticsLabel: hint,
                      style: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary),
                    ),
                  )
                else
                  const Spacer(),
                ...people,
              ],
            ),
          ],
        ],
      );
    });
  }

  // [DU450] B 에서 두 버튼이 카드 밖으로 넘쳤다('지원관' 뒤) — 옆 칸이 모자라면 두 버튼을 위아래 전체 폭으로(순서 · 동작 그대로).
  Widget _buildActionRow(BuildContext context, ThemeData theme) {
    return LayoutBuilder(builder: (_, box) {
      final wide = TextLayout.fits(context, box.maxWidth, 230);
      final detail = _actionBtn(context,
          label: '상세보기',
          icon: Icons.article_outlined,
          onTap: _goToDetail,
          primary: false,
          expand: !wide);
      final apply = _isApplyLoading
          ? _loadingBtn(context, theme)
          : _actionBtn(context,
              label: _hasApplied ? '지원관리' : '지원하기',
              icon: _hasApplied ? Icons.manage_accounts_outlined : Icons.send,
              onTap: _openApplyDialog,
              primary: !_hasApplied,
              expand: !wide);
      if (wide) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [detail, SizedBox(width: ResponsiveHelper.spacing(context, 8)), apply],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [detail, SizedBox(height: ResponsiveHelper.spacing(context, 8)), apply],
      );
    });
  }

  Widget _buildExpandBar(BuildContext context, bool isSelected) {
    final theme = Theme.of(context);
    final label = isSelected
        ? '접기'
        : widget.to.isFlexType
            ? '날짜 선택'
            : '업무 상세';

    return Container(
      color: isSelected
          ? theme.primaryColor.withValues(alpha: 0.05)
          : AppColors.grey50,
      padding: EdgeInsets.symmetric(
          vertical: ResponsiveHelper.spacing(context, 6)),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            isSelected
                ? Icons.keyboard_arrow_up
                : widget.to.isFlexType
                    ? Icons.calendar_today_outlined
                    : Icons.expand_more,
            size: ResponsiveHelper.iconSize(context, 13),
            // [DU460] 접힌 상태 화살표 grey400 → textSecondary — 누르는 줄의 아이콘(DU458 비활성 하트와 같은 짝).
            color: isSelected ? theme.primaryColor : AppColors.textSecondary,
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context,
                // [DU460] 접힌 상태 이름표 grey500(grey50 위 2.56) → textSecondary.
                color: isSelected ? theme.primaryColor : AppColors.textSecondary,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal),
          ),
        ],
      ),
    );
  }

}

// ══════════════════════════════════════════════════════════
// 업무 아이템 위젯 (contract TO 펼친 상태 전용)
// ══════════════════════════════════════════════════════════

class _WorkItem extends StatelessWidget {
  const _WorkItem({
    required this.work,
    required this.application,
    required this.to,
    required this.showTimeLabel,
  });

  final WorkDetailModel work;
  final ApplicationModel? application;
  final TOModel to;
  final bool showTimeLabel;

  @override
  Widget build(BuildContext context) {
    final hasApplied = application != null && application!.id.isNotEmpty;
    final isConfirmed = AppStatus.confirmedStatuses.contains(application?.status);

    // [DU443] 마감 행을 Opacity(0.5)로 통째로 흐리게 하던 것을 뺐다 — 글자 · 칩 대비가 반으로 떨어졌다(DU429 와 같은 이유).
    //   마감은 '마감' 칩(지원 대화 업무 카드와 같은 중립 짝)으로 말한다.
    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 11)),
      // 행 전체를 상태색(확정 초록 · 대기 파랑)으로 칠하던 것을 중립 면 · 약한 선으로 —
      //   상태는 오른쪽 칩(엷은 면 + 진한 글자)이 말한다. 행 면 = 칩 면이 되어 칩이 사라지던 것도 풀린다(시안: 흰 행 + 작은 상태 칩).
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        children: [
          WorkTypeIcon.buildWithBackground(
            iconString: work.workTypeIcon,
            iconColor: work.workTypeColor,
            backgroundColor: work.workTypeBackgroundColor,
            containerSize: ResponsiveHelper.spacing(context, 36),
            size: ResponsiveHelper.iconSize(context, 18),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 10)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(work.workType,
                    style: ResponsiveHelper.bodyStyle(context)
                        .copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                SizedBox(height: ResponsiveHelper.spacing(context, 3)),
                _infoRow(context),
              ],
            ),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          _statusBadge(context, hasApplied, isConfirmed),
        ],
      ),
    );
  }

  /// [F293-WAGE-01] 펼친 업무 행의 급여 — 시급 업무는 '하루 예상 22,000원'(주) + '시급 11,000원'(보조) · 계산 불가는
  ///   '예상 금액 확인 필요' + 시급. 시급이 아니면 예전처럼 금액만.
  Widget _workWageText(BuildContext context, WorkDetailModel work) {
    final e = ExpectedDailyWage.forWorkDetail(work);
    final main = ExpectedWageText.daily(e);
    final mainStyle = ResponsiveHelper.smallStyle(context).copyWith(
      color: AppColors.brand,
      fontWeight: FontWeight.bold,
    );
    // 알려진 비시급 유형만 원시 금액 — 누락(0)은 '급여 확인 필요'.
    if (main == null) return Text(ExpectedWageText.rawWage(work.wage), style: mainStyle);
    final rate = ExpectedWageText.rate(e);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: main, style: e.isEstimate ? mainStyle : ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary)),
        if (rate != null)
          TextSpan(
            text: ' · $rate',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
          ),
      ]),
    );
  }

  Widget _infoRow(BuildContext context) {
    return Wrap(
      spacing: ResponsiveHelper.spacing(context, 8),
      runSpacing: ResponsiveHelper.spacing(context, 4),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (showTimeLabel)
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 5),
              vertical: ResponsiveHelper.spacing(context, 2),
            ),
            decoration: BoxDecoration(
              color: AppColors.grey100,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text('${work.startTime}~${work.endTime}',
                style: ResponsiveHelper.tinyStyle(context,
                    color: AppColors.textSecondary, fontWeight: FontWeight.bold)),
          )
        else
          // [DU444] B(320 · 2.0)에서 '10:00~14:00' 한 덩어리가 행 글 칸보다 넓어 행마다 넘쳤다.
          //   글을 Flexible 로 두고 줄을 바꿔야 하면 '~' 뒤에서만 바꾼다(공용 TextLayout.range — 카드 머리 '09:00 ~ 17:00' 과 같은 띄어쓰기).
          //   아이콘은 첫 줄에 맞춘다(공용 FirstLineIcon · 크기 그대로). 화면 읽기는 원문 시각 범위.
          //   글자 grey600(옅은 파랑 · 초록 행 위 4.03 · 4.18) → textSecondary(5.18 · 5.37).
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FirstLineIcon(Icons.access_time,
                  size: ResponsiveHelper.iconSize(context, 12),
                  color: AppColors.grey500,
                  textStyle: ResponsiveHelper.tinyStyle(context)),
              SizedBox(width: ResponsiveHelper.spacing(context, 3)),
              Flexible(
                child: Text(TextLayout.range(work.startTime, work.endTime),
                    semanticsLabel: '${work.startTime}~${work.endTime}',
                    style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary)),
              ),
            ],
          ),
        _workWageText(context, work),
        TaxDeductionBadge.chip(taxDeductionType: work.taxDeductionType),
      ],
    );
  }

  // _WorkItem은 _buildWorkList 전용 — contract TO (!isFlexType) 에서만 호출됨.
  // contract TO는 isLongTerm=true이므로 아래 !isLongTerm 분기는 단기 단일날짜 레거시 TO 대응용.
  Widget _statusBadge(BuildContext context, bool hasApplied, bool isConfirmed) {
    // [DU443] 채움 + 흰 글자(확정 2.78 · 대기중 3.12 · 긴급 3.68 · 마감 1.88)를 지원 대화 업무 카드(WorkSelectionCard · DU274 WC3)와
    //   같은 짝으로 바꿨다: 확정 successBg/successDark · 대기중 · 모집중 infoBg/infoDeep · 마감 grey100/textSecondary · 긴급 errorBg/errorDark.
    //   상태 판정 · 문구는 그대로다.
    if (hasApplied) {
      return _chip(context,
          isConfirmed ? '확정' : '대기중',
          isConfirmed ? AppColors.successBg : AppColors.infoBg,
          isConfirmed ? AppColors.successDark : AppColors.infoDeep);
    }
    if (to.isLongTerm) {
      // contract TO: TO 레벨 마감(수동/게시만료) → 업무별 마감 순으로 판단
      if (to.isManualClosed || to.isDeadlinePassed || to.isStartWindowExhausted) { // [12-06 FSM 소급 D1] 시작 가능 기간 끝
        return _chip(context, '마감', AppColors.grey100, AppColors.textSecondary);
      }
      if (work.isFull) return _chip(context, '마감', AppColors.grey100, AppColors.textSecondary);
      if (work.isEmergencyOpen) return _chip(context, '긴급', AppColors.errorBg, AppColors.errorDark);
      // [R7-P1-2] 모집중 = 진행. green 은 확정·충족에만.
      return _chip(context, '모집중', AppColors.brandSurface, AppColors.brand); // [R6 J36] 모집중 = 진행 → brand(대표 12-04 · 공고 표와 같은 토큰)
    }
    // 단기 단일날짜 레거시 TO: 업무 레벨 상태만 체크
    if (work.isClosed || work.isTimeExpired || work.isFull) {
      return _chip(context, '마감', AppColors.grey100, AppColors.textSecondary);
    }
    if (work.isEmergencyOpen) return _chip(context, '긴급', AppColors.errorBg, AppColors.errorDark);
    // [R7-P1-2] 모집중 = 진행. green 은 확정·충족에만.
    return _chip(context, '모집중', AppColors.brandSurface, AppColors.brand); // [R6 J36] 모집중 = 진행 → brand(대표 12-04 · 공고 표와 같은 토큰)
  }

  Widget _chip(BuildContext context, String label, Color bg, Color text) =>
      Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 8),
          vertical: ResponsiveHelper.spacing(context, 4),
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(label,
            style: ResponsiveHelper.tinyStyle(context,
                color: text, fontWeight: FontWeight.bold)),
      );
}
