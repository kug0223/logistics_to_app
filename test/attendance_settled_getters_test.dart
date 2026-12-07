// [B7 공용 계약 · 개념 지도 판정 §1 · 2026-12-07] isWageSettled · settledNet · isPayableNow 는 서로 다른 질문이다.
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';

AttendanceModel _a({String wageStatus = 'pending', int? finalWage, WageDetailModel? wd, String status = AttendanceModel.statusPresent, String? lock}) =>
    AttendanceModel(
      id: 'a1', applicationId: 'app', userId: 'u1', businessId: 'b1', businessName: 'B',
      workDate: DateTime.utc(2026, 9, 1), workType: '사무', status: status,
      createdAt: DateTime.utc(2026, 9, 1), wageStatus: wageStatus, finalWage: finalWage, wageDetail: wd,
      activeInterimSettlementId: lock,
    );

final _wd = WageDetailModel(wageType: 'hourly', baseWage: 10320, totalAmount: 100000, netWage: 91000);

void main() {
  test('isWageSettled = confirmed ∥ transferred', () {
    expect(_a(wageStatus: 'confirmed').isWageSettled, isTrue);
    expect(_a(wageStatus: 'transferred').isWageSettled, isTrue);
    expect(_a(wageStatus: 'calculated').isWageSettled, isFalse);
    expect(_a(wageStatus: 'pending').isWageSettled, isFalse);
  });

  test('settledNet — 실수령 우선 · 옛 기록 finalWage fallback · calculated 잔류값 비공개 · 누락은 null', () {
    expect(_a(wageStatus: 'confirmed', finalWage: 100000, wd: _wd).settledNet, _wd.effectiveNetWage);
    expect(_a(wageStatus: 'transferred', finalWage: 80000).settledNet, 80000, reason: '옛 확정 기록');
    expect(_a(wageStatus: 'calculated', finalWage: 100000, wd: _wd).settledNet, isNull);
    expect(_a(wageStatus: 'confirmed').settledNet, isNull, reason: '금액 누락은 0 으로 만들지 않는다');
  });

  test('isPayableNow — 이체 대상 ∧ 중간정산 잠금 아님', () {
    expect(_a(wageStatus: 'confirmed', finalWage: 1).isPayableNow, isTrue);
    expect(_a(wageStatus: 'confirmed', finalWage: 1, lock: 'isr1').isPayableNow, isFalse);
    expect(_a(wageStatus: 'confirmed', finalWage: 1, lock: '').isPayableNow, isTrue, reason: '빈 문자열은 잠금 아님(서버와 같다)');
    expect(_a(wageStatus: 'transferred', finalWage: 1).isPayableNow, isFalse);
    expect(_a(wageStatus: 'confirmed', finalWage: 0, status: AttendanceModel.statusNoShow).isPayableNow, isFalse);
    // 중간정산 잠금이어도 확정 실수령(역사 합)은 그대로
    expect(_a(wageStatus: 'confirmed', finalWage: 5, lock: 'isr1').settledNet, 5);
  });
}
