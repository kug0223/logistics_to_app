// [④b 12-05 엄격 모드] 소스에 보이지 않는 제어 문자(NUL 등) 0.
//
//   근거: functions/src/wage/tax_identity.ts 에 문자열 리터럴 안 NUL 바이트 1 개(옛 index.ts 부터 · A3 기계 이동으로 따라옴).
//   grep 류 도구가 파일을 이진으로 보고 건너뛰어 구조 검사·전수 탐색에서 빠질 수 있다 → `\u0000` 이스케이프로 바꿈(값 동일).
//   허용: 탭(9) · 줄바꿈(10) · CR(13). 그 밖 0x00–0x1F 와 0x7F 는 실패.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// [④b §B 12-05] 범위 = 직접 쓴 소스 전부. 빌드 산출(functions/lib · build/ · .dart_tool/)과 node_modules 는 제외.
//   functions/ 최상위의 도구 스크립트(bundle.build.js · .eslintrc.js 등)는 하위 폴더 없이 따로 읽는다.
const _roots = ['lib', 'test', 'integration_test', 'tools', 'scripts', 'tests', 'rules-test/src', 'functions/src', 'functions/test'];
const _topLevelDirs = ['functions'];
const _exts = ['.dart', '.ts', '.js', '.ps1', '.sh', '.py'];

void main() {
  test('SRC-BYTES-1 소스 파일에 제어 문자 0(탭·줄바꿈·CR 제외)', () {
    final bad = <String>[];
    var scanned = 0;
    final files = <File>[
      for (final root in _roots)
        if (Directory(root).existsSync()) ...Directory(root).listSync(recursive: true, followLinks: false).whereType<File>(),
      for (final top in _topLevelDirs)
        if (Directory(top).existsSync()) ...Directory(top).listSync(followLinks: false).whereType<File>(),
    ];
    {
      for (final e in files) {
        final p = e.path.replaceAll('\\', '/');
        if (p.contains('/node_modules/') || !_exts.any(p.endsWith)) continue;
        scanned++;
        final bytes = e.readAsBytesSync();
        var line = 1;
        for (final b in bytes) {
          if (b == 10) {
            line++;
          } else if ((b < 32 && b != 9 && b != 13) || b == 127) {
            bad.add('$p:$line byte=$b');
            break;
          }
        }
      }
    }
    expect(scanned, greaterThan(1000), reason: '검사 대상이 너무 적다 — 경로 기준(저장소 루트) 확인');
    expect(bad, isEmpty, reason: '제어 문자는 이스케이프(예: \\u0000)로 쓴다');
  });
}
