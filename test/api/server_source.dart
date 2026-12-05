// [A2 CALL] 서버 원문(functions/src) 읽기 도우미 — 읽기만. functions 분리로 파일 경로가 바뀌어도 표식으로 찾는다.
import 'dart:io';

/// functions/src 아래 .ts 파일 전부(경로 → 내용).
Map<String, String> serverSources() {
  final out = <String, String>{};
  for (final e in Directory('functions/src').listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.ts')) out[e.path.replaceAll('\\', '/')] = e.readAsStringSync();
  }
  return out;
}

/// [marker] 가 들어 있는 서버 파일 하나(없거나 여럿이면 StateError).
MapEntry<String, String> serverFileWith(String marker) {
  final hits = serverSources().entries.where((e) => e.value.contains(marker)).toList();
  if (hits.length != 1) {
    throw StateError('서버 원문에서 "$marker" 가 ${hits.length} 파일에 있다: ${hits.map((e) => e.key).toList()}');
  }
  return hits.single;
}

/// 서버 읽기 묶음 허용 목록 — `function srvRbHandler(` 본문의 `case "이름":`.
Set<String> serverReadBundleAllowlist() {
  final src = serverFileWith('function srvRbHandler(').value;
  final start = src.indexOf('function srvRbHandler(');
  final end = src.indexOf('\n}\n', start);
  final body = src.substring(start, end < 0 ? src.length : end);
  return RegExp(r'case\s+"([A-Za-z0-9_]+)"\s*:').allMatches(body).map((m) => m.group(1)!).toSet();
}

/// 읽기 묶음 서버 파일의 정수 상수(`const NAME = 123;`).
int serverReadBundleConst(String name) {
  final src = serverFileWith('function srvRbHandler(').value;
  final m = RegExp('const\\s+$name\\s*=\\s*(\\d+)\\s*;').firstMatch(src);
  if (m == null) throw StateError('서버 상수 $name 없음');
  return int.parse(m.group(1)!);
}

/// 서버가 내보내는 함수 이름 전부(`export const 이름`).
Set<String> serverExports() => {
      for (final src in serverSources().values)
        ...RegExp(r'^export const ([A-Za-z0-9_]+)', multiLine: true).allMatches(src).map((m) => m.group(1)!),
    };
