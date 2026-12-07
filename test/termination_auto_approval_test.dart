// [B6 · 개념 지도 판정 §1 행5·§2 · 2026-12-07] 계약해지 자동 승인 일정 — 서버 경계 terminationAutoApproveAt 하나.
//   서버 공용식(functions/src/termination_agg.ts · node test/b6_termination_auto_approve_at.test.js)과 같은 예를 고정한다.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/presentation/dday_text.dart';
import 'package:ALfit/utils/termination_auto_approval.dart';

DateTime kst(int y, int m, int d, [int hh = 0, int mm = 0, int ss = 0, int ms = 0]) =>
    DateTime.utc(y, m, d, hh, mm, ss, ms).subtract(const Duration(hours: 9));

void main() {
  group('DdayText — KST 날짜 차 표기', () {
    test('D-N · D-Day · N일 지남 (D-0 없음)', () {
      expect(DdayText.of(3), 'D-3');
      expect(DdayText.of(1), 'D-1');
      expect(DdayText.of(0), 'D-Day');
      expect(DdayText.of(-1), '1일 지남');
      expect(DdayText.of(-12), '12일 지남');
    });
  });

  group('serverAutoApproveAt = ceilKSTMidnight(r + 72h)', () {
    test('12/7 10:00 KST → 12/11 00:00', () {
      expect(TerminationAutoApproval.serverAutoApproveAt(kst(2026, 12, 7, 10)), kst(2026, 12, 11));
    });
    test('12/7 00:00 정각 → 12/10 00:00 (하루 앞당기지 않는다)', () {
      expect(TerminationAutoApproval.serverAutoApproveAt(kst(2026, 12, 7)), kst(2026, 12, 10));
    });
    test('정각 직후 1ms · 23:59:59.999 → 다음 자정', () {
      expect(TerminationAutoApproval.serverAutoApproveAt(kst(2026, 12, 7, 0, 0, 0, 1)), kst(2026, 12, 11));
      expect(TerminationAutoApproval.serverAutoApproveAt(kst(2026, 12, 7, 23, 59, 59, 999)), kst(2026, 12, 11));
    });
    test('기기 시간대 무관 — 로컬 DateTime 으로 줘도 같은 instant', () {
      expect(TerminationAutoApproval.serverAutoApproveAt(kst(2026, 12, 7, 10).toLocal()), kst(2026, 12, 11));
    });
  });

  group('TerminationAutoApproval.of', () {
    final at = kst(2026, 12, 11);
    test('저장 필드 우선 · D-N + 날짜', () {
      final p = TerminationAutoApproval.of(autoApproveAt: at, requestedAt: kst(2026, 12, 1), now: kst(2026, 12, 7, 10));
      expect(p.kind, TerminationAutoApprovalKind.scheduled);
      expect(p.daysFromToday, 4);
      expect(p.text, '자동 승인 D-4 · 12/11 0시');
    });
    test('경계 전날 밤 = D-1', () {
      final p = TerminationAutoApproval.of(autoApproveAt: at, requestedAt: null, now: kst(2026, 12, 10, 23, 59));
      expect(p.text, '자동 승인 D-1 · 12/11 0시');
    });
    test('경계 시각 도달 · 아직 PENDING = 처리 대기(승인 완료로 합성하지 않음)', () {
      final p = TerminationAutoApproval.of(autoApproveAt: at, requestedAt: null, now: kst(2026, 12, 11));
      expect(p.kind, TerminationAutoApprovalKind.awaitingProcessing);
      expect(p.text, '자동 승인 처리 대기');
      final late = TerminationAutoApproval.of(autoApproveAt: at, requestedAt: null, now: kst(2026, 12, 13, 9));
      expect(late.text, '자동 승인 처리 대기 · 2일 지남');
    });
    test('필드 없는 옛 요청 — 같은 r 로 서버 공용식', () {
      final p = TerminationAutoApproval.of(autoApproveAt: null, requestedAt: kst(2026, 12, 7, 10), now: kst(2026, 12, 8, 9));
      expect(p.autoApproveAt, kst(2026, 12, 11));
      expect(p.text, '자동 승인 D-3 · 12/11 0시');
    });
    test('r 도 모르면 확인 필요 — 현재 시각으로 만들지 않는다', () {
      final p = TerminationAutoApproval.of(autoApproveAt: null, requestedAt: null, now: kst(2026, 12, 8));
      expect(p.kind, TerminationAutoApprovalKind.unknown);
      expect(p.autoApproveAt, isNull);
      expect(p.text, '자동 승인일 확인 필요');
    });
  });

  test('ApplicationModel 이 서버 필드를 읽는다 · toMap 에는 쓰지 않는다(서버 전용)', () {
    final app = ApplicationModel.fromMap({
      'uid': 'w1', 'businessId': 'b1', 'status': 'CONFIRMED', 'type': 'long_term',
      'workDate': Timestamp.fromDate(kst(2026, 10, 1)), 'appliedAt': Timestamp.fromDate(kst(2026, 10, 1)),
      'wage': 10000, 'wageType': 'hourly', 'selectedWorkType': '분류', 'startTime': '09:00', 'endTime': '18:00',
      'terminationStatus': 'PENDING',
      'terminationRequestedAt': Timestamp.fromDate(kst(2026, 12, 7, 10)),
      'terminationAutoApproveAt': Timestamp.fromDate(kst(2026, 12, 11)),
    }, 'a1');
    expect(app.terminationAutoApproveAt!.isAtSameMomentAs(kst(2026, 12, 11)), isTrue);
    expect(app.toMap().containsKey('terminationAutoApproveAt'), isFalse);
    expect(app.copyWith().terminationAutoApproveAt!.isAtSameMomentAs(kst(2026, 12, 11)), isTrue);
  });
}
