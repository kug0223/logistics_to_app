// [B2 · 개념 지도 판정 §1 행1·행2 · 2026-12-07] 마감임박 · 남은 시간 · 상대 시각 표기의 화면 사본 금지.
//
//   판정과 문구의 집은 둘뿐이다:
//     lib/presentation/deadline_text.dart      — 임박(0 이상 · 24시간 이하) · '곧 시작'(0 < 시작 ≤ 2시간) · 남은 시간
//     lib/presentation/relative_time_text.dart — 'n분 전'(1분/1시간/24시간/168시간 경계 · KST 절대 날짜)
//   예전에는 임박 5벌(30분 · 절삭 24시간 · 2시간 · 잔여1/시작2시간)과 상대 시각 5벌이 서로 다른 경계를 썼다.
//
//   규칙(lib/**.dart · 위 두 파일 제외 · 주석 줄과 줄 끝 ` //` 주석 제외 · 줄 단위):
//     TT-1 '마감임박' 리터럴 0 — 대신 `DeadlineText.imminentLabel`. ('마감임박순' 정렬 이름은 다른 개념이라 세지 않는다.)
//     TT-2 상대 시각 조립 0 — `'${…}분 전'` · `'$n시간 전'` · `'n일 전'` 로 끝나는 문자열 · `'방금 전'`. 대신 `RelativeTimeText.ago/labeled`.
//     TT-3 남은 시간 조립 0 — `${…}시간 …남음` · `inMinutes % 60` · `inMinutes.remainder(60)` · `inHours % 24`. 대신 `DeadlineText.remaining`.
//     TT-4 임계 사본 0 — `inHours <(=) 2|24` · `inMinutes <(=) 30|60|120` · `inDays < 7` · `inSeconds > 0`
//          (절삭값으로 임계를 비교하지 않는다 · 판정 §1 행1).
//   허용 목록은 경로 → (줄 → 개수 · 사유). 줄이 사라지면 허용도 지운다(남은 허용 = 실패).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _homes = {
  'lib/presentation/deadline_text.dart',
  'lib/presentation/relative_time_text.dart',
};

/// 경로 → 허용 줄(앞뒤 공백 제거) → (개수, 사유).
const Map<String, Map<String, (int, String)>> _allowed = {
  // 근무 출근/퇴근 카운트다운(마감 아님) — B3(BoundaryTicker · 홈 근무 시각) 담당 파일이라 이번 B2 에서 손대지 않는다. 후속.
  'lib/screens/user/user_home_hero.dart': {
    'final m = rem.inMinutes % 60;': (2, '근무 카운트다운 · B3 소유 · 후속'),
  },
};

final _rules = <String, RegExp>{
  'TT-1': RegExp(r'마감임박(?!순)'),
  'TT-2': RegExp(r'''(\$\{[^}]*\}|\$\w+)(분|시간|일) 전['"]|방금 전['"]'''),
  'TT-3': RegExp(r'''(\$\{[^}]*\}|\$\w+)\s*(일|시간|분)[^'"]*남음|inMinutes\s*(%|\.remainder\()\s*60|inHours\s*(%|\.remainder\()\s*24'''),
  'TT-4': RegExp(r'inHours\s*(<=|<|>=|>)\s*(2|24)\b|inMinutes\s*(<=|<|>=|>)\s*(30|60|120)\b|inDays\s*(<|>=)\s*7\b|inSeconds\s*>\s*0'),
};

/// 한 파일의 위반 — `규칙 경로:줄: 내용` · 쓰이지 않고 남은 허용은 `UNUSED-ALLOW …`.
List<String> scanTimeTextCopies(String path, String src) {
  if (_homes.contains(path)) return const [];
  final allow = <String, int>{
    for (final e in (_allowed[path] ?? const <String, (int, String)>{}).entries) e.key: e.value.$1,
  };
  final bad = <String>[];
  final lines = src.replaceAll('\r\n', '\n').split('\n');
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trim();
    if (t.startsWith('//')) continue;
    final code = t.contains(' //') ? t.substring(0, t.indexOf(' //')) : t;
    for (final r in _rules.entries) {
      if (!r.value.hasMatch(code)) continue;
      final left = allow[t] ?? 0;
      if (left > 0) {
        allow[t] = left - 1;
        continue;
      }
      bad.add('${r.key} $path:${i + 1}: $t');
    }
  }
  for (final e in allow.entries) {
    if (e.value > 0) bad.add('UNUSED-ALLOW $path: ${e.key} ×${e.value}');
  }
  return bad;
}

List<String> scanLib() {
  final out = <String>[];
  for (final e in Directory('lib').listSync(recursive: true, followLinks: false)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final p = e.path.replaceAll('\\', '/');
    out.addAll(scanTimeTextCopies(p, e.readAsStringSync()));
  }
  return out;
}

void main() {
  group('[B2-ARCH] 마감임박 · 남은 시간 · 상대 시각 사본 금지', () {
    test('TT-0a 검출기 양성 — 옛 꼴 7종을 모두 잡는다', () {
      const src = r'''
class X {
  String a() => '마감임박';
  String b(Duration d) => '${d.inMinutes}분 전';
  String c(int h) => '지원 $h시간 전';
  String d() => '방금 전';
  String e(Duration d) => '${d.inHours}시간 ${d.inMinutes % 60}분 남음';
  bool f(Duration d) => d.inHours <= 24;
  bool g(Duration d) => d.inSeconds > 0 && d.inMinutes <= 30;
}
''';
      final hits = scanTimeTextCopies('lib/screens/x.dart', src);
      final rules = hits.map((h) => h.split(' ').first).toSet();
      expect(rules, containsAll(<String>['TT-1', 'TT-2', 'TT-3', 'TT-4']), reason: hits.join('\n'));
      expect(hits.where((h) => h.contains('x.dart:')).map((h) => h.split(':')[1]).toSet().length, 7,
          reason: hits.join('\n'));
    });

    test('TT-0b 검출기 음성 — 다른 개념·주석·공용 호출은 세지 않는다', () {
      const src = r'''
class Y {
  // '마감임박' 은 주석이면 센다 아님 · '${d.inMinutes}분 전'
  final sort = '마감임박순';
  final t = '시작 ${r.earlyWindow}분 전까지는 정시 처리';
  final h = '$h시간 전 마감';
  final n = '${item.remainingCount}명 남음';
  String a() => DeadlineText.imminentLabel; // '마감임박'
  String? b(DateTime t, DateTime now) => RelativeTimeText.ago(t, now);
}
''';
      expect(scanTimeTextCopies('lib/screens/y.dart', src), isEmpty);
    });

    test('TT-0c 공용 두 파일은 검사하지 않는다', () {
      expect(scanTimeTextCopies('lib/presentation/relative_time_text.dart', "return '방금 전';"), isEmpty);
    });

    test('TT-1~4 lib 전체 — 위반 0 · 남은 허용 0', () {
      expect(scanLib(), isEmpty);
    });
  });
}
