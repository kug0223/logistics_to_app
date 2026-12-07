import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app_clock.dart';
import 'kst.dart';

/// [B3 · 12-07] 시간 경계 재그리기 — 화면이 "지금"에 따라 다르게 보이는데 다시 그릴 계기가 없을 때 쓰는 한 장치.
///
///   다음 경계(화면이 아는 근무 시작·종료 등) 또는 **다음 KST 자정** 중 이른 시각 +1초에 한 번 깨어난다.
///   깨어나면 [BoundaryTicker.onBoundary](기본 = 다시 그림) — KST 날짜가 바뀌었으면 [BoundaryTicker.onDayChanged] —
///   를 부른 뒤 스스로 다시 건다. 매분 polling · 서버 다시 읽기 0(화면이 정하지 않는 한). dispose 때 취소하고,
///   깨어날 때 mounted 를 본다. 지금은 [BoundaryTicker.boundaryNow](기본 [AppClock.now] · 화면 시험 시계로 바꿀 수 있음).
///
///   예전에는 관리자 홈 · 인력 운영 · 출퇴근 화면이 같은 타이머를 각자 손으로 짰다(자정 처리 · 지연 · 재무장이 제각각).
///   test/arch/boundary_timer_guard_test.dart 가 화면의 손 경계 타이머를 막는다.

/// 경계 바로 뒤에 깨어난다 — 경계와 같은 순간에 읽으면 '아직 안 지남'으로 읽힐 수 있다.
const Duration kBoundaryTickerSlack = Duration(seconds: 1);

/// [now] 다음에 깨어날 경계 — [candidates] 중 [now] 뒤의 가장 이른 것, 다만 다음 KST 자정보다 늦지 않다.
DateTime boundaryTickerNextWake(DateTime now, Iterable<DateTime?> candidates) {
  var next = Kst.nextMidnight(now);
  for (final c in candidates) {
    if (c != null && c.isAfter(now) && c.isBefore(next)) next = c;
  }
  return next;
}

mixin BoundaryTicker<T extends StatefulWidget> on State<T> {
  Timer? _btTimer;
  DateTime? _btWake;
  DateTime? _btDay;
  final List<DateTime> _btRequested = [];

  /// 지금. 화면이 주입 시계를 쓰면 바꾼다.
  @protected
  DateTime boundaryNow() => AppClock.now();

  /// 화면이 아는 [now] 다음 경계. null = 자정만.
  @protected
  DateTime? nextBoundaryAfter(DateTime now) => null;

  /// 경계에서(날짜는 그대로). 기본 = 다시 그림.
  @protected
  void onBoundary() => setState(() {});

  /// KST 날짜가 [previousDay] 에서 바뀐 뒤 처음 깨어났을 때. 기본 = [onBoundary].
  @protected
  void onDayChanged(DateTime previousDay) => onBoundary();

  /// 지금 걸려 있는 깨어날 경계(+1초 전) — 시험·진단용.
  @visibleForTesting
  DateTime? get boundaryTickerWake => _btWake;

  /// 다시 건다(이미 걸린 것은 취소). 데이터가 바뀌어 경계가 달라졌을 때 화면이 부른다.
  @protected
  void armBoundaryTicker() {
    _btTimer?.cancel();
    _btTimer = null;
    _btWake = null;
    if (!mounted) return;
    final now = boundaryNow();
    _btDay ??= Kst.today(now: now);
    _btRequested.removeWhere((d) => !d.isAfter(now));
    final next = boundaryTickerNextWake(now, [nextBoundaryAfter(now), ..._btRequested]);
    _btWake = next;
    _btTimer = Timer(next.difference(now) + kBoundaryTickerSlack, _btFire);
  }

  /// 그릴 때 알게 된 경계(예: 출근 버튼이 열리는 시각) — 지금 걸린 것보다 이르면 다시 건다. 지난 시각은 무시.
  @protected
  void requestBoundaryAt(DateTime at) {
    if (!mounted || !at.isAfter(boundaryNow())) return;
    if (!_btRequested.any((d) => d.isAtSameMomentAs(at))) _btRequested.add(at);
    final wake = _btWake;
    if (_btTimer == null || wake == null || at.isBefore(wake)) armBoundaryTicker();
  }

  void _btFire() {
    _btTimer = null;
    _btWake = null;
    if (!mounted) return;
    final now = boundaryNow();
    final day = Kst.today(now: now);
    final prev = _btDay;
    _btDay = day;
    if (prev != null && prev != day) {
      onDayChanged(prev);
    } else {
      onBoundary();
    }
    // 처리기가 이미 다시 걸었으면(데이터 다시 읽기 등) 그대로 둔다.
    if (mounted && _btTimer == null) armBoundaryTicker();
  }

  @override
  void dispose() {
    _btTimer?.cancel();
    _btTimer = null;
    super.dispose();
  }
}
