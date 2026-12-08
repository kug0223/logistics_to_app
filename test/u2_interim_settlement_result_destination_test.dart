// [U2 · 판정302 §3 · 12-05] 근로자 중간정산 결과 알림 — 예전엔 승인·거절·완료 모두 내 일정(정산 정보 없음).
//   ISR-01 판정표: 승인 = 내 요청(승인됨·이체 대기) · 거절 = 내 지원(다시 요청) · 완료/이체완료 = 수입 현황 · 모름 = 내 지원
//   ISR-02 알림함 탭과 푸시가 같은 판정(openInterimSettlementResult)을 쓰고, 옛 내 일정 목적지가 남지 않는다
//   ISR-03 서버 writer 의 type/screen 이 푸시 분기에 닿는다(거절은 screen 없이 type 폴백)
import 'dart:io';

import 'package:ALfit/models/core/notification_model.dart';
import 'package:ALfit/screens/user/interim_settlement_result_destination.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ISR-01 결과별 목적지 판정표', () {
    expect(interimSettlementResultDestinationOf('interimSettlementApproved'), InterimSettlementResultDestination.myRequests);
    expect(interimSettlementResultDestinationOf('interimSettlementRejected'), InterimSettlementResultDestination.myApplications);
    expect(interimSettlementResultDestinationOf('interimSettlementCompleted'), InterimSettlementResultDestination.income);
    expect(interimSettlementResultDestinationOf('wageTransferred'), InterimSettlementResultDestination.income);
    expect(interimSettlementResultDestinationOf(null), InterimSettlementResultDestination.myApplications);
    expect(interimSettlementResultDestinationOf('other'), InterimSettlementResultDestination.myApplications);
    // 알림함은 enum.name 을 넘긴다 — 이름이 판정표 키와 같아야 한다
    expect(NotificationType.interimSettlementApproved.name, 'interimSettlementApproved');
    expect(NotificationType.interimSettlementRejected.name, 'interimSettlementRejected');
    expect(NotificationType.interimSettlementCompleted.name, 'interimSettlementCompleted');
  });

  test('ISR-02 알림함 탭 · 푸시 = 같은 판정 · 내 일정 목적지 0', () {
    final tap = File('lib/screens/common/notification_screen_tap.dart').readAsStringSync();
    final i = tap.indexOf('case NotificationType.interimSettlementApproved:\n      case NotificationType.interimSettlementRejected:');
    expect(i, greaterThan(-1));
    final seg = tap.substring(i, tap.indexOf('break;', i));
    expect(seg.contains('openInterimSettlementResult('), isTrue);
    expect(seg.contains('type: notification.type.name'), isTrue);
    expect(seg.contains('MyScheduleScreen'), isFalse);

    final fcm = File('lib/services/fcm_service.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final j = fcm.indexOf("case 'interimSettlementRejected':");
    expect(j, greaterThan(-1));
    final fseg = fcm.substring(j, fcm.indexOf('\n        break;', j)); // 'if (ctx == null) break;' 다음의 case 끝
    expect(fseg.contains("case 'interimSettlement':"), isTrue);
    expect(fseg.contains('openInterimSettlementResult('), isTrue);
    expect(fseg.contains('type: rawType'), isTrue);
    expect(fseg.contains('MyScheduleScreen'), isFalse);
  });

  test('ISR-03 서버 writer type/screen ↔ 푸시 분기', () {
    final ts = File('functions/src/wage/interim_settlement.ts').readAsStringSync();
    for (final t in ['interimSettlementApproved', 'interimSettlementRejected', 'interimSettlementCompleted']) {
      expect(RegExp('type:\\s+"$t"').hasMatch(ts), isTrue, reason: t);
    }
    expect(ts.contains('screen: "interimSettlement"'), isTrue);
    // 이체 완료 알림(wageTransferred · '중간정산 이체 완료')도 screen 으로 같은 분기에 닿는다
    final k = ts.indexOf('title: "중간정산 이체 완료"');
    expect(k, greaterThan(-1));
    expect(ts.substring(k - 200, k).contains('type: "wageTransferred"'), isTrue);
    expect(ts.substring(k, k + 400).contains('screen: "interimSettlement"'), isTrue);
  });
}
