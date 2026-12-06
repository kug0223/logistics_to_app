// [12-06 사본 정리] 연도별 최저시급 표 4곳(서버 가드 · 서버 SA 저장 공식표 · 앱 계산기 · SA 화면 기본값)이 같은 값인가.
//   새 연도 고시가 나면 4곳을 같이 고친다 — 한 곳이라도 빠지면 이 시험이 실패한다.
//   MWP-01 네 표의 연도·값이 정확히 같다
//   MWP-02 앱 계산기 공개 조회가 표와 같은 값을 돌려준다
import 'dart:io';

import 'package:ALfit/utils/wage_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

Map<int, int> _pairs(String block) => {
      for (final m in RegExp(r'(20\d\d)\s*:\s*(\d{4,5})').allMatches(block))
        int.parse(m.group(1)!): int.parse(m.group(2)!),
    };

String _slice(String path, String start, String end) {
  final s = File(path).readAsStringSync();
  final i = s.indexOf(start);
  if (i < 0) throw StateError('$path: 시작 표지 없음 — $start');
  final j = s.indexOf(end, i + start.length);
  if (j < 0) throw StateError('$path: 끝 표지 없음 — $end');
  return s.substring(i + start.length, j);
}

void main() {
  late final Map<String, Map<int, int>> tables;
  setUpAll(() => tables = {
    'server SRV_MINIMUM_WAGE_BY_YEAR': _pairs(_slice('functions/src/common/payroll.ts',
        'const SRV_MINIMUM_WAGE_BY_YEAR: Record<number, number> = {', '};')),
    'server SETMW 공식표': _pairs(_slice('functions/src/wage/payroll_bank.ts',
        'const SRV_OFFICIAL_MINIMUM_WAGE_BY_YEAR_SETMW: Readonly<Record<number, number>> = {', '};')),
    'app _minimumWageByYear': _pairs(_slice('lib/utils/wage_calculator.dart',
        'static const Map<int, int> _minimumWageByYear = {', '};')),
    'SA 화면 기본값': _pairs(_slice('lib/screens/super_admin/minimum_wage_settings_screen.dart',
        'if (_wages.isEmpty) {', '};')),
  });

  test('MWP-01 네 표가 같다', () {
    final base = tables['server SRV_MINIMUM_WAGE_BY_YEAR']!;
    expect(base.length, greaterThanOrEqualTo(8));
    expect(base[2027], 10700);
    for (final e in tables.entries) {
      expect(e.value, base, reason: '${e.key} 가 서버 가드 표와 다르다 — 4곳을 같이 고칠 것');
    }
  });

  test('MWP-02 앱 계산기 조회 = 표', () {
    final base = tables['app _minimumWageByYear']!;
    for (final y in base.keys) {
      expect(WageCalculator.getMinimumWage(y), base[y], reason: '$y');
    }
  });
}
