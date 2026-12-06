// [12-05 급여·세금 공통화] 서버 ↔ 앱 공제 계산·요율·공제 줄 나열이 한 곳 기준에서 벗어나지 않게 막는 구조 시험.
//
//   WDP-01  골든(test/fixtures/wage_deduction_golden.json · 서버 원문으로 생성) == 앱 TaxDeductionService 계산
//           서버 쪽은 functions/test/wage_deduction_golden.test.js 가 같은 파일을 읽는다.
//   WDP-02  연도별 요율 — 서버 SRV_INSURANCE_RATES_BY_YEAR == 앱 InsuranceRateService 내장 기본값(연도 집합까지)
//   WDP-03  공제 줄 canonical — 화면·명세서·엑셀은 WageDetailModel.deductionLines / sumDeductionLines 만 나열한다
//           (공제 필드를 직접 읽는 파일은 허용 목록뿐 · 새 화면이 따로 나열하면 실패)
//   WDP-05  하루 상한 기본값 앱 == 서버 · 미리보기 상한 식
//   WDP-04  공제 줄 합 == totalCollectedDeduction · 세전 − 공제 합 == 실수령(이월·한도 넘김 포함)
import 'dart:convert';
import 'dart:io';

import 'package:ALfit/models/core/deduction_policy.dart';
import 'package:ALfit/models/core/insurance_rate_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/services/insurance_rate_service.dart';
import 'package:ALfit/services/tax_deduction_service.dart';
import 'package:flutter_test/flutter_test.dart';

WageDetailModel _base(int gross) =>
    WageDetailModel(wageType: 'hourly', baseWage: 10320, totalAmount: gross, baseAmount: gross);

Map<String, int> _pick(WageDetailModel w) => {
      'nationalPensionDeduction': w.nationalPensionDeduction,
      'healthInsuranceDeduction': w.healthInsuranceDeduction,
      'ltcInsuranceDeduction': w.ltcInsuranceDeduction,
      'employmentInsuranceDeduction': w.employmentInsuranceDeduction,
      'incomeTaxDeduction': w.incomeTaxDeduction,
      'retroactiveDeduction': w.retroactiveDeduction,
      'netWage': w.netWage,
    };

void main() {
  test('WDP-01 골든 공제 == 앱 계산(서버 원문으로 만든 값)', () {
    final golden = jsonDecode(File('test/fixtures/wage_deduction_golden.json').readAsStringSync())
        as Map<String, dynamic>;
    final cases = (golden['cases'] as List).cast<Map<String, dynamic>>();
    expect(cases.length, greaterThan(100));
    for (final c in cases) {
      final year = c['year'] as int;
      final gross = c['gross'] as int;
      final WageDetailModel got;
      switch (c['kind']) {
        case 'apply':
          got = TaxDeductionService.applyDeduction(
              base: _base(gross), taxDeductionType: c['type'] as String, workYear: year);
        case 'day9plus':
          got = TaxDeductionService.applyDay9Plus(base: _base(gross), workYear: year);
        case 'day8retro':
          got = TaxDeductionService.applyDay8Retroactive(
              day8Base: _base(gross), prevGrossTotal: c['prevGross'] as int, workYear: year);
        default:
          fail('알 수 없는 kind ${c['kind']}');
      }
      final exp = (c['expected'] as Map).map((k, v) => MapEntry(k as String, (v as num).toInt()));
      expect(_pick(got), exp, reason: '${c['kind']} ${c['type']} $year gross=$gross prev=${c['prevGross']}');
    }
  });

  test('WDP-02 연도별 요율 — 서버 표 == 앱 내장 기본값', () {
    final src = File('functions/src/wage/wage_calculate.ts').readAsStringSync();
    final block = RegExp(r'const SRV_INSURANCE_RATES_BY_YEAR[^=]*=\s*\{([\s\S]*?)\n\};').firstMatch(src);
    expect(block, isNotNull, reason: '서버 요율 표를 찾지 못함');
    final server = <int, Map<String, double>>{};
    for (final m in RegExp(r'(\d{4}):\s*\{([^}]*)\}').allMatches(block!.group(1)!)) {
      server[int.parse(m.group(1)!)] = {
        for (final kv in RegExp(r'(\w+):\s*([\d.]+)').allMatches(m.group(2)!))
          kv.group(1)!: double.parse(kv.group(2)!),
      };
    }
    final app = InsuranceRateService.localDefaultsForTest;
    expect(server.keys.toSet(), app.keys.toSet(), reason: '연도 집합이 다르다 — 새해 요율은 양쪽에 함께 넣는다');
    for (final y in server.keys) {
      final a = app[y]!;
      final appMap = <String, double>{
        'nationalPensionRate': a.nationalPensionRate,
        'healthInsuranceRate': a.healthInsuranceRate,
        'ltcInsuranceRate': a.ltcInsuranceRate,
        'employmentInsuranceRate': a.employmentInsuranceRate,
        'dailyWageExemption': a.dailyWageExemption.toDouble(),
        'dailyWorkerTaxRate': a.dailyWorkerTaxRate,
        'localIncomeTaxRate': a.localIncomeTaxRate,
        'businessIncomeRate': a.businessIncomeRate,
        'businessIncomeLocalRate': a.businessIncomeLocalRate,
      };
      expect(server[y], appMap, reason: '$y 요율');
    }
  });

  test('WDP-03 공제 필드를 직접 읽는 파일은 허용 목록뿐(나머지는 deductionLines)', () {
    const allowed = {
      'lib/models/core/wage_detail_model.dart', // canonical 정의
      'lib/services/tax_deduction_service.dart', // 계산
      'lib/screens/business_admin/dialogs/wage_confirm_dialog.dart', // 서버 응답 스냅샷 비교(나열 아님)
      'lib/screens/business_admin/dialogs/wage_confirm_dialog_actions.dart', // 소급 알림·저장값 복원(나열 아님)
      'lib/screens/payroll/payslip_period_helper.dart', // 기간 합계(호환 필드) — 나열은 deductionLines
    };
    final pat = RegExp(r'\.(nationalPensionDeduction|healthInsuranceDeduction|ltcInsuranceDeduction|'
        r'employmentInsuranceDeduction|incomeTaxDeduction|retroactiveDeduction|carriedInDeduction|deferredDeduction)\b');
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final p = f.path.replaceAll('\\', '/');
      if (!p.endsWith('.dart') || allowed.contains(p)) continue;
      final hits = pat.allMatches(f.readAsStringSync()).map((m) => m.group(1)).toSet();
      if (hits.isNotEmpty) offenders.add('$p $hits');
    }
    expect(offenders, isEmpty,
        reason: '공제 줄은 WageDetailModel.deductionLines / sumDeductionLines 로 나열한다(화면별 나열 금지)');
  });

  test('WDP-04 공제 줄 합 == 실제 공제 합 · 세전 − 공제 = 실수령(이월·한도 넘김 포함)', () {
    // 명세 §2 예: 8일째 일급 10만 · 소급 61,722 · 당일 9,717 → 상한 6만 · 11,439 다음 근무로
    final d8 = WageDetailModel(
      wageType: 'hourly', baseWage: 10320, totalAmount: 100000,
      taxDeductionType: InsuranceRateModel.typeDailyAuto8,
      nationalPensionDeduction: 4750, healthInsuranceDeduction: 3595, ltcInsuranceDeduction: 472,
      employmentInsuranceDeduction: 900, retroactiveDeduction: 61722,
      deferredDeduction: 11439, netWage: 40000,
    );
    // 다음 근무: 9일째 9,717 + 받아 온 11,439
    final d9 = WageDetailModel(
      wageType: 'hourly', baseWage: 10320, totalAmount: 100000,
      taxDeductionType: InsuranceRateModel.typeDailyAuto8,
      nationalPensionDeduction: 4750, healthInsuranceDeduction: 3595, ltcInsuranceDeduction: 472,
      employmentInsuranceDeduction: 900, carriedInDeduction: 11439, netWage: 78844,
    );
    for (final w in [d8, d9]) {
      final sum = w.deductionLines.fold<int>(0, (a, l) => a + l.amount);
      expect(sum, w.totalCollectedDeduction);
      expect(w.totalAmount - w.totalCollectedDeduction, w.effectiveNetWage);
    }
    expect(d8.totalCollectedDeduction, 60000);
    expect(d9.totalCollectedDeduction, 21156);
    // 기간 합(명세서·엑셀)도 같은 규칙 — 이월은 서로 상쇄
    final lines = WageDetailModel.sumDeductionLines([d8, d9]);
    expect(lines.any((l) => l.id == WageDeductionId.carriedIn || l.id == WageDeductionId.deferred), isTrue);
    expect(lines.fold<int>(0, (a, l) => a + l.amount), WageDetailModel.sumCollectedDeduction([d8, d9]));
    expect(WageDetailModel.sumCollectedDeduction([d8, d9]), 81156);
    // 줄 이름은 식별자로 정해진다 — 나열 순서도 고정
    expect(d8.deductionLines.map((l) => l.id).toList(), [
      WageDeductionId.pension, WageDeductionId.health, WageDeductionId.ltc,
      WageDeductionId.employment, WageDeductionId.retroactive, WageDeductionId.deferred,
    ]);
  });

  test('WDP-05 하루 상한 — 앱 기본값 == 서버 기본값 · 미리보기 상한 식 == 명세 예', () {
    final src = File('functions/src/wage/deduction_carry.ts').readAsStringSync();
    final m = RegExp(r'SRV_DEFAULT_DAILY_DEDUCTION_CAP\s*=\s*(\d+)').firstMatch(src);
    expect(int.parse(m!.group(1)!), DeductionPolicy.defaultDailyDeductionCap);
    // 명세 §2: 8일째 일급 10만 · 낼 금액 71,439 → 실수령 40,000 · 4시간 41,280 · 65,734 → 0
    expect(DeductionPolicy.previewNetWithCap(gross: 100000, totalDue: 71439), 40000);
    expect(DeductionPolicy.previewNetWithCap(gross: 41280, totalDue: 65734), 0);
    expect(DeductionPolicy.previewNetWithCap(gross: 100000, totalDue: 9717), 90283);
    // 안내 문구는 일용 8일 규칙에만 · 상한 금액이 문구에 들어 있다
    expect(DeductionPolicy.workerGuide(InsuranceRateModel.typeDailyWorker), isNull);
    expect(DeductionPolicy.workerGuide(InsuranceRateModel.typeDailyAuto8), contains('60,000원'));
    expect(DeductionPolicy.employerGuide(InsuranceRateModel.typeDailyAuto8), contains('60,000원'));
  });
}
