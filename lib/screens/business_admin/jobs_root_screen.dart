import 'dart:async';
// lib/screens/business_admin/jobs_root_screen.dart
//
// 공고 Root — 5-tab Bottom Nav의 "공고" 탭 (PHASE 4B)
//
// 역할: TO 생성 / 조회 / 수정 / 마감 / 종료 공고 관리
//
// [설계 원칙]
//   - WorkforceListView 기반 (목록↔캘린더 toggle 없음 — 캘린더는 인력 Root 담당)
//   - 화이트 헤더: 제목 + 필터 + 공고 등록
//   - 사업장 scope chip: 단일 → 이름 표시, 복수 → "전체 사업장"
//   - WorkforceController 전용 인스턴스 — WorkforceRootScreen과 state 격리
//   - FCM listener + lifecycle refresh 독립 운영
//
//   JobsRootScreen.WorkforceController ≠ WorkforceRootScreen.WorkforceController
//   이유: controller._selectedBusiness 등 UI 필터 state 포함 → 공유 시 state leakage
//   data level(FirestoreService)은 공유 가능. UI state는 각 Root 독립.
//
//   WorkforceController.load()가 managedBusinessIds 전체 TO를 aggregate 로드.
//   scope chip은 로드된 items에서 businessName을 파생.
//   SubAdmin: effectiveBusinessId 고정, subAdminBusinessNames에서 이름 표시.
//
//   FCMService 리스너로 push 수신 시 자동 reload.
//   lifecycle resume 시 2분 쿨다운 후 reload.
//   인력 Root와 별도로 각자 refresh — shared controller 없음.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../api/alfit_api.dart';
import '../../controllers/workforce_controller.dart';
import '../../providers/user_provider.dart';
import '../../permissions/admin_permissions.dart';
import '../../services/fcm_service.dart';
import '../../models/core/contract_template_model.dart';
import '../../services/business_posting_readiness.dart';
import '../../services/firestore_service.dart';
import '../../services/posting_quota_summary.dart';
import '../../widgets/admin/posting_quota_summary_bar.dart';
import '../../theme/app_colors.dart';
import '../../widgets/common/app_empty_state.dart';
import '../../widgets/common/common_widgets.dart';
import '../../utils/admin_business_scope_label.dart';
import '../../utils/admin_tab_switcher.dart';
import '../../utils/navigation_helper.dart';
import '../../utils/perf_log.dart';
import 'admin_home_reads.dart';
import 'to_management/create_to_screen.dart';
import 'workforce_management/workforce_list_view.dart';
import '../../time/time.dart';

class JobsRootScreen extends StatefulWidget {
  /// [POSTING-V2-03A.1] 알림에서 지정한 공고 — standalone 진입(SUPER_ADMIN,
  /// Shell 미활성 fallback)에서 target을 전달받는 경로.
  /// Shell 탭 진입은 AdminTabSwitcher.switchToJobsWithTarget이 담당한다.
  final String? initialTargetToId;

  /// [POSTING-V2-03O.1] Shell이 소유하는 공유 controller.
  ///
  /// null이면 이 화면이 standalone(알림 fallback, SUPER_ADMIN 직접 진입)이라
  /// 자기 인스턴스를 만들고 직접 정리한다. Shell 경로에서는 항상 주입된다.
  final WorkforceController? postingController;

  const JobsRootScreen({
    super.key,
    this.initialTargetToId,
    this.postingController,
  });

  @override
  State<JobsRootScreen> createState() => _JobsRootScreenState();
}

class _JobsRootScreenState extends State<JobsRootScreen>
    with WidgetsBindingObserver {
  /// [POSTING-V2-03O.1] 공유 controller. Shell이 줬으면 그것을 쓰고,
  ///   standalone 진입에서만 자체 인스턴스를 만든다.
  late final WorkforceController _controller =
      widget.postingController ?? WorkforceController();

  /// 자체 생성한 경우에만 dispose한다 — 공유 인스턴스는 Shell이 정리한다.
  bool get _ownsController => widget.postingController == null;

  DateTime? _lastResumedAt;
  late final VoidCallback _fcmRefreshCallback;

  // Cross-tab invalidation
  int _lastSeenRevision = 0;

  /// [POSTING-V2-03A.1] 알림이 지정한 공고 — WorkforceListView에 1회성으로 전달.
  String? _targetToId;
  /// [SA-AUDIT.49] 준비 상태를 물을 때 읽은 사업장이 모두 운영 중지·종료인가(null = 모름).
  ///   그때는 '준비가 끝나지 않았어요'가 아니라 운영 중지를 말한다 — 준비 단계는 관리자가 풀 수 없다.
  String? _closedTitle;

  /// [R7-P4.4E.3B.2] 권한이 허용으로 확인된 뒤 준비 상태를 **한 번** 묻는다.
  bool _readinessRequested = false;

  late final void Function(String toId) _onJobsTarget;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _targetToId = widget.initialTargetToId;
    // 공고 탭 첫 진입 — 첫 내용 = 공고 목록 · 완료 = 목록 + 준비 상태 + 한도 요약.
    _perfJobs = PerfScreen.begin('PERF_TAB', 'jobs');
    if (_perfJobs != null) FirstPostingReadinessStore.current.addListener(_perfJobsCheck);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _controller.load(context);
      _perfJobsCheck();
      // [POSTING-QUOTA-45] 이미 읽혀 있던 공유 controller 면 읽기 끝 신호가 오지 않는다.
      if (!_controller.isLoading) _ensureQuota();
      // [R7-P4.4E.3B.2] 준비 상태 조회는 **권한이 허용으로 확인된 뒤** build
      //   에서 건다. 공고를 관리할 수 없는 사람 때문에 고용주 날인 조회를
      //   부르지 않기 위해서다(초기엔 권한이 아직 모름일 수 있다).
    });

    // [POSTING-V2-03A.1] 알림 → Jobs 탭 target 수신.
    //   filter를 바꾸지 않는다 — 목록이 target을 1회 보여주고 끝난다.
    _onJobsTarget = (toId) {
      if (!mounted) return;
      setState(() => _targetToId = toId);
    };
    AdminTabSwitcher.instance.registerJobsTargetHandler(_onJobsTarget);

    // Home 인력 블록 → Jobs 탭 intent 핸들러 등록
    // businessId가 제공되면 business filter를 교체하고, 없으면 기존 filter를 유지.
    // dateRange는 항상 intent로 덮어쓴다.
    AdminTabSwitcher.instance.registerJobsNavHandler(
      ({required DateTimeRange dateRange, String? businessId}) {
        if (!mounted) return;
        if (businessId != null) _controller.setBusinessIdFilter(businessId);
        _controller.setDateRangeFilter(dateRange);
      },
    );

    _fcmRefreshCallback = () {
      if (mounted) _controller.reload(context);
    };
    FCMService().addAdminRefreshListener(_fcmRefreshCallback);

    // Cross-tab invalidation: Workforce 탭에서 지원/근태 변경 → 이 controller도 갱신
    _lastSeenRevision = WorkforceController.dataRevision.value;
    WorkforceController.dataRevision.addListener(_onDataRevisionChanged);

    _controller.addListener(_onControllerChanged);
  }

  /// [POSTING-QUOTA-45] 목록을 다시 읽기 **시작할 때** 한도 요약도 함께 읽는다.
  ///
  ///   등록·공개·종료·삭제·FCM·복귀는 모두 목록 다시 읽기로 이어진다. 변경은 그 전에 이미
  ///   서버에 커밋됐으므로 목록을 기다리지 않고 나란히 묻는다(끝난 뒤에 붙이면 응답이 늦을 때
  ///   대기가 두 배였다 — 기기에서 연결 시간 초과 2분 + 2분).
  ///   서브관리자는 이번 읽기에서 범위가 바뀔 수 있어 끝날 때 한 번 더 맞춘다(같은 집합이면 묻지 않는다).
  ///   탭을 오가기만 하면 목록을 다시 읽지 않으므로 요약도 다시 묻지 않는다.
  bool _wasLoading = false;

  // ── 공고 탭 계측(ALFIT_PERF 빌드에서만 · 꺼지면 null) ──
  PerfScreen? _perfJobs;
  bool _perfQuotaDone = false;
  void _perfJobsCheck() {
    final p = _perfJobs;
    if (p == null) return;
    final listReady = _controller.hasLoadedOnce && !_controller.isLoading;
    final rs = FirstPostingReadinessStore.current.value.status;
    final readyDone = rs == FirstPostingReadinessStatus.resolved || rs == FirstPostingReadinessStatus.failed;
    if (listReady) p.first();
    if (listReady && readyDone && _perfQuotaDone) {
      p.done();
      _perfJobs = null;
      FirstPostingReadinessStore.current.removeListener(_perfJobsCheck);
    }
  }

  void _onControllerChanged() {
    _perfJobsCheck();
    final loading = _controller.isLoading;
    if (!_wasLoading && loading) _ensureQuota(force: true);
    if (_wasLoading && !loading) _ensureQuota();
    _wasLoading = loading;
  }

  /// 한도 요약을 물을 사업장. 서브관리자는 공고 권한이 확인된 배정만(목록 범위와 같다),
  ///   아직 그 범위를 모르면 묻지 않는다. SUPER_ADMIN 은 전체 사업장을 보므로 묻지 않는다.
  List<String> _quotaBusinessIds(UserProvider up) {
    // [R6 J24] 역할·범위는 권한 장치 하나로 — 슈퍼관리자·불러오기 전 = 묻지 않음 · 사장 = 관리 목록(앱 힌트).
    final perms = AdminPermissions.fromUserProvider(up);
    if (perms.isSubAdmin) return _controller.requestedScope ?? const [];
    return perms.isOwner ? perms.facts.ownedIds : const [];
  }

  void _ensureQuota({bool force = false}) {
    if (!mounted) return;
    final up = context.read<UserProvider>();
    final uid = up.currentUser?.uid;
    if (uid == null) {
      PostingQuotaStore.reset();
      return;
    }
    final q = PostingQuotaStore.ensure(uid: uid, businessIds: _quotaBusinessIds(up), force: force);
    if (_perfJobs != null) {
      unawaited(Future<void>.value(q).whenComplete(() {
        _perfQuotaDone = true;
        _perfJobsCheck();
      }));
    } else {
      unawaited(q);
    }
  }

  void _onDataRevisionChanged() {
    final rev = WorkforceController.dataRevision.value;
    if (rev <= _lastSeenRevision) return;
    _lastSeenRevision = rev;
    // [POSTING-V2-02B.2] 이 탭에서 일어난 mutation은 이미 local refresh를 끝냈다
    if (WorkforceController.lastMutationOrigin == AdminMutationOrigin.jobs) {
      return;
    }
    // [POSTING-V2-03O.1] 로딩 중이라고 caller가 먼저 버리지 않는다.
    //   진행 중인 load는 이 mutation보다 앞선 데이터를 들고 있을 수 있다.
    //   controller가 pending으로 접어 현재 사이클 뒤에 한 번 더 돈다.
    if (!mounted) return;
    // load(): revision 재증가 없음 → 무한루프 차단
    _controller.load(context);
  }

  @override
  void dispose() {
    // Jobs 탭 intent 핸들러 해제 — Shell 해제와 별도로 관리
    AdminTabSwitcher.instance.unregisterJobsNavHandler();
    // [POSTING-V2-03A.1] 자기가 등록한 핸들러일 때만 해제 —
    //   standalone 인스턴스가 Shell의 등록을 지우지 않게 한다.
    AdminTabSwitcher.instance.unregisterJobsTargetHandler(_onJobsTarget);
    WorkforceController.dataRevision.removeListener(_onDataRevisionChanged);
    _controller.removeListener(_onControllerChanged);
    FirstPostingReadinessStore.current.removeListener(_perfJobsCheck);
    FCMService().removeAdminRefreshListener(_fcmRefreshCallback);
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final now = AppClock.now();
      final last = _lastResumedAt;
      if (last != null && now.difference(last) < const Duration(minutes: 2)) {
        return;
      }
      _lastResumedAt = now;
      if (!mounted) return;
      // [R7-P4.4E.2A] 복귀하면 준비 상태도 다시 묻는다 — 그 사이 다른 기기나
      //   다른 관리자가 템플릿·날인을 바꿨을 수 있다. 이미 아는 값은 그대로
      //   두고 갱신하므로 화면이 깜빡이지 않는다.
      unawaited(_ensureReadiness(force: true));
      // [POSTING-V2-03B.1] 복귀 시 접근 상태를 먼저 맞춘다.
      //   다른 관리자·다른 기기가 바꾼 배정과 비선택 사업장 권한은
      //   realtime listener가 없어 이 지점에서만 따라잡을 수 있다.
      //   access → data 순서를 지켜야 stale scope로 서버를 부르지 않는다.
      //   동시 호출은 provider가 하나로 합친다.
      final up = context.read<UserProvider>();
      if (up.isSubAdmin) {
        up.refreshSubAdminAccessState().whenComplete(() {
          if (mounted) _controller.reload(context);
        });
      } else {
        _controller.reload(context);
      }
    }
  }


  /// [R7-P4.4E.2A] 이 계정·이 사업장 집합의 준비 상태를 확보한다.
  ///
  ///   판정 자체는 `FirstPostingReadinessResolver` 한 곳에서만 한다 —
  ///   여기서 다시 세지 않는다. 이 메서드가 하는 일은 **입력을 모아 주는 것**
  ///   뿐이다(어느 사업장을 볼 것인가 · 호출자 날인이 있는가).
  Future<void> _ensureReadiness({bool force = false}) async {
    final up = context.read<UserProvider>();
    final uid = up.currentUser?.uid;
    if (uid == null) {
      FirstPostingReadinessStore.reset();
      return;
    }

    final ids = AdminPermissions.fromUserProvider(up).focusScopeIds; // [R6 J24] 서브관리자 = 선택 사업장 · 사장 = 관리 목록
    final scopeKey = FirstPostingReadinessStore.scopeKeyOf(ids);
    final reads = AdminHomeReads.of(FirestoreService());

    await FirstPostingReadinessStore.ensureLoaded(
      uid: uid,
      scopeKey: scopeKey,
      force: force,
      resolve: () async {
        final businesses = await reads.businessesByIds(ids);
        // [J10 · R6-C2] 승인 사업장의 업무 유형을 읽기 묶음 1회로 미리 받는다 — 준비 판정의 getBusinessWorkTypes 가
        //   같은 인자의 결과를 한 번 꺼내고, 없으면(구 서버 · 실패 · 상한 초과) 기존 직접 읽기. 판정이 끝나면 버린다.
        final api = AlfitApi.instance;
        final wtItems = [
          for (final b in businesses)
            if (b.isApproved) api.posting.workTypesViewItem(BusinessFirestore.workTypesViewParams(b.id)),
        ];
        final wtPrefetch = wtItems.isEmpty ? null : api.readBundle.prefetch(wtItems, perfCall: 'workTypesView/readBundle');
        try {
          final result = await FirstPostingReadinessResolver.resolve(
            businesses: businesses,
            postingReadiness: reads.postingReadiness,
            contractTemplates: reads.contractTemplates,
            selectableForNewContract: (list) =>
                ContractTemplateModel.selectableForNewContract(
                        list.cast<ContractTemplateModel>())
                    .isNotEmpty,
            callerHasSeal: up.currentUser?.sealBase64?.isNotEmpty ?? false,
          );
          return result.readiness;
        } finally {
          wtPrefetch?.release();
        }
      },
    );
    // [SA-AUDIT.49] 준비가 덜 됐다고 나올 때만 사업장 상태를 따로 본다 — 저장소는 홈이 먼저 채웠을 수
    //   있어 위 resolve 가 불리지 않는다. 모두 운영 중지·종료면 준비 단계 대신 그 사실을 말한다.
    final snap = FirstPostingReadinessStore.current.value;
    if (!mounted || !snap.isResolved || (snap.value?.allReady ?? true)) return;
    try {
      final businesses = await reads.businessesByIds(ids);
      final allClosed = businesses.isNotEmpty && businesses.every((b) => b.isDeactivated);
      final title = !allClosed
          ? null
          : (businesses.every((b) => b.isClosedByOwner) ? '운영을 종료한 사업장이에요' : '운영이 중지된 사업장이에요');
      if (mounted && title != _closedTitle) setState(() => _closedTitle = title);
    } catch (e) { // err-ok: J14 운영 상태는 준비 안내 위 제목(선택 필드)만 — 실패 시 직전 제목 유지 · 준비 안내(따로 성공한 읽기) 그대로 · 등록은 서버가 운영 중지를 거절
      debugPrint('⚠️ 사업장 운영 상태 확인 실패 — 준비 안내를 그대로 둔다: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _scale(context);

    // [R7-P4.4E.3B.2] 권한을 **먼저** 본다.
    //
    //   예전에는 준비 상태부터 계산하고 권한은 `+` 버튼에서만 봤다. 그래서
    //   공고 관리 권한이 없는 하위관리자가 이 탭을 열면, 고용주 날인을 읽을
    //   수 없어 `sealUnknown` → `allReady=false` → **"아직 공고를 등록할
    //   준비가 끝나지 않았어요"** 가 떴다. 그 사람의 진실은 준비 미완료가
    //   아니라 **권한 없음**이다. 준비는 그 사업장의 사실이고, 권한은 보는
    //   사람의 사실이다 — 둘을 같은 문장으로 말하면 안 된다.
    //
    //   공고 목록 자체도 서버가 `canManageTo` 를 요구한다
    //   (`srvAssertToAuthority`). 읽을 수 없는 사람에게 read-only 목록을
    //   클라이언트에서 새로 만들지 않는다.
    //
    //   `select` 라 권한이 회수되면 여기까지 닿는다 — 이전 목록·준비 화면·
    //   `+` 가 남아 있지 않다.
    // [R6 J22] 공고 탭 = 배정 중 하나라도(checkAny · 셸 탭과 같은 판정) · 불러오기 전 = 모름(자리 유지 · 거부 아님).
    final toPermission = context.select<UserProvider, PermissionCheck>(
        (p) => AdminPermissions.fromUserProvider(p).checkAny(Perm.manageTo));

    if (toPermission.hidesAffordance) {
      return _JobsPermissionSurface(
        icon: Icons.lock_outline,
        title: '접근 권한이 없습니다',
        subtitle: '공고 관리 권한이 있는 관리자에게 문의하세요.',
      );
    }
    if (toPermission.isPending) {
      // 모름·확인 실패를 "권한 없음" 으로도, 준비 미완료로도 말하지 않는다.
      return _JobsPermissionSurface(
        icon: Icons.error_outline,
        title: '권한을 확인하지 못했습니다',
        subtitle: '권한이 없다는 뜻이 아닙니다.',
      );
    }

    // 허용이 확인된 뒤에만 준비 상태를 묻는다 — 공고를 관리할 수 없는
    // 사람 때문에 고용주 날인 조회를 부르지 않는다.
    if (!_readinessRequested) {
      _readinessRequested = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_ensureReadiness());
      });
    }

    return Scaffold(
      backgroundColor: AppColors.grey50,
      body: SafeArea(
        bottom: false,
        child: ChangeNotifierProvider.value(
          value: _controller,
          child: ValueListenableBuilder<FirstPostingReadinessSnapshot>(
            valueListenable: FirstPostingReadinessStore.current,
            builder: (ctx, snap, _) {
              // [R7-P4.4E.2A] 모름을 준비 완료처럼 그리지 않는다.
              //
              //   모른다(idle/loading/failed)와 준비가 덜 됐다(setup)와
              //   준비됐는데 공고가 0건이다는 **사용자가 할 일이 전부 다르다.**
              //   예전에는 셋을 모두 '등록된 공고가 없습니다 + 새 공고 등록'
              //   으로 그렸다 — 아직 아무것도 모르는 채 행동을 권한 것이다.
              // [PERF-L16] 다시 세는 동안(loading)에도 **같은 계정·같은 사업장 집합의 이전 값**이 있으면
              //   그 값으로 그린다. 저장소는 loading 중에도 그 값을 들고 있다(scope 가 같을 때만 —
              //   `ensureLoaded`). 예전에는 이 화면이 resolved 만 보았기 때문에, 앱 복귀의
              //   `_ensureReadiness(force: true)` 한 번에 목록이 트리에서 빠졌다가 다시 만들어져
              //   펼침·스크롤·마감 탭 페이지가 처음으로 돌아갔다(위 복귀 주석의 "깜빡이지 않는다" 와 반대).
              //   첫 판정 전(idle)·실패(failed)·이전 값 없는 loading 은 예전처럼 '모름' 화면이다.
              final r = snap.displayValue;
              final setupRequired = r != null && !r.allReady;
              final unknown = r == null;
              // [DU231 F4] 큰 글자·낮은 화면에서는 범위·한도 요약을 고정 머리에서 빼 목록 맨 앞 카드로 옮긴다.
              //   준비 미완료·모름 화면에는 목록이 없으므로 지금처럼 머리에 둔다.
              final infoScrolls = !setupRequired && !unknown && _jobsInfoScrolls(ctx);
              return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 헤더: 제목 + 필터 + 공고등록 + scope chip
              // Consumer<WorkforceController>가 내부에서 context를 해석 — provider scope 안
              _buildHeader(ctx, s, setupRequired || unknown, infoInHeader: !infoScrolls),
              Expanded(
                child: unknown
                    ? _JobsReadinessUnknownView(snapshot: snap, scale: s)
                    : (setupRequired
                        ? (_closedTitle != null
                            ? AppEmptyState(
                                icon: Icons.storefront_outlined,
                                title: _closedTitle!,
                                subtitle: '새 공고를 등록할 수 없어요.',
                                subtitleColor: AppColors.textSecondary, //
                              )
                            : _JobsSetupRequiredView(
                            readiness: r,
                            scale: s,
                            // [R7-ONBOARDING.1] 하위관리자는 홈으로 보내지
                            //   않는다 — 홈에는 그 체크리스트가 없다.
                            isSubAdmin: ctx
                                .read<UserProvider>()
                                .currentUser
                                ?.isSubAdmin ==
                                true,
                          ))
                        : WorkforceListView(
                            targetToId: _targetToId,
                            summaryHeader: infoScrolls ? _buildSummaryCard(ctx, s) : null,
                          )),
              ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // 헤더 — white base, Home 디자인 언어 통일
  // ─────────────────────────────────────────────────────────────
  /// [R7-P4.4E.2] **빌더의 context 를 받는다.**
  ///   이 헤더는 ValueListenableBuilder 콜백 안에서 만들어진다. State 의
  ///   context 로 select 를 하면 그 element 는 지금 build 중이 아니라서
  ///   provider 가 assert 로 막는다(실기기에서 공고 탭이 빨간 화면이 됐다).
  ///   구독 자체는 그대로 유지한다 — 권한이 회수되면 버튼이 사라져야 한다.
  Widget _buildHeader(BuildContext context, double s, bool setupRequired, {bool infoInHeader = true}) {
    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(20 * s, 12 * s, 12 * s, 10 * s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 타이틀 행
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '공고',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                  letterSpacing: -0.5,
                ),
              ),
              const Spacer(),
              // 필터 버튼 — controller 상태 반응 (Consumer로 scope 안에서 안전하게 읽기)
              Consumer<WorkforceController>(
                builder: (ctx, controller, _) => _JobsFilterButton(
                  hasFilters: controller.hasActiveFilters,
                  filterCount: controller.activeFilterCount,
                  onTap: controller.requestShowFilter,
                  scale: s,
                ),
              ),
              SizedBox(width: 2 * s),
              // 공고 등록 CTA — SubAdmin은 canManageTo 권한 있을 때만 표시
              // 서버 게이트(callableCreateTO canManageTo 검증)와 동기화
              // [CROSS-DOMAIN-R5.1F.1] read가 아니라 구독이다.
              //   탭 루트는 Shell의 const child라 Shell이 다시 그려져도 여기까지
              //   오지 않는다. read로 읽으면 권한이 회수돼도 이 버튼이 남는다.
              // [CROSS-DOMAIN-R5.1F.5] bool이 아니라 4상태를 구독한다 —
              //   허용 값은 그대로인데 전송 상태만 나빠진 전이(verified→error)도
              //   선택값을 바꾸므로 여기까지 닿는다. allowed만 통과시킨다.
              // 준비가 끝나지 않았으면 이 버튼을 **없앤다.**
              //   disabled 로 두면 왜 안 되는지 말하지 못하고, 같은 화면에 이미
              //   '준비 단계 보기' 가 있으므로 두 번째 recovery 를 겹치지 않는다.
              //   readiness 를 아직 모르면(null) 지금 동작을 바꾸지 않는다.
              if (context.select<UserProvider, PermissionCheck>(
                          (p) => AdminPermissions.fromUserProvider(p).checkAny(Perm.manageTo)) ==
                          PermissionCheck.allowed &&
                  !setupRequired)
                _JobsCreateButton(
                  scale: s,
                  onTap: () {
                    if (!mounted) return;
                    // SUB_ADMIN: effectiveBusinessId 상속.
                    // OWNER: null → 기존 flow(ready-first) 유지.
                    final up = context.read<UserProvider>();
                    final initBizId = up.isSubAdmin ? up.effectiveBusinessId : null;
                    NavigationHelper.push<bool>(
                      context,
                      destination: AdminCreateTOScreen(initialBusinessId: initBizId),
                      useRootNavigator: true,
                      // onChanged는 result == true(생성 성공)일 때만 호출된다
                      onChanged: () {
                        if (!mounted) return;
                        _controller.reload(context);
                        // [POSTING-V2-02B.2] 새 공고는 Home의 인력 현황과
                        //   첫 공고 준비 카드에 모두 영향을 준다.
                        WorkforceController.notifyDataChanged(
                          origin: AdminMutationOrigin.jobs,
                        );
                      },
                    );
                  },
                ),
            ],
          ),
          // [BUNDLE1 · 다중 사업장] 적용 중인 필터를 글자로 — 배지 '1' 만으로는 어떤 필터인지 몰랐다(홈 공고 현황에서
          //   들어오면 게시 상태·사업장이 걸린다). 사업장 필터가 없으면 '전체 사업장' 범위임을 같이 말한다.
          Consumer<WorkforceController>(builder: (ctx, controller, _) {
            if (!controller.hasActiveFilters) return const SizedBox.shrink();
            final labels = controller.activeFilterLabels();
            final multi = controller.items.map((g) => g.businessId).toSet().length > 1 ||
                (controller.requestedScope?.length ?? 0) > 1;
            final text = [
              '필터 ${labels.join(' · ')}',
              if (controller.selectedBusinessId == null && multi) '전체 사업장',
            ].join(' · ');
            return Padding(
              key: const ValueKey('jobs-active-filter-line'),
              padding: EdgeInsets.only(top: 4 * s, right: 8 * s),
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(text,
                      style: TextStyle(fontSize: 14, color: AppColors.textSecondary, height: 1.3)),
                  TextButton(
                    onPressed: controller.clearFilters,
                    style: TextButton.styleFrom(
                        minimumSize: const Size(48, 40), padding: const EdgeInsets.symmetric(horizontal: 8)),
                    child: const Text('필터 해제'),
                  ),
                ],
              ),
            );
          }),
          if (infoInHeader) ..._headerInfo(context, s, setupRequired),
        ],
      ),
    );
  }

  /// [DU231 F4] 머리의 범위·한도 요약 — 머리([_buildHeader])와 목록 맨 앞 카드([_buildSummaryCard])가 같은 것을 쓴다.
  List<Widget> _headerInfo(BuildContext context, double s, bool setupRequired) {
    return [
          // 사업장 scope chip — items 0건·로딩 완료 후에도 표시 (knownBusinessNames 캐시 사용)
          //
          // [POSTING-V2-03P.1] isLoading 가드를 두지 않는다. scope label은
          //   knownBusinessNames 캐시에서 만들어지므로 refresh 중에도 이미 알고
          //   있는 값이다. 가드가 있으면 새로고침할 때마다 헤더의 사업장 줄이
          //   통째로 사라졌다가 되돌아오면서 아래 내용이 위아래로 흔들렸다.
          //   아직 이름을 모르는 사업장은 label 자체가 id fallback으로 잠깐
          //   달라질 수 있는데, 그 작은 text 변화를 없애려고 preload를 넣지는
          //   않는다 — 추가 read를 만들 만한 문제가 아니다.
          Consumer<WorkforceController>(
            builder: (ctx, controller, _) {
              final up = ctx.read<UserProvider>();
              final label = _computeScopeLabel(controller, up);
              if (label.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: EdgeInsets.only(top: 5 * s),
                child: Row(
                  children: [
                    Icon(
                      Icons.business_outlined,
                      size: 12 * s,
                      color: AppColors.grey500,
                    ),
                    SizedBox(width: 4 * s),
                    Flexible(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.grey500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          // [POSTING-QUOTA-45] 한도 요약 — 준비가 끝나 등록 버튼이 있는 상태에서만.
          if (!setupRequired)
            Consumer<WorkforceController>(
              builder: (ctx, controller, _) => ValueListenableBuilder<PostingQuotaSnapshot>(
                valueListenable: PostingQuotaStore.current,
                builder: (ctx, snap, _) {
                  final up = ctx.read<UserProvider>();
                  final names = <String, String>{
                    ...up.subAdminBusinessNames,
                    for (final g in controller.items)
                      if (g.businessId.isNotEmpty) g.businessId: g.businessName,
                  };
                  // 다른 계정의 값은 그리지 않는다(로그아웃 뒤 첫 프레임 등).
                  final mine = snap.key.startsWith('${up.currentUser?.uid}|');
                  return PostingQuotaSummaryBar(
                    snapshot: mine ? snap : const PostingQuotaSnapshot.idle(),
                    selectedBusinessId: controller.selectedBusinessId,
                    businessNameOf: (id) => names[id] ?? '사업장',
                    onRetry: () => _ensureQuota(force: true),
                    onShowActivePostings: controller.requestShowActiveTab,
                  );
                },
              ),
            ),
    ];
  }

  /// [DU231 F4] 큰 글자·낮은 화면에서 목록 맨 앞에 두는 요약 카드 — 내용·문구·순서는 머리와 같다(흰 바탕 유지).
  Widget _buildSummaryCard(BuildContext context, double s) {
    return Container(
      decoration: CommonWidgets.compactCardDecoration(),
      padding: EdgeInsets.fromLTRB(14 * s, 4 * s, 4 * s, 10 * s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _headerInfo(context, s, false),
      ),
    );
  }

  /// 사업장 scope label 계산 — [POSTING-V2-02F.1] 공용 resolver에 위임.
  ///
  /// 범위 판정은 businessIds만 본다. effectiveBusinessId(Home context)나
  /// 로드된 공고의 사업장 분포로 범위를 말하지 않는다.
  /// 근무 탭(WorkforceRootScreen)도 같은 resolver를 쓴다 — 같은 데이터 범위를
  /// 두 화면이 다르게 설명하지 않도록.
  String _computeScopeLabel(WorkforceController controller, UserProvider up) {
    final user = up.currentUser;
    return resolveAdminBusinessScopeLabel(
      // SUPER_ADMIN은 load()가 businessIds = null로 전체를 조회한다 —
      // 이 화면은 알림에서 직접 push될 수 있다.
      isSuperAdmin: AdminPermissions.fromUserProvider(up).role == AdminRole.superAdmin, // [R6 J24]
      isSubAdmin: up.isSubAdmin,
      managedBusinessIds: AdminPermissions.fromUserProvider(up).facts.ownedIds,
      // [SUBADMIN-SCOPE.40] 서브관리자의 공고 범위는 배정 전체가 아니라 공고 권한이
      //   확인된 배정이다. 목록이 A만 담는데 '담당 사업장 2곳'이라 말하지 않는다.
      //   아직 요청 전이면 배정으로 말한다(기존과 같다).
      subAdminBusinessIds: (up.isSubAdmin ? controller.requestedScope : null) ??
          user?.subAdminBusinessIds ??
          const [],
      subAdminBusinessNames: up.subAdminBusinessNames,
      loadedBusinessNames: controller.items.isNotEmpty
          ? controller.items.map((g) => g.businessName).toList()
          : controller.knownBusinessNames,
    );
  }

  double _scale(BuildContext context) => _jobsScale(context);
}

// ─────────────────────────────────────────────────────────────
// 필터 아이콘 버튼 — gradient/shadow 제거, primary outline 뱃지
// ─────────────────────────────────────────────────────────────
class _JobsFilterButton extends StatelessWidget {
  final bool hasFilters;
  final int filterCount;
  final VoidCallback onTap;
  final double scale;

  const _JobsFilterButton({
    required this.hasFilters,
    required this.filterCount,
    required this.onTap,
    required this.scale,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 누르는 자리(InkWell)는 배율로 줄지 않는 48×48 이상이다. 그림(옅은 바탕·아이콘)은 그대로
    //   가운데에 두고 그 둘레까지 받는다. 개수 배지는 표시 전용이라 터치를 막지 않는다 — 배지 위를 눌러도 이 버튼이다.
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Center(
            child: Stack(
      clipBehavior: Clip.none,
      children: [
        Ink(
          decoration: BoxDecoration(
            color: hasFilters
                ? theme.primaryColor.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          padding: EdgeInsets.all(8 * scale),
          child: Icon(
            Icons.filter_list_rounded,
            color: hasFilters ? theme.primaryColor : AppColors.grey600,
            size: 22 * scale,
          ),
        ),
        if (hasFilters)
          Positioned(
            right: 3,
            top: 3,
            child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: theme.primaryColor,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.textOnDark, width: 1.5),
              ),
              constraints: const BoxConstraints(minWidth: 15, minHeight: 15),
              child: Center(
                child: Text(
                  '$filterCount',
                  style: const TextStyle(
                    color: AppColors.textOnDark,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    height: 1,
                  ),
                ),
              ),
            ),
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

// ─────────────────────────────────────────────────────────────
// 공고 등록 버튼 — primary filled icon button
// ─────────────────────────────────────────────────────────────
class _JobsCreateButton extends StatelessWidget {
  final double scale;
  final VoidCallback onTap;

  const _JobsCreateButton({required this.scale, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 누르는 자리는 48×48 이상(배율로 줄지 않는다). 대표색 사각형·흰 + 그림 크기는 그대로다.
    return Tooltip(
      message: '공고 등록',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Center(
              child: Ink(
                decoration: BoxDecoration(
                  color: theme.primaryColor,
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: EdgeInsets.all(8 * scale),
                child: Icon(
                  Icons.add_rounded,
                  color: AppColors.textOnDark,
                  size: 20 * scale,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 공고 root 의 준비 미완료 surface.
///
///   Home 이 setup owner 다(P4.2C). 그래서 여기서는 **같은 목록을 다시
///   나열하지 않는다** — 무엇이 남았는지 짧게 말하고 Home 으로 보낸다.
///   Home 과 별도의 task owner 가 되면 두 곳이 서로 다른 개수를 말하게 된다.
class _JobsSetupRequiredView extends StatelessWidget {
  const _JobsSetupRequiredView({
    required this.readiness,
    required this.scale,
    this.isSubAdmin = false,
  });

  final FirstPostingReadiness? readiness;
  final double scale;

  /// [R7-ONBOARDING.1] 하위관리자인가.
  ///
  ///   남은 준비(사업장 승인·등록증·계약서 양식·사업주 인감)는 **사업장
  ///   소유자만** 할 수 있다. 그래서 홈은 하위관리자에게 그 체크리스트를
  ///   아예 그리지 않는다. 그런데 이 화면은 "준비 단계 보기 → 홈" 으로
  ///   보내고 있었다. 가 보면 아무것도 없다 — 막다른 길이다.
  ///
  ///   하위관리자에게 필요한 말은 **무엇이 몇 개 남았는지**가 아니라
  ///   **누가 해결해야 하는지**다.
  final bool isSubAdmin;

  @override
  Widget build(BuildContext context) {
    final r = readiness;
    final remaining =
        r == null ? 0 : FirstPostingReadiness.totalTasks - r.completedCount;
    final s = scale;

    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 24 * s),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56 * s,
              height: 56 * s,
              decoration: BoxDecoration(
                color: AppColors.grey100,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.checklist_rounded,
                  size: 28 * s, color: AppColors.textSecondary),
            ),
            SizedBox(height: 16 * s),
            Text(
              '아직 공고를 등록할 준비가 끝나지 않았어요',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
                letterSpacing: -0.3,
              ),
            ),
            SizedBox(height: 8 * s),
            Text(
              isSubAdmin
                  // 남은 항목 개수를 말하지 않는다 — 셀 수 있어도 손댈 수
                  // 없는 일이라 개수는 압박만 된다. 누가 해결하는지를 말한다.
                  ? '사업장 준비가 끝나지 않아 공고를 등록할 수 없어요.\n'
                      '사업장 관리자에게 확인해 주세요.'
                  : (remaining > 0
                      ? '$remaining가지 준비가 남아 있습니다.\n준비를 마치면 공고를 등록할 수 있어요.'
                      : '준비 상태를 확인해 주세요.'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
            // [R7-ONBOARDING.1] 하위관리자에게는 버튼을 주지 않는다.
            //
            //   목적지가 홈인데 홈에는 그 체크리스트가 없다(소유자 전용
            //   설정이라 일부러 숨긴다). 누를 수 있는 버튼이 아무것도 없는
            //   화면으로 보내는 것보다, 버튼을 두지 않는 편이 정직하다.
            if (!isSubAdmin) ...[
              SizedBox(height: 20 * s),
              // 목적지는 Home — readiness 카드가 첫 화면 상단에 있으므로
              // 별도 deep-link 대상을 새로 만들지 않는다(§17).
              FilledButton(
                onPressed: () =>
                    AdminTabSwitcher.instance.switchToTab(AdminTabSwitcher.homeTab),
                // 작은 흰 글자가 info(#2196F3) 위에서 3.12:1 이었다 — 대표색(brand, 흰 글자 5.58:1)으로.
                //   준비 아이콘 색·목적지(홈)·하위관리자에게 버튼을 두지 않는 규칙은 그대로다.
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.brand,
                  foregroundColor: AppColors.textOnDark,
                  padding:
                      EdgeInsets.symmetric(horizontal: 22 * s, vertical: 12 * s),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('준비 단계 보기',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 아직 모르거나, 세다가 실패했을 때.
///
///   모름을 "정상 · 공고 0건" 으로 그리면 사용자는 있지도 않은 사실을 믿고
///   행동한다. 준비 미완료로 그려도 마찬가지다 — 준비가 끝난 관리자에게
///   거짓이 된다. 그래서 **세는 중**과 **못 셌다**를 따로 말한다.
class _JobsReadinessUnknownView extends StatelessWidget {
  const _JobsReadinessUnknownView(
      {required this.snapshot, required this.scale});

  final FirstPostingReadinessSnapshot snapshot;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final failed = snapshot.status == FirstPostingReadinessStatus.failed;
    final s = scale;

    if (!failed) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }

    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 24 * s),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 34 * s, color: AppColors.grey400),
            SizedBox(height: 14 * s),
            Text(
              '공고 준비 상태를 확인하지 못했어요',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            SizedBox(height: 8 * s),
            Text(
              '연결을 확인한 뒤 다시 시도해 주세요.',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 13, height: 1.5, color: AppColors.textSecondary),
            ),
            SizedBox(height: 18 * s),
            OutlinedButton.icon(
              onPressed: () {
                // 실패한 판정을 버리고 처음부터 다시 묻는다.
                FirstPostingReadinessStore.reset();
                final state =
                    context.findAncestorStateOfType<_JobsRootScreenState>();
                unawaited(state?._ensureReadiness() ?? Future<void>.value());
              },
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('다시 확인'),
            ),
          ],
        ),
      ),
    );
  }
}

/// [DU231 F4] 머리의 범위·한도 요약을 목록과 함께 스크롤할 만큼 화면이 낮은가(글자 배율 기준).
///   화면 높이 ÷ 글자 배율 < 520 — 배율 1.0 에서 약 170 인 고정 머리·탭이 화면의 1/3 을 넘기 시작하는 구간이다.
///   글자를 줄이거나 요약을 빼지 않고 자리만 옮긴다. 360×780·배율 1.0 은 780 이라 지금 배치 그대로다.
bool _jobsInfoScrolls(BuildContext context) {
  final k = MediaQuery.textScalerOf(context).scale(14) / 14;
  return MediaQuery.sizeOf(context).height / k < 520;
}

/// 화면 폭에 따른 배율 — 권한 surface 도 같은 규칙을 쓴다.
///   State 안에만 두면 다른 위젯이 같은 값을 쓸 수 없어 규칙이 갈린다.
double _jobsScale(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  if (w < 360) return 0.82;
  if (w < 400) return 0.92;
  if (w < 480) return 1.0;
  return 1.08;
}

/// [R7-P4.4E.3B.2] 공고 탭의 권한 상태 surface.
///
///   계약 관리 화면이 쓰는 것과 **같은 모양**이다(`AppEmptyState` + 자물쇠 /
///   느낌표). 새 컴포넌트를 만들지 않는다 — 같은 사건을 두 화면이 다르게
///   보이면 사용자는 다른 일이라고 읽는다.
///
///   탭 자체는 그대로 둔다. 숨기면 "권한을 빼앗겼다" 가 아니라 "기능이
///   사라졌다" 로 읽히고, 모르는 동안에도 자리가 사라진다.
class _JobsPermissionSurface extends StatelessWidget {
  const _JobsPermissionSurface({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final s = _jobsScale(context);
    return Scaffold(
      backgroundColor: AppColors.grey50,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 제목 줄은 남긴다 — 어디에 있는지는 알 수 있어야 한다.
            // 다만 필터·공고등록 같은 **행동**은 없다.
            Container(
              color: AppColors.surface,
              padding: EdgeInsets.fromLTRB(20 * s, 12 * s, 12 * s, 10 * s),
              child: Row(
                children: [
                  Text(
                    '공고',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                      letterSpacing: -0.5,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: AppEmptyState(
                icon: icon,
                title: title,
                subtitle: subtitle,
                subtitleColor: AppColors.textSecondary, //
              ),
            ),
          ],
        ),
      ),
    );
  }
}
