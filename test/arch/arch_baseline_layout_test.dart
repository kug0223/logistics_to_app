// [R0-T2 · 2026-12-03] 구조 시험 기준선 장치(test/arch/support/arch_baseline.dart) 자체 시험.
//
//   LAYOUT-1 트랙별 기준선 파일이 장치마다 T1·T2 둘 다 있고 옛 단일 파일(<장치>.txt)은 없다.
//   LAYOUT-2 judgment_pending.<트랙>.txt 행 형식(J 번호 · 아는 규칙 · 있는 파일 · 개수 ≥ 1).
//   LAYOUT-3 strict_scope.<트랙>.txt 접두가 lib/ 아래이고 두 트랙에 겹치지 않는다.
//   UNIT-*   표식 위치 판정 · 지점/개수 판정 · 정확 대조 · 엄격 범위 대조(합성 입력).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/arch_baseline.dart';

final _allRules = {for (final r in archGuardRules.values) ...r};

void main() {
  group('[R0-T2] 구조 시험 기준선 장치', () {
    test('LAYOUT-1 장치마다 T1·T2 기준선 · 옛 단일 기준선 없음', () {
      for (final n in archGuardRules.keys) {
        for (final t in archTracks) {
          expect(File('$archBaselineDir/$n.$t.txt').existsSync(), isTrue, reason: '$n.$t.txt');
        }
        expect(File('$archBaselineDir/$n.txt').existsSync(), isFalse,
            reason: '$n.txt 는 R0 에서 트랙별로 나뉘었다 — guard 는 읽지 않는다');
      }
      for (final t in archTracks) {
        expect(File('$archBaselineDir/judgment_pending.$t.txt').existsSync(), isTrue);
        expect(File('$archBaselineDir/strict_scope.$t.txt').existsSync(), isTrue);
      }
    });

    test('LAYOUT-2 judgment_pending 행 형식', () {
      final bad = <String>[];
      for (final t in archTracks) {
        for (final raw in File('$archBaselineDir/judgment_pending.$t.txt').readAsLinesSync()) {
          final l = raw.trim();
          if (l.isEmpty || l.startsWith('#')) continue;
          final p = l.split('|');
          if (p.length != 4 ||
              !RegExp(r'^J\d{2}$').hasMatch(p[0]) ||
              !_allRules.contains(p[1]) ||
              !File(p[2]).existsSync() ||
              (int.tryParse(p[3]) ?? 0) < 1) {
            bad.add('$t: $l');
          }
        }
      }
      expect(bad, isEmpty, reason: '형식 = J|규칙|파일|개수(J 두 자리 · 6 장치 규칙 · lib 파일 · 1 이상):\n${bad.join('\n')}');
    });

    test('LAYOUT-3 strict_scope 접두 형식 · 트랙 겹침 0', () {
      final seen = <String, String>{};
      final bad = <String>[];
      for (final t in archTracks) {
        for (final raw in File('$archBaselineDir/strict_scope.$t.txt').readAsLinesSync()) {
          final l = raw.trim();
          if (l.isEmpty || l.startsWith('#')) continue;
          if (!l.startsWith('lib/')) bad.add('$t: $l (lib/ 아래가 아님)');
          if (seen.containsKey(l)) bad.add('$t: $l (트랙 ${seen[l]} 에도 있음)');
          seen[l] = t;
        }
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    });

    test('UNIT-1 표식 위치 — 같은 줄 · 주석만 있는 윗줄만', () {
      final raw = '''
a(); // judgment-pending: J31 상태 문구 소유자
// judgment-pending: J14 오류→빈 값
b();
c(); // judgment-pending: J35
d();
// 보통 주석
e();
f(); // judgment-pending: 31 번호 꼴 틀림'''
          .split('\n');
      expect(pendingJudgmentAt(raw, 1), 'J31');
      expect(pendingJudgmentAt(raw, 3), 'J14', reason: '바로 윗줄이 표식만 있는 주석');
      expect(pendingJudgmentAt(raw, 4), 'J35');
      expect(pendingJudgmentAt(raw, 5), isNull, reason: '윗줄 끝 표식은 그 줄 몫 — 다음 줄로 번지지 않는다');
      expect(pendingJudgmentAt(raw, 7), isNull);
      expect(pendingJudgmentAt(raw, 8), isNull);
      expect(judgmentTargetLines(raw), {1, 3, 4});
      expect(pendingJudgmentAt(["final s = 'judgment-pending: J01';"], 1), isNull, reason: '주석 밖(문자열)은 표식 아님');
    });

    test('UNIT-2 지점 판정 · 개수 판정이 같은 결과', () {
      const src = '''
x(); y();
x(); // judgment-pending: J12
// judgment-pending: J20
y();
x();''';
      // 지점: x 는 1·2·5줄, y 는 1·4줄
      final sites = [
        const ArchSite('rx', 1), const ArchSite('rx', 2), const ArchSite('rx', 5),
        const ArchSite('ry', 1), const ArchSite('ry', 4),
      ];
      final a = scanWithSites(src, sites);
      expect(a.violations, {'rx': 2, 'ry': 1});
      expect(a.pending, {'J12|rx': 1, 'J20|ry': 1});
      // 줄 단위 개수 검출기(같은 줄 여러 번 = 1)
      Map<String, int> counts(String p, String s) {
        final ls = s.split('\n');
        final rx = ls.where((l) => l.split('//').first.contains('x()')).length;
        final ry = ls.where((l) => l.split('//').first.contains('y()')).length;
        return {if (rx > 0) 'rx': rx, if (ry > 0) 'ry': ry};
      }

      final b = scanWithCounts('lib/x.dart', src, counts);
      expect(b.violations, a.violations);
      expect(b.pending, a.pending);
      final none = scanWithCounts('lib/x.dart', 'x();\nx();', counts);
      expect(none.violations, {'rx': 2});
      expect(none.pending, isEmpty);
    });

    test('UNIT-3 정확 대조 — 늘어남 · 낡음', () {
      final r = compareExact({'a|f': 2, 'b|g': 1}, {'a|f': 3, 'c|h': 1});
      expect(r.added, ['a|f|3 (기준 2)', 'c|h|1 (기준 0)']);
      expect(r.stale, ['b|g|1 → 현재 0']);
      final same = compareExact({'a|f': 2}, {'a|f': 2});
      expect(same.added, isEmpty);
      expect(same.stale, isEmpty);
    });

    test('UNIT-4 엄격 범위 대조 · 정규식 지점 줄', () {
      final base = {'clock_now|lib/time/x.dart': 1, 'clock_now|lib/screens/y.dart': 2};
      expect(strictViolations(base, ['lib/time/']), ['clock_now|lib/time/x.dart (엄격 범위 lib/time/)']);
      expect(strictViolations(base, ['lib/api/']), isEmpty);
      final s = regexSites('r', RegExp('ab'), 'ab\nx\nzab ab');
      expect([for (final x in s) x.line], [1, 3, 3]);
      expect(countSites(s), {'r': 3});
    });
  });
}
