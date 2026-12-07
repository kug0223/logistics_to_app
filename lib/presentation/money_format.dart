// [A7 표시 공통 · 2026-12-03] 금액·번호 표기 한 곳.
//
//   금액: 천 단위 쉼표 + '원'. 음수는 앞에 '-'. 0 은 '0원'(급여 명세의 0원은 '-' 가 아니다 · payslip Q-01).
//         값이 없으면(null) '-'. '없음'을 '-' 로 보여 주던 화면은 [Money.wonOrDash] 의 zeroAsDash 로 그대로 둘 수 있다.
//   번호: 전화 010-1234-5678 · 02-1234-5678 · 사업자 123-45-67890.
//   기존 FormatHelper.formatWage/formatNumber/formatWageWithType/formatWageRange/getWageTypeLabel/formatPhone/
//   formatBusinessNumber 와 **같은 결과**(test/presentation/money_format_test.dart 가 격자로 고정) — ③ 에서
//   FormatHelper 는 이것을 부르게 바꾸거나 호출부를 옮긴다.
//   날짜·시각 표기는 A6 `Kst.format` · 요일은 `Kst.weekdayKo` — 여기 두지 않는다.
abstract final class Money {
  static final _comma = RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))');

  /// 10000 → '10,000' · -1500 → '-1,500'.
  ///   부호는 문자열에서 뗀다 — `abs()` 는 가장 작은 int 에서 넘쳐 '--9,…' 가 된다(옛 FormatHelper 의 유일한 차이).
  static String number(int n) {
    final s = n.toString();
    final neg = s.startsWith('-');
    final digits = (neg ? s.substring(1) : s).replaceAllMapped(_comma, (m) => '${m[1]},');
    return '${neg ? '-' : ''}$digits';
  }

  /// 10000 → '10,000원'.
  static String won(int n) => '${number(n)}원';

  /// null → '-' · 0 → '0원'(zeroAsDash 면 '-').
  static String wonOrDash(int? n, {bool zeroAsDash = false}) {
    if (n == null || (zeroAsDash && n == 0)) return '-';
    return won(n);
  }

  /// 12000, '시간' → '12,000원/시간'.
  static String per(int n, String unit) => '${won(n)}/$unit';

  /// [INV1 G11] 임금 형태 원 값 → 라벨의 한 곳. 정확히 일치하는 값만(대소문자 구분) —
  ///   'hourly' → '시급' · 'daily' → '일급' · 'monthly' → '월급' · 그 밖 null(폴백은 호출부가 정한다).
  ///   구조 시험 test/arch/inv1_concept_guard_test.dart 가 이 밖의 리터럴 라벨 사본을 막는다.
  static String? wageTypeLabelOrNull(String? wageType) => switch (wageType) {
        'hourly' => '시급',
        'daily' => '일급',
        'monthly' => '월급',
        _ => null,
      };

  /// 'hourly' → '시급' · 'daily' → '일급' · 'monthly' → '월급' · 'per_case' → '건당' · 그 밖 '급여'(대소문자 무시).
  static String wageTypeLabel(String wageType) {
    final t = wageType.toLowerCase();
    return wageTypeLabelOrNull(t) ?? (t == 'per_case' ? '건당' : '급여');
  }

  /// 11000, 'hourly' → '시급 11,000원'.
  static String withType(int n, String wageType) => '${wageTypeLabel(wageType)} ${won(n)}';

  /// 같으면 '시급 11,000원' · 다르면 '시급 11,000~13,000원'.
  static String range(int min, int max, String wageType) {
    final t = wageTypeLabel(wageType);
    if (min == max) return '$t ${won(min)}';
    return '$t ${number(min)}~${won(max)}';
  }
}

abstract final class DisplayFormat {
  static final _nonDigit = RegExp(r'[^0-9]');

  /// 숫자만 남겨 11자리 3-4-4 · 10자리 02-4-4 또는 3-3-4 · 9자리 02-3-4. 그 밖은 받은 그대로.
  static String phone(String phone) {
    final d = phone.replaceAll(_nonDigit, '');
    if (d.length == 11) return '${d.substring(0, 3)}-${d.substring(3, 7)}-${d.substring(7)}';
    if (d.length == 10) {
      if (d.startsWith('02')) return '${d.substring(0, 2)}-${d.substring(2, 6)}-${d.substring(6)}';
      return '${d.substring(0, 3)}-${d.substring(3, 6)}-${d.substring(6)}';
    }
    if (d.length == 9) return '${d.substring(0, 2)}-${d.substring(2, 5)}-${d.substring(5)}';
    return phone;
  }

  /// 빈 값 → '-'.
  static String phoneOrDash(String? p) => (p == null || p.trim().isEmpty) ? '-' : phone(p);

  /// '1234567890' → '123-45-67890' · 5–9자리는 입력 중 모양 · 그 밖은 '-' 뺀 그대로.
  ///   [J33 · 판정 2026-12-04] 10자리 **넘는** 값은 자르지 않는다 — 앞 10자리만 보이면 정상 번호처럼 읽힌다.
  static String businessNumber(String number) {
    final c = number.replaceAll('-', '');
    if (c.length > 10) return c;
    if (c.length == 10) return '${c.substring(0, 3)}-${c.substring(3, 5)}-${c.substring(5, 10)}';
    if (c.length >= 5) return '${c.substring(0, 3)}-${c.substring(3, 5)}-${c.substring(5)}';
    if (c.length >= 3) return '${c.substring(0, 3)}-${c.substring(3)}';
    return c;
  }
}
