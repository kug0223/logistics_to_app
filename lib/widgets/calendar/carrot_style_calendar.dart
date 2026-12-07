import 'package:flutter/material.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/format_helper.dart';
import '../../utils/text_layout.dart';
import '../../theme/app_colors.dart';
import '../../time/kst.dart';

/// 🥕 당근마켓 스타일 월간 캘린더
/// 
/// 재사용 가능한 공통 캘린더 위젯
/// - 단일 날짜 선택
/// - 다중 날짜 선택
/// - 범위 선택 (시작일 ~ 종료일)
/// 
/// 사용 예:
/// ```dart
/// CarrotStyleCalendar(
///   mode: CalendarMode.single,
///   selectedDate: _selectedDate,
///   onDateSelected: (date) => setState(() => _selectedDate = date),
/// )
/// ```
class CarrotStyleCalendar extends StatefulWidget {
  /// 선택 모드
  final CalendarMode mode;
  
  /// 현재 포커스된 월
  final DateTime? focusedMonth;
  
  /// 선택 가능한 최소 날짜
  final DateTime? minDate;
  
  /// 선택 가능한 최대 날짜
  final DateTime? maxDate;
  
  /// 단일 선택 모드용
  final DateTime? selectedDate;
  final void Function(DateTime)? onDateSelected;
  
  /// 다중 선택 모드용
  final List<DateTime>? selectedDates;
  final void Function(DateTime)? onDateToggled;
  final int maxSelectableDays;
  
  /// 범위 선택 모드용
  final DateTime? rangeStart;
  final DateTime? rangeEnd;
  final void Function(DateTime?, DateTime?)? onRangeChanged;
  
  /// 월 변경 콜백
  final void Function(DateTime)? onMonthChanged;
  
  /// 오늘 이전 날짜 선택 가능 여부
  final bool allowPastDates;

  /// 비활성화할 특정 날짜 목록 (예: 이미 사용된 날짜)
  final List<DateTime>? disabledDates;

  /// 선택 가능한 날짜 판단 함수 (false 반환 시 비활성화)
  final bool Function(DateTime)? enabledDayPredicate;

  /// 헤더 표시 여부
  final bool showHeader;
  
  /// 컴팩트 모드 (작은 사이즈)
  final bool compact;

  /// 날짜 셀 아래에 추가할 뱃지 위젯 빌더 (null 반환 시 표시 안 함)
  final Widget? Function(DateTime)? dayBadgeBuilder;

  const CarrotStyleCalendar({
    super.key,
    this.mode = CalendarMode.single,
    this.focusedMonth,
    this.minDate,
    this.maxDate,
    this.selectedDate,
    this.onDateSelected,
    this.selectedDates,
    this.onDateToggled,
    this.maxSelectableDays = 30,
    this.rangeStart,
    this.rangeEnd,
    this.onRangeChanged,
    this.onMonthChanged,
    this.allowPastDates = false,
    this.disabledDates,
    this.enabledDayPredicate,
    this.showHeader = true,
    this.compact = false,
    this.dayBadgeBuilder,
  });

  @override
  State<CarrotStyleCalendar> createState() => _CarrotStyleCalendarState();
}

/// [DU607b · 판정179 §4 F179-CALENDAR-B-GRID] 날짜 칸 배치 — big = 큰 판 · pad = 요일 머리 · 날짜 격자 가로 여백(둘이 같아 7칸이 맞는다) · cellH = 날짜 칸 높이.
typedef _GridFit = ({bool big, double pad, double cellH});

class _CarrotStyleCalendarState extends State<CarrotStyleCalendar> {
  late DateTime _focusedMonth;
  DateTime? _rangeStartTemp; // 범위 선택 시 임시 시작점
  
  @override
  void initState() {
    super.initState();
    _focusedMonth = widget.focusedMonth ?? Kst.today(); // [R6-B J27] 첫 달 = KST 오늘의 달
  }
  
  @override
  void didUpdateWidget(CarrotStyleCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusedMonth != null && widget.focusedMonth != oldWidget.focusedMonth) {
      _focusedMonth = widget.focusedMonth!;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 헤더 (월 네비게이션)
          if (widget.showHeader) _buildHeader(context, theme),
          
          // 요일 헤더 · 날짜 그리드 — [DU607b · 판정179 §4] 같은 폭 판정(_gridFit) 하나로 두 줄의 가로 여백을 맞춘다(요일 7칸 ↔ 날짜 7칸).
          LayoutBuilder(builder: (context, constraints) {
            final fit = _gridFit(context, constraints.maxWidth);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildWeekdayHeader(context, fit),
                _buildDaysGrid(context, theme, fit),
              ],
            );
          }),
          
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        ],
      ),
    );
  }

  /// 헤더 (월 네비게이션)
  Widget _buildHeader(BuildContext context, ThemeData theme) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 12),
      ),
      decoration: BoxDecoration(
        color: theme.primaryColor.withValues(alpha: 0.05),
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(16),
          topRight: Radius.circular(16),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // 이전 월
          _buildNavButton(
            context,
            icon: Icons.chevron_left,
            onTap: _goToPreviousMonth,
          ),
          
          // 현재 월 표시
          // [DU290 DP6] 큰 글자(320·2.0)에서 '‹ 년월 ›' 줄이 13px 넘쳤다 — 년월 알약이 남는 폭 안에서 줄바꿈한다.
          Flexible(
            child: GestureDetector(
              onTap: _goToCurrentMonth,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 16),
                  vertical: ResponsiveHelper.spacing(context, 8),
                ),
                decoration: BoxDecoration(
                  // [DU598b · 판정138 §4 요청6 :68] 월 알약 = 현재 달로 가는 조작(onTap 그대로) — 면 grey100 · 글 brand(theme.primaryColor = AppColors.brand) 최소안.
                  color: AppColors.grey100,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  // [DU290 r2] 줄이 나뉘어도 숫자·단위(11|월) 사이에서 끊기지 않게 낱말 단위(읽기 이름은 원문)
                  TextLayout.keepWords(FormatHelper.formatYearMonth(_focusedMonth)),
                  semanticsLabel: FormatHelper.formatYearMonth(_focusedMonth),
                  textAlign: TextAlign.center,
                  style: ResponsiveHelper.subtitleStyle(context).copyWith(
                    fontWeight: FontWeight.bold,
                    color: theme.primaryColor,
                  ),
                ),
              ),
            ),
          ),
          
          // 다음 월
          _buildNavButton(
            context,
            icon: Icons.chevron_right,
            onTap: _goToNextMonth,
          ),
        ],
      ),
    );
  }

  /// 네비게이션 버튼
  Widget _buildNavButton(BuildContext context, {
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 8)),
          decoration: BoxDecoration(
            color: AppColors.grey100,
            shape: BoxShape.circle,
          ),
          child: Icon(
            icon,
            color: theme.primaryColor,
            size: ResponsiveHelper.iconSize(context, 24),
          ),
        ),
      ),
    );
  }

  /// [DU607b · 판정179 §4 F179-CALENDAR-B-GRID] 큰 글자(B 320 · 2.0)에서 날짜 글(굵게 두 자리 ≈ 36)이 원 칸(테 안 ≈ 32)보다 넓어 오늘 '22' 가
  ///   두 줄로 갈려 한 자리만 보이고 테와 겹쳤다 · 글 줄(≈ 43)이 칸 높이(≈ 37)보다 커 숫자 줄이 서로 붙어 보였다.
  ///   렌더와 같은 글 · 스타일(보통 · 굵게) · 배율로 '1'–'31' 글 상자를 재서 지금 원 칸(테 2 포함)에 들어가면 보통 판 = 예전과 같은 값,
  ///   안 들어가면 큰 판 = 요일 머리 · 격자 가로 여백 0(둘이 같아 7칸 대응 그대로) · 칸 가로 여백 0 · 칸 높이 = 글 줄 + 테 + 2.
  ///   글자 크기 · 원문 · 색 · 선택/범위/오늘/불가 분기 · 누르기 · 반환은 그대로다.
  _GridFit _gridFit(BuildContext context, double width) {
    final cellSize = widget.compact
        ? ResponsiveHelper.spacing(context, 36)
        : ResponsiveHelper.spacing(context, 44);
    final pad = ResponsiveHelper.spacing(context, 8);
    final margin = ResponsiveHelper.spacing(context, 2);
    final base = DefaultTextStyle.of(context).style.merge(ResponsiveHelper.bodyStyle(context));
    var labelW = 0.0;
    var labelH = 0.0;
    for (final weight in const [FontWeight.normal, FontWeight.bold]) {
      for (var d = 1; d <= 31; d++) {
        final p = TextPainter(
          text: TextSpan(text: d.toString(), style: base.copyWith(fontWeight: weight)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        if (p.width > labelW) labelW = p.width;
        if (p.height > labelH) labelH = p.height;
        p.dispose();
      }
    }
    const ring = 2.0 * 2; // 오늘 테 · 범위 시작 테 두께(양쪽)
    final inner = (width - pad * 2) / 7 - margin * 2;
    final dia = inner < cellSize ? inner : cellSize;
    if (labelW + ring <= dia && labelH + ring <= cellSize) {
      return (big: false, pad: pad, cellH: cellSize);
    }
    final h = labelH + ring + 2;
    return (big: true, pad: 0.0, cellH: h > cellSize ? h : cellSize);
  }

  /// 요일 헤더
  Widget _buildWeekdayHeader(BuildContext context, _GridFit fit) {
    const weekdays = ['일', '월', '화', '수', '목', '금', '토'];
    
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: fit.pad,
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      child: Row(
        // [DU598b · 판정138 §4 요청1 :63] 요일 머리 7칸 같은 중립 grey600 — 주말은 요일 조건일 뿐 오류 · 휴무 상태가 아니다(to_date_selector · app_calendar 요일 머리와 같은 토큰).
        children: weekdays.map((day) {
          return Expanded(
            child: Center(
              child: Text(
                day,
                style: ResponsiveHelper.smallStyle(context).copyWith(
                  color: AppColors.grey600,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  /// 날짜 그리드
  Widget _buildDaysGrid(BuildContext context, ThemeData theme, _GridFit fit) {
    final days = _generateDaysInMonth();
    final cellSize = fit.cellH;
    final today = Kst.today(); // [R6-B J27] 오늘 = KST 근무일 키(칸과 같은 civil 키)

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: fit.pad,
      ),
      child: Column(
        children: List.generate(
          (days.length / 7).ceil(),
          (weekIndex) {
            return Row(
              children: List.generate(7, (dayIndex) {
                final index = weekIndex * 7 + dayIndex;
                if (index >= days.length) {
                  return Expanded(child: SizedBox(height: cellSize));
                }

                final day = days[index];
                return Expanded(
                  child: _buildDayCell(context, theme, day, cellSize, dayIndex, today, fit.big),
                );
              }),
            );
          },
        ),
      ),
    );
  }

  /// 개별 날짜 셀
  Widget _buildDayCell(
    BuildContext context,
    ThemeData theme,
    DateTime? day,
    double cellSize,
    int weekdayIndex,
    DateTime today,
    bool big,
  ) {
    if (day == null) {
      return SizedBox(height: cellSize);
    }

    final isToday = _isSameDay(day, today);
    final isCurrentMonth = day.month == _focusedMonth.month;
    final isDisabled = _isDateDisabled(day, today);

    // 선택 상태 확인
    final isSelected = _isDateSelected(day);
    final isRangeStart = widget.mode == CalendarMode.range &&
        widget.rangeStart != null && _isSameDay(day, widget.rangeStart!);
    final isRangeEnd = widget.mode == CalendarMode.range &&
        widget.rangeEnd != null && _isSameDay(day, widget.rangeEnd!);
    final isInRange = _isInRange(day);
    final isRangeActive = isRangeStart || isRangeEnd || isInRange;

    // ── Range 모드: 전체 너비 배경 + Stack (TODateSelector와 동일 구조) ──
    // rangeEnd가 null이면 아직 범위 미확정 → circle로 표시 (아래 일반 모드로 fall-through)
    final rangeConfirmed = widget.rangeEnd != null;
    if (widget.mode == CalendarMode.range && isRangeActive && !isDisabled && rangeConfirmed) {
      final isSingleDay = isRangeStart && isRangeEnd &&
          _isSameDay(widget.rangeStart!, widget.rangeEnd!);

      BorderRadius stripeBorderRadius;
      if (isSingleDay) {
        stripeBorderRadius = BorderRadius.circular(cellSize / 2);
      } else {
        final roundLeft = isRangeStart || weekdayIndex == 0;
        final roundRight = isRangeEnd || weekdayIndex == 6;
        final r = Radius.circular(cellSize / 2);
        if (roundLeft && roundRight) {
          stripeBorderRadius = BorderRadius.all(r);
        } else if (roundLeft) {
          stripeBorderRadius = BorderRadius.horizontal(left: r);
        } else if (roundRight) {
          stripeBorderRadius = BorderRadius.horizontal(right: r);
        } else {
          stripeBorderRadius = BorderRadius.zero;
        }
      }

      return GestureDetector(
        onTap: () => _onDayTap(day),
        child: Container(
          height: cellSize,
          // 가로 여백 없음 → 셀이 맞닿아 매끄럽게 연결됨
          margin: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 2)),
          decoration: BoxDecoration(
            color: theme.primaryColor,
            borderRadius: stripeBorderRadius,
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (isRangeStart && !isSingleDay)
                Container(
                  // [DU607b] 큰 판은 칸 전체(칸 폭 × 칸 높이)를 둘러 두 자리 숫자를 감싼다 — 원 지름(칸 높이 − 8)이 글 폭보다 작아 테가 숫자와 겹쳤다.
                  width: big ? double.infinity : cellSize - ResponsiveHelper.spacing(context, 8),
                  height: big ? double.infinity : cellSize - ResponsiveHelper.spacing(context, 8),
                  decoration: BoxDecoration(
                    shape: big ? BoxShape.rectangle : BoxShape.circle,
                    borderRadius: big ? BorderRadius.circular(cellSize / 2) : null,
                    border: Border.all(color: AppColors.surface.withValues(alpha: 0.5), width: 2),
                  ),
                ),
              Text(
                '${day.day}',
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                  color: AppColors.surface,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // ── 일반 모드: circle 스타일 ──
    Color textColor;
    Color? backgroundColor;
    Color? borderColor;

    if (isDisabled) {
      textColor = AppColors.grey300;
    } else if (isSelected) {
      textColor = AppColors.surface;
      backgroundColor = theme.primaryColor;
    } else if (isToday) {
      textColor = theme.primaryColor;
      borderColor = theme.primaryColor;
    } else if (!isCurrentMonth) {
      textColor = AppColors.grey300;
    } else {
      // [DU598b · 판정138 §4 요청1 :63] 고를 수 있고 고르지 않은 이 달 날 — 주말도 평일과 같은 textPrimary(불가 · 다른 달 grey300 · 선택 brand/흰 · 오늘 brand 분기가 먼저).
      textColor = AppColors.textPrimary;
    }

    final badge = widget.dayBadgeBuilder?.call(day);
    return GestureDetector(
      onTap: isDisabled ? null : () => _onDayTap(day),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: cellSize,
            // [DU607b] 큰 판: 칸 가로 여백 0 · 원 → 같은 높이의 둥근 칸(오늘 테 · 고른 날 채움이 두 자리 숫자를 감싼다).
            margin: big
                ? EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 2))
                : EdgeInsets.all(ResponsiveHelper.spacing(context, 2)),
            decoration: BoxDecoration(
              color: backgroundColor,
              shape: big ? BoxShape.rectangle : BoxShape.circle,
              borderRadius: big ? BorderRadius.circular(cellSize / 2) : null,
              border: borderColor != null
                  ? Border.all(color: borderColor, width: 2)
                  : null,
            ),
            child: Center(
              child: Text(
                '${day.day}',
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                  color: textColor,
                  fontWeight: (isSelected || isToday) ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          ),
          if (badge != null) badge,
        ],
      ),
    );
  }

  /// 해당 월의 날짜 생성
  List<DateTime?> _generateDaysInMonth() {
    // [R6-B J27] 칸 = civil 키 DateTime.utc(y, m, d) — 일광절약 기기에서 subtract/add(days) 가 하루를 밀지 않는다.
    //   _focusedMonth 은 밖에서 받은 값일 수 있어(widget.focusedMonth) 성분 그대로 키로 바꾼 뒤 달 1일·말일을 구한다.
    final firstDayOfMonth = Kst.monthStartDay(Kst.dayOfCivil(_focusedMonth));
    final lastDayOfMonth =
        Kst.addDays(firstDayOfMonth, Kst.lastDayOfMonth(firstDayOfMonth.year, firstDayOfMonth.month) - 1);
    
    final List<DateTime?> days = [];
    
    // 이전 월의 날짜 (빈 공간)
    final firstWeekday = firstDayOfMonth.weekday % 7;
    for (int i = 0; i < firstWeekday; i++) {
      final prevDay = firstDayOfMonth.subtract(Duration(days: firstWeekday - i));
      days.add(prevDay);
    }
    
    // 현재 월의 날짜
    for (int i = 1; i <= lastDayOfMonth.day; i++) {
      days.add(DateTime.utc(_focusedMonth.year, _focusedMonth.month, i));
    }
    
    // 다음 월의 날짜 (6주 채우기)
    while (days.length < 42) {
      final nextDay = lastDayOfMonth.add(Duration(days: days.length - firstWeekday - lastDayOfMonth.day + 1));
      days.add(nextDay);
    }
    
    return days;
  }

  /// 날짜 선택 처리
  void _onDayTap(DateTime day) {
    // 인접 월 날짜 탭 시 해당 월로 이동
    if (day.month != _focusedMonth.month || day.year != _focusedMonth.year) {
      setState(() => _focusedMonth = DateTime.utc(day.year, day.month));
      widget.onMonthChanged?.call(_focusedMonth);
    }

    switch (widget.mode) {
      case CalendarMode.single:
        widget.onDateSelected?.call(_out(day));
        break;

      case CalendarMode.multiple:
        widget.onDateToggled?.call(_out(day));
        break;

      case CalendarMode.range:
        _handleRangeSelection(day);
        break;
    }
  }

  /// 범위 선택 처리
  void _handleRangeSelection(DateTime day) {
    if (_rangeStartTemp == null || widget.rangeEnd != null) {
      // 첫 번째 선택 또는 재선택
      setState(() => _rangeStartTemp = day);
      widget.onRangeChanged?.call(_out(day), null);
    } else {
      // 두 번째 선택
      DateTime start = _rangeStartTemp!;
      DateTime end = day;
      
      // 시작일이 종료일보다 뒤면 swap
      if (start.isAfter(end)) {
        final temp = start;
        start = end;
        end = temp;
      }
      
      setState(() => _rangeStartTemp = null);
      widget.onRangeChanged?.call(_out(start), _out(end));
    }
  }

  /// 날짜 비활성화 여부
  bool _isDateDisabled(DateTime day, DateTime today) {
    // 과거 날짜 체크
    if (!widget.allowPastDates && day.isBefore(today)) {
      return true;
    }
    
    // 최소/최대 날짜 체크
    // [R6-B J27] 호출부 값(기기 local 자정 · 키)을 성분 키로 맞춰 비교(시각 비교로 하루 밀림 0).
    if (widget.minDate != null && day.isBefore(Kst.dayOfCivil(widget.minDate!))) {
      return true;
    }
    if (widget.maxDate != null && day.isAfter(Kst.dayOfCivil(widget.maxDate!))) {
      return true;
    }

    // 명시적 비활성화 날짜 체크
    if (widget.disabledDates != null) {
      final dayOnly = day;
      if (widget.disabledDates!.any((d) => d.year == dayOnly.year && d.month == dayOnly.month && d.day == dayOnly.day)) {
        return true;
      }
    }

    // enabledDayPredicate: false 반환 시 비활성화
    if (widget.enabledDayPredicate != null) {
      if (!widget.enabledDayPredicate!(_out(day))) return true;
    }

    return false;
  }

  /// 날짜 선택 여부
  bool _isDateSelected(DateTime day) {
    switch (widget.mode) {
      case CalendarMode.single:
        return widget.selectedDate != null && _isSameDay(day, widget.selectedDate!);
        
      case CalendarMode.multiple:
        return widget.selectedDates?.any((d) => _isSameDay(d, day)) ?? false;
        
      case CalendarMode.range:
        return (widget.rangeStart != null && _isSameDay(day, widget.rangeStart!)) ||
               (widget.rangeEnd != null && _isSameDay(day, widget.rangeEnd!));
    }
  }

  /// 범위 내 날짜 여부
  bool _isInRange(DateTime day) {
    if (widget.mode != CalendarMode.range) return false;
    if (widget.rangeStart == null || widget.rangeEnd == null) return false;
    
    return day.isAfter(Kst.dayOfCivil(widget.rangeStart!)) && day.isBefore(Kst.dayOfCivil(widget.rangeEnd!));
  }

  /// [R6-B J27] 달력 칸(civil 키) → 호출부 표현(기존과 같은 기기 local 자정 · 같은 연·월·일 성분).
  ///   이 값은 시각이 아니라 고른 날의 성분이다 — 호출부는 Kst.dayOfCivil 로 키화하고, 저장할 때는 Kst.startOf.
  DateTime _out(DateTime key) => DateTime(key.year, key.month, key.day); // clock-ok: 호출부 호환 civil 표현(성분 전달 · 시각 아님 · 한 곳)

  /// 같은 날짜인지 확인
  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  /// 이전 월로 이동
  void _goToPreviousMonth() {
    setState(() {
      _focusedMonth = DateTime.utc(_focusedMonth.year, _focusedMonth.month - 1);
    });
    // setState 람다 동기 실행 후 _focusedMonth는 즉시 갱신되어 콜백에 올바른 값 전달됨
    widget.onMonthChanged?.call(_focusedMonth);
  }

  /// 다음 월로 이동
  void _goToNextMonth() {
    setState(() {
      _focusedMonth = DateTime.utc(_focusedMonth.year, _focusedMonth.month + 1);
    });
    widget.onMonthChanged?.call(_focusedMonth);
  }

  /// 현재 월로 이동
  void _goToCurrentMonth() {
    setState(() {
      _focusedMonth = Kst.today();
    });
    widget.onMonthChanged?.call(_focusedMonth);
  }
}

/// 캘린더 선택 모드
enum CalendarMode {
  /// 단일 날짜 선택
  single,
  
  /// 다중 날짜 선택
  multiple,
  
  /// 범위 선택 (시작일 ~ 종료일)
  range,
}