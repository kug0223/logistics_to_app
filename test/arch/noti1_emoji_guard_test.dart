// [NOTI1 · 2026-12-08] 화면에 보이는 앱 문구에 이모지를 쓰지 않는다(대표 12-08 「불필요한 이모지 대신 깔끔하고 세련된 느낌」).
//
//   lib/**/*.dart 의 문자열 리터럴을 모두 훑는다. 주석, 그리고 로그 호출(debugPrint · print · log · AppLogger.* ·
//   developer.log · assert) 안의 문자열은 화면에 나오지 않으므로 세지 않는다.
//   이모지가 **데이터**(배지·신뢰도 아이콘, 업무 유형 아이콘 기본값 등 저장 필드)인 파일만 정확한 개수로 허용한다.
//   허용 개수가 늘거나 줄면 실패한다. 줄었으면 이 표도 함께 줄인다.
//   기준: records/work/noti1/voice_guide.md (NOTI_VOICE §3)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 이모지 표시가 기본인 문자 범위 + 변이 선택자 U+FE0F. 화살표(→)·가운뎃점(·)·체크(✓)·별(★ ☆)은 이모지가 아니다.
const List<List<int>> _emojiRanges = [
  [0x231A, 0x231B], [0x23E9, 0x23F3], [0x23F8, 0x23FA], [0x25FD, 0x25FE], [0x2614, 0x2615],
  [0x2648, 0x2653], [0x267F, 0x267F], [0x2693, 0x2693], [0x26A1, 0x26A1], [0x26AA, 0x26AB],
  [0x26BD, 0x26BE], [0x26C4, 0x26C5], [0x26CE, 0x26CE], [0x26D4, 0x26D4], [0x26EA, 0x26EA],
  [0x26F2, 0x26F3], [0x26F5, 0x26F5], [0x26FA, 0x26FA], [0x26FD, 0x26FD], [0x2705, 0x2705],
  [0x270A, 0x270B], [0x2728, 0x2728], [0x274C, 0x274C], [0x274E, 0x274E], [0x2753, 0x2755],
  [0x2757, 0x2757], [0x2795, 0x2797], [0x27B0, 0x27B0], [0x27BF, 0x27BF], [0x2B1B, 0x2B1C],
  [0x2B50, 0x2B50], [0x2B55, 0x2B55], [0x1F000, 0x1FAFF], [0xFE0F, 0xFE0F],
];

bool hasEmoji(String s) {
  for (final r in s.runes) {
    for (final range in _emojiRanges) {
      if (r >= range[0] && r <= range[1]) return true;
    }
  }
  return false;
}

/// 이모지 = 데이터(화면 문구 아님)인 파일 — 정확한 리터럴 개수.
const Map<String, int> _dataEmojiAllowlist = {
  // 신뢰도·배지 아이콘 기본값(TrustRule.icon 저장 필드) — 후보: Material 아이콘 키로 이전
  'lib/models/settings/trust_settings_model.dart': 19,
  // 배지 아이콘 입력 기본값 '🏅' · 입력 예시 '예: 🥇'(아이콘 필드가 이모지 데이터) — 슈퍼관리자 전용
  'lib/screens/super_admin/badge_settings_screen.dart': 2,
  // 업무 유형 아이콘 데이터(name/icon 맵)
  'lib/utils/constants.dart': 6,
  // workTypeIcon 기본값 '📋'(저장 필드)
  'lib/models/core/work_detail_data.dart': 2,
  'lib/models/core/business_work_type_model.dart': 1,
  'lib/services/firestore_service.dart': 1,
  // ratingStars getter('⭐' 반복) — lib 호출 0(후보: 삭제)
  'lib/models/core/review_model.dart': 1,
  'lib/models/core/monthly_review_model.dart': 1,
  // 제목 앞 이모지를 걷어 내는 정규식(표시 방어 장치) — 문구 아님
  'lib/services/tooltip_service.dart': 1,
  // 내장 다음 주소 검색 HTML 문자열 안의 JS 주석('// ✨ …') — 화면에 나오지 않음
  'lib/widgets/inputs/daum_address_search_mobile.dart': 1,
  // 내장 카카오맵 HTML 문자열 안의 JS 주석·console.log — 화면에 나오지 않음
  'lib/widgets/maps/kakao_map_widget.dart': 1,
};

const Set<String> _logCallees = {'debugPrint', 'print', 'log', 'assert', 'debugPrintStack'};

/// Dart 소스에서 (로그·주석 밖) 문자열 리터럴 본문을 돌려준다. 보간 `${…}` 안의 문자열도 따로 센다.
List<({int line, String text})> userStringLiterals(String src) {
  final out = <({int line, String text})>[];
  final logStack = <bool>[]; // 괄호마다 '로그 호출 안' 여부
  bool inLog() => logStack.isNotEmpty && logStack.last;
  var i = 0;
  var line = 1;
  final n = src.length;

  String prevIdent(int pos) {
    var j = pos - 1;
    while (j >= 0 && (src[j] == ' ' || src[j] == '\n' || src[j] == '\r' || src[j] == '\t')) {
      j--;
    }
    final end = j + 1;
    while (j >= 0 && RegExp(r'[A-Za-z0-9_$]').hasMatch(src[j])) {
      j--;
    }
    final ident = src.substring(j + 1, end);
    // AppLogger.xxx( · developer.log( · logger.xxx(
    var k = j;
    if (k >= 0 && src[k] == '.') {
      final e2 = k;
      k--;
      while (k >= 0 && RegExp(r'[A-Za-z0-9_$]').hasMatch(src[k])) {
        k--;
      }
      final owner = src.substring(k + 1, e2);
      if (owner == 'AppLogger' || owner == 'developer' || owner == 'logger' || owner == '_logger') {
        return 'log';
      }
    }
    return ident;
  }

  // 문자열 하나를 읽는다. 반환: 끝 다음 위치.
  int readString(int start, bool record) {
    var p = start;
    var raw = false;
    if (src[p] == 'r') {
      raw = true;
      p++;
    }
    final q = src[p];
    final triple = p + 2 < n && src[p + 1] == q && src[p + 2] == q;
    final startLine = line;
    p += triple ? 3 : 1;
    final buf = StringBuffer();
    while (p < n) {
      final c = src[p];
      if (triple) {
        if (c == q && p + 2 < n && src[p + 1] == q && src[p + 2] == q) {
          p += 3;
          break;
        }
      } else if (c == q) {
        p++;
        break;
      }
      if (c == '\n') line++;
      if (!raw && c == r'\') {
        buf.write(src.substring(p, (p + 2).clamp(0, n)));
        p += 2;
        continue;
      }
      if (!raw && c == r'$' && p + 1 < n && src[p + 1] == '{') {
        // 보간 — 안의 코드(중첩 문자열 포함)를 건너뛰며 중첩 문자열도 기록
        p += 2;
        var depth = 1;
        while (p < n && depth > 0) {
          final d = src[p];
          if (d == '{') depth++;
          if (d == '}') depth--;
          if (d == '\n') line++;
          if (depth == 0) {
            p++;
            break;
          }
          if (d == "'" || d == '"') {
            p = readString(p, record);
            continue;
          }
          p++;
        }
        buf.write(r'${}');
        continue;
      }
      buf.write(c);
      p++;
    }
    if (record) out.add((line: startLine, text: buf.toString()));
    return p;
  }

  while (i < n) {
    final c = src[i];
    if (c == '\n') {
      line++;
      i++;
      continue;
    }
    if (c == '/' && i + 1 < n && src[i + 1] == '/') {
      while (i < n && src[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '/' && i + 1 < n && src[i + 1] == '*') {
      i += 2;
      while (i + 1 < n && !(src[i] == '*' && src[i + 1] == '/')) {
        if (src[i] == '\n') line++;
        i++;
      }
      i += 2;
      continue;
    }
    if (c == 'r' && i + 1 < n && (src[i + 1] == "'" || src[i + 1] == '"') &&
        (i == 0 || !RegExp(r'[A-Za-z0-9_$]').hasMatch(src[i - 1]))) {
      i = readString(i, !inLog());
      continue;
    }
    if (c == "'" || c == '"') {
      i = readString(i, !inLog());
      continue;
    }
    if (c == '(') {
      final id = prevIdent(i);
      logStack.add(inLog() || _logCallees.contains(id));
      i++;
      continue;
    }
    if (c == ')') {
      if (logStack.isNotEmpty) logStack.removeLast();
      i++;
      continue;
    }
    i++;
  }
  return out;
}

void main() {
  test('NOTI1-E01 화면 문구에 이모지 0 (데이터 파일은 정확한 개수만)', () {
    final hits = <String, List<String>>{};
    var scanned = 0;
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll(r'\', '/');
      if (path.startsWith('lib/api/generated/')) continue;
      for (final s in userStringLiterals(f.readAsStringSync())) {
        scanned++;
        if (hasEmoji(s.text)) {
          hits.putIfAbsent(path, () => []).add('${s.line}: ${s.text}');
        }
      }
    }
    expect(scanned, greaterThan(20000), reason: '스캐너가 문자열을 거의 못 읽었다 — 검사 무효');
    final problems = <String>[];
    for (final e in hits.entries) {
      final allowed = _dataEmojiAllowlist[e.key];
      if (allowed == null) {
        problems.add('${e.key} — 허용 목록에 없음\n  ${e.value.join('\n  ')}');
      } else if (allowed != e.value.length) {
        problems.add('${e.key} — 허용 $allowed · 실제 ${e.value.length}\n  ${e.value.join('\n  ')}');
      }
    }
    for (final k in _dataEmojiAllowlist.keys) {
      if (!hits.containsKey(k)) problems.add('$k — 허용 목록이 낡았다(실제 0) · 표에서 지운다');
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('NOTI1-E02 스캐너 음성 시험 — 화면 문구는 잡고, 로그·주석은 세지 않는다', () {
    const src = '''
// '📅 주석'
final a = Text('📅 당일 출퇴근 관리');
final b = '근무 \${x ? "⏰" : ""}';
void f() {
  debugPrint(
    '✅ 로그 \${y}');
  AppLogger.info('🚨 로그');
  final c = r'raw ⭐';
}
''';
    final lits = userStringLiterals(src).where((s) => hasEmoji(s.text)).map((s) => s.text).toList();
    expect(lits.length, 3, reason: lits.join(' | ')); // Text · 보간 안 "⏰" · raw (바깥 '근무 ${}' 는 이모지 없음)
    expect(lits.any((t) => t.contains('로그')), isFalse);
    expect(lits.any((t) => t.contains('주석')), isFalse);
    expect(hasEmoji('출근 → 퇴근 · ★ ☆ ✓'), isFalse);
  });
}
