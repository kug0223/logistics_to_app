// [A301-05 · 판정302 §3 · 12-05] 사업장 등록 성공 안내 — 자동 승인 분기가 있으니 '운영팀 검토'로 단정하지 않는다.
//   BRT-01 등록 성공 토스트 = 상태 확인 위치 안내 · '운영팀 검토 후' 0
//   BRT-02 서버에 자동 승인 분기가 실제로 있다(문구 근거)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('BRT-01 성공 토스트', () {
    final s = File('lib/screens/business_admin/business_form_screen.dart').readAsStringSync();
    expect(s.contains('운영팀 검토 후 서비스가 활성화됩니다'), isFalse);
    expect(s.contains('사업장 등록 완료') && s.contains('승인 상태는 홈 화면에서 확인할 수 있어요'), isTrue);
  });

  test('BRT-02 서버 자동 승인 분기', () {
    final s = File('functions/src/business/closure.ts').readAsStringSync();
    expect(s.contains('if (autoApprove) {'), isTrue);
  });
}
