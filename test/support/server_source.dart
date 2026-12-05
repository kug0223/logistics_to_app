// 서버 원문 읽기 공용 도우미 (2026-12-03 A3-분리).
//
// functions/src/index.ts 를 도메인 파일(functions/src/<도메인>/*.ts)로 나눈 뒤에도, 서버 원문을
// 문자열로 검사하던 시험이 '옛 index.ts 한 파일'과 같은 문자열을 읽도록 다시 이어 붙인다.
// 규칙은 functions/test/support/server_source.js 와 같다(같은 문자열을 만든다):
//   - 대상: functions/src 아래 폴더의 *.ts 전부. src 바로 아래 순수 모듈과 index.ts(재수출 목록)는 제외.
//   - import 선언·첫 줄 생성 머리 주석·파일 끝 export 절(from 없음)을 걷어 낸다.
//   - 남은 본문을 최상위 선언 단위(앞 주석·빈 줄 포함)로 자르고, 옛 index.ts 선언 순서
//     (functions/test/support/server_source_order.txt)로 다시 늘어놓는다 — 분리 직후 옛 본문과 글자까지 같다.
//   - 맨 앞에 합친 import 머리(분리 파일끼리 import 제외 · 순수 모듈은 "./모듈").
//   - [R1-T2 · J46] 폴더로 옮긴 순수 모듈(_pureInFolder · auth/auth_kakao 등)도 순수 모듈 — 이어 붙이지 않고
//     import 는 src 기준 "./auth/이름".
// 검사 의미(찾는 꼴·기대값)는 각 시험 쪽 그대로다.
import 'dart:io';

import 'app_source.dart';

const String kServerIndexPath = 'functions/src/index.ts';
const String kServerLibIndexPath = 'functions/lib/index.js';
const String _srcDir = 'functions/src';
const String _orderFile = 'functions/test/support/server_source_order.txt';
const String _headMark = '— index.ts 에서 기계적으로 옮긴 파일';
const String _tailMark = '// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언';
final RegExp _declRe = RegExp(
    r'^(?:export\s+)?(?:declare\s+)?(?:async\s+)?(?:function\*?\s+|const\s+|let\s+|var\s+|type\s+|interface\s+|abstract\s+class\s+|class\s+|enum\s+)([A-Za-z_$][\w$]*)');

String? _cache;

/// 폴더 안에 있지만 index.ts 본문이 아니었던 순수 모듈(확장자 없는 src 기준 경로) — J46 이동분.
const Set<String> _pureInFolder = {'auth/auth_kakao', 'auth/auth_adapters', 'auth/signup_core'};

List<String> _filesUnder(String dir, String ext) {
  final out = <String>[];
  for (final e in Directory(dir).listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith(ext)) continue;
    final rel = e.path.replaceAll('\\', '/').substring(dir.length + 1);
    if (rel.contains('/') && !_pureInFolder.contains(rel.substring(0, rel.length - ext.length))) out.add(rel);
  }
  out.sort();
  return out;
}

/// functions/src 아래 폴더의 .ts 파일(상대 경로 · '/' · 사전순).
List<String> serverSourceFiles() => _filesUnder(_srcDir, '.ts');

String? _normalizeSpec(String rel, String spec) {
  if (!spec.startsWith('.')) return spec;
  final parts = rel.split('/')..removeLast();
  for (final seg in spec.split('/')) {
    if (seg == '.' || seg.isEmpty) continue;
    if (seg == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(seg);
    }
  }
  if (parts.length > 1 && !_pureInFolder.contains(parts.join('/'))) return null;
  return './${parts.join('/')}';
}

class _Mod {
  final List<String> named = [];
  String? ns;
  bool nsType = false;
}

final RegExp _importEnd = RegExp(r'from\s+"[^"]+";\s*$');
final RegExp _importStmt = RegExp(r'^import\s+(type\s+)?([\s\S]*?)\s+from\s+"([^"]+)";\s*$');

// [R2-T2] 분리 파일끼리 import 는 걷어 내므로 `X as Y` 별칭은 이름이 사라진다 → 머리 뒤에 `const Y = X;` 로 남긴다(JS 도우미와 같다).
void _addSplitAlias(Map<String, String> aliases, String typeKw, String clause) {
  final c = clause.trim();
  if (typeKw.isNotEmpty || c.startsWith('*')) return;
  for (final p in c.replaceFirst(RegExp(r'^\{'), '').replaceFirst(RegExp(r'\}$'), '').split(',')) {
    final a = RegExp(r'^([A-Za-z_$][\w$]*) as ([A-Za-z_$][\w$]*)$')
        .firstMatch(p.trim().replaceAll(RegExp(r'\s+'), ' '));
    if (a != null) aliases.putIfAbsent(a.group(2)!, () => a.group(1)!);
  }
}

List<String> _bodyLines(String rel, String text, Map<String, _Mod> mods, Map<String, String> aliases) {
  final lines = text.split('\n');
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (i == 0 && l.startsWith('// ') && l.contains(_headMark)) continue;
    if (l.startsWith(_tailMark)) continue;
    if (RegExp(r'^import\s').hasMatch(l)) {
      var j = i;
      var stmt = l;
      while (!_importEnd.hasMatch(stmt) && j + 1 < lines.length) {
        j++;
        stmt += '\n${lines[j]}';
      }
      final m = _importStmt.firstMatch(stmt);
      if (m != null) {
        final n = _normalizeSpec(rel, m.group(3)!);
        if (n != null) {
          _addImport(mods, m.group(1) ?? '', m.group(2)!, n);
        } else {
          _addSplitAlias(aliases, m.group(1) ?? '', m.group(2)!);
        }
        i = j;
        continue;
      }
    }
    if (RegExp(r'^export\s*\{').hasMatch(l)) {
      var j = i;
      while (j < lines.length && !lines[j].contains('}')) {
        j++;
      }
      if (j < lines.length &&
          RegExp(r'^\s*\}\s*;\s*$').hasMatch(lines[j].substring(lines[j].indexOf('}')))) {
        i = j;
        continue;
      }
    }
    out.add(l);
  }
  while (out.isNotEmpty && out.last.trim().isEmpty) {
    out.removeLast();
  }
  return out;
}

void _addImport(Map<String, _Mod> mods, String typeKw, String clause, String n) {
  final e = mods.putIfAbsent(n, _Mod.new);
  final c = clause.trim();
  if (c.startsWith('*')) {
    e.ns = c.replaceFirst(RegExp(r'^\*\s+as\s+'), '').trim();
    e.nsType = typeKw.isNotEmpty;
    return;
  }
  final inner = c.replaceFirst(RegExp(r'^\{'), '').replaceFirst(RegExp(r'\}$'), '');
  for (final p in inner.split(',')) {
    final t = p.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (t.isEmpty) continue;
    final item = typeKw.isNotEmpty ? 'type $t' : t;
    if (!e.named.contains(item)) e.named.add(item);
  }
}

class _Chunk {
  _Chunk(this.key, this.text);
  final String key;
  final String text;
}

List<_Chunk> _chunksOf(List<String> lines) {
  final trivia = <bool>[];
  var inBlock = false;
  for (final l in lines) {
    final t = l.trim();
    if (inBlock) {
      trivia.add(true);
      if (t.contains('*/')) inBlock = false;
      continue;
    }
    if (t.isEmpty || t.startsWith('//')) {
      trivia.add(true);
      continue;
    }
    if (t.startsWith('/*')) {
      trivia.add(true);
      if (!t.contains('*/')) inBlock = true;
      continue;
    }
    trivia.add(false);
  }
  final startLine = <int>[];
  final keys = <String>[];
  for (var i = 0; i < lines.length; i++) {
    if (trivia[i]) continue;
    final m = _declRe.firstMatch(lines[i]);
    if (m != null) {
      startLine.add(i);
      keys.add(m.group(1)!);
    } else if (lines[i].startsWith('initializeApp(')) {
      startLine.add(i);
      keys.add('#initializeApp');
    }
  }
  final from = <int>[];
  for (var k = 0; k < startLine.length; k++) {
    var s = startLine[k];
    final floor = k == 0 ? 0 : startLine[k - 1] + 1;
    while (s > floor && trivia[s - 1]) {
      s--;
    }
    from.add(k == 0 ? 0 : s);
  }
  final out = <_Chunk>[];
  for (var k = 0; k < startLine.length; k++) {
    final end = k + 1 < startLine.length ? from[k + 1] : lines.length;
    out.add(_Chunk(keys[k], lines.sublist(from[k], end).join('\n')));
  }
  return out;
}

class _Placed {
  _Placed(this.rank, this.seq, this.text);
  final int rank;
  final int seq;
  final String text;
}

/// 옛 functions/src/index.ts 꼴로 이어 붙인 서버 원문.
String readServerSource() {
  final cached = _cache;
  if (cached != null) return cached;
  final order = <String, int>{};
  final of = File(_orderFile);
  if (of.existsSync()) {
    var i = 0;
    for (final k in of.readAsStringSync().split('\n')) {
      final t = k.trim();
      if (t.isEmpty) continue;
      order[t] = i++;
    }
  }
  final mods = <String, _Mod>{};
  final aliases = <String, String>{};
  final all = <_Placed>[];
  var seq = 0;
  for (final rel in serverSourceFiles()) {
    final lines = _bodyLines(rel, File('$_srcDir/$rel').readAsStringSync(), mods, aliases);
    var prev = -1;
    for (final c in _chunksOf(lines)) {
      final known = order[c.key];
      final idx = known ?? prev;
      if (known != null) prev = known;
      all.add(_Placed(idx, seq++, c.text));
    }
  }
  all.sort((a, b) => a.rank != b.rank ? a.rank.compareTo(b.rank) : a.seq.compareTo(b.seq));
  final head = <String>[];
  mods.forEach((spec, e) {
    if (e.ns != null) head.add('import ${e.nsType ? 'type ' : ''}* as ${e.ns} from "$spec";');
    final named = e.named
        .where((x) => !(x.startsWith('type ') && e.named.contains(x.substring(5))))
        .toList();
    if (named.length == 1) {
      head.add('import {${named.first}} from "$spec";');
    } else if (named.length > 1) {
      head.add('import {\n${named.map((x) => '  $x,').join('\n')}\n} from "$spec";');
    }
  });
  aliases.forEach((y, x) => head.add('const $y = $x;'));
  return _cache = '${head.join('\n')}\n${all.map((c) => c.text).join('\n')}\n';
}

/// 컴파일 산출 중 옛 lib/index.js 에 해당하는 부분 — functions/lib 아래 폴더의 .js 를 경로 사전순으로 이어 붙인다.
String readServerLib() {
  const dir = 'functions/lib';
  return _filesUnder(dir, '.js').map((r) => File('$dir/$r').readAsStringSync()).join('\n');
}

/// R1 에서 part 로 나눈 화면(본 파일) — 원문 고정 시험이 나누기 전과 같은 한 화면 원문을 읽게 part 까지 이어 읽는다.
/// (원래부터 part 였던 firestore_service.dart 는 넣지 않는다 — 그 시험들은 본 파일만 보던 뜻 그대로.)
const Set<String> _r1SplitHosts = {
  'lib/screens/business_admin/business_admin_home_screen.dart',
  'lib/screens/business_admin/business_form_screen.dart',
  'lib/screens/business_admin/dialogs/fixed_worker_management_dialog.dart',
  'lib/screens/business_admin/member_management_screen.dart',
  'lib/screens/business_admin/workforce_management/workforce_operational_view.dart',
  'lib/screens/user/user_home_screen.dart',
  // [R2 · T1 분할] 공고 카드(본 파일 + _menu · _invites · _lines).
  'lib/widgets/admin/cards/admin_to_group_card.dart',
  // [R2 · T2 분할] 알림 화면(본 파일 + _tap · _destinations) · 설정(+ _account · _seal) · 서류 관리(+ _uploads · _tax · _dialogs).
  'lib/screens/common/notification_screen.dart',
  'lib/screens/common/settings_screen.dart',
  'lib/screens/common/document_management_screen.dart',
  // [R2 · T1 분할(T2 가 회차 끝에 목록 등록)] 공고 만들기/고치기 · 공고 화면 · 일자리 탭 · 업무 입력 대화상자 · 근로자 공고 카드.
  'lib/screens/business_admin/to_management/create_to_screen.dart',
  'lib/screens/business_admin/to_management/edit_to_screen.dart',
  'lib/screens/common/job_posting_screen.dart',
  'lib/screens/user/tabs/user_job_tab.dart',
  'lib/widgets/pickers/create_edit_work_detail_dialog.dart',
  'lib/widgets/user/cards/user_to_card.dart',
  // [R3 · T1 분할(T2 가 넘김 시험과 함께 등록)] 근태 대화상자 · 급여 확정 대화상자 · 근로자 상세 · 급여 개요 · 지급 현황 · 출근 화면 · 급여 상세.
  'lib/screens/business_admin/dialogs/attendance_status_dialog.dart',
  'lib/screens/business_admin/dialogs/wage_confirm_dialog.dart',
  'lib/widgets/dialogs/worker_detail_dialog.dart',
  'lib/screens/business_admin/payroll/payroll_overview_screen.dart',
  'lib/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart',
  'lib/screens/user/attendance_check_screen.dart',
  'lib/widgets/dialogs/wage/wage_detail_dialog.dart',
  // [R4 · T1 분할] 지원 서비스(part 의 형제 part — app_source _splitSiblings) · 지원 화면·대화상자 · 지원 모델(fromMap 본문) · 계약서 서명 화면.
  'lib/services/firestore/application_firestore.dart',
  'lib/screens/business_admin/dialogs/day_applicants_dialog.dart',
  'lib/screens/business_admin/dialogs/work_applicants_dialog.dart',
  'lib/widgets/dialogs/apply/apply_work_dialog.dart',
  'lib/screens/user/my_applications_screen.dart',
  'lib/models/core/application_model.dart',
  'lib/screens/contract/contract_sign_screen.dart',
  // [R4 · T2 분할] 근로자 일정 화면(본 파일 + _sections).
  'lib/screens/user/my_schedule_screen.dart',
  // [R5 · T1 분할] 사용자 공급자(본 파일 + _session) · 외국인등록증 OCR(본 파일 + _parse).
  'lib/providers/user_provider.dart',
  'lib/services/foreign_id_ocr_service.dart',
};

/// 경로를 받아 읽는다 — 옛 index.ts 경로면 이어 붙인 서버 원문, 옛 lib/index.js 면 이어 붙인 산출,
/// R1 에서 나눈 화면이면 본 파일 + part 파일(readAppSource), 그 밖은 파일 그대로.
String readRepoSource(String path) {
  final p = path.replaceAll('\\', '/');
  if (p == kServerIndexPath || p.endsWith('/$kServerIndexPath')) return readServerSource();
  if (p == kServerLibIndexPath || p.endsWith('/$kServerLibIndexPath')) return readServerLib();
  if (_r1SplitHosts.any((h) => p == h || p.endsWith('/$h'))) return readAppSource(path);
  return File(path).readAsStringSync();
}
