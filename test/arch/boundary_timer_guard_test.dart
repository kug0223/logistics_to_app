// [B3 · B5 · 12-07] 시간 경계 재그리기 · 회차 종료 시각(밤샘) — 손 사본 금지.
//
//   BTG-1 lib/screens · lib/widgets 의 `Timer(` · `Timer.periodic(` 는 허용 목록(경계 재그리기가 아닌 타이머 · 사유)만.
//         시각 경계(근무 시작·종료·자정)에 다시 그리는 타이머는 lib/time/boundary_ticker.dart 의 BoundaryTicker 를 쓴다.
//   BTG-2 '지금'에 따라 보이는 상태가 바뀌는 화면 목록은 BoundaryTicker 를 섞고 건다.
//   BTG-3 회차 종료 시각의 밤샘 사본(`endH < startH` · `x.isAfter(s) ? x : x.add(` · `if (!e.isAfter(s)) … add(days: 1)` ·
//         `e <= s ? e + 1440`)은 lib/time 밖에서 금지 — Kst.shiftSpan / shiftSpanAt / shiftEndAfter / shiftEndMinutes
//         (같은 시각 규칙은 overnightWhenEqual 로 호출부가 그대로 고른다).
//   BTG-4 [B5 invalid · 12-07] 예정 회차의 같은 시각 = 24시간(`overnightWhenEqual: true`)은 lib/time 밖에서 금지 —
//         예정 회차는 Kst.shiftSpan / scheduledSpanAt / scheduledEndMinutes(같은 시각 = invalid null),
//         실제 펀치는 Kst.punchEndAfter, 일반 차이는 overnightWhenEqual: false.
//   허용 목록은 '최대 개수' — 다른 배치가 줄이면 통과, 늘리면 실패. 주석 줄은 세지 않는다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// ── BTG-1 경계 재그리기가 아닌 타이머(사유) ──
const Map<String, int> _timerAllowed = {
  'lib/screens/business_admin/admin_contract_management_screen.dart': 1, // 검색 디바운스
  'lib/screens/business_admin/admin_review_list_screen.dart': 1, // 검색 디바운스
  'lib/screens/business_admin/business_list_screen.dart': 1, // 보관 결과 띠 자동 숨김(경과 시간)
  'lib/screens/business_admin/member_management_screen.dart': 1, // 새로고침 오류 띠 자동 숨김(경과 시간)
  'lib/screens/business_admin/payroll/payroll_overview_month_screen.dart': 1, // 검색 디바운스
  'lib/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart': 1, // 검색 디바운스
  'lib/screens/user/user_home_screen.dart': 1, // 첫 표시 상한(_revealTimer · 경과 시간 · 벽시계 경계 아님)
  'lib/screens/user/tabs/user_job_tab.dart': 1, // 검색 디바운스
  'lib/widgets/admin/cards/admin_to_group_card.dart': 1, // 펼친 뒤 스크롤 지연
  'lib/widgets/admin/cards/admin_to_group_card_lines.dart': 1, // 펼친 뒤 스크롤 지연
  'lib/widgets/common/defer_until_on_screen.dart': 1, // 스크롤 정착 지연
  'lib/widgets/dialogs/worker_detail_dialog.dart': 1, // 신분증 열람 권한 60초 재확인(서버 권한 만료 · 화면 경계 아님)
};

// ── BTG-2 시간 의존 화면 ──
const List<String> _timeDependentScreens = [
  'lib/screens/business_admin/business_admin_home_screen.dart',
  'lib/screens/business_admin/workforce_management/workforce_operational_view.dart',
  'lib/screens/user/attendance_check_screen.dart',
  'lib/screens/user/user_home_screen.dart',
  'lib/screens/user/my_schedule_screen.dart',
];

// ── BTG-3 남은 밤샘 사본(다른 배치 범위 · 후속) ──
//   [B5 invalid · 12-07] 근태 현황 다이얼로그 3줄(상태 칸 · 행 묶음 · 일괄 퇴근 펀치)은 공용 장치로 옮겨 목록에서 뺐다.
const Map<String, int> _endCopyAllowed = {
  // 회차 예정 종료가 아니라 **실제 펀치** 정규화(v1 'HH:mm' 퇴근이 출근보다 이르면 익일) — 다른 개념 · 후보로만 보고.
  'lib/models/core/attendance_model.dart': 2,
};

final _timerRe = RegExp(r'\bTimer(\.periodic)?\(');
final _endRes = [
  RegExp(r'endH\s*<\s*startH'),
  RegExp(r'\.isAfter\(\w+\)\s*\?\s*\w+\s*:\s*\w+\.add\('),
  RegExp(r'<=?\s*\w+\s*\?\s*\w+\s*\+\s*1440'),
];
final _ifCmpRe = RegExp(r'^if\s*\(.*\.is(After|Before)\(');
const _addDay = '.add(const Duration(days: 1))';

bool _comment(String t) => t.startsWith('//');

/// 손 경계 타이머 후보 줄 — `경로:줄: 내용`.
List<String> scanTimers(String path, String src) {
  final out = <String>[];
  final lines = src.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trim();
    if (_comment(t) || !_timerRe.hasMatch(t)) continue;
    out.add('$path:${i + 1}: $t');
  }
  return out;
}

/// 회차 종료 밤샘 사본 줄.
List<String> scanEndCopies(String path, String src) {
  if (path.startsWith('lib/time/')) return const [];
  final out = <String>[];
  final lines = src.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trim();
    if (_comment(t)) continue;
    final hit = _endRes.any((r) => r.hasMatch(t)) ||
        (_ifCmpRe.hasMatch(t) &&
            [for (var j = i; j < lines.length && j < i + 3; j++) lines[j]].any((l) => l.contains(_addDay)));
    if (hit) out.add('$path:${i + 1}: $t');
  }
  return out;
}

Iterable<(String, String)> _dartFiles(String root) sync* {
  for (final f in Directory(root).listSync(recursive: true).whereType<File>()) {
    final p = f.path.replaceAll('\\', '/');
    if (p.endsWith('.dart')) yield (p, f.readAsStringSync());
  }
}

List<String> _overAllowance(List<String> hits, Map<String, int> allowed) {
  final byPath = <String, List<String>>{};
  for (final h in hits) {
    byPath.putIfAbsent(h.substring(0, h.indexOf(':')), () => []).add(h);
  }
  return [
    for (final e in byPath.entries)
      if (e.value.length > (allowed[e.key] ?? 0)) ...e.value,
  ]..sort();
}

List<String> scanLibTimers() => _overAllowance([
      for (final root in ['lib/screens', 'lib/widgets'])
        for (final (p, s) in _dartFiles(root)) ...scanTimers(p, s),
    ], _timerAllowed);

final _overnightTrueRe = RegExp(r'overnightWhenEqual\s*:\s*true');

/// 예정 회차 같은 시각 = 24시간 호출 줄(lib/time 밖).
List<String> scanOvernightTrue(String path, String src) {
  if (path.startsWith('lib/time/')) return const [];
  final out = <String>[];
  final lines = src.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final t = lines[i].trim();
    if (_comment(t) || t.startsWith('///') || !_overnightTrueRe.hasMatch(t)) continue;
    out.add('$path:${i + 1}: $t');
  }
  return out;
}

List<String> scanLibEndCopies() =>
    _overAllowance([for (final (p, s) in _dartFiles('lib')) ...scanEndCopies(p, s)], _endCopyAllowed);

void main() {
  group('[B3/B5-ARCH] 경계 타이머 · 회차 종료 사본', () {
    test('BTG-0a 검출기 양성 — 손 경계 타이머 · 밤샘 사본 4꼴', () {
      const timerSrc = '''
  _boundaryTimer = Timer(delay, () {
  _t = Timer.periodic(const Duration(minutes: 1), (_) {});
''';
      expect(scanTimers('lib/screens/x.dart', timerSrc).length, 2);
      const endSrc = '''
    if (endH < startH || (endH == startH && endM < startM)) endAt = endAt.add(const Duration(days: 1));
    return end.isAfter(start) ? end : end.add(const Duration(days: 1));
    if (s != null && !e.isAfter(s)) return e.add(const Duration(days: 1));
    if (!endDt.isAfter(startDt)) {
      endDt = endDt.add(const Duration(days: 1));
    }
    if (end.isBefore(start)) end = end.add(const Duration(days: 1));
    final end = base.add(Duration(minutes: e <= s ? e + 1440 : e));
    final e = e0 < s ? e0 + 1440 : e0;
''';
      expect(scanEndCopies('lib/utils/x.dart', endSrc).length, 7);
    });

    test('BTG-0b 검출기 음성 — 주석 · lib/time · 공용 호출', () {
      const src = '''
// _t = Timer(delay, () {});
    // if (endH < startH) x = x.add(const Duration(days: 1));
    return Kst.shiftEndAfter(s, e, overnightWhenEqual: true);
    final end = Kst.shiftEndMinutes(s, e, overnightWhenEqual: false);
    for (var d = a; !d.isAfter(b); d = d.add(const Duration(days: 1))) {}
''';
      expect(scanTimers('lib/screens/x.dart', src), isEmpty);
      expect(scanEndCopies('lib/utils/x.dart', src), isEmpty);
      expect(scanEndCopies('lib/time/kst.dart', 'final e = e0 <= s ? e0 + 1440 : e0;'), isEmpty);
    });

    test('BTG-1 화면·위젯의 Timer 는 허용 목록(경계 재그리기 아님)만 — 경계는 BoundaryTicker', () {
      expect(scanLibTimers(), isEmpty,
          reason: '시각 경계 재그리기면 lib/time/boundary_ticker.dart 의 BoundaryTicker 를 쓴다. '
              '디바운스·자동 숨김처럼 경과 시간 타이머면 사유와 함께 _timerAllowed 에 올린다.');
    });

    test('BTG-2 시간 의존 화면은 BoundaryTicker 를 섞고 건다', () {
      final missing = <String>[];
      for (final p in _timeDependentScreens) {
        final src = File(p).readAsStringSync();
        if (!src.contains('BoundaryTicker<')) missing.add('$p: BoundaryTicker 없음');
        if (!src.contains('armBoundaryTicker()') && !src.contains('requestBoundaryAt(')) {
          missing.add('$p: 걸지 않음');
        }
      }
      expect(missing, isEmpty);
    });

    test('BTG-3 회차 종료 밤샘 사본은 lib/time 밖에서 금지(허용 = attendance_model 펀치 정규화 2 · 최대)', () {
      expect(scanLibEndCopies(), isEmpty,
          reason: 'Kst.shiftSpan / scheduledSpanAt / scheduledEndMinutes / punchEndAfter / shiftEndAfter(false) 를 쓴다.');
    });

    test('BTG-4 예정 회차 같은 시각 = 24시간(overnightWhenEqual: true)은 lib/time 밖에서 0 — 검출기 양성·음성 포함', () {
      expect(scanOvernightTrue('lib/utils/x.dart', '    return Kst.shiftEndAfter(s, e, overnightWhenEqual: true);').length, 1);
      expect(scanOvernightTrue('lib/utils/x.dart', '    return Kst.shiftEndAfter(s, e, overnightWhenEqual: false);'), isEmpty);
      expect(scanOvernightTrue('lib/utils/x.dart', '    // overnightWhenEqual: true 는 옛 규칙'), isEmpty);
      expect(scanOvernightTrue('lib/time/kst.dart', 'shiftEndMinutes(s, e, overnightWhenEqual: true)'), isEmpty);
      final hits = [for (final (p, s) in _dartFiles('lib')) ...scanOvernightTrue(p, s)];
      expect(hits, isEmpty,
          reason: '예정 회차 시작 == 종료는 invalid(판정 B3B5 audit_1 §2) — Kst.shiftSpan / scheduledSpanAt / scheduledEndMinutes.');
    });
  });
}
