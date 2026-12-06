// [12-06 감사6] 알림 — 받는 사람 맥락과 목적지.
//   NR-1 서브관리자: 관리하지 않는 사업장 알림·personal 분류 = 내 근무 · 관리하는 사업장·admin 분류 = 관리
//   NR-2 탭 처리가 역할이 아니라 이 판정을 쓴다
//   NR-3 근로자가 받은 스케줄 변경 요청 = 내 요청(막다른 토스트 0) · 푸시도 서버 원문 type 을 받는다
//   NR-4 연장 수락·거절(관리자 수신) = 고정 근로자 관리(근로자 '내 일정' 아님)
//   NR-5 이용 제한 알림(applicationIds 만 실음)도 지원서 역추적으로 연다
//   NR-6 푸시를 누르면 공통 문에서 한 번 읽음 처리
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/notification_model.dart';
import 'package:ALfit/utils/notification_audience.dart';

NotificationModel _n({NotificationCategory? category, String? businessId}) => NotificationModel(
      id: 'n', userId: 'u', type: NotificationType.confirmationCanceled, title: 't', body: 'b',
      createdAt: DateTime(2026, 12, 6), category: category,
      data: businessId == null ? null : {'businessId': businessId},
    );

String _caseBlock(String s, String label) {
  final i = s.indexOf(label);
  expect(i, greaterThanOrEqualTo(0), reason: label);
  final j = s.indexOf('break;', i);
  return s.substring(i, j);
}

void main() {
  test('NR-1 받는 맥락 판정', () {
    bool w(NotificationModel n, {bool isUser = true, bool sub = true}) => notificationOpensAsWorker(
        isUser: isUser, isSubAdmin: sub, managedBusinessIds: const ['bM'], notification: n);
    expect(w(_n(businessId: 'bX'), isUser: false, sub: false), isFalse); // 사업장 관리자
    expect(w(_n(businessId: 'bM'), sub: false), isTrue); // 일반 근로자
    expect(w(_n(businessId: 'bX')), isTrue); // 서브관리자 · 다른 사업장
    expect(w(_n(businessId: 'bM')), isFalse); // 서브관리자 · 관리하는 사업장
    expect(w(_n(category: NotificationCategory.personal, businessId: 'bM')), isTrue);
    expect(w(_n(category: NotificationCategory.admin, businessId: 'bX')), isFalse);
    expect(w(_n()), isFalse); // 근거 없으면 기존(관리) 그대로
    // 관리자 전용 종류(신규 지원)는 다른 사업장이어도 관리 쪽 — 관리 분기가 '권한 없음' 사유로 막는다(NTF-12c).
    final adminOnly = NotificationModel(id: 'n', userId: 'u', type: NotificationType.newApplication, title: 't', body: 'b',
        createdAt: DateTime(2026, 12, 6), data: const {'businessId': 'bX'});
    expect(w(adminOnly), isFalse);
  });

  final tap = File('lib/screens/common/notification_screen_tap.dart').readAsStringSync();

  test('NR-2 탭 처리는 알림 기준 판정을 쓴다', () {
    expect(tap, contains('final isUser = notificationOpensAsWorker('));
    expect(tap, isNot(contains('final isUser = userProvider.isUser && !userProvider.isSubAdmin;')));
  });

  test('NR-3 근로자 스케줄 변경 요청 = 내 요청', () {
    final b = _caseBlock(tap, 'case NotificationType.scheduleChangeRequested:');
    final userPart = b.substring(b.indexOf('if (isUser) {'), b.indexOf('} else {'));
    expect(userPart, contains('_showMyRequestsDialog('));
    expect(userPart, isNot(contains('현재 처리할 수 없는 알림입니다')));
    final fcm = File('lib/services/fcm_service.dart').readAsStringSync();
    expect(fcm, contains("case 'scheduleChangeRequest':"));
    final model = File('lib/models/core/notification_model.dart').readAsStringSync();
    expect(model, contains("case 'scheduleChangeRequest':"));
  });

  test('NR-4 연장 결과 = 고정 근로자 관리', () {
    final i = tap.indexOf('case NotificationType.renewalAccepted:');
    final j = tap.indexOf('\n        break;\n', i); // 블록 끝(case 들여쓰기의 break — 안쪽 break 는 더 깊다)
    expect(tap.substring(i, j), contains('AdminScopedDialogs.openFixedWorkers('));
    expect(tap.substring(i, j), contains('_validateAdminNotificationAccess('));
    expect(tap.substring(i, j), isNot(contains('MyScheduleScreen')));
  });

  test('NR-5 applicationIds 만 실은 알림도 역추적', () {
    final d = File('lib/screens/common/notification_screen_destinations.dart').readAsStringSync();
    expect(d, contains("final sanctionedIds = data['applicationIds'];"));
    final srv = File('functions/src/business/blacklist.ts').readAsStringSync();
    expect(srv, contains('applicationIds: appIds.slice(0, 20)'), reason: '서버가 싣는 필드 이름이 바뀌면 함께 바꾼다');
  });

  test('NR-6 푸시 읽음 처리 = 공통 문', () {
    final fcm = File('lib/services/fcm_service.dart').readAsStringSync();
    final i = fcm.indexOf('void _navigateByPayload(');
    final body = fcm.substring(i, fcm.indexOf("switch (", i));
    expect(body.indexOf('_markNotificationReadFromPayload(data);'), greaterThan(body.indexOf('payloadNavigable(')));
  });
}
