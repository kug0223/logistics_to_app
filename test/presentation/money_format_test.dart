// [A7 표시 공통 · 2026-12-03] 금액·번호 표기 단위 시험.
//
//   M1 금액 경계 — 0 · ±1 · 999/1000 · 999,999/1,000,000 · 억 · int32 끝 · int64 끝.
//   M2 옛 FormatHelper 와 같은 결과(격자) — 차이는 int64 최솟값 하나(옛 것은 abs() 넘침으로 '--9,…').
//   M3 값 없음 · 0 · 단위 · 급여 종류.
//   M4 전화 · 사업자번호 — FormatHelper 와 같음 + 다른 화면 사본(pdf·PASS 결과)과의 차이 고정.
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/utils/format_helper.dart';

void main() {
  group('[A7] M1 금액 경계', () {
    test('M1a 쉼표·부호', () {
      const cases = <int, String>{
        0: '0',
        1: '1',
        -1: '-1',
        999: '999',
        1000: '1,000',
        -1000: '-1,000',
        9999: '9,999',
        10000: '10,000',
        999999: '999,999',
        1000000: '1,000,000',
        -1500000: '-1,500,000',
        123456789: '123,456,789',
        1322099341: '1,322,099,341',
        2147483647: '2,147,483,647',
        -2147483648: '-2,147,483,648',
        9223372036854775807: '9,223,372,036,854,775,807',
        -9223372036854775807 - 1: '-9,223,372,036,854,775,808',
      };
      cases.forEach((n, want) {
        expect(Money.number(n), want, reason: '$n');
        expect(Money.won(n), '$want원', reason: '$n');
      });
    });
  });

  group('[A7] M2 옛 FormatHelper 와 같은 결과', () {
    test('M2a 격자 2,000+ 값 — int64 최솟값만 다르다(의도)', () {
      final grid = <int>{
        for (var e = 0; e <= 18; e++) ...[
          for (final m in [1, 9, 10, 99, 999]) ...[m * _pow10(e), -m * _pow10(e)],
        ],
        for (var i = -1100; i <= 1100; i++) i,
        for (var i = 999990; i <= 1000010; i++) i,
        2147483647, -2147483648, 9223372036854775807,
      };
      for (final n in grid) {
        expect(Money.won(n), FormatHelper.formatWage(n), reason: '$n');
        expect(Money.number(n), FormatHelper.formatNumber(n), reason: '$n');
      }
      const min = -9223372036854775807 - 1;
      // ③ R0: FormatHelper 가 Money 로 위임돼 옛 넘침('--9,…')이 사라졌다(옛 결과 고정은 r0_owner_delegation_test F1b).
      expect(FormatHelper.formatNumber(min), Money.number(min));
      expect(Money.number(min), '-9,223,372,036,854,775,808');
    });

    test('M2b 급여 종류 · 범위', () {
      for (final t in ['hourly', 'daily', 'monthly', 'per_case', 'HOURLY', 'Daily', '', 'weekly', '시급']) {
        expect(Money.wageTypeLabel(t), FormatHelper.getWageTypeLabel(t), reason: t);
        for (final n in [0, 9860, 110000, 2500000, -5000]) {
          expect(Money.withType(n, t), FormatHelper.formatWageWithType(n, t), reason: '$n $t');
        }
        for (final r in [(0, 0), (9860, 9860), (9860, 12000), (100000, 1000000)]) {
          expect(Money.range(r.$1, r.$2, t), FormatHelper.formatWageRange(r.$1, r.$2, t), reason: '$r $t');
        }
      }
    });
  });

  group('[A7] M3 값 없음 · 0 · 단위', () {
    test('M3a wonOrDash', () {
      expect(Money.wonOrDash(null), '-');
      expect(Money.wonOrDash(0), '0원');
      expect(Money.wonOrDash(0, zeroAsDash: true), '-');
      expect(Money.wonOrDash(null, zeroAsDash: true), '-');
      expect(Money.wonOrDash(59045), '59,045원');
      expect(Money.wonOrDash(-1, zeroAsDash: true), '-1원');
    });

    test('M3b per', () {
      expect(Money.per(12000, '시간'), '12,000원/시간');
      expect(Money.per(110000, '일'), '110,000원/일');
    });
  });

  group('[A7] M4 전화·사업자번호', () {
    test('M4a 전화 — FormatHelper 와 같다', () {
      for (final p in [
        '01012345678', '010-1234-5678', '010 1234 5678', '0212345678', '021234567', '0311234567',
        '0101234567', '+82 10-1234-5678', '1588-1234', '', 'abc', '010123456789',
      ]) {
        expect(DisplayFormat.phone(p), FormatHelper.formatPhone(p), reason: p);
      }
      expect(DisplayFormat.phone('0212345678'), '02-1234-5678');
      expect(DisplayFormat.phone('021234567'), '02-123-4567');
    });

    test('M4b 전화 빈 값 = "-"(출퇴근 명단 PDF 사본과 같은 규칙)', () {
      expect(DisplayFormat.phoneOrDash(null), '-');
      expect(DisplayFormat.phoneOrDash('  '), '-');
      expect(DisplayFormat.phoneOrDash('01012345678'), '010-1234-5678');
    });

    test('M4c 사업자번호 — FormatHelper 와 같다', () {
      for (final b in ['1234567890', '123-45-67890', '12345678901', '12345', '123456789', '123', '12', '']) {
        expect(DisplayFormat.businessNumber(b), FormatHelper.formatBusinessNumber(b), reason: b);
      }
      expect(DisplayFormat.businessNumber('1234567890'), '123-45-67890');
    });
  });
}

int _pow10(int e) {
  var r = 1;
  for (var i = 0; i < e; i++) {
    r *= 10;
  }
  return r;
}
