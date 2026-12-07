part of 'create_edit_work_detail_dialog.dart';

// 업무 상세 편집 화면(전체 화면) — 상태·검증·저장

// ============================================================
// 🎨 업무 상세 편집 화면 (Full-Screen, white-base)
// showAddDialog / showEditDialog 에서 Navigator.push로 진입
// ============================================================

/// [B5 invalid] 업무 추가·편집 공통 안내 — 시작 == 종료 회차.
const String _kShiftTimeEqualMessage = '시작 시간과 종료 시간이 같을 수 없습니다';

class _WorkDetailEditorScreen extends StatefulWidget {
  final bool isEdit;
  final List<BusinessWorkTypeModel> businessWorkTypes;
  final WorkDetailData? existingWork;
  final int currentCount;
  final List<int> workYears; // [12-06] 근무 연도(KST) — 최저시급 사전검사 기준

  const _WorkDetailEditorScreen({
    required this.isEdit,
    required this.businessWorkTypes,
    this.existingWork,
    this.currentCount = 0,
    this.workYears = const [],
  });

  @override
  State<_WorkDetailEditorScreen> createState() =>
      _WorkDetailEditorScreenState();
}

class _WorkDetailEditorScreenState extends State<_WorkDetailEditorScreen> {
  // ── State ──────────────────────────────────────────────────
  BusinessWorkTypeModel? _selectedWorkType;
  String _selectedWageType = 'hourly';
  String? _startTime;
  String? _endTime;
  String? _shiftType;
  bool _nightAllowanceApplied = true;
  bool _nightIncluded = false;
  int _breakMinutes = 0;
  String? _payScheduleType;
  int? _payScheduleDay;
  String? _payScheduleTime;
  String _taxDeductionType = InsuranceRateModel.typeNone;

  // 미저장 변경 추적
  bool _isDirty = false;

  // baseHourlyWage stale 추적 — wage 변경 후 baseHourly 재입력 없으면 stale
  bool _baseHourlyIsStale = false;

  late final TextEditingController _wageController;
  late final TextEditingController _countController;
  late final TextEditingController _baseHourlyWageController;
  late final TextEditingController _descriptionController;

  // Section GlobalKeys (scroll-to-first-error)
  /// [SA-MINWAGE.51] 저장 직전 최저임금 판정 — 설정을 다시 읽고(실패하면 이미 가진 값) 서버와 같은 식으로 본다.
  Future<String?> _minimumWageViolationNow(int wage) async {
    await WageCalculator.loadMinimumWages();
    // [MW-52] 그 연도 기준을 확인할 수 없으면 저장하지 않는다(다른 연도 값으로 대신 통과시키지 않는다).
    // [12-06] 근무 연도 중 가장 엄한 기준(서버는 근무일마다 그 해 기준) — 12월에 다음 해 공고를 올바르게 판정
    final year = WageCalculator.strictestMinimumWageYear(widget.workYears);
    final minimum = WageCalculator.minimumWageForYear(year);
    if (minimum == null) return '$year년 최저임금 기준을 확인할 수 없어 저장하지 않았습니다. 관리자에게 문의해 주세요.';
    return WageCalculator.minimumWageViolation(
      wageType: _selectedWageType, wage: wage, minimumWage: minimum,
      startTime: _startTime ?? '', endTime: _endTime ?? '', breakMinutes: _breakMinutes);
  }

  final _keyWorkType    = GlobalKey();
  final _keyWage        = GlobalKey();
  final _keyTime        = GlobalKey();
  final _keyBreak       = GlobalKey();
  final _keyBaseHourly  = GlobalKey();
  final _keyNight       = GlobalKey();
  final _keyDeduction   = GlobalKey();
  final _keyPaySchedule = GlobalKey();
  final _keyCount       = GlobalKey();
  final _keySettlement  = GlobalKey();

  /// [CTF-01] ③ 급여·정산 설정 펼침 여부.
  ///
  /// ③을 뒤로 두는 이유는 "선택이라 덜 중요해서"가 아니라, 핵심 모집·근무조건보다
  /// **급여 처리/정산 운영 성격이 강해서** 정보 우선순위를 낮춘 것이다.
  ///
  /// 다만 급여 지급 일정은 [_save]의 저장 필수 조건이다(payScheduleType null이면
  /// 저장 차단). 필수인데 아직 정해지지 않은 결정을 접어서 숨기면 안 되므로
  /// 초기 펼침은 값의 완결 여부로 정한다 — [_isSettlementComplete] 참조.
  ///   신규 작성                  → 미완결 → OPEN
  ///   편집 + 지급 일정 유효       → 완결  → CLOSED (헤더 요약으로 값 인지)
  ///   편집 + 지급 일정 미설정/불완전 → 미완결 → OPEN (legacy 문서 가능)
  ///
  /// 공제 방식은 default(세금 없음)도 유효한 값이라 이 판정에 넣지 않는다 —
  /// `값이 있다 != 사용자가 설정했다`이고, 저장을 막지도 않는다.
  bool _settlementExpanded = false;

  /// 저장에 필요한 정산 값이 모두 채워져 있는가.
  ///
  /// [_save]의 지급 일정 검증과 같은 조건만 본다. 주/월 지급은 지급일까지
  /// 있어야 저장되므로 함께 확인한다. 별도 dirty/설정 추적 상태를 만들지 않는다.
  bool _isSettlementComplete() {
    if (_payScheduleType == null) return false;
    if ((_payScheduleType == 'weekly' || _payScheduleType == 'monthly') &&
        _payScheduleDay == null) {
      return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    if (widget.isEdit && widget.existingWork != null) {
      final w = widget.existingWork!;
      _selectedWageType = w.wageType;
      _startTime = w.startTime;
      _endTime = w.endTime;
      _shiftType = w.shiftType;
      _nightAllowanceApplied = w.nightAllowanceApplied;
      _nightIncluded = w.nightIncluded;
      _breakMinutes = w.breakMinutes;
      _payScheduleType = w.payScheduleType;
      _payScheduleDay = w.payScheduleDay;
      _payScheduleTime = w.payScheduleTime;
      _taxDeductionType = w.taxDeductionType;
      _wageController =
          TextEditingController(text: FormatHelper.formatNumber(w.wage));
      _countController =
          TextEditingController(text: w.requiredCount.toString());
      _baseHourlyWageController = TextEditingController(
        text: w.baseHourlyWage != null
            ? FormatHelper.formatNumber(w.baseHourlyWage!)
            : '',
      );
      _descriptionController =
          TextEditingController(text: w.description ?? '');
      // [WORKTYPE-IDENTITY · D7] 수정 모드는 업무 유형을 고르지 않는다(선택 UI 자체가 없다 —
      //   4H.0B-IDENTITY-LOCK). 예전에는 현재 활성 목록에서 이 업무를 이름으로 찾고, 없으면
      //   목록의 **첫 업무**를 골라 두었다가 저장 결과에 실었다 — 업무가 비활성화되거나 이름이
      //   바뀐 뒤 임금만 고쳐도 근무가 다른 업무로 바뀌었다. 정체성은 저장본 그대로 둔다.
      _selectedWorkType = null;
    } else {
      _wageController = TextEditingController();
      _countController = TextEditingController();
      _baseHourlyWageController = TextEditingController();
      _descriptionController = TextEditingController();
    }

    // [CTF-01] ③ 초기 펼침 — 저장 필수인 지급 일정이 미완결이면 펼친 채 시작한다.
    //   신규는 항상 미완결이므로 OPEN, 유효한 값을 가진 편집만 CLOSED가 된다.
    _settlementExpanded = !_isSettlementComplete();

    // _isDirty 리스너 — 텍스트 필드 변경 시 마킹
    for (final c in [
      _wageController,
      _countController,
      _baseHourlyWageController,
      _descriptionController,
    ]) {
      c.addListener(_markDirty);
    }

    // wage 변경 시 기존 baseHourlyWage stale 처리
    _wageController.addListener(_onWageChangedForBaseHourly);
    // baseHourlyWage 재입력 시 stale 해제
    _baseHourlyWageController.addListener(_onBaseHourlyChanged);
  }

  void _markDirty() {
    if (!_isDirty) setState(() => _isDirty = true);
  }

  /// wage 텍스트 변경 시: 기존 baseHourlyWage를 stale로 표시.
  /// 매 keystroke마다 controller를 clear하지 않고 flag만 세움 → UX 보존.
  void _onWageChangedForBaseHourly() {
    if (!_baseHourlyIsStale &&
        _baseHourlyWageController.text.isNotEmpty) {
      _baseHourlyIsStale = true; // setState 불필요 — save-time only
    }
  }

  /// baseHourlyWage 직접 편집 시: stale 해제 (사용자가 새로 입력한 값).
  void _onBaseHourlyChanged() {
    if (_baseHourlyIsStale) _baseHourlyIsStale = false;
  }

  /// baseHourlyWage 의존 필드(start/end/break/wageType) 변경 시 stale 값 제거.
  void _clearBaseHourlyIfStale() {
    if (_baseHourlyWageController.text.isNotEmpty) {
      _baseHourlyWageController.text = '';
    }
    _baseHourlyIsStale = false; // 이미 clear됐으므로 flag 초기화
  }

  @override
  void dispose() {
    _wageController.removeListener(_onWageChangedForBaseHourly);
    _baseHourlyWageController.removeListener(_onBaseHourlyChanged);
    for (final c in [
      _wageController,
      _countController,
      _baseHourlyWageController,
      _descriptionController,
    ]) {
      c.removeListener(_markDirty);
      c.dispose();
    }
    super.dispose();
  }

  // ── 닫기 (미저장 확인 포함) ─────────────────────────────────
  Future<void> _handleClose() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_isDirty) {
      Navigator.of(context).pop();
      return;
    }
    if (!mounted) return;
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '작성 중인 내용을 취소할까요?',
      message: '입력한 내용은 저장되지 않습니다.',
      confirmText: '취소',
      cancelText: '계속 작성',
      confirmColor: AppColors.errorDark,
    );
    if (!mounted) return;
    if (confirmed) Navigator.of(context).pop();
  }

  void _scrollToFirstError(GlobalKey key) {
    // [CTF-01] ③이 접혀 있으면 그 안의 섹션은 빌드되지 않아 currentContext가
    //   null이다. 그대로 두면 "급여 지급 일정을 선택해주세요"가 떠도 어디를
    //   고쳐야 하는지 화면에 보이지 않는다(급여 지급 일정은 저장 필수).
    //   먼저 펼치고 다음 프레임에 스크롤한다.
    if ((key == _keyDeduction || key == _keyPaySchedule) &&
        !_settlementExpanded) {
      setState(() => _settlementExpanded = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureVisible(key);
      });
      return;
    }
    _ensureVisible(key);
  }

  void _ensureVisible(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      alignment: 0.0,
    );
  }

  // ── Build ───────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = widget.isEdit
        ? '${widget.existingWork?.workType ?? ''} 수정'
        : '업무 추가';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleClose();
      },
      child: Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(
          icon: const Icon(Icons.close, color: AppColors.textPrimary),
          onPressed: _handleClose,
        ),
        title: Text(
          title,
          style: ResponsiveHelper.subtitleStyle(context).copyWith(
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: AppColors.grey100),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: _buildCTA(theme),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
        children: [
          // ═══ ① 핵심 모집조건 ═══
          _groupHeader(context, '핵심 모집조건'),

          // 업무 유형
          // [4H.0B-IDENTITY-LOCK] isEdit=true 시 workType picker 비활성 — 변경 시 workDetailId 파괴
          // businessWorkTypes.isEmpty fallback은 기존 그대로 유지
          KeyedSubtree(
            key: _keyWorkType,
            child: !widget.isEdit && widget.businessWorkTypes.isNotEmpty
                ? WorkDetailDialog._buildWorkTypeSection(
                    context,
                    theme,
                    widget.businessWorkTypes,
                    _selectedWorkType,
                    setState,
                    (wt) { _selectedWorkType = wt; _isDirty = true; },
                  )
                : WorkDetailDialog._buildEditWarningCard(context),
          ),
          const SizedBox(height: 20),

          // ② 급여 타입
          WorkDetailDialog._buildWageTypeSection(
            context,
            theme,
            _selectedWageType,
            setState,
            (type) {
              _selectedWageType = type;
              _isDirty = true;
              if (type != 'daily') {
                _shiftType = null;
                _nightIncluded = false;
              }
              // daily→hourly 전환 시 stale baseHourlyWage 제거
              _clearBaseHourlyIfStale();
            },
          ),
          const SizedBox(height: 20),

          // ③ 급여 금액
          KeyedSubtree(
            key: _keyWage,
            child: WorkDetailDialog._buildWageSection(
              context,
              theme,
              _selectedWageType,
              _wageController,
              _startTime,
              _endTime,
              _breakMinutes,
              minWageYear: WageCalculator.strictestMinimumWageYear(widget.workYears),
            ),
          ),
          const SizedBox(height: 20),

          // 기초 시급 — 일급 선택 시 급여의 종속값이므로 급여 바로 뒤에 둔다
          if (_selectedWageType == 'daily') ...[
            KeyedSubtree(
              key: _keyBaseHourly,
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _wageController,
                builder: (ctx, __, ___) =>
                    WorkDetailDialog._buildBaseHourlyWageSection(
                  ctx,
                  theme,
                  _wageController,
                  _baseHourlyWageController,
                  _startTime,
                  _endTime,
                  _breakMinutes,
                  minWageYear: WageCalculator.strictestMinimumWageYear(widget.workYears),
                ),
              ),
            ),
            const SizedBox(height: 20),
          ],

          // ④ 필요 인원
          KeyedSubtree(
            key: _keyCount,
            child: widget.isEdit
                ? WorkDetailDialog._buildEditCountSection(
                    context,
                    theme,
                    _countController,
                    widget.currentCount,
                  )
                : WorkDetailDialog._buildCountSection(
                    context,
                    theme,
                    _countController,
                  ),
          ),
          const SizedBox(height: 20),

          // ⑤ 근무 시간
          KeyedSubtree(
            key: _keyTime,
            child: WorkDetailDialog._buildTimeSection(
              context,
              theme,
              _startTime,
              _endTime,
              _breakMinutes,
              setState,
              (t) {
                if (t != null) {
                  _startTime = t;
                  _isDirty = true;
                  _clearBaseHourlyIfStale();
                }
              },
              (t) {
                if (t != null) {
                  _endTime = t;
                  _isDirty = true;
                  _clearBaseHourlyIfStale();
                }
              },
            ),
          ),
          const SizedBox(height: 20),

          // ═══ ② 추가 근무조건 ═══
          // 저장 필수 여부와 무관하게 근무가 실제로 어떻게 이뤄지는지를
          // 정하는 값이므로 접지 않는다.
          _groupHeader(context, '추가 근무조건'),

          // 휴게시간
          KeyedSubtree(
            key: _keyBreak,
            child: _WorkDetailPaySections._buildBreakMinutesSection(
              context,
              theme,
              _breakMinutes,
              setState,
              (v) {
                _breakMinutes = v;
                _isDirty = true;
                _clearBaseHourlyIfStale();
              },
            ),
          ),
          const SizedBox(height: 20),

          // ⑧ 야간수당
          KeyedSubtree(
            key: _keyNight,
            child: WorkDetailDialog._buildShiftAndNightSection(
              context,
              theme,
              _selectedWageType,
              _shiftType,
              _nightAllowanceApplied,
              _nightIncluded,
              setState,
              (v) { _shiftType = v; _isDirty = true; },
              (v) {
                _nightAllowanceApplied = v;
                _isDirty = true;
                if (!v) _nightIncluded = false;
              },
              (v) { _nightIncluded = v; _isDirty = true; },
            ),
          ),
          const SizedBox(height: 20),

          // ═══ ③ 급여·정산 설정 ═══
          // 마지막에 두는 이유는 선택이라서가 아니라, 핵심 모집·근무조건보다
          // 급여 처리/정산 운영 성격이 강해 정보 우선순위를 낮춘 것이다.
          // 급여 지급 일정은 저장 필수이므로 미완결 상태(신규 포함)에서는
          // 펼친 채 시작한다. 접히는 것은 유효한 값을 가진 편집뿐이고,
          // 그 경우 헤더 요약으로 현재 값을 알 수 있다.
          // 접힌 상태에서 이 안의 검증이 실패하면 _scrollToFirstError가 먼저 펼친다.
          _settlementGroup(context, theme, children: [
              // 공제 방식
              KeyedSubtree(
                key: _keyDeduction,
                child: _WorkDetailPaySections._buildTaxDeductionSection(
                  context,
                  theme,
                  _taxDeductionType,
                  setState,
                  (v) { _taxDeductionType = v; _isDirty = true; },
                ),
              ),
              const SizedBox(height: 20),

              // 급여 지급 일정 — 저장 필수 항목
              KeyedSubtree(
                key: _keyPaySchedule,
                child: _WorkDetailPaySections._buildPayScheduleSection(
                  context,
                  theme,
                  _payScheduleType,
                  _payScheduleDay,
                  _payScheduleTime,
                  setState,
                  (t) { _payScheduleType = t; _payScheduleDay = null; _isDirty = true; },
                  (d) { _payScheduleDay = d; _isDirty = true; },
                  (t) { _payScheduleTime = t; _isDirty = true; },
                ),
              ),
          ]),
          const SizedBox(height: 20),

          // ⑪ 업무 설명 — V1 비노출 (schema/data 유지, 입력 UI hidden)
          // TODO(v2): WorkDetailData.description 사용자 노출 경로 추가 시 복원
        ],
      ),
    ),   // Scaffold
    );   // PopScope
  }

  // ── [CTF-01] 정보 위계 ──────────────────────────────────────
  //
  // 11개 섹션을 평면 나열하던 구조를 세 묶음으로 나눈다.
  // 필수/선택 이분법이 아니라 **의미 단위**다 —
  //   ① 핵심 모집조건   무엇을·얼마에·몇 명·언제 (기초 시급은 급여 종속값)
  //   ② 추가 근무조건   근무가 실제로 어떻게 이뤄지는가
  //   ③ 급여·정산 설정  돈이 어떻게 처리·지급되는가 (우선순위만 낮춤)
  // 업무 설명은 자유 서술이라 ②의 구조화된 설정과 묶지 않는다.

  /// 위계 제목 — ①②용. 접히지 않는다.
  Widget _groupHeader(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        title,
        style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500)
            .copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      ),
    );
  }

  /// ③ 헤더 요약 — 접힌 상태에서도 현재 값을 알 수 있게 한다.
  ///
  /// `값 존재 != 사용자 설정`이므로 자동 펼침 대신 이 요약으로 인지시킨다.
  /// 새 상태를 만들지 않고 현재 컨트롤러/필드 값만 읽어 문자열로 만든다.
  String _settlementSummary() {
    final deduction = InsuranceRateModel.typeLabel(_taxDeductionType);
    final String schedule;
    switch (_payScheduleType) {
      case 'same_day':
        schedule = '당일 지급';
      case 'next_day':
        schedule = '익일 지급';
      case 'weekly':
        schedule = _payScheduleDay == null
            ? '매주 지급'
            : '매주 ${_weekdayLabel(_payScheduleDay!)} 지급';
      case 'monthly':
        schedule = _payScheduleDay == null
            ? '매월 지급'
            : (_payScheduleDay == 31 ? '매월 말일 지급' : '매월 $_payScheduleDay일 지급');
      default:
        schedule = '지급 일정 미설정';
    }
    return '$deduction · $schedule';
  }

  /// payScheduleDay 1~7(월~일) → '금요일' 형태.
  String _weekdayLabel(int day) =>
      '${const ['월', '화', '수', '목', '금', '토', '일'][(day - 1).clamp(0, 6)]}요일';

  /// ③ 묶음 — 기본 접힘 + 헤더 요약 + 펼침 토글.
  Widget _settlementGroup(BuildContext context, ThemeData theme,
      {required List<Widget> children}) {
    return Container(
      key: _keySettlement,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(
                () => _settlementExpanded = !_settlementExpanded),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '급여·정산 설정',
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _settlementSummary(),
                          style: ResponsiveHelper.tinyStyle(context,
                              color: AppColors.grey500),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _settlementExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    color: AppColors.grey500,
                  ),
                ],
              ),
            ),
          ),
          if (_settlementExpanded) ...[
            Divider(height: 1, thickness: 0.5, color: AppColors.grey100),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── Sticky CTA ──────────────────────────────────────────────
  Widget _buildCTA(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: SizedBox(
        width: double.infinity,
        height: 56,
        child: ElevatedButton(
          onPressed: _save,
          style: ElevatedButton.styleFrom(
            backgroundColor: theme.primaryColor,
            foregroundColor: AppColors.textOnDark,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Text(
            widget.isEdit ? '저장' : '업무 추가',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
          ),
        ),
      ),
    );
  }

  // ── Validation & Save ───────────────────────────────────────
  Future<void> _save() async {
    FocusManager.instance.primaryFocus?.unfocus();

    if (widget.isEdit) {
      // ── Edit mode ──
      final wage = int.tryParse(_wageController.text.replaceAll(',', ''));
      final count = int.tryParse(_countController.text);

      if (wage == null || wage <= 0 || count == null || count <= 0) {
        _scrollToFirstError(_keyWage);
        ToastHelper.showError('유효한 금액(0원 초과)과 인원(1명 이상)을 입력하세요');
        return;
      }
      // 서버 경계(정수 1–999)와 같게.
      if (!isValidRequiredCount(count)) {
        _scrollToFirstError(_keyCount);
        ToastHelper.showError(requiredCountInvalidMessage);
        return;
      }

      // [B5 · 12-07 invalid] 편집도 추가와 같은 검사 — 시작 == 종료 회차는 저장하지 않는다(서버 SHIFT_TIME_INVALID 와 같은 판정).
      if (Kst.isScheduledShiftInvalid(_startTime, _endTime)) {
        _scrollToFirstError(_keyTime);
        ToastHelper.showError(_kShiftTimeEqualMessage);
        return;
      }

      if (widget.currentCount > 0 && count < widget.currentCount) {
        if (!mounted) return;
        final proceed = await DialogHelper.showConfirm(
          context,
          title: '모집인원 축소 경고',
          message: '현재 확정 인원(${widget.currentCount}명)보다 적게 설정합니다.\n'
              '이미 확정된 인원이 초과 상태가 됩니다. 계속하시겠습니까?',
          confirmText: '저장',
          // [DU309] 정원 저장은 brand, 초과 상태의 주의는 머리 아이콘에 유지.
          icon: Icons.warning_amber,
          iconColor: AppColors.warning,
        );
        if (!proceed) return;
        if (!mounted) return;
      }

      if (_selectedWageType == 'daily' && _shiftType == null) {
        _scrollToFirstError(_keyNight);
        ToastHelper.showError('일급제는 근무 시간대(주간/석간/야간)를 선택해주세요');
        return;
      }

      if (_payScheduleType == null) {
        _scrollToFirstError(_keyPaySchedule);
        ToastHelper.showError('급여 지급 일정을 선택해주세요');
        return;
      }

      if ((_payScheduleType == 'weekly' || _payScheduleType == 'monthly') &&
          _payScheduleDay == null) {
        _scrollToFirstError(_keyPaySchedule);
        ToastHelper.showError(
          _payScheduleType == 'weekly' ? '지급 요일을 선택해주세요' : '지급 날짜를 선택해주세요',
        );
        return;
      }

      // [SA-MINWAGE.51] 최저임금 — 등록·수정 같은 판정, 서버(지원·초대 writer)와 같은 식. 미달 공고는 서버가 모든 지원·초대를
      //   거절하므로 '그래도 저장'을 두지 않는다. 저장 직전 설정을 다시 읽는다(다른 기기에서 SA 가 바꾼 값).
      final minViolation = await _minimumWageViolationNow(wage);
      if (!mounted) return;
      if (minViolation != null) {
        _scrollToFirstError(_keyWage);
        // 320·1.3 기기에서 '않습니/다'로 끊겼다 — 낱말 단위 줄바꿈.
        ToastHelper.showError(TextLayout.keepWords('$minViolation\n이 금액으로는 근로자 지원·초대가 받아들여지지 않습니다.'));
        return;
      }

      // stale baseHourlyWage → null (새 계산 기준 불일치 방지)
      final editBaseHourly = _baseHourlyIsStale
          ? null
          : int.tryParse(_baseHourlyWageController.text.replaceAll(',', ''));

      // manual baseHourlyWage 최저임금 미달 경고 (OPTION A: confirm dialog)
      if (_selectedWageType == 'daily' &&
          editBaseHourly != null &&
          editBaseHourly < WageCalculator.currentMinimumWage) {
        if (!mounted) return;
        final proceed = await DialogHelper.showConfirm(
          context,
          title: '통상시급 최저임금 미달 경고',
          message: '수동 입력한 통상시급(${Money.won(editBaseHourly)})이\n'
              '최저임금(${Money.won(WageCalculator.currentMinimumWage)})보다 낮습니다.\n\n'
              '야간수당 계산 기준에 사용됩니다. 그래도 저장하시겠습니까?',
          confirmText: '저장',
          cancelText: '수정하기',
          confirmColor: AppColors.errorDark,
          icon: Icons.warning_amber,
          iconColor: AppColors.errorDark,
        );
        if (!proceed) return;
        if (!mounted) return;
      }

      // [D7] 업무 정체성(이름·아이콘·색·업무유형 id)은 싣지 않는다 — 호출자는 기존 값을 유지한다.
      //   업무를 바꾸려면 근무를 지우고 새로 추가한다(서버의 지원자 보호 관문이 그 경로에 있다).
      Navigator.of(context).pop(<String, dynamic>{
        'wage': wage,
        'wageType': _selectedWageType,
        'requiredCount': count,
        'startTime': _startTime,
        'endTime': _endTime,
        if (_shiftType != null) 'shiftType': _shiftType,
        'nightAllowanceApplied': _nightAllowanceApplied,
        'nightIncluded': _nightIncluded,
        'breakMinutes': _breakMinutes,
        'baseHourlyWage': editBaseHourly,
        // [R5.3C.1] 통상시급을 누가 정했는지 함께 남긴다 — 값의 부재도 선언이다.
        'baseHourlyWageMode': editBaseHourly != null
            ? WorkDetailData.baseHourlyManual
            : WorkDetailData.baseHourlyAuto,
        'payScheduleType': _payScheduleType,
        if (_payScheduleDay != null) 'payScheduleDay': _payScheduleDay,
        if (_payScheduleTime != null) 'payScheduleTime': _payScheduleTime,
        'taxDeductionType': _taxDeductionType,
        if (_descriptionController.text.trim().isNotEmpty)
          'description': _descriptionController.text.trim(),
      });
    } else {
      // ── Add mode ──
      if (_selectedWorkType == null) {
        _scrollToFirstError(_keyWorkType);
        ToastHelper.showError('업무 유형을 선택해주세요');
        return;
      }
      if (_startTime == null || _endTime == null) {
        _scrollToFirstError(_keyTime);
        ToastHelper.showError('근무 시간을 설정해주세요');
        return;
      }
      if (_wageController.text.isEmpty) {
        _scrollToFirstError(_keyWage);
        ToastHelper.showError('급여를 입력해주세요');
        return;
      }
      if (_countController.text.isEmpty) {
        _scrollToFirstError(_keyCount);
        ToastHelper.showError('모집 인원을 입력해주세요');
        return;
      }

      final wage = int.tryParse(_wageController.text.replaceAll(',', ''));
      final count = int.tryParse(_countController.text);

      if (wage == null || wage <= 0) {
        _scrollToFirstError(_keyWage);
        ToastHelper.showError('유효한 급여를 입력해주세요');
        return;
      }

      // [SA-MINWAGE.51] 최저임금 — 등록·수정 같은 판정, 서버(지원·초대 writer)와 같은 식. 미달 공고는 서버가 모든 지원·초대를
      //   거절하므로 '그래도 저장'을 두지 않는다. 저장 직전 설정을 다시 읽는다(다른 기기에서 SA 가 바꾼 값).
      final minViolation = await _minimumWageViolationNow(wage);
      if (!mounted) return;
      if (minViolation != null) {
        _scrollToFirstError(_keyWage);
        ToastHelper.showError(TextLayout.keepWords('$minViolation\n이 금액으로는 근로자 지원·초대가 받아들여지지 않습니다.'));
        return;
      }

      if (count == null || count <= 0) {
        _scrollToFirstError(_keyCount);
        ToastHelper.showError('유효한 인원 수를 입력해주세요');
        return;
      }
      // 서버 경계(정수 1–999)와 같게.
      if (!isValidRequiredCount(count)) {
        _scrollToFirstError(_keyCount);
        ToastHelper.showError(requiredCountInvalidMessage);
        return;
      }

      // [B5 invalid] 편집 분기와 같은 공용 판정·같은 안내.
      if (Kst.isScheduledShiftInvalid(_startTime, _endTime)) {
        _scrollToFirstError(_keyTime);
        ToastHelper.showError(_kShiftTimeEqualMessage);
        return;
      }

      if (_selectedWageType == 'daily' && _shiftType == null) {
        _scrollToFirstError(_keyNight);
        ToastHelper.showError('일급제는 근무 시간대(주간/석간/야간)를 선택해주세요');
        return;
      }

      if (_payScheduleType == null) {
        _scrollToFirstError(_keyPaySchedule);
        ToastHelper.showError('급여 지급 일정을 선택해주세요');
        return;
      }

      if ((_payScheduleType == 'weekly' || _payScheduleType == 'monthly') &&
          _payScheduleDay == null) {
        _scrollToFirstError(_keyPaySchedule);
        ToastHelper.showError(
          _payScheduleType == 'weekly' ? '지급 요일을 선택해주세요' : '지급 날짜를 선택해주세요',
        );
        return;
      }

      // stale baseHourlyWage → null (wage 변경 후 재입력 없으면 auto-calc 사용)
      final addBaseHourly = _baseHourlyIsStale
          ? null
          : int.tryParse(_baseHourlyWageController.text.replaceAll(',', ''));

      // manual baseHourlyWage 최저임금 미달 경고 (OPTION A: confirm dialog)
      if (_selectedWageType == 'daily' &&
          addBaseHourly != null &&
          addBaseHourly < WageCalculator.currentMinimumWage) {
        if (!mounted) return;
        final proceed = await DialogHelper.showConfirm(
          context,
          title: '통상시급 최저임금 미달 경고',
          message: '수동 입력한 통상시급(${Money.won(addBaseHourly)})이\n'
              '최저임금(${Money.won(WageCalculator.currentMinimumWage)})보다 낮습니다.\n\n'
              '야간수당 계산 기준에 사용됩니다. 그래도 저장하시겠습니까?',
          confirmText: '저장',
          cancelText: '수정하기',
          confirmColor: AppColors.errorDark,
          icon: Icons.warning_amber,
          iconColor: AppColors.errorDark,
        );
        if (!proceed) return;
        if (!mounted) return;
      }

      Navigator.of(context).pop(
        WorkDetailInput(
          workTypeId: _selectedWorkType!.id,
          workType: _selectedWorkType!.name,
          workTypeIcon: _selectedWorkType!.icon,
          workTypeColor: _selectedWorkType!.color ?? '#FFFFFF',
          workTypeBackgroundColor: _selectedWorkType!.backgroundColor,
          wage: wage,
          requiredCount: count,
          startTime: _startTime!,
          endTime: _endTime!,
          wageType: _selectedWageType,
          shiftType: _shiftType,
          nightAllowanceApplied: _nightAllowanceApplied,
          nightIncluded: _nightIncluded,
          breakMinutes: _breakMinutes,
          baseHourlyWage: addBaseHourly,
          baseHourlyWageMode: addBaseHourly != null
              ? WorkDetailData.baseHourlyManual
              : WorkDetailData.baseHourlyAuto,
          payScheduleType: _payScheduleType,
          payScheduleDay: _payScheduleDay,
          payScheduleTime: _payScheduleTime,
          taxDeductionType: _taxDeductionType,
          description: _descriptionController.text.trim().isEmpty
              ? null
              : _descriptionController.text.trim(),
        ),
      );
    }
  }
}
