// [A6 TIME] 시계·KST 전수 목록 생성 — `dart run tools/arch/gen_clock_inventory.dart <out.tsv> [baseline.txt]`
//   구조 시험과 같은 스캐너(clock_scan.dart). 열: path · line · kind · purpose · allowed · text.
//   두 번째 인자를 주면 구조 시험 기준선(`규칙|파일|개수`)도 쓴다.
import 'dart:io';

import 'clock_scan.dart';

void main(List<String> args) {
  final rows = <String>['path\tline\tkind\tpurpose\tallowed\ttext'];
  final base = <String>[];
  final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    final path = f.path.replaceAll(r'\', '/');
    final src = f.readAsStringSync();
    for (final s in scanClockSites(path, src)) {
      rows.add([s.path, s.line, s.kind, s.purpose, s.allowed ? 'Y' : 'N', s.text.replaceAll('\t', ' ')].join('\t'));
    }
    clockRuleCounts(path, src).forEach((rule, n) => base.add('$rule|$path|$n'));
  }
  File(args[0]).writeAsStringSync('${rows.join('\n')}\n');
  if (args.length > 1) {
    base.sort();
    File(args[1]).writeAsStringSync('${base.join('\n')}\n');
  }
  stdout.writeln('sites=${rows.length - 1} baseline_rows=${base.length}');
}
