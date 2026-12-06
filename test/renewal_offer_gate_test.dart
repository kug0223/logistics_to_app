// [12-06 감사2 C5] 연장 제안 문지기 — 서버 callableCreateRenewalProposal 거래 안 판정과 같은 조건.
//   ROG-1 서명 끝난 장기 확정 = 보낼 수 있음
//   ROG-2 서명 대기(CONTRACT_PENDING) — 결정 대상에는 남지만 제안은 막는다
//   ROG-3 퇴사·해지 승인 · 이미 결정 · 근무 요일 없음 = 막는다
//   ROG-4 서버 원문에 같은 조건이 있다(조건이 갈라지면 깨진다)
//   ROG-5 화면 연결 — 단건 제안·일괄 연장 모두 이 문지기를 거친다
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/utils/renewal_decision_state.dart';

ApplicationModel _app({String status = AppStatus.confirmed, String? renewalDecision, String? resignStatus,
        String? terminationStatus, bool workDays = true}) =>
    ApplicationModel(
      id: 'app1', businessId: 'biz1', businessName: '위워커', toTitle: '장기',
      workDate: DateTime.utc(2026, 9, 1), workEndDate: DateTime.utc(2026, 12, 31),
      workDays: workDays ? const ['월', '화'] : null,
      startTime: '09:00', endTime: '18:00', uid: 'w1', selectedWorkType: '사무업무', wage: 12000, wageType: 'hourly',
      status: status, appliedAt: DateTime.utc(2026, 8, 25), confirmedAt: DateTime.utc(2026, 9, 1),
      renewalDecision: renewalDecision, resignStatus: resignStatus, terminationStatus: terminationStatus,
    );

void main() {
  test('ROG-1 보낼 수 있음', () => expect(renewalOfferBlockReason(_app()), isNull));
  test('ROG-2 서명 대기', () {
    final a = _app(status: AppStatus.contractPending);
    expect(renewalOfferBlockReason(a), contains('서명'));
    // 결정 대상 모집단(홈 숫자)은 그대로 — 서명 대기도 센다.
    expect(kRenewalDecisionStatuses, contains(AppStatus.contractPending));
  });
  test('ROG-3 막는 상태', () {
    expect(renewalOfferBlockReason(_app(resignStatus: AppStatus.approved)), isNotNull);
    expect(renewalOfferBlockReason(_app(resignStatus: AppStatus.autoApproved)), isNotNull);
    expect(renewalOfferBlockReason(_app(terminationStatus: AppStatus.approved)), isNotNull);
    expect(renewalOfferBlockReason(_app(renewalDecision: AppStatus.renewalExtend)), isNotNull);
    expect(renewalOfferBlockReason(_app(workDays: false)), isNotNull);
    expect(renewalOfferBlockReason(_app(resignStatus: AppStatus.pending)), isNull, reason: '진행 중 퇴사 요청은 서버도 막지 않는다');
  });
  test('ROG-4 서버 원문', () {
    final s = File('functions/src/contract/renewal.ts').readAsStringSync();
    for (final m in ['f.renewalDecision != null', 'ended.includes(f.resignStatus as string)', 'ended.includes(f.terminationStatus as string)',
      '(f.workDays as string[]).length === 0', '(f.status as string) !== "CONFIRMED"']) {
      expect(s.contains(m), isTrue, reason: m);
    }
  });
  test('ROG-5 화면 연결', () {
    final d = File('lib/screens/business_admin/dialogs/fixed_worker_management_dialog.dart').readAsStringSync();
    expect('renewalOfferBlockReason('.allMatches(d).length, greaterThanOrEqualTo(2)); // 단건 제안 · 일괄 연장
  });
}
