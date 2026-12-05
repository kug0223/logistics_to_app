// [④b 12-05] 파일 크기 상한 — 앱 lib/**.dart · 서버 functions/src/**.ts 는 1,500줄 이하.
//
//   근거: 정리 계획(CODE_CLEANUP_PLAN_2026-12-03) 의 1,500줄 기준이 시험 없이 목표로만 있어서,
//   정리 뒤 결함 수정으로 my_applications_screen.dart 가 1,516줄로 다시 넘었다(→ _states part 로 나눔).
//   넘으면 '같은 화면의 part 로 통째 이동'(동작 동일) 으로 나눈다. 상한을 올리지 않는다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _maxLines = 1500;

List<String> _over(String root, String ext) {
  final out = <String>[];
  final dir = Directory(root);
  if (!dir.existsSync()) return out;
  for (final e in dir.listSync(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    final p = e.path.replaceAll('\\', '/');
    if (!p.endsWith(ext) || p.contains('/node_modules/')) continue;
    final n = e.readAsLinesSync().length;
    if (n > _maxLines) out.add('$p ($n줄)');
  }
  return out;
}

void main() {
  test('FILE-SIZE-1 앱 lib .dart 1,500줄 이하', () {
    expect(_over('lib', '.dart'), isEmpty);
  });

  test('FILE-SIZE-2 서버 functions/src .ts 1,500줄 이하', () {
    expect(_over('functions/src', '.ts'), isEmpty);
  });
}
