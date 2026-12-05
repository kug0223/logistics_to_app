import 'package:flutter/foundation.dart';

/// [A6 TIME] 앱이 "지금"을 읽는 한 곳.
///
///   업무 판정(오늘 근무 · 마감 · 만료 · D+N) · 표시 · 기록 시각은 모두 [now] 를 읽는다.
///   시험은 [fixForTest] 로 시각을 고정하고 [resetForTest] 로 되돌린다 — 화면마다 따로 둔
///   `clock` 매개변수 · StaffingClock · PayrollDueScope.debugNow 같은 시계는 ③ 에서 이 위로 모은다.
///
///   시계 대상이 **아닌** 것(직접 `Stopwatch` · `DateTime.now()` 를 써도 되는 곳):
///     · 경과 측정 — 같은 프로세스 안 두 시점의 차(TTL·디바운스·성능 계측). 업무 판정·표시·저장에 쓰지 않는다.
///       새 코드는 `Stopwatch` 를 쓴다(기기 시계를 바꿔도 흔들리지 않음).
///     · 로그 시각 · 고유값(파일명·요청 id 의 `microsecondsSinceEpoch` — 고정 시계면 충돌한다).
///   구조 시험 test/arch/clock_guard_test.dart 가 그 밖의 `DateTime.now()` 를 막는다.
///
///   돌려주는 값은 절대 시각이다. 날짜·자정·월은 기기 시간대가 아니라 [Kst](kst.dart)로 잰다.
abstract final class AppClock {
  static DateTime? _fixed;
  static DateTime Function()? _source;

  /// 지금(절대 시각). 시험에서 고정했으면 그 값.
  static DateTime now() {
    final fixed = _fixed;
    if (fixed != null) return fixed;
    final source = _source;
    return source == null ? DateTime.now() : source();
  }

  /// 지금을 UTC 표현으로(같은 시각 — 서버로 보낼 ms 계산 등).
  static DateTime nowUtc() => now().toUtc();

  /// 지금의 epoch ms.
  static int nowMs() => now().millisecondsSinceEpoch;

  /// 시험이 시계를 바꿔 두었는가.
  static bool get isOverridden => _fixed != null || _source != null;

  /// 시험: 시각을 [instant] 로 고정한다.
  @visibleForTesting
  static void fixForTest(DateTime instant) {
    _source = null;
    _fixed = instant;
  }

  /// 시험: 고정한 시각을 [by] 만큼 앞으로(고정 상태에서만).
  @visibleForTesting
  static void advanceForTest(Duration by) {
    final fixed = _fixed;
    if (fixed == null) throw StateError('AppClock.advanceForTest: fixForTest 로 먼저 고정하세요');
    _fixed = fixed.add(by);
  }

  /// 시험: 시각 공급 함수를 직접 준다(움직이는 가짜 시계 등).
  @visibleForTesting
  static void sourceForTest(DateTime Function() source) {
    _fixed = null;
    _source = source;
  }

  /// 시험: 실제 시계로 되돌린다(tearDown 에서).
  @visibleForTesting
  static void resetForTest() {
    _fixed = null;
    _source = null;
  }
}
