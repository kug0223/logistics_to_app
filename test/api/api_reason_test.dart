// [A4 ERR · 2026-12-03] 서버 사유 코드 표(ApiReason) 대조 — 앱이 쓰는 사유 코드는 표 한 곳에 있고, 서버가 실제로 보낸다.
import 'dart:io';

import 'package:ALfit/api/alfit_api.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tools/arch/error_scan.dart';
import 'server_source.dart';

/// 파일의 `static const String x = 'CODE';` 값(대문자 사유 꼴만).
Set<String> _constCodes(String path) => RegExp(r"static\s+const\s+String\s+\w+\s*=\s*'([A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+)'")
    .allMatches(File(path).readAsStringSync())
    .map((m) => m.group(1)!)
    .toSet();

void main() {
  group('[A4-REASON] 사유 코드 표 한 곳', () {
    test('표 자체 — 값 중복 0 · all 이 상수 전부 · appLocal ⊆ all', () {
      final consts = RegExp(r"static\s+const\s+String\s+\w+\s*=\s*'([^']+)'")
          .allMatches(File('lib/api/api_reason.dart').readAsStringSync())
          .map((m) => m.group(1)!)
          .toList();
      expect(consts.length, consts.toSet().length, reason: '같은 코드가 두 이름으로');
      expect(ApiReason.all, consts.toSet());
      expect(ApiReason.appLocal.difference(ApiReason.all), isEmpty);
      expect(ApiReason.notEmittedByServer.difference(ApiReason.all), isEmpty);
      expect(ApiReason.appLocal.intersection(ApiReason.notEmittedByServer), isEmpty);
    });

    test('서버가 보내지 않는 코드 목록은 줄기만 한다(12-03 기준 5 · ③에서 서버와 맞추거나 분기 삭제)', () {
      expect(ApiReason.notEmittedByServer.length, lessThanOrEqualTo(5));
      final server = serverSources().values.join('\n');
      final nowEmitted = [
        for (final c in ApiReason.notEmittedByServer)
          if (server.contains("'$c'") || server.contains('"$c"') || server.contains('`$c`')) c,
      ];
      expect(nowEmitted, isEmpty, reason: '서버가 보내기 시작했다 — notEmittedByServer 에서 빼세요');
    });

    test('기존 표(ServerRejectCode) 값 ⊆ ApiReason — ③에서 ServerRejectCode 를 ApiReason 으로 합칠 때 빠짐 0', () {
      final legacy = _constCodes('lib/utils/server_reject_codes.dart');
      expect(legacy, isNotEmpty);
      expect(legacy.difference(ApiReason.all), isEmpty);
    });

    test('가입 사유 문구 표(SignupCopy.reasonMessage) case ⊆ ApiReason', () {
      final src = File('lib/services/auth/signup_api.dart').readAsStringSync();
      final start = src.indexOf('static String reasonMessage(');
      expect(start, greaterThan(0));
      final cases = RegExp(r"case\s+'([A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+)'")
          .allMatches(src.substring(start))
          .map((m) => m.group(1)!)
          .toSet();
      expect(cases, isNotEmpty);
      expect(cases.difference(ApiReason.all), isEmpty, reason: '새 가입 사유는 ApiReason 에 먼저 넣는다');
    });

    test('앱 코드가 직접 비교하는 사유 코드 ⊆ ApiReason(표 밖 새 코드 0)', () {
      final seen = <String, String>{};
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final path = e.path.replaceAll(r'\', '/');
        for (final c in scanCodeCompares(path, e.readAsStringSync())) {
          if (c.kind == 'reason') seen[c.code] = '$path:${c.line}';
        }
      }
      final outside = {
        for (final k in seen.keys)
          if (!ApiReason.all.contains(k)) k: seen[k],
      };
      expect(outside, isEmpty, reason: '사유 코드는 lib/api/api_reason.dart 에 넣고 ApiReason.x 로 비교한다');
    });

    test('서버가 실제로 보내는 코드 — appLocal 밖의 모든 코드가 functions/src 에 있다(읽기만)', () {
      final server = serverSources().values.join('\n');
      expect(server, isNotEmpty);
      final missing = [
        for (final c in ApiReason.all.difference(ApiReason.appLocal).difference(ApiReason.notEmittedByServer))
          if (!server.contains("'$c'") && !server.contains('"$c"') && !server.contains('`$c`')) c,
      ]..sort();
      expect(missing, isEmpty, reason: '서버에서 사라진 사유 코드(앱에 죽은 분기) — 표와 사용처를 정리하거나 appLocal 로');
    });
  });
}
