// [Q35 · 판정302 §3 · 12-05] 확정 근무 변경 결과 알림 4종 — 타입을 정확히 인식하고 권한 확인 뒤 사건 목적지.
//   이전: 서버 type(confirmedReassignmentAccepted/Declined/Superseded/Canceled)을 파서가 몰라 other → 눌러도 '기타' 안내.
//   CRN-01 파서 왕복: 4 문자열 ↔ 4 타입(other 0)
//   CRN-02 관리자 수신 3종 = 권한 게이트 집합(FCM 경로도 dispatcher 로) · 관리자 알림 집합
//   CRN-03 알림함 탭: 관리자 3종 = 다른 업무 제안 결과와 같은 분기(canManageTo · 지원자 창) · 철회 = 내 일정
//   CRN-04 서버 writer 4 type 문자열이 파서에 모두 있다(서버 ↔ 앱 계약)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/notification_model.dart';
import 'package:ALfit/screens/user/worker_notification_destination.dart';

const _types = {
  'confirmedReassignmentAccepted': NotificationType.confirmedReassignmentAccepted,
  'confirmedReassignmentDeclined': NotificationType.confirmedReassignmentDeclined,
  'confirmedReassignmentSuperseded': NotificationType.confirmedReassignmentSuperseded,
  'confirmedReassignmentCanceled': NotificationType.confirmedReassignmentCanceled,
};
const _admin = ['confirmedReassignmentAccepted', 'confirmedReassignmentDeclined', 'confirmedReassignmentSuperseded'];

void main() {
  test('CRN-01 파서 왕복 — other 로 떨어지지 않는다', () {
    for (final e in _types.entries) {
      final m = NotificationModel.fromMap({'type': e.key, 'title': 't', 'body': 'b'}, 'n1');
      expect(m.type, e.value, reason: e.key);
      expect(m.toMap()['type'], e.key, reason: '왕복');
    }
  });

  test('CRN-02 관리자 수신 3종 = 권한 게이트 · 관리자 알림', () {
    for (final t in _admin) {
      expect(kPermissionBearingNotifTypes.contains(t), isTrue, reason: t);
      expect(kAdminNotifTypes.contains(_types[t]), isTrue, reason: t);
    }
    expect(kPermissionBearingNotifTypes.contains('confirmedReassignmentCanceled'), isFalse,
        reason: '철회는 근로자 수신');
  });

  test('CRN-03 알림함 탭 분기', () {
    final tap = File('lib/screens/common/notification_screen_tap.dart').readAsStringSync();
    final i = tap.indexOf('case NotificationType.workReassignmentDeclined:');
    final seg = tap.substring(i, tap.indexOf('break;', i));
    for (final t in _admin) {
      expect(seg.contains('case NotificationType.$t:'), isTrue, reason: t);
    }
    expect(seg.contains('requiredPermission: Perm.manageTo.flagOf'), isTrue);
    expect(seg.contains('_openWorkApplicantsFromNotification(context, notification)'), isTrue);
    final j = tap.indexOf('case NotificationType.confirmedReassignmentCanceled:');
    expect(j, greaterThan(-1));
    // [12-06 FSM P7 N08·N10] 철회 = 미래 근무가 남는 사건 → 내 일정 · 알림함·푸시 공통 판정으로.
    expect(tap.substring(j, tap.indexOf('break;', j)).contains('_openWorkerNotificationDestination('), isTrue);
    expect(workerNotificationDestinationOf('confirmedReassignmentCanceled', const {}), WorkerNotificationDestination.mySchedule);
  });

  test('CRN-04 서버가 쓰는 type 문자열이 모두 파서에 있다', () {
    final server = File('functions/src/application/reassignment_respond.ts').readAsStringSync();
    final written = RegExp(r'type: "(confirmedReassignment\w+)"').allMatches(server).map((m) => m[1]!).toSet();
    expect(written, containsAll(_types.keys));
    for (final w in written) {
      final m = NotificationModel.fromMap({'type': w}, 'n');
      expect(m.type, isNot(NotificationType.other), reason: w);
    }
  });
}
