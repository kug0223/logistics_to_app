// [A7 표시 공통] 표시 전수 목록 생성 — `dart run tools/arch/gen_presentation_inventory.dart <status.tsv> <plain.tsv> [baseline.txt]`
//   구조 시험과 같은 스캐너(presentation_scan.dart). status 열: path · line · domain · status · form · presents · labels · colors · icons · text.
//   plain 열: path · line · kind · token · text. 세 번째 인자를 주면 구조 시험 기준선(`규칙|파일|개수`)도 쓴다.
import 'dart:io';

import 'presentation_scan.dart';

void main(List<String> args) {
  final st = <String>['path\tline\tdomain\tstatus\tform\tpresents\tlabels\tcolors\ticons\ttext'];
  final pl = <String>['path\tline\tkind\ttoken\ttext'];
  final base = <String>[];
  final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  String clean(String s) => s.replaceAll('\t', ' ').replaceAll('\r', '');
  for (final f in files) {
    final path = f.path.replaceAll(r'\', '/');
    final src = f.readAsStringSync();
    for (final s in scanStatusSites(path, src)) {
      st.add([s.path, s.line, s.domain, s.status, s.form, s.presents ? 'Y' : 'N', s.labels.join(' ¦ '), s.colors.join(' '),
        s.icons.join(' '), clean(s.text)].map((e) => clean('$e')).join('\t'));
    }
    for (final p in scanPlainSites(path, src)) {
      pl.add([p.path, p.line, p.kind, p.token, clean(p.text)].map((e) => clean('$e')).join('\t'));
    }
    presentationRuleCounts(path, src).forEach((rule, n) => base.add('$rule|$path|$n'));
  }
  File(args[0]).writeAsStringSync('${st.join('\n')}\n');
  File(args[1]).writeAsStringSync('${pl.join('\n')}\n');
  if (args.length > 2) {
    base.sort();
    File(args[2]).writeAsStringSync('${base.join('\n')}\n');
  }
  stdout.writeln('status_sites=${st.length - 1} plain_sites=${pl.length - 1} baseline_rows=${base.length}');
}
