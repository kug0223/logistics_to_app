// [N8 · 조기 출근 차단 복원 · 대표 11-18 · 판정302] 앱 출근 버튼 하한 = 서버 후보 srvCheckInAdmitFromMs 와 같은 식.
//   열리는 시각 = min(근무일 KST 0시, 약속 시작 − earlyWindow(0~120 clamp)).
//   근무일 당일은 언제든 열리고, 전날로 넘어오는 출근(자정 직후 시작 근무의 유예)만 예전 경계를 쓴다 — '전날 출근만 막음'.
//   KST 기기 · UTC 기기(같은 instant · 다른 필드) 모두 같은 값이어야 한다.
//   도움말(화면 fallback) · FAQ 시드 · 첫 출근 안내 문구의 '10분 전부터' 제거도 원문으로 고정한다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/business_model.dart' show AttendanceRules;
import 'package:ALfit/screens/user/attendance_check_screen.dart';
import 'support/server_source.dart';

DateTime _kst(int y, int mo, int d, [int h = 0, int mi = 0]) =>
    DateTime.utc(y, mo, d, h, mi).subtract(const Duration(hours: 9));

ApplicationModel _work({
  required DateTime workDate,
  required String start,
  AttendanceRules? rules = const AttendanceRules(),
  bool longTerm = false,
}) =>
    ApplicationModel(
      id: 'app1',
      toId: 'to1',
      uid: 'u1',
      businessId: 'biz1',
      businessName: 'QA',
      toTitle: 'QA',
      status: AppStatus.confirmed,
      selectedWorkType: 'QA',
      startTime: start,
      endTime: '23:59',
      wage: 12000,
      workDate: workDate,
      appliedAt: _kst(2026, 10, 1),
      attendancePolicySnapshot: rules,
      applicationType: longTerm ? AppType.longTerm : null,
      workDays: longTerm ? const ['월', '화', '수', '목', '금', '토', '일'] : null,
    );

void main() {
  for (final utcDevice in [false, true]) {
    DateTime dev(DateTime t) => utcDevice ? t.toUtc() : t.toLocal();
    final label = utcDevice ? 'UTC 기기' : 'KST 기기';

    group(label, () {
      test('N8-1 단기 당일 20:00 · earlyWindow 30 → 근무일 0시부터(예전: 19:30)', () {
        final w = _work(workDate: dev(_kst(2026, 10, 17)), start: '20:00');
        expect(AttendanceCheckScreen.checkInOpensAt(w, dev(_kst(2026, 10, 17, 6)))!.toUtc(), _kst(2026, 10, 17));
      });

      test('N8-2 자정 직후 00:30 시작 · earlyWindow 60 → 전날 23:30 (전날 경계는 예전 그대로)', () {
        final w = _work(workDate: dev(_kst(2026, 10, 18)), start: '00:30', rules: const AttendanceRules(earlyWindow: 60));
        expect(AttendanceCheckScreen.checkInOpensAt(w, dev(_kst(2026, 10, 17, 23)))!.toUtc(), _kst(2026, 10, 17, 23, 30));
      });

      test('N8-3 earlyWindow 200 은 120 으로 clamp — 01:00 시작이면 전날 23:00', () {
        final w = _work(workDate: dev(_kst(2026, 10, 18)), start: '01:00', rules: const AttendanceRules(earlyWindow: 200));
        expect(AttendanceCheckScreen.checkInOpensAt(w, dev(_kst(2026, 10, 17, 22)))!.toUtc(), _kst(2026, 10, 17, 23));
      });

      test('N8-4 장기 = 오늘(KST) 0시부터 — 시작일과 무관', () {
        final w = _work(workDate: dev(_kst(2026, 9, 1)), start: '17:00', longTerm: true);
        expect(AttendanceCheckScreen.checkInOpensAt(w, dev(_kst(2026, 12, 1, 12, 56)))!.toUtc(), _kst(2026, 12, 1));
      });

      test('N8-5 정책 스냅샷 없음 · 시작 시각 못 읽음 → null(화면이 막지 않고 서버 판정)', () {
        expect(AttendanceCheckScreen.checkInOpensAt(_work(workDate: dev(_kst(2026, 10, 17)), start: '20:00', rules: null),
            dev(_kst(2026, 10, 17, 6))), isNull);
        expect(AttendanceCheckScreen.checkInOpensAt(_work(workDate: dev(_kst(2026, 10, 17)), start: 'xx'),
            dev(_kst(2026, 10, 17, 6))), isNull);
      });
    });
  }

  test('N8-6 서버 후보 index 의 하한과 같은 식(원문 짝)', () {
    final idx = readRepoSource('functions/src/index.ts');
    expect(idx, contains('return Math.min(srvKstDayStartMs(workDateMs), windowFromMs);'));
    final scr = readRepoSource('lib/screens/user/attendance_check_screen.dart');
    expect(scr, contains("final dayStart = FormatHelper.kstWallClockInstant(day, '00:00');"));
    expect(scr, contains('return dayStart.isBefore(windowFrom) ? dayStart : windowFrom;'));
  });

  test('N8-7 도움말(화면 fallback) · FAQ 시드 · 첫 출근 안내에서 "10분 전부터" 제거 · 같은 안내', () {
    for (final p in [
      'lib/screens/common/help_screen.dart',
      'lib/services/help_faq_service.dart',
    ]) {
      final s = readRepoSource(p);
      expect(s.contains('10분 전부터'), isFalse, reason: p);
      expect(s, contains('근무일 당일이면 시작 시간 전에도 출근'), reason: p);
    }
    // [A0 2026-12-03] 첫 출근 툴팁(TooltipContents.showFirstCheckIn)은 앱 어디서도 부르지 않아 삭제됐다.
    // 옛 문구가 되살아나지 않는지만 본다.
    expect(readRepoSource('lib/services/tooltip_service.dart').contains('10분 전부터'), isFalse);
  });
}
