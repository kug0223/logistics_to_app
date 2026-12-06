// [U3 / W301-04 · 판정302 §3 · 12-05] 출근 계약 gate — '사업장 관리자에게 문의' 만 있고 연락할 길이 없었다.
//   CGC-01 사업주 서명 대기 · 계약서 미수신 두 갈래만 '근무 상세·연락처 보기'(일정 카드와 같은 ScheduleDetailDialog · DialogHelper.showSheet)
//   CGC-02 문구가 실제 가능한 행동(근무 상세의 사업장 연락처)을 말한다 · 옛 '문의' 문장 0
//   CGC-03 근무 상세에는 사업장 번호가 있을 때만 '전화하기' — 없는 번호를 만들지 않는다
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final v = File('lib/screens/user/attendance_check_screen_view.dart').readAsStringSync();

  test('CGC-01 두 갈래에만 근무 상세 연결', () {
    final i = v.indexOf('] else if (gate.state == CheckInContractState.employerPending ||');
    expect(i, greaterThan(-1));
    final seg = v.substring(i, v.indexOf('] else if (gate.state == CheckInContractState.unknown) ...[', i));
    expect(seg.contains('gate.state == CheckInContractState.missing) ...['), isTrue);
    expect(seg.contains('DialogHelper.showSheet('), isTrue);
    expect(seg.contains('builder: (_) => ScheduleDetailDialog(application: work),'), isTrue);
    expect(seg.contains("const Text('근무 상세·연락처 보기')"), isTrue);
    // 일정 카드와 같은 목적지
    final card = File('lib/widgets/calendar/schedule_card.dart').readAsStringSync();
    expect(card.contains('builder: (context) => ScheduleDetailDialog('), isTrue);
  });

  test('CGC-02 문구', () {
    expect('근무가 가까우면 근무 상세에서 사업장 연락처를 확인해 주세요.'.allMatches(v).length, 2);
    expect(v.contains('사업장 관리자에게 문의해 주세요'), isFalse);
  });

  test('CGC-03 번호 있을 때만 전화하기', () {
    final d = File('lib/widgets/dialogs/schedule_detail_dialog.dart').readAsStringSync();
    expect(d.contains('if (bizPhone != null && bizPhone.isNotEmpty) ...['), isTrue);
    expect(d.contains("label: Text('전화하기  \$bizPhone'),"), isTrue);
  });
}
