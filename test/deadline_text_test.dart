// [B2 · 개념 지도 판정 §1 행1 · B2 보조 계약 · 2026-12-07] DeadlineText 경계 사례 표.
//
//   임박 = 닫히지 않음 + 실제 지원 마감까지 0 이상 · 24시간 이하(Duration 그대로 · 절삭 비교 없음) · null → false.
//   곧 시작 = 닫히지 않음 + 0 < 시작−지금 ≤ 2시간.
//   남은 시간 = 음수 null · 0 '마감 시각' · <1분 '1분 미만 남음' · 총분 내림 'n일 h시간' / 'h시간 m분' / 'm분' 남음(0 하위 단위 생략).
//   모든 시각은 UTC instant 로 만든다 — 기기 시간대와 무관(TZ=UTC 로 돌려도 같은 답).
import 'package:ALfit/presentation/presentation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 7, 3, 0); // KST 12:00
  const tick = Duration(microseconds: 1);

  group('[B2-D1] isImminent — 0 이상 · 24시간 이하', () {
    final cases = <(String, Duration?, bool, bool)>[
      // (이름, 마감−지금, closed, 기대)
      ('null 마감', null, false, false),
      ('-1tick(지남)', -tick, false, false),
      ('-1분', const Duration(minutes: -1), false, false),
      ('0(정확히 같은 순간 · 서버 deadline<now 경계)', Duration.zero, false, true),
      ('+1tick', tick, false, true),
      ('30분(옛 상세 30분 임계 안)', const Duration(minutes: 30), false, true),
      ('31분(옛 상세는 모집중 · 이제 임박)', const Duration(minutes: 31), false, true),
      ('2시간(옛 관리자 임계)', const Duration(hours: 2), false, true),
      ('24시간 정확', const Duration(hours: 24), false, true),
      ('24시간+1tick', const Duration(hours: 24) + tick, false, false),
      ('24시간 59분(옛 inHours<=24 절삭이 임박으로 보던 값)', const Duration(hours: 24, minutes: 59), false, false),
      ('닫힘이 우선 — 1시간 남아도', const Duration(hours: 1), true, false),
      ('닫힘 + 0', Duration.zero, true, false),
    ];
    for (final (name, left, closed, want) in cases) {
      test(name, () {
        final dl = left == null ? null : now.add(left);
        expect(DeadlineText.isImminent(dl, now, closed: closed), want);
      });
    }

    test('anyImminent — 열린 단위 마감만 받는다 · 하나라도 임박이면 true · 전부 null/밖이면 false', () {
      expect(DeadlineText.anyImminent([null, now.add(const Duration(hours: 30))], now), isFalse);
      expect(DeadlineText.anyImminent([now.add(const Duration(hours: 30)), now.add(const Duration(hours: 3))], now), isTrue);
      expect(DeadlineText.anyImminent(const [], now), isFalse);
      expect(DeadlineText.anyImminent([now.subtract(const Duration(minutes: 1))], now), isFalse);
    });

    test('기기 local 표현과 UTC 표현은 같은 instant 면 같은 답', () {
      final dl = now.add(const Duration(hours: 24));
      expect(DeadlineText.isImminent(dl.toLocal(), now, closed: false), isTrue);
      expect(DeadlineText.isImminent(dl, now.toLocal(), closed: false), isTrue);
    });
  });

  group('[B2-D2] isStartingSoon — 0 < 시작−지금 ≤ 2시간', () {
    final cases = <(String, Duration?, bool, bool)>[
      ('null', null, false, false),
      ('0(이미 시작 순간)', Duration.zero, false, false),
      ('+1tick', tick, false, true),
      ('-1분', const Duration(minutes: -1), false, false),
      ('2시간 정확', const Duration(hours: 2), false, true),
      ('2시간+1tick', const Duration(hours: 2) + tick, false, false),
      ('2시간 59초(옛 inMinutes<=120 절삭이 포함하던 값)', const Duration(hours: 2, seconds: 59), false, false),
      ('닫힘이 우선', const Duration(minutes: 30), true, false),
    ];
    for (final (name, left, closed, want) in cases) {
      test(name, () {
        final st = left == null ? null : now.add(left);
        expect(DeadlineText.isStartingSoon(st, now, closed: closed), want);
      });
    }
  });

  group('[B2-D3] remaining — 남은 시간 문구', () {
    final cases = <(Duration, String?)>[
      (-tick, null),
      (const Duration(minutes: -5), null),
      (Duration.zero, '마감 시각'),
      (tick, '1분 미만 남음'),
      (const Duration(seconds: 59), '1분 미만 남음'),
      (const Duration(minutes: 1), '1분 남음'),
      (const Duration(minutes: 59, seconds: 59), '59분 남음'),
      (const Duration(hours: 1), '1시간 남음'),
      (const Duration(hours: 1, minutes: 5), '1시간 5분 남음'),
      (const Duration(hours: 23, minutes: 59, seconds: 59), '23시간 59분 남음'),
      (const Duration(hours: 24), '1일 남음'),
      (const Duration(hours: 25, minutes: 30), '1일 1시간 남음'),
      (const Duration(days: 3, hours: 4, minutes: 59), '3일 4시간 남음'),
      (const Duration(days: 10), '10일 남음'),
    ];
    for (final (left, want) in cases) {
      test('$left → $want', () {
        expect(DeadlineText.remaining(now.add(left), now), want);
      });
    }
  });

  test('[B2-D4] 문구 상수 — 배지·보조·정각', () {
    expect(DeadlineText.imminentLabel, '마감임박');
    expect(DeadlineText.startingSoonLabel, '곧 시작');
    expect(DeadlineText.atDeadlineLabel, '마감 시각');
    expect(DeadlineText.imminentWindow, const Duration(hours: 24));
    expect(DeadlineText.startingSoonWindow, const Duration(hours: 2));
  });
}
