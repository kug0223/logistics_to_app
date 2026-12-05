// 앱 원문 읽기 도우미 — 원문을 고정하는 시험이 `part` 로 나뉜 파일을 한 덩어리로 읽게 한다.
//   큰 화면 파일을 역할별 part 파일로 나눠도(정리 기준 3 · 동작 동일) 시험이 보는 글은 같다:
//   본 파일 + 그 파일이 `part '…';` 로 부르는 파일들을 지시문 순서대로 이어 붙인다(한 단계 · part 안의 part 없음).
import 'dart:io';

final _partDirective = RegExp(r'''^\s*part\s+['"]([^'"]+)['"]\s*;''', multiLine: true);

/// 이미 `part of` 인 파일을 같은 호스트의 형제 part 로 나눈 경우(part 안의 part 는 없다) — 나누기 전 한 파일 원문이
///   되게 형제 파일을 이어 붙인다. 키·값 = 저장소 기준 경로 끝(같은 폴더).
const Map<String, List<String>> _splitSiblings = {
  // [R4 · T1 분할] 지원 읽기·지원(application_firestore) + 상태 바꾸기·내부 도우미·연장 제안(application_status_firestore).
  'lib/services/firestore/application_firestore.dart': ['application_status_firestore.dart'],
};

/// [path](저장소 기준 `lib/...` 꼴)의 원문 + 그 파일의 part 파일 원문.
String readAppSource(String path) {
  final main = File(path).readAsStringSync();
  final dir = File(path).parent.path;
  final p = path.replaceAll(r'\', '/');
  final siblings = [
    for (final e in _splitSiblings.entries)
      if (p == e.key || p.endsWith('/${e.key}')) ...e.value,
  ];
  final parts = [
    for (final m in _partDirective.allMatches(main)) File('$dir/${m.group(1)}').readAsStringSync(),
    for (final s in siblings) File('$dir/$s').readAsStringSync(),
  ];
  return parts.isEmpty ? main : [main, ...parts].join('\n');
}
