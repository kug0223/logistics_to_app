// [A6 TIME · 2026-12-03] 앱 시계·KST 스캐너 — 전수 목록(tools/arch/gen_clock_inventory.dart)과
//   구조 시험(test/arch/clock_guard_test.dart)이 **같은 판정**을 쓰도록 한 곳에 둔다.
//
//   구조 시험 규칙(AppClock · Kst 밖에서 — 주석·문자열 제외 · 줄 단위):
//     clock_now   — `DateTime.now()` 호출 · `DateTime.now` 함수 값(tear-off).
//                   허용 용도(세지 않음): 경과 측정(now 가 `.difference(` 의 왼쪽 · 그 시작 시각 변수) ·
//                   로그 시각(debugPrint/print/PerfLog/developer.log 줄) · 줄 또는 바로 윗줄의 `clock-ok:` 표식.
//     to_local    — `.toLocal()`(기기 시간대 표현으로 바꿈 — 성분을 읽으면 기기마다 다른 날짜).
//     local_ctor  — `DateTime(…)` 기기 local 생성자(KST 가 아닌 기기에서 자정·월 경계가 밀림).
//                   `DateTime.utc(…)`(성분 키) 는 세지 않는다.
//     kst_offset  — 손으로 쓴 KST +9h(`Duration(hours: 9)` · `hours: -9` · `9 * 3600` · `9 * 60 * 60`).
//                   고유값(문자열 보간 안 `DateTime.now().m(icro|illi)secondsSinceEpoch` — 파일명·요청 id, 고정 시계면 충돌).
//                   경과 측정은 `.difference(` 결과가 TTL·나이·창 상수와 비교되거나 `.inMilliseconds` 인 줄만 자동 인식 —
//                   그 밖의 '지금 − 그때'(초대 만료·D+3 등 업무 규칙)는 경계 판정이라 센다.
//   제외 파일: lib/time/(시계·KST 의 집).
//   이 파일은 dart:core 와 error_scan.dart(주석·문자열 가리기)만 쓴다.
import 'error_scan.dart' show maskSource, stripCommentsOnly;

const clockGuardRules = ['clock_now', 'to_local', 'local_ctor', 'kst_offset'];

final _nowAny = RegExp(r'\bDateTime\s*\.\s*now\b');
final _toLocal = RegExp(r'\.\s*toLocal\s*\(\s*\)');
final _localCtor = RegExp(r'(?<![\w.])DateTime\s*\(');
final _kstOffset = RegExp(r'Duration\s*\(\s*hours\s*:\s*-?\s*9\s*\)|\b9\s*\*\s*3600\b|\b9\s*\*\s*60\s*\*\s*60\b');
final _log = RegExp(r'\b(?:debugPrint|print|PerfLog\.\w+|perfLog\w*|developer\.log|log\w*\.(?:d|i|w|e))\s*\(');
final _okMark = RegExp(r'clock-ok:');
// now 가 .difference( 의 **왼쪽**(지금 − 시작 = 경과)
final _elapsedLeft = RegExp(r'DateTime\s*\.\s*now\s*\(\s*\)\s*\.\s*difference\s*\(\s*([A-Za-z_$][\w$.]*)');
final _ttlCmp = RegExp(r'difference\s*\([^)]*\)\s*(?:\.\s*in(?:Milli|Micro)seconds\b|(?:<=?|>=?)\s*(?:const\s+)?'
    // 일 단위 Duration(만료·D+N)은 업무 규칙이라 경과로 보지 않는다.
    r'(?:Duration\s*\(\s*(?:milliseconds|microseconds|seconds|minutes|hours)\b|'
    r'[\w.]*(?:TTL|[Tt]tl|MaxAge|maxAge|[Ff]resh|Age|[Ww]indow|[Dd]ebounce|[Cc]ooldown|[Ii]nterval|[Tt]imeout)))');
final _interpNow = RegExp(r'\$\{[^}]*DateTime\s*\.\s*now\s*\(\s*\)([^}]*)\}');
final _assignNow = RegExp(r'([A-Za-z_$][\w$]*)\s*(?::\s*DateTime\??\s*)?=\s*DateTime\s*\.\s*now\s*\(\s*\)\s*[;,)]');

final _readToLocal = RegExp(r'(?:toDate\s*\(\s*\)|SinceEpoch\s*\([^;]*\))\s*\.\s*toLocal\s*\(');

bool clockHome(String path) => path.startsWith('lib/time/');

/// 한 줄 판정 결과.
class ClockSite {
  ClockSite(this.path, this.line, this.kind, this.purpose, this.allowed, this.text);
  final String path;
  final int line;

  /// clock_now · to_local · local_ctor · kst_offset · (목록 전용) kst_helper · date_format · epoch_local
  final String kind;

  /// 근무일 · 경계 · 표시 · 기록 · 선택기 · 판정 · 경과 · 로그 · 고유값 · 읽기 (정규식 추정)
  final String purpose;

  /// 구조 시험에서 세지 않는 허용 용도(경과·로그·표식)
  final bool allowed;
  final String text;
}

final _kstHelper = RegExp(r'\b(?:FormatHelper\s*\.\s*)?(?:toKstDate|toKstDateKey|kstDayKeyOfCivil|parseKstDateKey|kstDayRange|'
    r'kstMidnightOfKstDay|kstWallClockInstant|kstMonthRange|isSameKstMonth|formatKstMonthDayTime|formatKstDateTimeKorean|'
    r'homeKstDayStart|homeCivilDayOfYmd|homeDialogDay|homeFutureDateLabel|homeNextKstMidnight|homeSpanFromMinutes|'
    r'kstMidnightOfDate|contractPeriodEndKstDay|contractPeriodEndInstant)\s*\(');
final _dateFormat = RegExp(r'\bDateFormat\s*(?:\.\w+\s*)?\(');
final _epochLocal = RegExp(r'fromMillisecondsSinceEpoch\s*\(|fromMicrosecondsSinceEpoch\s*\(');

String _purposeOf(String t) {
  if (RegExp(r'minDate|maxDate|firstDate|lastDate|initialDate|[Ff]ocused|_pending\w*Month').hasMatch(t)) return '선택기';
  if (RegExp(r'toKstDate|toKstDateKey|kstDay|isSameKst|[Tt]oday|weekStart|workDate|workDay|근무일').hasMatch(t)) return '근무일';
  if (RegExp(r'kstDayRange|kstMonthRange|[Mm]idnight|isBefore|isAfter|compareTo|difference|[Ee]xpir|deadline|cutoff|'
          r'Duration\(\s*days|month\s*[+-]|day\s*[+-]|\.(?:year|month)\b')
      .hasMatch(t)) {
    return '경계';
  }
  if (RegExp(r'format|DateFormat|Text\(|[Ll]abel|\$\{').hasMatch(t)) return '표시';
  if (RegExp(r'At\s*[:=]|[Aa]t\b|createdAt|updatedAt|Timestamp\.fromDate|toIso8601String|SinceEpoch|[Ss]tamp|millis')
      .hasMatch(t)) {
    return '기록';
  }
  return '판정';
}

/// 파일 하나의 시계·KST 지점(목록 + 구조 시험 공용).
List<ClockSite> scanClockSites(String path, String src) {
  if (clockHome(path)) return const [];
  final masked = maskSource(src);
  final mLines = masked.split('\n');
  final rLines = src.split('\n');
  final cLines = stripCommentsOnly(src).split('\n'); // 문자열 보간 안의 now 를 보려고(주석만 가림)

  // 경과 측정 시작 시각 변수: `DateTime.now().difference(X)` 의 X(필드 접두 this. 제거)
  final elapsedVars = <String>{};
  bool ttlAt(int i) => _ttlCmp.hasMatch(i + 1 < mLines.length ? '${mLines[i]} ${mLines[i + 1].trim()}' : mLines[i]);
  for (var i = 0; i < mLines.length; i++) {
    final m = _elapsedLeft.firstMatch(mLines[i]);
    if (m != null && ttlAt(i)) elapsedVars.add(m.group(1)!.replaceFirst('this.', '').split('.').last);
  }
  // `final now = DateTime.now(); … now.difference(X)` 꼴의 X 도 시작 시각
  final nowVars = <String>{};
  for (final m in _assignNow.allMatches(masked)) {
    nowVars.add(m.group(1)!);
  }
  for (final v in nowVars) {
    final re = RegExp('\\b${RegExp.escape(v)}' r'\s*\.\s*difference\s*\(\s*([A-Za-z_$][\w$.]*)');
    for (var i = 0; i < mLines.length; i++) {
      final m = re.firstMatch(mLines[i]);
      if (m != null && ttlAt(i)) elapsedVars.add(m.group(1)!.replaceFirst('this.', '').split('.').last);
    }
  }

  final out = <ClockSite>[];
  for (var i = 0; i < mLines.length; i++) {
    final m = mLines[i];
    if (cLines[i].trim().isEmpty) continue;
    final raw = rLines[i];
    final marked = _okMark.hasMatch(raw) || (i > 0 && _okMark.hasMatch(rLines[i - 1]) && rLines[i - 1].trim().startsWith('//'));
    final isLog = _log.hasMatch(m);
    // 용도 판단 문맥: 이 줄 + (now 를 변수에 담으면) 이후 40줄 안의 그 변수 사용
    String ctx = m;
    final assign = _assignNow.firstMatch(m);
    if (assign != null) {
      final v = assign.group(1)!;
      final re = RegExp('\\b${RegExp.escape(v)}\\b');
      final uses = <String>[];
      for (var j = i + 1; j < mLines.length && j <= i + 40; j++) {
        if (re.hasMatch(mLines[j])) uses.add(mLines[j]);
      }
      ctx = '$m\n${uses.join('\n')}';
    }
    void add(String kind, {bool allowed = false, String? purpose}) {
      out.add(ClockSite(path, i + 1, kind, purpose ?? (isLog ? '로그' : _purposeOf(ctx)), allowed || marked,
          raw.trim().length > 160 ? '${raw.trim().substring(0, 157)}…' : raw.trim()));
    }

    if (_nowAny.hasMatch(m)) {
      String? p;
      var ok = false;
      if (isLog) {
        p = '로그';
        ok = true;
      } else if ((_elapsedLeft.hasMatch(m) && ttlAt(i)) ||
          (assign != null && elapsedVars.contains(assign.group(1)!)) ||
          RegExp(r'Stopwatch').hasMatch(m)) {
        p = '경과';
        ok = true;
      }
      add('clock_now', allowed: ok, purpose: p);
    } else {
      final ip = _interpNow.firstMatch(cLines[i]);
      if (ip != null) {
        final unique = RegExp(r'^\s*\.\s*m(?:icro|illi)secondsSinceEpoch').hasMatch(ip.group(1)!);
        add('clock_now', allowed: unique || isLog, purpose: unique ? '고유값' : (isLog ? '로그' : null));
      }
    }
    if (_toLocal.hasMatch(m)) {
      // Timestamp.toDate()·fromMillisecondsSinceEpoch 직후 toLocal = 읽기 변환(시각 보존 · 성분을 읽는 곳에서 결함)
      add('to_local', purpose: _readToLocal.hasMatch(m) ? '읽기' : null);
    }
    if (_localCtor.hasMatch(m)) add('local_ctor');
    if (_kstOffset.hasMatch(m)) add('kst_offset');
    // 목록 전용(구조 시험 밖)
    if (_kstHelper.hasMatch(m)) add('kst_helper', allowed: true);
    if (_dateFormat.hasMatch(m)) add('date_format', allowed: true);
    if (_epochLocal.hasMatch(m) && !RegExp(r'isUtc\s*:\s*true').hasMatch(m)) add('epoch_local', allowed: true);
  }
  return out;
}

/// 구조 시험 규칙별 위반 줄 수(파일 하나) — 허용 용도 제외.
Map<String, int> clockRuleCounts(String path, String src) {
  final out = <String, int>{};
  final seen = <String>{};
  for (final s in scanClockSites(path, src)) {
    if (s.allowed || !clockGuardRules.contains(s.kind)) continue;
    if (!seen.add('${s.kind}|${s.line}')) continue;
    out[s.kind] = (out[s.kind] ?? 0) + 1;
  }
  return out;
}
