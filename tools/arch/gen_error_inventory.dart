// [A4 ERR · 2026-12-03] 앱 catch 전수 목록 생성 — 분류는 error_scan.dart(구조 시험과 같은 판정).
//   dart run tools/arch/gen_error_inventory.dart <출력 폴더>
//   → inv_catch.tsv(catch 절마다 1행) · inv_code_compare.tsv(오류 코드 문자열 비교 1행) · baseline 초안(stdout 요약)
import 'dart:io';

import 'error_scan.dart';

void main(List<String> args) {
  final outDir = args.isEmpty ? '.' : args.first;
  final catches = <CatchSite>[];
  final compares = <CodeCompare>[];
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  final rules = <String, int>{};
  for (final f in files) {
    final path = f.path.replaceAll(r'\', '/');
    final src = f.readAsStringSync();
    catches.addAll(scanCatches(path, src));
    compares.addAll(scanCodeCompares(path, src));
    errorRuleCounts(path, src).forEach((r, n) => rules['$r|$path'] = n);
  }
  String esc(String s) => s.replaceAll('\t', ' ').replaceAll('\n', ' ');
  File('$outDir/inv_catch.tsv').writeAsStringSync([
    'file\tline\tform\tonType\tcategory\tsub\tfunction\treturnType\tevidence',
    for (final c in catches)
      [c.path, c.line, c.form, c.onType, c.category, c.sub, c.function, c.returnType, esc(c.evidence)].join('\t'),
  ].join('\n'));
  File('$outDir/inv_code_compare.tsv').writeAsStringSync([
    'file\tline\tcode\tkind\ttext',
    for (final c in compares) [c.path, c.line, c.code, c.kind, esc(c.text)].join('\t'),
  ].join('\n'));
  final keys = rules.keys.toList()..sort();
  File('$outDir/baseline_draft.txt').writeAsStringSync([for (final k in keys) '$k|${rules[k]}'].join('\n'));
  final byCat = <String, int>{};
  final bySub = <String, int>{};
  for (final c in catches) {
    byCat[c.category] = (byCat[c.category] ?? 0) + 1;
    bySub['${c.category}.${c.sub}'] = (bySub['${c.category}.${c.sub}'] ?? 0) + 1;
  }
  stdout.writeln('files=${files.length} catches=${catches.length} compares=${compares.length}');
  stdout.writeln('cat=$byCat');
  stdout.writeln(
      'sub=${(bySub.entries.toList()..sort((a, b) => a.key.compareTo(b.key))).map((e) => '${e.key}:${e.value}').join(' ')}');
}
