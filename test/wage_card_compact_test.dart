// ignore_for_file: depend_on_referenced_packages
// [12-07 대표 · WAGE_CARD_compact] 급여 관리 근무자 카드 — 기본 접힘(한 줄) · 이름 줄 탭으로 펼침.
//   - 접힘: 이름 · 적용 시각 · 근태 알약 · 금액만. 계산식 · 실제 출퇴근 · 휴게 칩 · 명세는 펼쳐야 보인다.
//   - 체크박스 탭은 선택만 한다(펼치지 않음).
//   - 금액 옆 '시급' 칩 없음 — 임금 형태는 계산식 줄('시급 12,000원 × …h').
//   - 100명 목록 높이: 접힌 카드 간격 ≤ 72dp(기본 글자 배율).
//   DEV 쓰기 없음(Firestore 미응답 가짜 플랫폼).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/dialogs/wage_confirm_dialog.dart';
import 'package:ALfit/widgets/common/app_checkbox.dart';

import 'package:ALfit/theme/role_theme.dart';
import 'support/du1_vq_capture.dart' show vqLoadFonts;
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

const kBiz = 'biz1';
final kDate = DateTime(2026, 9, 29);

class _Owner extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(
      uid: 'owner1', username: 'owner1', name: '박사장', email: 'owner1@alfit.local',
      role: UserRole.BUSINESS_ADMIN, businessId: kBiz, createdAt: DateTime(2026, 1, 1));
}

ApplicationModel _app(int i) => ApplicationModel(
    id: 'wa$i', uid: 'wu$i', toId: 'to1', slotId: 'slot1', businessId: kBiz, businessName: '강남 물류센터',
    toTitle: '단기 모집', selectedWorkType: '상하차', wdId: 'wd1', startTime: '09:00', endTime: '18:00',
    wage: 12000, wageType: 'hourly', status: 'CONFIRMED', workDate: kDate, appliedAt: DateTime(2026, 9, 27));

AttendanceModel _att(int i) => AttendanceModel(
    id: 'att_wa$i', applicationId: 'wa$i', userId: 'wu$i', businessId: kBiz, businessName: '강남 물류센터',
    workDate: kDate, workType: '상하차', status: AttendanceModel.statusPresent,
    wageStatus: AttendanceModel.wagePending, adminConfirmed: true,
    checkInAt: DateTime(2026, 9, 29, 9), checkOutAt: DateTime(2026, 9, 29, 18),
    // 실제로 누른 시각은 적용 시각과 다르다 → 펼치면 '실제 출퇴근' 줄.
    originalCheckInAt: DateTime(2026, 9, 29, 8, 52), originalCheckOutAt: DateTime(2026, 9, 29, 18, 7),
    createdAt: kDate);

final _shotKey = GlobalKey();

Future<void> _pump(WidgetTester tester, {int count = 1}) async {
  tester.view.physicalSize = const Size(392, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final apps = [for (var i = 0; i < count; i++) _app(i)];
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(RepaintBoundary(key: _shotKey, child: ChangeNotifierProvider<UserProvider>(
    create: (_) => _Owner(),
    child: MaterialApp(
      theme: RoleTheme.businessAdminTheme, // 실제 앱 테마(코발트 브랜드)
      home: Scaffold(
        body: WageConfirmDialog(
          date: kDate, businessId: kBiz, businessName: '강남 물류센터', workers: apps,
          attendanceMap: {for (var i = 0; i < count; i++) 'wa$i': _att(i)},
          userMap: {
            for (var i = 0; i < count; i++)
              'wu$i': UserModel(uid: 'wu$i', username: 'wu$i', name: '근로자$i', email: 'wu$i@test.local', role: UserRole.USER),
          },
          workDetailTimeMap: {'상하차_09:00_18:00': <String, dynamic>{'breakMinutes': 60, 'wage': 12000, 'wageType': 'hourly', 'requiredCount': 3, 'taxDeductionType': 'none'}},
        ),
      ),
    ),
  )));
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Finder _breakChip() => find.byWidgetPredicate(
    (w) => w is Text && visibleText(w.data ?? w.textSpan?.toPlainText() ?? '').startsWith('무급휴게'));

void main() {
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    // 시험 기본 글꼴은 글자마다 정사각 폭이라 실제보다 넓다 — 앱 번들 NotoSansKR 로 그린다(높이 측정 · 캡처).
    await vqLoadFonts();
  });

  testWidgets('접힘이 기본 — 계산식·실제 출퇴근·휴게 칩·명세는 안 보이고 금액은 보인다', (tester) async {
    await _pump(tester);
    expect(findVisibleTextContaining('근로자0'), findsOneWidget);
    expect(findVisibleTextContaining('09:00 ~ 18:00'), findsWidgets, reason: '적용 시각');
    expect(find.text('96,000원'), findsOneWidget, reason: '금액(8h × 12,000원)');
    expect(findVisibleTextContaining('시급 12,000원'), findsNothing);
    expect(findVisibleTextContaining('실제 출퇴근'), findsNothing);
    expect(_breakChip(), findsNothing);
    expect(find.text('명세'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsOneWidget, reason: '펼침 표시');
  });

  testWidgets('금액 옆 임금 형태 칩 없음 — 시급은 계산식 줄에만', (tester) async {
    await _pump(tester);
    expect(find.text('시급'), findsNothing);
    expect(find.text('일급'), findsNothing);
    await tester.tap(findVisibleTextContaining('근로자0').first);
    await _settle(tester);
    expect(find.text('시급'), findsNothing, reason: '펼쳐도 단독 칩은 없다');
    expect(findVisibleTextContaining('시급 12,000원 × 8.0h'), findsOneWidget);
  });

  testWidgets('이름 줄 탭 → 펼침, 다시 탭 → 접힘', (tester) async {
    await _pump(tester);
    await tester.tap(findVisibleTextContaining('근로자0').first);
    await _settle(tester);
    expect(findVisibleTextContaining('시급 12,000원'), findsOneWidget);
    expect(findVisibleTextContaining('실제 출퇴근'), findsOneWidget);
    expect(_breakChip(), findsOneWidget);
    expect(find.text('명세'), findsOneWidget);
    expect(find.byIcon(Icons.expand_less), findsOneWidget);
    expect(find.text('1명 선택'), findsNothing, reason: '펼침은 선택이 아니다');

    await tester.tap(findVisibleTextContaining('근로자0').first);
    await _settle(tester);
    expect(findVisibleTextContaining('시급 12,000원'), findsNothing);
  });

  testWidgets('체크박스 탭 → 선택만, 펼치지 않는다 · 터치 영역 44dp', (tester) async {
    await _pump(tester);
    // 선택 막대 · 묶음 머리 · 카드 순서 — 카드 체크박스는 마지막.
    final cardBox = find.byType(AppCheckbox).last;
    final hit = find.ancestor(of: cardBox, matching: find.byType(SizedBox)).first;
    final size = tester.getSize(hit);
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
    await tester.tap(cardBox);
    await _settle(tester);
    expect(find.text('1명 선택'), findsOneWidget);
    expect(findVisibleTextContaining('시급 12,000원'), findsNothing);
  });

  testWidgets('100명 — 접힌 카드 간격 ≤ 72dp(기본 글자 배율 · 실제 글꼴)', (tester) async {
    await _pump(tester, count: 100);
    final y0 = tester.getTopLeft(findVisibleTextContaining('근로자0').first).dy;
    final y1 = tester.getTopLeft(findVisibleTextContaining('근로자1').first).dy;
    final collapsed = y1 - y0;
    await tester.tap(findVisibleTextContaining('근로자0').first);
    await _settle(tester);
    final expanded = tester.getTopLeft(findVisibleTextContaining('근로자1').first).dy - y0;
    // ignore: avoid_print
    print('WAGE_CARD_PITCH collapsed=${collapsed.toStringAsFixed(1)} expanded=${expanded.toStringAsFixed(1)}');
    expect(collapsed, lessThanOrEqualTo(72));
    expect(collapsed, greaterThan(40));
    expect(expanded, greaterThan(collapsed));
  });

  // 확인용 PNG — WAGE_CARD_CAPTURE_OUT 이 있을 때만 쓴다(일반 시험 실행에서는 파일 없음).
  testWidgets('캡처(선택) — 접힘 · 펼침', (tester) async {
    final out = Platform.environment['WAGE_CARD_CAPTURE_OUT'] ?? '';
    if (out.isEmpty) return;
    tester.view.physicalSize = const Size(392, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await _pump(tester, count: 6);
    Future<void> shot(String name) async {
      final boundary = _shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 1.0);
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        Directory(out).createSync(recursive: true);
        File('$out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }
    await shot('wage_card_collapsed');
    await tester.tap(findVisibleTextContaining('근로자1').first);
    await _settle(tester);
    await shot('wage_card_expanded');
  });
}
