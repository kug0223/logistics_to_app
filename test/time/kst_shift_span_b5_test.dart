// [B5 · 12-07] 회차 종료 시각(밤샘) 공용 규칙.
//   [B5 invalid · 12-07 판정 B3B5 audit_1 §2] 예정 회차의 시작 == 종료 = 유효하지 않은 회차(null · 24시간·0분 아님):
//     Kst.shiftSpan · scheduledSpanAt · scheduledEndMinutes · spanMinutes · isScheduledShiftInvalid ·
//     ApplicationModel.shiftSpanOn/shiftEndInstant(On) · homeSpanFromMinutes.
//   일반 차이(shiftEndMinutes/shiftEndAfter false · contractEndAt)는 같은 시각 = 0분 그대로 · 실제 펀치(punchEndAfter)는 같은 벽시계 = 다음 날.
//   사례표: 주간 · 야간(종료<시작) · 같은 시각 · 24:00 · 못 읽음. 같은 시각이 아닌 칸은 옛 식과 결과가 같은지 대조한다.
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/ui/admin_home_board.dart';
import 'package:ALfit/time/time.dart';
import 'package:ALfit/utils/attendance_rounding_helper.dart';
import 'package:ALfit/utils/format_helper.dart';

DateTime _k(int y, int m, int d) => DateTime.utc(y, m, d);
DateTime _kst(int y, int m, int d, int h, [int mi = 0]) =>
    DateTime.utc(y, m, d, h, mi).subtract(const Duration(hours: 9));

void _same(DateTime? a, DateTime? b, String why) {
  if (a == null || b == null) {
    expect(a, b, reason: why);
    return;
  }
  expect(a.isAtSameMomentAs(b), isTrue, reason: '$why actual=${a.toUtc()} expected=${b.toUtc()}');
}

ApplicationModel _app(String start, String end, {DateTime? workDate, bool longTerm = false}) => ApplicationModel(
      id: 'a',
      uid: 'u',
      businessId: 'b',
      businessName: 'B',
      toId: 't',
      toTitle: 'T',
      selectedWorkType: 'W',
      startTime: start,
      endTime: end,
      workDate: workDate ?? _k(2026, 12, 7),
      status: AppStatus.confirmed,
      appliedAt: _k(2026, 12, 1),
      wage: 10000,
      wageType: 'daily',
      applicationType: longTerm ? AppType.longTerm : AppType.shortTerm,
    );

// ── 옛 식(이번에 지운 사본) — 결과 대조용 ──
DateTime? _oldAppEnd(DateTime day, String s, String e) {
  final st = FormatHelper.kstWallClockInstant(day, s);
  final en = FormatHelper.kstWallClockInstant(day, e);
  if (st == null || en == null) return null;
  return en.isAfter(st) ? en : en.add(const Duration(days: 1));
}

DateTime _oldContractEnd(DateTime wd, String s, String e) {
  final start = contractStartAt(wd, s);
  var end = contractStartAt(wd, e);
  if (end.isBefore(start)) end = end.add(const Duration(days: 1));
  return end;
}

void main() {
  final day = _k(2026, 12, 7);

  group('[B5-1] 사례표 — 예정 회차(invalid) · 일반 차이(0분) · 실제 펀치(다음 날)', () {
    // (시작, 종료, 예정 회차 종료 KST(null = invalid), 일반 차이 종료 KST(같은 시각 = 같은 날))
    final cases = <(String, String, DateTime?, DateTime)>[
      ('09:00', '18:00', _kst(2026, 12, 7, 18), _kst(2026, 12, 7, 18)), // 주간
      ('22:00', '06:00', _kst(2026, 12, 8, 6), _kst(2026, 12, 8, 6)), // 정상 야간 — 통과
      ('23:00', '00:00', _kst(2026, 12, 8, 0), _kst(2026, 12, 8, 0)), // 자정 종료
      ('10:00', '10:00', null, _kst(2026, 12, 7, 10)), // 같은 시각 — 예정 = invalid · 일반 차이 = 0분
      ('00:00', '00:00', null, _kst(2026, 12, 7, 0)),
      ('00:00', '24:00', _kst(2026, 12, 8, 0), _kst(2026, 12, 8, 0)), // 0 ≠ 1440 — invalid 아님(24:00 계약 보존)
      ('09:00', '24:00', _kst(2026, 12, 8, 0), _kst(2026, 12, 8, 0)), // 24:00 은 shiftSpan 만 허용
    ];
    for (final (s, e, scheduledEnd, generalEnd) in cases) {
      test('$s~$e', () {
        final a = Kst.shiftSpan(day, s, e);
        _same(a?.end, scheduledEnd, '예정 회차 종료');
        if (a != null) _same(a.start, Kst.at(day, s), '시작');
        expect(Kst.isScheduledShiftInvalid(s, e), scheduledEnd == null, reason: 'invalid 판정');
        // 분 · 시각 함수가 같은 규칙
        final sm = Kst.parseMinutes(s)!, em = Kst.parseMinutes(e, allow24: true)!;
        final sem = Kst.scheduledEndMinutes(sm, em);
        _same(sem == null ? null : Kst.atMinutes(day, sem), scheduledEnd, '분 예정');
        _same(Kst.atMinutes(day, Kst.shiftEndMinutes(sm, em, overnightWhenEqual: false)), generalEnd, '분 일반 차이');
        if (em < 1440) {
          final st = Kst.atMinutes(day, sm), en = Kst.atMinutes(day, em);
          _same(Kst.scheduledSpanAt(st, en)?.end, scheduledEnd, '시각 예정');
          _same(Kst.shiftEndAfter(st, en, overnightWhenEqual: false), generalEnd, '시각 일반 차이');
        }
      });
    }

    test('못 읽으면 null · 쌍 한쪽 null 이면 null · 못 읽는 값은 invalid 아님', () {
      expect(Kst.shiftSpan(day, '24:00', '02:00'), isNull);
      expect(Kst.shiftSpan(day, '09:00', '10:60'), isNull);
      expect(Kst.scheduledSpanAt(null, _kst(2026, 12, 7, 9)), isNull);
      expect(Kst.scheduledSpanAt(_kst(2026, 12, 7, 9), null), isNull);
      expect(Kst.shiftSpanAt(_kst(2026, 12, 7, 9), null, overnightWhenEqual: false), isNull);
      expect(Kst.isScheduledShiftInvalid('', ''), isFalse);
      expect(Kst.isScheduledShiftInvalid(null, '09:00'), isFalse);
      expect(Kst.isScheduledShiftInvalid('x', 'x'), isFalse);
      expect(Kst.isScheduledShiftInvalid('10:00', '10:00:00'), isTrue, reason: '저장 HH:MM:SS 도 같은 분');
    });

    test('실제 펀치 — 출근 이후가 아니면 다음 날(같은 벽시계 = 24시간 뒤 · 예정 규칙과 다름)', () {
      final ci = _kst(2026, 12, 7, 9);
      _same(Kst.punchEndAfter(ci, _kst(2026, 12, 7, 18)), _kst(2026, 12, 7, 18), '주간');
      _same(Kst.punchEndAfter(ci, _kst(2026, 12, 7, 9)), _kst(2026, 12, 8, 9), '같은 벽시계');
      _same(Kst.punchEndAfter(_kst(2026, 12, 7, 22), _kst(2026, 12, 7, 6)), _kst(2026, 12, 8, 6), '야간');
    });

    test('shiftEndAfter 는 종료의 표현(local/UTC)을 그대로 둔다', () {
      final s = DateTime.fromMillisecondsSinceEpoch(_kst(2026, 12, 7, 22).millisecondsSinceEpoch);
      final e = DateTime.fromMillisecondsSinceEpoch(_kst(2026, 12, 7, 6).millisecondsSinceEpoch);
      final r = Kst.shiftEndAfter(s, e, overnightWhenEqual: false);
      expect(r.isUtc, isFalse);
      _same(r, _kst(2026, 12, 8, 6), '야간 local');
      expect(Kst.shiftEndAfter(_kst(2026, 12, 7, 9), _kst(2026, 12, 7, 18), overnightWhenEqual: true).isUtc, isTrue);
    });

    test('spanMinutes — 같은 시각 = invalid(null · 24시간 아님)', () {
      expect(Kst.spanMinutes('10:00', '10:00'), isNull);
      expect(Kst.spanMinutes('22:00', '06:00'), 480);
      expect(Kst.spanMinutes('09:00', '18:00'), 540);
    });
  });

  group('[B5-2] 옮긴 사본 = 옛 식(같은 시각 칸만 invalid 로 바뀜)', () {
    const times = ['00:00', '00:30', '06:00', '09:00', '10:00', '12:00', '18:00', '22:00', '23:59', '24:00', '10:00:00', 'x'];

    test('ApplicationModel.shiftEndInstant(On) · shiftSpanOn — 단기·장기 · 같은 시각 = invalid(null)', () {
      var invalidSeen = 0;
      for (final s in times) {
        for (final e in times) {
          final short = _app(s, e);
          final eq = short.hasInvalidSchedule;
          if (eq) invalidSeen++;
          DateTime? want(DateTime d) => eq ? null : _oldAppEnd(d, s, e);
          _same(short.shiftEndInstant, want(day), '단기 $s~$e');
          _same(short.shiftEndInstantOn(_k(2026, 12, 20)), want(day), '단기는 day 무시 $s~$e');
          final long = _app(s, e, longTerm: true);
          expect(long.shiftEndInstant, isNull, reason: '장기 단일 종료 없음');
          _same(long.shiftEndInstantOn(_k(2026, 12, 20)), want(_k(2026, 12, 20)), '장기 $s~$e');
          final span = long.shiftSpanOn(_k(2026, 12, 20));
          _same(span?.start, want(_k(2026, 12, 20)) == null ? null : FormatHelper.kstWallClockInstant(_k(2026, 12, 20), s),
              '장기 시작 $s~$e');
        }
      }
      expect(invalidSeen, greaterThanOrEqualTo(10), reason: '같은 시각 칸(00:00:00·10:00:00 포함)이 실제로 시험됨');
    });

    test('invalid 약속 — 종료를 시간으로 단정하지 않음(단기·장기 · 며칠 지나도)', () {
      final now = _kst(2026, 12, 30, 12);
      final short = _app('10:00', '10:00');
      final long = _app('10:00', '10:00', longTerm: true);
      expect(short.hasShiftEndedAt(now), isFalse);
      expect(long.hasShiftEndedOn(_k(2026, 12, 20), now), isFalse, reason: "옛 '다음 날 지남' 대체 규칙도 쓰지 않음");
      final normal = _app('10:00', '11:00', longTerm: true);
      expect(normal.hasShiftEndedOn(_k(2026, 12, 20), now), isTrue, reason: '음성 대조 — 정상 회차는 종료');
      expect(_app('x', 'y', longTerm: true).hasShiftEndedOn(_k(2026, 12, 20), now), isTrue,
          reason: '못 읽는 시각의 옛 대체 규칙은 그대로');
    });

    test('contractEndAt — 같은 시각 같은 날(0분) 그대로', () {
      const hm = ['00:00', '06:00', '09:00', '10:00', '18:00', '22:00', '23:59'];
      for (final s in hm) {
        for (final e in hm) {
          final a = contractEndAt(day, s, e), b = _oldContractEnd(day, s, e);
          _same(a, b, '$s~$e');
          expect(a.isUtc, b.isUtc, reason: '표현 그대로 $s~$e');
        }
      }
      _same(contractEndAt(day, '10:00', '10:00'), _kst(2026, 12, 7, 10), '같은 시각 = 같은 날');
    });

    test('homeSpanFromMinutes — 같은 시각 = null(invalid) · 그 밖은 옛 식 · local 표현 그대로', () {
      for (final s in [0, 600, 1320, 1439]) {
        for (final e in [0, 360, 600, 1080, 1440]) {
          final sp = homeSpanFromMinutes(day, s, e);
          if (e == s) {
            expect(sp, isNull, reason: '$s~$e');
            continue;
          }
          final old = homeKstDayStart(day).add(Duration(minutes: e < s ? e + 1440 : e)).toLocal();
          expect(sp!.end, old, reason: '$s~$e');
        }
      }
    });
  });
}
