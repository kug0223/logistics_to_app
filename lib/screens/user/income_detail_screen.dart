import 'package:flutter/material.dart';
import 'income_detail_reads.dart';
import 'package:provider/provider.dart';

import '../../models/core/application_model.dart';
import '../../models/core/attendance_model.dart';
import '../../providers/user_provider.dart';
import '../../services/firestore_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/calendar_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/format_helper.dart';
import '../../utils/text_layout.dart';
import '../../utils/toast_helper.dart';
import '../../utils/worker_earnings.dart';
import '../../utils/worker_wage_status.dart';
import '../../widgets/common/viewport_fill_surface.dart';
import '../../widgets/section_header.dart';
import 'wage_detail_screen.dart';
import '../../time/app_clock.dart';

/// [.6-P2] 근무 내역 한 줄.
///
/// 예전에는 이 목록이 **지원서**였다. 그래서 지원서가 취소·해지되면
/// 실제로 일한 과거 근무까지 목록에서 사라졌다 — 월 합계는 근태에서
/// 나오므로 "이번 달 32만원"이라고 써 놓고 아래 목록은 비어 있었다.
///
/// 과거에 일했다는 사실은 근태가 갖고 있고, 지원서는 지금의 약속 상태일
/// 뿐이다. 그래서 줄의 근거를 둘로 나눈다.
///
/// [P3 · 판정 §3·§4.7] 줄 = 근무 **회차**(지원서·KST 근무일). 장기 약속도 날짜마다 한 줄이고, 그 날의 근태를 붙인다
/// (예전: 장기 지원서당 한 줄 + 날짜 없이 첫 근태). 요약과 같은 회차 집합(WorkerEarnings)이다. 검토 중 지원만 [occ] 가 없다.
class _IncomeRow {
  const _IncomeRow({required this.date, this.app, this.att, this.occ});

  /// 줄에 찍히는 날짜. 과거 근무는 실제 일한 날, 예정은 지원서 기준일.
  final DateTime date;

  /// 표시용 맥락(사업장명·업무명·예정 금액). 없을 수 있다.
  final ApplicationModel? app;

  /// 실제 근무·급여의 canonical 출처. 예정 줄에는 없다.
  final AttendanceModel? att;

  /// 공용 계산의 회차. 검토 중 지원 줄은 null(수입 합계 밖).
  final EarningsOccurrence? occ;

}

/// 수입 상세 화면
///
/// 홈 수입 현황 섹션에서 "N년 N월 ›"을 눌러 진입.
/// 상단 월 네비게이터(< 2026년 8월 >)로 이전/다음 달 이동.
/// 가운데 연/월 탭 → 기간 선택 바텀시트 (연도 이동 + 월 그리드).
class IncomeDetailScreen extends StatefulWidget {
  final int initialYear;
  final int initialMonth;

  const IncomeDetailScreen({
    super.key,
    required this.initialYear,
    required this.initialMonth,
    this.reads,
  });

  /// [R7-P2-4 P24-I] 그 달을 만드는 읽기 경계. production 은 null.
  final IncomeDetailReads? reads;

  @override
  State<IncomeDetailScreen> createState() => _IncomeDetailScreenState();
}

class _IncomeDetailScreenState extends State<IncomeDetailScreen> {
  final _firestore = FirestoreService();
  late final IncomeDetailReads _reads =
      widget.reads ?? IncomeDetailReads.of(_firestore);

  late int _year;
  late int _month;

  List<ApplicationModel> _allApplications = [];
  List<AttendanceModel> _attendances = [];
  bool _isLoading = false;

  /// [PREDEVICE-INCOME-ERROR-NOT-ZERO] 마지막 조회가 실패했는가.
  /// 실패를 0원으로 그리면 일한 돈이 사라진 것처럼 보인다.
  bool _loadFailed = false;

  /// 조회에 실패했으면 금액 대신 모른다고 말한다.
  ///
  /// 0원은 "그 달에 번 돈이 없다"는 사실이고, 조회 실패는 "얼마인지 모른다"는
  /// 전혀 다른 상태다. 둘을 같은 화면으로 그리면 근로자는 일한 돈이 사라진
  /// 것으로 읽는다.
  /// [AUD-3 M3 · 판정296] 금액 문구는 공용 표기(EarningsText — 모르는 회차가 있으면 '22,000원 + 확인 필요' · 전부 모르면 '확인 필요').
  String _amountOrUnknown(String Function() amount) => _loadFailed ? '확인 불가' : amount();

  @override
  void initState() {
    super.initState();
    _year = widget.initialYear;
    _month = widget.initialMonth;
    _loadAll();
  }

  // 최초 진입: 지원서 전체 + 이번 달 출근기록 병렬 로드
  Future<void> _loadAll() async {
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) return;
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        _reads.myApplications(uid),
        _reads.myMonthlyAttendances(
            userId: uid, year: _year, month: _month),
      ]);
      if (!mounted) return;
      setState(() {
        _allApplications = results[0] as List<ApplicationModel>;
        _attendances = results[1] as List<AttendanceModel>;
        _isLoading = false;
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadFailed = true;
        });
        ToastHelper.showError('데이터를 불러오지 못했습니다.');
      }
    }
  }

  // 월 이동 시: 출근기록만 재로드 (지원서는 전체 보유)
  Future<void> _reloadAttendances() async {
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) return;
    setState(() => _isLoading = true);
    try {
      final atts = await _reads.myMonthlyAttendances(
          userId: uid, year: _year, month: _month);
      if (!mounted) return;
      setState(() {
        _attendances = atts;
        _isLoading = false;
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadFailed = true;
        });
        ToastHelper.showError('수입 정보를 불러오지 못했습니다.');
      }
    }
  }

  void _prevMonth() {
    setState(() {
      if (_month == 1) {
        _year--;
        _month = 12;
      } else {
        _month--;
      }
    });
    _reloadAttendances();
  }

  void _nextMonth() {
    final now = FormatHelper.toKstDate(AppClock.now()); // KST 달력월 기준
    if (_year == now.year && _month >= now.month) return; // 미래 이동 방지
    setState(() {
      if (_month == 12) {
        _year++;
        _month = 1;
      } else {
        _month++;
      }
    });
    _reloadAttendances();
  }

  bool get _isCurrentOrFuture {
    final now = FormatHelper.toKstDate(AppClock.now()); // KST 달력월 기준
    return _year > now.year || (_year == now.year && _month >= now.month);
  }

  /// 미래에 확정 근무가 있는 연월 Set — 기간 선택 월 활성화 판단에 사용
  ///
  /// AppStatus.confirmedStatuses(confirmed, contractPending)만 포함.
  /// pending/검토중 지원서는 "확정 근무"가 아니므로 제외.
  /// 반환 형식: {'2026-9', '2026-11', '2027-2', ...}
  Set<String> get _confirmedFutureYearMonths {
    final now = FormatHelper.toKstDate(AppClock.now()); // KST 달력월 기준
    final result = <String>{};
    for (final app in _allApplications) {
      if (!AppStatus.confirmedStatuses.contains(app.status)) continue;
      final wd = FormatHelper.toKstDate(app.workDate);
      // 현재 월 이후(엄격히 미래)만 포함 — 현재 월은 항상 조회 가능이므로 불필요
      if (wd.year > now.year ||
          (wd.year == now.year && wd.month > now.month)) {
        result.add('${wd.year}-${wd.month}');
      }
    }
    return result;
  }

  /// 기간 선택에서 이동할 수 있는 최대 연도
  /// = 현재 연도 또는 확정 미래 근무가 있는 가장 먼 연도 중 큰 값
  int get _maxAccessibleYear {
    final now = FormatHelper.toKstDate(AppClock.now()); // KST 달력월 기준
    int maxYear = now.year;
    for (final app in _allApplications) {
      if (!AppStatus.confirmedStatuses.contains(app.status)) continue;
      final wy = FormatHelper.toKstDate(app.workDate).year;
      if (wy > maxYear) maxYear = wy;
    }
    return maxYear;
  }

  // ── 기간 선택 바텀시트 ─────────────────────────────────────────
  //
  // 동작 원칙:
  //   과거 월 + 현재 월: 항상 선택 가능 (데이터 없어도 조회 가능)
  //   미래 월: _confirmedFutureYearMonths에 포함된 경우만 활성
  //            (pending/검토중 지원서는 제외, 확정 근무만)
  //   연도 이동: 과거 제한 없음, 미래는 _maxAccessibleYear까지
  //   월 선택 즉시 적용 — 확인 버튼 없음
  //   useRootNavigator: true — AppBar/BottomNavBar 포함 전체 Dim 처리
  Future<void> _showMonthPicker() async {
    final now = FormatHelper.toKstDate(AppClock.now()); // KST 달력월 기준
    final futureActive = _confirmedFutureYearMonths; // 미리 계산 (불변)
    final maxYear = _maxAccessibleYear;

    int pickerYear = _year;
    int? resultYear;
    int? resultMonth;

    // 해당 연월이 선택 가능한지 판단
    bool isSelectable(int year, int month) {
      // 과거 연도 전체 → 항상 가능
      if (year < now.year) return true;
      // 현재 연도: 현재 월 포함 이전 → 항상 가능
      if (year == now.year && month <= now.month) return true;
      // 미래: 확정 근무가 있는 월만 활성
      return futureActive.contains('$year-$month');
    }

    await DialogHelper.showSheet<void>(
      context,
      isScrollControlled: true,
      useRootNavigator: true, // BottomNavigationBar까지 Dim 처리
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setInner) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Handle bar
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: AppColors.grey300,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text('기간 선택', style: AppTextStyles.sectionTitle()),
                const SizedBox(height: 20),

                // 연도 네비게이터
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left_rounded,
                          color: AppColors.textPrimary),
                      onPressed: () => setInner(() => pickerYear--),
                    ),
                    // [DU292 MP3] 고정 폭 120 → 최소 폭 120 — 큰 글자에서 '2026/년' 으로 쪼개졌다
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 120),
                        child: Text(
                          '$pickerYear년',
                          textAlign: TextAlign.center,
                          style: AppTextStyles.sectionTitle(),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.chevron_right_rounded,
                        color: pickerYear >= maxYear
                            ? AppColors.textDisabled
                            : AppColors.textPrimary,
                      ),
                      onPressed: pickerYear >= maxYear
                          ? null
                          : () => setInner(() => pickerYear++),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 월 그리드 (4×3) — 터치 즉시 적용, 확인 버튼 없음
                // [DU292 MP1] 칸 높이 = 글 한 줄 높이 + 16 과 48 중 큰 값, '12월' 이 칸 폭에 안 들어가면 3열.
                //   전에는 비율 1.7 고정이라 360 에서 43.5(터치 미달), 큰 글자에서 글이 칸보다 높아 잘리고 '10/월' 로 쪼개졌다.
                LayoutBuilder(builder: (lctx, cons) {
                  final monthStyle = DefaultTextStyle.of(lctx).style.merge(
                      const TextStyle(fontSize: 16, fontWeight: FontWeight.w700));
                  final tp = TextPainter(
                    text: TextSpan(text: '12월', style: monthStyle),
                    textDirection: Directionality.of(lctx),
                    textScaler: MediaQuery.textScalerOf(lctx),
                    locale: Localizations.maybeLocaleOf(lctx),
                  )..layout();
                  final textW = tp.width;
                  final textH = tp.height;
                  tp.dispose();
                  final cols = (cons.maxWidth - 8 * 3) / 4 >= textW + 16 ? 4 : 3;
                  final extent = textH + 16 > 48 ? textH + 16 : 48.0;
                  return GridView(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisExtent: extent,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  children: List.generate(12, (i) {
                    final m = i + 1;
                    final selectable = isSelectable(pickerYear, m);
                    // 현재 화면에 표시 중인 월이 선택 표시됨
                    final isSelected =
                        m == _month && pickerYear == _year;
                    return GestureDetector(
                      onTap: !selectable
                          ? null
                          : () {
                              // 즉시 적용: 닫은 뒤 결과값 캡처
                              resultYear = pickerYear;
                              resultMonth = m;
                              Navigator.pop(ctx);
                            },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          // [DU292 MP2] 고를 수 없는 달은 면 없이(투명) — 글은 읽히게 두고 면으로 구분한다
                          color: isSelected
                              ? AppColors.brand
                              : (selectable ? AppColors.background : Colors.transparent),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '$m월',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            // [DU292 MP2] grey400(1.75) → textTertiary(흰 위 5.25, DU272·276 선례)
                            color: !selectable
                                ? AppColors.textTertiary
                                : isSelected
                                    ? AppColors.textOnDark
                                    : AppColors.textPrimary,
                          ),
                        ),
                      ),
                    );
                  }),
                  );
                }),
                const SizedBox(height: 16),
              ],
            ),
          );
        },
      ),
    );

    // 시트가 닫힌 뒤 결과 적용
    if (!mounted) return;
    if (resultYear != null &&
        resultMonth != null &&
        (resultYear != _year || resultMonth != _month)) {
      setState(() {
        _year = resultYear!;
        _month = resultMonth!;
      });
      _reloadAttendances();
    }
  }

  // ── 데이터 계산 헬퍼 ─────────────────────────────────────────

  /// 이번 달 지원서 목록 (CalendarHelper 사용)
  List<ApplicationModel> get _monthApps {
    final focusedDay = DateTime.utc(_year, _month, 1); // [R6-B J27] 달 = civil 월 키
    return CalendarHelper.getThisMonthApplications(_allApplications, focusedDay);
  }

  /// [P3 · 판정 P3_earnings_definition_decision_1] 이 달의 수입 — 홈·내 일정과 같은 공용 회차 계산 한 벌.
  ///   [AUD-4 H3] 지원서를 200 건 상한까지만 읽었으면 예정 일부가 빠졌을 수 있다 — 부분합을 전체처럼 말하지 않는다.
  MonthlyEarnings get _earnings => WorkerEarnings.compute(
        year: _year,
        month: _month,
        now: AppClock.now(),
        applications: _allApplications,
        attendances: _attendances,
        applicationsPartial: _allApplications.length >= 200,
      );

  /// 근무 내역 목록 — 요약과 같은 회차(날짜 ASC) + 검토 중 지원(합계 밖 · 기존 지원 상태 안내).
  ///
  /// [.6-P2] 과거 근무는 근태가 근거다 — 지원서가 취소됐든 조회에서 빠졌든 일한 사실은 남는다(공용 계산이 보존한다).
  List<_IncomeRow> get _incomeRows {
    final rows = <_IncomeRow>[
      for (final o in _earnings.listed)
        _IncomeRow(date: o.day, app: o.app, att: o.att, occ: o),
      for (final a in _monthApps)
        if (a.status == AppStatus.pending) _IncomeRow(date: a.workDate, app: a),
    ];
    rows.sort((a, b) => a.date.compareTo(b.date));
    return rows;
  }

  double _s(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    if (w < 360) return 0.82;
    if (w < 400) return 0.92;
    if (w < 480) return 1.0;
    return 1.08;
  }

  @override
  Widget build(BuildContext context) {
    final s = _s(context);
    final earnings = _earnings;
    String bucketValue(EarningsBucket b) => _amountOrUnknown(() => EarningsText.amount(earnings, b));

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          '수입 현황',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        // leading을 명시해야 흰 배경에서 아이콘이 보임
        // foregroundColor만 지정하면 테마 오버라이드에 묻혀 흰색으로 렌더링될 수 있음
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new,
            color: AppColors.textPrimary,
            size: 20,
          ),
          padding: const EdgeInsets.all(14), // 48dp 터치 영역 확보
          onPressed: () => Navigator.pop(context),
        ),
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: AppColors.borderLight),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _loadAll,
        // [BOTTOM-SURFACE-FILL] 이 화면은 전폭 흰 섹션 + 명시적 회색
        //   구분선 구성이다. 내용이 짧으면(특히 빈 상태) 흰 면이 중간에서
        //   끊기고 그 아래 회색이 드러나, 탭바까지 "무언가 들어올 자리"처럼
        //   보였다. 면을 뷰포트 끝까지 잇는다 — 내용이 없다는 말과 자리가
        //   비어 있다는 말은 다르다. 내용이 길면 영향이 없다.
        child: ViewportFillSurface(
          physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── 월 네비게이터 ─────────────────────────────────────
              Container(
                color: AppColors.surface,
                padding: EdgeInsets.symmetric(vertical: 10 * s),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: Icon(Icons.chevron_left_rounded,
                          size: 28 * s, color: AppColors.textPrimary),
                      onPressed: _prevMonth,
                    ),
                    // [R7-P4.4E.6B] 좌우 이동 버튼 사이의 연월 칩이 줄어들 수
                    //   없었다 — 320dp 2.5px, 배율 2.0 183px 넘침(실측).
                    //   어느 달의 수입인지는 핵심 사실이므로 글자를 줄이거나
                    //   자르지 않고, 칩과 글자가 줄어들 수 있게만 바꾼다.
                    Flexible(
                      child: GestureDetector(
                        onTap: _showMonthPicker,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                              horizontal: 16 * s, vertical: 6 * s),
                          decoration: BoxDecoration(
                            color: AppColors.background,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Flexible(
                              child: Text(
                                '$_year년 $_month월',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            SizedBox(width: 4 * s),
                            Icon(Icons.keyboard_arrow_down_rounded,
                                size: 18 * s, color: AppColors.textSecondary),
                          ]),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.chevron_right_rounded,
                        size: 28 * s,
                        color: _isCurrentOrFuture
                            ? AppColors.textDisabled
                            : AppColors.textPrimary,
                      ),
                      onPressed: _isCurrentOrFuture ? null : _nextMonth,
                    ),
                  ],
                ),
              ),
              Container(height: 1, color: AppColors.borderLight),

              // ── 수입 요약 카드 ─────────────────────────────────────
              Container(
                color: AppColors.surface,
                padding: EdgeInsets.all(16 * s),
                child: Container(
                  padding: EdgeInsets.all(16 * s),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.borderLight),
                  ),
                  child: Column(
                    children: [
                      // [P3] 네 단계(서로 배타) — 홈·내 일정과 같은 이름·같은 값. 조회 실패는 0원/0건이 아니라 '확인 불가'.
                      for (final b in EarningsBucket.values) ...[
                        if (b != EarningsBucket.values.first) SizedBox(height: 10 * s),
                        _incomeRow(
                          s: s,
                          label: (_isLoading || _loadFailed)
                              ? EarningsText.name(b)
                              : EarningsText.label(b, earnings.of(b).count),
                          value: _isLoading ? null : bucketValue(b),
                        ),
                      ],
                      // 금액을 모르는 회차(예상 계산 불가 · 세전 누락)는 0원으로 더하지 않고 건수로 말한다.
                      if (!_isLoading && !_loadFailed)
                        for (final note in EarningsText.notes(earnings)) ...[
                          SizedBox(height: 8 * s),
                          SizedBox(
                            width: double.infinity,
                            child: Text(TextLayout.keepWords(note),
                                semanticsLabel: note,
                                style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                          ),
                        ],
                      SizedBox(height: 12 * s),
                      Divider(height: 1, color: AppColors.borderLight),
                      SizedBox(height: 12 * s),
                      _incomeRow(
                        s: s,
                        label: EarningsText.totalTitle(_month),
                        value: _isLoading ? null : _amountOrUnknown(() => EarningsText.total(earnings)),
                        isTotalRow: true,
                      ),
                      SizedBox(height: 4 * s),
                      SizedBox(
                        width: double.infinity,
                        child: Text(TextLayout.keepWords(EarningsText.totalNote),
                            semanticsLabel: EarningsText.totalNote,
                            style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                      ),
                    ],
                  ),
                ),
              ),
              Container(height: 8, color: AppColors.background),

              // ── 근무 내역 ─────────────────────────────────────────
              Container(
                color: AppColors.surface,
                padding:
                    EdgeInsets.fromLTRB(20 * s, 20 * s, 20 * s, 12 * s),
                child: SectionHeader(
                  title: '$_year년 $_month월 근무 내역',
                ),
              ),
              if (_isLoading)
                Container(
                  color: AppColors.surface,
                  padding: EdgeInsets.symmetric(vertical: 48 * s),
                  child: const Center(child: CircularProgressIndicator()),
                )
              // [.6-P2] 조회 실패는 "수입이 없다"가 아니다. 모르는 것과
              //   없는 것을 같은 화면으로 그리면 일한 돈이 사라진 것으로
              //   읽힌다.
              else if (_loadFailed && _incomeRows.isEmpty)
                _buildLoadErrorState(s)
              else if (_incomeRows.isEmpty)
                Container(
                  color: AppColors.surface,
                  padding: EdgeInsets.symmetric(
                      horizontal: 20 * s, vertical: 56 * s),
                  child: Column(
                    children: [
                      Icon(Icons.receipt_long_outlined,
                          size: 40 * s, color: AppColors.textTertiary),
                      SizedBox(height: 16 * s),
                      Text(
                        '아직 이번 달 수입이 없어요',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      SizedBox(height: 6 * s),
                      Text(
                        '첫 근무를 마치면 여기에 수입이 표시돼요',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w400,
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  color: AppColors.surface,
                  child: Column(
                    children: [
                      // 이전 데이터는 남기고, 지금 것이 최신이 아님을 말한다.
                      if (_loadFailed) _buildStaleBanner(s),
                      ..._incomeRows.asMap().entries.map((e) {
                        final i = e.key;
                        return _buildWorkRecord(
                            s, e.value, i < _incomeRows.length - 1);
                      }),
                    ],
                  ),
                ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  // ── 수입 행 위젯 ──────────────────────────────────────────────
  //
  // isTotalRow=false (기본): 근무 완료 / 근무 예정
  //   라벨: 16sp w500 textSecondary  |  금액: 16sp w600 textPrimary
  //
  // isTotalRow=true: 예상 수입 합계
  //   라벨: 17sp w700 brand          |  금액: 20sp w700 brand
  //
  // 금액 색상으로 행 종류를 구분하지 않는다 — Typography + 배치로 위계 표현.
  // (근무 완료에서 초록 제거: 초록은 결제 상태 뱃지 전용으로 남김)
  Widget _incomeRow({
    required double s,
    required String label,
    required String? value,
    bool isTotalRow = false,
  }) {
    final labelStyle = isTotalRow
        ? TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: AppColors.brand,
          )
        : TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w500,
            color: AppColors.textSecondary,
          );
    final valueStyle = isTotalRow
        ? TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: AppColors.brand,
            letterSpacing: -0.5,
          )
        : TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
            letterSpacing: -0.3,
          );

    // [AUD-3 M3 · impl_39] 홈 수입 행(R7-P2-1 P21-H)과 같은 배치 — 라벨·값 어느 쪽에도 flex 가 없는 Row 는
    //   '22,000원 + 확인 필요' 같은 긴 값이나 큰 글자에서 넘쳤다(390@1.0 50px · 320@2.0 기존 넘침). 금액은 줄이지 않고
    //   자리가 모자라면 다음 줄로 내린다. 들어갈 때의 모양은 이전과 같다(라벨 왼쪽 · 값 오른쪽).
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 4 * s,
        children: [
          Text(label, style: labelStyle),
          value == null
              ? SizedBox(
                  width: 80 * s,
                  height: 16 * s,
                  child: LinearProgressIndicator(
                    borderRadius: BorderRadius.circular(4),
                    color: AppColors.brand.withValues(alpha: 0.25),
                    backgroundColor: AppColors.borderLight,
                  ))
              : Text(value, style: valueStyle),
        ],
      ),
    );
  }

  // ── 근무 내역 행 ──────────────────────────────────────────────
  //
  // 급여 지급 상태 레이블 매핑 (AttendanceModel.wageStatus 기준):
  //   transferred → '이체 처리 완료'  (관리자가 앱 내 이체처리 완료)
  //   confirmed   → '지급 예정'       (급여 확정, 이체 전)
  //   calculated  → '급여 계산 완료'  (관리자가 금액 계산 완료, 확정 전)
  //   checkIn 있음 → '근무 완료'      (출근 기록 있음, 급여 미처리)
  //   확정 지원, checkIn 없음 → '근무 예정'
  //   기타(pending) → '검토중'
  //
  // PAID 상태(실제 금융 API 연결 후 → '입금 완료')는 AttendanceModel에
  // wageStatus = 'paid' 상수 추가 후 아래 분기에 추가 예정.
  /// [.6-P2] 조회 자체가 실패한 상태 — 비어 있는 것과 구분해 그린다.
  Widget _buildLoadErrorState(double s) => Container(
        color: AppColors.surface,
        padding:
            EdgeInsets.symmetric(horizontal: 20 * s, vertical: 48 * s),
        child: Column(
          children: [
            Icon(Icons.cloud_off_outlined,
                size: 40 * s, color: AppColors.textTertiary),
            SizedBox(height: 16 * s),
            Text(
              '근무 내역을 불러오지 못했어요',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
            SizedBox(height: 6 * s),
            Text(
              '수입이 없는 것이 아니라, 지금 확인할 수 없는 상태예요',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w400,
                color: AppColors.textTertiary,
              ),
            ),
            SizedBox(height: 16 * s),
            OutlinedButton.icon(
              onPressed: _isLoading ? null : _loadAll,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('다시 시도'),
            ),
          ],
        ),
      );

  /// [.6-P2] 이전 데이터는 살아 있지만 방금 조회가 실패한 상태.
  Widget _buildStaleBanner(double s) => Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 10 * s),
        color: AppColors.warning.withValues(alpha: 0.10),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 16 * s, color: AppColors.warning),
            SizedBox(width: 8 * s),
            Expanded(
              child: Text(
                '최신 정보를 불러오지 못했어요. 아래는 마지막으로 확인된 내역이에요.',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            TextButton(
              onPressed: _isLoading ? null : _loadAll,
              child: const Text('새로고침'),
            ),
          ],
        ),
      );

  /// [.6-P2] 업무명 — 지원서가 없으면 근태가 가진 것을 쓴다.
  static String _workTypeLabel(ApplicationModel? app, AttendanceModel? att) {
    if (app != null && app.selectedWorkType.isNotEmpty) {
      return app.selectedWorkType;
    }
    return att?.workType ?? '';
  }

  Widget _buildWorkRecord(double s, _IncomeRow row, bool showDivider) {
    const dowLabels = ['', '월', '화', '수', '목', '금', '토', '일'];
    final app = row.app;
    // [SIM-WORKER-WAGE-VIEW] 근무일은 KST 자정 instant — KST 달력일로 읽는다.
    //   기기 성분을 쓰면 GMT 기기에서 10/17 근무가 10/16 으로 보였다.
    final d = FormatHelper.toKstDate(row.date);
    final dateStr =
        '${d.month}/${d.day.toString().padLeft(2, '0')}(${dowLabels[d.weekday]})';

    // [P3 · 판정 §4.7] 줄은 자기 회차의 근태만 들고 온다(예전: 예정 줄이 지원서로 첫 근태를 찾았다 — 장기면 다른 날 근태).
    final att = row.att;
    final occ = row.occ;

    // [AUD-3 M3] null = 금액을 모른다(예상 계산 불가 · 세전 누락) — 0원으로 말하지 않는다.
    final int? displayWage;
    final String statusLabel;
    final Color statusColor;
    // 확정·지급 회차의 실수령 보조줄(세전 합계와 섞지 않는다).
    int? netWage;
    // 금액을 모를 때의 문구 — 확정·지급은 세전 누락, 그 밖은 예상 계산 불가.
    var unknownText = '금액 확인 필요';

    // [SIM-WORKER-WAGE-VIEW] 지급 상태는 급여 상세와 **같은 판정**(WorkerWageStatus)을 쓴다 — 계좌 재확인·노쇼·결근·중간정산.
    // [HB3-VISIBILITY] 금액은 공개 확정·이체 회차만(공용 계산이 displayWageDetail 로만 세전을 읽는다).
    final wageInfo = att == null ? null : WorkerWageStatus.of(att);
    final bucket = occ?.bucket;
    if (occ == null) {
      // 검토 중 지원 — 수입 합계 밖, 기존 지원 상태 안내만.
      displayWage = app == null ? null : CalendarHelper.expectedShiftWage(app);
      statusLabel = '검토중';
      statusColor = AppColors.warning;
    } else if (bucket == EarningsBucket.paid || bucket == EarningsBucket.confirmed) {
      displayWage = occ.gross;
      netWage = occ.net;
      unknownText = '세전 금액 확인 필요';
      statusLabel = wageInfo?.label ?? EarningsText.name(bucket!);
      statusColor = wageInfo?.color ?? AppColors.textSecondary;
    } else if (bucket == EarningsBucket.settling) {
      displayWage = occ.gross;
      // [DEVICE-MISMATCH-FIX] 일했고 급여는 아직 확정 전 — 요약의 '정산 중' 과 같은 이름.
      //   지원서가 없으면 예정 일당 근거가 없다 — 없는 금액을 지어내지 않는다.
      statusLabel = app == null ? '근무 기록 · 상세 확인 필요' : EarningsText.name(EarningsBucket.settling);
      statusColor = AppColors.textSecondary; // 급여 미처리 → 중립 회색
    } else if (bucket == EarningsBucket.scheduled) {
      displayWage = occ.gross;
      statusLabel = EarningsText.name(EarningsBucket.scheduled);
      statusColor = AppColors.brand;
    } else if (occ.note == EarningsNote.nonEarning && wageInfo != null) {
      // 노쇼·결근·출근 확인 필요 — 벌 돈 0(합계 밖).
      displayWage = 0;
      statusLabel = wageInfo.label;
      statusColor = wageInfo.color;
    } else {
      // [DEVICE-MISMATCH-FIX] 출근 기록 없이 그 날 예정 시간이 끝났다 — 예정 금액을 말하지 않는다(요약에서도 빠졌다).
      displayWage = 0;
      statusLabel = '출근 기록 없음';
      statusColor = AppColors.warningDark;
    }

    return Column(
      children: [
        // 전체 행 탭 → 급여 상세 화면 (WageDetailScreen)
        InkWell(
          // 지원서가 없으면 상세를 구성할 수 없다 — 탭을 열지 않는다.
          onTap: app == null
              ? null
              : () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => WageDetailScreen(
                        application: app,
                        attendance: att,
                        workDay: occ?.day,
                      ),
                    ),
                  ),
          child: Padding(
            padding:
                EdgeInsets.symmetric(horizontal: 16 * s, vertical: 14 * s),
            child: Row(
              children: [
                // 날짜
                SizedBox(
                  width: 72 * s,
                  child: Text(
                    dateStr,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                // 사업장 · 업무유형
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        // [.6-P2] 지원서가 없으면 근태가 가진 이름을 쓴다.
                        //   둘 다 없으면 없는 이름을 지어내지 않는다.
                        app?.businessName.isNotEmpty == true
                            ? app!.businessName
                            : (att?.businessName.isNotEmpty == true
                                ? att!.businessName
                                : '사업장 정보 없음'),
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_workTypeLabel(app, att).isNotEmpty) ...[
                        SizedBox(height: 2 * s),
                        Text(
                          _workTypeLabel(app, att),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w400,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(width: 8 * s),
                // 금액 + 상태
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      displayWage == null ? unknownText : FormatHelper.formatWage(displayWage),
                      style: displayWage == null
                          ? TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textSecondary,
                            )
                          : TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                              letterSpacing: -0.3,
                            ),
                    ),
                    if (netWage != null) ...[
                      SizedBox(height: 2 * s),
                      Text(
                        EarningsText.net(netWage),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                    SizedBox(height: 2 * s),
                    Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
                SizedBox(width: 4 * s),
                Icon(Icons.chevron_right,
                    size: 18 * s, color: AppColors.textTertiary),
              ],
            ),
          ),
        ),
        if (showDivider)
          Divider(
              height: 1,
              indent: 16 * s,
              endIndent: 16 * s,
              color: AppColors.borderLight),
      ],
    );
  }
}
