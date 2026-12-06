// [Q01 · 판정302 §3 · 12-05] 근로자 예상 금액 — 수입 상세 목록과 급여 상세가 같은 계산 한 벌.
//   이전: 목록 = CalendarHelper.expectedShiftWage(휴게 차감 · 월급/휴게 모름은 확인 필요),
//         상세 = 체류시간 × 시급(휴게 미차감) · 월급을 그대로 → 같은 근무가 두 금액.
//   EW-01 시급 + 약속 휴게 → 상세 = 목록 금액(휴게 차감)
//   EW-02 휴게 모름 · 월급 → 상세도 '금액 확인 필요'(0원 · 체류시간 금액 0)
//   EW-03 일급 → 그 금액
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/screens/user/wage_detail_screen.dart';
import 'package:ALfit/utils/calendar_helper.dart';
import 'package:ALfit/utils/format_helper.dart';

ApplicationModel _app({String wageType = 'hourly', int wage = 12000, int? breakMinutes = 60}) => ApplicationModel(
      id: 'app1',
      businessId: 'b1',
      businessName: '테스트사업장',
      toTitle: '테스트공고',
      workDate: DateTime(2026, 10, 5),
      startTime: '09:00',
      endTime: '18:00',
      uid: 'u1',
      selectedWorkType: '피킹',
      wage: wage,
      wageType: wageType,
      breakMinutes: breakMinutes,
      status: 'CONFIRMED',
      appliedAt: DateTime(2026, 10, 1),
    );

Future<void> _pump(WidgetTester t, ApplicationModel app) async {
  t.view.physicalSize = const Size(390, 1400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(home: Scaffold(body: WageDetailScreen(application: app))));
  await t.pump();
}

bool _shows(String s) => find.textContaining(s, findRichText: true).evaluate().isNotEmpty;

void main() {
  testWidgets('EW-01 시급 + 약속 휴게 → 상세 = 목록 금액', (t) async {
    final app = _app();
    final list = CalendarHelper.expectedShiftWage(app);
    expect(list, 96000, reason: '12,000 × (9시간 − 1시간)');
    await _pump(t, app);
    expect(_shows(FormatHelper.formatWage(list!)), isTrue);
    expect(_shows(FormatHelper.formatWage(108000)), isFalse, reason: '휴게 미차감 체류시간 금액');
    expect(t.takeException(), isNull);
  });

  testWidgets('EW-02 휴게 모름 · 월급 → 금액 확인 필요', (t) async {
    for (final app in [_app(breakMinutes: null), _app(wageType: 'monthly', wage: 2500000)]) {
      expect(CalendarHelper.expectedShiftWage(app), isNull);
      await _pump(t, app);
      expect(_shows('금액 확인 필요'), isTrue, reason: app.wageType);
      expect(_shows(FormatHelper.formatWage(108000)), isFalse);
      expect(_shows(FormatHelper.formatWage(2500000)), isFalse, reason: '월급을 근무 1회 금액으로 말하지 않는다');
    }
  });

  testWidgets('EW-03 일급 → 그 금액', (t) async {
    final app = _app(wageType: 'daily', wage: 130000, breakMinutes: null);
    await _pump(t, app);
    expect(_shows(FormatHelper.formatWage(130000)), isTrue);
  });
}
