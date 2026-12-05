// [R0-T2 · 2026-12-03] 앱 구조 시험 6개(test/arch/*_guard_test.dart)가 같이 쓰는 기준선 장치.
//
//   ① 트랙별 기준선: baselines/<장치>.T1.txt + <장치>.T2.txt(`규칙|파일|개수`)를 읽어 합쳐 판정한다.
//      행의 파일 = TODO_by_file.csv track 열(③ 계획 PHASE3_TRACKS §4.3). 각 트랙은 자기 파일만 줄인다.
//      같은 `규칙|파일` 이 두 트랙 파일에 다 있거나 한 파일에 두 번 있으면 실패(겹침 0).
//   ② judgment-pending 표식: 위반 줄에 `// judgment-pending: Jxx <사유>`(같은 줄) 또는 바로 윗줄이
//      그 표식만 있는 주석 줄이면, 그 위반은 기준선에서 빠지고 baselines/judgment_pending.<트랙>.txt
//      (`J|규칙|파일|개수`)와 **정확히** 대조한다(늘어남 · 낡음 둘 다 실패). 판정(R6) 뒤 표식을 지운다.
//   ③ 엄격 범위: baselines/strict_scope.<트랙>.txt(한 줄에 lib 기준 경로 접두 하나 · # 주석) 에 든 범위에
//      기준선 행이 하나라도 있으면 실패 = 그 범위는 기준선 없이 통과해야 한다(표식 행은 허용).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const archBaselineDir = 'test/arch/baselines';
const archTracks = ['T1', 'T2'];

/// 장치 이름 → 그 장치 구조 시험이 내는 규칙(judgment_pending 행의 규칙 검사용).
const archGuardRules = <String, List<String>>{
  'business_scope': ['last_business_key', 'direct_dialog', 'initial_effective'],
  'api_gateway': ['callable_outside_api', 'firestore_in_ui'],
  'error_handling': ['err_to_empty', 'error_code_string'],
  'permission': ['perm_field', 'role_check', 'managed_ids'],
  'clock': ['clock_now', 'to_local', 'local_ctor', 'kst_offset'],
  'presentation': ['status_branch', 'hard_color', 'money_format', 'digits_format'],
};

/// 위반 한 곳(규칙 · 1부터 세는 줄).
class ArchSite {
  const ArchSite(this.rule, this.line);
  final String rule;
  final int line;
}

/// 표식: 주석 안의 `judgment-pending: J12`.
final judgmentMark = RegExp(r'//.*\bjudgment-pending:\s*(J\d{2})\b');
final _commentOnly = RegExp(r'^\s*//');

/// [line1] 줄 위반에 걸린 J(같은 줄 표식 우선 · 없으면 바로 윗줄이 주석만 있는 줄일 때 그 표식). 없으면 null.
String? pendingJudgmentAt(List<String> raw, int line1) {
  final i = line1 - 1;
  if (i < 0 || i >= raw.length) return null;
  final same = judgmentMark.firstMatch(raw[i]);
  if (same != null) return same.group(1);
  if (i > 0 && _commentOnly.hasMatch(raw[i - 1])) return judgmentMark.firstMatch(raw[i - 1])?.group(1);
  return null;
}

/// 표식이 겨누는 줄(1부터) 집합 — 같은 줄 표식이면 그 줄, 주석만 있는 줄이면 다음 줄.
Set<int> judgmentTargetLines(List<String> raw) {
  final out = <int>{};
  for (var i = 0; i < raw.length; i++) {
    if (!judgmentMark.hasMatch(raw[i])) continue;
    out.add(_commentOnly.hasMatch(raw[i]) ? i + 2 : i + 1);
  }
  return out;
}

/// 한 파일 판정 결과: 위반(`규칙` → 개수) · 표식으로 뺀 것(`J|규칙` → 개수).
class ArchFileScan {
  final Map<String, int> violations = {};
  final Map<String, int> pending = {};
}

/// 위반 지점(줄 포함)을 내는 검출기로 한 파일을 판정.
ArchFileScan scanWithSites(String src, List<ArchSite> sites) {
  final raw = src.split('\n');
  final out = ArchFileScan();
  for (final s in sites) {
    final j = pendingJudgmentAt(raw, s.line);
    if (j == null) {
      out.violations[s.rule] = (out.violations[s.rule] ?? 0) + 1;
    } else {
      out.pending['$j|${s.rule}'] = (out.pending['$j|${s.rule}'] ?? 0) + 1;
    }
  }
  return out;
}

/// 개수만 내는(줄 단위) 검출기로 한 파일을 판정 — 표식이 겨눈 줄을 공백으로 지운 사본과의 차이를 그 J 몫으로 본다.
///   줄 단위 규칙(같은 줄 여러 번 = 1)에만 쓴다. 표식이 없는 파일은 검출기를 한 번만 부른다.
ArchFileScan scanWithCounts(String path, String src, Map<String, int> Function(String path, String src) counts) {
  final raw = src.split('\n');
  final full = counts(path, src);
  final out = ArchFileScan();
  final targets = judgmentTargetLines(raw).where((l) => l >= 1 && l <= raw.length).toList()..sort();
  if (targets.isEmpty) {
    out.violations.addAll(full);
    return out;
  }
  final left = Map<String, int>.of(full);
  for (final line1 in targets) {
    final j = pendingJudgmentAt(raw, line1);
    if (j == null) continue;
    final blanked = List<String>.of(raw)..[line1 - 1] = ' ' * raw[line1 - 1].length;
    final without = counts(path, blanked.join('\n'));
    for (final e in full.entries) {
      final d = e.value - (without[e.key] ?? 0);
      if (d > 0) {
        out.pending['$j|${e.key}'] = (out.pending['$j|${e.key}'] ?? 0) + d;
        left[e.key] = (left[e.key] ?? 0) - d;
      }
    }
  }
  left.forEach((k, v) {
    if (v > 0) out.violations[k] = v;
  });
  return out;
}

/// lib/ 전체 판정: violations `규칙|파일` → 개수 · pending `J|규칙|파일` → 개수.
({Map<String, int> violations, Map<String, int> pending}) scanLib(ArchFileScan Function(String path, String src) scanFile) {
  final v = <String, int>{};
  final p = <String, int>{};
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final path = e.path.replaceAll(r'\', '/');
    final r = scanFile(path, e.readAsStringSync());
    r.violations.forEach((rule, n) => v['$rule|$path'] = n);
    r.pending.forEach((jr, n) => p['$jr|$path'] = n);
  }
  return (violations: v, pending: p);
}

/// `키|개수` 줄 파일 → 키 → 개수. 같은 키 두 번 = 형식 오류([dups] 에 모음). 파일이 없으면 빈 값.
Map<String, int> readCountFile(String path, {List<String>? dups}) {
  final out = <String, int>{};
  final f = File(path);
  if (!f.existsSync()) return out;
  for (final raw in f.readAsLinesSync()) {
    final l = raw.trim();
    if (l.isEmpty || l.startsWith('#')) continue;
    final i = l.lastIndexOf('|');
    final k = l.substring(0, i);
    if (out.containsKey(k)) dups?.add('$path: $k');
    out[k] = int.parse(l.substring(i + 1));
  }
  return out;
}

/// 장치 기준선 = T1 + T2 합침. [overlap] 에 두 트랙 겹침·한 파일 중복을 모은다.
Map<String, int> readTrackBaselines(String name, {List<String>? overlap}) {
  final merged = <String, int>{};
  for (final t in archTracks) {
    final rows = readCountFile('$archBaselineDir/$name.$t.txt', dups: overlap);
    for (final e in rows.entries) {
      if (merged.containsKey(e.key)) overlap?.add('$name: ${e.key} 가 두 트랙 기준선에 다 있다');
      merged[e.key] = e.value;
    }
  }
  return merged;
}

/// judgment_pending.<트랙>.txt 합침 중 [rules] 에 드는 행(`J|규칙|파일` → 개수).
Map<String, int> readJudgmentPending(Iterable<String> rules, {List<String>? overlap}) {
  final keep = rules.toSet();
  final merged = <String, int>{};
  for (final t in archTracks) {
    final rows = readCountFile('$archBaselineDir/judgment_pending.$t.txt', dups: overlap);
    for (final e in rows.entries) {
      if (!keep.contains(e.key.split('|')[1])) continue;
      if (merged.containsKey(e.key)) overlap?.add('judgment_pending: ${e.key} 가 두 트랙 목록에 다 있다');
      merged[e.key] = e.value;
    }
  }
  return merged;
}

/// strict_scope.<트랙>.txt 합침(경로 접두).
List<String> readStrictScopes() => [
      for (final t in archTracks)
        if (File('$archBaselineDir/strict_scope.$t.txt').existsSync())
          for (final raw in File('$archBaselineDir/strict_scope.$t.txt').readAsLinesSync())
            if (raw.trim().isNotEmpty && !raw.trim().startsWith('#')) raw.trim(),
    ];

/// 정확 대조: 늘어남(지금 > 기준) · 낡음(지금 < 기준).
({List<String> added, List<String> stale}) compareExact(Map<String, int> base, Map<String, int> now) {
  final added = <String>[
    for (final e in now.entries)
      if (e.value > (base[e.key] ?? 0)) '${e.key}|${e.value} (기준 ${base[e.key] ?? 0})',
  ]..sort();
  final stale = <String>[
    for (final e in base.entries)
      if ((now[e.key] ?? 0) < e.value) '${e.key}|${e.value} → 현재 ${now[e.key] ?? 0}',
  ]..sort();
  return (added: added, stale: stale);
}

/// 엄격 범위 안의 기준선 행(`규칙|파일` 키).
List<String> strictViolations(Map<String, int> baseline, List<String> scopes) => [
      for (final k in baseline.keys)
        for (final s in scopes)
          if (k.substring(k.indexOf('|') + 1).startsWith(s)) '$k (엄격 범위 $s)',
    ]..sort();

/// 구조 시험 공통 대조 3개를 등록한다(각 guard 의 group 안에서 부른다).
///   ARCH-1 현재 위반 == 기준선(T1+T2) · ARCH-3 표식 == judgment_pending 목록 · ARCH-4 엄격 범위 · 트랙 겹침 0.
void registerArchBaselineTests({
  required String name,
  required ArchFileScan Function(String path, String src) scanFile,
  required String fixHint,
  List<ArchSite> Function(String path, String src)? sites,
  Map<String, int> Function(String path, String src)? reference,
}) {
  final rules = archGuardRules[name]!;
  late final ({Map<String, int> violations, Map<String, int> pending}) now = scanLib(scanFile);

  test('ARCH-1 현재 위반 == 기준선 $name.T1+T2(새 위반 0 · 고친 항목은 자기 트랙 기준선에서 지움)', () {
    final base = readTrackBaselines(name);
    final r = compareExact(base, now.violations);
    expect(r.added, isEmpty, reason: '새 위반 — $fixHint:\n${r.added.join('\n')}');
    expect(r.stale, isEmpty,
        reason: '줄었거나 해결된 항목이 기준선에 남아 있다 — $archBaselineDir/$name.<트랙>.txt 를 현재 값으로 줄이세요:\n'
            '${r.stale.join('\n')}');
  });

  test('ARCH-3 judgment-pending 표식 == judgment_pending.<트랙>.txt($name 규칙 · 늘어남·낡음 0)', () {
    final dups = <String>[];
    final listed = readJudgmentPending(rules, overlap: dups);
    expect(dups, isEmpty, reason: dups.join('\n'));
    final r = compareExact(listed, now.pending);
    expect(r.added, isEmpty,
        reason: '목록에 없는 judgment-pending 표식(또는 개수 늘어남) — 판정 J 가 걸린 줄만 표식하고 '
            '$archBaselineDir/judgment_pending.<트랙>.txt 에 `J|규칙|파일|개수` 로 올리세요:\n${r.added.join('\n')}');
    expect(r.stale, isEmpty, reason: '목록에 남았지만 표식이 줄거나 사라졌다 — 목록을 줄이세요:\n${r.stale.join('\n')}');
  });

  if (sites != null && reference != null) {
    test('ARCH-5 지점 판정 == 검출기 개수(lib 전체 · 표식 장치가 세는 법을 바꾸지 않음)', () {
      final diff = <String>[];
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final path = e.path.replaceAll(r'\', '/');
        final src = e.readAsStringSync();
        final a = countSites(sites(path, src));
        final b = reference(path, src);
        if (a.length != b.length || a.entries.any((x) => b[x.key] != x.value)) diff.add('$path: 지점 $a · 검출기 $b');
      }
      expect(diff, isEmpty, reason: diff.join('\n'));
    });
  }

  test('ARCH-4 엄격 범위에 기준선 행 0 · 두 트랙 기준선 겹침 0', () {
    final overlap = <String>[];
    final base = readTrackBaselines(name, overlap: overlap);
    expect(overlap, isEmpty, reason: overlap.join('\n'));
    final scopes = readStrictScopes();
    for (final s in scopes) {
      expect(FileSystemEntity.typeSync(s.endsWith('/') ? s.substring(0, s.length - 1) : s),
          isNot(FileSystemEntityType.notFound),
          reason: '엄격 범위 $s 가 없다(지워졌으면 목록에서도 지운다)');
    }
    final hits = strictViolations(base, scopes);
    expect(hits, isEmpty, reason: '엄격 범위에 기준선 행이 생겼다 — 고치거나 판정 대기면 judgment-pending 표식:\n${hits.join('\n')}');
  });
}

/// 정규식 일치 위치 → 줄(1부터). [code] 는 줄 구조를 보존한 사본(주석 지운 것 등).
List<ArchSite> regexSites(String rule, RegExp re, String code) {
  final nl = <int>[for (var i = 0; i < code.length; i++) if (code.codeUnitAt(i) == 10) i];
  int lineAt(int off) {
    var lo = 0, hi = nl.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (nl[mid] < off) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo + 1;
  }

  return [for (final m in re.allMatches(code)) ArchSite(rule, lineAt(m.start))];
}

/// 지점 → 규칙별 개수(0 은 뺌).
Map<String, int> countSites(Iterable<ArchSite> sites) {
  final out = <String, int>{};
  for (final s in sites) {
    out[s.rule] = (out[s.rule] ?? 0) + 1;
  }
  return out;
}
