// [B3 · 12-07] 공용 시간 경계 재그리기 BoundaryTicker — 가짜 시계(AppClock.fixForTest) + 가짜 타이머(testWidgets).
//
//   BT-1 경계 +1초에 onBoundary · 경계 전에는 0
//   BT-2 KST 자정 +1초에 onDayChanged(옛 날) — 경계가 없어도 자정은 언제나 후보
//   BT-3 깨어난 뒤 다음 경계로 스스로 다시 건다 · 처리기가 다시 걸면 그대로
//   BT-4 dispose 가 취소한다(깨어남 0 · 남은 타이머 0)
//   BT-5 requestBoundaryAt — 더 이른 시각만 다시 건다 · 지난 시각 무시
//   BT-6 boundaryTickerNextWake 순수 함수(자정 상한 · 지난 후보 무시)
//   시각은 모두 절대 시각(UTC 표현) — 기기 시간대와 무관하다.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/time/boundary_ticker.dart';
import 'package:ALfit/time/time.dart';

/// KST 벽시계 → 절대 시각.
DateTime _kst(int y, int m, int d, int h, [int mi = 0, int s = 0]) =>
    DateTime.utc(y, m, d, h, mi, s).subtract(const Duration(hours: 9));

class _Host extends StatefulWidget {
  const _Host({required this.log, this.boundaries = const [], this.rearmInHandler = false});
  final List<String> log;
  final List<DateTime> boundaries;
  final bool rearmInHandler;
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> with BoundaryTicker<_Host> {
  int builds = 0;

  @override
  void initState() {
    super.initState();
    armBoundaryTicker();
  }

  @override
  DateTime? nextBoundaryAfter(DateTime now) {
    DateTime? best;
    for (final b in widget.boundaries) {
      if (b.isAfter(now) && (best == null || b.isBefore(best))) best = b;
    }
    return best;
  }

  @override
  void onBoundary() {
    widget.log.add('boundary@${AppClock.now().toUtc().toIso8601String()}');
    setState(() {});
    if (widget.rearmInHandler) armBoundaryTicker();
  }

  @override
  void onDayChanged(DateTime previousDay) {
    widget.log.add('day ${Kst.dayKey(previousDay)}→${Kst.todayKey()}');
    setState(() {});
  }

  void request(DateTime at) => requestBoundaryAt(at);
  DateTime? get wake => boundaryTickerWake;

  @override
  Widget build(BuildContext context) {
    builds++;
    return const SizedBox();
  }
}

/// 시계와 가짜 타이머를 같이 [by] 만큼 민다.
Future<void> _advance(WidgetTester t, Duration by) async {
  AppClock.advanceForTest(by);
  await t.pump(by);
}

void main() {
  tearDown(AppClock.resetForTest);

  testWidgets('BT-1 경계 +1초에 깨어나 다시 그린다 — 경계 전·경계 정각에는 0', (t) async {
    AppClock.fixForTest(_kst(2026, 12, 7, 10, 59));
    final log = <String>[];
    await t.pumpWidget(_Host(log: log, boundaries: [_kst(2026, 12, 7, 11, 0)]));
    final st = t.state<_HostState>(find.byType(_Host));
    expect(st.wake, _kst(2026, 12, 7, 11, 0));
    final b0 = st.builds;
    await _advance(t, const Duration(seconds: 60)); // 11:00:00 정각
    expect(log, isEmpty, reason: '경계 정각은 아직(+1초 여유)');
    await _advance(t, const Duration(seconds: 1)); // 11:00:01
    expect(log, ['boundary@${_kst(2026, 12, 7, 11, 0, 1).toIso8601String()}']);
    expect(st.builds, b0 + 1);
  });

  testWidgets('BT-2 경계가 없어도 KST 자정 +1초에 onDayChanged(옛 날)', (t) async {
    AppClock.fixForTest(_kst(2026, 12, 7, 23, 59, 30));
    final log = <String>[];
    await t.pumpWidget(_Host(log: log));
    final st = t.state<_HostState>(find.byType(_Host));
    expect(st.wake, _kst(2026, 12, 8, 0, 0), reason: '다음 KST 자정');
    await _advance(t, const Duration(seconds: 30)); // 00:00:00
    expect(log, isEmpty);
    await _advance(t, const Duration(seconds: 1)); // 00:00:01
    expect(log, ['day 2026-12-07→2026-12-08']);
  });

  testWidgets('BT-3 깨어난 뒤 다음 경계로 다시 건다 — 마지막 경계 뒤에는 자정', (t) async {
    AppClock.fixForTest(_kst(2026, 12, 7, 8, 0));
    final log = <String>[];
    await t.pumpWidget(_Host(log: log, boundaries: [_kst(2026, 12, 7, 9, 0), _kst(2026, 12, 7, 18, 0)]));
    final st = t.state<_HostState>(find.byType(_Host));
    expect(st.wake, _kst(2026, 12, 7, 9, 0));
    await _advance(t, const Duration(hours: 1, seconds: 1));
    expect(log.length, 1);
    expect(st.wake, _kst(2026, 12, 7, 18, 0), reason: '스스로 다음 경계로 재무장');
    await _advance(t, const Duration(hours: 9));
    expect(log.length, 2);
    expect(st.wake, _kst(2026, 12, 8, 0, 0), reason: '남은 경계가 없으면 자정');
    await _advance(t, const Duration(hours: 6));
    expect(log.last, 'day 2026-12-07→2026-12-08');
    expect(st.wake, _kst(2026, 12, 9, 0, 0), reason: '자정 뒤에도 다음 자정으로 계속');
  });

  testWidgets('BT-3b 처리기가 직접 다시 걸면 한 번만 걸린다(중복 타이머 0)', (t) async {
    AppClock.fixForTest(_kst(2026, 12, 7, 8, 0));
    final log = <String>[];
    await t.pumpWidget(_Host(log: log, boundaries: [_kst(2026, 12, 7, 9, 0)], rearmInHandler: true));
    await _advance(t, const Duration(hours: 1, seconds: 1));
    expect(log.length, 1);
    await _advance(t, const Duration(hours: 1));
    expect(log.length, 1, reason: '다음은 자정 — 그 사이 깨어남 0');
  });

  testWidgets('BT-4 dispose 가 취소한다 — 깨어남 0 · 남은 타이머 0', (t) async {
    AppClock.fixForTest(_kst(2026, 12, 7, 10, 59));
    final log = <String>[];
    await t.pumpWidget(_Host(log: log, boundaries: [_kst(2026, 12, 7, 11, 0)]));
    await t.pumpWidget(const SizedBox());
    await _advance(t, const Duration(days: 2));
    expect(log, isEmpty);
    // testWidgets 는 끝에 남은 타이머가 있으면 실패한다 — 이 시험이 통과하면 취소된 것이다.
  });

  testWidgets('BT-5 requestBoundaryAt — 더 이른 시각만 다시 건다 · 지난 시각 무시', (t) async {
    AppClock.fixForTest(_kst(2026, 12, 7, 10, 0));
    final log = <String>[];
    await t.pumpWidget(_Host(log: log));
    final st = t.state<_HostState>(find.byType(_Host));
    expect(st.wake, _kst(2026, 12, 8, 0, 0));
    st.request(_kst(2026, 12, 7, 15, 0));
    expect(st.wake, _kst(2026, 12, 7, 15, 0));
    st.request(_kst(2026, 12, 7, 17, 0));
    expect(st.wake, _kst(2026, 12, 7, 15, 0), reason: '늦은 요청은 지금 걸린 것을 바꾸지 않는다');
    st.request(_kst(2026, 12, 7, 12, 0));
    expect(st.wake, _kst(2026, 12, 7, 12, 0), reason: '더 이른 요청은 다시 건다(옛 손 타이머는 무시했다)');
    st.request(_kst(2026, 12, 7, 9, 0));
    expect(st.wake, _kst(2026, 12, 7, 12, 0), reason: '지난 시각 무시');
    await _advance(t, const Duration(hours: 2, seconds: 1));
    expect(log.length, 1);
    expect(st.wake, _kst(2026, 12, 7, 15, 0), reason: '남은 요청으로 재무장');
    await _advance(t, const Duration(hours: 3));
    expect(log.length, 2);
    expect(st.wake, _kst(2026, 12, 7, 17, 0), reason: '15:00 뒤에도 17:00 요청은 남아 있다');
    await _advance(t, const Duration(hours: 2));
    expect(log.length, 3);
    expect(st.wake, _kst(2026, 12, 8, 0, 0), reason: '요청이 다 지나면 자정');
  });

  test('BT-6 boundaryTickerNextWake — 자정 상한 · 지난/같은 후보 무시', () {
    final now = _kst(2026, 12, 7, 10, 0);
    final mid = _kst(2026, 12, 8, 0, 0);
    expect(boundaryTickerNextWake(now, const []), mid);
    expect(boundaryTickerNextWake(now, [null]), mid);
    expect(boundaryTickerNextWake(now, [now]), mid, reason: '지금과 같은 시각은 지난 것');
    expect(boundaryTickerNextWake(now, [_kst(2026, 12, 7, 9, 0)]), mid);
    expect(boundaryTickerNextWake(now, [_kst(2026, 12, 8, 2, 0)]), mid, reason: '자정보다 늦은 경계는 자정 뒤 다시 계산');
    expect(boundaryTickerNextWake(now, [_kst(2026, 12, 7, 18, 0), _kst(2026, 12, 7, 11, 0)]), _kst(2026, 12, 7, 11, 0));
    // KST 자정 = UTC 15:00 — 기기 local 자정이 아니다.
    expect(boundaryTickerNextWake(DateTime.utc(2026, 12, 7, 14, 59), const []), DateTime.utc(2026, 12, 7, 15, 0));
  });
}
