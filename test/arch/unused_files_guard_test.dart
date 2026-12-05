// [A0 재발 방지 · 2026-12-03] lib 안에 앱 시작점에서 닿지 않는 파일이 생기면 실패한다.
//
//   시작점: lib/main.dart · lib/main_cutover_debug.dart
//   간선:   import / export / part 지시문(package:ALfit/… · 상대 경로 · 조건부 import 의 모든 후보)
//   예외:   test/arch/unused_files_allowlist.txt 한 줄에 lib 기준 경로 하나(# 주석 허용).
//           허용 목록에 있는데 이미 닿거나 사라진 파일도 실패 — 목록이 낡지 않게 한다.
//
//   시험에서만 쓰는 lib 파일도 '닿지 않음'이다. 시험이 지킬 계약이 있으면 실제 앱 코드에 둔다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _pkg = 'ALfit';
const _roots = ['main.dart', 'main_cutover_debug.dart'];
const _allowlistPath = 'test/arch/unused_files_allowlist.txt';

String _norm(String p) {
  final out = <String>[];
  for (final seg in p.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (out.isNotEmpty) out.removeLast();
    } else {
      out.add(seg);
    }
  }
  return out.join('/');
}

String _dirOf(String rel) {
  final i = rel.lastIndexOf('/');
  return i < 0 ? '' : rel.substring(0, i);
}

final _directive = RegExp(r'^\s*(?:import|export|part)\s+([^;]*);', multiLine: true);
final _quoted = RegExp(r'''['"]([^'"]+\.dart)['"]''');

Set<String> _edges(String rel, String src, Set<String> all) {
  final out = <String>{};
  for (final d in _directive.allMatches(src)) {
    for (final q in _quoted.allMatches(d.group(1)!)) {
      var t = q.group(1)!;
      if (t.startsWith('dart:')) continue;
      if (t.startsWith('package:')) {
        if (!t.startsWith('package:$_pkg/')) continue;
        t = t.substring('package:$_pkg/'.length);
      } else {
        t = _norm('${_dirOf(rel)}/$t');
      }
      if (all.contains(t)) out.add(t);
    }
  }
  return out;
}

void main() {
  test('[A0-ARCH-01] lib 의 모든 파일이 앱 시작점에서 닿는다(허용 목록 제외)', () {
    final lib = Directory('lib');
    final files = <String, String>{};
    for (final e in lib.listSync(recursive: true)) {
      if (e is File && e.path.endsWith('.dart')) {
        final rel = e.path.replaceAll('\\', '/').substring('lib/'.length);
        files[rel] = e.readAsStringSync();
      }
    }
    final all = files.keys.toSet();
    for (final r in _roots) {
      expect(all.contains(r), isTrue, reason: '시작점 lib/$r 가 없다');
    }

    final seen = <String>{};
    final stack = [..._roots];
    while (stack.isNotEmpty) {
      final f = stack.removeLast();
      if (!seen.add(f)) continue;
      stack.addAll(_edges(f, files[f]!, all));
    }

    final allow = File(_allowlistPath)
        .readAsLinesSync()
        .map((l) => l.split('#').first.trim())
        .where((l) => l.isNotEmpty)
        .toSet();

    final unreachable = (all.difference(seen).difference(allow)).toList()..sort();
    expect(unreachable, isEmpty,
        reason: '앱 시작점에서 닿지 않는 lib 파일 — 삭제하거나 실제 사용처에 연결한다. '
            '시험에서만 쓰는 파일도 여기 걸린다. 정말 필요하면 $_allowlistPath 에 이유와 함께 적는다:\n'
            '${unreachable.join('\n')}');

    final stale = allow.where((a) => !all.contains(a) || seen.contains(a)).toList()..sort();
    expect(stale, isEmpty,
        reason: '허용 목록이 낡았다(이미 닿거나 없는 파일) — 목록에서 뺀다:\n${stale.join('\n')}');
  });

  test('[A0-ARCH-02] 도달 판정기가 간선 꼴을 읽는다(자체 점검)', () {
    final all = {'a/b.dart', 'a/c.dart', 'd.dart', 'e.dart'};
    final src = "import 'c.dart';\n"
        "export '../d.dart' show X;\n"
        "import 'package:$_pkg/e.dart'\n    if (dart.library.io) 'c.dart';\n"
        "import 'package:other/x.dart';\n";
    expect(_edges('a/b.dart', src, all), {'a/c.dart', 'd.dart', 'e.dart'});
  });
}
