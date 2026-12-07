// [12-06 L55 · 판정 FSM_retro_audit_5 §8] 대기 취소 · 초대 거절의 후속(정리 · 알림) 주인은 서버 trigger 다.
//   앱이 전이 뒤에 정리·알림을 다시 부르면 앱 종료·통신 끊김 때 유실되고, 서버 후속과 이중 발송이 된다.
//   서버 행동 시험: functions/test/l55_followups.test.js (L1–L7).
//
//   LF-1 대기 취소(cancelApplication)는 정리 callable · 알림을 부르지 않는다(카운터 command 는 유지).
//   LF-2 초대 거절(rejectInvitation)은 알림을 보내지 않는다.
//   LF-3 서버에 두 trigger 가 재시도 선언으로 있고 index 가 내보낸다 · createNotification 이 두 유형을 쓰지 않는다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String p) => File(p).readAsStringSync();

String _slice(String src, String start, String end) {
  final i = src.indexOf(start);
  expect(i, greaterThan(-1), reason: '시작 표지 없음: $start');
  final j = src.indexOf(end, i + start.length);
  expect(j, greaterThan(i), reason: '끝 표지 없음: $end');
  return src.substring(i, j);
}

void main() {
  test('LF-1 대기 취소는 후속을 부르지 않는다', () {
    final m = _slice(_read('lib/services/firestore/application_status_firestore.dart'),
        'Future<bool> cancelApplication(', 'Future<bool> cancelConfirmedApplication(');
    expect(m.contains('_cleanupApplicationRelatedData('), isFalse);
    expect(m.contains('callableCleanupApplicationData'), isFalse);
    expect(m.contains('createNotification'), isFalse);
    expect(m.contains('_sendApplicationCanceledNotification'), isFalse);
    expect(m.contains('callableIncrementSlotPending'), isTrue, reason: '카운터 command 는 그대로');
  });

  test('LF-2 초대 거절은 알림을 보내지 않는다', () {
    final m = _slice(_read('lib/services/member_service.dart'),
        'Future<void> rejectInvitation(', 'Future<void> cancelInvitation(');
    expect(m.contains('createNotification'), isFalse);
    expect(m.contains('createMemberInvitationRejected'), isFalse);
    expect(m.contains("'status': 'rejected'"), isTrue);
  });

  test('LF-4 [12-07 U3] 앱은 연관 정리 callable 을 부르지 않는다(확정 취소 정리 = CF 6-C)', () {
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final p = f.path.replaceAll('\\', '/');
      if (p.startsWith('lib/api/generated/')) continue; // 생성된 API 목록은 함수 이름만 가진다
      final s = f.readAsStringSync();
      expect(s.contains('ApiFns.callableCleanupApplicationData'), isFalse, reason: p);
      expect(s.contains('_cleanupApplicationRelatedData('), isFalse, reason: p);
    }
  });

  test('LF-3 서버 trigger 가 주인이다', () {
    final f = _read('functions/src/application/followups.ts');
    for (final n in ['onApplicationPendingCanceledFollowup', 'onMemberInvitationRejectedFollowup']) {
      final i = f.indexOf('export const $n = onDocumentUpdated(');
      expect(i, greaterThan(-1), reason: n);
      expect(f.substring(i, f.indexOf('async (event)', i)).contains('retry: true'), isTrue, reason: n);
      expect(_read('functions/src/index.ts').contains('  $n,'), isTrue, reason: 'index 재수출 $n');
    }
    final n = _read('functions/src/notification/notifications.ts');
    expect(n.contains('new Set(["applicationCanceled", "memberInvitationRejected"])'), isTrue);
  });
}
