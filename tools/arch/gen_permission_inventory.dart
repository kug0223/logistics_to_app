// [A5 PERM · 2026-12-03] 앱 권한 판정 전수 목록 생성 — 분류는 permission_scan.dart(구조 시험과 같은 판정).
//   dart run tools/arch/gen_permission_inventory.dart <출력 폴더>
//   → inv_permission.tsv(줄마다 1행) · baseline_draft.txt(구조 시험 기준선 초안) · 요약(stdout)
import 'dart:io';

import 'permission_scan.dart';

void main(List<String> args) {
  final outDir = args.isEmpty ? '.' : args.first;
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  final sites = <PermSite>[];
  final rules = <String, int>{};
  for (final f in files) {
    final path = f.path.replaceAll(r'\', '/');
    final src = f.readAsStringSync();
    sites.addAll(scanPermissionSites(path, src));
    permissionRuleCounts(path, src).forEach((r, n) => rules['$r|$path'] = n);
  }
  String esc(String s) => s.replaceAll('\t', ' ');
  File('$outDir/inv_permission.tsv').writeAsStringSync([
    'file\tline\tkind\tform\tbasis\tdecision\tflags\ttext',
    for (final s in sites)
      [s.path, s.line, s.kind, s.form, s.basis, s.decision, s.flags.join(','), esc(s.text)].join('\t'),
  ].join('\n'));
  final keys = rules.keys.toList()..sort();
  File('$outDir/baseline_draft.txt').writeAsStringSync([for (final k in keys) '$k|${rules[k]}'].join('\n'));

  Map<String, int> countBy(String Function(PermSite) f) {
    final m = <String, int>{};
    for (final s in sites) {
      m.update(f(s), (v) => v + 1, ifAbsent: () => 1);
    }
    return m;
  }

  final ruleTotals = <String, int>{};
  final ruleFiles = <String, int>{};
  rules.forEach((k, v) {
    final r = k.split('|').first;
    ruleTotals.update(r, (x) => x + v, ifAbsent: () => v);
    ruleFiles.update(r, (x) => x + 1, ifAbsent: () => 1);
  });
  stdout.writeln('sites ${sites.length} · files ${sites.map((s) => s.path).toSet().length}');
  stdout.writeln('kind ${countBy((s) => s.kind)}');
  stdout.writeln('form ${countBy((s) => s.form)}');
  stdout.writeln('basis ${countBy((s) => s.basis)}');
  stdout.writeln('decision ${countBy((s) => s.decision)}');
  stdout.writeln('kind×decision ${countBy((s) => '${s.kind}/${s.decision}')}');
  final flagCount = <String, int>{};
  for (final s in sites) {
    for (final f in s.flags) {
      flagCount.update(f, (v) => v + 1, ifAbsent: () => 1);
    }
  }
  stdout.writeln('flags $flagCount');
  stdout.writeln('rules lines $ruleTotals · files $ruleFiles · baseline rows ${rules.length}');
}
