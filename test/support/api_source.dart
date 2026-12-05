// 서버 함수 호출 원문 꼴 도우미 — 원문을 고정하던 시험이 옛 `httpsCallable('fn'` 만 보던 것을,
//   같은 함수를 부르는 창구 꼴(`AlfitApi.instance.<영역>.<함수>(` · `ApiFns.fn`)도 함께 인정하게 한다(R2 · 의미 유지).
//   영역·함수 이름은 생성된 창구 파일(lib/api/generated/<영역>_api.dart)의 `/// \`fn\`` 주석 다음 줄에서 읽는다 — 손으로 적지 않는다.
import 'dart:io';

final Map<String, String> _apiForm = () {
  final out = <String, String>{};
  final dir = Directory('lib/api/generated');
  final doc = RegExp(r'^\s*///\s*`(callable\w+)`');
  final def = RegExp(r'^\s*Future<.*>\s+(\w+)\(');
  for (final f in dir.listSync().whereType<File>()) {
    final name = f.uri.pathSegments.last;
    if (!name.endsWith('_api.dart')) continue;
    final area = name.substring(0, name.length - '_api.dart'.length);
    final lines = f.readAsLinesSync();
    for (var i = 0; i + 1 < lines.length; i++) {
      final d = doc.firstMatch(lines[i]);
      if (d == null) continue;
      final m = def.firstMatch(lines[i + 1]);
      if (m != null) out[d.group(1)!] = 'AlfitApi.instance.$area.${m.group(1)}(';
    }
  }
  return out;
}();

/// [fn] 을 부르는 원문 꼴들 — 옛 httpsCallable 꼴 · 창구 메서드 꼴 · ApiFns 상수 꼴.
List<String> apiCallForms(String fn) => [
      "httpsCallable('$fn'",
      if (_apiForm[fn] != null) _apiForm[fn]!,
      'ApiFns.$fn,',
      'ApiFns.$fn)',
    ];

/// [src] 가 [fn] 을 (어느 꼴로든) 부르는가.
bool hasApiCall(String src, String fn) => apiCallForms(fn).any(src.contains);
