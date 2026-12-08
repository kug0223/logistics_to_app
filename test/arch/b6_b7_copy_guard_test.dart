// [B6·B7 · 개념 지도 판정 · 2026-12-07] 사본 재발 방지 구조 가드.
//   G1 '총 인건비' 문자열 리터럴 0(합계 라벨은 '확정 급여' + 세전·실수령 두 줄 · LABOR1 12-08).
//   G2 계약해지 자동 승인 '3 − …' 카운트다운 사본 0 — TerminationAutoApproval(서버 경계) 하나.
//      [FU 2026-12-07] 관리자 배너 사본(fixed_worker_management_cards.dart)도 교체 → 임시 허용 0.
//   G3 관리자 통계 서비스의 확정 판정·실수령 식 인라인 0 — AttendanceModel.isWageSettled/settledNet.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 후속 교체 대상(SRV_B1B6B7_implementation_1.md §후속) — 교체되면 이 목록에서 지운다. [FU 2026-12-07] 관리자 배너 교체로 비었다.
const _countdownPending = <String>{};

Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'));

String _rel(File f) => f.path.replaceAll('\\', '/');

String _code(String s) => s.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

void main() {
  test('G1 총 인건비 리터럴 0', () {
    final hits = <String>[];
    for (final f in _dartFiles('lib')) {
      final code = _code(f.readAsStringSync());
      if (RegExp(r"""['"][^'"\n]*총 인건비""").hasMatch(code)) hits.add(_rel(f));
    }
    expect(hits, isEmpty);
  });

  test('G2 계약해지 자동 승인 3−… 카운트다운 사본 0(임시 허용 외)', () {
    final re = RegExp(r'3\s*-\s*(AppClock\.now\(\)|t)\.difference\(');
    final hits = <String>[];
    for (final f in _dartFiles('lib')) {
      if (re.hasMatch(_code(f.readAsStringSync()))) hits.add(_rel(f).replaceFirst(RegExp(r'^.*?lib/'), 'lib/'));
    }
    expect(hits.toSet().difference(_countdownPending), isEmpty, reason: 'TerminationAutoApproval 을 쓴다');
    final w = File('lib/screens/user/dialogs/my_requests_dialog.dart').readAsStringSync();
    expect(w.contains('TerminationAutoApproval.of('), isTrue);
    final a = _code(File('lib/screens/business_admin/dialogs/fixed_worker_management_cards.dart').readAsStringSync());
    expect(a.contains('TerminationAutoApproval.of('), isTrue, reason: '관리자 해지 배너도 서버 경계 하나');
    expect(RegExp(r'3\s*-\s*\w+\.difference\(').hasMatch(a), isFalse);
    expect(a.contains('자동 해지'), isFalse, reason: "옛 'n일 후 자동 해지/오늘 자동 해지' 사본 0");
  });

  test('G3 통계 서비스 — 확정 판정·실수령 식 인라인 0', () {
    final s = _code(File('lib/services/admin_stats_service.dart').readAsStringSync());
    expect(s.contains('wageStatus == AttendanceModel.wageConfirmed'), isFalse);
    expect(s.contains('effectiveNetWage ??'), isFalse);
    // [LABOR1] 합계(월별·올해·전년·월 상세)는 공용 SettledPaySum(settledNet·settledGross) — 업무별·사람별 행은 settledNet.
    expect(RegExp(r'settledNet|SettledPaySum\.of\(').allMatches(s).length, greaterThanOrEqualTo(5));
  });
}
