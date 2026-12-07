// [U2 · 2026-12-07] 느슨한 'H:M' 공용 함수 — 옛 사본(`split(':')` + int.parse)과 결과가 같은지 고정한다.
//   Kst.hmText · hmFields · parseMinutesLoose(exact) · parseMinutesLooseOrThrow · spanMinutes · trimToHm.
//   엄격한 Kst.parseMinutes 는 그대로(이 시험은 건드리지 않음).
import 'package:ALfit/time/time.dart';
import 'package:flutter_test/flutter_test.dart';

/// 옛 사본(시험 안 대조용) — wage_calculator `toMin` · attendance_model v1 꼴.
int? _oldLoose(String t) {
  final p = t.split(':');
  if (p.length < 2) return null;
  final h = int.tryParse(p[0]), m = int.tryParse(p[1]);
  return (h == null || m == null) ? null : h * 60 + m;
}

/// 옛 사본 — attendance_status_helper.timeToMinutes 꼴(try int.parse · 실패 0).
int _oldZero(String t) {
  try {
    final p = t.split(':');
    return int.parse(p[0]) * 60 + int.parse(p[1]);
  } catch (_) {
    return 0;
  }
}

/// 옛 사본 — format_helper.calcNetWorkTime / create_edit 꼴(종료<=시작 → +1440).
int? _oldSpan(String s, String e) {
  try {
    int toMins(String t) {
      final p = t.split(':');
      return int.parse(p[0]) * 60 + int.parse(p[1]);
    }
    final a = toMins(s);
    var b = toMins(e);
    if (b <= a) b += 1440;
    return b - a;
  } catch (_) {
    return null;
  }
}

const _corpus = [
  '09:30', '9:05', '9:5', '00:00', '23:59', '24:00', '25:00', '09:75', '09:30:15', '18:00:00',
  '', ':', '9', '0930', 'ab:cd', '09:', ':30', ' 09:30', '09:30 ', '-1:30', '+9:05', '09:3a', '9:30am', '1:2:3:4',
];

void main() {
  group('[U2] Kst 느슨한 H:M', () {
    test('정상 · H:MM · HH:MM:SS', () {
      expect(Kst.parseMinutesLoose('09:30'), 570);
      expect(Kst.parseMinutesLoose('9:05'), 545);
      expect(Kst.parseMinutesLoose('18:00:00'), 1080);
      expect(Kst.parseMinutesLoose('18:00:00', exact: true), isNull);
      expect(Kst.parseMinutesLoose('18:00', exact: true), 1080);
    });

    test('24:00 · 범위 밖은 검사 없음(옛 사본과 같음)', () {
      expect(Kst.parseMinutesLoose('24:00'), 1440);
      expect(Kst.parseMinutesLoose('25:00'), 1500);
      expect(Kst.parseMinutesLoose('09:75'), 615);
      // 엄격 함수는 그대로 거절.
      expect(Kst.parseMinutes('25:00'), isNull);
    });

    test('빈 값 · null · 이상 입력 → null', () {
      for (final s in ['', ':', '9', '0930', 'ab:cd', '09:', ':30', '09:3a']) {
        expect(Kst.parseMinutesLoose(s), isNull, reason: s);
      }
      expect(Kst.parseMinutesLoose(null), isNull);
    });

    test('hmText · hmFields — 칸 수와 칸별 실패', () {
      final t = Kst.hmText('09:30:15');
      expect((t.count, t.h, t.m), (3, '09', '30'));
      final one = Kst.hmText('9');
      expect((one.count, one.h, one.m), (1, '9', null));
      final f = Kst.hmFields('09:xx');
      expect((f.count, f.h, f.m), (2, 9, null));
      final e = Kst.hmFields('');
      expect((e.count, e.h, e.m), (1, null, null));
    });

    test('옛 사본과 같은 값(말뭉치 전수)', () {
      for (final s in _corpus) {
        expect(Kst.parseMinutesLoose(s), _oldLoose(s), reason: s);
        expect(Kst.parseMinutesLoose(s) ?? 0, _oldZero(s), reason: s);
      }
    });

    test('OrThrow — 같은 값 · 실패 예외 종류도 옛 int.parse 와 같음', () {
      expect(Kst.parseMinutesLooseOrThrow('09:30'), 570);
      expect(Kst.parseMinutesLooseOrThrow('09:30:59'), 570);
      expect(() => Kst.parseMinutesLooseOrThrow('ab:cd'), throwsFormatException);
      expect(() => Kst.parseMinutesLooseOrThrow('0930'), throwsRangeError);
    });

    test('spanMinutes — 밤샘 · 같은 시각 = invalid null([B5 invalid · 옛 24시간에서 바뀜]) · 실패 null(옛 사본과 같음)', () {
      expect(Kst.spanMinutes('09:00', '18:00'), 540);
      expect(Kst.spanMinutes('22:00', '06:00'), 480);
      expect(Kst.spanMinutes('09:00', '09:00'), isNull);
      expect(Kst.spanMinutes('22:00', '24:00'), 120);
      expect(Kst.spanMinutes('09:00', ''), isNull);
      expect(Kst.spanMinutes(null, '18:00'), isNull);
      for (final a in _corpus) {
        for (final b in ['18:00', '06:00', '09:30', 'x']) {
          expect(Kst.spanMinutes(a, b), Kst.isScheduledShiftInvalid(a, b) ? null : _oldSpan(a, b), reason: '$a~$b');
        }
      }
    });

    test('trimToHm — 초 자르기 · 콜론 없음 그대로 · null', () {
      expect(Kst.trimToHm('09:30:15'), '09:30');
      expect(Kst.trimToHm('09:30'), '09:30');
      expect(Kst.trimToHm('abc'), 'abc');
      expect(Kst.trimToHm(''), '');
      expect(Kst.trimToHm(null), isNull);
      for (final s in _corpus) {
        expect(Kst.trimToHm(s), s.split(':').take(2).join(':'), reason: s);
      }
    });
  });
}
