import 'kst.dart';

/// [INV1 G10 · 2026-12-07] 슬롯 지원 마감 시각(HOURS_BEFORE) — 앱의 한 곳.
///
///   마감 = 그 KST 근무일 00:00 + 시작 시각(분) − N 시간. 서버 `functions/src/posting/flex_slots.ts`
///   `calcDeadlineMs`(`Date.UTC(y, mo-1, d, h-9, m) − N·3600000`)와 같은 식이다.
///   시작 시각은 그 근무일의 벽시계 값이다 — 밤샘 회차라도 종료 시각과 무관하고, 시작이 자정 근처여도
///   N 시간을 빼서 전날로 넘어가면 그대로 전날 시각이다.
///   'HH:MM' 읽기(엄격·느슨)와 못 읽었을 때의 처리는 호출부가 정한다 — 이 함수는 분을 받는다
///   (범위 검사 없음: 옛 사본이 `Duration(hours: h, minutes: m)` 로 더하던 값과 같게).
///   구조 시험 test/arch/inv1_concept_guard_test.dart 가 이 파일 밖의 `.subtract(Duration(hours: …))` 마감 사본을 막는다.
abstract final class SlotDeadline {
  /// 근무일(시각 또는 근무일 키) · 시작 분(00:00 부터) · N 시간 → 마감 시각(UTC 표현).
  static DateTime hoursBeforeStart(DateTime instantOrDay, int startMinutes, int hoursBefore) =>
      Kst.atMinutes(instantOrDay, startMinutes).subtract(Duration(hours: hoursBefore));
}
