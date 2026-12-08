// [BADGE1 · 2026-12-08] 신뢰도·배지 잔재 정리(대표 12-08 「정리」).
//
//   근거: 신뢰도 점수 체계는 서버에서 폐기됐고([5A.2B] apply.ts · checkin.ts), users.badges 를 쓰는 서버 writer 가 없다
//   (guard.ts 보호 필드 · user_firestore.dart 보호 필드). 그래서 배지 표면은 모두 보이지 않는 죽은 UI 였다.
//   이 시험은 지운 것이 lib 에 되살아나지 않게 막는다.
//     B1-01 지운 파일 5 개가 없다
//     B1-02 lib 코드(주석 제외)에 배지 기능 이름 · 언제나 비던 점수 분포 필드 0 · 지운 파일 import 0
//     B1-03 main.dart 에 배지 provider 등록 0
//     B1-04 lib 화면 문자열(주석 · 로그 제외)에 '신뢰도' · '신뢰점수' 0 — 예외는 법무 HOLD 인 legal_terms_model.dart 의 약관 원문 1 곳뿐
//   유지(이 시험이 막지 않음): rules · ReviewTagsModel · TrustSettingsModel(후보).
//
//   [BADGE2 · 2026-12-08] 대표 「신뢰도 배지데이터완전히 지우고」 — 배지 데이터 경로도 걷었다.
//     B2-01 UserModel 코드(주석 제외)에 badges 0 · fromMap 은 남은 DEV 필드를 무시 · toMap 에 badges 키 0
//     B2-02 서버 지원자 조회 allowlist(guard.ts APPLICANT_REVIEW_ALLOWED)에 badges 0
//     B2-03 DEV 데이터 정리 스크립트(scripts/remove-badges-dev.js)가 있다 · DEV 프로젝트 가드 · 기본 dry-run
//   남긴 쓰기 차단(후보): user_firestore.dart 보호 목록 'badges' · firestore.rules 사용자 쓰기 denylist · match /badges.
import 'dart:io';

import 'package:ALfit/models/core/user_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'arch/noti1_emoji_guard_test.dart' show userStringLiterals;

const _removedFiles = [
  'lib/providers/badge_provider.dart',
  'lib/screens/user/my_activity_screen.dart',
  'lib/widgets/common/badge_display_widget.dart',
  'lib/screens/super_admin/badge_settings_screen.dart',
  'lib/screens/super_admin/badge_settings_reads.dart',
];

const _removedSymbols = [
  'BadgeProvider',
  'MyActivityScreen',
  'BadgeDisplayWidget',
  'BadgeDetailDialog',
  'AllBadgesDialog',
  'BadgeSettingsScreen',
  'readOrSeedBadges',
  'BadgeModel',
  'BadgeType',
  'BadgeConditionType',
  'defaultBadges',
  'workerTrustScores',
  '_buildTrustScoreSection',
];

const _legalFile = 'lib/models/core/legal_terms_model.dart';

Iterable<File> _libDart() => Directory('lib')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'));

String _rel(File f) => f.path.replaceAll(r'\', '/');

/// 주석 줄(//, ///)과 줄 끝 주석을 뺀 코드.
String _codeOnly(String src) => src
    .replaceAll('\r\n', '\n')
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .map((l) {
      final i = l.indexOf(' //');
      return i < 0 ? l : l.substring(0, i);
    })
    .join('\n');

/// [src] 에서 지운 기능의 흔적(코드 식별자 · 지운 파일 import)을 찾는다.
List<String> removedRefsIn(String src) {
  final code = _codeOnly(src);
  final out = <String>[];
  for (final s in _removedSymbols) {
    if (RegExp('\\b${RegExp.escape(s)}\\b').hasMatch(code)) out.add(s);
  }
  for (final f in _removedFiles) {
    final base = f.split('/').last;
    if (RegExp('''import\\s+['"][^'"]*/$base['"]''').hasMatch(code)) out.add('import $base');
  }
  return out;
}

/// [src] 의 화면 문자열(주석 · 로그 제외) 중 '신뢰도' · '신뢰점수' 가 든 것.
List<String> trustTextIn(String src) => [
      for (final s in userStringLiterals(src))
        if (s.text.contains('신뢰도') || s.text.contains('신뢰점수')) '${s.line}: ${s.text.split('\n').first}',
    ];

void main() {
  test('B1-01 지운 파일 5 개가 없다', () {
    for (final f in _removedFiles) {
      expect(File(f).existsSync(), isFalse, reason: '$f 가 되살아났다');
    }
  });

  test('B1-02 lib 코드에 배지 기능 · 점수 분포 필드 · 지운 파일 import 가 없다', () {
    final hits = <String>[];
    var scanned = 0;
    for (final f in _libDart()) {
      scanned++;
      final refs = removedRefsIn(f.readAsStringSync());
      if (refs.isNotEmpty) hits.add('${_rel(f)}: ${refs.join(', ')}');
    }
    expect(scanned, greaterThan(300), reason: 'lib 를 거의 못 읽었다 — 검사 무효');
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  test('B1-03 main.dart 에 배지 provider 등록이 없다', () {
    final code = _codeOnly(File('lib/main.dart').readAsStringSync());
    expect(code.contains('MultiProvider'), isTrue, reason: '앵커 — provider 목록을 읽고 있다');
    expect(code.contains('BadgeProvider'), isFalse);
    expect(code.contains('badge_provider.dart'), isFalse);
  });

  test("B1-04 lib 화면 문자열에 '신뢰도' · '신뢰점수' 가 없다(법무 HOLD 약관 원문 1 곳만)", () {
    final hits = <String, List<String>>{};
    for (final f in _libDart()) {
      final found = trustTextIn(f.readAsStringSync());
      if (found.isNotEmpty) hits[_rel(f)] = found;
    }
    final legal = hits.remove(_legalFile);
    expect(legal?.length, 1, reason: '법무 HOLD 약관 원문(바꾸지 않음) — 앵커: ${legal?.join(' | ')}');
    expect(hits, isEmpty,
        reason: hits.entries.map((e) => '${e.key}\n  ${e.value.join('\n  ')}').join('\n'));
  });

  test('B1-05 검출기 음성 시험 — 코드는 잡고 주석 · 로그는 세지 않는다', () {
    const code = '''
import '../providers/badge_provider.dart';
final a = Consumer<BadgeProvider>(builder: (_, p, __) => const SizedBox());
''';
    expect(removedRefsIn(code), containsAll(['BadgeProvider', 'import badge_provider.dart']));
    const comments = '''
// BadgeProvider 는 지웠다 · MyActivityScreen 도 지웠다
final b = 1; // BadgeModel 흔적은 주석뿐
''';
    expect(removedRefsIn(comments), isEmpty);
    const ui = '''
final t = Text('노쇼는 신뢰도에 영향');
void f() { debugPrint('신뢰점수 로그'); }
// '신뢰도 주석'
''';
    final found = trustTextIn(ui);
    expect(found.length, 1, reason: found.join(' | '));
    expect(found.single.contains('노쇼는 신뢰도에 영향'), isTrue);
  });

  test('B2-01 UserModel 에 badges 필드가 없다 — 남은 DEV 필드는 읽지 않고 쓰지도 않는다', () {
    final code = _codeOnly(File('lib/models/core/user_model.dart').readAsStringSync());
    expect(code.contains('class UserModel'), isTrue, reason: '앵커');
    expect(RegExp(r'\bbadges\b').hasMatch(code), isFalse);
    final u = UserModel.fromMap({'name': '가', 'badges': ['b1', 'b2']}, 'u1');
    expect(u.name, '가');
    expect(u.toMap().containsKey('badges'), isFalse);
    expect(u.copyWith(name: '나').toMap().containsKey('badges'), isFalse);
  });

  test('B2-02 서버 지원자 조회 allowlist 에 badges 가 없다', () {
    final g = File('functions/src/common/guard.ts').readAsStringSync();
    final start = g.indexOf('const APPLICANT_REVIEW_ALLOWED = new Set([');
    expect(start, greaterThan(0), reason: '앵커');
    final body = g.substring(start, g.indexOf(']);', start));
    expect(body.contains('"skills"'), isTrue, reason: '앵커 — 같은 줄의 이웃 필드');
    expect(body.contains('"badges"'), isFalse);
  });

  test('B2-03 DEV 배지 데이터 정리 스크립트 — DEV 가드 · 기본 dry-run · 개인정보 출력 0', () {
    final js = File('scripts/remove-badges-dev.js').readAsStringSync();
    expect(js.contains("const EXPECTED_DEV_PROJECT = 'alfit-89567';"), isTrue);
    expect(js.contains("argv.includes('--execute')"), isTrue);
    expect(js.contains("collection('badges')"), isTrue);
    expect(js.contains('FieldValue.delete()'), isTrue);
  });
}
