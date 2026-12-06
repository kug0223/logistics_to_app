// [Q10 / A301-04 · 판정302 §3 · 12-05] 급여 지급 대시보드 — 이체 목록이 빈 첫 사용자가 '급여 확정' 위치를 모른다.
//   PEC-01 공용 문장·버튼 = '마감 필요'(홈 할 일과 같은 UnclosedActionQueueScreen.route) · 돌아와 바뀌었으면 다시 읽기
//   PEC-02 빈 상태 두 곳(미이체 전체 · 날짜별)이 같은 문장·버튼을 쓴다
//   PEC-03 권한 우회 0 — 큐 화면은 canManageWage 화면 가드를 그대로 가진다(대시보드 진입 게이트와 같은 권한)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const dash = 'lib/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart';
  const tabs = 'lib/screens/business_admin/payroll/payroll_payment_dashboard_tabs.dart';

  test('PEC-01 공용 문장·버튼', () {
    final s = File(dash).readAsStringSync();
    expect(s.contains("import '../unclosed_action_queue_screen.dart';"), isTrue);
    expect(s.contains('const String kPayrollEmptyConfirmHint = "아직 확정하지 않은 근무 급여는 \'마감 필요\'에서 확정해요";'), isTrue);
    final i = s.indexOf('Widget payrollOpenUnclosedQueueAction(');
    final seg = s.substring(i, s.indexOf('    );', i));
    expect(seg.contains('Navigator.push<bool>(context, UnclosedActionQueueScreen.route())'), isTrue);
    expect(seg.contains('if (changed == true) onChanged();'), isTrue);
    expect(seg.contains("const Text('마감 필요 보기')"), isTrue);
    // 홈 할 일과 같은 목적지
    final home = File('lib/screens/business_admin/business_admin_home_tasks.dart').readAsStringSync();
    expect(home.contains("label: '마감 필요'"), isTrue);
    expect(home.contains('UnclosedActionQueueScreen.route()'), isTrue);
  });

  test('PEC-02 빈 상태 두 곳', () {
    final s = File(tabs).readAsStringSync();
    expect(RegExp(r'\$kPayrollEmptyConfirmHint').allMatches(s).length, 2);
    expect('payrollOpenUnclosedQueueAction(context'.allMatches(s).length, 2);
    expect(s.contains("subtitle: '확정된 미이체 건이 없거나 모두 처리되었습니다\\n\$kPayrollEmptyConfirmHint',"), isTrue);
    expect(s.contains("subtitle: '미이체 건이 없거나 모두 처리되었습니다\\n\$kPayrollEmptyConfirmHint',"), isTrue);
  });

  test('PEC-03 큐 화면 권한 가드 유지', () {
    final q = File('lib/screens/business_admin/unclosed_action_queue_screen.dart').readAsStringSync();
    expect(q.contains('canManageWage 없는 직접 진입 방어'), isTrue);
    expect(q.contains("title: '접근 권한이 없습니다'"), isTrue);
  });
}
