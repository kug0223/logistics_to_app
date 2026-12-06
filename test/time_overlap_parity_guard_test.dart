// [12-06 핵심 흐름 점검] 근무 시간 겹침 — 앱 미리 안내(지원 창·확정 충돌·일정 충돌)와 서버 확정 판정이 같은 답을 내게 막는 시험.
//
//   TOP-01 골든(test/fixtures/time_overlap_golden.json · 서버 원문 _hasTimeOverlap 으로 생성) == 앱 ApplicationModel.hasTimeOverlap
//          생성: scripts/gen_time_overlap_golden.js (서버 규칙을 바꾸면 다시 만든다)
//   TOP-02 이상 입력(빈 값·글자·조각 수 다름)에서 앱이 죽지 않고 '겹침 아님'으로 답한다(예전: int.parse 예외)
//   TOP-03 겹침 판정은 앱 한 곳 — 화면·서비스가 따로 시각을 분으로 바꿔 겹침을 재지 않는다
import 'dart:convert';
import 'dart:io';

import 'package:ALfit/models/core/application_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('TOP-01 골든 == 앱 계산', () {
    final g = jsonDecode(File('test/fixtures/time_overlap_golden.json').readAsStringSync()) as Map<String, dynamic>;
    final cases = (g['cases'] as List).cast<List>();
    expect(cases.length, greaterThan(1000));
    final bad = <String>[];
    for (final c in cases) {
      final got = ApplicationModel.hasTimeOverlap(c[0] as String, c[1] as String, c[2] as String, c[3] as String);
      if (got != c[4]) bad.add('${c.take(4).join(' ')} 서버=${c[4]} 앱=$got');
    }
    expect(bad, isEmpty, reason: bad.take(10).join('\n'));
  });

  test('TOP-02 이상 입력은 죽지 않고 겹침 아님', () {
    for (final c in [
      ['ab:cd', '10:00', '09:00', '11:00'],
      ['09:00:00', '10:00', '09:30', '11:00'],
      ['0900', '10:00', '09:30', '11:00'],
      ['', '10:00', '09:00', '11:00'],
    ]) {
      expect(() => ApplicationModel.hasTimeOverlap(c[0], c[1], c[2], c[3]), returnsNormally);
      expect(ApplicationModel.hasTimeOverlap(c[0], c[1], c[2], c[3]), isFalse, reason: c.join(' '));
    }
  });

  test('TOP-03 겹침 판정 사본 금지', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final p = f.path.replaceAll('\\', '/');
      if (!p.endsWith('.dart') || p == 'lib/models/core/application_model.dart') continue;
      final s = f.readAsStringSync();
      // 시간 겹침 bool 판정(근무 겹침) — 야간 분 계산 같은 int 겹침 길이는 대상이 아니다.
      if (RegExp(r'\bbool\s+\w*[oO]verlap\w*\s*\([^)]*\)\s*(\{|=>)[\s\S]{0,400}?\b1440\b').hasMatch(s)) offenders.add(p);
    }
    expect(offenders, isEmpty, reason: '겹침은 ApplicationModel.hasTimeOverlap 한 곳(서버 _hasTimeOverlap 과 골든으로 고정)');
  });
}
