// lib/screens/business_admin/business_admin_shell.dart
//
// 관리자 루트 화면 — 5탭 하단 탭(AppBottomTabBar, 표시부만) + IndexedStack (PHASE 4B)
// UserRootScreen과 동일한 탭 독립 Navigator 패턴 적용.
//
// 탭 구조:
//   0: 홈     (BusinessAdminHomeScreen)  — 전체 운영 판단 + Action Queue
//   1: 공고   (JobsRootScreen)           — TO 생성/조회/수정/마감
//   2: 근무   (WorkforceRootScreen)      — 날짜/사람 중심 workforce 운영
//   3: 급여   (PayrollOverviewScreen)    — 사업장별 급여 관리
//   4: 관리   (SettingsScreen)           — 사업장·계약·분석·계정 설정
//
// — [POSTING-V2-03O.1]
//   WorkforceController는 **Shell이 하나만** 만들어 두 Root에 내려준다.
//   이전에는 Root마다 전용 인스턴스를 만들었는데, IndexedStack이 두 Root를
//   동시에 mount하므로 최초 진입·FCM·앱 복귀·Home mutation마다
//   callableGetAdminTOs와 전 FLEX 슬롯 preload가 그대로 두 벌씩 돌았다.
//   filter/tab 상태도 공유되지만, 실제 공고 목록 UI는 Jobs 탭 하나뿐이고
//   Workforce 탭은 loading 상태와 사업장 이름만 읽는다.
//
//   lifecycle(초기 load·FCM·resume·revision) owner는 JobsRootScreen 하나다.
//   dispose도 Shell이 한 번만 한다 — Root는 dispose하지 않는다.
//
//
//   FCMService는 MaterialApp.navigatorKey (루트 Navigator) 로 push.
//   탭 서브 Navigator와 독립 — 기존 FCM 경로 미변경.
//
// [SafeArea]
//   AppBottomTabBar가 아래 inset(MediaQuery.padding.bottom)을 한 번만 처리(SafeArea top:false).
//   고정 pixel padding 없음.
//
//
//   PopScope(canPop: false) — 현재 탭 서브 Navigator에서 먼저 pop.
//   루트이면 SystemNavigator.pop() → system back 허용 (앱 종료/홈).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../controllers/workforce_controller.dart';
import '../../providers/user_provider.dart';
import '../../permissions/admin_permissions.dart';
import '../../services/fcm_service.dart';
import '../../utils/perf_log.dart';
import '../../widgets/common/app_bottom_tab_bar.dart';
import '../../utils/admin_tab_switcher.dart';
import 'business_admin_home_screen.dart';
import 'jobs_root_screen.dart';
import 'workforce_management/workforce_root_screen.dart';
import 'payroll/payroll_overview_screen.dart';
import '../common/settings_screen.dart';
import '../../utils/tab_navigator_pop.dart';

class BusinessAdminShell extends StatefulWidget {
  const BusinessAdminShell({super.key});

  @override
  State<BusinessAdminShell> createState() => _BusinessAdminShellState();
}

class _BusinessAdminShellState extends State<BusinessAdminShell> {
  int _currentIndex = 0;

  /// [R8-P1A] 실제로 열어 본 탭만 만든다.
  ///
  ///   IndexedStack은 자식을 전부 만든다. 그래서 셸에 들어오는 것만으로
  ///   홈·공고·급여·관리의 initState가 한꺼번에 돌았고, 보이지도 않는 탭 셋이
  ///   첫 화면과 같은 네트워크 대역을 나눠 썼다.
  ///
  ///   숨기는 것이 목적이 아니라 **로드를 미루는 것**이 목적이다. 그래서
  ///   방문 전에는 자식 자리에 아무것도 하지 않는 위젯을 둔다. 한 번 방문한
  ///   뒤에는 다시 빼지 않으므로 IndexedStack의 상태 보존은 그대로다.
  final Set<int> _visitedTabs = <int>{};

  /// [POSTING-V2-03O.1] 공고 목록 controller — 이 Shell이 유일한 소유자다.
  /// 두 Root가 소비만 하고, dispose도 여기서 한 번만 한다.
  final WorkforceController _postingController = WorkforceController();

  @override
  void initState() {
    super.initState();
    // [R8-P1A] 처음 보이는 탭만 방문 처리 — 나머지는 첫 진입 때 만들어진다.
    _visitedTabs.add(_currentIndex);
    // [P2-B] FCMService가 Shell 탭 전환을 호출할 수 있도록 콜백 등록
    AdminTabSwitcher.instance.register(switchToTab);
    // Home Task deep-link용 tab normalize + push 콜백 등록
    AdminTabSwitcher.instance.registerSwitchAndPush(_switchAndPush);
    // cold-start pending payload 소비
    PerfLog.mark('root.admin.init');
    // [PERF-L2 · 판정289 §2] 홈은 FCM 초기화를 기다리지 않고 열린다 — payload 가 아직 저장 전일 수 있다.
    //   준비(cold-start ready) 완료 뒤 mounted·현재 uid·세션·버전을 다시 보고 1회 소비한다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final uid = context.read<UserProvider>().currentUser?.uid;
      unawaited(FCMService().consumeColdStartPayloadWhenReady(
        uid: uid,
        isActive: () => mounted && context.read<UserProvider>().currentUser?.uid == uid,
      ));
    });
  }

  @override
  void dispose() {
    AdminTabSwitcher.instance.unregister();
    // [POSTING-V2-03O.1] 소유자가 한 번만 정리한다 — Root는 dispose하지 않는다.
    _postingController.dispose();
    super.dispose();
  }

  /// 탭별 독립 Navigator 키 — 탭 내 라우트 스택이 서로 독립됨
  final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    GlobalKey<NavigatorState>(), // 0: 홈
    GlobalKey<NavigatorState>(), // 1: 공고
    GlobalKey<NavigatorState>(), // 2: 근무
    GlobalKey<NavigatorState>(), // 3: 급여
    GlobalKey<NavigatorState>(), // 4: 관리
  ];

  /// 탭 전환 — 이미 선택된 탭을 다시 탭하면 해당 탭 루트로 복귀
  /// PD-02: 권한 없는 탭은 BottomNav에서 숨김 처리 (Toast 차단 제거)
  /// AdminTabSwitcher 경로 포함 — 비가시 탭 전환 차단
  /// ADMIN.NAV.HIDDEN-TAB-SWITCH-01
  /// validation order: mounted → bounds → visible → same-index → different-index
  /// [return] true = accept; false = Shell unmounted·invalid·hidden
  bool switchToTab(int index) {
    if (!mounted) return false;
    if (index < 0 || index >= _navigatorKeys.length) return false;
    final up = context.read<UserProvider>();
    if (!_visibleTabIndices(up).contains(index)) return false; // 권한 없는 탭 차단
    if (_currentIndex == index) {
      final nav = _navigatorKeys[index].currentState;
      if (nav != null) unawaited(popTabToRoot(nav)); // [DU1 R8-TAB-RESELECT] 화면 PopScope 를 따른다
      return true;
    }
    // [R8-P1A] 여기서 처음 방문 처리한다 — 이 탭의 loader는 지금부터 돈다.
    final from = _currentIndex;
    // 탭 진입 시각(ALFIT_PERF 빌드에서만) — 첫 방문이면 이 프레임부터 그 탭 loader 가 돈다.
    PerfLog.mark('PERF_TAB.enter', () => {'role': 'admin', 'tab': index, 'first': !_visitedTabs.contains(index)});
    setState(() {
      _visitedTabs.add(index);
      _currentIndex = index;
    });
    // Home이 다시 앞으로 나왔다.
    //   IndexedStack은 Home을 계속 살려 두므로 Home 스스로는 이 순간을 알 수
    //   없다. push/pop이었다면 `await`가 알려 줬을 자리다. 어디서 왔는지를
    //   같이 넘겨서, 받는 쪽이 필요한 전이에서만 반응하게 한다.
    if (index == AdminTabSwitcher.homeTab) {
      AdminTabSwitcher.instance.notifyHomeReactivated(from);
    }
    return true;
  }

  /// Home Task deep-link — target tab을 root normalize 후 route push.
  /// 1. mounted / index bounds / 권한 확인 → fail closed
  /// 2. tab selected (bottom nav = target)
  /// 3. target Navigator popTabToRoot — stale stack 제거(화면 PopScope 존중)
  /// 4. post-frame push — 첫 화면에 도달했을 때만, IndexedStack 전환 이후 실행
  /// [return] true = 전환·정규화 시작(남은 화면이 닫히기를 거절하면 push 는 취소); false = fail closed (no side effect)
  bool _switchAndPush(int index, Route<dynamic> route) {
    if (!mounted) return false;
    if (index < 0 || index >= _navigatorKeys.length) return false;
    final up = context.read<UserProvider>();
    if (!_visibleTabIndices(up).contains(index)) return false;

    // [R8-P1A] 아직 열어 본 적 없는 탭에는 Navigator 자체가 없다.
    //   정규화할 스택이 없는 것이지 실패가 아니다 — 만들고 나서 push한다.
    //   이미 방문한 탭에서 Navigator가 없으면 기존대로 fail closed.
    final firstOpen = !_visitedTabs.contains(index);
    final targetNav = _navigatorKeys[index].currentState;
    if (!firstOpen && targetNav == null) return false;

    // bottom nav target tab으로 전환
    if (_currentIndex != index || firstOpen) {
      setState(() {
        _visitedTabs.add(index);
        _currentIndex = index;
      });
    }

    // [DU1 R8-TAB-RESELECT] target tab stack root 정규화 — stale 월별/Dashboard 제거.
    //   예전 popUntil 은 저장 안 한 변경·저장 중 화면도 확인 없이 걷어냈다.
    //   이제 화면마다 maybePop 하고, 어떤 화면이 거절하면(확인 창·진행 중) **push 하지 않는다** —
    //   그 위에 올리면 그 화면의 '나가기'(Navigator.pop)가 새 화면을 닫는다.
    final normalized = targetNav == null ? Future.value(true) : popTabToRoot(targetNav);
    unawaited(normalized.then((reachedRoot) {
      if (!reachedRoot || !mounted) return;
      // IndexedStack 전환 완료 이후 push
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final nav = _navigatorKeys[index].currentState;
        if (nav == null) return;
        nav.push(route);
      });
    }));

    return true;
  }

  /// 권한 기반 표시 탭 인덱스 목록 — 홈(0)·MY(4)는 항상 포함
  List<int> _visibleTabIndices(UserProvider up) {
    // [R6 J22] 판정은 AdminPermissions 하나 — 사용자 불러오기 전·하이드레이션 전 = 모름 → 자리 유지(hidesAffordance).
    final perms = AdminPermissions.fromUserProvider(up);
    return [
        0, // 홈 — 항상 표시
        // [POSTING-V2-02G.1] 공고 탭은 "지금 선택한 사업장에서 관리할 수 있는가"가
        //   아니라 "관리할 수 있는 배정 사업장이 하나라도 있는가"다. 선택 사업장
        //   기준이던 때는 A에 권한이 있어도 B를 고르면 탭이 사라지고 홈으로 튕겼다.
        if (!perms.checkAny(Perm.manageTo).hidesAffordance) 1, // 공고
        // [R5-G] 탭을 지우는 것은 **확인된 거부**일 때뿐이다.
        //   bool can() 은 "모른다"와 "확인 실패"도 false 로 돌려준다. 그러면
        //   구독이 한 번 끊긴 순간 탭이 사라지고, 그 탭에 있던 관리자는
        //   아래 로직에 걸려 홈으로 튕긴다 — 권한을 잃은 것도 아닌데.
        //   모르는 동안에는 자리를 지킨다. 실제 실행은 각 화면의 gate 가
        //   다시 판정하고 서버가 한 번 더 막는다.
        if (!perms.checkFocus(Perm.manageWorkers).hidesAffordance) 2, // 인력
        if (!perms.checkFocus(Perm.manageWage).hidesAffordance) 3, // 정산
        4, // MY — 항상 표시
      ];
  }

  BottomNavigationBarItem _navItemAt(int index) {
    switch (index) {
      case 1:
        return const BottomNavigationBarItem(
            icon: Icon(Icons.work_outline_rounded),
            activeIcon: Icon(Icons.work_rounded),
            label: '공고');
      case 2:
        return const BottomNavigationBarItem(
            icon: Icon(Icons.people_outline_rounded),
            activeIcon: Icon(Icons.people_rounded),
            label: '근무');
      case 3:
        return const BottomNavigationBarItem(
            icon: Icon(Icons.payments_outlined),
            activeIcon: Icon(Icons.payments_rounded),
            label: '급여');
      case 4:
        return const BottomNavigationBarItem(
            icon: Icon(Icons.settings_outlined),
            activeIcon: Icon(Icons.settings_rounded),
            label: '관리');
      default: // 0: 홈
        return const BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            activeIcon: Icon(Icons.home_rounded),
            label: '홈');
    }
  }

  /// [R8-P1A] 방문 전에는 자식을 만들지 않는다.
  ///   `root`를 즉시 만들면 initState가 돌아 lazy의 의미가 없으므로
  ///   빌더로 받아 방문 시점에만 평가한다.
  Widget _lazyTab(int index, Widget Function() root) {
    if (!_visitedTabs.contains(index)) return const SizedBox.shrink();
    return _buildTabNavigator(index, root());
  }

  Widget _buildTabNavigator(int index, Widget root) {
    return Navigator(
      key: _navigatorKeys[index],
      onGenerateRoute: (settings) => MaterialPageRoute(
        builder: (_) => root,
        settings: settings,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final up = context.watch<UserProvider>();

    // PD-02: 권한 기반 표시 탭 계산
    final visibleIndices = _visibleTabIndices(up);

    // 권한 회수로 현재 탭이 숨겨지면 홈(0)으로 자동 이동
    if (!visibleIndices.contains(_currentIndex)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _currentIndex = 0);
      });
    }

    final currentVisibleIdx =
        visibleIndices.indexOf(_currentIndex).clamp(0, visibleIndices.length - 1);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // 현재 탭 내 라우트가 있으면 탭 안에서 pop, 루트이면 system back 허용
        final navKey = _navigatorKeys[_currentIndex];
        if (navKey.currentState?.canPop() == true) {
          // [DU1 R8] pop() 은 탭 안 화면의 PopScope(저장 안 한 변경 확인·결과 반환)를 건너뛴다.
          //   maybePop() 은 그 화면의 규칙을 따른다 — AppBar 뒤로와 같은 경로.
          navKey.currentState!.maybePop();
        } else {
          SystemNavigator.pop();
        }
      },
      child: Scaffold(
        body: IndexedStack(
          index: _currentIndex,
          children: [
            // [U304b-D] 홈 `공고 현황` 은 공고 탭과 **같은 controller** 의 목록을 센다 —
            //   같은 공고 단위·마감 판정·범위이고, 탭에 들어갈 때 목록을 다시 미리 읽지 않는다.
            _lazyTab(0, () => BusinessAdminHomeScreen(postingController: _postingController)),
            // [POSTING-V2-03O.1] 같은 controller 인스턴스를 두 Root가 공유한다.
            _lazyTab(
                1, () => JobsRootScreen(postingController: _postingController)),
            _lazyTab(2,
                () => WorkforceRootScreen(postingController: _postingController)),
            _lazyTab(3, () => const PayrollOverviewScreen()),
            _lazyTab(4, () => const SettingsScreen()),
          ],
        ),
        // [CP02] 표시부만 공용 위젯 — 보이는 목록·현재 보이는 위치·(보이는 위치) 콜백만 넘긴다.
        //   visible → actual 대응(visibleIndices[i])·권한 숨김·회수 시 홈 복귀·방문·재탭 root 는 이 셸이 그대로 소유한다.
        bottomNavigationBar: AppBottomTabBar(
          currentIndex: currentVisibleIdx,
          onTap: (i) => switchToTab(visibleIndices[i]),
          items: [for (final idx in visibleIndices) _navItemAt(idx)],
        ),
      ),
    );
  }
}
