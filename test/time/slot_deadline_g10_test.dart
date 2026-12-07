// [INV1 G10 · 2026-12-07] 슬롯 지원 마감 시각(시작 − N 시간) 앱 정본 SlotDeadline.hoursBeforeStart.
//
//   SD-1 서버 사례표 — functions/src/posting/flex_slots.ts `calcDeadlineMs` 식
//        (`Date.UTC(y, mo-1, d, h-9, m) − N·3600000`)을 손으로 계산해 옮긴 값(ms · UTC ISO).
//        밤샘 회차(시작 22:00) · 자정 넘김(00:30 − 1h) · N = 0 · 연말 경계 · 48 시간 포함.
//   SD-2 근무일 표현 무관 — 근무일 키(DateTime.utc) · 저장 DATE_ONLY(KST 자정 instant) 가 같은 값.
//   SD-3 옛 사본 7곳과 같은 값 — 사본 꼴 3종(시험 안 대조용 재현)을 넓은 격자에서 비교.
import 'package:ALfit/time/time.dart';
import 'package:flutter_test/flutter_test.dart';

/// (근무일 'YYYY-MM-DD', 시작 'HH:MM', N 시간, 서버 calcDeadlineMs 결과 UTC ISO)
const _serverCases = <(String, String, int, String)>[
  ('2026-12-07', '09:00', 2, '2026-12-06T22:00:00.000Z'), // 일반 — 전날 UTC
  ('2026-12-07', '00:30', 1, '2026-12-06T14:30:00.000Z'), // 자정 넘김 — KST 12-06 23:30
  ('2026-12-07', '00:00', 0, '2026-12-06T15:00:00.000Z'), // 자정 시작 · N = 0
  ('2026-12-07', '09:00', 0, '2026-12-07T00:00:00.000Z'), // N = 0 — 시작 시각 그대로
  ('2026-12-07', '22:00', 2, '2026-12-07T11:00:00.000Z'), // 밤샘 회차(22:00~06:00) — 종료와 무관
  ('2027-01-01', '01:00', 3, '2026-12-31T13:00:00.000Z'), // 연말 경계 — KST 12-31 22:00
  ('2026-03-01', '10:00', 48, '2026-02-27T01:00:00.000Z'), // 48 시간 · 2월 말 경계
  ('2026-12-07', '23:59', 24, '2026-12-06T14:59:00.000Z'), // 하루 전 같은 시각
];

/// 서버 식 그대로(시험 안 재현 · ms).
int _serverCalc(String dateStr, String startTime, int hoursBefore) {
  final d = dateStr.split('-').map(int.parse).toList();
  final t = startTime.split(':').map(int.parse).toList();
  final startUtcMs = DateTime.utc(d[0], d[1], d[2], t[0] - 9, t[1]).millisecondsSinceEpoch;
  return startUtcMs - hoursBefore * 60 * 60 * 1000;
}

// ── 옛 사본 꼴(시험 안 대조용 · 이번 정리 전 lib 의 식 그대로) ──
/// edit_to_screen · edit_to_work_change_guard · to_firestore 꼴.
DateTime _oldMidnightForm(DateTime slotDate, String start, int n) {
  final parts = Kst.hmFields(start);
  final kstDay = Kst.dayOf(slotDate);
  return Kst.midnightOf(kstDay.year, kstDay.month, kstDay.day)
      .add(Duration(hours: parts.h ?? 0, minutes: parts.m ?? 0))
      .subtract(Duration(hours: n));
}

/// admin_to_group_card 3곳 꼴.
DateTime _oldAtMinutesForm(DateTime refDate, int h, int m, int n) =>
    Kst.atMinutes(refDate, h * 60 + m).subtract(Duration(hours: n));

/// create_to_screen 꼴(엄격 파싱 · 못 읽으면 null).
DateTime? _oldAtForm(DateTime day, String start, int n) =>
    Kst.at(day, start)?.subtract(Duration(hours: n));

void main() {
  group('[INV1 G10] SlotDeadline.hoursBeforeStart', () {
    test('SD-1 서버 calcDeadlineMs 사례표와 같다', () {
      for (final (date, start, n, iso) in _serverCases) {
        expect(_serverCalc(date, start, n), DateTime.parse(iso).millisecondsSinceEpoch,
            reason: '사례표 손계산 자체 확인 $date $start $n');
        final got = SlotDeadline.hoursBeforeStart(
            Kst.parseDayKey(date)!, Kst.parseMinutes(start)!, n);
        expect(got.isUtc, isTrue);
        expect(got.toIso8601String(), iso, reason: '$date $start −${n}h');
      }
    });

    test('SD-2 근무일 키 · 저장 DATE_ONLY(KST 자정 instant) 가 같은 값', () {
      for (final (date, start, n, iso) in _serverCases) {
        final key = Kst.parseDayKey(date)!;
        final instant = Kst.startOf(key); // 저장 slot.date 와 같은 KST 자정 시각
        final m = Kst.parseMinutes(start)!;
        expect(SlotDeadline.hoursBeforeStart(instant, m, n).toIso8601String(), iso);
        expect(SlotDeadline.hoursBeforeStart(instant.toLocal(), m, n).toIso8601String(), iso,
            reason: '기기 local 표현으로 읽은 같은 시각');
      }
    });

    test('SD-3 옛 사본 꼴 3종과 넓은 격자에서 같은 값', () {
      final days = ['2026-01-01', '2026-02-28', '2026-03-01', '2026-12-31', '2027-01-01', '2028-02-29'];
      const ns = [0, 1, 2, 3, 5, 12, 24, 48, 72];
      var compared = 0;
      for (final ds in days) {
        final key = Kst.parseDayKey(ds)!;
        final stored = Kst.startOf(key);
        for (var h = 0; h < 24; h++) {
          for (final mi in const [0, 1, 30, 59]) {
            final hm = '${h.toString().padLeft(2, '0')}:${mi.toString().padLeft(2, '0')}';
            for (final n in ns) {
              final want = SlotDeadline.hoursBeforeStart(stored, h * 60 + mi, n);
              expect(_oldMidnightForm(stored, hm, n).isAtSameMomentAs(want), isTrue, reason: '$ds $hm $n midnight');
              expect(_oldAtMinutesForm(stored, h, mi, n).isAtSameMomentAs(want), isTrue, reason: '$ds $hm $n atMinutes');
              expect(_oldAtForm(key, hm, n)!.isAtSameMomentAs(want), isTrue, reason: '$ds $hm $n at');
              expect(want.millisecondsSinceEpoch, _serverCalc(ds, hm, n), reason: '$ds $hm $n server');
              compared++;
            }
          }
        }
      }
      expect(compared, 6 * 24 * 4 * 9);
    });

    test('SD-4 느슨한 사본의 비정상 입력도 같은 값(분 범위 검사 없음 · 칸 실패 0)', () {
      final stored = Kst.startOf(Kst.parseDayKey('2026-12-07')!);
      for (final s in const ['9:5', '25:00', '07:75', 'x:30', '08:y', '10:00:00']) {
        final f = Kst.hmFields(s);
        final via = SlotDeadline.hoursBeforeStart(stored, (f.h ?? 0) * 60 + (f.m ?? 0), 2);
        expect(_oldMidnightForm(stored, s, 2).isAtSameMomentAs(via), isTrue, reason: s);
      }
    });
  });
}
