// [#1 / Q26 · 판정302 §3 · 12-05] 공고 등록 준비 — 서버 gate(srvAttendancePolicyBlock)가 요구하는 근태·급여 기준 확인을
//   Home '사업장' 칸과 공고 등록 폼이 보지 않았다 → 다 끝난 것처럼 보이고 제출에서 막혔다.
//   PPR-01 판정: 승인·등록증·기준 확인 모두 = 사업장 준비 · 기준만 남음 = businessPolicyPending(승인 진행 중 아님)
//   PPR-02 운영 생성자 두 곳이 실제 값을 넘긴다(기본값 true 는 fixture 호환용) · 판정식 = BusinessModel.isAttendancePolicyConfirmed
//   PPR-03 공고 폼 gate · 안내 문장 · 확인을 대신 기록하지 않는다
import 'dart:io';

import 'package:ALfit/services/business_posting_readiness.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('PPR-01 판정', () {
    BusinessPostingReadiness b({required bool policy}) => BusinessPostingReadiness(
          bizId: 'b1', isApproved: true, hasCanonicalLicense: true, hasOwnerLegacyLicense: false,
          hasActiveWorkTypes: true, hasEmployerSeal: true, attendancePolicyConfirmed: policy);
    expect(b(policy: false).attendancePolicyConfirmed, isFalse);
    final src = File('lib/services/business_posting_readiness.dart').readAsStringSync();
    expect(src.contains('.any((r) => r.isApproved && r.hasLicense && r.attendancePolicyConfirmed),'), isTrue);
    expect(src.contains('businessPolicyPending: !readinessMap.values'), isTrue);
    const r = FirstPostingReadiness(hasAnyBusiness: true, businessReady: false, workTypesReady: true,
        contractTemplateReady: true, sealReady: true, businessPolicyPending: true);
    expect(r.isDone(FirstPostingTask.business), isFalse);
    expect(r.allReady, isFalse);
  });

  test('PPR-02 운영 생성자 두 곳 · 판정식', () {
    final src = File('lib/services/business_posting_readiness.dart').readAsStringSync();
    expect('attendancePolicyConfirmed: biz.isAttendancePolicyConfirmed,'.allMatches(src).length, 2);
    expect(RegExp(r'return BusinessPostingReadiness\(').allMatches(src).length, 2);
    final m = File('lib/models/core/business_model.dart').readAsStringSync();
    expect(m.contains('return cfm.hasEvidence && cfm.matches(rules);'), isTrue);
  });

  test('PPR-03 공고 폼 · 안내 · Home 문구', () {
    final c = File('lib/screens/business_admin/to_management/create_to_screen.dart').readAsStringSync();
    expect(c.contains('bool get _policyConfirmed => _selectedBusiness?.isAttendancePolicyConfirmed ?? false;'), isTrue);
    expect(c.contains('_hasLicense && _hasSeal && _policyConfirmed;'), isTrue);
    final s = File('lib/screens/business_admin/to_management/create_to_sections.dart').readAsStringSync();
    expect(s.contains('이 사업장의 근태·급여 처리 기준 확인이 필요해요.'), isTrue);
    final h = File('lib/screens/business_admin/business_admin_home_top.dart').readAsStringSync();
    expect(h.contains("'근태·급여 기준 확인 필요'"), isTrue);
    // 확인 기록은 사업장 설정(서버)만 쓴다 — 이 변경 파일들에 확인 쓰기 0
    for (final t in [c, s, h]) {
      expect(t.contains("'attendancePolicyConfirmation':"), isFalse);
    }
  });
}
