// [12-06 FSM P7 · 판정 FSM_policy_bundle_decision_1 P7 · A-2 ①–⑤] 알림 목적지·분류 정리.
//   NP7-1 N07 미서명 계약 무효 관리자 알림 = 전용 type contractVoidedAdmin(근로자용 contractVoided 재사용 0)
//   NP7-2 N07 라우팅 = canManageContract → 계약 관리 무효 탭 · 옛 applicationCanceled+contractId 문서 호환
//   NP7-3 N08·N10 근로자 목적지 공통 판정(알림함 = 푸시)
//   NP7-4 N08 두 라우터가 같은 판정을 쓴다
//   NP7-5 N09 관리자 사본 category · 푸시 payload 보존 · 앱 합성 알림이 사용
//   NP7-6 ⑤ 블랙리스트 알림 단일 focus applicationId(문자열 파싱 0)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/notification_model.dart';
import 'package:ALfit/screens/user/worker_notification_destination.dart';

String _read(String p) => File(p).readAsStringSync();

void main() {
  test('NP7-1 contractVoidedAdmin = 관리자 전용 type', () {
    expect(NotificationType.values.map((e) => e.name), contains('contractVoidedAdmin'));
    expect(kAdminNotifTypes, contains(NotificationType.contractVoidedAdmin));
    expect(kAdminNotifTypes, isNot(contains(NotificationType.contractVoided)), reason: '근로자용 type 은 그대로');
    expect(kPermissionBearingNotifTypes, contains('contractVoidedAdmin'));
    final srv = _read('functions/src/common/contract.ts');
    expect(srv, contains('type: "contractVoidedAdmin",'));
    final i = srv.indexOf('type: "contractVoidedAdmin",');
    expect(srv.substring(i, i + 200), contains('category: "admin",'));
    expect(_read('functions/src/notification/fcm.ts'), contains('contractVoidedAdmin:       "contractAlert"'));
  });

  test('NP7-2 무효 알림 라우팅 · 옛 문서 호환', () {
    final tap = _read('lib/screens/common/notification_screen_tap.dart');
    expect(tap, contains('case NotificationType.contractVoidedAdmin:'));
    final i = tap.indexOf('case NotificationType.contractVoidedAdmin:');
    final c = tap.substring(i, tap.indexOf('break;', i));
    expect(c, contains('perm: Perm.manageContract'));
    expect(c, contains('_openVoidedContractsFromNotification(context, notification)'));
    expect(c, isNot(contains('Perm.manageTo')));
    // 옛 applicationCanceled 문서(data.contractId)는 같은 목적지 · 같은 권한(이른 break 0)
    final k = tap.indexOf('case NotificationType.applicationCanceled:');
    final old = tap.substring(k, tap.indexOf('break;', k));
    expect(old, contains("notification.data?['contractId']"));
    expect(RegExp(r'} else \{[\s\S]{0,300}perm: Perm\.manageContract[\s\S]{0,200}_openVoidedContractsFromNotification\(')
        .hasMatch(old), isTrue);
    expect(old, contains('perm: Perm.manageTo'), reason: '새 지원·취소는 그대로 canManageTo');
    final d = _read('lib/screens/common/notification_screen_destinations.dart');
    final j = d.indexOf('void _openVoidedContractsFromNotification(');
    final b = d.substring(j, d.indexOf('\n  }\n', j));
    expect(b, contains('initialTab: 4'));
    // FCM 라우터는 계약 관리 화면을 직접 열지 않는다 — 공용 dispatcher 경유
    expect(_read('lib/services/fcm_service.dart'), isNot(contains('AdminContractManagementScreen')));
  });

  test('NP7-3 근로자 목적지 판정', () {
    const d = WorkerNotificationDestination.values;
    expect(d.length, 5);
    expect(workerNotificationDestinationOf('renewalProposal', null), WorkerNotificationDestination.renewalProposal);
    expect(workerNotificationDestinationOf('confirmedReassignmentProposed', {}), WorkerNotificationDestination.myApplications);
    // N10 취소·종료 → 내 지원
    expect(workerNotificationDestinationOf('workCanceled', {}), WorkerNotificationDestination.myApplications);
    expect(workerNotificationDestinationOf('workerContractEnded', {}), WorkerNotificationDestination.myApplications);
    // 미래 근무가 남는 사건 → 내 일정
    for (final t in ['workReminder', 'workerContractExpiring', 'contractRenewed', 'contractTerminating', 'confirmedReassignmentCanceled']) {
      expect(workerNotificationDestinationOf(t, {}), WorkerNotificationDestination.mySchedule, reason: t);
    }
    expect(workerNotificationDestinationOf('wageTransferred', {'screen': 'interimSettlement'}),
        WorkerNotificationDestination.interimSettlementResult);
    expect(workerNotificationDestinationOf('wageTransferred', {}), WorkerNotificationDestination.mySchedule);
    expect(workerNotificationDestinationOf('reconfirmRequest', {}), WorkerNotificationDestination.reconfirm);
    expect(workerNotificationDestinationOf('newApplication', {}), isNull);
    expect(workerNotificationDestinationOf(null, null), isNull);

    expect(workerNotificationFocusApplicationId('confirmedReassignmentProposed',
        {'sourceApplicationId': 'src', 'applicationId': 'new'}), 'src');
    expect(workerNotificationFocusApplicationId('workCanceled', {'applicationId': 'a1'}), 'a1');
    expect(workerNotificationFocusApplicationId('workCanceled', {'applicationId': ''}), isNull);
    expect(workerNotificationFocusApplicationId('workCanceled', null), isNull);
  });

  test('NP7-4 알림함·푸시 = 같은 판정', () {
    final tap = _read('lib/screens/common/notification_screen_tap.dart');
    for (final t in ['renewalProposal', 'confirmedReassignmentProposed', 'workCanceled', 'workerContractEnded', 'wageTransferred']) {
      final i = tap.indexOf('case NotificationType.$t:');
      expect(i, greaterThan(-1), reason: t);
      final rest = tap.substring(i);
      final next = rest.indexOf('break;') < 0 ? rest.length : rest.indexOf('break;');
      expect(rest.substring(0, next), contains('_openWorkerNotificationDestination('), reason: t);
    }
    final fcm = _read('lib/services/fcm_service.dart');
    final nav = fcm.substring(fcm.indexOf('_navigateByPayload('));
    final w = nav.indexOf('workerNotificationDestinationOf(rawType, data)');
    expect(w, greaterThan(-1));
    expect(w, lessThan(nav.indexOf('final screen =')), reason: 'screen 분기보다 먼저');
    expect(nav.substring(w, w + 600), contains('openWorkerNotificationDestination('));
    final dest = _read('lib/screens/common/notification_screen_destinations.dart');
    expect(dest, contains('openReconfirmDestination('), reason: '이미 응답한 출근 확인 = 두 길 공통');
    expect(_read('lib/screens/user/worker_notification_destination.dart'), contains("'이미 처리된 근무 확인 요청입니다.'"));
  });

  test('NP7-5 관리자 사본 category · 푸시 보존 · 합성 알림', () {
    final fcmTs = _read('functions/src/notification/fcm.ts');
    expect(fcmTs, contains('if (typeof notificationData.category === "string" && notificationData.category.length > 0) {'));
    expect(fcmTs, contains('fcmData.category = notificationData.category;'));
    final term = _read('functions/src/contract/termination.ts');
    expect(term, contains('category: t.data.screen === "fixedWorker" ? "admin" : "personal",'));
    expect(term, contains('category: adminRequested ? "admin" : "personal",'));
    final rr = term.indexOf('type: "resignRequested",');
    expect(term.substring(rr, rr + 120), contains('category: "admin",'));
    final sch = _read('functions/src/notification/scheduler_contract.ts');
    // [NOTI1] 관리자 사본 제목이 근로자 사본과 같아졌다('~됨' 제거) — 관리자 사본은 각 쌍의 뒤쪽(lastIndexOf)이다.
    for (final title in ['"계약해지 자동 승인",', '"퇴사 요청 자동 승인",']) {
      final i = sch.lastIndexOf('title: $title');
      expect(sch.substring(i - 160, i), contains('category: "admin",'), reason: title);
    }
    for (final title in ['"계약해지 자동 승인",', '"퇴사 요청 자동 승인",']) {
      final i = sch.indexOf('title: $title');
      expect(sch.substring(i - 160, i), contains('category: "personal",'), reason: title);
    }
    final ns = _read('lib/screens/common/notification_screen.dart');
    expect(ns, contains("if (payload['category'] != null) 'category': payload['category'],"));
  });

  test('NP7-6 블랙리스트 알림 focus applicationId', () {
    final b = _read('functions/src/business/blacklist.ts');
    expect(b, contains('applicationId: appIds[0], applicationIds: appIds.slice(0, 20)'));
    final i = b.indexOf('applicationId: appIds[0]');
    expect(b.substring(i, i + 200), contains('category: "admin",'));
    expect(b, isNot(contains("split(',')")));
  });
}
