// [A2 CALL · 2026-12-03] 창구 명세 대조 — 서버 묶음 허용 목록 · 서버 export · 생성 결과 · 앱이 쓰는 이름 전부.
import 'dart:io';

import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tools/api_gen/api_codegen.dart';
import 'server_source.dart';

void main() {
  group('[A2-SPEC] 서버와 같은가', () {
    test('S1 묶음 대상(명세) == 서버 srvRbHandler 허용 목록', () {
      final app = {for (final f in ApiFns.all) if (f.routesViaBundle) f.name};
      final server = serverReadBundleAllowlist();
      expect(server, isNotEmpty);
      expect(app.difference(server), isEmpty, reason: '앱만 묶음 대상');
      expect(server.difference(app), isEmpty, reason: '서버만 허용');
      expect(ReadBundleApi.bundleNames, app);
    });

    test('S2 묶음 한도 상수 == 서버(RB_MAX_DATA_JSON · RB_MAX_ITEMS)', () {
      expect(ApiTransport.bundleMaxDataJson, serverReadBundleConst('RB_MAX_DATA_JSON'));
      expect(ReadBundleHub.maxItems, serverReadBundleConst('RB_MAX_ITEMS'));
    });

    test('S3 묶음 전용 이름의 개별 대체 == ReadBundleHub.individualFnOf', () {
      final only = {
        for (final f in ApiFns.all)
          if (f.bundle == ApiBundle.only && f.individualFn != null) f.name: f.individualFn,
      };
      expect(only, ReadBundleHub.individualFnOf);
      // [J10] 개별 대체 없는 묶음 전용 이름(only>-) == 허브의 직접 읽기 대체 목록
      final direct = {
        for (final f in ApiFns.all)
          if (f.bundle == ApiBundle.only && f.individualFn == null) f.name,
      };
      expect(direct, ReadBundleHub.directReadOnlyFns);
    });

    test('S4 명세 함수(묶음 전용 이름 제외)와 개별 대체 함수는 모두 서버 export', () {
      final exports = serverExports();
      final missing = <String>[
        for (final f in ApiFns.all)
          if (f.bundle != ApiBundle.only && !exports.contains(f.name)) f.name,
        for (final f in ApiFns.all)
          if (f.individualFn != null && !exports.contains(f.individualFn)) f.individualFn!,
      ];
      expect(missing, isEmpty);
    });
  });

  group('[A2-SPEC] 생성 결과 · 빠짐', () {
    test('S5 lib/api/generated == 생성기(명세) 결과(손으로 고친 곳 · 다시 만들지 않은 곳 0)', () {
      final want = generateAlfitApi(File(kSpecPath).readAsStringSync());
      final have = {
        for (final e in Directory(kGeneratedDir).listSync())
          if (e is File) e.path.replaceAll('\\', '/'): e.readAsStringSync().replaceAll('\r\n', '\n'),
      };
      expect(have.keys.toSet(), want.keys.toSet());
      for (final k in want.keys) {
        expect(have[k], want[k], reason: '$k — dart run tools/api_gen/gen_alfit_api.dart 로 다시 만드세요');
      }
    });

    test('S6 앱 코드에 쓰인 서버 함수 이름 문자열은 모두 명세에 있다(새 호출이 창구 밖으로 새지 않게)', () {
      final exports = serverExports();
      final spec = {for (final f in ApiFns.all) f.name};
      final lit = RegExp(r'''['"]([a-z][A-Za-z0-9]+)['"]''');
      final missing = <String>{};
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final p = e.path.replaceAll('\\', '/');
        if (p.startsWith('lib/api/')) continue;
        for (final raw in e.readAsLinesSync()) {
          final t = raw.trimLeft();
          if (t.startsWith('//')) continue;
          for (final m in lit.allMatches(raw)) {
            final n = m.group(1)!;
            if (exports.contains(n) && !spec.contains(n)) missing.add('$n ($p)');
          }
        }
      }
      expect(missing, isEmpty, reason: '명세(tools/api_gen/alfit_api_spec.tsv)에 줄을 더하고 생성기를 돌리세요');
    });

    test('S7 명세 검사 — 묶음은 읽기만 · invalidates 는 묶음 이름만 · 영역 메서드 이름 겹침 0', () {
      expect(() => parseSpec('fn\tdomain\tkind\ttimeout\tbundle\tinvalidates\nx\twage\twrite\t1\tbundle\t-\n'),
          throwsFormatException);
      expect(() => parseSpec('fn\tdomain\tkind\ttimeout\tbundle\tinvalidates\nx\twage\twrite\t1\t-\ty\n'),
          throwsFormatException);
      expect(() => parseSpec('fn\tdomain\tkind\ttimeout\tbundle\tinvalidates\nx\tnope\twrite\t1\t-\t-\n'),
          throwsFormatException);
      expect(
          () => generateAlfitApi('fn\tdomain\tkind\ttimeout\tbundle\tinvalidates\n'
              'callableFoo\twage\twrite\t1\t-\t-\nfoo\twage\twrite\t1\t-\t-\n'),
          throwsFormatException);
      expect(parseSpec(File(kSpecPath).readAsStringSync()).length, ApiFns.all.length);
    });
  });
}
