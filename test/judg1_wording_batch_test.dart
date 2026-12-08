// ignore_for_file: depend_on_referenced_packages
// [JUDG1 · 2026-12-07] Codex 용어·표기 판정 묶음 회귀.
//   J4  관리자 calculated = '계산 완료' · confirmed = '마감' · 작업 = '급여 계산/계산 취소' · 근로자 P3 유지
//       (DEVICE6_followup_audit_1 §4 J4)
//   J2  관리자 급여 창 — 연장수당 0원이어도 '계약 초과 근무' 머리·시간·구간 표시, 금액 칸만 비움 (§4 J2)
//   J5  마감 탭에도 휴게 칩(0분 포함) — 직접 편집은 미계산만 (§4 J5)
//   J1  임금명세서 PDF canonical 연장 문구 = OvertimeBreakdownText (§4 J1)
//   X1  엑셀 '지급 주기 / 일 지급·주 지급·월 지급' (INV1_result_same_cleanup_audit_1 :71)
//   W3  월급·일급 상세에도 실제 근무기간 + 지급 예정일 (DECIDE1_accepted_batch_audit_1 §4.3)
//   PM2 알림 권한 모름·오류 → 사용자 문서 재조회 1회(+오류 재시도 1회) 뒤 재판정 (DECIDE1 감사 §4.1)
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/permissions/admin_permissions.dart';
import 'package:ALfit/presentation/status_presentation.dart';
import 'package:ALfit/presentation/status_tables.dart';
import 'package:ALfit/presentation/wage_stage_text.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/dialogs/wage_confirm_dialog.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart';
import 'package:ALfit/screens/common/notification_screen.dart';
import 'package:ALfit/utils/payroll_excel_helper.dart';
import 'package:ALfit/utils/wage_calculator.dart';

import 'support/app_source.dart';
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
      role: UserRole.BUSINESS_ADMIN, businessId: kBiz, managedBusinessIds: const [kBiz], createdAt: DateTime(2026, 1, 1));
  @override
  VoidCallback watchBusinessPermissions(String businessId) => () {};
}

ApplicationModel _app() => ApplicationModel(
    id: 'wa1', uid: 'wu1', toId: 'to1', slotId: 'slot1', businessId: kBiz, businessName: '강남 물류센터',
    toTitle: '단기 모집', selectedWorkType: '상하차', wdId: 'wd1', startTime: '09:00', endTime: '18:00',
    wage: 12000, wageType: 'hourly', status: 'CONFIRMED', workDate: kDate, appliedAt: DateTime(2026, 9, 27));

WageDetailModel _calc({int breakMinutes = 60}) => WageCalculator.calculate(
        wageType: 'hourly', baseWage: 12000, workDate: kDate, scheduledStart: '09:00', scheduledEnd: '18:00',
        actualStart: '09:00', actualEnd: '18:00', breakMinutes: breakMinutes)
    .copyWith(calculatedAt: DateTime(2026, 9, 29, 19), calculatedBy: 'owner1', taxDeductionType: 'none');

AttendanceModel _att(String wageStatus, {WageDetailModel? wage}) => AttendanceModel(
    id: 'att_wa1', applicationId: 'wa1', userId: 'wu1', businessId: kBiz, businessName: '강남 물류센터',
    workDate: kDate, workType: '상하차', status: AttendanceModel.statusPresent, wageStatus: wageStatus,
    adminConfirmed: true, checkInAt: DateTime(2026, 9, 29, 9), checkOutAt: DateTime(2026, 9, 29, 18),
    createdAt: kDate,
    wageDetail: wageStatus == AttendanceModel.wagePending ? null : (wage ?? _calc()));

Future<void> _pumpDialog(WidgetTester tester, AttendanceModel att, {int breakMinutes = 60}) async {
  tester.view.physicalSize = const Size(392, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final w = _app();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(ChangeNotifierProvider<UserProvider>(
    create: (_) => _Owner(),
    child: MaterialApp(
      home: Scaffold(
        body: WageConfirmDialog(
          date: kDate, businessId: kBiz, businessName: '강남 물류센터', workers: [w],
          attendanceMap: {w.id: att},
          userMap: {'wu1': UserModel(uid: 'wu1', username: 'wu1', name: '김근로', email: 'wu1@test.local', role: UserRole.USER)},
          workDetailTimeMap: {'상하차_09:00_18:00': <String, dynamic>{'breakMinutes': breakMinutes, 'wage': 12000, 'wageType': 'hourly', 'requiredCount': 3, 'taxDeductionType': 'none'}},
        ),
      ),
    ),
  ));
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _openTab(WidgetTester tester, String label) async {
  await tester.tap(findVisibleText(label).first);
  await _settle(tester);
}

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(findVisibleTextContaining('김근로').first);
  await _settle(tester);
}

Finder _breakChipText() => find.byWidgetPredicate((w) =>
    w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').replaceAll('⁠', '').startsWith('무급휴게'));

Finder _exactText(String s) => find.byWidgetPredicate((w) =>
    w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').replaceAll('⁠', '').trim() == s);

/// 주석·debugPrint 를 뺀 소스 줄.
List<String> _codeLines(String src) => src
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//') && !l.contains('debugPrint('))
    .toList();

// ── PM-2 시험용 사용자 공급자 ─────────────────────────────────
class _ScopeUp extends UserProvider {
  _ScopeUp(this.onRefresh);
  final void Function(_ScopeUp up) onRefresh;
  int refreshCalls = 0;
  UserModel? user = UserModel(
      uid: 'owner1', username: 'owner1', name: '박사장', email: 'owner1@alfit.local',
      role: UserRole.BUSINESS_ADMIN, managedBusinessIds: const ['b_old'], createdAt: DateTime(2026, 1, 1));
  @override
  UserModel? get currentUser => user;
  @override
  VoidCallback watchBusinessPermissions(String businessId) => () {};
  @override
  Future<void> refreshAdminScopeState() async {
    refreshCalls++;
    onRefresh(this);
  }
}

void main() {
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  // ═════════════════════════════ J4 ═════════════════════════════
  group('J4 관리자 단계 이름', () {
    test('J4-1 급여 표 — 관리자 calculated=계산 완료 · confirmed=마감 / 근로자 P3 정산 중 · 지급 예정 유지', () {
      final S = StatusPresentations.ofWage;
      expect(S(AttendanceModel.wagePending).label, '미계산');
      expect(S(AttendanceModel.wageCalculated).label, '계산 완료');
      expect(S(AttendanceModel.wageConfirmed).label, '마감');
      expect(S(AttendanceModel.wageTransferred).label, '이체 완료');
      const wk = StatusAudience.worker;
      expect(S(AttendanceModel.wageCalculated, audience: wk).label, '정산 중');
      expect(S(AttendanceModel.wageConfirmed, audience: wk).label, '지급 예정');
      expect(S(AttendanceModel.wageTransferred, audience: wk).label, '이체 완료');
      expect(S(AttendanceModel.wagePending, audience: wk).label, '미계산');
      expect((WageStageText.calculate, WageStageText.cancelCalculate, WageStageText.close, WageStageText.cancelClose),
          ('급여 계산', '계산 취소', '마감', '마감 취소'));
      expect(WageStageText.closeDisclosure, '마감하면 근로자에게 공개돼요');
    });

    testWidgets('J4-2 급여 창 탭 이름 = 미계산 · 계산 완료 · 마감 (확정 낱말 없음)', (tester) async {
      await _pumpDialog(tester, _att(AttendanceModel.wageCalculated));
      expect(findVisibleText('미계산'), findsWidgets);
      expect(findVisibleText('계산 완료'), findsWidgets);
      expect(findVisibleText('마감'), findsWidgets);
      expect(findVisibleText('미확정'), findsNothing);
      expect(findVisibleText('확정'), findsNothing);
    });

    testWidgets('J4-3 미계산 탭 버튼 = 급여 계산', (tester) async {
      await _pumpDialog(tester, _att(AttendanceModel.wagePending));
      expect(findVisibleTextContaining('급여 계산 ('), findsWidgets);
      expect(findVisibleTextContaining('급여 확정'), findsNothing);
      expect(findVisibleTextContaining('일괄 확정'), findsNothing);
    });

    // [F7-1 · 기기 7차] 계산 완료 탭 되돌리기 버튼 글자가 '취소' 로 남아 있었다 — 짝 = 마감 탭 '마감 취소'.
    testWidgets('J4-3b 계산 완료 탭 되돌리기 버튼 = 계산 취소 (맨 \'취소\' 없음)', (tester) async {
      await _pumpDialog(tester, _att(AttendanceModel.wageCalculated));
      await _openTab(tester, '계산 완료');
      expect(findVisibleText(WageStageText.cancelCalculate), findsOneWidget);
      expect(findVisibleText('취소'), findsNothing);
    });

    testWidgets('J4-4 마감 탭 머리 줄·칩 = 마감 (최종확정·송금완료 없음)', (tester) async {
      await _pumpDialog(tester, _att(AttendanceModel.wageConfirmed));
      await _openTab(tester, '마감');
      expect(findVisibleTextContaining('마감 1명'), findsOneWidget);
      expect(findVisibleTextContaining('최종확정'), findsNothing);
      expect(findVisibleTextContaining('송금완료'), findsNothing);
    });

    test('J4-5 급여 창 소스 — 화면 문구에 확정 단계 낱말 0', () {
      for (final f in [
        'lib/screens/business_admin/dialogs/wage_confirm_dialog.dart',
        'lib/screens/business_admin/dialogs/wage_confirm_dialog_actions.dart',
        'lib/screens/business_admin/dialogs/wage_confirm_dialog_sections.dart',
        'lib/screens/business_admin/dialogs/wage_confirm_dialog_tabs.dart',
      ]) {
        for (final l in _codeLines(readAppSource(f))) {
          for (final bad in ["'미확정", "'확정'", '최종확정', '급여 확정', '송금완료', '확정 탭', '일괄 확정']) {
            expect(l.contains(bad), isFalse, reason: '$f: $l');
          }
        }
      }
    });

    test('J4-6 당일 명단 칩·근태 통계 칩 = 급여 표 이름', () {
      final src = readAppSource('lib/screens/business_admin/dialogs/attendance_status_dialog.dart');
      expect(src.contains("'최종확정"), isFalse);
      expect(src.contains("'급여확정"), isFalse);
      expect(src.contains('StatusPresentations.ofWage(AttendanceModel.wageCalculated).label'), isTrue);
      expect(src.contains('StatusPresentations.ofWage(AttendanceModel.wageConfirmed).label'), isTrue);
      final model = readAppSource('lib/models/core/attendance_model.dart');
      expect(model.contains('StatusPresentations.wage[wageStatus]'), isTrue, reason: 'wageStatusLabel = 관리자 표');
    });
  });

  // ═════════════════════════════ J2 ═════════════════════════════
  group('J2 관리자 0원 연장 구역', () {
    WageDetailModel canonical({required int amount}) =>
        _calc().copyWith(contractExcessMinutes: 30, premiumOvertimeMinutes: 0, overtimeAmount: amount);

    testWidgets('J2-1 연장수당 0원 — 머리+시간+구간 보이고 금액 칸 없음', (tester) async {
      final wage = canonical(amount: 0);
      expect(wage.hasCanonicalExtraWorkBreakdown, isTrue);
      await _pumpDialog(tester, _att(AttendanceModel.wageCalculated, wage: wage));
      await _openTab(tester, '계산 완료');
      await _expand(tester);
      expect(findVisibleTextContaining('계약 초과 근무  30분'), findsOneWidget);
      expect(findVisibleTextContaining('8시간 이내 · 1배  30분'), findsOneWidget);
      expect(_exactText('0원'), findsNothing, reason: '0원 금액 칸은 비운다');
    });

    testWidgets('J2-2 연장수당 양수 — 머리+금액', (tester) async {
      await _pumpDialog(tester, _att(AttendanceModel.wageCalculated, wage: canonical(amount: 6000)));
      await _openTab(tester, '계산 완료');
      await _expand(tester);
      expect(findVisibleTextContaining('계약 초과 근무  30분'), findsOneWidget);
      expect(_exactText('6,000원'), findsOneWidget);
    });

    testWidgets('J2-3 초과 0분 — 구역 없음(새로 만들지 않는다)', (tester) async {
      await _pumpDialog(tester,
          _att(AttendanceModel.wageCalculated, wage: _calc().copyWith(contractExcessMinutes: 0, premiumOvertimeMinutes: 0)));
      await _openTab(tester, '계산 완료');
      await _expand(tester);
      expect(findVisibleTextContaining('계약 초과 근무'), findsNothing);
    });
  });

  // ═════════════════════════════ J5 ═════════════════════════════
  group('J5 휴게 칩 마감 탭', () {
    testWidgets('J5-1 마감 — 휴게 0분도 칩 표시 · 편집 표시 없음 · 탭해도 휴게 시트 아님', (tester) async {
      await _pumpDialog(tester, _att(AttendanceModel.wageConfirmed, wage: _calc(breakMinutes: 0)), breakMinutes: 0);
      await _openTab(tester, '마감');
      await _expand(tester);
      expect(_breakChipText(), findsOneWidget);
      expect(findVisibleTextContaining('무급휴게 0h'), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      await tester.tap(_breakChipText().first);
      await _settle(tester);
      expect(find.textContaining('추가 무급휴게'), findsNothing);
    });

    testWidgets('J5-2 계산 완료 — 휴게 0분 칩 표시(같은 방식)', (tester) async {
      await _pumpDialog(tester, _att(AttendanceModel.wageCalculated, wage: _calc(breakMinutes: 0)), breakMinutes: 0);
      await _openTab(tester, '계산 완료');
      await _expand(tester);
      expect(findVisibleTextContaining('무급휴게 0h'), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
    });
  });

  // ═════════════════════════════ J1 ═════════════════════════════
  test('J1 PDF canonical 연장 문구 = OvertimeBreakdownText · 금액 공란 · legacy/기간 합산 보존', () {
    final src = readAppSource('lib/screens/payroll/payslip_pdf_builder.dart');
    expect(src.contains('계약시간 초과 (1배)'), isFalse);
    expect(src.contains("'8시간 초과 (1.5배)'"), isFalse);
    // 근무 시간 요약 canonical
    final work = src.substring(src.indexOf('// 연장 근무 — canonical 분기'), src.indexOf('// LEGACY PATH'));
    expect(work.contains('addRow(OvertimeBreakdownText.title'), isTrue);
    expect(work.contains("'· \${OvertimeBreakdownText.within8h}'"), isTrue);
    expect(work.contains("'· \${OvertimeBreakdownText.over8h}'"), isTrue);
    // 지급 내역 canonical — 단일 금액 합계 금지(금액 칸 '')
    final payStart = src.indexOf('// 연장 근무수당 — canonical 분기');
    final pay = src.substring(payStart, src.indexOf('// LEGACY PATH', payStart));
    expect(RegExp(r"OvertimeBreakdownText\.title,\s*'',").hasMatch(pay), isTrue);
    expect(pay.contains('overtimeAmount)'), isFalse, reason: 'canonical 지급 내역에 합계 금액 행 없음');
    // legacy · 기간 합산 문구 보존
    expect(src.contains("addRow('연장 근무', _fmtMin(wd.overtimeMinutes))"), isTrue);
    expect(src.contains("'연장 근무수당',"), isTrue);
    expect(src.contains("_cell('연장 근무', ts), _cell(_fmtMin(d.totalOvertimeMinutes), ts)"), isTrue);
    expect(src.contains("_payRow('연장 근무수당', _fmtWon(d.totalOvertimeAmount)"), isTrue);
  });

  // ═════════════════════════════ X1 ═════════════════════════════
  test('X1 엑셀 지급 주기 열 = 지급 주기 / 일 지급·주 지급·월 지급', () {
    expect(payrollExcelPayScheduleHeader, '지급 주기');
    expect(payrollExcelPayScheduleLabel('same_day'), '일 지급');
    expect(payrollExcelPayScheduleLabel('next_day'), '일 지급');
    expect(payrollExcelPayScheduleLabel('weekly'), '주 지급');
    expect(payrollExcelPayScheduleLabel('monthly'), '월 지급');
    expect(payrollExcelPayScheduleLabel(null), '');
    expect(payrollExcelPayScheduleLabel('zzz'), '');
    final src = readAppSource('lib/utils/payroll_excel_helper.dart');
    expect(src.contains("'급여형태'"), isFalse);
    expect(src.contains("=> '일급'"), isFalse);
    expect(src.contains('PayScheduleGroupText.of(type)'), isTrue);
  });

  // ═════════════════════════════ W3 ═════════════════════════════
  group('W3 월급·일급 상세 지급 예정일·실제 근무기간', () {
    DateTime kstMid(int y, int m, int d) => DateTime.utc(y, m, d).subtract(const Duration(hours: 9));
    AttendanceModel rec(String id, DateTime day, String schedule, {DateTime? due}) => AttendanceModel.fromMap({
          'applicationId': 'app_$id', 'userId': 'w1', 'businessId': 'b1', 'businessName': '[합성] 사업장',
          'workDate': Timestamp.fromDate(day), 'workType': '분류', 'createdAt': Timestamp.fromDate(DateTime.utc(2026, 12, 1)),
          'status': 'present', 'wageStatus': 'confirmed', 'finalWage': 80000,
          'checkIn': Timestamp.fromDate(day.add(const Duration(hours: 9))),
          'checkOut': Timestamp.fromDate(day.add(const Duration(hours: 18))),
          if (due != null) 'paymentDueDate': Timestamp.fromDate(due),
          'wageDetail': {
            'wageType': 'hourly', 'workMinutes': 480, 'totalAmount': 80000, 'netWage': 80000,
            'payScheduleType': schedule,
            'calculatedAt': Timestamp.fromDate(DateTime.utc(2026, 12, 5)),
            'confirmedAt': Timestamp.fromDate(DateTime.utc(2026, 12, 5)),
          },
        }, id);

    Future<void> pump(WidgetTester t, List<AttendanceModel> recs) async {
      t.view.physicalSize = const Size(411, 4000);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(ChangeNotifierProvider<UserProvider>(
        create: (_) => _Owner(),
        child: MaterialApp(
          home: debugWorkerPayDetailScreen(workerName: '김지현', records: recs, businessId: 'b1'),
        ),
      ));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
    }

    testWidgets('W3-1 월 지급 — 실제 근무기간 + 지급 예정일, 단일 주차 라벨 없음', (t) async {
      final due = kstMid(2027, 1, 10);
      await pump(t, [rec('a', kstMid(2026, 12, 1), 'monthly', due: due), rec('b', kstMid(2026, 12, 15), 'monthly', due: due)]);
      expect(findVisibleTextContaining('12/1 ~ 12/15 근무'), findsOneWidget);
      expect(findVisibleTextContaining('1/10 지급 예정'), findsOneWidget);
      expect(findVisibleTextContaining('주차'), findsNothing);
    });

    testWidgets('W3-2 일 지급 — 예정일 없으면 미정', (t) async {
      await pump(t, [rec('a', kstMid(2026, 12, 3), 'same_day')]);
      expect(findVisibleTextContaining('12/3 근무'), findsOneWidget);
      expect(findVisibleTextContaining('지급 예정일 미정'), findsOneWidget);
      expect(findVisibleTextContaining('주차'), findsNothing);
    });

    testWidgets('W3-3 주 지급 단일 주 — 기존 주차 라벨 유지', (t) async {
      await pump(t, [rec('a', kstMid(2026, 12, 8), 'weekly'), rec('b', kstMid(2026, 12, 9), 'weekly')]);
      expect(findVisibleTextContaining('주차 · 12/8 ~ 12/9 근무'), findsOneWidget);
    });
  });

  // ═════════════════════════════ PM-2 ═════════════════════════════
  group('PM-2 알림 권한 재판정 전 사업장 목록 재조회', () {
    PermissionCheck Function(AdminPermissions) script(List<PermissionCheck> seq, _ScopeUp Function() up) =>
        (_) => seq[up().refreshCalls.clamp(0, seq.length - 1)];

    test('PM2-1 바로 허용/거부면 재조회 0', () async {
      late _ScopeUp up;
      up = _ScopeUp((_) {});
      expect(await awaitAdminCheckWithScopeRefresh(up, (_) => PermissionCheck.allowed, 'b1'), PermissionCheck.allowed);
      expect(await awaitAdminCheckWithScopeRefresh(up, (_) => PermissionCheck.denied, 'b1'), PermissionCheck.denied);
      expect(up.refreshCalls, 0);
    });

    test('PM2-2 낡은 목록(모름) → 재조회 1회 뒤 허용', () async {
      late _ScopeUp up;
      up = _ScopeUp((_) {});
      final r = await awaitAdminCheckWithScopeRefresh(
          up, script([PermissionCheck.unknown, PermissionCheck.allowed], () => up), 'b_new');
      expect(r, PermissionCheck.allowed);
      expect(up.refreshCalls, 1);
    });

    test('PM2-3 읽기 오류 → 1회 재시도 뒤 재판정', () async {
      late _ScopeUp up;
      up = _ScopeUp((_) {});
      final r = await awaitAdminCheckWithScopeRefresh(
          up, script([PermissionCheck.error, PermissionCheck.error, PermissionCheck.allowed], () => up), 'b_new');
      expect(r, PermissionCheck.allowed);
      expect(up.refreshCalls, 2);
    });

    test('PM2-4 계속 모름 → 최대 2회 읽고 모름(임시 허용·무한 재시도 없음)', () async {
      late _ScopeUp up;
      up = _ScopeUp((_) {});
      final r = await awaitAdminCheckWithScopeRefresh(up, (_) => PermissionCheck.unknown, 'b_new');
      expect(r, PermissionCheck.unknown);
      expect(up.refreshCalls, adminScopeRefreshAttempts);
      expect(adminScopeRefreshAttempts, 2);
    });

    test('PM2-5 재조회 중 계정 전환 → 이전 판정 쓰지 않고 모름', () async {
      late _ScopeUp up;
      up = _ScopeUp((u) => u.user = UserModel(
          uid: 'other', username: 'other', name: '다른', email: 'o@alfit.local',
          role: UserRole.BUSINESS_ADMIN, managedBusinessIds: const ['b_new'], createdAt: DateTime(2026, 1, 1)));
      final r = await awaitAdminCheckWithScopeRefresh(
          up, script([PermissionCheck.unknown, PermissionCheck.allowed], () => up), 'b_new');
      expect(r, PermissionCheck.unknown);
      expect(up.refreshCalls, 1);
    });

    test('PM2-6 실제 공용 판정 — 메모리 목록에 없던 사업장이 재조회 뒤 목록에 들면 허용', () async {
      final up = _ScopeUp((u) => u.user = UserModel(
          uid: 'owner1', username: 'owner1', name: '박사장', email: 'owner1@alfit.local',
          role: UserRole.BUSINESS_ADMIN, managedBusinessIds: const ['b_old', 'b_new'], createdAt: DateTime(2026, 1, 1)));
      expect(AdminPermissions.fromUserProvider(up).checkMember('b_new'), PermissionCheck.unknown,
          reason: '사장 목록 밖 = 모름(기존 공용 계약)');
      final r = await awaitAdminCheckWithScopeRefresh(up, (ap) => ap.checkMember('b_new'), 'b_new');
      expect(r, PermissionCheck.allowed);
      expect(up.refreshCalls, 1);
    });
  });
}
