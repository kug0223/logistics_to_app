// ignore_for_file: depend_on_referenced_packages
// [N4 · D296-UI-01] 업무별 마감 창(WorkDetailManagementDialog) — 탭 Navigator 안 공고 카드에서 열었을 때.
//   제출 준비 시험(d296_ui01 ①–③)에 판정302 필수 셀을 더했다: 부분실패·예외·긴급모집 종료 · 처리 중 뒤로가기 ·
//   처리 중 다른 루트 화면이 열린 경우(창만 빼고 그 화면은 둔다) · 성공 뒤 재진입.
//
//   실기기(C1/C2): 마감·재오픈 성공 뒤 창이 닫히지 않고, 같은 창에서 다시 누르면 `context.read` 가
//   'deactivated widget's ancestor' 예외, '취소' 를 누르면 공고 화면이 사라져 빈 화면.
//   원인: 창은 showDialog 기본값(루트 Navigator)에 뜨는데, 성공 뒤 닫기는 **카드 context** 로 `Navigator.pop` 했다.
//   카드의 가장 가까운 Navigator 는 관리자 셸의 탭 Navigator(business_admin_shell._buildTabNavigator) →
//   창이 아니라 공고 목록 페이지가 닫혔다(카드 비활성). 그 뒤 같은 창의 처리 = 비활성 context.
//
//   이 시험은 셸과 같은 꼴(루트 MaterialApp 안 탭 Navigator)을 만들고 실제 TOGroupCard → 메뉴 → 창을 연다.
//   쓰기는 FirestoreService 가짜(마감·재오픈 결과만 돌려준다) · 로그인 uid 는 FirebaseAuthPlatform 가짜.
import 'dart:async';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:ALfit/models/core/slot_model.dart' show SlotModel, SlotStatus;
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/models/ui/admin_to_list_ui_models.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/dialogs/to_list_dialogs.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/utils/navigation_key.dart';
import 'package:ALfit/widgets/admin/cards/admin_to_group_card.dart';

import 'support/visible_text.dart';

class _FakeApp extends Fake with MockPlatformInterfaceMixin implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options => const FirebaseOptions(apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp({String? name, FirebaseOptions? options}) async => _FakeApp();
  @override
  List<FirebaseAppPlatform> get apps => [_FakeApp()];
}

class _FakeUser extends Fake with MockPlatformInterfaceMixin implements UserPlatform {
  @override
  String get uid => 'OWNER';
}

class _FakeAuth extends Fake with MockPlatformInterfaceMixin implements FirebaseAuthPlatform {
  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;
  @override
  FirebaseAuthPlatform setInitialValues({PigeonUserDetails? currentUser, String? languageCode}) => this;
  @override
  UserPlatform? get currentUser => _FakeUser();
}

/// 쓰기 가짜 — 마감·재오픈·긴급모집 종료 결과(서버 결과 형식 그대로).
///   [mode] ok = 전부 반영 · partial = 전부 실패 응답 · throw = 예외 · hang = [gate] 가 풀릴 때까지 대기 뒤 전부 반영.
class _FakeFs extends Fake implements FirestoreService {
  int closeCalls = 0;
  int reopenCalls = 0;
  int stopCalls = 0;
  String mode = 'ok';
  Completer<void> gate = Completer<void>();
  Future<({Set<String> applied, Set<String> failed, bool postingSyncFailed})> _result(List<String> ids) async {
    if (mode == 'throw') throw StateError('서버 오류(시험)');
    if (mode == 'hang') await gate.future;
    if (mode == 'partial') return (applied: <String>{}, failed: ids.toSet(), postingSyncFailed: false);
    if (mode == 'syncfail') return (applied: ids.toSet(), failed: <String>{}, postingSyncFailed: true);
    return (applied: ids.toSet(), failed: <String>{}, postingSyncFailed: false);
  }

  @override
  Future<({Set<String> applied, Set<String> failed, bool postingSyncFailed})> closeWorkDetails({
    required String toId, required List<String> workDetailIds, required String adminUID, String? slotId}) async {
    closeCalls++;
    return _result(workDetailIds);
  }

  @override
  Future<({Set<String> applied, Set<String> failed})> stopEmergencyRecruitments({
    required String toId, required List<String> workDetailIds, String? slotId}) async {
    stopCalls++;
    final r = await _result(workDetailIds);
    return (applied: r.applied, failed: r.failed);
  }

  @override
  Future<({Set<String> applied, Set<String> failed, bool postingSyncFailed})> reopenWorkDetails({
    required String toId, required List<String> workDetailIds, required String adminUID, String? slotId}) async {
    reopenCalls++;
    return _result(workDetailIds);
  }
}

class _P extends UserProvider {
  @override
  UserModel? get currentUser =>
      UserModel(uid: 'OWNER', username: 'owner', name: '관리자', email: 'o@test.local', role: UserRole.BUSINESS_ADMIN,
        managedBusinessIds: const ['BIZ']) /* [R6 J25] 사장 = 관리 목록 안 사업장 */;
}

const _wd = WorkDetailData(wdId: 'wd1', workType: '상하차', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly');
const _wdEmergency = WorkDetailData(wdId: 'wd1', workType: '상하차', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly', isEmergencyOpen: true);
TOModel _to() => TOModel(
    id: 'TO1', businessId: 'BIZ', businessName: '강남 물류센터', type: TOType.flex, title: '물류 단기', creatorUID: 'OWNER',
    status: 'ACTIVE', workDetails: const [_wd], totalRequired: 2, totalConfirmed: 0, totalPending: 0,
    isPublished: true, publishMode: 'immediate', createdAt: DateTime(2026, 11, 20), totalSlots: 1);

TOGroupItem _group({bool emergency = false}) {
  final to = _to();
  final wd = emergency ? _wdEmergency : _wd;
  return TOGroupItem(singleTO: to)
    ..setGroupTOs([
      TOItem(
          to: to,
          slot: SlotModel(id: 'S1', toId: to.id, date: DateTime(2030, 12, 1), status: SlotStatus.open,
              workDetails: const [_wd], createdAt: DateTime(2026, 11, 20)),
          // 창이 처리 결과를 이 목록에 반영한다(수정 가능 목록)
          workDetails: [wd], confirmedCount: 0, pendingCount: 0, totalRequired: 2,
          workDetailStats: const {'wd1': {'confirmed': 0, 'pending': 0}}, isWorkDetailLoaded: true, workDetailStatsFailed: false),
    ]);
}

/// 관리자 셸과 같은 꼴 — 루트 MaterialApp(대화상자가 뜨는 곳) 안에 탭 Navigator, 그 첫 페이지에 공고 카드.
Future<_FakeFs> _pumpShell(WidgetTester t, {bool emergency = false, String mode = 'ok', bool appNavKey = false}) async {
  t.view.physicalSize = const Size(411, 1400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final fs = _FakeFs()..mode = mode;
  final group = _group(emergency: emergency);
  await t.pumpWidget(ChangeNotifierProvider<UserProvider>(
    create: (_) => _P(),
    child: MaterialApp(
      navigatorKey: appNavKey ? navigatorKey : null, // [H-M7] ⑩ 만 실제 앱과 같게 — 토스트가 이 overlay 에 뜬다
      home: Scaffold(
        body: Navigator(
          onGenerateRoute: (s) => MaterialPageRoute(
            settings: s,
            builder: (_) => Scaffold(
              body: SingleChildScrollView(
                child: Builder(builder: (ctx) => TOGroupCard(
                      groupItem: group,
                      firestoreService: fs,
                      onRetryWorkDetailStats: (_) async {},
                      onRetryGroupWorkDetailStats: (_) async {},
                      dialogs: TOListDialogs(context: ctx, firestoreService: fs, onChanged: () {}),
                      onChanged: () {},
                      isExpanded: false,
                      expandedTOs: const <String>{},
                      onToggleExpand: () {},
                      onToggleTOExpand: (_) {},
                    )),
              ),
            ),
          ),
        ),
        bottomNavigationBar: const SizedBox(height: 56, child: Center(child: Text('TAB-BAR'))),
      ),
    ),
  ));
  await _frames(t);
  return fs;
}

Future<void> _frames(WidgetTester t, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Finder get _dialogTitle => findVisibleText('업무별 마감 관리');

Future<void> _openDialog(WidgetTester t) async {
  await t.tap(find.byTooltip('메뉴').first);
  await _frames(t);
  await t.tap(findVisibleText('업무별 마감'));
  await _frames(t, 20);
  expect(_dialogTitle, findsOneWidget, reason: '창이 열린다');
}

/// 창에서 업무를 고르고 [action]('1개 마감' · '1개 재오픈') → 확인창 [confirm]('마감' · '재오픈').
Future<void> _act(WidgetTester t, String action, String confirm) async {
  // 이미 고른 상태로 남은 창(원문의 잔존 창)이면 다시 누르지 않는다 — 누르면 선택이 풀린다.
  if (findVisibleText(action).evaluate().isEmpty) {
    await t.tap(findVisibleText('상하차').last);
    await _frames(t);
  }
  await t.tap(findVisibleText(action));
  await _frames(t);
  await t.tap(findVisibleText(confirm).last);
  await _frames(t, 20);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    FirebaseAuthPlatform.instance = _FakeAuth();
  });

  testWidgets('① 마감 성공 뒤 창이 닫히고 공고 화면(카드)이 남는다', (t) async {
    final fs = await _pumpShell(t);
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    expect(fs.closeCalls, 1, reason: '마감 1회 실행');
    expect(_dialogTitle, findsNothing, reason: '성공 뒤 창이 닫힌다');
    expect(find.byType(TOGroupCard), findsOneWidget, reason: '아래 공고 화면(카드)이 그대로 있다 — 탭 페이지를 닫지 않는다');
    expect(t.takeException(), isNull);
  });

  testWidgets('② 마감 뒤 다시 연 창에서 \'취소\' — 창만 닫히고 공고 화면이 남는다(빈 화면 0)', (t) async {
    await _pumpShell(t);
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    // 원문: 창이 남아 있다(여기서 바로 취소). 수리 뒤: 창이 닫혔으니 메뉴로 다시 연다.
    if (_dialogTitle.evaluate().isEmpty) await _openDialog(t);
    await t.tap(findVisibleText('취소').last);
    await _frames(t, 20);
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget, reason: '취소가 아래 공고 화면까지 닫으면 안 된다');
    expect(findVisibleText('TAB-BAR'), findsOneWidget);
  });

  testWidgets('③ 마감 뒤 같은 업무 재오픈 — 예외 0 · 재오픈 실행 · 창 닫힘', (t) async {
    final fs = await _pumpShell(t);
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    // 원문: 같은 창이 남아 바로 재조작(→ 비활성 context 예외). 수리 뒤: 메뉴로 다시 연다.
    if (_dialogTitle.evaluate().isEmpty) await _openDialog(t);
    await _act(t, '1개 재오픈', '재오픈');
    expect(t.takeException(), isNull, reason: '비활성 context 조회 예외 0');
    expect(fs.reopenCalls, 1, reason: '재오픈 1회 실행');
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget);
  });

  testWidgets('④ 부분실패(서버가 반영 0 응답) — 창만 닫히고 공고 화면이 남는다', (t) async {
    final fs = await _pumpShell(t, mode: 'partial');
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    expect(fs.closeCalls, 1);
    expect(t.takeException(), isNull);
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget);
    expect(findVisibleText('TAB-BAR'), findsOneWidget);
  });

  // [H-M7 · C05] 업무는 반영됐는데 공고 상태 맞추기가 실패하면 성공 토스트로 덮지 않는다(예전: 항상 실패 · 성공 표시).
  testWidgets('⑩ 공고 상태 반영 실패 — 성공 문구 대신 새로고침 안내 · 창만 닫힘', (t) async {
    final fs = await _pumpShell(t, mode: 'syncfail', appNavKey: true);
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    expect(fs.closeCalls, 1);
    expect(t.takeException(), isNull);
    expect(find.textContaining('공고 상태를 바꾸지 못했어요'), findsOneWidget);
    expect(find.textContaining('업무가 마감되었습니다'), findsNothing);
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('⑤ 예외(마감·재오픈) — 창만 닫히고 공고 화면이 남는다', (t) async {
    final fs = await _pumpShell(t, mode: 'throw');
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    expect(fs.closeCalls, 1);
    expect(t.takeException(), isNull);
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget);
    // 재오픈 경로 예외: 먼저 정상 마감 → 재오픈에서 예외
    fs.mode = 'ok';
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    fs.mode = 'throw';
    await _openDialog(t);
    await _act(t, '1개 재오픈', '재오픈');
    expect(fs.reopenCalls, 1);
    expect(t.takeException(), isNull);
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget);
  });

  for (final mode in ['ok', 'throw']) {
    testWidgets('⑥ 긴급모집 종료($mode) — 창만 닫히고 공고 화면이 남는다', (t) async {
      final fs = await _pumpShell(t, emergency: true, mode: mode);
      await _openDialog(t);
      await _act(t, '긴급모집 종료', '종료');
      expect(fs.stopCalls, 1);
      expect(t.takeException(), isNull);
      expect(_dialogTitle, findsNothing);
      expect(find.byType(TOGroupCard), findsOneWidget);
      expect(findVisibleText('TAB-BAR'), findsOneWidget);
    });
  }

  testWidgets('⑦ 처리 중 뒤로가기는 창을 닫지 않는다 · 처리 뒤 창만 닫힌다', (t) async {
    final fs = await _pumpShell(t, mode: 'hang');
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    expect(fs.closeCalls, 1);
    expect(_dialogTitle, findsOneWidget, reason: '처리 중');
    await t.binding.handlePopRoute(); // 기기 뒤로가기
    await _frames(t);
    expect(_dialogTitle, findsOneWidget, reason: '처리 중에는 뒤로가기로 닫히지 않는다');
    expect(find.byType(TOGroupCard), findsOneWidget);
    fs.gate.complete();
    await _frames(t, 20);
    expect(t.takeException(), isNull);
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget, reason: '공고 화면은 남는다');
    expect(findVisibleText('TAB-BAR'), findsOneWidget);
  });

  testWidgets('⑧ 처리 중 위에 다른 루트 화면이 열려도 처리 뒤 그 화면은 남고 창만 빠진다', (t) async {
    final fs = await _pumpShell(t, mode: 'hang');
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    final rootNav = t.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(rootNav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('OTHER-ROUTE')))));
    await _frames(t, 20);
    expect(find.text('OTHER-ROUTE'), findsOneWidget);
    fs.gate.complete();
    await _frames(t, 20);
    expect(t.takeException(), isNull);
    expect(find.text('OTHER-ROUTE'), findsOneWidget, reason: '처리 뒤 닫기가 위에 열린 다른 화면을 닫으면 안 된다');
    rootNav.pop();
    await _frames(t, 20);
    expect(_dialogTitle, findsNothing, reason: '창은 이미 빠졌다');
    expect(find.byType(TOGroupCard), findsOneWidget);
    expect(findVisibleText('TAB-BAR'), findsOneWidget);
  });

  testWidgets('⑨ 성공 뒤 재진입 — 같은 카드에서 다시 열고 다시 처리할 수 있다', (t) async {
    final fs = await _pumpShell(t);
    await _openDialog(t);
    await _act(t, '1개 마감', '마감');
    expect(_dialogTitle, findsNothing);
    await _openDialog(t);
    await _act(t, '1개 재오픈', '재오픈');
    expect(fs.reopenCalls, 1);
    expect(_dialogTitle, findsNothing);
    await _openDialog(t);
    await t.tap(findVisibleText('취소').last);
    await _frames(t, 20);
    expect(_dialogTitle, findsNothing);
    expect(find.byType(TOGroupCard), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
