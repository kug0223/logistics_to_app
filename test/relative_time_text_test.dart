// [B2 · 개념 지도 판정 §1 행2 · 2026-12-07] RelativeTimeText 경계 사례 표.
//
//   경과(instant 차) <1분 '방금 전' · <1시간 n분 전 · <24시간 n시간 전 · <168시간 n일 전 · 168시간 이상 KST 절대 날짜.
//   절대 날짜는 now 의 KST 연도와 같으면 M/D, 다르면 YYYY/M/D · withTime 이면 KST HH:mm 을 붙인다.
//   미래는 표시 경과만 0 → '방금 전' · null → null(호출부가 메타를 숨김).
//   모든 시각은 UTC instant 로 만든다 — 기기 시간대와 무관(KST 자정 근처 값은 UTC 기기에서 하루 어긋나던 반례).
import 'package:ALfit/presentation/presentation.dart';
import 'package:flutter_test/flutter_test.dart';

/// KST 벽시계 → UTC instant.
DateTime kst(int y, int m, int d, [int h = 0, int mi = 0, int s = 0]) =>
    DateTime.utc(y, m, d, h, mi, s).subtract(const Duration(hours: 9));

void main() {
  final now = kst(2026, 12, 7, 12, 0);

  group('[B2-R1] ago — 경과 경계', () {
    final cases = <(String, Duration, String)>[
      ('0', Duration.zero, '방금 전'),
      ('59초', const Duration(seconds: 59), '방금 전'),
      ('60초', const Duration(seconds: 60), '1분 전'),
      ('59분 59초', const Duration(minutes: 59, seconds: 59), '59분 전'),
      ('60분', const Duration(minutes: 60), '1시간 전'),
      ('23시간 59분', const Duration(hours: 23, minutes: 59), '23시간 전'),
      ('24시간', const Duration(hours: 24), '1일 전'),
      ('47시간 59분', const Duration(hours: 47, minutes: 59), '1일 전'),
      ('167시간 59분', const Duration(hours: 167, minutes: 59), '6일 전'),
      ('168시간 → KST 날짜', const Duration(hours: 168), '11/30'),
    ];
    for (final (name, elapsed, want) in cases) {
      test(name, () => expect(RelativeTimeText.ago(now.subtract(elapsed), now), want));
    }

    test('미래 timestamp — 표시 경과만 0 으로 제한 → 방금 전(1초 · 3일 모두)', () {
      expect(RelativeTimeText.ago(now.add(const Duration(seconds: 1)), now), '방금 전');
      expect(RelativeTimeText.ago(now.add(const Duration(days: 3)), now), '방금 전');
    });

    test('null → null (now/0 으로 채우지 않는다)', () {
      expect(RelativeTimeText.ago(null, now), isNull);
      expect(RelativeTimeText.labeled('지원', null, now), isNull);
    });

    test('경과는 instant 차 — KST 자정을 넘겨도 24시간 전이 아니면 n시간 전', () {
      // KST 어제 23:50 → 오늘 00:10 = 20분
      expect(RelativeTimeText.ago(kst(2026, 12, 6, 23, 50), kst(2026, 12, 7, 0, 10)), '20분 전');
    });
  });

  group('[B2-R2] 절대 날짜 — KST · 연도', () {
    test('같은 KST 연도 → M/D', () {
      expect(RelativeTimeText.ago(kst(2026, 3, 5, 9), now), '3/5');
    });

    test('다른 KST 연도 → YYYY/M/D', () {
      expect(RelativeTimeText.ago(kst(2025, 12, 20, 9), now), '2025/12/20');
    });

    test('KST 자정 직후(UTC 로는 전날) — 기기 시간대와 무관하게 KST 날짜', () {
      final at = kst(2026, 11, 21, 0, 30); // = 2026-11-20 15:30Z
      expect(at.toUtc().day, 20);
      expect(RelativeTimeText.ago(at, now), '11/21');
      expect(RelativeTimeText.ago(at.toLocal(), now.toLocal()), '11/21');
    });

    test('연도 경계 — KST 1/1 00:30(UTC 12/31) · now 가 KST 같은 해면 M/D', () {
      final at = kst(2027, 1, 1, 0, 30); // = 2026-12-31 15:30Z
      final n = kst(2027, 1, 20, 12);
      expect(RelativeTimeText.ago(at, n), '1/1');
    });

    test('연도 경계 — now 가 KST 새해 00:10(UTC 로는 아직 전년) 이면 전년 날짜는 YYYY/M/D', () {
      final n = kst(2027, 1, 1, 0, 10); // = 2026-12-31 15:10Z
      expect(RelativeTimeText.ago(kst(2026, 12, 20, 9), n), '2026/12/20');
    });

    test('withTime — 168시간 이상에서 KST HH:mm 을 붙인다(지원/초대 dateTime 역할)', () {
      expect(RelativeTimeText.ago(kst(2026, 11, 21, 0, 5), now, withTime: true), '11/21 00:05');
      expect(RelativeTimeText.ago(kst(2025, 9, 15, 9, 0), now, withTime: true), '2025/9/15 09:00');
      // 168시간 미만은 withTime 이어도 상대 표기
      expect(RelativeTimeText.ago(now.subtract(const Duration(hours: 3)), now, withTime: true), '3시간 전');
    });

    test('labeled — 이벤트 이름을 앞에 붙인다', () {
      expect(RelativeTimeText.labeled('지원', now.subtract(const Duration(minutes: 52)), now), '지원 52분 전');
      expect(RelativeTimeText.labeled('초대', kst(2026, 11, 21, 0, 5), now, withTime: true), '초대 11/21 00:05');
    });
  });
}
