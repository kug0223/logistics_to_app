// [A6 TIME · 2026-12-03] Kst · AppClock 단위 시험 — 기기 시간대 4가지에서 같은 답.
//
//   단언은 모두 **절대 시각**(DateTime.utc) 또는 근무일 키 비교라 어느 기기 시간대에서도 같은 값을 요구한다.
//   tools/time/run_tz_matrix.sh 가 이 폴더를 4번 돌린다(Dart 는 POSIX TZ 만 읽는다 · Windows 는 3글자 이름 · 일광절약 미적용):
//     KST-9 (Asia/Seoul) · UTC0 (UTC) · PST8 (America/Los_Angeles 겨울) · NZS-13 (Pacific/Auckland 여름).
//   IANA 이름(TZ=Asia/Seoul)은 Windows 에서 조용히 무시된다 — 그래서 실행기가 A6_TZ_OFFSET_MIN 으로 기대 오프셋을 넘기고
//   T0 가 실제 적용을 확인한다(조용한 폴백 = 실패).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/ui/admin_home_board.dart';
import 'package:ALfit/models/core/legal_terms_model.dart' show kstMidnightOfDate;
import 'package:ALfit/time/time.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/week_helper.dart';

DateTime _u(int y, int m, int d, [int h = 0, int mi = 0, int s = 0]) => DateTime.utc(y, m, d, h, mi, s);
DateTime _k(int y, int m, int d) => DateTime.utc(y, m, d); // 근무일 키

void _same(DateTime actual, DateTime expected, {String? reason}) =>
    expect(actual.isAtSameMomentAs(expected), isTrue, reason: '${reason ?? ''} actual=${actual.toUtc()} expected=$expected');

void main() {
  final offsetMin = DateTime(2026, 12, 3).timeZoneOffset.inMinutes;
  // ignore: avoid_print
  print('[A6-KST] 기기 시간대 오프셋 = $offsetMin 분 (TZ=${Platform.environment['TZ'] ?? '기본'})');

  tearDown(AppClock.resetForTest);

  test('T0 실행 시간대가 기대와 같다(조용한 폴백 방지)', () {
    final expected = Platform.environment['A6_TZ_OFFSET_MIN'];
    if (expected == null) return; // 단독 실행(개발 기기 기본 시간대)
    expect(offsetMin, int.parse(expected), reason: 'TZ=${Platform.environment['TZ']} 가 적용되지 않았다');
  });

  group('[K1] 자정 직전/직후', () {
    final before = _u(2026, 12, 2, 14, 59, 59); // KST 12/2 23:59:59
    final after = _u(2026, 12, 2, 15); // KST 12/3 00:00:00
    test('dayOf · dayKey · today · isToday', () {
      expect(Kst.dayOf(before), _k(2026, 12, 2));
      expect(Kst.dayOf(after), _k(2026, 12, 3));
      expect(Kst.dayOf(before.toLocal()), _k(2026, 12, 2), reason: '표현(local/UTC) 무관');
      expect(Kst.dayKey(after), '2026-12-03');
      expect(Kst.today(now: before), _k(2026, 12, 2));
      expect(Kst.isToday(after, now: before), isFalse);
      expect(Kst.isToday(_u(2026, 12, 1, 15), now: before), isTrue, reason: 'KST 12/2 00:00 은 12/2');
      expect(Kst.daysFromToday(after, now: before), 1);
      expect(Kst.daysBetween(after, before), -1);
    });
    test('dayRange · startOf · nextMidnight · midnightOf', () {
      final r = Kst.dayRange(before);
      _same(r.start, _u(2026, 12, 1, 15));
      _same(r.end, _u(2026, 12, 2, 15));
      _same(Kst.dayRange(after).start, after, reason: '자정 정각은 그 날의 시작');
      _same(Kst.startOf(_k(2026, 12, 3)), after);
      _same(Kst.nextMidnight(before), after);
      _same(Kst.nextMidnight(after), _u(2026, 12, 3, 15), reason: '자정 정각의 다음 자정은 하루 뒤');
      _same(Kst.midnightOf(2026, 12, 3), after);
      expect(Kst.startOf(after).isUtc, isTrue, reason: '돌려주는 시각은 UTC 표현');
    });
    test('at · atMinutes · shiftSpan(00:30 은 UTC 전날 · 야간 · 24:00)', () {
      final day = _k(2026, 12, 3);
      _same(Kst.at(day, '00:30')!, _u(2026, 12, 2, 15, 30));
      _same(Kst.at(day, '10:00')!, _u(2026, 12, 3, 1));
      _same(Kst.at(day, '23:59')!, _u(2026, 12, 3, 14, 59));
      expect(Kst.at(day, '24:00'), isNull);
      expect(Kst.at(day, '9시'), isNull);
      expect(Kst.at(day, '25:00'), isNull);
      expect(Kst.at(day, '10:60'), isNull);
      _same(Kst.atMinutes(day, 1500), _u(2026, 12, 3, 16), reason: '1440 넘으면 다음 날');
      final night = Kst.shiftSpan(day, '22:00', '06:00')!;
      _same(night.start, _u(2026, 12, 3, 13));
      _same(night.end, _u(2026, 12, 3, 21), reason: '종료 ≤ 시작 → 다음 날 06:00');
      final full = Kst.shiftSpan(day, '09:00', '24:00')!;
      _same(full.end, _u(2026, 12, 3, 15), reason: '24:00 = 다음 날 자정');
      // [B5 invalid · 12-07] 같으면 유효하지 않은 회차(옛: 24시간 근무) — 판정 B3B5_time_boundary_audit_1 §2.
      expect(Kst.shiftSpan(day, '09:00', '09:00'), isNull, reason: '같으면 invalid(24시간 아님)');
      expect(Kst.shiftSpan(day, null, '10:00'), isNull);
      expect(Kst.parseMinutes('24:00'), isNull);
      expect(Kst.parseMinutes('24:00', allow24: true), 1440);
      expect(Kst.parseMinutes('24:01', allow24: true), isNull);
      expect(Kst.parseMinutes('7:05'), 425);
    });
  });

  group('[K2] 월말/월초', () {
    final endNov = _u(2026, 11, 30, 14, 59); // KST 11/30 23:59
    final startDec = _u(2026, 11, 30, 15); // KST 12/1 00:00
    test('monthRange · isInMonth · isSameMonth · monthKey · monthStartDay', () {
      final nov = Kst.monthRange(endNov);
      _same(nov.start, _u(2026, 10, 31, 15));
      _same(nov.end, startDec);
      final dec = Kst.monthRange(startDec);
      _same(dec.start, startDec);
      _same(dec.end, _u(2026, 12, 31, 15));
      expect(Kst.isInMonth(endNov, 2026, 11), isTrue);
      expect(Kst.isInMonth(startDec, 2026, 11), isFalse, reason: 'KST 1일 근무는 전달로 빠지지 않는다');
      expect(Kst.isSameMonth(endNov, startDec), isFalse);
      expect(Kst.monthKey(startDec), '2026-12');
      expect(Kst.monthStartDay(_u(2026, 12, 15, 3)), _k(2026, 12, 1));
      final m13 = Kst.monthRangeOf(2026, 13);
      _same(m13.start, _u(2026, 12, 31, 15), reason: '13월 = 다음 해 1월');
      expect(Kst.lastDayOfMonth(2026, 2), 28);
      expect(Kst.lastDayOfMonth(2028, 2), 29);
      expect(Kst.lastDayOfMonth(2026, 12), 31);
    });
    test('addDays 월 넘김 · 윤년 2/29', () {
      expect(Kst.addDays(_k(2026, 1, 31), 1), _k(2026, 2, 1));
      expect(Kst.addDays(_k(2028, 2, 28), 1), _k(2028, 2, 29));
      expect(Kst.dayOf(_u(2028, 2, 28, 15)), _k(2028, 2, 29));
      expect(Kst.addDays(_u(2026, 3, 31, 15), -1), _k(2026, 3, 31), reason: 'KST 4/1 의 전날');
    });
  });

  group('[K3] 연말', () {
    final lastMoment = _u(2026, 12, 31, 14, 59, 59); // KST 12/31 23:59:59
    final newYear = _u(2026, 12, 31, 15); // KST 2027-01-01 00:00
    test('연 넘김 dayOf · monthRange · weekStart · daysBetween · today', () {
      expect(Kst.dayOf(lastMoment), _k(2026, 12, 31));
      expect(Kst.dayOf(newYear), _k(2027, 1, 1));
      expect(Kst.dayKey(newYear), '2027-01-01');
      _same(Kst.monthRange(lastMoment).end, newYear);
      _same(Kst.monthRange(newYear).end, _u(2027, 1, 31, 15));
      expect(Kst.weekStart(newYear), _k(2026, 12, 28), reason: '2027-01-01(금) 주의 월요일');
      expect(Kst.weekStart(_k(2026, 12, 28)), _k(2026, 12, 28), reason: '월요일은 그대로');
      expect(Kst.weekStart(_u(2026, 12, 27, 14, 59)), _k(2026, 12, 21), reason: 'KST 12/27(일) 23:59');
      expect(Kst.daysBetween(lastMoment, newYear), 1);
      expect(Kst.daysBetween(_k(2026, 1, 1), _k(2027, 1, 1)), 365);
      AppClock.fixForTest(newYear);
      expect(Kst.today(), _k(2027, 1, 1));
      expect(Kst.todayKey(), '2027-01-01');
      expect(Kst.isToday(_k(2027, 1, 1)), isTrue);
      expect(Kst.addDays(_k(2026, 12, 31), 1), _k(2027, 1, 1));
    });
  });

  group('[K4] 변환 · 키 · 파싱', () {
    test('키는 dayOf 에 넣어도 그대로 · isDayKey', () {
      for (final k in [_k(2026, 1, 1), _k(2026, 12, 31), _k(2028, 2, 29)]) {
        expect(Kst.dayOf(k), k);
        expect(Kst.isDayKey(k), isTrue);
      }
      expect(Kst.isDayKey(_u(2026, 1, 1, 15)), isFalse);
      expect(Kst.isDayKey(DateTime(2026, 1, 1)), isFalse, reason: 'local 표현은 키가 아니다');
    });
    test('dayOfCivil — 달력에서 고른 local 날짜는 성분 그대로(기기 시간대 무관)', () {
      final picked = DateTime(2026, 9, 28); // 기기 local 자정
      expect(Kst.dayOfCivil(picked), _k(2026, 9, 28));
      // 같은 값을 시각으로 보면 KST 보다 동쪽 기기(NZ +13)에서 하루 밀린다 — dayOfCivil 이 있는 이유.
      final viaInstant = Kst.dayOf(picked);
      expect(viaInstant, offsetMin > 9 * 60 ? _k(2026, 9, 27) : _k(2026, 9, 28));
    });
    test('parseDayKey 엄격 · dayOfYmd 넘침 거부', () {
      expect(Kst.parseDayKey('2026-12-03'), _k(2026, 12, 3));
      expect(Kst.parseDayKey(' 2028-02-29 '), _k(2028, 2, 29));
      for (final bad in ['2026-02-30', '2026-13-01', '2026-1-5', '2026/12/03', '20261203', '', null, '2026-12-03T00:00']) {
        expect(Kst.parseDayKey(bad), isNull, reason: '$bad');
      }
      expect(Kst.dayOfYmd(2026, 2, 29), isNull);
      expect(Kst.dayOfYmd(2026, 0, 1), isNull);
      expect(Kst.dayOfYmd(2026, 4, 30), _k(2026, 4, 30));
    });
    test('wall — KST 벽시계 성분', () {
      final w = Kst.wall(_u(2026, 12, 2, 15, 30));
      expect([w.year, w.month, w.day, w.hour, w.minute], [2026, 12, 3, 0, 30]);
    });
  });

  group('[K5] 표시', () {
    test('format · weekdayKo — 기기 시간대 무관', () {
      final t = _u(2026, 12, 2, 15, 30); // KST 12/3(목) 00:30
      expect(Kst.format(t, 'yyyy.MM.dd HH:mm'), '2026.12.03 00:30');
      expect(Kst.format(t.toLocal(), 'M/d HH:mm'), '12/3 00:30');
      expect(Kst.format(_k(2026, 12, 3), 'yyyy-MM-dd'), '2026-12-03', reason: '키는 날짜 패턴');
      expect(Kst.weekdayKo(t), '목');
      expect(Kst.weekdayKo(_k(2027, 1, 1)), '금');
      expect(Kst.weekdayKo(_u(2026, 12, 27, 14, 59)), '일');
    });
  });

  group('[K6] 옛 도우미와 같은 시각(③ 이전 근거)', () {
    // 자정·월말·연말·윤일 경계 근처 시각 격자.
    final grid = <DateTime>[
      for (final base in [_u(2026, 12, 2, 15), _u(2026, 11, 30, 15), _u(2026, 12, 31, 15), _u(2028, 2, 28, 15), _u(2026, 6, 15, 3)])
        for (final d in const [Duration(seconds: -1), Duration.zero, Duration(hours: 9), Duration(hours: 14, minutes: 59)])
          base.add(d),
    ];
    test('FormatHelper — toKstDate · toKstDateKey · kstDayRange · kstMonthRange · kstMidnightOfKstDay · isSameKstMonth', () {
      for (final t in grid) {
        for (final x in [t, t.toLocal()]) {
          expect(Kst.dayOf(x), FormatHelper.toKstDate(x), reason: '$t');
          expect(Kst.dayKey(x), FormatHelper.toKstDateKey(x), reason: '$t');
          final (ds, de) = FormatHelper.kstDayRange(x);
          _same(Kst.dayRange(x).start, ds);
          _same(Kst.dayRange(x).end, de);
          final (ms, me) = FormatHelper.kstMonthRange(x);
          _same(Kst.monthRange(x).start, ms);
          _same(Kst.monthRange(x).end, me);
          _same(Kst.startOf(x), FormatHelper.kstMidnightOfKstDay(x));
          final k = Kst.dayOf(x);
          expect(Kst.isInMonth(x, k.year, k.month), FormatHelper.isSameKstMonth(x, k));
          expect(Kst.weekdayKo(x), FormatHelper.weekday(x));
          expect(Kst.weekStart(x), WeekHelper.weekStart(x));
          expect(Kst.monthKey(x), FormatHelper.formatYearMonthISO(x));
        }
      }
    });
    test('FormatHelper — kstWallClockInstant · kstDayKeyOfCivil · parseKstDateKey', () {
      final day = _k(2026, 12, 3);
      for (final hm in ['00:00', '00:30', '09:05', '23:59', '24:00', 'x', '10']) {
        final a = Kst.at(day, hm), b = FormatHelper.kstWallClockInstant(day, hm);
        expect(a == null, b == null, reason: hm);
        if (a != null) _same(a, b!);
      }
      expect(Kst.dayOfCivil(DateTime(2026, 9, 28)), FormatHelper.kstDayKeyOfCivil(DateTime(2026, 9, 28)));
      expect(Kst.parseDayKey('2026-12-03'), FormatHelper.parseKstDateKey('2026-12-03'));
      // [R6 J28] parseKstDateKey = Kst.parseDayKey 위임 — 없는 날짜는 굴리지 않고 null(옛 굴림 제거).
      expect(FormatHelper.parseKstDateKey('2026-02-30'), isNull);
      expect(Kst.parseDayKey('2026-02-30'), isNull);
    });
    test('홈 도우미 — homeKstDayStart · homeNextKstMidnight · homeSpanFromMinutes · homeCivilDayOfYmd · homeDialogDay · kstMidnightOfDate', () {
      for (final t in grid) {
        _same(Kst.nextMidnight(t), homeNextKstMidnight(t));
        final day = Kst.dayOf(t);
        _same(Kst.startOf(day), homeKstDayStart(day));
        _same(Kst.startOf(day), homeDialogDay(day));
        _same(Kst.midnightOf(day.year, day.month, day.day), kstMidnightOfDate(day.year, day.month, day.day));
        for (final (s, e) in const [(540, 720), (1320, 360), (540, 1440), (0, 0)]) {
          final old = homeSpanFromMinutes(day, s, e);
          String hm(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
          final neuOrNull = Kst.shiftSpan(day, hm(s), hm(e));
          if (s == e) { // [B5 invalid] 같은 시각 — 둘 다 null
            expect(old, isNull);
            expect(neuOrNull, isNull);
            continue;
          }
          final neu = neuOrNull!;
          _same(neu.start, old!.start);
          _same(neu.end, old.end);
        }
      }
      expect(Kst.parseDayKey('2026-12-03'), homeCivilDayOfYmd('2026-12-03'));
      // [R6 J28 · T2 적용] 홈 보드 homeCivilDayOfYmd 도 Kst.parseDayKey 로 위임 — 비정규형 '2026-1-5' = null(굴림 0).
      expect(homeCivilDayOfYmd('2026-1-5'), isNull);
      expect(Kst.parseDayKey('2026-1-5'), isNull);
      // 차이(의도): 옛 홈 도우미는 local 표현 — `==` 는 다르고 같은 시각이다.
      final oldNext = homeNextKstMidnight(_u(2026, 12, 2, 3));
      expect(oldNext.isUtc, isFalse);
      expect(Kst.nextMidnight(_u(2026, 12, 2, 3)).isUtc, isTrue);
    });
  });

  group('[C] AppClock', () {
    test('C1 기본은 실제 시계', () {
      final before = DateTime.now();
      final n = AppClock.now();
      expect(n.isBefore(before.subtract(const Duration(seconds: 1))), isFalse);
      expect(AppClock.isOverridden, isFalse);
    });
    test('C2 고정 · 앞당기기 · 되돌리기', () {
      final t = _u(2026, 12, 2, 14, 59, 59);
      AppClock.fixForTest(t);
      expect(AppClock.now(), t);
      expect(AppClock.isOverridden, isTrue);
      expect(Kst.today(), _k(2026, 12, 2));
      AppClock.advanceForTest(const Duration(seconds: 1));
      expect(Kst.today(), _k(2026, 12, 3), reason: '자정을 넘기면 오늘이 바뀐다');
      expect(AppClock.nowUtc(), _u(2026, 12, 2, 15));
      expect(AppClock.nowMs(), _u(2026, 12, 2, 15).millisecondsSinceEpoch);
      AppClock.resetForTest();
      expect(AppClock.isOverridden, isFalse);
    });
    test('C3 공급 함수 · 고정 없이 앞당기면 오류', () {
      var t = _u(2026, 1, 1);
      AppClock.sourceForTest(() => t);
      expect(AppClock.now(), _u(2026, 1, 1));
      t = _u(2026, 1, 2);
      expect(AppClock.now(), _u(2026, 1, 2));
      expect(() => AppClock.advanceForTest(const Duration(days: 1)), throwsStateError);
      AppClock.fixForTest(_u(2026, 3, 1));
      expect(AppClock.now(), _u(2026, 3, 1), reason: '고정이 공급 함수를 대신한다');
    });
  });
}
