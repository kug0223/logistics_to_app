// lib/screens/user/user_contracts_screen.dart
//
// 사용자 계약서 관리 화면
// - 상태별 pill 필터 (전체 / 서명 필요 / 완료 / 무효)
// - 서명 필요 계약서에만 Primary CTA 표시
// - ContractSignScreen 진입
//
// ── 절대 변경 금지 ────────────────────────────────────────────────
// ContractStatus enum · Firestore status 문자열 · status 전환 조건
// callableFinalize* · callableVoidContract · 자동연장/퇴사/비활성화 처리
// completed 법적 보존 규칙 · ContractSignScreen 흐름 · PDF 로직
// pagination · tab cache · stale response 방지 · _openContract 갱신 로직
// ─────────────────────────────────────────────────────────────────

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/core/application_model.dart' show AppStatus, ApplicationModel;
import '../../models/core/employment_contract_model.dart';
import '../../providers/user_provider.dart';
import '../../services/contract_service.dart';
import '../../services/firestore_service.dart';
import '../../theme/app_colors.dart';
import '../../presentation/presentation.dart' show Money, StatusPresentations, StatusAudience;
import '../../utils/toast_helper.dart';
import '../../screens/contract/contract_sign_screen.dart';
import '../../widgets/common/loading_widget.dart';
import '../../widgets/common/app_empty_state.dart';
import 'package:ALfit/time/kst.dart';
import 'contract_work_cancel_summary.dart';

class UserContractsScreen extends StatefulWidget {
  const UserContractsScreen({super.key, this.applicationOnce});

  /// [12-07 P6] 연결 지원서 한 건 읽기(시험 대역). null = [FirestoreService.getApplicationOnce](본인 문서 get · rules 허용).
  final Future<ApplicationModel?> Function(String applicationId)? applicationOnce;

  @override
  State<UserContractsScreen> createState() => _UserContractsScreenState();
}

class _UserContractsScreenState extends State<UserContractsScreen> {
  final _contractService = ContractService();
  final _scrollCtrl = ScrollController();

  // null = 전체. pendingEmployer 탭 없음:
  // 계약서는 사업주 서명(callableFinalizeEmployerSignature) 시 pendingWorker로 최초 저장.
  // pendingEmployer는 장기 자동연장 케이스에만 발생 — "전체" 탭에서 표시.
  static const _tabs = <ContractStatus?>[
    null,
    ContractStatus.pendingWorker, // 내 서명 필요
    ContractStatus.completed,
    ContractStatus.voided,
  ];
  static const _tabLabels = ['전체', '서명 필요', '서명 완료', '무효'];

  int _selectedTab = 0;
  ContractStatus? get _currentFilter => _tabs[_selectedTab];

  List<EmploymentContractModel> _items = [];
  bool _isLoading = true;

  /// 조회 실패 사유 — "계약 없음"과 다른 축이다.
  String? _loadError;
  bool _fetchInProgress = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  bool _isContractOpening = false;
  String? _lastDocId;

  // 탭별 캐시 — 동일 탭 재방문 시 CF 재호출 없이 즉시 표시
  final Map<
      int,
      ({
        List<EmploymentContractModel> items,
        String? lastDocId,
        bool hasMore
      })> _tabCache = {};

  // [12-07 P6] 서명 완료 계약의 연결 지원서 조회 결과(id → 결과). 화면 안에서만 · 당겨서 새로고침이면 비운다.
  //   못 읽은 것은 failed 로 남겨 표시를 생략한다(정상/취소로 합성 0).
  late final Future<ApplicationModel?> Function(String) _applicationOnce =
      widget.applicationOnce ?? FirestoreService().getApplicationOnce;
  final Map<String, LinkedApplicationRead> _linkedApps = {};
  final Set<String> _linkedInFlight = {};
  int _linkedGen = 0;

  // [12-07 P6-1] 조회 세대를 계정에 묶는다 — 계정이 바뀌면 탭 캐시·연결 지원서 결과·진행 중 표시를 버리고 세대를 넘긴다.
  //   그 뒤 도착한 옛 계정 응답(계약 목록 · 더 보기 · 연결 지원서)은 화면에 반영하지 않는다.
  String? _boundUid;

  void _bindUid(String uid) {
    if (_boundUid != null && _boundUid != uid) {
      _tabCache.clear();
      _linkedApps.clear();
      _linkedInFlight.clear();
      _linkedGen++;
    }
    _boundUid = uid;
  }

  /// 보이는 서명 완료 계약 중 아직 읽지 않은 연결 지원서만 읽는다(계약 목록이 바뀔 때 1회 · polling 없음).
  Future<void> _resolveLinkedApps(List<EmploymentContractModel> items) async {
    final uid = _uid;
    if (uid == null) return;
    _bindUid(uid);
    final gen = _linkedGen;
    final need = <String>{
      for (final c in items)
        if (c.status == ContractStatus.completed)
          for (final id in contractLinkedApplicationIds(c))
            if (!_linkedApps.containsKey(id) && !_linkedInFlight.contains(id)) id,
    };
    if (need.isEmpty) return;
    _linkedInFlight.addAll(need);
    final results = await Future.wait(need.map((id) async {
      try {
        return MapEntry<String, LinkedApplicationRead>(id, (app: await _applicationOnce(id), failed: false));
      } catch (e) {
        debugPrint('⚠️ 계약 연결 지원서 조회 실패: $e');
        return MapEntry<String, LinkedApplicationRead>(id, (app: null, failed: true));
      }
    }));
    if (!mounted || gen != _linkedGen || _uid != uid) return;
    _linkedInFlight.removeAll(need);
    setState(() => _linkedApps.addEntries(results));
  }

  ContractWorkCancelSummary _workCancelOf(EmploymentContractModel c) {
    final uid = _uid;
    if (uid == null) return ContractWorkCancelSummary.unknown;
    return summarizeContractWorkCancel(c, _linkedApps, workerUid: uid);
  }

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _load();
    });
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 200 &&
        _hasMore &&
        !_isLoadingMore) {
      _loadMore();
    }
  }

  String? get _uid =>
      Provider.of<UserProvider>(context, listen: false).currentUser?.uid;

  Future<void> _load({bool useCache = true}) async {
    if (!mounted || _fetchInProgress) return;
    final uid = _uid;
    if (uid == null) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    _bindUid(uid); // [12-07 P6-1] 다른 계정의 탭 캐시를 이 계정 결과로 보이지 않는다
    final tabIdx = _selectedTab;

    // 캐시 히트: 스피너 없이 즉시 표시
    if (useCache) {
      final cached = _tabCache[tabIdx];
      if (cached != null) {
        setState(() {
          _items = List.from(cached.items);
          _lastDocId = cached.lastDocId;
          _hasMore = cached.hasMore;
          _isLoading = false;
        });
        unawaited(_resolveLinkedApps(_items));
        return;
      }
    }

    _fetchInProgress = true;
    setState(() {
      // 재시도 시작 — 이전 실패 표시를 지운다.
      _loadError = null;
      _isLoading = true;
      _items = [];
      _lastDocId = null;
      _hasMore = false;
    });
    try {
      final requestFilter = _currentFilter; // 호출 시점 필터 스냅샷
      final result = await _contractService.getByWorkerPaged(
        uid,
        statusFilter: requestFilter,
      );
      if (!mounted) return;
      // [12-07 P6-1] 조회 중 계정이 바뀌었다 — 옛 계정 결과는 캐시·화면 어디에도 두지 않는다(아래에서 새 계정으로 다시 읽는다).
      if (_uid != uid) return;
      // CF 호출 중 탭이 바뀐 경우: 결과는 요청 탭 캐시에만 저장
      _tabCache[tabIdx] = (
        items: List.from(result.items),
        lastDocId: result.lastDocId,
        hasMore: result.hasMore,
      );
      if (_selectedTab == tabIdx) {
        setState(() {
          _items = result.items;
          _lastDocId = result.lastDocId;
          _hasMore = result.hasMore;
        });
        unawaited(_resolveLinkedApps(result.items));
      }
    } catch (e) {
      debugPrint('❌ 계약 목록 로드 실패: $e');
      if (mounted && _uid == uid) { // [12-07 P6-1] 옛 계정 조회의 실패는 새 계정 화면에 실패로 남기지 않는다
        // 실패를 화면 상태로 남긴다 — "계약 없음"과 갈린다.
        setState(() => _loadError = '계약서 목록을 불러오지 못했습니다.');
        ToastHelper.showError('계약서 목록을 불러오지 못했습니다');
      }
    } finally {
      _fetchInProgress = false;
      if (mounted) setState(() => _isLoading = false);
      // [12-07 P6-1] 조회 중 계정이 바뀌었다(위 폐기 return 포함) — 이 호출이 끝난 뒤 새 계정으로 한 번 다시 읽는다.
      //   로그아웃이면 _uid null → 읽기 0. 다시 읽는 회차가 같은 꼴이면 그 회차의 uid 로 판정한다(연쇄는 계정 변경 횟수 이하).
      if (mounted && _uid != null && _uid != uid) scheduleMicrotask(() { if (mounted) _load(); });
    }
    // 탭이 바뀐 경우 현재 탭 데이터 재로드 (_fetchInProgress 해제 후 재진입)
    if (mounted && _selectedTab != tabIdx) _load();
  }

  // pull-to-refresh: 현재 탭 캐시만 무효화
  Future<void> _refresh() {
    _tabCache.remove(_selectedTab);
    // [12-07 P6] 연결 근무 상태도 새로 읽는다(늦게 온 옛 결과는 세대로 버린다).
    _linkedApps.clear();
    _linkedInFlight.clear();
    _linkedGen++;
    return _load(useCache: false);
  }

  Future<void> _loadMore() async {
    final uid = _uid;
    if (_isLoadingMore || !_hasMore || _lastDocId == null || uid == null) {
      return;
    }
    if (!mounted) return;
    // await 전에 탭 인덱스를 캡처 — _load와 동일한 race condition 방지 패턴
    final tabIdx = _selectedTab;
    setState(() => _isLoadingMore = true);
    try {
      final result = await _contractService.getByWorkerPaged(
        uid,
        statusFilter: _currentFilter,
        startAfter: _lastDocId,
      );
      if (!mounted) return;
      // CF 응답 중 탭이 전환된 경우 stale 결과 폐기
      // 현재 탭 데이터에 이전 탭 결과가 append되는 오염 방지
      // [12-07 P6-1] 계정이 바뀐 경우도 폐기 — 새 계정 목록에 옛 계정 다음 페이지를 붙이지 않는다.
      if (_selectedTab != tabIdx || _uid != uid) return;
      setState(() {
        _items.addAll(result.items);
        _lastDocId = result.lastDocId;
        _hasMore = result.hasMore;
      });
      unawaited(_resolveLinkedApps(result.items));
      _tabCache[tabIdx] = (
        items: List.from(_items),
        lastDocId: _lastDocId,
        hasMore: _hasMore,
      );
    } catch (e) {
      debugPrint('❌ 계약 목록 추가 로드 실패: $e');
      if (mounted) ToastHelper.showError('계약서를 더 불러오지 못했습니다');
    } finally {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  Future<void> _openContract(EmploymentContractModel c) async {
    if (_isContractOpening || !mounted) return;
    setState(() => _isContractOpening = true);
    // rootNavigator: true — BottomNavigationBar 위에 전체화면 push.
    // 근로계약서는 법적 문서 열람 화면이므로 앱 내비게이션을 잠시 숨긴다.
    final nav = Navigator.of(context, rootNavigator: true);
    try {
      await nav.push(MaterialPageRoute(
        builder: (_) => ContractSignScreen(contract: c, role: 'worker'),
      ));
      if (!mounted) return;
      // 단건 갱신: getById 완료 전까지 _isContractOpening=true 유지
      // (finally가 nav.push 직후 실행되면 getById 동안 중복 push 가능)
      final EmploymentContractModel? updated;
      try {
        updated = await _contractService.getById(c.id);
      } catch (e) {
        // [R6 J14] 못 읽은 것을 '계약서 없음'(목록에서 빼기)으로 다루지 않는다 — 행은 그대로 두고 다른 탭 캐시만
        //   버린 뒤 새로 고치라고 말한다(옛 상태를 최신처럼 확정하지 않음).
        debugPrint('⚠️ 계약서 단건 갱신 실패: $e');
        if (!mounted) return;
        _tabCache.clear();
        ToastHelper.showWarning('계약서 상태를 새로 확인하지 못했어요 · 목록을 새로 고쳐 주세요');
        return;
      }
      if (!mounted) return;
      setState(() {
        final idx = _items.indexWhere((item) => item.id == c.id);
        if (idx < 0) return;
        if (updated == null) {
          _items.removeAt(idx);
        } else if (_currentFilter != null &&
            updated.status != _currentFilter) {
          _items.removeAt(idx);
        } else {
          _items[idx] = updated;
        }
      });
      if (updated != null) unawaited(_resolveLinkedApps([updated]));
      // 단건 변경 → 다른 탭은 stale → 전체 클리어 후 현재 탭만 캐시 복원
      final currentIdx = _selectedTab;
      _tabCache.clear();
      _tabCache[currentIdx] = (
        items: List.from(_items),
        lastDocId: _lastDocId,
        hasMore: _hasMore,
      );
    } finally {
      if (mounted) setState(() => _isContractOpening = false);
    }
  }

  // ── 탭 전환 ────────────────────────────────────────────────────

  void _onTabChange(int index) {
    if (_selectedTab == index) return;
    setState(() => _selectedTab = index);
    _load();
  }

  // 숫자 없이 레이블만 표시 — 계약서 화면은 건수보다 상태가 중요
  String _pillLabel(int tabIdx) => _tabLabels[tabIdx];

  // ── Build ───────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text(
          '내 계약서',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
            letterSpacing: -0.3,
          ),
        ),
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: AppColors.textPrimary),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: AppColors.borderLight),
        ),
      ),
      body: Column(
        children: [
          // ── Pill 필터 ─────────────────────────────────────────
          _buildPillFilter(),
          Container(height: 1, color: AppColors.borderLight),
          // ── 본문 ──────────────────────────────────────────────
          Expanded(
            child: _isLoading
                ? const LoadingWidget(message: '계약서 목록을 불러오는 중...')
                : RefreshIndicator(
                    onRefresh: _refresh,
                    // [DU327 b] 빈/실패 상태는 남은 높이를 채우는 공용 빈 상태(sliver) — 큰 글자에서 길어지면 스크롤된다.
                    //   ListView 항목(높이 제약 없음) 안 고정 50% 상자에서는 320·2.0 이유 문장 · 다시 시도가 잘렸다(a 캡처).
                    child: _items.isEmpty
                        ? CustomScrollView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            controller: _scrollCtrl,
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
                                sliver: _buildEmptyContent(context),
                              ),
                            ],
                          )
                        : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
                      itemCount: _items.isEmpty
                          ? 1
                          : _items.length + (_isLoadingMore ? 1 : 0),
                      itemBuilder: (ctx, i) {
                        if (i == _items.length) return const LoadingWidget();
                        return RepaintBoundary(
                          child: _ContractCard(
                            contract: _items[i],
                            workCancelLabel: contractWorkCancelLabel(_workCancelOf(_items[i])),
                            onTap: () => _openContract(_items[i]),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  // ── Pill 필터 ────────────────────────────────────────────────────

  Widget _buildPillFilter() {
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (int i = 0; i < _tabs.length; i++) ...[
              _PillChip(
                label: _pillLabel(i),
                selected: _selectedTab == i,
                onTap: () => _onTabChange(i),
              ),
              if (i < _tabs.length - 1) const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }

  // ── Empty State ──────────────────────────────────────────────────

  Widget _buildEmptyContent(BuildContext context) {
    // 조회 실패를 "계약 없음"으로 단정하지 않는다.
    final (icon, title, subtitle) = _loadError != null
        ? (
            Icons.cloud_off_outlined,
            '계약서를 불러오지 못했습니다',
            '계약서가 없다는 뜻이 아닙니다. 잠시 후 다시 시도해주세요.',
          )
        : switch (_currentFilter) {
      null => (
          Icons.description_outlined,
          '등록된 계약서가 없어요',
          '확정된 공고에서 계약서를 받을 수 있어요',
        ),
      ContractStatus.pendingWorker => ( // presentation-ok: 필터별 빈 상태 안내 문장(상태 이름 아님)
          Icons.draw_outlined,
          '서명이 필요한 계약서가 없어요',
          '모든 계약서에 서명이 완료됐어요',
        ),
      ContractStatus.completed => ( // presentation-ok: 필터별 빈 상태 안내 문장(상태 이름 아님)
          Icons.task_alt_outlined,
          '서명 완료된 계약서가 없어요',
          '양측 서명이 완료되면 여기에 표시돼요',
        ),
      ContractStatus.voided => ( // presentation-ok: 필터별 빈 상태 안내 문장(상태 이름 아님)
          Icons.block_outlined,
          '무효 처리된 계약서가 없어요',
          '',
        ),
      _ => (
          Icons.description_outlined,
          '계약서가 없어요',
          '',
        ),
    };

    // [DU327] 인라인 빈 상태 → 공용 AppEmptyState(앱 공통 값 · 낱말 단위). 조회 실패 이유는 textHint(바탕 위 1.75:1)라
    //   읽히지 않았고 다시 시도는 당겨서 새로고침뿐이었다 — 실패일 때만 이유 textSecondary + '다시 시도'(S006 계약 관리와 같은 모양).
    final failed = _loadError != null;
    return AppEmptyState(
        asSliver: true,
        icon: icon,
        title: title,
        subtitle: subtitle.isEmpty ? null : subtitle,
        subtitleColor: failed ? AppColors.textSecondary : null,
        action: failed
            ? OutlinedButton.icon(
                onPressed: () => unawaited(_refresh()),
                icon: const Icon(Icons.refresh),
                label: const Text('다시 시도'),
              )
            : null,
    );
  }
}

// ── Pill 필터 칩 ─────────────────────────────────────────────────

class _PillChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _PillChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? AppColors.infoDark : AppColors.background,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: selected ? AppColors.textOnDark : AppColors.textSecondary,
            letterSpacing: -0.2,
          ),
        ),
      ),
    );
  }
}

// ── 계약서 카드 ──────────────────────────────────────────────────
//
// 시각 우선순위 3단계:
//   1. pendingWorker  — 강조 테두리 + 행동 안내 텍스트 + 셰브론 (서명 필요)
//   2. completed / pendingEmployer — 조용한 정보 카드 (서명 완료 또는 준비 중)
//   3. voided         — 배경/텍스트 모두 흐리게 처리 (무효)
//
// 레이아웃: 사업장 + 상태배지 → 업무명 → 날짜·시간 → 급여 → [행동 안내(pendingWorker)]

class _ContractCard extends StatelessWidget {
  final EmploymentContractModel contract;
  final VoidCallback onTap;

  /// [12-07 P6] 연결 근무 취소 보조 표시('근무 취소'/'일부 근무 취소') — null 이면 없음(모름 포함).
  final String? workCancelLabel;
  const _ContractCard({required this.contract, required this.onTap, this.workCancelLabel});

  @override
  Widget build(BuildContext context) {
    final status = contract.status;
    final needSign = status == ContractStatus.pendingWorker;
    final isVoided = status == ContractStatus.voided;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        // voided: 배경을 살짝 흐리게 — 비활성 시각 신호 · presentation-ok: 카드 바탕 흐림(상태 배지는 표 사용)
        color: isVoided ? AppColors.background : AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          // needSign: 파란 강조 테두리 — 첫눈에 행동이 필요함을 전달
          color: needSign
              ? AppColors.infoDark.withValues(alpha: 0.28)
              : AppColors.borderLight,
          width: needSign ? 1.5 : 1.0,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            // needSign 카드는 행동 안내 행이 추가되므로 위아래 패딩 통일
            // 나머지는 compact (vertical: 12)
            padding: EdgeInsets.fromLTRB(16, 13, 16, needSign ? 13 : 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── 사업장명 + 상태 뱃지 ──────────────────────────
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Text(
                        contract.snapshot.businessName,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: isVoided
                              ? AppColors.textHint
                              : AppColors.textPrimary,
                          letterSpacing: -0.4,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    // [12-07 P6] 보조 표시가 있으면 두 배지를 줄바꿈 가능하게(좁은 화면·큰 글자) · 없으면 기존 그대로.
                    if (workCancelLabel == null)
                      _StatusBadge(status)
                    else
                      Flexible(
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            _WorkCancelBadge(workCancelLabel!),
                            _StatusBadge(status),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),

                // ── 업무명 ──────────────────────────────────────
                Text(
                  contract.snapshot.workType,
                  style: TextStyle(
                    fontSize: 13,
                    color: isVoided
                        ? AppColors.textHint
                        : AppColors.textSecondary,
                    letterSpacing: -0.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),

                // needSign: 업무명과 날짜 사이에 더 큰 호흡 — 시각적 강조
                SizedBox(height: needSign ? 10 : 7),

                // ── 날짜 · 시간 ──────────────────────────────────
                Text(
                  _dateTimeLabel(),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: isVoided
                        ? AppColors.textHint
                        : AppColors.textPrimary,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 3),

                // ── 급여 · 급여유형 (장기계약 표기 포함) ─────────────
                Text(
                  _wageLabel(),
                  style: TextStyle(
                    fontSize: 13,
                    color: isVoided
                        ? AppColors.textHint
                        : AppColors.textSecondary,
                  ),
                ),

                // ── pendingWorker 전용: 행동 안내 텍스트 + 셰브론 ────
                // 버튼 대신 텍스트+아이콘으로 카드 높이를 줄이고
                // 카드 전체가 탭 영역임을 InkWell ripple로 전달
                if (needSign) ...[
                  const SizedBox(height: 10),
                  const Divider(height: 1, thickness: 1, color: AppColors.borderLight),
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '계약서를 확인하고 서명해주세요',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.infoDark,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: AppColors.infoDark,
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── 날짜 + 시간 합성 ──────────────────────────────────────────────

  String _dateTimeLabel() {
    final date = _dateLabel();
    final time = _timeLabel();
    if (time != null) return '$date · $time';
    return date;
  }

  // ── 날짜 ─────────────────────────────────────────────────────────

  String _dateLabel() {
    if (contract.isLongTerm) {
      // 장기계약: 슬롯이 있으면 첫~마지막 날짜 범위, 없으면 생성일
      if (contract.slots.isNotEmpty) {
        final sorted = [...contract.slots]
          ..sort((a, b) => a.workDate.compareTo(b.workDate));
        final first = _shortDateStr(sorted.first.workDate);
        final last = _shortDateStr(sorted.last.workDate);
        return '$first ~ $last';
      }
      return _koreanDateTime(contract.createdAt);
    }
    // 단기계약
    if (contract.slots.isNotEmpty) {
      // 슬롯은 확정 순서로 저장 — 역순 방지를 위해 날짜순 정렬
      final sorted = [...contract.slots]
        ..sort((a, b) => a.workDate.compareTo(b.workDate));
      final first = sorted.first.workDate;
      final last = sorted.last.workDate;
      if (first == last) return _koreanDateStr(first); // 단일 날짜: 요일 포함
      return '${_shortDateStr(first)} ~ ${_shortDateStr(last)}'; // 범위: 간결하게
    }
    return _koreanDateTime(contract.createdAt);
  }

  // ── 시간 (단기 단일 슬롯만, 다일 범위·장기는 null) ──────────────────

  String? _timeLabel() {
    if (contract.isLongTerm) return null;
    if (contract.slots.isEmpty) return null;
    final sorted = [...contract.slots]
      ..sort((a, b) => a.workDate.compareTo(b.workDate));
    final slot = sorted.first;
    final s = slot.startTime;
    final e = slot.endTime;
    if (s.isEmpty || e.isEmpty) return null;
    return '$s~$e';
  }

  // ── 급여 표시 ────────────────────────────────────────────────────

  String _wageLabel() {
    final wage =
        '${Money.won(contract.snapshot.wage)} · ${_wageTypeLabel()}';
    // 장기계약은 급여 줄에 "장기 계약" 표기, 단기계약은 생략
    return contract.isLongTerm ? '$wage · 장기 계약' : wage;
  }

  // ── 포맷 헬퍼 ────────────────────────────────────────────────────

  /// 'yyyy-MM-dd' → 'M월 D일' (요일 생략 — 날짜 범위 전용)
  String _shortDateStr(String iso) {
    final parts = iso.split('-');
    if (parts.length != 3) return iso;
    final m = int.tryParse(parts[1]) ?? 0;
    final d = int.tryParse(parts[2]) ?? 0;
    return '$m월 $d일'; // Dart는 한글 앞에서 식별자를 정확히 종료
  }

  /// 'yyyy-MM-dd' → 'M월 D일(요일)'
  String _koreanDateStr(String iso) {
    final parts = iso.split('-');
    if (parts.length != 3) return iso;
    final m = int.tryParse(parts[1]) ?? 0;
    final d = int.tryParse(parts[2]) ?? 0;
    final y = int.tryParse(parts[0]) ?? 2024;
    return _koreanDateTime(DateTime.utc(y, m, d)); // 요일 계산용 달력 날짜(UTC 표현 · 같은 요일)
  }

  /// DateTime → 'M월 D일(요일)'
  String _koreanDateTime(DateTime instant) {
    const weekdays = ['월', '화', '수', '목', '금', '토', '일'];
    final dt = Kst.dayOf(instant); // [12-06 감사2 C1] KST 달력일(UTC 자정 달력 날짜도 같은 날로 남는다)
    return '${dt.month}월 ${dt.day}일(${weekdays[dt.weekday - 1]})';
  }

  String _wageTypeLabel() {
    return switch (contract.snapshot.wageType) {
      'hourly'  => '시급',
      'daily'   => '일급',
      'monthly' => '월급',
      _         => contract.snapshot.wageType,
    };
  }
}

// ── 상태 뱃지 ────────────────────────────────────────────────────

class _StatusBadge extends StatelessWidget {
  final ContractStatus status;
  const _StatusBadge(this.status);

  @override
  Widget build(BuildContext context) {
    // [R6-B J31/J32 · A7 §5-15] 근로자 계약 배지 = 근로자 계약 표 한 곳 — 계약서 준비 중 brand · 서명 필요 warning(실제 서명할 일)
    //   · 계약 완료 success('서명 완료' → '계약 완료') · 무효 neutral([R6 J35] 대표 12-04 · 위험색은 지금 처리할 문제에만).
    final p = StatusPresentations.ofContract(status, audience: StatusAudience.worker);
    final (label, bg, fg) = (p.label, p.bg, p.fg);

    if (label.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

// ── [12-07 P6] 연결 근무 취소 보조 배지 ─────────────────────────────
//   계약 상태 배지('계약 완료')는 그대로 두고 옆에 덧붙인다. 색 = 지원 표의 '취소'와 같은 neutral 짝(새 색 0).
class _WorkCancelBadge extends StatelessWidget {
  final String label;
  const _WorkCancelBadge(this.label);

  @override
  Widget build(BuildContext context) {
    final p = StatusPresentations.ofApplication(AppStatus.canceled, audience: StatusAudience.worker);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: p.fg,
        ),
      ),
    );
  }
}
