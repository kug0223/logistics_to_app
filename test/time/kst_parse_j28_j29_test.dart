// [R6 J28·J29 · 2026-12-04] 날짜 키·시각 파서 — 관대 파서를 엄격 공통 장치(Kst)로 위임한다.
//   J28: 'YYYY-MM-DD' 없는 날짜·비정규형은 null(다음 달로 굴리지 않음) · 윤일·월말 유지 · 호출부가 null 을 건너뛴다(오늘로 대체 0).
//   J29: 회차 = Kst.shiftSpan(시작 00:00–23:59 · 종료 24:00 까지 · 종료≤시작 익일) · 한 시각 = Kst.at ·
//        레거시 HH:mm:ss 는 호환층(FormatHelper.legacyHm)에서만 정규화 · 24:01·분60·시25·시작24:00 거절.
//   ※ 홈 보드 모델(admin_home_board.dart homeParseMinutes·homeCivilDayOfYmd)은 T2 소유 — 인계 목록.
import 'dart:io';

import 'package:ALfit/time/time.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('[R6 J28] parseKstDateKey = Kst.parseDayKey', () {
    test('없는 날짜·13월·비정규형 → null', () {
      for (final k in ['2026-02-30', '2026-13-01', '2026-00-10', '2026-04-31', '2026/09/28', '2026-9-28', '20260928xx', '', ' ']) {
        expect(FormatHelper.parseKstDateKey(k), isNull, reason: k);
      }
    });

    test('윤일·월말·연말 유지', () {
      expect(FormatHelper.parseKstDateKey('2028-02-29'), DateTime.utc(2028, 2, 29));
      expect(FormatHelper.parseKstDateKey('2027-02-29'), isNull);
      expect(FormatHelper.parseKstDateKey('2026-01-31'), DateTime.utc(2026, 1, 31));
      expect(FormatHelper.parseKstDateKey('2026-12-31'), DateTime.utc(2026, 12, 31));
    });

    test('호출부는 null 을 건너뛴다(오늘로 조용히 대체 0)', () {
      final src = File('lib/screens/user/home_recruitable_projection.dart').readAsStringSync();
      final i = src.indexOf('FormatHelper.parseKstDateKey(key)');
      expect(i, greaterThan(0));
      final after = src.substring(i, i + 200);
      expect(after, contains('null'));
      expect(after, isNot(contains('AppClock.now')));
    });
  });

  group('[R6 J29] 한 시각 = Kst.at · 회차 = Kst.shiftSpan', () {
    final day = DateTime.utc(2026, 9, 28);
    final kst0 = Kst.startOf(day);

    test('kstWallClockInstant: 정상 · 레거시 HH:mm:ss 호환 · 24:00/24:01/분60/시25 null', () {
      expect(FormatHelper.kstWallClockInstant(day, '09:30'), kst0.add(const Duration(hours: 9, minutes: 30)));
      expect(FormatHelper.kstWallClockInstant(day, '09:30:00'), kst0.add(const Duration(hours: 9, minutes: 30)));
      for (final bad in ['24:00', '24:01', '10:60', '25:00', '9', '', 'ab:cd', '10:00:0']) {
        expect(FormatHelper.kstWallClockInstant(day, bad), isNull, reason: bad);
      }
    });

    test('legacyHm 은 초 2자리만 떼고 나머지는 그대로(보정 0)', () {
      expect(FormatHelper.legacyHm('23:59:59'), '23:59');
      expect(FormatHelper.legacyHm('24:59'), '24:59');
      expect(FormatHelper.legacyHm(' 10:00 '), '10:00');
      expect(FormatHelper.legacyHm(null), isNull);
    });

    test('shiftSpan: 23:00→02:00 익일 · 09:00→24:00 · 동시각 24h · 잘못된 값 null', () {
      final a = Kst.shiftSpan(day, '23:00', '02:00')!;
      expect(a.end.difference(a.start), const Duration(hours: 3));
      expect(a.start, kst0.add(const Duration(hours: 23)));
      final b = Kst.shiftSpan(day, '09:00', '24:00')!;
      expect(b.end, kst0.add(const Duration(hours: 24)));
      final c = Kst.shiftSpan(day, '10:00', '10:00')!;
      expect(c.end.difference(c.start), const Duration(hours: 24));
      expect(Kst.shiftSpan(day, '24:00', '02:00'), isNull, reason: '시작 24:00');
      expect(Kst.shiftSpan(day, '09:00', '24:01'), isNull);
      expect(Kst.shiftSpan(day, '09:00', '10:60'), isNull);
      expect(Kst.shiftSpan(day, '25:00', '10:00'), isNull);
      expect(Kst.shiftSpan(day, '24:59', '10:00'), isNull, reason: '옛 홈 파서가 허용하던 시작 24:59');
    });

    test('UTC 표현 전환 전후 구간 길이·정렬 같음', () {
      final s = Kst.shiftSpan(day, '22:00', '06:00')!;
      expect(s.end.toLocal().difference(s.start.toLocal()), s.end.difference(s.start));
      expect(s.start.toLocal().isAtSameMomentAs(s.start), isTrue);
    });

    test('관리자 홈 근태 집계는 공통 shiftSpan + 호환층을 쓴다(홈 전용 파서 0)', () {
      final src = File('lib/screens/business_admin/business_admin_home_screen.dart').readAsStringSync();
      expect(src, contains('Kst.shiftSpan(today, FormatHelper.legacyHm(start), FormatHelper.legacyHm(end))'));
      expect(src, isNot(contains('homeSpanFromMinutes(today, s, e)')));
    });
  });
}
