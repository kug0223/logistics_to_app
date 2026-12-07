// [R2-T1 · 2026-12-04] 구조 시험 검출기(tools/arch/*_scan.dart)가 파일 하나만 볼 때와 lib 전체를 차례로 볼 때
//   같은 답을 내는지 고정한다.
//
//   왜: error_scan 의 `ml[i] != sl[i]`(한 글자 String 비교)가 Dart 3.9 VM 최적화 코드에서 한 바이트 줄(가린 줄)과
//   두 바이트 줄(한글이 든 원문 줄) 사이에 틀린 답을 내, document_management_screen 이 단독 13 · lib 전체 12 로
//   갈렸다(L1 보고 도구 결함 후보). 같은 꼴이 presentation_scan 에도 있었다 — 둘 다 codeUnitAt 비교로 고쳤다.
//   JIT 예열 정도에 따라 드러나므로 ① lib 전체를 한 번 돈 결과(차가운 순서)와 ② 예열 뒤 파일마다 다시 부른 결과를
//   비교한다. 하나라도 다르면 검출기가 파일 사이 상태·실행 순서에 기대는 것이다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tools/arch/clock_scan.dart';
import '../../tools/arch/error_scan.dart';
import '../../tools/arch/permission_scan.dart';
import '../../tools/arch/presentation_scan.dart';

String _fingerprint(String path, String src) => [
      scanCodeCompares(path, src).map((c) => '${c.line}:${c.code}').join(','),
      scanCatches(path, src).map((c) => '${c.line}${c.category}${c.sub}').join(','),
      errorRuleCounts(path, src).toString(),
      presentationRuleCounts(path, src).toString(),
      scanStatusSites(path, src).map((s) => '${s.line}${s.presents}').join(','),
      clockRuleCounts(path, src).toString(),
      permissionRuleCounts(path, src).toString(),
      clockComponentCounts(path, src).toString(), // [SAME 12-07] 판정 대기 목록 장치
      permissionPendingCounts(path, src).toString(),
    ].join(' | ');

void main() {
  test('SCAN-DET-1 검출기 단독 == lib 전체 차례(모든 lib 파일 · 순서·예열 무관)', () {
    final files = [
      for (final e in Directory('lib').listSync(recursive: true))
        if (e is File && e.path.endsWith('.dart')) e,
    ];
    final first = <String, String>{};
    for (final f in files) {
      final path = f.path.replaceAll(r'\', '/');
      first[path] = _fingerprint(path, f.readAsStringSync());
    }
    final diff = <String>[];
    for (final f in files.reversed) {
      final path = f.path.replaceAll(r'\', '/');
      final again = _fingerprint(path, f.readAsStringSync());
      if (again != first[path]) diff.add('$path\n  전체 차례: ${first[path]}\n  단독 다시: $again');
    }
    expect(diff, isEmpty, reason: diff.join('\n'));
  });

  test('SCAN-DET-2 한글 원문 줄의 오류 코드 비교(switch 갈래) — 한 글자 비교 회귀', () {
    // 원문 줄(sl)은 한글 때문에 두 바이트 표현 · 가린 줄(ml)은 한 바이트 표현이 된다.
    const src = "void f(Object e) {\n"
        "  final code = e is FirebaseFunctionsException ? e.code : null;\n"
        "  final msg = switch (code) {\n"
        "    'unauthenticated' => '인증에 실패했어요',\n"
        "    'permission-denied' => '권한이 없어요',\n"
        "    _ => '다시 시도해 주세요',\n"
        "  };\n"
        "}\n";
    for (var i = 0; i < 3000; i++) {
      // 예열(최적화 코드가 생긴 뒤에도 같은 답이어야 한다).
      expect(scanCodeCompares('lib/x.dart', src).length, 2);
    }
  });
}
