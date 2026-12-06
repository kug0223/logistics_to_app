// [U5 · 판정302 §3 · 12-05] 근로자 '내 지원' 장기 카드 — 퇴사 신청 대기 중 '언제 처리되는지'.
//   이전: '퇴사 신청 중 · 희망일'만 · 버튼은 숨김 → 기다리는 이유·기한을 알 수 없었다.
//   RP-01 대기 배너가 관리자 카드·장기 관리 대화상자와 같은 판정(ResignAutoApproval.workerDetailText)을 쓴다(사본 계산 0)
//   RP-02 판정 문장: D+3 예정 · 소급 = 관리자 검토 · 예정일 지남 = 처리 대기
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/utils/resign_auto_approval.dart';

void main() {
  test('RP-01 같은 판정 한 벌', () {
    final s = File('lib/screens/user/my_applications_screen_status.dart').readAsStringSync();
    final i = s.indexOf("'PENDING' => (");
    final seg = s.substring(i, s.indexOf("'APPROVED' ||", i));
    expect(seg.contains('ResignAutoApproval.of(requestedAt: app.resignRequestedAt, requestDate: app.resignRequestDate, now: _now()).workerDetailText'), isTrue);
    expect(seg.contains('add(const Duration(days: 3))'), isFalse, reason: '사본 계산 0');
  });

  test('RP-02 판정 문장', () {
    final now = DateTime.utc(2026, 12, 5, 3); // KST 12:00
    final sched = ResignAutoApproval.of(requestedAt: now, requestDate: DateTime.utc(2026, 12, 20), now: now);
    expect(sched.workerDetailText, contains('자동 승인'));
    final retro = ResignAutoApproval.of(requestedAt: now, requestDate: DateTime.utc(2026, 11, 20), now: now);
    expect(retro.workerDetailText, contains('관리자 검토'));
  });
}
