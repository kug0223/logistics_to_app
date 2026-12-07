// [F317-HOME-KST · 2026-12-03 감사317 ①] 관리자 홈 오늘 카드 — 회차 span · 징후 span · 다음 KST 자정 · 기준 시각 표시가
//   기기 시간대와 무관하게 같은 절대 시각을 쓰는지.
//
//   같은 instant 를 KST/UTC/UTC−8 기기에서 본다: 이 파일을 TZ 환경변수(KST 기본 · TZ=UTC0 · TZ=PST8PDT)로 세 번 돌린다.
//   단언은 모두 **절대 시각**(DateTime.utc) 비교라 세 실행에서 같은 값을 요구한다.
//   감사 반례: UTC−8 기기 now=2026-12-03T01:00Z(KST 10:00), 09:00–12:00 → 예전 식 span 17Z–20Z(시작 전) · 바른 span 00Z–03Z(현재).
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/ui/admin_home_board.dart';
import 'package:ALfit/models/ui/day_staffing_row.dart';
import 'package:ALfit/utils/format_helper.dart';

DayStaffingRow _row(String start, String end, {String wd = 'wd1'}) => DayStaffingRow.tryFromMap({
      'toId': 't1',
      'toTitle': '공고',
      'slotId': 's1',
      'wdId': wd,
      'workType': '포장',
      'startTime': start,
      'endTime': end,
      'requiredCount': 2,
      'confirmedCount': 1,
      'pendingCount': 0,
    })!;

HomeDayUnit _unit(String s, String e, {String wd = 'wd1'}) =>
    HomeDayUnit(businessId: 'b1', businessName: '가게', row: _row(s, e, wd: wd));

/// 같은 instant 인가(표현 local/UTC 무관).
void _same(DateTime actual, DateTime expected, {String? reason}) =>
    expect(actual.toUtc(), expected, reason: reason);

void main() {
  final offset = DateTime(2026, 12, 3).timeZoneOffset;
  // ignore: avoid_print
  print('[F317-HOME-KST] 기기 시간대 오프셋 = $offset');

  final now = DateTime.utc(2026, 12, 3, 1, 0); // KST 12/3 10:00
  final day = FormatHelper.toKstDate(now); // KST 근무일 D = 12/3

  group('F317-HOME-KST 같은 instant · 기기 시간대 무관', () {
    test('K1 감사 반례 — 09:00–12:00 회차 span = 00Z–03Z · KST 10:00 에 현재', () {
      final span = homeUnitSpan(day, _row('09:00', '12:00'))!;
      _same(span.start, DateTime.utc(2026, 12, 3, 0, 0));
      _same(span.end, DateTime.utc(2026, 12, 3, 3, 0));
      for (final n in [now, now.toLocal()]) {
        expect(HomeTodayBoard.phaseOf(day, _row('09:00', '12:00'), n), HomeUnitPhase.current);
      }
    });

    test('K2 분류 · 경계 — 시작 정각 = 현재, 종료 정각 = 종료, 다음 시작 = 시작 전', () {
      final units = [_unit('09:00', '12:00'), _unit('10:00', '11:00', wd: 'wd2'), _unit('13:00', '18:00', wd: 'wd3'),
        _unit('06:00', '10:00', wd: 'wd4')];
      final b = HomeTodayBoard.build(units: units, day: day, now: now.toLocal());
      expect(b.jNow, 2, reason: '09–12 · 10–11(시작 정각)');
      expect(b.jEnd, 1, reason: '06–10(종료 정각)');
      expect(b.jPre, 1);
      expect(b.nextStart, '13:00');
      _same(b.nextBoundaryAfter(now)!, DateTime.utc(2026, 12, 3, 2, 0), reason: '10–11 종료 = KST 11:00');
    });

    test('K3 야간 · 24:00 · 레거시 HH:mm:ss — 기존 분 파서 의미 보존', () {
      final night = homeUnitSpan(day, _row('22:00', '06:00'))!;
      _same(night.start, DateTime.utc(2026, 12, 3, 13, 0));
      _same(night.end, DateTime.utc(2026, 12, 3, 21, 0), reason: '익일 06:00 KST');
      final to24 = homeUnitSpan(day, _row('18:00', '24:00'))!;
      _same(to24.end, DateTime.utc(2026, 12, 3, 15, 0), reason: '24:00 = 다음 KST 자정');
      final legacy = homeUnitSpan(day, _row('09:00:00', '18:00:00'))!;
      _same(legacy.start, DateTime.utc(2026, 12, 3, 0, 0));
      _same(legacy.end, DateTime.utc(2026, 12, 3, 9, 0));
      expect(homeUnitSpan(day, _row('', '18:00')), isNull, reason: '시각 미상 = UNKNOWN(임의 채움 0)');
      // 징후 span 은 같은 helper(homeSpanFromMinutes) — 분 입력 그대로
      final sig = homeSpanFromMinutes(day, homeParseMinutes('22:00')!, homeParseMinutes('06:00')!)!;
      expect(sig.start, night.start);
      expect(sig.end, night.end);
    });

    test('K4 다음 KST 자정 — 자정 직전/정각/직후', () {
      _same(homeNextKstMidnight(now), DateTime.utc(2026, 12, 3, 15, 0));
      _same(homeNextKstMidnight(DateTime.utc(2026, 12, 3, 14, 59, 59)), DateTime.utc(2026, 12, 3, 15, 0));
      _same(homeNextKstMidnight(DateTime.utc(2026, 12, 3, 15, 0)), DateTime.utc(2026, 12, 4, 15, 0),
          reason: 'KST 자정 정각은 이미 새 근무일');
      _same(homeNextKstMidnight(DateTime.utc(2026, 12, 3, 15, 0).toLocal()), DateTime.utc(2026, 12, 4, 15, 0));
      _same(homeKstDayStart(day), DateTime.utc(2026, 12, 2, 15, 0));
      // 근무일 D 의 성분이 local DateTime 으로 와도(보드 day 필드) 같은 KST 자정
      _same(homeKstDayStart(DateTime(day.year, day.month, day.day)), DateTime.utc(2026, 12, 2, 15, 0));
    });

    test('K5 기준 · 마지막 확인 시각 표시 — KST 성분(같은 instant 면 기기와 무관하게 같은 글자)', () {
      for (final t in [now, now.toLocal()]) {
        expect(FormatHelper.formatTime(t), '10:00');
        expect(FormatHelper.formatDateShort(t), '12/3');
      }
      final lateNight = DateTime.utc(2026, 12, 3, 15, 30); // KST 12/4 00:30
      expect(FormatHelper.formatDateShort(lateNight.toLocal()), '12/4');
      expect(FormatHelper.formatTime(lateNight.toLocal()), '00:30');
    });
  });
}
