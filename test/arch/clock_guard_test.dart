// [A6 TIME 재발 방지 · 2026-12-03] "지금"과 날짜를 화면마다 따로 계산하는 옛 꼴을 막는다.
//
//   규칙(판정은 tools/arch/clock_scan.dart — 전수 목록 a6/inv_clock.tsv 와 같은 스캐너 · 주석·문자열 제외 · 줄 단위):
//     clock_now  — `DateTime.now()` · `DateTime.now` 함수 값. 대신 `AppClock.now()` · `Kst.today()`.
//                  허용(세지 않음): 경과 측정(now − 그때 를 TTL·나이·창 상수와 비교 · `.inMilliseconds`) · 로그 줄 ·
//                  문자열 보간 안 고유값(`…SinceEpoch` 파일명·요청 id) · 줄 또는 바로 윗줄 주석 `clock-ok: <사유>`.
//                  '지금 − 그때' 가 업무 규칙(초대 만료 · D+3 · inDays)이면 경계 판정이라 센다.
//     to_local   — `.toLocal()`. 성분은 `Kst.wall` · 날짜는 `Kst.dayOf` · 표시는 `Kst.format`.
//     local_ctor — `DateTime(…)` 기기 local 생성자. 대신 `Kst.dayOfYmd` · `Kst.midnightOf` · `Kst.monthRangeOf` ·
//                  달력에서 고른 날은 `Kst.dayOfCivil`. (`DateTime.utc(…)` 키는 세지 않음)
//     kst_offset — 손으로 쓴 +9h(`Duration(hours: 9)` · `9 * 3600`). 대신 Kst.
//   판정의 집 lib/time/ 은 제외.
//
//   기준선 모드: 현재 위반을 test/arch/baselines/clock.T1.txt + clock.T2.txt(트랙별 · `규칙|파일|개수`)를 합친 값과 **정확히** 비교한다
//     (장치 test/arch/support/arch_baseline.dart · judgment-pending 표식 · 엄격 범위 포함 · R0-T2).
//     · 새 위반(새 파일 · 개수 증가) → 실패.  · 줄었는데 기준선에 남음 → 실패(기준선을 줄인다).
//   ③에서 도메인마다 AppClock/Kst 로 옮겨 0 이 되면 줄을 지운다. 빈 기준선 = 엄격 모드.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/arch_baseline.dart';

import '../../tools/arch/clock_scan.dart';

/// 한 파일의 위반 지점 — clockRuleCounts 와 같은 거름(허용 용도 제외 · 같은 규칙 같은 줄 1).
List<ArchSite> scanSites(String path, String src) {
  final seen = <String>{};
  return [
    for (final s in scanClockSites(path, src))
      if (!s.allowed && clockGuardRules.contains(s.kind) && seen.add('${s.kind}|${s.line}')) ArchSite(s.kind, s.line),
  ];
}

ArchFileScan scanFileSites(String path, String src) => scanWithSites(src, scanSites(path, src));


void main() {
  group('[A6-ARCH] 시계·KST 구조 시험(기준선 모드)', () {
    test('ARCH-0a 검출기 — 양성(옛 꼴)', () {
      const src = r'''
class S {
  void a(DateTime workDate) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final wd = workDate.toLocal();
    final f = clock ?? DateTime.now;
    final kst = now.toUtc().add(const Duration(hours: 9));
    const kstMs = 9 * 3600 * 1000;
    final left = 3 - DateTime.now().difference(requestedAt).inDays;
    final expired = DateTime.now().difference(invitation.createdAt) > const Duration(days: 7) && x;
  }
}
''';
      // 마지막 두 줄: '지금 − 그때' 가 일 단위(inDays · Duration(days:))면 업무 규칙(만료·D+N) — 경과로 보지 않는다.
      expect(clockRuleCounts('lib/screens/x.dart', src),
          {'clock_now': 4, 'local_ctor': 1, 'to_local': 1, 'kst_offset': 2});
    });

    test('ARCH-0b 검출기 — 음성(주석·문자열·utc 키·경과·로그·고유값·표식·Stopwatch)', () {
      const src = r'''
// DateTime.now() 와 DateTime(2026, 1, 1) 과 x.toLocal() — 주석은 세지 않는다
/// 문서 주석 Duration(hours: 9)
class S {
  void a() {
    final key = DateTime.utc(2026, 12, 3);
    final t = 'DateTime.now() · .toLocal() · DateTime(1)';
    final fresh = DateTime.now().difference(_cachedAt) < _cacheTtl;
    final ms = DateTime.now().difference(started).inMilliseconds;
    debugPrint('[perf] at ${DateTime.now()}');
    final path = 'users/$uid/id_${DateTime.now().millisecondsSinceEpoch}.jpg';
    // clock-ok: 경과 측정(성능 계측 시작)
    final t0 = DateTime.now();
    final sw = Stopwatch()..start();
    final c = AppClock.now();
    final d = Kst.today();
  }
}
''';
      expect(clockRuleCounts('lib/screens/x.dart', src), isEmpty);
    });

    test('ARCH-0c 경과 시작 시각 변수 · 판정의 집 제외', () {
      const src = r'''
class C {
  DateTime? _cachedAt;
  void put() { _cachedAt = DateTime.now(); }
  bool get fresh => _cachedAt != null && DateTime.now().difference(_cachedAt!) < _ttl;
  void other() { final shown = DateTime.now(); }
}
''';
      expect(clockRuleCounts('lib/services/x.dart', src), {'clock_now': 1}, reason: '_cachedAt 저장은 경과 시작 · other() 는 위반');
      expect(clockRuleCounts('lib/time/kst.dart', 'final x = DateTime.now().toLocal(); DateTime(1);'), isEmpty);
      expect(clockRuleCounts('lib/time/app_clock.dart', 'static DateTime now() => DateTime.now();'), isEmpty);
    });

    registerArchBaselineTests(
      name: 'clock',
      scanFile: scanFileSites,
      sites: scanSites,
      reference: clockRuleCounts,
      fixHint: 'AppClock.now() · Kst(lib/time/time.dart)를 쓰세요 (경과 측정·로그·고유값이면 `// clock-ok: <사유>`)',
    );

    // ── [SAME 12-07] clock_component — 기기 local 성분 읽기(판정 대기 목록 · 정확 개수) ──
    test('ARCH-6a clock_component 검출기 — 양성·음성', () {
      const pos = r'''
class S {
  int _y = AppClock.now().year;
  DateTime _built = AppClock.now();
  void a() {
    final now = AppClock.now();
    f(year: now.year, month: now.month);
    if (now.day < 5) {}
    final m = _built.month;
    final b = _built;
    if (b.year == 1) {}
  }
}
''';
      expect(clockComponentLines('lib/screens/x.dart', pos), [2, 6, 7, 8, 10]);
      const neg = r'''
// AppClock.now().year — 주석
class S {
  void a() {
    final t = 'AppClock.now().month';
    final today = Kst.today();
    f(year: today.year, month: today.month);
    final now = AppClock.now();
    final k = Kst.dayOf(now);
    if (k.year == 1) {}
    final ms = now.millisecondsSinceEpoch;
  }
  void b() {
    final now = Kst.today();
    if (now.year == 1) {}
  }
}
''';
      expect(clockComponentLines('lib/screens/x.dart', neg), isEmpty,
          reason: 'Kst 근무일 키 성분 · 다시 선언된 같은 이름 · 주석·문자열은 세지 않는다');
      expect(clockComponentLines('lib/time/kst.dart', pos), isEmpty, reason: '판정의 집 제외');
    });

    test('ARCH-6 clock_component 현재 지점 == baselines/clock_component.pending.txt(정확 · 새 지점 0 · 줄면 목록도 줄임)', () {
      final now = <String, int>{};
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final path = e.path.replaceAll(r'\', '/');
        clockComponentCounts(path, e.readAsStringSync()).forEach((r, n) => now['$r|$path'] = n);
      }
      final dups = <String>[];
      final listed = readCountFile('$archBaselineDir/clock_component.pending.txt', dups: dups);
      expect(dups, isEmpty, reason: dups.join('\n'));
      expect(listed, isNotEmpty, reason: '목록 파일이 없거나 비었다');
      final r = compareExact(listed, now);
      expect(r.added, isEmpty,
          reason: '새 기기 local 성분 읽기 — Kst.today() 성분 · Kst.isInMonth · Kst.monthKey 를 쓰세요:\n${r.added.join('\n')}');
      expect(r.stale, isEmpty, reason: '줄었거나 해결된 지점이 목록에 남아 있다 — 목록을 현재 값으로 줄이세요:\n${r.stale.join('\n')}');
    });

    test('ARCH-2 판정의 집이 있고 앱 시작점에서 닿는다', () {
      expect(File('lib/time/app_clock.dart').existsSync(), isTrue);
      expect(File('lib/time/kst.dart').existsSync(), isTrue);
      expect(File('lib/time/time.dart').readAsStringSync(), allOf(contains("export 'app_clock.dart';"), contains("export 'kst.dart';")));
      expect(File('lib/main.dart').readAsStringSync(), contains("export 'time/time.dart';"));
    });
  });
}
