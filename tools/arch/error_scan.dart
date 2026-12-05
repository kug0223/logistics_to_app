// [A4 ERR · 2026-12-03] 앱 catch 분류기 — 전수 목록(tools/arch/gen_error_inventory.dart)과
//   구조 시험(test/arch/error_handling_guard_test.dart)이 **같은 판정**을 쓰도록 한 곳에 둔다.
//
//   분류(catch 절 하나마다 하나):
//     a  오류를 빈 값/0/false/null/빈 목록으로 바꿔 '없음'처럼 보이게 함(결함)
//          return_empty  — 읽기 함수가 catch 에서 빈 값을 돌려줌
//          assign_empty  — catch 에서 화면 자료를 빈 값으로 덮음(오류 표시 없음)
//          fallthrough   — catch 는 로그만, try 뒤 `return <기본값>` 으로 흘러 빈 값을 돌려줌
//          silent_load   — 화면의 불러오기가 catch 에서 로그만(로딩만 끔) → 빈 화면 = '없음'
//          handler_empty — `.catchError(...)`/`onError:` 처리기가 빈 값을 돌려줌
//     b  사용자에게 오류 표시(토스트·스낵바·대화상자·화면 오류 상태)
//     c  안전 — 재던짐 · 종류를 보존한 결과형 · 쓰기 실패 신호 · 동기 파싱 대체(tryFromMap 꼴) · 다른 대체 경로
//     d  로그만/무시(백그라운드 · 로컬 캐시 · 기기 기능)
//
//   오탐 줄이기(CLAUDE.md '잘못 탐지되기 쉬운 패턴'):
//     · try 안에 await/then 이 없으면(동기 파싱·계산) a 로 보지 않는다 — tryFromMap + whereType 꼴은 안전.
//     · 재던짐·Future.wait 바깥 catch 의 토스트(전체 롤백)는 각각 c · b — 빈 값으로 보지 않는다.
//     · 쓰기 동사 함수의 `return false/null` 은 '실패 신호'(c) — 호출부가 실패를 안다. 읽기 함수만 a.
//     · try 가 로컬 기능만 부르면(SharedPreferences · 위치 · 파일 · 알림 토큰 등) d.
//   이 파일은 dart:core 만 쓴다(시험·도구 공용).

class CatchSite {
  CatchSite({
    required this.path,
    required this.line,
    required this.form,
    required this.onType,
    required this.category,
    required this.sub,
    required this.function,
    required this.returnType,
    required this.evidence,
  });

  final String path;
  final int line;

  /// catch · on · catchError · onError
  final String form;
  final String onType;
  final String category;
  final String sub;
  final String function;
  final String returnType;

  /// 판정 근거 한 줄(정리한 catch 본문 앞부분 등).
  final String evidence;
}

class CodeCompare {
  CodeCompare(this.path, this.line, this.code, this.kind, this.text);
  final String path;
  final int line;
  final String code;

  /// firebase(HttpsError·Firestore·Storage·Auth code) · reason(우리 사유 코드)
  final String kind;
  final String text;
}

// ───────────────────────────── 마스킹(주석·문자열) ─────────────────────────────

/// 주석과 문자열 내용을 공백으로 바꾼 같은 길이의 사본(줄바꿈·따옴표는 남긴다). 중괄호 짝 맞추기용.
///   문자열 보간 `${...}` 안의 코드도 문자열 내용으로 보고 가린다(짝은 끝을 찾는 데만 쓴다).
String maskSource(String s) => _blankWhere(s, (k) => k != 0);

/// 주석만 공백으로 바꾼 같은 길이의 사본(문자열 내용은 그대로 — 판정용 문자열 비교).
String stripCommentsOnly(String s) => _blankWhere(s, (k) => k == 1);

String _blankWhere(String s, bool Function(int kind) test) {
  final lx = _Lexer(s);
  lx.code(0, false);
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    b.write(test(lx.mark[i]) && c != '\n' ? ' ' : c);
  }
  return b.toString();
}

class _Lexer {
  _Lexer(this.s) : mark = List<int>.filled(s.length, 0);
  final String s;

  /// 0 코드 · 1 주석 · 2 문자열 내용(보간 포함)
  final List<int> mark;

  bool _identAt(int i) => i >= 0 && _isIdent(s[i]);

  /// 코드 구간. [interp] 면 짝 `}` 에서 그 다음 위치를 돌려준다.
  int code(int i, bool interp) {
    final n = s.length;
    var depth = 0;
    while (i < n) {
      final c = s[i];
      if (c == '/' && i + 1 < n && s[i + 1] == '/') {
        while (i < n && s[i] != '\n') {
          mark[i++] = 1;
        }
        continue;
      }
      if (c == '/' && i + 1 < n && s[i + 1] == '*') {
        var d = 0;
        while (i < n) {
          if (s.startsWith('/*', i)) {
            d++;
            mark[i] = mark[i + 1] = 1;
            i += 2;
          } else if (s.startsWith('*/', i)) {
            d--;
            mark[i] = mark[i + 1] = 1;
            i += 2;
            if (d == 0) break;
          } else {
            mark[i++] = 1;
          }
        }
        continue;
      }
      final isRaw = c == 'r' && i + 1 < n && (s[i + 1] == "'" || s[i + 1] == '"') && !_identAt(i - 1);
      if (c == "'" || c == '"' || isRaw) {
        i = str(isRaw ? i + 1 : i, isRaw);
        continue;
      }
      if (c == '{') depth++;
      if (c == '}') {
        if (interp && depth == 0) return i + 1;
        depth--;
      }
      i++;
    }
    return i;
  }

  /// 문자열(따옴표 위치 [q0]). 끝 다음 위치를 돌려준다. 내용(따옴표 제외)은 blank.
  int str(int q0, bool raw) {
    final n = s.length;
    final q = s[q0];
    final triple = s.startsWith(q * 3, q0);
    var i = q0 + (triple ? 3 : 1);
    while (i < n) {
      final c = s[i];
      if (!raw && c == r'\') {
        mark[i] = 2;
        if (i + 1 < n) mark[i + 1] = 2;
        i += 2;
        continue;
      }
      if (triple ? s.startsWith(q * 3, i) : c == q) return i + (triple ? 3 : 1);
      if (!triple && c == '\n') return i; // 닫히지 않은 한 줄 문자열 — 여기서 끊는다
      if (!raw && c == r'$' && i + 1 < n && s[i + 1] == '{') {
        final st = i;
        final e = code(i + 2, true);
        for (var k = st; k < e && k < n; k++) {
          mark[k] = 2;
        }
        i = e;
        continue;
      }
      mark[i] = 2;
      i++;
    }
    return i;
  }
}

bool _isIdent(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);

/// 중괄호 짝: 여는 위치 → 닫는 위치.
Map<int, int> bracePairs(String masked) {
  final pairs = <int, int>{};
  final st = <int>[];
  for (var i = 0; i < masked.length; i++) {
    final c = masked[i];
    if (c == '{') st.add(i);
    if (c == '}' && st.isNotEmpty) pairs[st.removeLast()] = i;
  }
  return pairs;
}

int _matchParen(String m, int open) {
  var d = 0;
  for (var i = open; i < m.length; i++) {
    if (m[i] == '(') d++;
    if (m[i] == ')') {
      d--;
      if (d == 0) return i;
    }
  }
  return -1;
}

int lineOf(String s, int offset) {
  var l = 1;
  for (var i = 0; i < offset && i < s.length; i++) {
    if (s.codeUnitAt(i) == 10) l++;
  }
  return l;
}

// ───────────────────────────── 함수 맥락 ─────────────────────────────

class _Fn {
  _Fn(this.name, this.returnType, this.isClosure, this.open, this.close);
  final String name;
  final String returnType;
  final bool isClosure;
  final int open;
  final int close;
}

const _controlWords = {
  'if',
  'for',
  'while',
  'switch',
  'catch',
  'on',
  'try',
  'else',
  'do',
  'finally',
  'return',
  'await',
  'assert'
};

final _headerTail = RegExp(r'([A-Za-z_]\w*)?\s*(?:<[^(){};]*>)?\s*$');

/// [pos] 를 감싸는 블록 중 함수(이름 있는 함수 · 클로저)를 안쪽부터.
List<_Fn> _enclosingFns(String m, Map<int, int> pairs, List<int> opens, int pos) {
  final out = <_Fn>[];
  // 안쪽부터: 여는 위치가 pos 보다 앞이고 닫는 위치가 뒤인 것, 큰 open 부터.
  for (var k = opens.length - 1; k >= 0; k--) {
    final o = opens[k];
    if (o >= pos) continue;
    final cl = pairs[o]!;
    if (cl <= pos) continue;
    // 머리: { 앞의 `) async` 등
    var j = o - 1;
    while (j >= 0 && m[j].trim().isEmpty) {
      j--;
    }
    var hdrEnd = j + 1;
    // async / async* / sync*
    final before = m.substring(0, hdrEnd);
    final mod = RegExp(r'(async\*?|sync\*)\s*$').firstMatch(before);
    if (mod != null) {
      j = mod.start - 1;
      while (j >= 0 && m[j].trim().isEmpty) {
        j--;
      }
    }
    if (j < 0 || m[j] != ')') continue;
    // 짝 '(' 찾기(뒤로)
    var d = 0;
    var p = j;
    for (; p >= 0; p--) {
      if (m[p] == ')') d++;
      if (m[p] == '(') {
        d--;
        if (d == 0) break;
      }
    }
    if (p < 0) continue;
    final pre = m.substring(p - 200 < 0 ? 0 : p - 200, p);
    final t = _headerTail.firstMatch(pre);
    final name = t?.group(1) ?? '';
    if (_controlWords.contains(name)) continue;
    if (name.isEmpty || RegExp(r'[=:(,]\s*$').hasMatch(pre) || pre.trimRight().endsWith('=>')) {
      // 클로저 `() async {` · `(e) {`
      if (name.isEmpty) {
        out.add(_Fn('(closure)', '', true, o, cl));
        continue;
      }
    }
    // 반환 타입: 이름 앞 토큰
    final beforeName = pre.substring(0, t!.start).trimRight();
    final rt = RegExp(r'([A-Za-z_][\w.]*(?:<[^;{}()=]*>)?\??)$').firstMatch(beforeName)?.group(1) ?? '';
    final retType =
        const {'static', 'final', 'const', 'override', 'external', 'new', 'return', 'await'}.contains(rt) ? '' : rt;
    // 이름이 호출 인자 자리(`foo(bar(() {` 등) 면 클로저가 아니다 — 이름 있는 메서드/함수.
    out.add(_Fn(name, retType, false, o, cl));
  }
  return out;
}

bool _isVoidType(String t) =>
    t.isEmpty || t == 'void' || t == 'Future<void>' || t == 'Future' || t == 'FutureOr<void>' || t == 'dynamic';

// ───────────────────────────── 토큰 표 ─────────────────────────────

final _rethrow = RegExp(r'\brethrow\b|\bthrow\b|completeError\s*\(|Future\.error\s*\(|Error\.throwWithStackTrace');
final _userShow = RegExp(
    r'ToastHelper\.|showSnackBar|ScaffoldMessenger|SnackBar\(|DialogHelper\.|showDialog\s*[<(]|_show\w*(Error|Fail|Toast|Snack|Message)\w*\s*\(|showError\w*\s*\(|_toast\w*\s*\(|showToast|onError\s*\?\.\s*call|onError\s*\(|widget\.onError|_notify\w*Fail\w*\(|Navigator\.of\([^)]*\)\.pop\([^)]*(false|error)');
final _errState = RegExp(
    r'\b\w*Err\s*=(?!=)|\b_?\w*(?:[eE]rror|[fF]ail(?:ed|ure)?|[dD]enied|Unavailable|[uU]nknown)\w*\s*=(?!=)|LoadState\.error|\.error\b\s*[,;)]|ViewState\.error|Status\.error|\berror:\s|applicantLoadOutcome\s*\(|isPermissionDenialError\s*\(|classify\w*Error\s*\(|ApiError\.|ApiResult\.|AsyncValue\.error|_state\s*=\s*\w+\.(error|failed|denied)');
final _typedFail = RegExp(
    r'return\s+[^;]*(failed:\s*true|ok:\s*false|success:\s*false|\.failed\s*\(|\.denied\s*\(|\.missing\s*\(|\.unknown\s*\(|fromError\s*\(|[A-Z]\w*(Result|Outcome|Failure|Error|Lookup|State)\b[.(]|\(\s*null\s*,|error:|failure)');
/// 자원 해제 호출만 있는 try 본문(한 문장 이상 · 모두 해제 동사 · 인자 없음).
final _cleanupOnly = RegExp(
    r'^(?:(?:await\s+)?[A-Za-z_][\w.]*\.(?:stopScan|cancel|close|dispose|stop|release|unsubscribe)\(\)\s*;\s*)+$');
final _await = RegExp(r'\bawait\b|\.then\s*\(|\bFuture\.wait\b');
final _serverish = RegExp(
    r'[sS]ervice\b|Service\.|_service|[sS]ervice\(|[fF]irestore|\.collection\s*\(|\.doc\s*\(|httpsCallable|\.call\s*[<(]|AlfitApi|[aA]pi\.|_api\b|[rR]eads?\b|_reads|[sS]torage|[fF]unctions|[bB]undle|[fF]etch|[rR]epository|getDownloadURL|FirebaseAuth|\.get\s*\(|snapshots|[lL]oad\w*\s*\(|Provider|context\.read|[cC]ontroller');
final _local = RegExp(
    r'SharedPreferences|\bprefs\b|_prefs|Prefs\b|Geolocator|Permission\.|ImagePicker|File\s*\(|Directory|getTemporaryDirectory|getApplication\w*Directory|rootBundle|PackageInfo|DeviceInfo|LocalNotifications|TextRecognizer|launchUrl|canLaunch|Share\.|MethodChannel|FirebaseMessaging|FirebaseAnalytics|Crashlytics|SecureStorage|HapticFeedback|Printing|Clipboard|Connectivity|[bB]eacon|InAppReview|AppTrackingTransparency|Vibration|Wakelock|ScreenBrightness|NaverMap|PdfDocument|decodeImage|compute\s*\(|\b_store\.|orCancel|AnimationController|\.forward\s*\(|\.reverse\s*\(|precacheImage|Future\.delayed');

/// 지울 '중립' 문장(로그 · 로딩 끔 · mounted 확인 · 빈 return).
final List<RegExp> _neutral = [
  RegExp(
      r'(?:debugPrint|print|log|developer\.log|AppLogger\.\w+|Logger\.\w+|PerfLog\.\w+|_log\w*|logger\.\w+|FirebaseCrashlytics\.instance\.\w+|recordError|Sentry\.\w+)\s*\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)\s*;'),
  RegExp(r'if\s*\([^;{}]*mounted[^;{}]*\)\s*return\s*;'),
  RegExp(r'\b_\w*[pP]erf\w*\s*\((?:[^()]|\([^()]*\))*\)\s*;'),
  RegExp(r'if\s*\(\s*kDebugMode\s*\)\s*'),
  RegExp(r'\breturn\s*;'),
  RegExp(
      r'\b_?\w*(?:[lL]oading|[bB]usy|[sS]ubmitting|[sS]aving|[pP]rocessing|[rR]efreshing|[fF]etching|[iI]nFlight|[pP]ending|[sS]ending|[cC]hecking|[rR]unning)\w*\s*=\s*false\s*;'),
  RegExp(r'\w*\.(?:complete|stop|cancel|dispose|close|hide|dismiss)\s*\(\s*\)\s*;'),
  RegExp(r'GlobalLoadingController\.\w+\([^;]*;'),
];

final _setStateWrap = RegExp(
    r'(?:if\s*\(\s*(?:context\.)?mounted\s*\)\s*)?setState\s*\(\s*\(\s*\)\s*(?:\{([^{}]*)\}|=>([^;]*))\s*\)\s*;');
final _ifMountedBlock = RegExp(r'if\s*\(\s*(?:context\.)?mounted\s*\)\s*\{([^{}]*)\}');

String _neutralize(String body) {
  var b = body;
  for (var round = 0; round < 3; round++) {
    b = b.replaceAllMapped(_setStateWrap, (m) {
      final inner = (m.group(1) ?? '${m.group(2) ?? ''};');
      return inner;
    });
    b = b.replaceAllMapped(_ifMountedBlock, (m) => m.group(1) ?? '');
    for (final r in _neutral) {
      b = b.replaceAll(r, ' ');
    }
  }
  b = b.replaceAll(RegExp(r'if\s*\(\s*(?:context\.)?mounted\s*\)\s*;'), ' ');
  b = b.replaceAll(RegExp(r'^\s*;+|;\s*;'), ';');
  return b.replaceAll(RegExp(r'\s+'), ' ').trim().replaceAll(RegExp(r'^;\s*|;\s*$'), '').trim();
}

const _emptyLit = r'(?:const\s+)?(?:<[^;{}]*>\s*)?\[\s*\]|(?:const\s+)?(?:<[^;{}]*>\s*)?\{\s*\}|null|0|0\.0|false|'
    "''"
    r'|""|Stream\.empty\(\)|\(\s*\)|(?:const\s+)?[A-Z]\w*\.empty(?:\(\))?|<[^;{}]*>\[\]|\{\s*\}\.toList\(\)|List\.empty\(\)|Duration\.zero|'
    r"'0'";
final _returnEmpty = RegExp('^return\\s+(?:$_emptyLit)\\s*;?\$');
final _returnOrEmpty = RegExp('^return\\s+[\\w.]+\\s*\\?\\?\\s*(?:$_emptyLit)\\s*;?\$');
final _returnEmptyMap = RegExp(r"^return\s+(?:const\s+)?\{\s*'\w+'\s*:\s*(?:const\s+)?(?:<[^>]*>)?\[\s*\]\s*\}\s*;?$");
final _onlyAssignEmpty =
    RegExp('^(?:(?:this\\.)?_?[a-z]\\w*(?:\\.\\w+)*\\s*(?:=\\s*(?:$_emptyLit)|\\.clear\\(\\))\\s*;?\\s*)+\$');

/// 쓰기(상태를 바꾸는) 동사로 시작하는 함수 이름인가 — 낙타 표기 경계까지(`cancel` ≠ `can`, `issue` ≠ `is`).
///   불러오기 성격(init · sync · prefetch · start 등)은 넣지 않는다 — 그런 함수의 '로그만' 은 silent_load 후보다.
final _writeVerb = RegExp(
    r'^_*(save|update|create|delete|remove|submit|send|apply|cancel|confirm|approve|reject|mark|set|register|upload|accept|request|record|toggle|add|invite|publish|close|complete|sign|checkIn|checkOut|batch|withdraw|resign|transfer|revoke|grant|issue|dispatch|finalize|verify|write|store|persist|patch|post|put|assign|release|reassign|archive|change|edit|seal|pay|settle|link|unlink|commit|clear|purge|reset|enable|disable|subscribe|unsubscribe|notify|dismiss|ack|acknowledge|block|unblock|report|rate|respond|reply|decide|propose|claim|resend|migrate|upsert|deactivate|activate|terminate|renew|extend|end|logout|login|signIn|signOut|signup|signUp|reauth|track|log|invalidate|remember|forget|execute|perform|process|handle)(?=[A-Z0-9_]|$)');

bool _isUi(String path) => path.startsWith('lib/screens/') || path.startsWith('lib/widgets/');

/// 한 파일의 catch 분류.
List<CatchSite> scanCatches(String path, String src) {
  final m = maskSource(src);
  final nc = stripCommentsOnly(src);
  final pairs = bracePairs(m);
  final opens = pairs.keys.toList()..sort();
  final out = <CatchSite>[];

  for (final t in RegExp(r'\btry\s*\{').allMatches(m)) {
    final tryOpen = t.end - 1;
    final tryClose = pairs[tryOpen];
    if (tryClose == null) continue;
    final tryBody = nc.substring(tryOpen + 1, tryClose);
    final fns = _enclosingFns(m, pairs, opens, t.start);
    final fn = fns.isEmpty ? null : fns.first;
    final named = fns.firstWhere((f) => !f.isClosure, orElse: () => _Fn('(top)', '', false, 0, 0));

    var cur = tryClose + 1;
    final clauses = <({int at, String form, String onType, int open, int close})>[];
    var stmtEnd = tryClose;
    while (true) {
      final rest = m.substring(cur);
      final cm = RegExp(r'^\s*(?:on\s+([\w.<>?, ]+?)\s+)?catch\s*\(').firstMatch(rest);
      final om = RegExp(r'^\s*on\s+([\w.<>?]+)\s*\{').firstMatch(rest);
      final fm = RegExp(r'^\s*finally\s*\{').firstMatch(rest);
      if (cm != null) {
        final parOpen = cur + cm.end - 1;
        final parClose = _matchParen(m, parOpen);
        if (parClose < 0) break;
        final bOpen = m.indexOf('{', parClose);
        final bClose = pairs[bOpen];
        if (bClose == null) break;
        final at = cur + rest.indexOf(RegExp(r'\S'));
        clauses.add((
          at: at,
          form: cm.group(1) == null ? 'catch' : 'on',
          onType: cm.group(1) ?? '',
          open: bOpen,
          close: bClose
        ));
        cur = bClose + 1;
        stmtEnd = bClose;
      } else if (om != null) {
        final bOpen = cur + om.end - 1;
        final bClose = pairs[bOpen];
        if (bClose == null) break;
        clauses
            .add((at: cur + rest.indexOf(RegExp(r'\S')), form: 'on', onType: om.group(1)!, open: bOpen, close: bClose));
        cur = bClose + 1;
        stmtEnd = bClose;
      } else if (fm != null) {
        final bOpen = cur + fm.end - 1;
        final bClose = pairs[bOpen];
        if (bClose == null) break;
        stmtEnd = bClose;
        break;
      } else {
        break;
      }
    }
    if (clauses.isEmpty) continue;

    // try 문 다음 문장(같은 블록) — fallthrough 판정용
    final after = m.substring(stmtEnd + 1, fn == null ? m.length : fn.close);
    final nextStmt = RegExp(r'^\s*([^;{}]*;)').firstMatch(after)?.group(1)?.trim() ?? '';
    final nextStmtSrc = nextStmt.isEmpty
        ? ''
        : nc.substring(stmtEnd + 1 + after.indexOf(nextStmt), stmtEnd + 1 + after.indexOf(nextStmt) + nextStmt.length);

    for (final c in clauses) {
      // 판정은 주석을 지운 원문(문자열 내용 유지)으로 한다 — 주석 안 'rethrow' 등 무시.
      final body = nc.substring(c.open + 1, c.close);
      final r = _classify(
        path: path,
        tryBody: tryBody,
        body: body,
        fnName: fn?.name ?? '(top)',
        namedFn: named.name,
        retType: fn?.isClosure == true ? '' : (fn?.returnType ?? ''),
        isClosure: fn?.isClosure ?? false,
        nextStmt: nextStmtSrc,
      );
      out.add(CatchSite(
        path: path,
        line: lineOf(src, c.at),
        form: c.form,
        onType: c.onType.trim(),
        category: r.$1,
        sub: r.$2,
        function: fn?.isClosure == true ? '${named.name}/(closure)' : named.name,
        returnType: fn?.isClosure == true ? '' : (fn?.returnType ?? ''),
        evidence: _short(_neutralize(body).isEmpty ? '(로그만/빈 본문)' : _neutralize(body)),
      ));
    }
  }

  // .catchError( 처리기 · onError: 처리기
  for (final h in RegExp(r'\.catchError\s*\(|\bonError\s*:\s*').allMatches(m)) {
    final isCatchError = h.group(0)!.startsWith('.');
    final start = h.end;
    final handler = _handlerText(nc, m, start);
    if (handler == null) continue;
    final fns = _enclosingFns(m, pairs, opens, h.start);
    final named = fns.firstWhere((f) => !f.isClosure, orElse: () => _Fn('(top)', '', false, 0, 0));
    // 처리기가 붙은 식(앞 문장 시작 ~ 처리기) — 로컬 기능 여부 판단용
    var ctxStart = h.start;
    while (ctxStart > 0 && !';{}'.contains(m[ctxStart - 1])) {
      ctxStart--;
    }
    final r = _classifyHandler(path, handler, named.name, nc.substring(ctxStart, h.start));
    out.add(CatchSite(
      path: path,
      line: lineOf(src, h.start),
      form: isCatchError ? 'catchError' : 'onError',
      onType: '',
      category: r.$1,
      sub: r.$2,
      function: named.name,
      returnType: '',
      evidence: _short(handler.replaceAll(RegExp(r'\s+'), ' ')),
    ));
  }
  out.sort((a, b) => a.line.compareTo(b.line));
  // [R6-B · J14] 사유 표식 `err-ok: <사유>`(catch 줄 또는 바로 윗줄 주석만 있는 줄) — 판정이 '의미 유지'로 받은
  //   빈 값/대체 경로(확인 불가 = null 보존 · 선택 필드 실패 = 그 칸만 · 정책상 로컬 대체)는 a 가 아니라 c.marked_ok.
  //   표식 줄은 사유 문자열이 있어야 한다(빈 사유는 표식 아님). 문자열 안 글자는 표식이 아니다(문자열만 비운 사본).
  final raw = _blankWhere(src, (k) => k == 2).split('\n');
  bool okAt(int line1) {
    final i = line1 - 1;
    if (i < 0 || i >= raw.length) return false;
    if (_errOkMark.hasMatch(raw[i])) return true;
    return i > 0 && RegExp(r'^\s*//').hasMatch(raw[i - 1]) && _errOkMark.hasMatch(raw[i - 1]);
  }
  return [
    for (final c in out)
      if (c.category == 'a' && okAt(c.line))
        CatchSite(
          path: c.path,
          line: c.line,
          form: c.form,
          onType: c.onType,
          category: 'c',
          sub: 'marked_ok',
          function: c.function,
          returnType: c.returnType,
          evidence: c.evidence,
        )
      else
        c,
  ];
}

/// 사유 표식: 주석 안 `err-ok: <사유 한 글자 이상>`.
final _errOkMark = RegExp(r'//.*\berr-ok:\s*\S');

String _short(String s) => s.length > 140 ? '${s.substring(0, 137)}…' : s;

/// 처리기 식 본문: `(e) => expr` · `(e) { ... }` · `_onErr` (이름) — 짝 괄호 끝까지.
String? _handlerText(String src, String m, int start) {
  var i = start;
  while (i < m.length && m[i].trim().isEmpty) {
    i++;
  }
  if (i >= m.length) return null;
  if (m[i] == '(') {
    final pc = _matchParen(m, i);
    if (pc < 0) return null;
    var j = pc + 1;
    while (j < m.length && m[j].trim().isEmpty) {
      j++;
    }
    if (m.startsWith('async', j)) {
      j += 5;
      while (j < m.length && m[j].trim().isEmpty) {
        j++;
      }
    }
    if (m.startsWith('=>', j)) {
      // 식 끝: 괄호 깊이 0 에서 , 또는 ) 또는 ;
      var d = 0;
      var k = j + 2;
      for (; k < m.length; k++) {
        final c = m[k];
        if (c == '(' || c == '[' || c == '{') d++;
        if (c == ')' || c == ']' || c == '}') {
          if (d == 0) break;
          d--;
        }
        if ((c == ',' || c == ';') && d == 0) break;
      }
      return src.substring(i, k);
    }
    if (j < m.length && m[j] == '{') {
      var d = 0;
      for (var k = j; k < m.length; k++) {
        if (m[k] == '{') d++;
        if (m[k] == '}') {
          d--;
          if (d == 0) return src.substring(i, k + 1);
        }
      }
    }
    return null;
  }
  // 이름 참조(_onError 등)
  final id = RegExp(r'^[\w.]+').firstMatch(m.substring(i));
  return id?.group(0);
}

(String, String) _classifyHandler(String path, String handler, String namedFn, String context) {
  final h = handler;
  if (_rethrow.hasMatch(h)) return ('c', 'rethrow');
  if (_userShow.hasMatch(h)) return ('b', 'show');
  if (_errState.hasMatch(h)) return ('b', 'error_state');
  if (_typedFail.hasMatch(h)) return ('c', 'typed_result');
  if (_isLocalOnly(context)) return ('d', 'local');
  if (_writeVerb.hasMatch(namedFn)) return ('c', 'write_fail_signal');
  final arrow = RegExp(r'=>\s*(.*)$', dotAll: true).firstMatch(h)?.group(1)?.trim() ?? '';
  if (arrow.isNotEmpty && RegExp('^(?:$_emptyLit)\$').hasMatch(arrow)) return ('a', 'handler_empty');
  final block = RegExp(r'\{(.*)\}$', dotAll: true).firstMatch(h)?.group(1);
  if (block != null) {
    final nb = _neutralize(block);
    if (_returnEmpty.hasMatch(nb)) return ('a', 'handler_empty');
    if (nb.isEmpty) return ('d', 'log_only');
    if (_onlyAssignEmpty.hasMatch(nb) && _isUi(path)) return ('a', 'handler_empty');
    return ('c', 'fallback');
  }
  if (arrow.isNotEmpty) {
    final na = _neutralize('$arrow;');
    if (na.isEmpty) return ('d', 'log_only');
    return ('c', 'fallback');
  }
  return ('d', 'named_handler');
}

(String, String) _classify({
  required String path,
  required String tryBody,
  required String body,
  required String fnName,
  required String namedFn,
  required String retType,
  required bool isClosure,
  required String nextStmt,
}) {
  if (_rethrow.hasMatch(body)) return ('c', 'rethrow');
  if (_userShow.hasMatch(body)) return ('b', 'show');
  if (_errState.hasMatch(body)) return ('b', 'error_state');
  final nb = _neutralize(body);
  if (_typedFail.hasMatch(nb)) return ('c', 'typed_result');

  final hasAwait = _await.hasMatch(tryBody);
  if (!hasAwait) return ('c', 'sync_parse');
  if (_isLocalOnly(tryBody)) return ('d', 'local');

  final verbName = isClosure ? namedFn : fnName;
  final isWrite = _writeVerb.hasMatch(verbName);

  if (_returnEmpty.hasMatch(nb) || _returnEmptyMap.hasMatch(nb) || _returnOrEmpty.hasMatch(nb)) {
    if (isWrite) return ('c', 'write_fail_signal');
    return ('a', 'return_empty');
  }

  if (nb.isEmpty) {
    // 정리 전용 try(자원 해제 호출만 · 예: 실패 경로 안 `try { await X.stopScan(); } catch (_) {}`) — 해제 실패를 묻는 것은
    //   자료를 빈 값으로 만드는 일이 아니다. 뒤 문장의 반환은 바깥 흐름(실패 신호 등)의 것이라 fallthrough 로 보지 않는다.
    if (_cleanupOnly.hasMatch(tryBody.trim())) return ('d', 'cleanup');
    // 로그만 — try 뒤 기본값 반환으로 흘러가는가
    final ret = RegExp(r'^return\s+(.+?)\s*;$').firstMatch(nextStmt)?.group(1);
    if (ret != null && !isClosure && !_isVoidType(retType)) {
      final emptyRet = RegExp('^(?:$_emptyLit)\$').hasMatch(ret);
      final assignedInTry = RegExp(r'^_?[a-zA-Z]\w*$').hasMatch(ret) &&
          RegExp('\\b${RegExp.escape(ret)}\\s*(?:=(?!=)|\\.add|\\.addAll|\\[)').hasMatch(tryBody);
      if ((emptyRet || assignedInTry) && !isWrite) return ('a', 'fallthrough');
    }
    if (_isUi(path) && !isWrite && _isLoadFn(verbName) && RegExp(r'setState|\b_[a-z]\w*\s*=(?!=)').hasMatch(tryBody)) {
      return ('a', 'silent_load');
    }
    // 화면·컨트롤러의 불러오기 안 '보조 정보' 실패 묵살(이름 → '근무자' 등 대체 표시) — 결함 확정은 아니라 ③ 검토 후보.
    if ((_isUi(path) || path.startsWith('lib/controllers/') || path.startsWith('lib/providers/')) &&
        !isWrite &&
        _isLoadFn(verbName)) {
      return ('d', 'silent_partial');
    }
    return ('d', 'log_only');
  }

  // 상태를 null 로만 되돌림 — 이 앱의 화면 다수는 'null = 미확정(오류)' 으로 그린다(예: 관리자 홈 요약 '0건으로 표시 금지').
  //   빈 값 확정이 아니므로 a 에서 뺀다(③ 에서 결과형으로 바꿀 때 화면 쪽을 확인).
  //   (null 과 함께 파생 플래그를 false 로 끄는 꼴 포함 — null 이 하나 이상)
  if (RegExp(r'^(?:(?:this\.)?_?[a-z]\w*(?:\.\w+)*\s*=\s*(?:null|false)\s*;?\s*)+$').hasMatch(nb) &&
      RegExp(r'=\s*null\b').hasMatch(nb)) {
    return ('c', 'null_state');
  }
  if (_onlyAssignEmpty.hasMatch(nb) && !isWrite) {
    return ('a', 'assign_empty');
  }
  if (isWrite && RegExp(r'^return\s+(false|null)\s*;?$').hasMatch(nb)) return ('c', 'write_fail_signal');
  return ('c', 'fallback');
}

/// 로컬 기능만 부르는가(서버·DB 호출 흔적 없음). 로컬 저장소 호출(`_store.get(` · `prefs.get…`)은 서버 흔적에서 뺀다.
bool _isLocalOnly(String code) {
  if (!_local.hasMatch(code)) return false;
  final serverPart = code.replaceAll(RegExp(r'\b(?:_store|_prefs|prefs|_box|_cache)\.\w+'), ' LOCALCALL ');
  return !_serverish.hasMatch(serverPart);
}

bool _isLoadFn(String name) => RegExp(
        r'(load|fetch|refresh|reload|init|_get|read|query|resolve|prefetch|warm|sync|hydrate|bootstrap|restore|check)',
        caseSensitive: false)
    .hasMatch(name);

// ───────────────────────────── 오류 코드 문자열 비교 ─────────────────────────────

const firebaseErrorCodes = {
  'permission-denied', 'not-found', 'unauthenticated', 'unavailable', 'deadline-exceeded', 'invalid-argument',
  'failed-precondition', 'already-exists', 'resource-exhausted', 'internal', 'unknown', 'cancelled', 'aborted',
  'out-of-range', 'unimplemented', 'data-loss',
  // Storage · Auth
  'object-not-found', 'unauthorized', 'retry-limit-exceeded', 'canceled', 'network-request-failed', 'too-many-requests',
  'user-not-found', 'wrong-password', 'invalid-credential', 'user-disabled', 'requires-recent-login',
  'email-already-in-use', 'invalid-verification-code', 'session-expired', 'quota-exceeded', 'credential-already-in-use',
};

final _codeCtx = RegExp(r"(?:\.code\b|\b\w*[cC]ode\b|\['code'\]|\[" r'"code"' r"\]|details\b)");
final _codeLit = RegExp(r"'([A-Za-z][\w-]*)'|" r'"([A-Za-z][\w-]*)"');
final _cmpCtx = RegExp(r'==|!=|\bcase\b|\.contains\s*\(|\bswitch\b|=>');

final _domainReasonIds = RegExp(r'\b\w*(?:closedReasonCode|repostReasonCode|publishBlockedReason)\b');

bool _isReasonCode(String s) => RegExp(r'^[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+$').hasMatch(s);

/// 오류 코드 문자열을 직접 비교하는 줄(주석 제외). 줄마다 코드 하나씩.
List<CodeCompare> scanCodeCompares(String path, String src) {
  final m = maskSource(src);
  final srcLines = src.split('\n');
  final mLines = m.split('\n');
  final cLines = stripCommentsOnly(src).split('\n'); // 주석만 지운 줄(문자열 내용 유지 — ['code'] 같은 문맥용)
  final out = <CodeCompare>[];
  String? switchSubject; // 최근 switch 의 대상(15줄 유효)
  var switchAge = 99;
  // 여러 줄 집합 상수(`{ 'deadline-exceeded', 'unavailable', … }`) — 한 줄에 코드 문자열만 있는 줄이 이어진 묶음.
  //   묶음 안에 하이픈 코드(firebase 고유 꼴)가 하나라도 있으면 묶음 전체의 firebase 코드를 센다.
  final loneSet = <int>{};
  final lone = RegExp(r"^\s*'([a-z][a-z-]*)'\s*,?\s*$");
  final loneMasked = RegExp(r"^\s*'\s*'\s*,?\s*$"); // 주석이 아닌 진짜 문자열 줄
  bool isLone(int k) => loneMasked.hasMatch(mLines[k]) && lone.hasMatch(srcLines[k]);
  for (var i = 0; i < srcLines.length;) {
    if (!isLone(i)) {
      i++;
      continue;
    }
    var j = i;
    final run = <int>[];
    while (j < srcLines.length && isLone(j)) {
      run.add(j);
      j++;
    }
    final codes = [for (final k in run) lone.firstMatch(srcLines[k])!.group(1)!];
    if (codes.any((c) => c.contains('-') && firebaseErrorCodes.contains(c))) loneSet.addAll(run);
    i = j;
  }
  for (var i = 0; i < srcLines.length; i++) {
    final ml = mLines[i];
    final sl = srcLines[i];
    if (ml.trim().isEmpty) continue;
    final cl = cLines[i];
    final sw = RegExp(r'\bswitch\s*\(([^)]*)\)').firstMatch(cl);
    if (sw != null) {
      switchSubject = sw.group(1);
      switchAge = 0;
    } else {
      switchAge++;
    }
    // 도메인 상태 사유(공고 마감 사유 등)는 오류 코드가 아니다 — A7(표시 공통) 영역.
    final ctxLine = cl.replaceAll(_domainReasonIds, ' ');
    final inCodeSwitch =
        switchAge < 25 && switchSubject != null && _codeCtx.hasMatch(switchSubject.replaceAll(_domainReasonIds, ' '));
    final hasCtx = _codeCtx.hasMatch(ctxLine) || (inCodeSwitch && RegExp(r'\bcase\b|=>').hasMatch(ml));
    if (!loneSet.contains(i) && (!hasCtx || !_cmpCtx.hasMatch(ml))) continue;
    // 문자열 리터럴은 src 에서(마스크된 줄과 위치가 같다) — 주석 안 리터럴은 마스크 위치가 공백이 아니므로 제외.
    for (final lm in _codeLit.allMatches(sl)) {
      // 글자 비교는 codeUnitAt 로 — 한 글자 String 비교(`ml[i] != sl[i]`)는 Dart 3.9 VM 최적화 코드에서
      //   한 바이트 줄(ml)·두 바이트 줄(sl · 한글 포함) 사이에 틀린 답을 내, 앞서 읽은 파일 수(JIT 예열)에 따라
      //   결과가 달라졌다(document_management 단독 13 · lib 전체 12 — R2-T1).
      if (ml.length <= lm.start || ml.codeUnitAt(lm.start) != sl.codeUnitAt(lm.start)) continue; // 주석 안
      final code = lm.group(1) ?? lm.group(2)!;
      final kind = firebaseErrorCodes.contains(code)
          ? 'firebase'
          : _isReasonCode(code)
              ? 'reason'
              : null;
      if (kind == null) continue;
      out.add(
          CodeCompare(path, i + 1, code, kind, sl.trim().length > 140 ? '${sl.trim().substring(0, 137)}…' : sl.trim()));
    }
  }
  return out;
}

/// 분류·코드 비교의 '집' — 오류를 분류하는 곳이라 코드 문자열을 다루는 것이 정상인 파일.
///   ③에서 흩어진 비교는 이 집(결과형·사유 코드 표)으로 옮긴다.
const errorHomeFiles = {
  'lib/api/api_code.dart',
  'lib/api/api_result.dart',
  'lib/api/api_error_classifier.dart',
  'lib/api/api_reason.dart',
  'lib/widgets/common/api_error_view.dart',
};

/// 구조 시험 규칙별 개수(한 파일).
///   err_to_empty — 분류 a(오류 → 빈 값) · error_code_string — 집 밖의 오류 코드 문자열 직접 비교.
Map<String, int> errorRuleCounts(String path, String src) {
  final out = <String, int>{};
  final a = scanCatches(path, src).where((c) => c.category == 'a').length;
  if (a > 0) out['err_to_empty'] = a;
  if (!errorHomeFiles.contains(path)) {
    final n = scanCodeCompares(path, src).length;
    if (n > 0) out['error_code_string'] = n;
  }
  return out;
}
