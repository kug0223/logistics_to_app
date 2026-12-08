// [12-07 D4-1 · 실기기 4차] 일괄 처리의 근무자별 실패는 서버 사유를 이름 옆에 남긴다('이름 · 사유').
//   예전 급여 확정 경로는 근무자별 catch 가 예외를 버리고 이름만 남겨, 서버의 한국어 사유
//   ('휴게시간이 실제 근무 시간보다 길어요')가 '일부 확정 실패 · 1명의 처리에 실패했습니다'로 사라졌다(D1 과 같은 뿌리).
//   마감 경로(wage_confirm_dialog_actions)는 이미 '이름 · 사유' 꼴이다 — 두 경로를 같은 규칙으로 묶는다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final confirm = File('lib/screens/business_admin/dialogs/wage_confirm_dialog.dart').readAsStringSync().replaceAll('\r\n', '\n');

  test('WFR-1 급여 확정: 모든 실패 행(failedName:)이 사유를 붙인다', () {
    final rows = RegExp(r'failedName: (?!null)[^\n]*').allMatches(confirm).map((m) => m.group(0)!).toList();
    expect(rows, isNotEmpty);
    for (final r in rows) {
      expect(r.contains(' · '), isTrue, reason: '사유 없는 실패 행: $r');
    }
  });

  test('WFR-2 급여 확정: 근무자별 catch 가 서버 사유 함수와 새로 고침 신호를 쓴다', () {
    final i = confirm.indexOf("debugPrint('❌ 급여 확정 실패 (\$appId): \$e');");
    expect(i, greaterThan(-1));
    final blk = confirm.substring(i, confirm.indexOf('}));', i));
    // [JUDG1 J4] 작업 이름 = WageStageText.calculate('급여 계산').
    expect(blk.contains('wageActionErrorMessage(e, action: WageStageText.calculate)'), isTrue);
    expect(blk.contains('wageActionMayHaveApplied(e)'), isTrue);
  });

  test('WFR-3 두 경로 같은 안내 문구', () {
    final actions = File('lib/screens/business_admin/dialogs/wage_confirm_dialog_actions.dart').readAsStringSync();
    const msg = "'사유를 확인한 뒤 필요한 근무자만 다시 시도해 주세요.'";
    expect(confirm.contains(msg), isTrue);
    expect(actions.contains(msg), isTrue);
  });
}
