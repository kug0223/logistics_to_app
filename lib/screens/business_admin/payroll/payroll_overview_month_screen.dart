part of 'payroll_overview_screen.dart';

// 급여 월별 화면(PayrollMonthScreen) — 급여 현황 화면 파일에서 옮김 · 동작 그대로

// ─────────────────────────────────────────────────────────────────────────────
// 월별 근무자 목록 화면
// ─────────────────────────────────────────────────────────────────────────────

// [PAYROLL-ANNUAL-READ.48] 미이체·미확정의 canonical 계산은 `MonthLedgerCounts`(payroll_month_ledger.dart)
//   하나다 — 개요(달마다)와 월 상세(새로고침)가 같이 쓴다. 서버 `srvPayrollContribution` 과 같은 식이다.

enum _SortOrder { amountDesc, amountAsc, nameAsc, workDaysDesc }

class PayrollMonthScreen extends StatefulWidget {
  final PayrollSummaryModel summary;

  /// [R7-P1-5 PAY-1] `미확정`·`미이체` 건수를 확인하지 못한 채 들어왔는가.
  ///   true 면 이 화면은 이체 완료 건수를 **계산해서 주장하지 않는다.**
  final bool countsUnknown;

  /// 원시 외부 읽기 경계(개요에서 그대로 내려받는다).
  final PayrollOverviewReads? reads;

  /// [DU1 SubAdmin §5] 집계 문서(`payroll_summaries/{id}`)가 실제로 있는가.
  ///   false 면 근무자 하위 목록을 읽지 않고 원장 건수로 빈 화면을 말한다.
  final bool summaryDocExists;

  const PayrollMonthScreen({
    super.key,
    required this.summary,
    this.countsUnknown = false,
    this.reads,
    this.summaryDocExists = true,
  });

  @override
  State<PayrollMonthScreen> createState() => _PayrollMonthScreenState();
}

class _PayrollMonthScreenState extends State<PayrollMonthScreen> {
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';
  _SortOrder _sortOrder = _SortOrder.amountDesc;
  List<PayrollWorkerSummary> _workers = [];
  bool _workersLoading = true;

  /// [R7-P1-5 PAY-1] 근무자 목록 **조회가 실패**했는가.
  ///
  ///   예전에는 실패도 빈 목록이 되어, 확정 건수가 있으면 `집계 데이터가 없습니다`
  ///   (+ 복원 버튼)로, 없으면 `확정된 급여가 없습니다`로 보였다. 둘 다 사실이
  ///   아닐 수 있고, 앞의 경우는 조회 실패에 **서버 재집계**를 권한다.
  bool _workersLoadFailed = false;

  /// [DU1 SubAdmin §5] 빈 목록의 이유 — 부모 없음 / 권한 거부 / 권한 확인 불가.
  ///   읽기 실패(`_workersLoadFailed`)와 섞지 않는다.
  bool _parentMissing = false;
  bool _accessDenied = false;
  bool _accessUnknown = false;
  bool _isRepairing = false;

  // 이체 취소 후 notTransferredCount가 변경될 수 있으므로 mutable로 유지
  late PayrollSummaryModel _liveSummary;

  /// [PAYROLL-DETAIL.32] 같은 이름이 둘 이상일 때만 채운다(uid → 'P-301'). 실패하면 비어 있고 이름만 보인다.
  Map<String, String> _personLabels = const {};
  /// [R6 J14] 동명이인 번호를 읽지 못한 칸의 말(번호 없이 이름만 두면 누구인지 가를 수 없다는 사실이 숨는다).
  static const String _kPersonLabelUnknown = '번호 확인 불가';

  /// [R7-P1-5 PAY-1] 건수를 모르는 상태. 집계 문서를 실제로 받으면 해제된다.
  late bool _countsUnknown = widget.countsUnknown;

  late final PayrollOverviewReads _reads =
      widget.reads ?? PayrollOverviewReads.of();

  // 필터·정렬 결과 캐시 — _workers/sort/search 변경 시 null로 무효화
  List<PayrollWorkerSummary>? _cachedFiltered;

  List<PayrollWorkerSummary> get _filteredWorkers {
    if (_cachedFiltered != null) return _cachedFiltered!;
    final workers = List<PayrollWorkerSummary>.of(_workers);
    switch (_sortOrder) {
      case _SortOrder.amountDesc:
        workers.sort((a, b) => b.totalPayout.compareTo(a.totalPayout));
      case _SortOrder.amountAsc:
        workers.sort((a, b) => a.totalPayout.compareTo(b.totalPayout));
      case _SortOrder.nameAsc:
        workers.sort((a, b) => a.name.compareTo(b.name));
      case _SortOrder.workDaysDesc:
        workers.sort((a, b) => b.workDays.compareTo(a.workDays));
    }
    if (_searchQuery.isEmpty) {
      return _cachedFiltered = workers;
    }
    final q = _searchQuery.toLowerCase();
    return _cachedFiltered = workers
        .where((w) => w.name.toLowerCase().contains(q))
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _liveSummary = widget.summary;
    _searchCtrl.addListener(() {
      _searchDebounce?.cancel();
      _searchDebounce = Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        final q = _searchCtrl.text.trim();
        if (q == _searchQuery) return;
        setState(() { _searchQuery = q; _cachedFiltered = null; });
      });
    });
    // 급여 월 상세(월장부) 첫 진입.
    final perf = PerfScreen.begin('PERF_SCREEN', 'payrollMonth');
    final f = _loadWorkers();
    if (perf != null) f.whenComplete(perf.done).ignore();
  }

  /// 지급현황 화면에서 돌아올 때 notTransferredCount 재조회
  ///
  /// [R5-RESIDUAL.1] 직접 Firestore get 에서 서버 경로로 옮겼다.
  ///
  ///   이 조회는 **있을 수도 없을 수도 있는** 문서를 본다. 아직 집계가
  ///   만들어지지 않은 달을 열어 두고 돌아올 수 있기 때문이다. 그런데 없는
  ///   문서에는 businessId 가 없어 Firestore rule 이 권한을 판정할 수 없다.
  ///   예전에는 그래서 "없으면 누구나 통과"로 열어 뒀고, 그 결과 권한 없는
  ///   사람이 존재 여부를 알아낼 수 있었다.
  ///
  ///   서버는 호출자가 준 businessId 를 급여 권한으로 검증한 뒤 답하므로
  ///   그 문제가 없다. 없음·권한 없음·실패를 각각 다르게 다룬다.
  Future<void> _refreshSummary() async {
    try {
      // [R7-P1-5 후속] **건수의 owner 는 원장이다.**
      //
      //   예전에는 집계 문서만 다시 읽어 `notTransferredCount` 까지 그 값으로
      //   덮었다. 트리거는 비동기라, 지급 현황에서 **이체를 취소하고 돌아오면**
      //   아직 반영되지 않은 낡은 값이 그 자리에 앉았고 P1-5 이후로는 그것이
      //   `확인 못함` 도 아닌 **확정된 사실**로 보였다(모름 해제).
      //   그래서 이 갱신도 개요 로더와 **같은 원장·같은 계산**을 쓴다.
      //   금액·인원은 집계 문서가 owner 로 남는다(트랜잭션 delta + 복구 CF).
      final ym = _liveSummary.yearMonth;
      final ledgerFuture = _reads.adminAttendances(
        businessId: _liveSummary.businessId,
        yearMonthGte: ym,
        yearMonthLte: ym,
      );
      // [ROOT-FUTURE] 나중에 await 하는(또는 앞에서 return 하면 아예 await 하지 않는) future — 먼저 실패해도 '처리되지 않은 오류'(Crashlytics fatal)로 새지 않게. await 하는 곳은 그대로 같은 오류를 받는다.
      ledgerFuture.ignore();
      final items = await _reads.payrollSummaries(
        businessId: _liveSummary.businessId,
        year: _liveSummary.year,
      );
      if (!mounted) return;
      final hit = items.firstWhere(
        (m) => m['id']?.toString() == _liveSummary.id,
        orElse: () => const <String, dynamic>{},
      );

      // 원장 — 실패·상한은 '모름'이고, 그때는 들고 있던 값을 건드리지 않는다.
      ({List<Map<String, dynamic>> items, bool limitReached})? ledgerResult;
      try {
        ledgerResult = await ledgerFuture;
      } catch (e) {
        debugPrint('⚠️ 미이체 원장 재조회 실패: $e');
      }
      if (!mounted) return;
      MonthLedgerCounts? counts = ledgerResult == null || ledgerResult.limitReached
          ? null
          : MonthLedgerCounts.fromItems(ledgerResult.items, _liveSummary.month);
      // [PAYROLL-ANNUAL-READ.48] 한 달이 원장 상한을 넘었으면 서버 월 집계로 센다(있을 때만).
      if (ledgerResult != null && ledgerResult.limitReached && _reads.monthLedgerCounts != null) {
        try {
          counts = MonthLedgerCounts.tryFromServer(await _reads.monthLedgerCounts!(
              businessId: _liveSummary.businessId, yearMonth: ym));
        } catch (e) {
          debugPrint('⚠️ 월 집계 재조회 실패: $e');
        }
        if (!mounted) return;
      }
      final ledger = counts;
      // 끝까지 세지 못했으면 들고 있던 숫자를 **사실로 다시 확인하지 않는다**.
      if (ledger == null && (ledgerResult == null || ledgerResult.limitReached)) {
        setState(() => _countsUnknown = true);
      }

      // 없는 것은 정상이다 — 아직 집계가 만들어지지 않은 달이다.
      //   화면이 들고 있는 금액·인원을 빈 값으로 덮지 않는다.
      final fresh = hit.isEmpty
          ? null
          : PayrollSummaryModel.tryFromMap(
              Map<String, dynamic>.from(hit)..remove('id'), _liveSummary.id);

      if (fresh == null && ledger == null) return;
      setState(() {
        final base = fresh ?? _liveSummary;
        _liveSummary = PayrollSummaryModel(
          id: base.id,
          businessId: base.businessId,
          yearMonth: base.yearMonth,
          year: base.year,
          month: base.month,
          totalPayout: base.totalPayout,
          // 파생(`확정 - 미이체`)이 한 owner 안에서 끝나게 둘 다 원장에서.
          confirmedCount: ledger == null
              ? base.confirmedCount
              : ledger.notTransferred + ledger.transferred,
          workerCount: base.workerCount,
          pendingCount:
              ledger == null ? base.pendingCount : ledger.pending,
          notTransferredCount: ledger == null
              ? base.notTransferredCount
              : ledger.notTransferred,
          workers: base.workers,
          updatedAt: base.updatedAt,
          // [LABOR1] 세전은 금액(totalPayout)과 같은 출처 — 서버 요약 그대로(옛 문서면 null = '세전 확인 필요').
          totalGross: base.totalGross,
          grossMissingCount: base.grossMissingCount,
        );
        // 원장을 실제로 받았을 때만 모름이 풀린다.
        if (ledger != null) _countsUnknown = false;
      });
    } on FirebaseFunctionsException catch (e) {
      // 권한 없음과 통신 실패를 "집계 없음"으로 바꾸지 않는다.
      debugPrint('❌ 급여 요약 새로고침 실패(${e.code}): ${e.message}');
      if (!mounted) return;
      ToastHelper.showError(e.code == ApiCode.permissionDenied
          ? '급여 정보를 볼 권한이 없습니다'
          : '새로고침에 실패했습니다');
    } catch (e) {
      debugPrint('❌ 급여 요약 새로고침 실패: $e');
      if (mounted) ToastHelper.showError('새로고침에 실패했습니다');
    }
  }

  Future<void> _loadWorkers() async {
    // [DU1 SubAdmin §5] 집계 문서가 없는 달 — 읽으면 권한이 있어도 거부된다. 읽지 않는다.
    if (!widget.summaryDocExists) {
      setState(() {
        _workers = [];
        _workersLoading = false;
        _workersLoadFailed = false;
        _parentMissing = true;
        _accessDenied = false;
        _accessUnknown = false;
        _cachedFiltered = null;
      });
      return;
    }
    try {
      final rows = await _reads.workerSummaries(widget.summary.id);
      final loaded = rows
          .map((r) => PayrollWorkerSummary.tryFromMap(r.id, r.data))
          .whereType<PayrollWorkerSummary>()
          .toList();
      if (!mounted) return;
      setState(() {
        _workers = loaded;
        _workersLoading = false;
        _workersLoadFailed = false;
        _parentMissing = false;
        _accessDenied = false;
        _accessUnknown = false;
        _cachedFiltered = null;
      });
      unawaited(_loadPersonLabelsForDuplicates(loaded));
    } on FirebaseException catch (e) {
      debugPrint('⚠️ workers 서브컬렉션 로드 실패(${e.code}): ${e.message}');
      if (e.code == ApiCode.permissionDenied) {
        // rule 거부는 '권한 없음'과 '그 사이 부모 삭제'를 가르지 못한다 → 급여 권한 CF 로 다시 본다.
        await _resolveWorkersDenied();
        return;
      }
      _markWorkersReadFailed();
    } catch (e) {
      // timeout 등 — 읽기 실패다(없음·권한 없음으로 바꾸지 않는다).
      debugPrint('⚠️ workers 서브컬렉션 로드 실패: $e');
      _markWorkersReadFailed();
    }
  }

  void _markWorkersReadFailed() {
    if (!mounted) return;
    setState(() {
      _workersLoading = false;
      _workersLoadFailed = true;
      _parentMissing = false;
      _accessDenied = false;
      _accessUnknown = false;
    });
  }

  /// [DU1 SubAdmin §5] 하위 목록 거부 뒤 서버(급여 권한 검증)로 사실을 가른다.
  ///   CF 거부 → 권한 없음 · CF 에 그 달 없음 → 부모 없음 · CF 에 있음 → 판정 불일치(권한 확인 불가).
  Future<void> _resolveWorkersDenied() async {
    bool denied = false, missing = false, unknown = false, failed = false;
    try {
      final items = await _reads.payrollSummaries(
        businessId: widget.summary.businessId,
        year: widget.summary.year,
      );
      final has = items.any((m) => m['id']?.toString() == widget.summary.id);
      missing = !has;
      unknown = has;
    } on FirebaseException catch (e) {
      if (e.code == ApiCode.permissionDenied) {
        denied = true;
      } else {
        failed = true;
      }
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _workers = [];
      _cachedFiltered = null;
      _workersLoading = false;
      _workersLoadFailed = failed;
      _parentMissing = missing;
      _accessDenied = denied;
      _accessUnknown = unknown;
    });
  }

  /// [DU1 SubAdmin §5] 부모 없는 달의 빈 화면 문장 — 원장 건수를 owner 로 쓴다.
  ///   확정분이 있으면 기존 '집계 데이터 없음 + 복원' 분기로 보낸다(여기서 null).
  ({IconData icon, String title, String? subtitle})? _parentMissingCopy() {
    if (!_parentMissing || _searchQuery.isNotEmpty) return null;
    // 모름이 먼저다 — 원장 재조회가 실패/상한이면 들고 있는 확정 건수는
    //   이전 값이라 현재 사실이 아니다. 그 숫자로 '집계 누락·복원'을 권하지 않는다.
    if (_countsUnknown) {
      return (icon: Icons.help_outline, title: '이 달 급여 건수를 확인하지 못했어요', subtitle: null);
    }
    if (_liveSummary.confirmedCount > 0) return null; // 원장이 센 확정분 — 기존 집계 누락·복원 분기
    final pending = _liveSummary.pendingCount;
    if (pending > 0) {
      return (
        icon: Icons.hourglass_empty_rounded,
        title: '마감 전 급여 ${FormatHelper.formatNumber(pending)}건이 있어요',
        subtitle: '마감하면 이 목록에 나와요',
      );
    }
    return null; // 원장을 끝까지 셌고 0 — 기존 '마감된 급여가 없습니다'(WORD2)
  }

  /// [PAYROLL-DETAIL.32] 동명이인 구분 — 같은 이름을 가진 사람들의 인력번호만 읽는다.
  ///   실패하면 그 사람들 번호 칸만 '번호 확인 불가'(목록·금액은 그대로 · R6 J14).
  Future<void> _loadPersonLabelsForDuplicates(List<PayrollWorkerSummary> workers) async {
    final read = _reads.personLabels;
    if (read == null) return;
    final byName = <String, List<String>>{};
    for (final w in workers) {
      byName.putIfAbsent(w.name, () => []).add(w.workerId);
    }
    final uids = [
      for (final e in byName.entries)
        if (e.key.isNotEmpty && e.value.length > 1) ...e.value,
    ];
    if (uids.isEmpty) return;
    try {
      final labels = await read(businessId: widget.summary.businessId, uids: uids);
      if (!mounted) return;
      setState(() => _personLabels = labels);
    } catch (e) { // err-ok: J14 선택 필드(동명이인 번호)만 '번호 확인 불가' — 목록·금액은 그대로 · 새로고침이 다시 읽는다
      debugPrint('⚠️ 동명이인 인력번호 조회 실패(번호 확인 불가): $e');
      if (!mounted) return;
      setState(() => _personLabels = {for (final u in uids) u: _kPersonLabelUnknown});
    }
  }

  // payroll_summaries 문서 누락 시 서버에서 재집계 후 overview 리로드 신호 반환
  Future<void> _repairSummary() async {
    setState(() => _isRepairing = true);
    try {
      await _reads.repairSummary(
        businessId: widget.summary.businessId,
        yearMonth: widget.summary.yearMonth,
      );
      if (!mounted) return;
      ToastHelper.showSuccess('집계가 복원되었습니다.');
      Navigator.pop(context, true); // overview에서 true 수신 시 리로드
    } catch (e) {
      if (!mounted) return;
      ToastHelper.showError('복원 실패: $e');
    } finally {
      if (mounted) setState(() => _isRepairing = false);
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filtered = _filteredWorkers;
    final parentMissingCopy = _parentMissingCopy();

    // GradientScaffold → AppPageScaffold — 관리자 Shell 정규화
    // home / notification — refresh 없음 (현 상태 유지)
    return AppPageScaffold(
      title: '${widget.summary.year}년 ${widget.summary.month}월 급여현황',
      actions: [
        IconButton(
          icon: const Icon(Icons.home_outlined),
          onPressed: () => NavigationHelper.goHome(context),
          color: AppColors.textSecondary,
        ),
        NotificationBadge(
          child: IconButton(
            icon: const Icon(Icons.notifications_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NotificationScreen()),
            ),
            color: AppColors.textSecondary,
          ),
        ),
      ],
      body: Column(
        children: [
          _buildSummaryHeader(context, theme),
          // 검색 바 + 정렬 버튼
          Row(
            children: [
              Expanded(
                child: AppSearchBar(
                  controller: _searchCtrl,
                  hintText: '근무자 이름으로 검색',
                  padding: EdgeInsets.fromLTRB(
                    ResponsiveHelper.spacing(context, 16),
                    ResponsiveHelper.spacing(context, 8),
                    0,
                    ResponsiveHelper.spacing(context, 8),
                  ),
                ),
              ),
              IconButton(
                onPressed: _showSortSheet,
                icon: Icon(
                  Icons.sort,
                  color: _sortOrder == _SortOrder.amountDesc
                      ? AppColors.grey400
                      : theme.primaryColor,
                ),
              ),
            ],
          ),
          Expanded(
            child: _workersLoading
                ? const PayrollWorkerListSkeleton()
                : filtered.isEmpty
                    // [R7-P1-5 PAY-1] 조회 실패를 먼저 가른다. 실패에 서버 재집계
                    //   (복원)를 권하면 원인을 틀리게 말하는 것이다.
                    // [DU1 SubAdmin §5] 읽기 실패·권한 확인 불가는 다시 시도, 권한 거부는 안내만,
                    //   부모 없는 달은 원장 건수로 말한다(확정분이 있으면 아래 복원 분기).
                    ? (_workersLoadFailed || _accessUnknown)
                        ? Column(
                            children: [
                              Expanded(
                                child: AppEmptyState(
                                  icon: _accessUnknown
                                      ? Icons.help_outline
                                      : Icons.cloud_off_outlined,
                                  title: _accessUnknown
                                      ? '권한을 확인하지 못했어요'
                                      : '근무자 목록을 불러오지 못했습니다',
                                ),
                              ),
                              SafeArea(
                                top: false,
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    ResponsiveHelper.spacing(context, 24),
                                    0,
                                    ResponsiveHelper.spacing(context, 24),
                                    ResponsiveHelper.spacing(context, 24),
                                  ),
                                  child: SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      onPressed: () {
                                        setState(() {
                                          _workersLoading = true;
                                          _workersLoadFailed = false;
                                          _accessUnknown = false;
                                        });
                                        unawaited(_loadWorkers());
                                      },
                                      icon: const Icon(Icons.refresh),
                                      label: const Text('다시 시도'),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          )
                    : _accessDenied
                        ? const AppEmptyState(
                            icon: Icons.lock_outline,
                            title: '급여 정보를 볼 권한이 없습니다',
                          )
                    : parentMissingCopy != null
                        ? AppEmptyState(
                            icon: parentMissingCopy.icon,
                            title: parentMissingCopy.title,
                            subtitle: parentMissingCopy.subtitle,
                          )
                    // 확정 건수 owner 는 원장 갱신을 받는 _liveSummary 다.
                    : (_searchQuery.isEmpty && _liveSummary.confirmedCount > 0
                        // payroll_summaries 문서 누락 — 집계 복원 버튼 노출
                        ? Column(
                            children: [
                              // Expanded로 감싸야 AppEmptyState 내 LayoutBuilder.maxHeight가 유한값
                              Expanded(
                                child: AppEmptyState(
                                  icon: Icons.warning_amber_outlined,
                                  title: '집계 데이터가 없습니다',
                                ),
                              ),
                              SafeArea(
                                top: false,
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    ResponsiveHelper.spacing(context, 24),
                                    0,
                                    ResponsiveHelper.spacing(context, 24),
                                    ResponsiveHelper.spacing(context, 24),
                                  ),
                                  child: SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      onPressed: _isRepairing ? null : _repairSummary,
                                      icon: _isRepairing
                                          ? const SizedBox(
                                              width: 14, height: 14,
                                              child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.textOnDark))
                                          : const Icon(Icons.refresh),
                                      label: Text(_isRepairing ? '복원 중…' : '집계 데이터 복원'),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          )
                        : AppEmptyState(
                            icon: _searchQuery.isNotEmpty
                                ? Icons.search_off
                                : Icons.inbox_outlined,
                            title: _searchQuery.isNotEmpty
                                ? '"$_searchQuery" 검색 결과 없음'
                                : '마감된 급여가 없습니다',
                          ))
                    : ListView.separated(
                        padding: EdgeInsets.all(
                            ResponsiveHelper.spacing(context, 16)),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) =>
                            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                        itemBuilder: (context, i) =>
                            _buildWorkerTile(context, theme, filtered[i]),
                      ),
          ),
        ],
      ),
    );
  }

  void _showSortSheet() {
    final options = [
      (_SortOrder.amountDesc,   '지급액 높은순',   Icons.arrow_downward),
      (_SortOrder.amountAsc,    '지급액 낮은순',   Icons.arrow_upward),
      (_SortOrder.nameAsc,      '이름순',          Icons.sort_by_alpha),
      (_SortOrder.workDaysDesc, '근무 건수 많은순',  Icons.calendar_today),
    ];
    DialogHelper.showSheet(
      context,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(context);
        return Container(
          decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 핸들
              Container(
                margin: const EdgeInsets.only(top: 12),
                width: 40, height: 4,
                decoration: BoxDecoration(
                  color: AppColors.grey300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // 타이틀 + 닫기 버튼
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 8, 10),
                child: Row(children: [
                  Expanded(
                    child: Text('정렬',
                        style: ResponsiveHelper.subtitleStyle(context)
                            .copyWith(fontWeight: FontWeight.bold)),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close, color: AppColors.grey600),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ]),
              ),
              const Divider(height: 1, color: AppColors.grey100),
              // 옵션 목록
              ...options.map((e) {
                final (order, label, icon) = e;
                final isSelected = _sortOrder == order;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () {
                          setState(() { _sortOrder = order; _cachedFiltered = null; });
                          Navigator.pop(ctx);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 14),
                          child: Row(children: [
                            Icon(icon,
                                size: 18,
                                color: isSelected
                                    ? theme.primaryColor
                                    : AppColors.grey500),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(label,
                                  style: ResponsiveHelper.bodyStyle(context,
                                      color: isSelected
                                          ? theme.primaryColor
                                          : AppColors.grey800,
                                      fontWeight: isSelected
                                          ? FontWeight.w700
                                          : FontWeight.normal)),
                            ),
                            if (isSelected)
                              Icon(Icons.check_rounded,
                                  size: 18, color: theme.primaryColor),
                          ]),
                        ),
                      ),
                    ),
                    const Divider(height: 1, color: AppColors.grey100),
                  ],
                );
              }),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSummaryHeader(BuildContext context, ThemeData theme) {
    // CF 트리거(비동기) 갱신 지연으로 confirmedCount < notTransferredCount 가능 → clamp
    final transferredCount = (_liveSummary.confirmedCount - _liveSummary.notTransferredCount).clamp(0, 999999);
    final pendingCount     = _liveSummary.notTransferredCount;
    // [R7-P1-5 PAY-1] 건수를 모를 때는 `이체 완료 N건`을 빼서 만들지 않는다 —
    //   미이체가 0 으로 들어오므로 그 뺄셈은 **전부 이체됐다**고 말해 버린다.
    //   새로고침(`_refreshSummary`)이 집계 문서를 실제로 받아오면 해제된다.
    final countsUnknown    = _countsUnknown;
    final hasPending       = !countsUnknown && pendingCount > 0;

    final payButton = OutlinedButton.icon(
      onPressed: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(
            // [.81 MONTH-PENDING-SCOPE] 이 달의 `미이체 N건`을 그대로 연다 — 오늘 날짜 보기로 열면
            //   지난 지급 예정일 건이 빠져 `미이체 2` 아래 `0명`이 됐다(DEV 재현).
            builder: (_) => PayrollPaymentDashboardScreen(
              businessId: widget.summary.businessId,
              year: widget.summary.year,
              month: widget.summary.month,
              pendingWholeMonth: true,
            ),
          ),
        );
        if (mounted) await _refreshSummary();
      },
      icon: Icon(Icons.receipt_long_outlined,
          size: ResponsiveHelper.iconSize(context, 13),
          color: theme.primaryColor),
      label: Text('지급 현황',
          style: ResponsiveHelper.tinyStyle(context,
              color: theme.primaryColor,
              fontWeight: FontWeight.w600)),
      style: OutlinedButton.styleFrom(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 10),
          vertical: ResponsiveHelper.spacing(context, 5),
        ),
        side: BorderSide(color: theme.primaryColor.withValues(alpha: 0.4)),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20)),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );

    return Container(
      color: theme.primaryColor.withValues(alpha: 0.06),
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 14),
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 1행: 총 지급액 히어로 + 지급 현황 버튼
          // 왼쪽 묶음에 flex 가 없어서 실제 금액(7자리)과 버튼이
          //   함께 서면 가로로 넘쳤다(390dp 에서 18px). 금액은 줄이지 않고
          //   남는 공간을 차지하게 하되, 모자라면 **라벨부터** 줄인다.
          // [AMOUNT-LAYOUT.34] 채택 — 라벨·버튼 줄과 금액 줄을 나눈다(기기 비교: 392·2.0 에서 '1,322,099,' / '341원' 대신 한 줄). 금액은 전체 폭을 받고, 한 줄에
          //   안 들어가면 기본 크기만 19→16 범위에서 낮춘 뒤(사용자 배율 유지), 그래도 길면 쉼표 뒤 줄바꿈.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(Icons.payments_outlined, size: 16, color: AppColors.successDark),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              Expanded(
                // [LABOR1] 세전·실수령 둘 다 보이므로 '급여 합계'(지급액 = 실수령만 가리키는 말이었다).
                child: Text(TextLayout.keepWords('급여 합계'),
                    semanticsLabel: '급여 합계',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700)),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              payButton,
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          // [LABOR1 · 대표 12-08] 세전·실수령 두 줄(공용 GrossNetTotal) — 옛 요약(세전 필드 없음)은 '확인 필요'.
          GrossNetTotal(
            sum: _liveSummary.pay,
            format: FormatHelper.formatWage,
            labelStyle: ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
            amountStyle: ResponsiveHelper.titleStyle(context, color: AppColors.textPrimary),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          const Divider(height: 1, color: AppColors.grey200),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          // ── 2행: 이체완료 | 미이체 상태
          // 세 묶음(이체완료 · 미이체 · 인원/건수)이 flex 없이
          //   한 Row 에 있고 사이에 Spacer 가 있었다. 값이 길어지면(확인 못함,
          //   네 자리 건수) 가로로 넘쳐 오른쪽 칩이 잘렸다 — 프로젝트 규칙대로
          //   Wrap 으로 줄바꿈을 허용한다. 짝인 이체완료·미이체는 붙여 둔다.
          Wrap(
            spacing: ResponsiveHelper.spacing(context, 12),
            runSpacing: ResponsiveHelper.spacing(context, 6),
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 8, height: 8,
                decoration: BoxDecoration(
                  color: countsUnknown ? AppColors.grey300 : AppColors.success,
                  shape: BoxShape.circle),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 5)),
              Text('이체 완료',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.grey500)),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              Text(countsUnknown ? '확인 못함' : '${FormatHelper.formatNumber(transferredCount)}건',
                  style: ResponsiveHelper.smallStyle(context,
                      color: countsUnknown
                          ? AppColors.grey500
                          : AppColors.successDark,
                      fontWeight: FontWeight.w700)),
            ]),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 8, height: 8,
                decoration: BoxDecoration(
                  color: hasPending ? AppColors.warning : AppColors.grey300,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 5)),
              Text('미이체',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.grey500)),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              Text(countsUnknown ? '확인 못함' : '${FormatHelper.formatNumber(pendingCount)}건',
                  style: ResponsiveHelper.smallStyle(context,
                      color: countsUnknown
                          ? AppColors.grey500
                          : (hasPending ? AppColors.warningDark : AppColors.grey400),
                      fontWeight: FontWeight.w700)),
            ]),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.people_outline, size: 12, color: AppColors.grey400),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              Text('${FormatHelper.formatNumber(widget.summary.workerCount)}명',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.grey500,
                      fontWeight: FontWeight.w600)),
              SizedBox(width: ResponsiveHelper.spacing(context, 10)),
              Icon(Icons.receipt_outlined, size: 12, color: AppColors.grey400),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              Text('${FormatHelper.formatNumber(_liveSummary.confirmedCount)}건',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.grey500,
                      fontWeight: FontWeight.w600)),
            ]),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWorkerTile(
    BuildContext context,
    ThemeData theme,
    PayrollWorkerSummary worker,
  ) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PayrollWorkerDetailScreen(
            businessId: widget.summary.businessId,
            workerId: worker.workerId,
            workerName: worker.name,
            year: widget.summary.year,
            month: widget.summary.month,
          ),
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(10),
          boxShadow: [
            BoxShadow(
              color: AppColors.shadow04,
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        clipBehavior: Clip.hardEdge,
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                4 + ResponsiveHelper.spacing(context, 14),
                ResponsiveHelper.spacing(context, 13),
                ResponsiveHelper.spacing(context, 14),
                ResponsiveHelper.spacing(context, 13),
              ),
              // [UI-INTEGRATION.33] 이름·건수 | 금액 한 줄이 들어가면 예전 배치 그대로(금액은 자기 폭),
              //   안 들어가면(큰 글자·억 단위) 금액을 이름 아래로 내린다 — 금액 칸이 이름 칸을 반으로
              //   자르지도('합성 / 대량0334'), 금액이 말줄임되지도 않는다. 판단은 행에서 한 번.
              child: Builder(builder: (context) {
                final amountStyle = ResponsiveHelper.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.bold,
                  color: AppColors.successDark,
                );
                // [AMOUNT-LAYOUT.34] 목록 행은 .33 배치 유지(기기 비교: 1.0 에서 금액을 늘 아래로 내리면 행이 길어져 훑기 어렵다).
                //   한 줄에 들어가면 오른쪽, 아니면 이름 아래 — 공통 AmountText.list(기본 15→13 범위).
                // [LABOR1 · 대표 12-08] 사람 행도 세전·실수령 두 줄(공용 GrossNetTotal) — 옛 행(세전 없음)은 '확인 필요'.
                Widget amountText({required bool end}) => GrossNetTotal(
                      sum: worker.pay,
                      format: FormatHelper.formatWage,
                      alignEnd: end,
                      labelStyle: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500),
                      amountStyle: amountStyle,
                    );
                final chevron = Icon(Icons.chevron_right,
                    size: ResponsiveHelper.iconSize(context, 16),
                    color: AppColors.grey300);
                final oneLine = TextLayout.fits(context, MediaQuery.sizeOf(context).width - 72, 280);
                return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // [PAYROLL-DETAIL.32] 같은 이름이면 인력번호를 붙인다 — 누구의 상세로 가는지 가른다.
                            //   이름은 말줄임하지 않고 낱말 단위로 줄을 바꾼다.
                            Builder(builder: (context) {
                              final name = worker.name.isNotEmpty ? worker.name : '(이름 없음)';
                              final label = _personLabels[worker.workerId];
                              final shown = label == null ? name : '$name · $label';
                              return Text(
                                TextLayout.phrases(shown),
                                semanticsLabel: shown,
                                style: ResponsiveHelper.bodyStyle(context)
                                    .copyWith(fontWeight: FontWeight.w600),
                              );
                            }),
                            SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                            Text(
                              // [R7-P1-5 PAY-1] projection 의 workDays 는 확정·이체된
                              //   attendance 1건당 +1 이다(서버 srvPayrollContribution).
                              //   같은 날 두 근무를 확정받으면 2 가 되므로 날짜 수가 아니다.
                              '마감 근무 ${FormatHelper.formatNumber(worker.workDays)}건',
                              style: ResponsiveHelper.tinyStyle(context,
                                  color: AppColors.grey500),
                            ),
                            if (!oneLine) ...[
                              SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                              amountText(end: false),
                            ],
                          ],
                        ),
                      ),
                      if (oneLine)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            amountText(end: true),
                            SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                            chevron,
                          ],
                        )
                      else
                        chevron,
                    ],
                  );
              }),
            ),
            Positioned(
              top: 0, left: 0, bottom: 0,
              child: Container(
                width: 4,
                color: theme.primaryColor.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      ),
    );
  }

}
