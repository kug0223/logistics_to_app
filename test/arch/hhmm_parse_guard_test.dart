// [U2 · 2026-12-07] 'HH:MM' 시각 문자열을 화면·서비스마다 `split(':')` + int.parse 로 나누는 사본을 막는다.
//
//   규칙: lib 의 `split(':')`(따옴표 종류 무관)는 0. 시각은 lib/time/kst.dart 의 공용 함수로 읽는다
//     (`Kst.parseMinutes` 엄격 · `Kst.parseMinutesLoose`/`hmFields`/`hmText`/`parseMinutesLooseOrThrow` 느슨 ·
//      `Kst.spanMinutes` 밤샘 길이 · `Kst.trimToHm` 초 자르기).
//   허용(줄 내용 일치로 고정 · 개수까지 정확히):
//     · lib/time/kst.dart 전체(공용 함수의 집).
//     · application_model.dart `_overlapMinutes` — 서버 `_timeToMinutes`(parseInt 앞자리 규칙) parity · 골든 시험 고정.
//     · 오류 메시지 분해 5곳(시각 아님) — create_to_screen 1 · edit_to_screen 2 · to_firestore 2.
//   주석만 있는 줄은 세지 않는다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _home = 'lib/time/kst.dart';

/// 경로 → 허용 줄(앞뒤 공백 제거) → 개수.
const Map<String, Map<String, int>> _allowed = {
  'lib/models/core/application_model.dart': {"final p = t.split(':');": 1},
  'lib/screens/business_admin/to_management/create_to_screen.dart': {"final parts = msg.split(':');": 1},
  'lib/screens/business_admin/to_management/edit_to_screen.dart': {
    "final limitStr = raw.split(':').last.trim();": 1,
    "final parts = e.toString().split(':');": 1,
  },
  'lib/services/firestore/to_firestore.dart': {"final parts = (e.message ?? '').split(':');": 2},
};

final _splitColon = RegExp(r'''\.split\(\s*(['"]):\1\s*\)''');

/// 한 파일의 위반 줄 — `경로:줄번호: 내용`.
List<String> scanHhmmSplit(String path, String src) {
  if (path == _home) return const [];
  final allow = Map<String, int>.of(_allowed[path] ?? const {});
  final bad = <String>[];
  final lines = src.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trim();
    if (t.startsWith('//')) continue;
    if (!_splitColon.hasMatch(t)) continue;
    final left = allow[t] ?? 0;
    if (left > 0) {
      allow[t] = left - 1;
      continue;
    }
    bad.add('$path:${i + 1}: $t');
  }
  return bad;
}

List<String> scanLib() {
  final bad = <String>[];
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    final p = f.path.replaceAll('\\', '/');
    if (!p.endsWith('.dart')) continue;
    bad.addAll(scanHhmmSplit(p, f.readAsStringSync()));
  }
  return bad..sort();
}

void main() {
  group('[U2-ARCH] HH:MM 파싱 사본 금지', () {
    test('HHMM-0a 검출기 양성 — 옛 꼴(작은·큰 따옴표 · 초 자르기)', () {
      const src = '''
int a(String t) {
  final p = t.split(':');
  final q = t.split(":");
  final r = t.split(':').take(2).join(':');
  return 0;
}
''';
      expect(scanHhmmSplit('lib/screens/x.dart', src).length, 3);
    });

    test('HHMM-0b 검출기 음성 — 주석 · 다른 구분자 · 공용 집', () {
      const src = '''
// final p = t.split(':');
final a = s.split('-');
final b = s.split(', ');
''';
      expect(scanHhmmSplit('lib/screens/x.dart', src), isEmpty);
      expect(scanHhmmSplit(_home, "final p = s.split(':');"), isEmpty);
    });

    test('HHMM-0c 허용은 줄 내용·개수까지 — 같은 파일의 다른 줄·초과 개수는 위반', () {
      const path = 'lib/services/firestore/to_firestore.dart';
      const ok = "final parts = (e.message ?? '').split(':');";
      expect(scanHhmmSplit(path, '$ok\n$ok\n'), isEmpty);
      expect(scanHhmmSplit(path, '$ok\n$ok\n$ok\n').length, 1);
      expect(scanHhmmSplit(path, "final parts = publishTime.split(':');").length, 1);
    });

    test('HHMM-1 lib 의 split(\':\') = 허용 목록뿐', () {
      final bad = scanLib();
      expect(bad, isEmpty, reason: '시각은 Kst 공용 함수로 읽는다(lib/time/kst.dart):\n${bad.join('\n')}');
    });

    test('HHMM-2 허용 줄이 실제로 남아 있다(목록이 낡지 않게)', () {
      for (final e in _allowed.entries) {
        final src = File(e.key).readAsStringSync();
        for (final l in e.value.entries) {
          final n = src.split('\n').where((x) => x.trim() == l.key).length;
          expect(n, l.value, reason: '${e.key}: ${l.key}');
        }
      }
    });
  });
}
