// [12-06 FSM 소급 후속 · 판정 records/reports/FSM_retro_audit_5_decision.md §6 · §8] 채택된 국소 후속 2건.
//   FP-1 P7 반복 focus — 같은 목적지라도 지목 대상이 다르면 새로 연다(푸시 중복 판정 키 = 목적지 + 대상 ID)
//   FP-2 D1 시작 가능 기간이 끝난 장기 공고 — 목록·카드·상세·지원 시트가 같은 공용 판정(isStartWindowExhausted)
//   FP-3 실기기2 N1 일자리 탭 안 상단 탭 전환 → 같은 재방문 판단(배지 낡음 0)
//   FP-4 실기기2 O2 단건 슬롯 카드의 '아직 안 읽음' = 한 번 읽기(실패 문구로 남지 않음)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/screens/user/worker_notification_destination.dart';
import 'package:ALfit/time/time.dart';

String _read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

TOModel _to({String type = TOType.contract, String? period = 'preset', DateTime? from, DateTime? until}) => TOModel(
      id: 'to1',
      businessId: 'biz1',
      businessName: '사업장',
      type: type,
      title: '장기 모집',
      creatorUID: 'admin1',
      status: TOStatus.active,
      deadlineType: 'NONE',
      hoursBeforeStart: 0,
      workDetails: const [],
      totalRequired: 1,
      totalConfirmed: 0,
      totalPending: 0,
      isPublished: true,
      publishMode: 'immediate',
      createdAt: DateTime(2026, 11, 1),
      statusUpdatedAt: DateTime(2026, 11, 1),
      contractPeriodType: period,
      workStartAvailableFrom: from,
      workStartAvailableUntil: until,
    );

void main() {
  test('FP-1 푸시 중복 판정 키에 지목 대상', () {
    expect(notificationFocusKey('renewal_proposal', 'A'), 'renewal_proposal#A');
    expect(notificationFocusKey('renewal_proposal', 'A'), isNot(notificationFocusKey('renewal_proposal', 'B')));
    expect(notificationFocusKey('my_applications', null), 'my_applications', reason: '대상 없으면 예전 키');
    expect(notificationFocusKey('my_applications', ''), 'my_applications');
    final w = _read('lib/screens/user/worker_notification_destination.dart');
    expect(w, contains("notificationFocusKey('renewal_proposal', pid)"));
    expect(w, contains("notificationFocusKey('my_applications', focus)"));
    final f = _read('lib/services/fcm_service.dart');
    expect(f, contains("destinationKey: notificationFocusKey('my_applications', data['applicationId']?.toString()),"));
    expect(f, contains("destinationKey: notificationFocusKey('my_applications', data['applicationId'] as String?),"));
    // 대상을 지목하는 my_applications 푸시는 모두 키에 대상을 싣는다.
    final focusPushes = RegExp(r"destinationKey: 'my_applications',\s*builder: \(_\) => MyApplicationsScreen\(\s*focusApplicationId");
    expect(focusPushes.hasMatch(f), isFalse);
  });

  group('FP-2 시작 가능 기간 끝', () {
    // 2026-12-06 12:00 KST
    setUp(() => AppClock.fixForTest(DateTime.utc(2026, 12, 6, 3)));
    tearDown(AppClock.resetForTest);

    test('판정 — KST 내일 > 마지막 날', () {
      final from = DateTime.utc(2026, 11, 27, 15); // 11-28 KST
      expect(_to(from: from, until: DateTime.utc(2026, 12, 4, 15)).isStartWindowExhausted, isTrue, reason: '12-05 끝');
      expect(_to(from: from, until: DateTime.utc(2026, 12, 5, 15)).isStartWindowExhausted, isTrue, reason: '오늘(12-06) 끝 — 당일 시작 불가');
      expect(_to(from: from, until: DateTime.utc(2026, 12, 6, 15)).isStartWindowExhausted, isFalse, reason: '내일(12-07) 선택 가능');
      expect(_to(period: 'custom', from: from, until: DateTime.utc(2026, 12, 4, 15)).isStartWindowExhausted, isFalse, reason: 'custom 은 판단 0');
      expect(_to().isStartWindowExhausted, isFalse, reason: 'legacy(필드 없음) 는 판단 0');
      expect(_to(type: TOType.flex, from: from, until: DateTime.utc(2026, 12, 4, 15)).isStartWindowExhausted, isFalse);
    });

    test('목록·카드·상세·시트가 같은 판정', () {
      expect(_read('lib/screens/user/tabs/user_job_tab.dart'), contains('if (to.isStartWindowExhausted) return false;'));
      expect(_read('lib/widgets/user/cards/user_to_card.dart'),
          contains('if (to.isManualClosed || to.isDeadlinePassed || to.isStartWindowExhausted) {'));
      final d = _read('lib/screens/common/job_posting_screen.dart');
      expect(d, contains('(to.isContractType && (to.isPostingExpired || to.isDeadlinePassed || to.isStartWindowExhausted))) {'));
      expect(d, contains('if (_to!.isContractType && (_to!.isDeadlinePassed || _to!.isPostingExpired || _to!.isStartWindowExhausted)) return true;'));
      expect(_read('lib/widgets/dialogs/apply/longterm_apply_sheet.dart'),
          contains('if (widget.to.isStartWindowExhausted) return false;'));
      // isClosed(관리자 공용 닫힘 판정)는 바꾸지 않는다 — 기존 지원·계약·관리자 화면 영향 0.
      final m = _read('lib/models/core/to_model.dart');
      final c = m.substring(m.indexOf('bool get isClosed =>'));
      expect(c.substring(0, c.indexOf(';')), isNot(contains('isStartWindowExhausted')));
    });
  });

  test('FP-3 상단 탭 전환 = 재방문', () {
    final t = _read('lib/screens/user/tabs/user_job_tab.dart');
    expect(t, contains('_tabController.addListener(_onInnerTabChanged);'));
    expect(t, contains('_tabController.removeListener(_onInnerTabChanged);'));
    final h = t.substring(t.indexOf('void _onInnerTabChanged() {'));
    expect(h.substring(0, h.indexOf('\n  }')), contains('if (i == 0) _onRevisit();'));
    // 재방문 판단은 내 지원 세대를 본다 — 취소가 세대를 올린다.
    expect(t, contains('_appsRevision(uid) != _appsRevAtLoad'));
  });

  test('FP-4 단건 슬롯 카드 첫 읽기', () {
    final c = _read('lib/widgets/admin/cards/admin_to_group_card.dart');
    final e = c.substring(c.indexOf('void _ensureSingleTOStats() {'));
    final body = e.substring(0, e.indexOf('\n  }\n'));
    final g = body.substring(body.indexOf('if (widget.groupItem.groupTOs.isNotEmpty) {'));
    expect(g, contains('if (first.hasLoadedStats || first.workDetailStatsFailed) return;'));
    expect(g, contains('_retrySingleTOStats()'));
    expect(body, contains('if (_singleStatsRequested) return;'), reason: '한 번만(자동 반복 0)');
  });
}
