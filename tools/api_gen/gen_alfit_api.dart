// [A2 CALL] 창구 생성기 — 저장소 뿌리에서 `dart run tools/api_gen/gen_alfit_api.dart`.
//   명세(tools/api_gen/alfit_api_spec.tsv)를 읽어 lib/api/generated/ 를 통째로 다시 쓴다(명세에 없는 옛 생성 파일은 지운다).
import 'dart:io';

import 'api_codegen.dart';

void main() {
  final files = generateAlfitApi(File(kSpecPath).readAsStringSync());
  final dir = Directory(kGeneratedDir)..createSync(recursive: true);
  for (final e in dir.listSync()) {
    final p = e.path.replaceAll('\\', '/');
    if (e is File && !files.containsKey(p)) e.deleteSync();
  }
  files.forEach((path, content) => File(path).writeAsStringSync(content));
  stdout.writeln('생성 ${files.length} 파일 → $kGeneratedDir');
}
