// [12-05 알림 전수 · 재발 방지] 서버가 쓰는 알림 type ↔ 앱 파서 · 관리자 type ↔ 권한 게이트 · 결과 목적지.
//   발견: documentReviewed(서류 확인 결과) · signupAttemptExistingAccount(가입 시도 보안 안내)를 서버가 쓰는데
//   앱 파서가 몰라 'other' 로 떨어졌다(Q35 의 confirmedReassignment* 4종과 같은 뿌리). 화면별로 하나씩 고치지 않고 이 시험이 전수로 막는다.
//   NTR-01 functions/src 의 알림 payload `type: "x"` 전부가 NotificationType 파서에 있다(알림이 아닌 type 키는 아래 허용 목록)
//   NTR-02 관리자 수신 type(kAdminNotifTypes)은 모두 권한 게이트 집합(kPermissionBearingNotifTypes)에 있다
//   NTR-03 서류 결과 두 type: 알림함 탭 · 푸시가 같은 내 서류 화면
import 'dart:io';

import 'package:ALfit/models/core/notification_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// `type: "x"` 꼴이지만 알림 type 이 아닌 값(다른 문서의 type 필드) — 늘리려면 이유를 적는다.
const _nonNotificationTypeKeys = {
  'ADMIN', 'WORKER', 'SYSTEM', // 역할·주체 구분 값
  'SMS', // 발송 채널 기록
  'short', // 공고·지원 유형
};

Iterable<File> _tsFiles(Directory d) =>
    d.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.ts'));

void main() {
  test('NTR-01 서버 알림 type 전부가 앱 파서에 있다', () {
    final re = RegExp(r'\btype:\s*"([a-zA-Z]+)"');
    final serverTypes = <String>{};
    for (final f in _tsFiles(Directory('functions/src'))) {
      for (final m in re.allMatches(f.readAsStringSync())) {
        serverTypes.add(m.group(1)!);
      }
    }
    expect(serverTypes.length, greaterThan(30), reason: '스캔이 비면 시험이 무의미하다');
    final unknown = [
      for (final t in serverTypes.difference(_nonNotificationTypeKeys))
        if (NotificationModel.parseType(t) == NotificationType.other) t,
    ]..sort();
    expect(unknown, isEmpty, reason: '서버가 쓰는데 앱이 모르는 알림 type — other 로 떨어져 눌러도 갈 곳이 없다');
  });

  test('NTR-02 관리자 type ⊂ 권한 게이트', () {
    final missing = [
      for (final t in kAdminNotifTypes)
        if (!kPermissionBearingNotifTypes.contains(t.name)) t.name,
    ];
    expect(missing, isEmpty);
  });

  test('NTR-03 서류 결과 — 알림함 · 푸시 같은 목적지', () {
    final tap = File('lib/screens/common/notification_screen_tap.dart').readAsStringSync().replaceAll('\r\n', '\n');
    expect(tap.contains('case NotificationType.documentReuploadRequested:\n      case NotificationType.documentReviewed:\n        Navigator.push('), isTrue);
    final fcm = File('lib/services/fcm_service.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final i = fcm.indexOf("case 'documentReuploadRequested':\n      case 'documentReviewed':");
    expect(i, greaterThan(-1));
    expect(fcm.substring(i, fcm.indexOf('break;', i)).contains('const DocumentManagementScreen()'), isTrue);
  });
}
