// [WORD2 · G3B_JUDG1_PU_audit_1 §4 · JUDG1_wording_batch_audit_evidence_1 §3] 급여 문맥에 남은 '확정' 말 교정 고정.
//   관리자 단계 = 미계산 · 계산 완료 · 마감 · 이체 완료(StatusPresentations.wage / WageStageText).
//   근로자 단계 = P3 그대로(정산 중 · 지급 예정) — 근로자 명세 머리는 WorkerWageStatus 한 벌에 위임.
//   지원·계약 '확정'(근무 확정)과 P3 요약 네 버킷(근무 예정/정산 중/확정/지급 완료)은 바꾸지 않는다.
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
import 'package:ALfit/services/payroll_payment_service.dart';
import 'package:ALfit/services/worker_review_targets.dart';
import 'package:ALfit/theme/role_theme.dart';
import 'package:ALfit/utils/expected_daily_wage.dart';
import 'package:ALfit/utils/wage_calculator.dart';
import 'package:ALfit/utils/withdraw_preview.dart';
import 'package:ALfit/utils/worker_earnings.dart';
import 'package:ALfit/widgets/dialogs/wage/wage_detail_dialog.dart';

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

DateTime _kst(int h, [int m = 0]) => DateTime.utc(2026, 12, 7, h, m).subtract(const Duration(hours: 9));
final _workDate = _kst(0);

ApplicationModel _app() => ApplicationModel(
    id: 'a1', uid: 'u1', toId: 't1', slotId: 's1', businessId: 'b1', businessName: 'QA 사업장', toTitle: 'QA',
    selectedWorkType: 'QA 분류', startTime: '09:00', endTime: '18:00', wage: 12000, wageType: 'hourly',
    status: 'CONFIRMED', workDate: _workDate, appliedAt: _kst(0));

WageDetailModel _wage() => WageCalculator.calculate(
    wageType: 'hourly', baseWage: 12000, workDate: _workDate, scheduledStart: '09:00', scheduledEnd: '18:00',
    actualStart: '09:00', actualEnd: '18:00');

AttendanceModel _att({
  String wageStatus = AttendanceModel.wageConfirmed,
  bool? accountReview,
  String? interimId,
}) =>
    AttendanceModel(
        id: 'a1_att', applicationId: 'a1', userId: 'u1', businessId: 'b1', businessName: 'QA 사업장',
        workDate: _workDate, workType: 'QA 분류', status: AttendanceModel.statusPresent,
        wageStatus: wageStatus, adminConfirmed: true, finalWage: 100000,
        checkInAt: _kst(9), checkOutAt: _kst(18), createdAt: _workDate, wageDetail: _wage(),
        wageAccountReviewRequired: accountReview, activeInterimSettlementId: interimId);

Future<void> _pumpDialog(WidgetTester t, AttendanceModel att, {required bool workerView}) async {
  t.view.physicalSize = const Size(392, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: workerView ? RoleTheme.workerTheme : RoleTheme.businessAdminTheme,
    home: Scaffold(
      body: WageDetailDialog(
          app: _app(), user: null, attendance: att, wage: att.wageDetail!,
          mode: WageDialogMode.confirmed, workerView: workerView),
    ),
  ));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

String _src(String p) => readAppSource(p);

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

  group('W2-1 근로자 명세 머리 = WorkerWageStatus 위임(P10)', () {
    testWidgets('정상 마감 → 지급 예정 · 최종 확정됨 없음', (t) async {
      await _pumpDialog(t, _att(), workerView: true);
      expect(findVisibleText('최종 확정됨'), findsNothing);
      expect(findVisibleText('지급 예정'), findsWidgets);
    });

    testWidgets('계좌 재확인 예외 보존 → 지급정보 확인 필요', (t) async {
      await _pumpDialog(t, _att(accountReview: true), workerView: true);
      expect(findVisibleText('지급정보 확인 필요'), findsWidgets);
      expect(findVisibleText('최종 확정됨'), findsNothing);
    });

    testWidgets('중간정산 예외 보존 → 중간정산 진행 중', (t) async {
      await _pumpDialog(t, _att(interimId: 'is1'), workerView: true);
      expect(findVisibleText('중간정산 진행 중'), findsWidgets);
      expect(findVisibleText('최종 확정됨'), findsNothing);
    });

    testWidgets('이체 → 이체 완료', (t) async {
      await _pumpDialog(t, _att(wageStatus: AttendanceModel.wageTransferred), workerView: true);
      expect(findVisibleText('이체 완료'), findsWidgets);
    });

    testWidgets('관리자 명세 머리는 그대로 마감', (t) async {
      await _pumpDialog(t, _att(), workerView: false);
      expect(findVisibleText('마감'), findsWidgets);
      expect(findVisibleText('지급 예정'), findsNothing);
    });

    test('원문에 최종 확정됨 없음', () {
      expect(_src('lib/widgets/dialogs/wage/wage_detail_dialog.dart'), isNot(contains("'최종 확정됨'")));
    });
  });

  group('W2-2 통계·월 상세·근로자별·월 개요·이체 빈 상태 = 마감/이체 완료', () {
    test('연간 통계 칸 이름', () {
      final s = _src('lib/screens/business_admin/admin_stats_screen.dart');
      expect(s, contains("label: '마감·이체 완료 근무',"));
      expect(s, isNot(contains("'급여 확정 근무'")));
    });
    test('월 상세 금액 칸', () {
      final s = _src('lib/screens/business_admin/admin_month_detail_screen.dart');
      expect(s, contains("'마감 · 0원'"));
      expect(s, contains("Text('마감 급여 없음',"));
      expect(s, isNot(contains("'확정 · 0원'")));
      expect(s, isNot(contains("Text('미확정',")));
    });
    test('근로자별 급여 내역', () {
      final s = _src('lib/screens/business_admin/payroll/payroll_worker_detail_screen.dart');
      expect(s, contains("'마감된 급여 내역이 없습니다'"));
      expect(s, contains("월 마감된 급여가 없습니다'"));
      expect(s, contains("'해당 기간에 마감된 급여 내역이 없습니다'"));
      expect(s, isNot(contains('확정된 급여')));
    });
    test('월 개요(관리자 월 급여 현황)', () {
      final s = _src('lib/screens/business_admin/payroll/payroll_overview_month_screen.dart');
      expect(s, contains(r"'마감 전 급여 ${FormatHelper.formatNumber(pending)}건이 있어요'"));
      expect(s, contains("'마감하면 이 목록에 나와요'"));
      expect(s, contains("'마감된 급여가 없습니다'"));
      expect(s, contains(r"'마감 근무 ${FormatHelper.formatNumber(worker.workDays)}건'"));
      expect(s, isNot(contains("'확정된 급여가 없습니다'")));
      expect(s, isNot(contains(r"'확정 근무 ${")));
      expect(s, isNot(contains('확정 전 급여')));
    });
    test('이체 빈 상태', () {
      final s = _src('lib/screens/business_admin/payroll/payroll_payment_dashboard_tabs.dart');
      expect(s, contains("'마감된 급여가 없거나 모두 처리되었습니다'"));
      expect(s, isNot(contains("'확정된 급여가 없거나")));
    });
  });

  group('W2-3 도움말·FAQ·투어 = 계산 → 계산 완료 → 마감 → 공개', () {
    for (final p in ['lib/screens/common/help_screen.dart', 'lib/services/help_faq_service.dart']) {
      test(p, () {
        final s = _src(p);
        expect(s, contains("'급여 계산과 마감은 어떻게 하나요?'"));
        expect(s, contains('"급여 계산"을 누르세요(계산 완료 · 근무자에게는 아직 안 보여요)'));
        expect(s, contains('"마감"을 누르면 근무자 앱에 임금명세서가 공개돼요'));
        expect(s, contains('관리자가 급여를 마감한 뒤에 보여요'));
        expect(s, isNot(contains('급여 확정은 어떻게')));
        expect(s, isNot(contains('"급여 확정"을 누르세요')));
        expect(s, isNot(contains('확정 후 근무자 앱에 임금명세서')));
        expect(s, isNot(contains('급여를 확정한 뒤')));
      });
    }
    test('투어', () {
      final s = _src('lib/screens/common/tour_screen.dart');
      expect(s, contains("'급여 계산·마감·이체 관리'"));
      expect(s, contains(r"'급여 계산부터\n마감·이체 관리까지'"));
      expect(s, contains("'급여 마감 & 임금명세서 공개'"));
      expect(s, isNot(contains('급여 확정')));
      expect(s, isNot(contains('급여를 확정하면')));
    });
  });

  group('W2-4 탈퇴·중간정산', () {
    test('탈퇴 차단 문구 — 계산 완료·마감 전 / 마감·이체 전, 해소 = 계산·마감·이체', () {
      expect(withdrawBlockLabel({'type': 'UNPAID_WAGES', 'count': 2}), '마감 또는 이체가 남은 급여 2건');
      expect(withdrawBlockLabel({'type': 'WORKED_WAGE_UNCALCULATED', 'count': 1}),
          '급여 계산 전 완료 근무 1건 — 계산·마감·이체 후 탈퇴 가능');
    });
    test('근로자 중간정산 = 지급 예정 근무일', () {
      final s = _src('lib/screens/user/interim_settlement_request_screen.dart');
      expect(s, contains("'지급 예정인 근무일 중 정산받을 날짜를 선택하세요."));
      expect(s, contains("'지급 예정인 근무일이 없거나"));
      expect(s, isNot(contains("'급여 확정된 근무일")));
    });
    test('직접 정산 제외 사유 NOT_CONFIRMED = 급여 마감 전', () {
      expect(directSettlementExcludedReasonLabels['NOT_CONFIRMED'], '급여 마감 전');
    });
  });

  group('W2-5 엑셀 예금주·리뷰·예상액·보험 설정', () {
    test('엑셀 예금주 머리 = 마감 시', () {
      final s = _src('lib/utils/payroll_excel_helper.dart');
      expect(s, contains("'예금주(마감 시)'"));
      expect(s, isNot(contains('예금주(급여확정시)')));
    });
    test('리뷰 안내 = 요청 도착 기준', () {
      expect(WorkerReviewTargets.noRequestMessage,
          '아직 작성할 리뷰 요청이 없어요 · 리뷰 요청이 오면 리뷰 관리에서 작성할 수 있어요');
    });
    test('예상액 고지 = 실제 근무와 마감 내역', () {
      expect(ExpectedWageText.disclosure, contains('최종 급여는 실제 근무와 마감 내역에 따라 달라져요.'));
      expect(ExpectedWageText.disclosure, isNot(contains('급여 확정')));
    });
    test('보험 설정 안내 = 서버 급여 계산', () {
      final s = _src('lib/screens/super_admin/insurance_rate_settings_screen.dart');
      expect(s, contains('저장값이 없으면 서버 급여 계산은 서버 내장값을'));
      expect(s, isNot(contains('서버 급여 확정')));
    });
  });

  group('W2-6 유지(바꾸지 않음)', () {
    test('P3 요약 네 버킷의 확정은 그대로', () {
      expect(EarningsBucket.values.map((b) => b.name), contains('confirmed'));
      expect(_src('lib/utils/worker_earnings.dart'), contains("EarningsBucket.confirmed => '확정',"));
    });
    test('지원 확정(근무 확정) 문구는 그대로', () {
      expect(withdrawBlockLabel({'type': 'CONFIRMED_WORKERS', 'count': 1}), '확정 근무자 1명이 있는 진행 중 공고');
    });
  });
}
