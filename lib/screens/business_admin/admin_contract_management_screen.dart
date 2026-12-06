import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/core/application_model.dart';
import '../../models/core/business_model.dart';
import '../../models/core/employment_contract_model.dart';
import '../../models/core/user_model.dart';
import '../../models/core/work_detail_data.dart';
import '../../services/contract_service.dart';
import '../../services/firestore_service.dart';
import '../../services/read_bundle_hub.dart' show ReadBundleHandle, ReadBundleSessionChanged;
import '../../theme/app_colors.dart';
import '../../utils/contract_status_visual.dart';
import '../../utils/text_layout.dart';
import '../../utils/perf_log.dart';
import '../../utils/format_helper.dart';
import '../../utils/work_detail_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/toast_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../screens/contract/contract_sign_screen.dart';
import '../../widgets/common/loading_widget.dart';
import '../../widgets/common/app_page_scaffold.dart';
import '../../utils/navigation_helper.dart';
import '../../screens/common/notification_screen.dart';
import '../../widgets/common/notification_badge.dart';
import '../../widgets/common/app_empty_state.dart';
import '../../widgets/common/app_search_bar.dart';
import '../../widgets/common/app_tab_label.dart';
import '../../providers/user_provider.dart';
import '../../widgets/dialogs/contract_template_selector_dialog.dart';
import 'admin_contract_reads.dart';
import '../../api/alfit_api.dart';
import '../../permissions/admin_permissions.dart';
import '../../presentation/money_format.dart' show Money;
import 'historical_contracts_screen.dart';
import '../../utils/server_reject_codes.dart' show requestActionErrorMessage;

/// [R7-P3-3 P33-D] 진입 판정의 네 결과. 거부의 **종류**를 잃지 않기 위해 있다.
enum _EntryAccess {
  /// 계약을 볼 수 있다.
  allowed,

  /// 이 사업장의 서브관리자인데 계약 권한이 없다 — 화면에 남아 이유를 말한다.
  denied,

  /// 권한을 **확인하지 못했다**. 거부와 같은 말이 아니다(fail closed 는 유지).
  unknown,

  /// 이 사업장과 관계가 없는 진입 — 머물 이유가 없다.
  notMember,
}

class AdminContractManagementScreen extends StatefulWidget {
  final String businessId;
  final String? businessName;
  final int initialTab;

  /// [R7-P1-6 P16-C] 원시 외부 읽기 경계. production 은 null → `AdminContractReads.of`.
  final AdminContractReads? reads;

  const AdminContractManagementScreen({
    super.key,
    required this.businessId,
    this.businessName,
    this.initialTab = 0,
    this.reads,
  });

  @override
  State<AdminContractManagementScreen> createState() =>
      _AdminContractManagementScreenState();
}

class _AdminContractManagementScreenState
    extends State<AdminContractManagementScreen>
    with SingleTickerProviderStateMixin {
  final _contractService = ContractService();
  final _firestoreService = FirestoreService();
  final _scrollCtrl = ScrollController();
  final _searchCtrl = TextEditingController();

  // 탭 순서 — index 1("미발송")은 _isUnsentTab으로 분기
  static const _tabs = <ContractStatus?>[
    null, // 0: 전체
    null, // 1: 미발송 (ApplicationModel 목록)
    ContractStatus.pendingWorker, // 2: 근무자 대기
    ContractStatus.completed, // 3: 완료
    ContractStatus.voided, // 4: 무효
  ];
  static const _tabLabels = ['전체', '미발송', '근무자 대기', '완료', '무효'];
  static const _kWorkerPendingTab = 2; // [Q27] ContractStatus.pendingWorker

  late final TabController _tabCtrl;

  late final AdminContractReads _reads =
      widget.reads ?? AdminContractReads.of();

  List<EmploymentContractModel> _items = [];

  /// [R7-P1-6 P16-C] 조회 실패를 상태로 들고 있다.
  ///
  ///   예전에는 두 로더가 실패를 토스트 한 번으로 흘리고 목록을 빈 채로 뒀다.
  ///   그러면 미발송 탭이 **체크 아이콘 + `미발송 계약서 없음` + "확정된 모든
  ///   지원자에게 계약서를 보냈습니다"** 로 그려졌다 — 조회가 실패했을 뿐인데
  ///   **해야 할 일을 완료 이력처럼** 말한 것이다. 계약서 목록 탭도 같은 모양으로
  ///   `계약서가 없습니다` 였다. 없음과 모름을 구분한다.
  bool _listLoadFailed = false;
  bool _unsentLoadFailed = false;
  bool _isLoading = true;
  bool _fetchInProgress = false;

  /// [impl_56 · AUD-4 H6] 읽는 중에 탭을 바꾸거나 새로고침을 요청하면 버리지 않고 끝난 뒤 한 번 더 읽는다.
  bool _reloadPending = false;
  bool _pendingNoCache = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  bool _isVoidingContract = false;
  bool _isRetrying = false;
  String? _lastDoc;

  List<ApplicationModel> _unsentApps = [];
  bool _isSendingContract = false;

  // 탭별 캐시 — 동일 탭 재방문 시 CF 재호출 없이 즉시 표시
  final Map<
      int,
      ({
        List<EmploymentContractModel> items,
        String? lastDocId,
        bool hasMore
      })> _tabCache = {};
  List<ApplicationModel>? _unsentCache;

  String _searchQuery = '';
  Timer? _searchDebounce;

  // [CROSS-DOMAIN-R5.1F.1] 진입 시점 한 번이 아니라, 머무는 동안에도 본다.
  UserProvider? _userProvider;
  bool _accessRevoked = false;
  /// [R7-P3-3 P33-D] 권한을 확인하지 못한 상태. `_accessRevoked` 와 다른 사실이다.
  bool _accessUnknown = false;
  VoidCallback? _releasePermsWatch;

  bool get _isUnsentTab => _tabCtrl.index == 1;

  ContractStatus? get _currentFilter =>
      _isUnsentTab ? null : _tabs[_tabCtrl.index];

  List<EmploymentContractModel> get _filteredItems {
    if (_isUnsentTab) return [];
    if (_searchQuery.isEmpty) return _items;
    final q = _searchQuery.toLowerCase();
    return _items
        .where((c) => c.snapshot.workerName.toLowerCase().contains(q))
        .toList();
  }

  List<ApplicationModel> get _filteredUnsentApps {
    if (_searchQuery.isEmpty) return _unsentApps;
    final q = _searchQuery.toLowerCase();
    return _unsentApps
        .where((a) =>
            (a.applicantName ?? '').toLowerCase().contains(q) ||
            a.selectedWorkType.toLowerCase().contains(q))
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(
        length: _tabs.length,
        vsync: this,
        initialIndex: widget.initialTab.clamp(0, _tabs.length - 1));
    _tabCtrl.addListener(() {
      if (!_tabCtrl.indexIsChanging) {
        _searchCtrl.clear();
        _load(); // 캐시 히트 시 CF 재호출 없이 즉시 표시
      }
    });
    _scrollCtrl.addListener(_onScroll);
    _searchCtrl.addListener(() {
      _searchDebounce?.cancel();
      _searchDebounce = Timer(const Duration(milliseconds: 250), () {
        if (mounted) setState(() => _searchQuery = _searchCtrl.text.trim());
      });
    });
    // 계약 관리 첫 진입.
    final perf = PerfScreen.begin('PERF_SCREEN', 'contracts');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final f = _enterScreen();
      if (perf != null) f.whenComplete(perf.done).ignore();
    });
  }

  /// [R7-P3-3 P33-D] `다시 시도` 는 같은 진입 판정을 다시 돌린다 —
  ///   권한을 새로 만들지 않고, 못 읽었던 것을 다시 읽을 뿐이다.
  void _retryAccess() {
    setState(() {
      _accessUnknown = false;
      _isLoading = true;
    });
    _enterScreen();
  }

  Future<void> _enterScreen() async {
    {
      if (!mounted) return;
      // target-B 기준 canManageContract 재검증
      // — up.can()의 current-selected-A snapshot에서 widget.businessId(B) 기준으로 교체.
      // screen-level guard — caller가 guard하더라도 직접 진입 경로 방어
      // [R7-P3-3 P33-D] 진입 거부가 **아무 말 없이** 화면을 닫던 자리다.
      //
      //   거부(권한 없음)·미확인(조회 실패)·비소속을 한 덩어리로 pop 했다.
      //   머무는 중 회수될 때는 이미 `접근 권한이 없습니다` + 담당자 안내를
      //   보여주고 있었으므로, 처음부터 없을 때만 말이 없던 셈이다.
      //   셋을 가르고, 이 사업장의 서브관리자인 경우에는 **같은 문구를 그대로**
      //   보여준다 — 계약 내용은 여전히 한 줄도 열지 않는다.
      final access = await _resolveTargetAccess();
      if (!mounted) return;
      switch (access) {
        case _EntryAccess.denied:
          setState(() {
            _accessRevoked = true;
            _isLoading = false;
          });
          return;
        case _EntryAccess.unknown:
          setState(() {
            _accessUnknown = true;
            _isLoading = false;
          });
          return;
        case _EntryAccess.notMember:
          // 이 사업장과 관계가 없는 진입 — 여기서 머물 이유가 없다.
          // 다만 말없이 사라지지는 않는다.
          ToastHelper.showWarning('접근 권한이 없습니다.');
          Navigator.of(context).pop();
          return;
        case _EntryAccess.allowed:
          break;
      }
      // [CROSS-DOMAIN-R5.1F.1] 진입 후 회수/부여도 화면에 닿아야 한다.
      final up = context.read<UserProvider>();
      _userProvider = up;
      up.addListener(_onPermissionChanged);
      // [CROSS-DOMAIN-R5.1F.2] selected와 다를 수 있는 **이 화면의 사업장**을
      //   화면이 살아 있는 동안만 구독한다.
      _releasePermsWatch ??= up.watchBusinessPermissions(widget.businessId);
      _startFirstEntryPrefetch();
      await _load();
    }
  }

  /// [CROSS-DOMAIN-R5.1F.1] 대상 사업장(widget.businessId) 권한 변화 반영.
  ///
  /// UNKNOWN(권한을 모르는 상태)은 거부가 아니다 — map에 없으면 아무것도 하지
  /// 않는다. 회수도 부여도 같은 판정으로 본다.
  void _onPermissionChanged() {
    if (!mounted) return;
    final up = _userProvider;
    if (up == null) return;
    // [R6 J24·J20] 네 상태 — 확인된 허용/거부만 화면을 바꾼다. 모름·확인 실패는 거부로 바꾸지 않는다.
    final c = AdminPermissions.fromUserProvider(up).check(Perm.manageContract, widget.businessId);
    if (c != PermissionCheck.allowed && c != PermissionCheck.denied) return;
    final allowed = c == PermissionCheck.allowed;
    if (allowed != _accessRevoked) return; // 상태 변화 없음
    setState(() {
      _accessRevoked = !allowed;
      if (!allowed) _isLoading = false;
    });
    if (allowed) unawaited(_refresh());
  }

  /// widget.businessId(target B) 기준 canManageContract 권한 확인.
  /// [R7-P3-3 P33-D] 거부의 종류(거부 · 미확인 · 비소속)를 잃지 않는다.
  /// [R6 J24·J25·J23] 판정은 AdminPermissions.check 하나 —
  ///   · 슈퍼관리자 = 허용(서버 계약 목록이 이미 허용하는 기능 · 통장사본 등 전용 gate 는 이 판정과 무관하게 그대로).
  ///   · 사장 = 관리 목록 안이면 허용 · 밖이면 모름(권한 없음으로 단정하지 않는다).
  ///   · 서브관리자 = 배정 밖이면 비소속 · 구독 값 네 상태. 아직 모르면 이 화면이 연 구독의 첫 답을 기다린다
  ///     (1회 읽기 대신 재사용 구독 — 읽기 실패는 확인 실패로 남기고 과거 값으로 대신하지 않는다).
  ///   · 사용자 불러오기 전 = 모름 · 그 밖 사용자 = 비소속.
  Future<_EntryAccess> _resolveTargetAccess() async {
    final up = context.read<UserProvider>();
    var perms = AdminPermissions.fromUserProvider(up);
    switch (perms.role) {
      case AdminRole.unknown:
        return _EntryAccess.unknown;
      case AdminRole.none:
        return _EntryAccess.notMember;
      case AdminRole.superAdmin:
      case AdminRole.owner:
        break;
      case AdminRole.subAdmin:
        if (!perms.facts.assignedIds.contains(widget.businessId)) return _EntryAccess.notMember;
    }
    var c = perms.check(Perm.manageContract, widget.businessId);
    if (c == PermissionCheck.unknown && perms.isSubAdmin) {
      _releasePermsWatch ??= up.watchBusinessPermissions(widget.businessId);
      c = await _awaitTargetAnswer(up);
      if (!mounted) return _EntryAccess.unknown;
    }
    return switch (c) {
      PermissionCheck.allowed => _EntryAccess.allowed,
      PermissionCheck.denied => _EntryAccess.denied,
      PermissionCheck.unknown || PermissionCheck.error => _EntryAccess.unknown,
    };
  }

  /// 대상 사업장 구독의 첫 답(허용·거부·확인 실패)을 기다린다 — 정해진 시간 안에 답이 없으면 모름.
  Future<PermissionCheck> _awaitTargetAnswer(UserProvider up, {Duration timeout = const Duration(seconds: 10)}) async {
    PermissionCheck now() => AdminPermissions.fromUserProvider(up).check(Perm.manageContract, widget.businessId);
    if (now() != PermissionCheck.unknown) return now();
    final done = Completer<PermissionCheck>();
    void listener() {
      final c = now();
      if (c != PermissionCheck.unknown && !done.isCompleted) done.complete(c);
    }
    up.addListener(listener);
    try {
      return await done.future.timeout(timeout, onTimeout: () => PermissionCheck.unknown);
    } finally {
      up.removeListener(listener);
    }
  }

  /// [J10 · R6-C2] 첫 진입 읽기 묶음 손잡이 — 계약서 목록(첫 탭 · 미발송 탭이면 '전체') + 미발송을 한 왕복에 미리 받는다.
  ///   각 경계(getByBusinessPaged · getUnsentApplicationsByBusiness)가 같은 인자의 결과를 한 번 꺼내고, 없으면 원래 호출.
  ///   진입 허용 뒤 1회만(다시 시도해도 새로 보내지 않음) · 주입 대역(시험)이면 보내지 않는다.
  ///   변경·새로고침으로 캐시를 버리거나 화면이 닫히면 release(남은 미리 받은 값 사용 0).
  ///   구 서버(새 항목 거절)·묶음 실패 = 각 경계의 원래 개별 호출 · 세션 변경 = 옛 loader 종료(허브 규칙).
  ReadBundleHandle? _firstEntryPrefetch;
  bool _firstEntryPrefetchStarted = false;

  void _startFirstEntryPrefetch() {
    if (widget.reads != null || _firstEntryPrefetchStarted) return;
    _firstEntryPrefetchStarted = true;
    final api = AlfitApi.instance;
    _firstEntryPrefetch = api.readBundle.prefetch([
      api.contract.getContractsByBizItem(ContractService.contractsPageParams(widget.businessId,
          statusFilter: _isUnsentTab ? null : _currentFilter)),
      api.application.getUnsentApplicationsByBizItem({'businessId': widget.businessId}),
    ], perfCall: 'contracts/readBundle');
  }

  void _releaseFirstEntryPrefetch() {
    _firstEntryPrefetch?.release();
    _firstEntryPrefetch = null;
  }

  @override
  void dispose() {
    _releaseFirstEntryPrefetch();
    _userProvider?.removeListener(_onPermissionChanged);
    _releasePermsWatch?.call();
    _searchDebounce?.cancel();
    _tabCtrl.dispose();
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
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

  Future<void> _load({bool useCache = true}) async {
    if (!mounted) return;
    if (_fetchInProgress) {
      // 예전: 그냥 return — 새 탭 읽기를 버리고, 앞 탭 결과를 지금 탭에 그렸다('미발송 계약서 없음' 오표시).
      _reloadPending = true;
      _pendingNoCache = _pendingNoCache || !useCache;
      return;
    }
    final tabIdx = _tabCtrl.index;

    // 캐시 히트: 스피너 없이 즉시 표시
    if (useCache) {
      if (_isUnsentTab && _unsentCache != null) {
        setState(() {
          _unsentApps = List.from(_unsentCache!);
          _isLoading = false;
        });
        return;
      }
      if (!_isUnsentTab) {
        final cached = _tabCache[tabIdx];
        if (cached != null) {
          setState(() {
            _items = List.from(cached.items);
            _lastDoc = cached.lastDocId;
            _hasMore = cached.hasMore;
            _isLoading = false;
          });
          return;
        }
      }
    }

    _fetchInProgress = true;
    setState(() {
      _isLoading = true;
      _listLoadFailed = false;
      _items = [];
      _unsentApps = [];
      _lastDoc = null;
      _hasMore = false;
    });
    try {
      if (_isUnsentTab) {
        await _loadUnsentContracts();
        _unsentCache = List.from(_unsentApps);
      } else {
        final result = await _reads.contractsPaged(
          widget.businessId,
          statusFilter: _currentFilter,
        );
        if (!mounted) return;
        // 결과는 읽기를 시작한 탭의 캐시에만 넣는다. 그 사이 탭이 바뀌었으면 화면에 그리지 않는다(끝난 뒤 다시 읽기).
        _tabCache[tabIdx] = (
          items: List.from(result.items),
          lastDocId: result.lastDocId,
          hasMore: result.hasMore
        );
        if (_tabCtrl.index != tabIdx) return;
        setState(() {
          _items = result.items;
          _lastDoc = result.lastDocId;
          _hasMore = result.hasMore;
        });
      }
    } catch (e) {
      debugPrint('❌ 계약 목록 로드 실패: $e');
      // [J17 · R6-C2] 세션이 바뀐 옛 응답 — 옛 loader 종료(실패 상태·토스트 0).
      if (e is ReadBundleSessionChanged) return;
      if (mounted && _tabCtrl.index == tabIdx) {
        ToastHelper.showError('계약서 목록을 불러오는데 실패했습니다.');
        setState(() => _listLoadFailed = true);
      }
    } finally {
      _fetchInProgress = false;
      if (mounted) setState(() => _isLoading = false);
      if (mounted && _reloadPending) {
        final noCache = _pendingNoCache;
        _reloadPending = false;
        _pendingNoCache = false;
        _load(useCache: !noCache);
      }
    }
  }

  // pull-to-refresh: 현재 탭 캐시만 무효화
  Future<void> _refresh() {
    _releaseFirstEntryPrefetch();
    if (_isUnsentTab) {
      _unsentCache = null;
    } else {
      _tabCache.remove(_tabCtrl.index);
    }
    return _load(useCache: false);
  }

  // 뮤테이션 후 호출: 전체 탭 캐시 무효화
  void _invalidateAllCaches() {
    _releaseFirstEntryPrefetch();
    _tabCache.clear();
    _unsentCache = null;
  }

  Future<void> _loadUnsentContracts() async {
    try {
      // [R7-P1-6 P16-C] 읽어 온 목록을 **제자리에서** 정렬하지 않는다 —
      //   reader 가 불변 목록을 돌려줘도 되어야 한다(경계가 그 요구를 드러냈다).
      final unsent = List<ApplicationModel>.of(
          await _reads.unsentApplications(widget.businessId))
        ..sort((a, b) => a.workDate.compareTo(b.workDate));
      if (!mounted) return;
      setState(() {
        _unsentApps = unsent;
        _unsentLoadFailed = false;
      });
    } catch (e) {
      debugPrint('❌ 미발송 계약서 조회 실패: $e');
      if (e is ReadBundleSessionChanged) return; // [J17 · R6-C2] 옛 세션 응답 — 실패 상태 0
      if (mounted) setState(() => _unsentLoadFailed = true);
    }
  }

  Future<void> _loadMore() async {
    if (_isUnsentTab || _isLoadingMore || !_hasMore || _lastDoc == null) return;
    setState(() => _isLoadingMore = true);
    try {
      final result = await _reads.contractsPaged(
        widget.businessId,
        statusFilter: _currentFilter,
        startAfterId: _lastDoc,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _lastDoc = result.lastDocId;
        _hasMore = result.hasMore;
      });
      // 페이지네이션 결과도 캐시에 반영
      final tabIdx = _tabCtrl.index;
      _tabCache[tabIdx] =
          (items: List.from(_items), lastDocId: _lastDoc, hasMore: _hasMore);
    } catch (e) {
      debugPrint('❌ 계약 목록 추가 로드 실패: $e');
      if (mounted) ToastHelper.showError('계약서를 더 불러오는데 실패했습니다.');
    } finally {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  Future<void> _openContract(EmploymentContractModel c) async {
    final nav = Navigator.of(context);
    await nav.push(MaterialPageRoute(
      builder: (_) => ContractSignScreen(contract: c, role: 'employer'),
    ));
    if (!mounted) return;
    // 단건 갱신 — 전체 탭 재조회 대신 해당 계약서만 업데이트
    // [R6-C2 · J14] getById 는 읽기 실패를 던진다 — 실패면 행을 그대로 두고 알린다(예전: 실패 = 행 삭제).
    final EmploymentContractModel? updated;
    try {
      updated = await _contractService.getById(c.id);
    } catch (e) {
      debugPrint('⚠️ 계약서 단건 갱신 실패 (${c.id}): $e');
      if (mounted) ToastHelper.showWarning('계약서 상태를 새로 불러오지 못했어요. 목록을 새로고침해 주세요.');
      return;
    }
    if (!mounted) return;
    setState(() {
      final idx = _items.indexWhere((item) => item.id == c.id);
      if (idx < 0) return;
      if (updated == null) {
        _items.removeAt(idx);
      } else if (_currentFilter != null && updated.status != _currentFilter) {
        // 상태 변경으로 현재 탭 필터 조건에서 벗어남 — 목록에서 제거
        _items.removeAt(idx);
      } else {
        _items[idx] = updated;
      }
    });
    // 단건 변경을 캐시에도 반영
    final tabIdx = _tabCtrl.index;
    if (!_isUnsentTab) {
      _tabCache[tabIdx] =
          (items: List.from(_items), lastDocId: _lastDoc, hasMore: _hasMore);
    }
  }

  Future<void> _voidContract(EmploymentContractModel c) async {
    if (_isVoidingContract) return;
    setState(() => _isVoidingContract = true);
    try {
      final ok = await DialogHelper.showConfirm(
        context,
        title: '계약서 무효화',
        // [12-06 감사2 C4] 서버는 무효화와 함께 이 계약서로 확정된 근무를 취소한다 — 그 결과를 먼저 말한다.
        message: '${c.snapshot.workerName}님의 계약서를 무효 처리할까요?\n'
            '이 계약서로 확정된 근무도 함께 취소되고, 되돌릴 수 없어요.',
        confirmText: '무효 처리',
        cancelText: '취소',
        confirmColor: AppColors.error,
        icon: Icons.block_outlined,
        iconColor: AppColors.error,
      );
      if (ok != true || !mounted) return;
      await _contractService.voidContract(c.id);
      if (!mounted) return;
      ToastHelper.showSuccess('계약서가 무효 처리되었습니다');
      _invalidateAllCaches();
      _load(useCache: false);
    } catch (e) {
      if (!mounted) return;
      // 단일 CF atomic 처리 — 부분 실패 분기 제거
      // [12-06 감사2 C4] 서버 사유·결과 모름 구분(목록은 아래에서 다시 읽는다).
      ToastHelper.showError(requestActionErrorMessage(e, action: '무효 처리'));
      _invalidateAllCaches();
      _load(useCache: false);
    } finally {
      if (mounted) setState(() => _isVoidingContract = false);
    }
  }

  /// voidFailedAppIds 재처리 — 패치 이전 부분 실패 레코드 복구용 (레거시 경로)
  /// 새 callableVoidContractWithApplications CF는 voidFailedAppIds를
  /// 생성하지 않으므로 이 메서드는 기존 데이터 복구 목적으로만 유지.
  Future<void> _retryVoidFailedApps(EmploymentContractModel c) async {
    if (_isRetrying) return;
    setState(() => _isRetrying = true);
    try {
      // [impl_42] 서버 1회 처리(callableRetryVoidFailedApplications) — 남은 것(kept)이 있으면 성공이라 말하지 않는다.
      final result = await _contractService.retryVoidFailedApps(c);
      if (!mounted) return;
      if (result.needsAttention) {
        ToastHelper.showWarning(result.message());
      } else {
        ToastHelper.showSuccess(result.message());
      }
      _invalidateAllCaches();
      _load(useCache: false);
    } catch (e) {
      if (!mounted) return;
      // [impl_42] 계약 미무효·권한·대상 초과 등을 각각 안내 — 예외 문자열 0.
      ToastHelper.showError(retryVoidFailedErrorMessage(e));
      _invalidateAllCaches();
      _load(useCache: false);
    } finally {
      if (mounted) setState(() => _isRetrying = false);
    }
  }

  /// 미발송 카드 탭 → 템플릿 선택 → 계약서 생성 → 사업주 서명 화면 이동
  Future<void> _sendContractFromApp(ApplicationModel app) async {
    if (_isSendingContract) return;
    setState(() => _isSendingContract = true);
    try {
      // ① 템플릿 선택 — null이면 사용자 취소
      if (!mounted) return;
      final templatePick = await ContractTemplateSelectorDialog.pick(
        context,
        businessId: widget.businessId,
      );
      final articles = templatePick?.articles;
      if (articles == null || !mounted) return;

      // ②③④⑤ 모두 독립적 — 병렬 조회
      // getUser(app.uid) 직접 호출 제거 →
      //   callableGetWorkerBasicProfile CF 경유 (assertBizAdmin + 지원자 재검증)
      final toId = app.toId ?? '';

      final fetchResults = await Future.wait([
        toId.isNotEmpty
            ? _firestoreService.getWorkDetails(toId)
            : Future<dynamic>.value(<WorkDetailData>[]),
        // [R6-C2 · J14] 던지는 변형 — 실패는 바깥 catch 의 '계약서 생성 실패' 안내(사업장 정보 빈 계약서 0).
        _firestoreService.getBusinessByIdOrThrow(widget.businessId),
        AlfitApi.instance.profile.getWorkerBasicProfile({
          'workerUid': app.uid,
          'businessId': widget.businessId,
        }),
        AdminContractReads.applicationFromServer(app.id),
      ]);
      if (!mounted) return;

      final workDetails = fetchResults[0] as List<WorkDetailData>;
      final business = fetchResults[1] as BusinessModel?;
      final workerData = fetchResults[2] as Map<String, dynamic>;
      // CF 반환값으로 최소 UserModel 구성 (계약서 작성에 필요한 필드만)
      final worker = UserModel(
        uid: app.uid,
        username: '',
        email: '',
        role: UserRole.USER,
        name: (workerData['name'] as String?) ?? '',
        phone: workerData['phone'] as String?,
        birthDate: workerData['birthDateMs'] != null
            ? DateTime.fromMillisecondsSinceEpoch(
                workerData['birthDateMs'] as int)
            : null,
        address: workerData['address'] as String?,
        detailAddress: workerData['detailAddress'] as String?,
      );
      final freshAppDoc =
          fetchResults[3] as DocumentSnapshot<Map<String, dynamic>>;

      if (workDetails.isEmpty) {
        ToastHelper.showError('업무 정보를 불러올 수 없습니다');
        return;
      }
      if (business == null) {
        ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
        return;
      }
      if (!freshAppDoc.exists) throw Exception('지원서를 찾을 수 없습니다');
      final freshApp =
          ApplicationModel.tryFromMap(freshAppDoc.data()!, freshAppDoc.id);
      if (freshApp == null) throw Exception('지원서 데이터가 손상되었습니다');
      if (!mounted) return;

      final workDetail = WorkDetailHelper.contractWorkDetailFor(app, workDetails);
      if (workDetail == null) {
        ToastHelper.showError('이 근무의 업무를 공고에서 찾지 못해 계약서를 만들지 못했어요.');
        return;
      }

      // ⑥ 계약서 생성 (번들 있으면 슬롯 추가, 없으면 신규)
      final contract = await ContractService().findOrCreateContract(
        application: freshApp,
        business: business,
        worker: worker,
        workDetail: workDetail,
        articles: articles,
        templateId: templatePick?.templateId, // [DEFECT1-TEMPLATE]
      );
      if (!mounted) return;

      // ⑦ 사업주 서명 화면으로 이동 — 서명 완료 시 status: pendingWorker 전환
      final nav = Navigator.of(context);
      await nav.push(MaterialPageRoute(
        builder: (_) =>
            ContractSignScreen(contract: contract, role: 'employer'),
      ));
      if (!mounted) return;

      // ⑧ 서명 완료 후 목록 갱신 — 발송된 항목이 미발송 탭에서 제거됨
      _invalidateAllCaches();
      await _load(useCache: false);
    } catch (e) {
      debugPrint('❌ 계약서 발송 실패: $e');
      if (mounted) ToastHelper.showError('계약서 생성에 실패했습니다. 다시 시도해주세요.');
    } finally {
      if (mounted) setState(() => _isSendingContract = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = context.read<UserProvider>().currentUser;
    return AppPageScaffold(
      title: '계약서 관리',
      actions: [
        IconButton(
          icon: const Icon(Icons.refresh_rounded),
          onPressed: _accessRevoked ? null : _refresh,
          color: AppColors.textSecondary,
        ),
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
        // 보관된 계약서 — BUSINESS_ADMIN 전용 (이 사업장의 전 소유자 계약 아카이브)
        if (PermissionFacts.roleOf(user) == AdminRole.owner)
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: AppColors.textSecondary),
            onSelected: (value) {
              if (value == 'archive') {
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const HistoricalContractsScreen(),
                ));
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem<String>(
                value: 'archive',
                child: Row(
                  children: [
                    Icon(
                      Icons.archive_outlined,
                      size: 20,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 12),
                    const Text('보관된 계약서'),
                  ],
                ),
              ),
            ],
          ),
      ],
      bottom: TabBar(
        controller: _tabCtrl,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelColor: theme.primaryColor,
        unselectedLabelColor: AppColors.textSecondary, // [DU342] grey500(2.68) → textSecondary
        indicatorColor: theme.primaryColor,
        indicatorWeight: 2,
        dividerColor: Colors.transparent,
        tabs: _tabLabels.map((l) => Tab(child: AppTabLabel(label: l))).toList(),
      ),
      body: _accessRevoked
          // [CROSS-DOMAIN-R5.1F.1] 권한 회수 — "계약 없음"이 아니라 "볼 수 없음"이다.
          // [R7-P3-3 P33-D] 처음부터 권한이 없는 진입도 같은 문구로 온다.
          ? const AppEmptyState(
              icon: Icons.lock_outline,
              title: '접근 권한이 없습니다',
              subtitle: '계약 관리 권한이 있는 관리자에게 문의하세요.',
            )
          : _accessUnknown
          // [R7-P3-3 P33-D] 못 읽은 것을 "권한 없음"이라고 단정하지 않는다.
          ? AppEmptyState(
              icon: Icons.error_outline,
              title: '권한을 확인하지 못했습니다',
              subtitle: '권한이 없다는 뜻이 아닙니다.',
              action: TextButton(
                onPressed: _retryAccess,
                child: const Text('다시 시도'),
              ),
            )
          : _isLoading
          ? const LoadingWidget(message: '계약서 목록을 불러오는 중...')
          : Column(
              children: [
                AppSearchBar(
                  controller: _searchCtrl,
                  hintText: _isUnsentTab ? '이름 또는 업무로 검색' : '근무자 이름으로 검색',
                ),
                if (!_isUnsentTab && _searchQuery.isNotEmpty && _hasMore)
                  Container(
                    width: double.infinity,
                    color: AppColors.warningBg,
                    padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 14),
                        vertical: ResponsiveHelper.spacing(context, 6)),
                    child: Text(
                      '로드되지 않은 계약서가 있습니다. 아래로 스크롤해 더 불러오세요.',
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.warningDark),
                    ),
                  ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: Builder(builder: (context) {
                      final filteredUnsent = _filteredUnsentApps;
                      final filteredItems = _filteredItems;
                      return _isUnsentTab
                          ? (filteredUnsent.isEmpty
                              ? _buildEmpty(context)
                              : ListView.builder(
                                  padding:
                                      ResponsiveHelper.listPadding(context),
                                  itemCount: filteredUnsent.length,
                                  itemBuilder: (ctx, i) => _UnsentAppCard(
                                    app: filteredUnsent[i],
                                    onTap: _isSendingContract
                                        ? null
                                        : () => _sendContractFromApp(
                                            filteredUnsent[i]),
                                  ),
                                ))
                          : (filteredItems.isEmpty
                              ? _buildEmpty(context)
                              : ListView.builder(
                                  controller: _scrollCtrl,
                                  padding:
                                      ResponsiveHelper.listPadding(context),
                                  itemCount: filteredItems.length +
                                      (_isLoadingMore ? 1 : 0),
                                  itemBuilder: (ctx, i) {
                                    if (i == filteredItems.length) {
                                      return const Padding(
                                        padding: EdgeInsets.all(16),
                                        child: LoadingWidget(),
                                      );
                                    }
                                    final item = filteredItems[i];
                                    return _ContractCard(
                                      contract: item,
                                      onTap: () => _openContract(item),
                                      onVoid: (item.status !=
                                                  ContractStatus.voided &&
                                              item.status !=
                                                  ContractStatus.completed)
                                          ? () => _voidContract(item)
                                          : null,
                                      onRetry: item.hasVoidFailedApps
                                          ? () => _retryVoidFailedApps(item)
                                          : null,
                                    );
                                  },
                                ));
                    }),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final isSearching = _searchQuery.isNotEmpty;
    // [R7-P1-6 P16-C] 실패를 '없음'으로 말하지 않는다. 특히 미발송 탭의 '없음'은
    //   **보낼 계약서가 없다**는 완료 주장이라 조회 실패와 섞으면 안 된다.
    final failed = _isUnsentTab ? _unsentLoadFailed : _listLoadFailed;
    if (failed && !isSearching) {
      return AppEmptyState(
        icon: Icons.cloud_off_outlined,
        title: _isUnsentTab
            ? '미발송 계약서를 확인하지 못했습니다'
            : '계약서 목록을 불러오지 못했습니다',
        subtitle: '네트워크 상태를 확인한 뒤 다시 시도해 주세요.',
        action: OutlinedButton.icon(
          onPressed: () => unawaited(_refresh()),
          icon: const Icon(Icons.refresh),
          label: const Text('다시 시도'),
        ),
      );
    }
    if (_isUnsentTab) {
      return AppEmptyState(
        icon: isSearching ? Icons.search_off : Icons.check_circle_outline,
        title: isSearching ? '"$_searchQuery" 검색 결과 없음' : '미발송 계약서 없음',
        // [Q27 · 판정302 §3 · 12-05] 보낸 뒤의 일(근로자 서명)이 어디 있는지 말한다 — 홈에는 '미발송'만 있어
        //   서명 대기 계약을 찾을 곳이 보이지 않았다. 기존 '근무자 대기' 탭으로 잇는다(추가 조회 0).
        subtitle: isSearching
            ? '다른 이름으로 검색해 보세요'
            : '확정된 모든 지원자에게 계약서가 발송되었습니다\n근로자 서명 진행은 \'근무자 대기\'에서 확인해요',
        action: isSearching
            ? null
            : TextButton(
                onPressed: () => _tabCtrl.animateTo(_kWorkerPendingTab),
                child: const Text('근무자 대기 보기'),
              ),
      );
    }
    return AppEmptyState(
      icon: isSearching ? Icons.search_off : Icons.description_outlined,
      title: isSearching ? '"$_searchQuery" 검색 결과 없음' : '계약서가 없습니다',
      subtitle: isSearching
          ? '다른 이름으로 검색하거나 스크롤해 더 불러오세요'
          : (_currentFilter == null
              ? '지원자 확정 후 계약서를 생성하세요'
              : '해당 상태의 계약서가 없습니다'),
    );
  }
}

// ─── 계약서 카드 ──────────────────────────────────────────────────

class _ContractCard extends StatelessWidget {
  final EmploymentContractModel contract;
  final VoidCallback onTap;
  final VoidCallback? onVoid;
  final VoidCallback? onRetry;

  const _ContractCard({
    required this.contract,
    required this.onTap,
    this.onVoid,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = _statusColor(contract.status);
    final statusBg = _statusBg(contract.status);

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.grey200),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow04,
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 14),
              vertical: ResponsiveHelper.spacing(context, 10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 헤더: 이름 · 업무 + 상태 배지
                // [DU342] '무효' 글자 버튼은 카드 아래 왼쪽 행으로 옮겼다(320 · 2.0 머리 27px 넘침 · 터치 높이 · 위험색 진입).
                // 320 · 2.0 에서 배지가 이름 칸을 46px 로 좁혀 이름이 한 글자씩 세로로 쌓였다. 배지 폭(실제 글자 배율 ·
                //   스타일)과 이름 최소 폭(본문 굵은 글자 6자)을 재서, 한 줄에 같이 못 두면 배지를 이름 아래 줄로 내린다.
                LayoutBuilder(builder: (ctx, cons) {
                  final nameStyle = ResponsiveHelper.bodyStyle(ctx)
                      .copyWith(fontWeight: FontWeight.w700);
                  final badgeStyle = ResponsiveHelper.tinyStyle(ctx).copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.w600,
                  );
                  double oneLine(String text, TextStyle style) {
                    final tp = TextPainter(
                      text: TextSpan(text: text, style: DefaultTextStyle.of(ctx).style.merge(style)),
                      textDirection: Directionality.of(ctx),
                      textScaler: MediaQuery.textScalerOf(ctx),
                      maxLines: 1,
                    )..layout();
                    final width = tp.width;
                    tp.dispose();
                    return width;
                  }

                  final iconBox = Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: theme.primaryColor.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Icon(Icons.person_outline,
                        color: theme.primaryColor,
                        size: ResponsiveHelper.iconSize(ctx, 14)),
                  );
                  final iconGap = ResponsiveHelper.spacing(ctx, 8);
                  // [TEXT-LAYOUT-CONSUMER.29] 이름 · 업무는 식별 정보 — 말줄임('합성 초대 · …') 대신
                  //   구분점 뒤에서 줄을 바꾼다.
                  // joinParts → phrases — 조각 안 공백에서도 줄을 바꿀 수 있게('검수 보 / 조' 해소)
                  final name = Text(
                    TextLayout.phrases(
                        '${contract.snapshot.workerName} · ${contract.snapshot.workType}'),
                    semanticsLabel:
                        '${contract.snapshot.workerName} · ${contract.snapshot.workType}',
                    style: nameStyle,
                  );
                  // 상태 배지
                  final badgePad = ResponsiveHelper.spacing(ctx, 8);
                  final badge = Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: badgePad,
                      vertical: ResponsiveHelper.spacing(ctx, 3),
                    ),
                    decoration: BoxDecoration(
                      color: statusBg,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(contract.status.label, style: badgeStyle),
                  );
                  final badgeWidth = oneLine(contract.status.label, badgeStyle) + badgePad * 2;
                  final nameMin = oneLine('가나다라마바', nameStyle);
                  final sideBySide = !cons.hasBoundedWidth ||
                      cons.maxWidth - 26 - iconGap * 2 - badgeWidth >= nameMin;
                  if (sideBySide) {
                    return Row(
                      children: [
                        iconBox,
                        SizedBox(width: iconGap),
                        Expanded(child: name),
                        SizedBox(width: iconGap),
                        badge,
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          iconBox,
                          SizedBox(width: iconGap),
                          Expanded(child: name),
                        ],
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(ctx, 6)),
                      Padding(
                        padding: EdgeInsets.only(left: 26 + iconGap),
                        child: badge,
                      ),
                    ],
                  );
                }),

                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                const Divider(height: 1, color: AppColors.grey100),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),

                // 계약 정보 행
                Wrap(
                  spacing: ResponsiveHelper.spacing(context, 16),
                  runSpacing: ResponsiveHelper.spacing(context, 6),
                  children: [
                    _InfoChip(
                      icon: Icons.calendar_today_outlined,
                      text: _dateLabel(contract),
                    ),
                    _InfoChip(
                      icon: Icons.attach_money,
                      text:
                          '${Money.won(contract.snapshot.wage)}'
                          ' / ${contract.snapshot.wageType == 'hourly' ? '시급' : '일급'}',
                    ),
                    _InfoChip(
                      icon: contract.isLongTerm
                          ? Icons.date_range_outlined
                          : Icons.today_outlined,
                      text: contract.isLongTerm ? '장기 계약' : '단기 계약',
                    ),
                  ],
                ),

                SizedBox(height: ResponsiveHelper.spacing(context, 8)),

                // 서명 진행 인디케이터
                _SignProgressBar(contract: contract),

                // [DU342] 무효 처리 진입 — UI-1(보조 · 위험은 테두리 없는 글자 · 왼쪽), 중립색(위험색은 확인창에서만),
                //   실제 터치 높이 48. 누르면 기존 onVoid(확인창 → 무효 처리) 그대로.
                if (onVoid != null &&
                    contract.status != ContractStatus.voided) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: onVoid,
                      icon: Icon(Icons.block_outlined,
                          size: ResponsiveHelper.iconSize(context, 14),
                          color: AppColors.grey600),
                      label: Text('무효 처리',
                          style: ResponsiveHelper.smallStyle(context,
                              color: AppColors.textSecondary)),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.symmetric(
                          horizontal: ResponsiveHelper.spacing(context, 4),
                        ),
                        minimumSize: const Size(48, 48),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        foregroundColor: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],

                // [V-001] voidFailedAppIds 경고 배너 — 앱 취소 실패 시 재처리 유도
                if (contract.hasVoidFailedApps) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  Container(
                    width: double.infinity,
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 10),
                      vertical: ResponsiveHelper.spacing(context, 8),
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.warningBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                          color: AppColors.warning.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            size: ResponsiveHelper.iconSize(context, 16),
                            color: AppColors.warningDark),
                        SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                        Expanded(
                          child: Text(
                            '지원서 ${contract.voidFailedAppIds.length}건 취소 실패 — 재처리 필요',
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.warningDark),
                          ),
                        ),
                        if (onRetry != null)
                          TextButton(
                            onPressed: onRetry,
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.symmetric(
                                horizontal:
                                    ResponsiveHelper.spacing(context, 8),
                                vertical: ResponsiveHelper.spacing(context, 2),
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text('재처리',
                                style: ResponsiveHelper.tinyStyle(context,
                                        color: AppColors.brand)
                                    .copyWith(fontWeight: FontWeight.w700)),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _dateLabel(EmploymentContractModel c) {
    if (c.isLongTerm) {
      // 장기: rangeStart ~ rangeEnd (snapshot에 없으면 createdAt 기준)
      return FormatHelper.formatDateDot(c.createdAt);
    }
    if (c.slots.isNotEmpty) {
      // isNotEmpty 가드 내부 — .first/.last 안전
      final first = c.slots.first.workDate;
      final last = c.slots.last.workDate;
      return first == last ? first : '$first ~ $last';
    }
    return FormatHelper.formatDateDot(c.createdAt);
  }

  // 상태 색은 `ContractStatusVisual.badgeColors` 가 소유한다.
  //   같은 사건을 지난 계약 화면군과 다른 색으로 말하고 있었다
  //   (`pending_worker`: 여기 파랑 / 거기 주황). 라벨처럼 색도 한 곳에서 온다.
  Color _statusColor(ContractStatus s) => s.badgeColors.fg;

  Color _statusBg(ContractStatus s) => s.badgeColors.bg;
}

// ─── 서명 진행 표시 (한 줄) ──────────────────────────────────────

class _SignProgressBar extends StatelessWidget {
  final EmploymentContractModel contract;
  const _SignProgressBar({required this.contract});

  String _shortDate(DateTime d) =>
      FormatHelper.formatDateDot(d).substring(5); // "MM.dd"

  @override
  Widget build(BuildContext context) {
    // 서명 **여부**는 서명한 시각이 말한다 — URL 이 아니다.
    //
    //   예전에는 `employerSignatureUrl != null` 로 판정했다. 그런데 레거시
    //   토큰 이관이 그 필드를 **지우므로**, 이관이 끝난 계약은 멀쩡히 서명돼
    //   있는데도 이 막대가 "미서명"으로 보였다(DEV QA 계약에서 실제로 그 상태).
    //   Stage C 의 신규 계약도 URL 을 아예 받지 않는다.
    final employerDone = contract.employerSignedAt != null ||
        contract.hasEmployerSignature;
    final workerDone = contract.workerSignedAt != null ||
        contract.hasWorkerSignature;
    // [DU342] 아이콘: 서명 success · 미서명 grey400(1.88) → grey600. 글자: 서명 success → successDark · 미서명 → textTertiary.
    final employerColor = employerDone ? AppColors.success : AppColors.grey600;
    final workerColor = workerDone ? AppColors.success : AppColors.grey600;
    final employerText = employerDone ? AppColors.successDark : AppColors.textTertiary;
    final workerText = workerDone ? AppColors.successDark : AppColors.textTertiary;

    // [TEXT-LAYOUT-CONSUMER.29] 기기 320dp·1.3 / 392dp·2.0 에서 두 서명 상태가 한 줄을 넘쳐
    //   'RIGHT OVERFLOWED' 가 났다. 들어가면 한 줄(사이 연결선), 아니면 사업주·근무자 두 줄로 쌓는다.
    Widget unit(bool done, Color color, Color textColor, String label, DateTime? at) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(done ? Icons.check_circle : Icons.radio_button_unchecked,
                color: color, size: ResponsiveHelper.iconSize(context, 14)),
            SizedBox(width: ResponsiveHelper.spacing(context, 3)),
            Text(label, softWrap: false,
                style: ResponsiveHelper.tinyStyle(context, color: textColor)),
            if (done && at != null) ...[
              SizedBox(width: ResponsiveHelper.spacing(context, 3)),
              Text(_shortDate(at), softWrap: false,
                  style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary)),
            ],
          ],
        );
    return LayoutBuilder(builder: (context, c) {
      if (!TextLayout.fits(context, c.maxWidth, _rowMinWidth)) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            unit(employerDone, employerColor, employerText, '사업주 서명', contract.employerSignedAt),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            unit(workerDone, workerColor, workerText, '근무자 서명', contract.workerSignedAt),
          ],
        );
      }
      return _row(context, employerDone, workerDone, employerColor, workerColor, employerText, workerText);
    });
  }

  /// 두 상태(아이콘·이름·날짜) + 최소 연결선이 한 줄에 드는 폭(글자 배율 1.0 기준).
  static const double _rowMinWidth = 280;

  Widget _row(BuildContext context, bool employerDone, bool workerDone,
      Color employerColor, Color workerColor, Color employerText, Color workerText) {
    return Row(
      children: [
        Icon(
          employerDone ? Icons.check_circle : Icons.radio_button_unchecked,
          color: employerColor,
          size: ResponsiveHelper.iconSize(context, 14),
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 3)),
        Text(
          '사업주 서명',
          style: ResponsiveHelper.tinyStyle(context, color: employerText),
        ),
        if (employerDone && contract.employerSignedAt != null) ...[
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Text(
            _shortDate(contract.employerSignedAt!),
            style:
                ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
          ),
        ],
        Expanded(
          child: Container(
            height: 2,
            margin: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 8)),
            color: employerDone ? AppColors.success : AppColors.grey200,
          ),
        ),
        Icon(
          workerDone ? Icons.check_circle : Icons.radio_button_unchecked,
          color: workerColor,
          size: ResponsiveHelper.iconSize(context, 14),
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 3)),
        Text(
          '근무자 서명',
          style: ResponsiveHelper.tinyStyle(context, color: workerText),
        ),
        if (workerDone && contract.workerSignedAt != null) ...[
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Text(
            _shortDate(contract.workerSignedAt!),
            style:
                ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
          ),
        ],
      ],
    );
  }
}

// ─── 정보 칩 ─────────────────────────────────────────────────────

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String text;
  const _InfoChip({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon,
            size: ResponsiveHelper.iconSize(context, 13),
            color: AppColors.grey500),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        Text(text,
            style:
                ResponsiveHelper.tinyStyle(context, color: AppColors.grey600)),
      ],
    );
  }
}

// ─── 미발송 탭 — 지원서 카드 ──────────────────────────────────────

class _UnsentAppCard extends StatelessWidget {
  final ApplicationModel app;
  final VoidCallback? onTap;
  const _UnsentAppCard({required this.app, this.onTap});

  @override
  Widget build(BuildContext context) {
    final name =
        app.applicantName?.isNotEmpty == true ? app.applicantName! : '이름 미상';

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.grey200),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow04,
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 14),
              vertical: ResponsiveHelper.spacing(context, 12),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.assignment_late_outlined,
                      color: AppColors.warningDark, // [DU342] warning → warningDark
                      size: ResponsiveHelper.iconSize(context, 18)),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // [TEXT-LAYOUT-CONSUMER.29] 계약 카드와 같은 규칙 — 말줄임 없이 구분점 뒤 줄바꿈.
                      // joinParts → phrases(계약 카드와 같은 규칙)
                      Text(
                        TextLayout.phrases('$name · ${app.selectedWorkType}'),
                        semanticsLabel: '$name · ${app.selectedWorkType}',
                        style: ResponsiveHelper.bodyStyle(context)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(context, 3)),
                      Text(
                        FormatHelper.formatDateDot(app.workDate),
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.textSecondary), // [DU342] grey500(2.68) → textSecondary
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 8),
                    vertical: ResponsiveHelper.spacing(context, 3),
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '미발송',
                    style: ResponsiveHelper.tinyStyle(context).copyWith(
                        color: AppColors.warningDark,
                        fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
