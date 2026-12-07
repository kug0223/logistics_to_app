// [실기기 6차 후속 · 2026-12-07] FSM_device_check_6 의 F6-1 · P9 · P8 회귀 시험.
//   F6-1: 근로자 급여 명세 창 — 연장수당 0원이어도 머리 '계약 초과 근무'(OvertimeBreakdownText.title)가 구간 줄과 함께.
//         근로자 급여 상세 화면도 같은 머리(0원이면 시간 구성 행).
//   P9 : 명세 창 '실제 출퇴근' 칸은 저장(인정) 시각 — 원본과 다르면 '인정 출퇴근' + 보조줄 '실제 출퇴근 01:31 ~ 03:07'(B9 공용).
//   P8 : 업무 편집기 시작 = 종료 — 요약칸 '총 24시간 근무' 대신 저장 차단과 같은 안내(B5 · Kst.isScheduledShiftInvalid).
// ignore_for_file: depend_on_referenced_packages
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/presentation/attendance_punch_text.dart';
import 'package:ALfit/presentation/overtime_breakdown_text.dart';
import 'package:ALfit/screens/user/wage_detail_screen.dart';
import 'package:ALfit/theme/role_theme.dart';
import 'package:ALfit/utils/wage_calculator.dart';
import 'package:ALfit/widgets/dialogs/wage/wage_detail_dialog.dart';
import 'package:ALfit/widgets/pickers/create_edit_work_detail_dialog.dart';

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

// 기기 6차 표본: 12/7 예정 02:30~03:00 · 인정 02:00~03:00(실제 01:31~03:07) · 시급 12,000 · 계약 초과 30분(1배) · 연장수당 0원.
DateTime _kst(int h, [int m = 0]) => DateTime.utc(2026, 12, 7, h, m).subtract(const Duration(hours: 9));
final _workDate = _kst(0);

ApplicationModel _app() => ApplicationModel(
    id: 'a1', uid: 'u1', toId: 't1', slotId: 's1', businessId: 'b1', businessName: 'QA 사업장', toTitle: 'QA',
    selectedWorkType: 'QA 분류', startTime: '02:30', endTime: '03:00', wage: 12000, wageType: 'hourly',
    status: 'CONFIRMED', workDate: _workDate, appliedAt: _kst(0));

WageDetailModel _wage() => WageCalculator.calculate(
    wageType: 'hourly', baseWage: 12000, workDate: _workDate, scheduledStart: '02:30', scheduledEnd: '03:00',
    actualStart: '02:00', actualEnd: '03:00');

AttendanceModel _att({bool withOriginal = true}) => AttendanceModel(
    id: 'a1_att', applicationId: 'a1', userId: 'u1', businessId: 'b1', businessName: 'QA 사업장',
    workDate: _workDate, workType: 'QA 분류', status: AttendanceModel.statusPresent,
    wageStatus: AttendanceModel.wageConfirmed, adminConfirmed: true, finalWage: 18000,
    checkInAt: _kst(2), checkOutAt: _kst(3),
    originalCheckInAt: withOriginal ? _kst(1, 31) : null,
    originalCheckOutAt: withOriginal ? _kst(3, 7) : null,
    createdAt: _workDate, wageDetail: _wage());

Future<void> _pumpDialog(WidgetTester t, AttendanceModel att) async {
  t.view.physicalSize = const Size(392, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: RoleTheme.workerTheme,
    home: Scaffold(
      body: WageDetailDialog(app: _app(), user: null, attendance: att, wage: att.wageDetail!, mode: WageDialogMode.confirmed),
    ),
  ));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

WorkDetailData _work(String start, String end, {String wageType = 'hourly', int wage = 12000}) => WorkDetailData(
      wdId: 'wd1', workTypeId: 'wt1', workType: '상하차', workTypeIcon: 'box', workTypeColor: '#000000',
      workTypeBackgroundColor: '#FFFFFF', wage: wage, wageType: wageType, requiredCount: 1,
      startTime: start, endTime: end, payScheduleType: 'next_day');

Future<void> _openEditor(WidgetTester t, WorkDetailData work) async {
  t.view.physicalSize = const Size(400, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    home: Builder(
      builder: (ctx) => Scaffold(
        body: ElevatedButton(
          onPressed: () => WorkDetailDialog.showEditDialog(context: ctx, work: work, businessWorkTypes: const []),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await initializeDateFormatting('ko_KR');
    final f = File('assets/fonts/NotoSansKR-Regular.ttf');
    if (f.existsSync()) {
      final loader = FontLoader('NotoSansKR')..addFont(f.readAsBytes().then((b) => ByteData.view(b.buffer)));
      await loader.load();
    }
  });

  test('D6-0 표본 전제: 계약 초과 30분 = 1배 구간 · 연장수당 0원', () {
    final w = _wage();
    expect(w.hasCanonicalExtraWorkBreakdown, isTrue);
    expect(w.contractExcessMinutes, 30);
    expect(w.extraWork1xMinutes, 30);
    expect(w.overtimeAmount, 0);
  });

  group('F6-1 계약 초과 머리', () {
    testWidgets('D6-1 명세 창: 연장수당 0원이어도 머리 + 구간 줄 · "0원" 금액 없음', (t) async {
      await _pumpDialog(t, _att());
      expect(findVisibleText(OvertimeBreakdownText.title), findsOneWidget, reason: '머리 없이 구간 줄만 남으면 안 된다');
      expect(find.text('· ${OvertimeBreakdownText.within8h}'), findsOneWidget);
      expect(findVisibleText('연장 근무수당'), findsNothing);
      // 머리 줄 안에 금액 글자가 없다(0원 표시 생략 · Phase 7.1)
      final head = find.ancestor(of: findVisibleText(OvertimeBreakdownText.title), matching: find.byType(Row)).first;
      expect(find.descendant(of: head, matching: find.text('0원')), findsNothing);
    });

    testWidgets('D6-2 급여 상세 화면: 0원이어도 같은 머리 행 · 펼치면 구간 줄', (t) async {
      t.view.physicalSize = const Size(392, 3000);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        theme: RoleTheme.workerTheme,
        home: WageDetailScreen(application: _app(), attendance: _att()),
      ));
      await t.pump(const Duration(milliseconds: 100));
      final head = find.text(OvertimeBreakdownText.title);
      expect(head, findsOneWidget);
      expect(find.text('30분'), findsWidgets);
      await t.tap(head);
      await t.pump();
      expect(find.textContaining('· ${OvertimeBreakdownText.within8h}'), findsOneWidget);
    });

    test('D6-3 구조: 두 근로자 화면 모두 공용 머리 · 연장수당 > 0 조건 안에 갇히지 않음', () {
      final dlg = File('lib/widgets/dialogs/wage/wage_detail_dialog_sections.dart').readAsStringSync();
      expect(dlg.contains('label: OvertimeBreakdownText.title'), isTrue);
      final scr = File('lib/screens/user/wage_detail_screen.dart').readAsStringSync();
      expect(scr.contains('label: OvertimeBreakdownText.title'), isTrue);
      expect(scr.contains("addPayRow('연장 근무수당', wd.overtimeAmount, formula: buf"), isFalse);
    });
  });

  group('P9 인정·실제 출퇴근', () {
    test('D6-4 pairLabel: 다르면 인정 출퇴근 · 같거나 원본 없으면 출퇴근', () {
      expect(AttendancePunchText.pairLabel(checkIn: '02:00', checkOut: '03:00', originalCheckIn: '01:31', originalCheckOut: '03:07'),
          '인정 출퇴근');
      expect(AttendancePunchText.pairLabel(checkIn: '02:00', checkOut: '03:00', originalCheckIn: '02:00', originalCheckOut: '03:07'),
          '인정 출퇴근');
      expect(AttendancePunchText.pairLabel(checkIn: '02:00', checkOut: '03:00', originalCheckIn: '02:00:12', originalCheckOut: '03:00'),
          '출퇴근');
      expect(AttendancePunchText.pairLabel(checkIn: '02:00', checkOut: '03:00'), '출퇴근');
    });

    testWidgets('D6-5 명세 창: 인정 02:00 은 "인정 출퇴근" · 원본은 "실제 출퇴근 01:31 ~ 03:07"', (t) async {
      await _pumpDialog(t, _att());
      expect(findVisibleText('인정 출퇴근'), findsOneWidget);
      expect(find.text('실제 출퇴근 01:31 ~ 03:07'), findsOneWidget);
      expect(findVisibleText('실제 출퇴근'), findsNothing, reason: '인정 시각에 실제 이름표 금지');
    });

    testWidgets('D6-6 명세 창: 원본 없음(옛 기록) = "출퇴근" · 보조줄 없음', (t) async {
      await _pumpDialog(t, _att(withOriginal: false));
      expect(findVisibleText('출퇴근'), findsOneWidget);
      expect(find.textContaining('실제 출퇴근'), findsNothing);
    });
  });

  group('P8 시작=종료 요약칸', () {
    testWidgets('D6-7 같은 시각 = 무효 안내 · 24시간 아님', (t) async {
      await _openEditor(t, _work('10:00', '10:00'));
      expect(find.byKey(const ValueKey('work-detail-shift-invalid-notice')), findsOneWidget);
      expect(find.text('시작 시간과 종료 시간이 같을 수 없습니다'), findsOneWidget);
      expect(findVisibleTextContaining('24시간'), findsNothing);
    });

    testWidgets('D6-8 정상·야간은 요약 그대로(09:00~18:00 · 22:00~06:00)', (t) async {
      await _openEditor(t, _work('09:00', '18:00'));
      expect(find.textContaining('총 9시간 근무'), findsOneWidget);
      expect(find.byKey(const ValueKey('work-detail-shift-invalid-notice')), findsNothing);
    });

    testWidgets('D6-9 야간 넘김 요약 그대로', (t) async {
      await _openEditor(t, _work('22:00', '06:00'));
      expect(find.textContaining('총 8시간 근무'), findsOneWidget);
    });

    testWidgets('D6-10 일급 + 같은 시각: 24시간 기준 최저임금·8시간 초과 힌트 없음', (t) async {
      await _openEditor(t, _work('10:00', '10:00', wageType: 'daily', wage: 100000));
      expect(find.byKey(const ValueKey('work-detail-shift-invalid-notice')), findsOneWidget);
      expect(find.textContaining('8시간'), findsNothing);
      expect(find.textContaining('최저'), findsNothing);
    });
  });
}
