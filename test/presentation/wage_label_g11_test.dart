// [INV1 G11 · 2026-12-07] 임금 형태·지급 주기 라벨 정본 위임 — 옛 사본과 모든 입력에서 같은 값인지 고정한다.
//   정본: Money.wageTypeLabelOrNull · Money.wageTypeLabel · PayScheduleGroupText.scheduleTypeLabelOrNull.
//   위임한 사이트(폴백은 사이트 그대로): historical_contract_detail_screen `_wageTypeLabel`(?? '임금') ·
//   user_contracts_screen `_wageTypeLabel`(?? 원 값) · create_edit_work_detail_dialog `_getWageLabelFromType`(?? '급여') ·
//   EmploymentContract*.payScheduleTypeLabel(?? '') · PaymentChangeRequestModel.scheduleTypeLabel(?? 원 값) ·
//   PaymentDueDateCalculator.label(?? '미설정').
import 'package:ALfit/models/core/payment_change_request_model.dart';
import 'package:ALfit/presentation/money_format.dart';
import 'package:ALfit/presentation/pay_schedule_group_text.dart';
import 'package:ALfit/utils/payment_due_date_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

const _inputs = <String?>[
  null, '', 'hourly', 'daily', 'monthly', 'weekly', 'per_case', 'same_day', 'next_day',
  'HOURLY', 'Daily', 'MONTHLY', 'Per_Case', ' hourly', 'x',
];

// ── 옛 사본(시험 안 대조용 · 이번 정리 전 lib 의 식 그대로) ──
String _oldMoney(String t) {
  switch (t.toLowerCase()) {
    case 'hourly':
      return '시급';
    case 'daily':
      return '일급';
    case 'monthly':
      return '월급';
    case 'per_case':
      return '건당';
    default:
      return '급여';
  }
}

String _oldHistorical(String? t) {
  switch (t) {
    case 'hourly':
      return '시급';
    case 'daily':
      return '일급';
    case 'monthly':
      return '월급';
    default:
      return '임금';
  }
}

String _oldUserContracts(String t) => switch (t) {
      'hourly' => '시급',
      'daily' => '일급',
      'monthly' => '월급',
      _ => t,
    };

String _oldCreateEdit(String t) {
  switch (t) {
    case 'hourly':
      return '시급';
    case 'daily':
      return '일급';
    case 'monthly':
      return '월급';
    default:
      return '급여';
  }
}

String? _oldSchedule(String? t) {
  switch (t) {
    case 'same_day':
      return '당일';
    case 'next_day':
      return '익일';
    case 'weekly':
      return '주급';
    case 'monthly':
      return '월급';
    default:
      return null;
  }
}

void main() {
  group('[INV1 G11] 라벨 정본 위임 = 옛 사본', () {
    test('G11-1 Money.wageTypeLabel(대소문자 무시 · per_case · 그 밖 급여) 그대로', () {
      for (final t in _inputs.whereType<String>()) {
        expect(Money.wageTypeLabel(t), _oldMoney(t), reason: t);
      }
    });

    test('G11-2 임금 형태 위임 3곳(폴백은 사이트 그대로)', () {
      for (final t in _inputs) {
        expect(Money.wageTypeLabelOrNull(t) ?? '임금', _oldHistorical(t), reason: 'historical $t');
        if (t == null) continue;
        expect(Money.wageTypeLabelOrNull(t) ?? t, _oldUserContracts(t), reason: 'user_contracts $t');
        expect(Money.wageTypeLabelOrNull(t) ?? '급여', _oldCreateEdit(t), reason: 'create_edit $t');
      }
    });

    test('G11-3 지급 주기 위임 3곳(폴백 \'\' · 원 값 · 미설정)', () {
      for (final t in _inputs) {
        expect(PayScheduleGroupText.scheduleTypeLabelOrNull(t), _oldSchedule(t), reason: '$t');
        expect(PaymentDueDateCalculator.label(t), _oldSchedule(t) ?? '미설정', reason: 'due $t');
        if (t == null) continue;
        expect(PaymentChangeRequestModel.scheduleTypeLabel(t), _oldSchedule(t) ?? t, reason: 'pcr $t');
      }
    });

    test('G11-4 묶음 이름(of)은 그대로 — 원 값 라벨과 다른 개념', () {
      expect(PayScheduleGroupText.of('same_day'), '일 지급');
      expect(PayScheduleGroupText.scheduleTypeLabelOrNull('same_day'), '당일');
    });
  });
}
