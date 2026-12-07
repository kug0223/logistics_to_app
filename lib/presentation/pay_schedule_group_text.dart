// [COPY-3 · DEVICE5_COPY_decision_1 §4] 지급 주기 묶음 이름 — 한 곳에서만.
// payScheduleType(지급 시점)과 임금 형태(시급/일급)는 다른 개념이다.
// 일 지급 묶음 = same_day + next_day 이므로 '당일'로 쓰지 않는다.
abstract final class PayScheduleGroupText {
  /// [INV1 G11] 지급 주기 원 값(payScheduleType) 하나의 라벨 — 한 곳.
  ///   'same_day' → '당일' · 'next_day' → '익일' · 'weekly' → '주급' · 'monthly' → '월급' · 그 밖 null(폴백은 호출부).
  ///   묶음 이름([of])과 다르다 — 이것은 원 값 하나의 이름이다.
  static String? scheduleTypeLabelOrNull(String? type) => switch (type) {
        'same_day' => '당일',
        'next_day' => '익일',
        'weekly' => '주급',
        'monthly' => '월급',
        _ => null,
      };

  static const monthly = '월 지급';
  static const weekly = '주 지급';
  static const daily = '일 지급';

  /// 필터 키('monthly'|'weekly'|'daily') 또는 원 값('same_day'|'next_day') → 묶음 이름.
  static String? of(String? key) => switch (key) {
        'monthly' => monthly,
        'weekly' => weekly,
        'daily' || 'same_day' || 'next_day' => daily,
        _ => null,
      };
}
