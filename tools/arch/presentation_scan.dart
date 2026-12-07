// [A7 표시 공통 · 2026-12-03] 앱 표시 스캐너 — 전수 목록(tools/arch/gen_presentation_inventory.dart)과
//   구조 시험(test/arch/presentation_guard_test.dart)이 **같은 판정**을 쓰도록 한 곳에 둔다.
//
//   구조 시험 규칙(lib/presentation/ · lib/theme/ 밖에서 — 주석 제외):
//     status_branch — 업무 상태 값(지원·근태·급여·계약·공고·초대·서류·요청 등)으로 갈라
//                     문구(한글 문자열)·색(AppColors/Colors/Color)·아이콘(Icons)을 내는 줄.
//                     꼴: `case <상태>` · `<상태> =>` · `== <상태>`/`!= <상태>` · 맵 키 `<상태>: …`.
//                     그 갈래가 다스리는 범위(case 본문 · 화살표 끝 · if/삼항 문장 끝 · 맵 한 항목)에
//                     한글 문자열·색·아이콘이 있을 때만 센다(값 변환·판정만 하는 갈래는 세지 않음). 줄 단위.
//     hard_color    — `Color(0x…)` · `Color.fromARGB/fromRGBO(` · `Colors.<이름>`(`Colors.transparent` 제외). 개수 단위.
//     money_format  — 금액을 직접 만드는 줄: `NumberFormat` · 천 단위 정규식 `(\d{1,3})(?=(\d{3})+` ·
//                     `_commaRe` 같은 천 단위 정규식 사용 · 문자열 보간 바로 뒤 `원`(`'${…}원'` · `'$x원'`). 줄 단위.
//     digits_format — 전화·사업자번호를 손으로 자르는 줄(`substring(0, 3)}-` 꼴). 줄 단위.
//   로그·예외 문장(debugPrint · print · throw · Exception( …) 안은 표시가 아니라서 세지 않는다.
//   허용 표식: 줄 또는 바로 윗줄 주석 `presentation-ok: <사유>`(세지 않음).
//   제외 파일: lib/presentation/(표시의 집) · lib/theme/(색 토큰의 집).
//   이 파일은 dart:core 와 error_scan.dart(주석·문자열 가리기)만 쓴다.
import 'error_scan.dart' show maskSource, stripCommentsOnly;

const presentationGuardRules = ['status_branch', 'hard_color', 'money_format', 'digits_format'];

bool presentationHome(String path) => path.startsWith('lib/presentation/') || path.startsWith('lib/theme/');

// ───────────────────────────── 상태 토큰 ─────────────────────────────

/// enum·상수 참조 → 도메인.
final _enumTokens = <RegExp, String>{
  RegExp(r'\bAppStatus\s*\.\s*(approved|autoApproved)\b'): 'resign',
  RegExp(r'\bAppStatus\s*\.\s*(pending|contractPending|confirmed|rejected|canceled|autoCanceled|invited|expired)\b'):
      'application',
  RegExp(r'\bConstants\s*\.\s*status(Pending|Confirmed|Rejected|Canceled)\b'): 'application',
  RegExp(r'\bTOStatus\s*\.\s*(active|closed|full|expired|scheduled|draft)\b'): 'posting',
  RegExp(r'\bSlotDisplayStatus\s*\.\s*(\w+)'): 'posting',
  RegExp(r'\bAttendanceModel\s*\.\s*status(Present|Late|EarlyLeave|Absent|NoShow|MissedCheckout|Unconfirmed)\b'):
      'attendance',
  RegExp(r'\bAttendanceModel\s*\.\s*wage(Pending|Calculated|Confirmed|Transferred)\b'): 'wage',
  RegExp(r'\bContractStatus\s*\.\s*(pendingEmployer|pendingWorker|completed|voided)\b'): 'contract',
  RegExp(r'\bInvitationStatus\s*\.\s*(pending|accepted|rejected|cancelled)\b'): 'invitation',
  RegExp(r'\bIdCardAccessStatus\s*\.\s*(pending|approved|rejected|expired|revoked)\b'): 'id_access',
  RegExp(r'\bRequestStatus\s*\.\s*(PENDING|APPROVED|REJECTED|CANCELED)\b'): 'schedule_request',
  RegExp(r'\bReassignmentStatus\s*\.\s*(\w+)'): 'reassignment',
  RegExp(r'\bInterimSettlementRequestModel\s*\.\s*status(\w+)'): 'interim',
  RegExp(r'\bPaymentChangeRequestModel\s*\.\s*status(\w+)'): 'payment_change',
  RegExp(r'\bIdMissingKind\s*\.\s*(\w+)'): 'document',
  // 화면·위젯이 지원/근태 상태에서 다시 만든 enum(같은 사건의 다른 이름 — 표시 정의처).
  RegExp(r'\b_AttStatus\s*\.\s*(\w+)'): 'attendance',
  RegExp(r'\bWorkApplicationStatus\s*\.\s*(\w+)'): 'application',
};

/// 모델 파일 안에서 접두어 없이 쓰는 상수(같은 클래스 안).
final _bareTokens = <String, Map<RegExp, String>>{
  'lib/models/core/attendance_model.dart': {
    RegExp(r'(?<![\w.$])status(Present|Late|EarlyLeave|Absent|NoShow|MissedCheckout|Unconfirmed)\b'): 'attendance',
    RegExp(r'(?<![\w.$])wage(Pending|Calculated|Confirmed|Transferred)\b'): 'wage',
  },
};

/// 따옴표 문자열 상태 값(대소문자 그대로) → 기본 도메인(주어로 다시 정함).
const _rawUpper = {
  'PENDING', 'CONTRACT_PENDING', 'CONFIRMED', 'REJECTED', 'CANCELED', 'AUTO_CANCELED', 'INVITED', 'EXPIRED', //
  'APPROVED', 'AUTO_APPROVED', 'PROCESSED', 'ACTIVE', 'CLOSED', 'FULL', 'SCHEDULED', 'DRAFT', //
  'PROPOSED', 'ACCEPTED', 'DECLINED', 'SUPERSEDED', 'NO_SHOW',
};
const _rawLower = {
  'present', 'late', 'early_leave', 'absent', 'missed_checkout', 'attendance_unconfirmed', //
  'pending', 'calculated', 'confirmed', 'transferred', //
  'pending_employer', 'pending_worker', 'completed', 'voided', //
  'accepted', 'rejected', 'cancelled', 'canceled', 'approved', 'expired', 'revoked',
};
final _rawTok = RegExp(r"""(?<![\w$])['"]([A-Za-z_]+)['"]""");

String _canon(String domain, String v) {
  // 상수 이름 → 저장 값 모양으로(전수 목록의 상태 열을 한 벌로).
  const m = {
    'contractPending': 'CONTRACT_PENDING', 'autoCanceled': 'AUTO_CANCELED', 'autoApproved': 'AUTO_APPROVED',
    'pendingEmployer': 'pending_employer', 'pendingWorker': 'pending_worker',
    'EarlyLeave': 'early_leave', 'NoShow': 'NO_SHOW', 'noShow': 'NO_SHOW', 'MissedCheckout': 'missed_checkout',
    'Unconfirmed': 'attendance_unconfirmed', 'notCheckedIn': 'not_checked_in', 'checkedOut': 'checked_out',
  };
  final c = m[v] ?? v;
  String snake(String s) => s.replaceAllMapped(RegExp(r'(?<=[a-z])([A-Z])'), (x) => '_${x[1]}');
  switch (domain) {
    case 'application':
    case 'resign':
    case 'interim':
    case 'payment_change':
    case 'schedule_request':
      return snake(c).toUpperCase();
    case 'posting':
      // TOStatus 는 저장 값(대문자) · SlotDisplayStatus 는 화면 판정(slot: 접두).
      return RegExp(r'^[a-z]').hasMatch(c) && !const {'active', 'closed', 'full', 'expired', 'scheduled', 'draft'}.contains(c)
          ? 'slot:$c'
          : (c == 'recruiting' ? 'slot:$c' : c.toUpperCase());
    case 'attendance':
    case 'wage':
      return c == 'NO_SHOW' ? c : snake(c).toLowerCase();
    default:
      return c;
  }
}

String _domainOfRaw(String v, String subject) {
  final s = subject.toLowerCase();
  bool has(String re) => RegExp(re).hasMatch(s);
  const att = {'present', 'late', 'early_leave', 'absent', 'missed_checkout', 'attendance_unconfirmed', 'NO_SHOW'};
  if (att.contains(v)) return 'attendance';
  const con = {'pending_employer', 'pending_worker', 'voided'};
  if (con.contains(v)) return 'contract';
  if (v == 'completed') return 'contract'; // 앱에서 'completed' 는 계약 상태뿐(전수 확인)
  if (has(r'resign|termination')) return 'resign';
  if (has(r'interim|settlement')) return 'interim';
  if (has(r'paymentchange|payment_change|changerequest')) return 'payment_change';
  if (has(r'renewal|reassign|proposal')) return 'reassignment';
  if (has(r'idcard|id_card|access')) return 'id_access';
  if (v == v.toLowerCase()) {
    if (has(r'invit')) return 'invitation';
    if (has('wage') || v == 'calculated' || v == 'transferred') return 'wage';
    return 'misc';
  }
  const posting = {'ACTIVE', 'CLOSED', 'FULL', 'SCHEDULED', 'DRAFT'};
  if (posting.contains(v)) return 'posting';
  if (v == 'EXPIRED' && has(r'\bto\b|tostatus|posting|slot')) return 'posting';
  const reas = {'PROPOSED', 'ACCEPTED', 'DECLINED', 'SUPERSEDED'};
  if (reas.contains(v)) return 'reassignment';
  if (has(r'request') && !has('application|app\\b')) return 'schedule_request';
  if (v == 'APPROVED' || v == 'AUTO_APPROVED' || v == 'PROCESSED') return 'misc';
  return 'application';
}

// ───────────────────────────── 표시 토큰 ─────────────────────────────

final _hangulStr = RegExp(r"""(['"])((?:(?!\1).)*[가-힣](?:(?!\1).)*)\1""");
final _colorTok = RegExp(r'\bAppColors\s*\.\s*\w+|\bColors\s*\.\s*\w+|\bColor\s*\(\s*0x[0-9A-Fa-f]+|\bStatusBadge\s*\.\s*\w+');
final _iconTok = RegExp(r'\bIcons\s*\.\s*\w+');

final _hardColor = RegExp(r'\bColor\s*\(\s*0x|\bColor\s*\.\s*from(?:ARGB|RGBO)\s*\(|\bColors\s*\.\s*(?!transparent\b)[a-z]\w*');
final _numberFormat = RegExp(r'\bNumberFormat\b');
final _commaRegex = RegExp(r'\(\\d\{1,3\}\)\(\?=\(\\d\{3\}\)\+');
final _wonSuffix = RegExp(r'(?:\$\{[^{}]*\}|\$[A-Za-z_]\w*|^\s*\)\})\s*원');
final _commaUse = RegExp(r'\b_?commaRe\b|\b_?[Cc]ommaRegExp\b');
final _digitsFmt = RegExp(r'substring\s*\(\s*0\s*,\s*[23]\s*\)\s*\}-');
final _okMark = RegExp(r'presentation-ok:');

// 로그·예외 문장(문구가 있어도 화면 표시가 아니다) — 시작 위치부터 괄호 짝(없으면 `;`)까지.
final _quietStart = RegExp(r'\b(?:debugPrint|print|PerfLog\s*\.\s*\w+|developer\s*\.\s*log|log\w*\s*\.\s*[diwe])\s*\(|'
    r'\bthrow\b|\b(?:Exception|StateError|ArgumentError|UnsupportedError|AssertionError|FormatException)\s*\(');

// 상태 갈래의 표시 범위에서만 더 비우는 것: 토스트·스낵바(행동 결과 안내 — 상태 표시가 아니다 · 오류 문구는 A4).
final _toastStart = RegExp(r'\b(?:ToastHelper\s*\.\s*\w+|showSnackBar|SnackBar)\s*\(');

/// 로그·예외 문장에 속한 줄(0부터).
Set<int> quietLines(List<String> masked, {bool toasts = false}) {
  final out = <int>{};
  var depth = 0;
  var open = false;
  var throwOnly = false;
  for (var i = 0; i < masked.length; i++) {
    final l = masked[i];
    var j = 0;
    if (!open) {
      final m = _quietStart.firstMatch(l) ?? (toasts ? _toastStart.firstMatch(l) : null);
      if (m == null) continue;
      open = true;
      throwOnly = m.group(0)!.startsWith('throw');
      depth = 0;
      j = m.start;
    }
    out.add(i);
    for (; j < l.length; j++) {
      final c = l[j];
      if (c == '(') depth++;
      if (c == ')') depth--;
      if ((c == ';' && depth <= 0) || (!throwOnly && c == ')' && depth == 0)) {
        open = false;
        break;
      }
    }
  }
  return out;
}

final _caseRe = RegExp(r'^\s*case\b');
final _defaultRe = RegExp(r'^\s*default\s*:');
final _switchRe = RegExp(r'\bswitch\s*\(([^)]*)\)');

/// 상태 갈래 한 곳.
class StatusSite {
  StatusSite(this.path, this.line, this.domain, this.status, this.form, this.labels, this.colors, this.icons, this.text);
  final String path;
  final int line;
  final String domain;
  final String status;

  /// case · arrow · eq · map
  final String form;
  final List<String> labels;
  final List<String> colors;
  final List<String> icons;
  final String text;
  bool get presents => labels.isNotEmpty || colors.isNotEmpty || icons.isNotEmpty;
}

/// 한 줄에서 상태 토큰(도메인·상태·위치)을 찾는다. [code] 는 문자열 내용이 남은 주석 제거 줄, [masked] 는 문자열을 가린 줄.
List<({String domain, String status, int start, int end})> _tokens(String path, String code, String masked, String subject) {
  final out = <({String domain, String status, int start, int end})>[];
  for (final e in {..._enumTokens, ...?_bareTokens[path]}.entries) {
    for (final m in e.key.allMatches(masked)) {
      out.add((domain: e.value, status: _canon(e.value, m.group(1)!), start: m.start, end: m.end));
    }
  }
  for (final m in _rawTok.allMatches(code)) {
    final v = m.group(1)!;
    if (!_rawUpper.contains(v) && !_rawLower.contains(v)) continue;
    // 문자열 보간·다른 문자열 안의 일부가 아니라 그 자체가 문자열 하나여야 한다(따옴표가 코드 위치).
    //   글자 비교는 codeUnitAt 로(한 글자 String 비교는 VM 최적화 코드에서 줄 표현에 따라 틀림 — error_scan 참고).
    if (masked.codeUnitAt(m.start) != code.codeUnitAt(m.start)) continue;
    final d = _domainOfRaw(v, subject);
    out.add((domain: d, status: v, start: m.start, end: m.end));
  }
  return out;
}

/// 파일 하나의 상태 갈래(목록 + 구조 시험 공용). 표시하지 않는 갈래도 돌려준다(presents 로 거른다).
List<StatusSite> scanStatusSites(String path, String src) {
  final out = <StatusSite>[];
  final masked = maskSource(src).split('\n');
  final quiet = quietLines(masked, toasts: true);
  final code0 = stripCommentsOnly(src).split('\n');
  // 토큰 찾기는 원래 줄 · 표시 범위는 로그·예외 문장을 비운 줄.
  final code = [for (var k = 0; k < code0.length; k++) quiet.contains(k) ? masked[k] : code0[k]];
  final raw = src.split('\n');
  String lastSwitch = '';
  for (var i = 0; i < code.length; i++) {
    final c = code[i];
    final mk = masked[i];
    final sw = _switchRe.firstMatch(c);
    if (sw != null) lastSwitch = sw.group(1)!;
    if (!_hasAnyToken(path, c, mk)) continue;
    final prev = [for (var k = i - 3; k < i; k++) if (k >= 0) code[k]].join(' ');
    final toks = _tokens(path, c, mk, '${path.split('/').last} $lastSwitch $prev $c');
    if (toks.isEmpty) continue;
    final seen = <String>{};
    for (final t in toks) {
      final form = _formOf(mk, t.start, t.end);
      if (form == null) continue;
      final key = '${t.domain}|${t.status}|$form';
      if (!seen.add(key)) continue;
      // [12-07 U4 · 장부 C4] `final isX = <상태> == …;` 처럼 비교를 bool 변수에 담고 아래에서 `isX ? '문구' : …` 로
      //   이름·색을 정하는 꼴 — 비교 줄 범위에는 표시가 없어 예전엔 못 잡았다(홈 최근 행 '기타' 사례).
      //   같은 블록 아래 40줄 안의 그 변수 삼항 줄을 갈래 범위로 본다(줄 번호 = 삼항 줄).
      if (form == 'eq') {
        final asg = _boolAssignRe.firstMatch(code[i]);
        if (asg != null) {
          final name = asg.group(1)!;
          final use = RegExp(r'(?<![\w.$])' + RegExp.escape(name) + r'\s*\?(?!\?|\.)');
          for (var k = i + 1; k < code.length && k <= i + 40; k++) {
            if (!use.hasMatch(masked[k])) continue;
            final line = code[k];
            final strs = [for (final m in _hangulStr.allMatches(line)) m.group(2)!];
            final cols = [for (final m in _colorTok.allMatches(line)) m.group(0)!.replaceAll(RegExp(r'\s'), '')];
            final icons = [for (final m in _iconTok.allMatches(line)) m.group(0)!.replaceAll(RegExp(r'\s'), '')];
            if (strs.isEmpty && cols.isEmpty && icons.isEmpty) continue;
            if (!seen.add('${t.domain}|${t.status}|bool_ternary|$k')) continue;
            out.add(StatusSite(path, k + 1, t.domain, t.status, 'bool_ternary', strs, cols, icons, raw[k].trim()));
          }
        }
      }
      final region = _region(form, code, masked, i, t.end);
      out.add(StatusSite(
        path,
        i + 1,
        t.domain,
        t.status,
        form,
        [for (final m in _hangulStr.allMatches(region)) m.group(2)!],
        [for (final m in _colorTok.allMatches(region)) m.group(0)!.replaceAll(RegExp(r'\s'), '')],
        [for (final m in _iconTok.allMatches(region)) m.group(0)!.replaceAll(RegExp(r'\s'), '')],
        raw[i].trim(),
      ));
    }
  }
  return out;
}

/// `final|var|bool <이름> = …` 대입 줄(비교를 bool 변수에 담는 꼴).
final _boolAssignRe = RegExp(r'^\s*(?:final\s+(?:bool\s+)?|var\s+|bool\s+)([A-Za-z_]\w*)\s*=(?!=)');

bool _hasAnyToken(String path, String c, String mk) =>
    _rawTok.hasMatch(c) || _enumTokens.keys.any((r) => r.hasMatch(mk)) || (_bareTokens[path]?.keys.any((r) => r.hasMatch(mk)) ?? false);

/// 토큰이 갈래를 만드는 자리인가 — case · 화살표 · 같음 비교 · 맵 키.
String? _formOf(String mk, int s, int e) {
  final before = mk.substring(0, s);
  final after = mk.substring(e);
  if (RegExp(r'^\s*case\b').hasMatch(before) || RegExp(r'(?:\|\||case)\s*$').hasMatch(before) && _caseRe.hasMatch(mk)) {
    return 'case';
  }
  if (RegExp(r'^\s*(?:\|\|\s*\S+\s*)*=>').hasMatch(after) || RegExp(r'^\s*\|\|.*=>').hasMatch(after)) return 'arrow';
  if (RegExp(r'[!=]=\s*$').hasMatch(before) || RegExp(r'^\s*[!=]=').hasMatch(after)) return 'eq';
  if (RegExp(r'^\s*:').hasMatch(after) && !RegExp(r'\?[^:]*$').hasMatch(before)) return 'map';
  return null;
}

/// 갈래가 다스리는 범위의 원문(주석 제거 · 문자열 유지).
String _region(String form, List<String> code, List<String> masked, int i, int tokEnd) {
  final b = StringBuffer();
  switch (form) {
    case 'case':
      b.writeln(code[i].substring(tokEnd.clamp(0, code[i].length)));
      for (var k = i + 1; k < code.length && k <= i + 10; k++) {
        if (_caseRe.hasMatch(masked[k]) || _defaultRe.hasMatch(masked[k]) || RegExp(r'^\s*\}').hasMatch(masked[k])) break;
        b.writeln(code[k]);
      }
    case 'arrow':
    case 'eq':
      final rest = code[i].substring(tokEnd.clamp(0, code[i].length));
      b.writeln(rest);
      final restMk = masked[i].substring(tokEnd.clamp(0, masked[i].length));
      if (form == 'arrow' && RegExp(r'[,;]\s*$').hasMatch(restMk)) break;
      if (form == 'eq' && RegExp(r';\s*$').hasMatch(restMk)) break;
      final block = RegExp(r'\{\s*$').hasMatch(restMk);
      for (var k = i + 1; k < code.length && k <= i + (block ? 3 : 4); k++) {
        if (block && RegExp(r'^\s*\}').hasMatch(masked[k])) break;
        b.writeln(code[k]);
        if (!block && RegExp(r'[;]\s*$').hasMatch(masked[k])) break;
        if (form == 'arrow' && RegExp(r',\s*$').hasMatch(masked[k])) break;
      }
    case 'map':
      final rest = code[i].substring(tokEnd.clamp(0, code[i].length));
      b.writeln(rest.split(RegExp(r''',\s*(?=['"A-Z])''')).first);
      if (RegExp(r'[(\[]\s*$').hasMatch(masked[i])) {
        for (var k = i + 1; k < code.length && k <= i + 3; k++) {
          b.writeln(code[k]);
          if (RegExp(r'^\s*[)\]]').hasMatch(masked[k])) break;
        }
      }
  }
  return b.toString();
}

/// 금액·색 지점(목록용).
class PlainSite {
  PlainSite(this.path, this.line, this.kind, this.token, this.text);
  final String path;
  final int line;

  /// hard_color · money_format
  final String kind;
  final String token;
  final String text;
}

List<PlainSite> scanPlainSites(String path, String src) {
  final out = <PlainSite>[];
  final code = stripCommentsOnly(src).split('\n');
  final masked = maskSource(src).split('\n');
  final raw = src.split('\n');
  final quiet = quietLines(masked);
  for (var i = 0; i < code.length; i++) {
    for (final m in _hardColor.allMatches(masked[i])) {
      out.add(PlainSite(path, i + 1, 'hard_color', m.group(0)!.replaceAll(RegExp(r'\s'), ''), raw[i].trim()));
    }
    if (quiet.contains(i)) continue;
    final money = _numberFormat.firstMatch(masked[i]) ??
        _commaRegex.firstMatch(code[i]) ??
        _commaUse.firstMatch(code[i]) ??
        _wonSuffix.firstMatch(code[i]);
    if (money != null) out.add(PlainSite(path, i + 1, 'money_format', money.group(0)!, raw[i].trim()));
    final digits = _digitsFmt.firstMatch(code[i]);
    if (digits != null) out.add(PlainSite(path, i + 1, 'digits_format', digits.group(0)!, raw[i].trim()));
  }
  return out;
}

bool _okAt(List<String> raw, int line1) {
  final i = line1 - 1;
  return _okMark.hasMatch(raw[i]) || (i > 0 && _okMark.hasMatch(raw[i - 1]));
}

/// 구조 시험 규칙별 개수(status_branch·money_format = 줄 · hard_color = 개수). 표시의 집은 0.
Map<String, int> presentationRuleCounts(String path, String src) {
  if (presentationHome(path)) return const {};
  final raw = src.split('\n');
  final out = <String, int>{};
  final branchLines = <int>{
    for (final s in scanStatusSites(path, src))
      if (s.presents && s.domain != 'misc' && !_okAt(raw, s.line)) s.line,
  };
  if (branchLines.isNotEmpty) out['status_branch'] = branchLines.length;
  final moneyLines = <int>{};
  final digitLines = <int>{};
  var colors = 0;
  for (final p in scanPlainSites(path, src)) {
    if (_okAt(raw, p.line)) continue;
    if (p.kind == 'hard_color') colors++;
    if (p.kind == 'money_format') moneyLines.add(p.line);
    if (p.kind == 'digits_format') digitLines.add(p.line);
  }
  if (colors > 0) out['hard_color'] = colors;
  if (moneyLines.isNotEmpty) out['money_format'] = moneyLines.length;
  if (digitLines.isNotEmpty) out['digits_format'] = digitLines.length;
  return out;
}
