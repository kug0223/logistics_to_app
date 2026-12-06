// [12-06 FSM 판정 FSM_policy_bundle_decision_1 P1·P3·P4·P6] 사용자에게 막히거나 엇갈리는 길.
//   FU-1 P1 이미 '출근 확인'한 근무의 '출근 불가' → 기존 확정 취소로 잇기(응답 번복 0 · 누르기 전 취소 0 · 노쇼 = 서버)
//   FU-2 P3 재활성 확인창 = 승인 이력에 맞춘 결과(무조건 '공고 등록 가능' 약속 0) · 모델은 approvedAt 을 쓰지 않는다
//   FU-3 P4 기간 끝난 장기 관계 — 연장 결정 대기 안내 · 퇴사 요청은 종료일로(빈 달력 0 · 날짜 범위 확대 0)
//   FU-4 P6 반려·재등록 요청 신분증 = '완료' 아님(표시만 · 새 지원 gate 0)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/user_model.dart';

String _read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('FU-1 P1 확정 취소로 잇기', () {
    final a = _read('lib/screens/user/attendance_check_screen_actions.dart');
    final r = a.substring(a.indexOf('Future<void> _respondToReconfirm('));
    final gate = r.indexOf("if (r.outcome == ReconfirmOutcome.alreadyAnswered && r.answeredAs == 'confirmed' && response == 'declined') {");
    expect(gate, greaterThan(0));
    expect(gate, lessThan(r.indexOf('final line = r.line;')), reason: '안내보다 먼저 확정 취소 제안');
    final h = a.substring(a.indexOf('Future<void> _offerConfirmedCancelAfterReconfirm('));
    final ask = h.indexOf('DialogHelper.showConfirm(');
    final call = h.indexOf('_firestoreService.cancelConfirmedApplicationWithResult(work.id)');
    expect(ask, greaterThan(0));
    expect(call, greaterThan(ask), reason: '누르기 전 취소 0');
    expect(h, contains('if (!go || !mounted) {'));
    // [소급 C1] 결과판 — 확인창 동안 오프라인이어도 예외로 새지 않는다(bool 래퍼의 try 밖 assertOnline 미사용).
    expect(h, isNot(contains('_firestoreService.cancelConfirmedApplication(')));
    expect(h, contains('if (r.noShowApplied == true)'), reason: '노쇼 안내 = 서버 판정');
    expect(h, contains('} else if (r.outcomeUnknown) {'));
    expect(h.indexOf('await _loadTodayWorks();', call), greaterThan(call), reason: '어느 결과든 다시 읽기');
    // 서버는 응답을 바꾸지 않는다(번복 전이 신설 0).
    expect(_read('functions/src/application/cancel.ts'), contains('return {success: true, action: currentReconfirmStatus, alreadyProcessed: true};'));
  });

  test('FU-2 P3 재활성 확인창 = 승인 이력', () {
    final m = BusinessModel.fromMap({'name': 'n', 'ownerId': 'o', 'createdAt': {'_seconds': 1780000000}, 'approvedAt': {'_seconds': 1780000000}}, 'b1');
    expect(m.hasApprovalHistory, isTrue);
    expect(BusinessModel.fromMap({'name': 'n', 'ownerId': 'o', 'createdAt': {'_seconds': 1780000000}}, 'b2').hasApprovalHistory, isFalse);
    expect(m.copyWith(name: 'x').hasApprovalHistory, isTrue, reason: 'copyWith 가 이력을 잃지 않는다');
    expect(m.toMap().containsKey('approvedAt'), isFalse, reason: 'approvedAt 은 서버 전용');
    expect(m.toMap().containsKey('hasApprovalHistory'), isFalse);
    final s = _read('lib/screens/super_admin/all_businesses_screen.dart');
    expect(s, contains("item.business.hasApprovalHistory ? '재활성화 후 다시 공고를 등록할 수 있습니다.' : '승인 전에 비활성화된 사업장이라 재활성화하면 승인 대기로 돌아갑니다.'"));
    expect(_read('functions/src/business/closure.ts'), contains('const wasApproved = fresh.approvedAt != null;'));
  });

  test('FU-3 P4 기간 끝난 장기 관계', () {
    final st = _read('lib/screens/user/my_applications_screen_status.dart');
    // [12-06 N3b] 배너 조건은 공용 판정 하나(_showsContractEndedBanner) — 맥락 줄도 같은 판정으로 중복을 뺀다.
    expect(st, contains('renewalDecisionStateOf(app, _now()) == RenewalDecisionState.expired;'));
    expect(st, contains('if (_showsContractEndedBanner(app)) {'));
    expect(st, contains('계약 기간이 끝났어요 · 연장 여부를 사업장이 정하는 중이에요'));
    final d = _read('lib/widgets/dialogs/long_term_work_management_dialog.dart');
    final i = d.indexOf('Future<void> _handleResignRequest(');
    final b = d.substring(i, d.indexOf('requestResignation(', i));
    expect(b, contains('final resignDate = endedAlready\n          ? end\n          : await DatePickerBottomSheet.show('));
    expect(b, contains('minDate: AppClock.now(),'), reason: '진행 중 관계의 날짜 범위는 그대로(소급 확대 0)');
    expect(b, contains('ResignAutoApproval.isRetro('), reason: '지난 날짜 = 자동 승인 없이 검토(기존 계약)');
    // [소급 C2] 끝난 관계는 날짜를 보내지 않는다 → 서버가 저장된 종료일을 효력일로(30일 소급 제한과 충돌 0).
    expect(d, contains('resignDate: endedAlready ? null : resignDate,'));
    final srv = _read('functions/src/contract/termination.ts');
    expect(srv, contains('effectiveDate = workEndDate instanceof Timestamp ? workEndDate : requestedAt;'));
    expect(srv, contains('if (parsed.getTime() < thirtyDaysAgoMs) {'), reason: '서버 소급 제한은 그대로');
    // 확정 미지급분 정산·퇴사 버튼은 그대로 열려 있다.
    final c = _read('lib/screens/user/my_applications_screen_cards.dart');
    expect(c, contains('_buildInterimSettlementButton(app),'));
    expect(c, contains('_buildResignButton(app),'));
  });

  test('FU-4 P6 반려 신분증', () {
    UserModel u(String? state) => UserModel.fromMap({
          'uid': 'u', 'name': 'n', 'role': 'USER', 'idCardImagePath': 'id_cards/u/a.jpg',
          if (state != null) 'idCardDocumentState': state,
        }, 'u');
    expect(u('MANUAL_REJECTED').idCardNeedsReupload, isTrue);
    expect(u('REUPLOAD_REQUIRED').idCardNeedsReupload, isTrue);
    expect(u(null).idCardNeedsReupload, isFalse);
    final h = _read('lib/screens/user/user_home_cards.dart');
    expect(h, contains('final hasId = user.hasIdDocument && !idNeedsRedo;'));
    expect(h, contains("idNeedsRedo ? '다시 등록해 달라는 요청이 있어요'"));
    final p = _read('lib/screens/user/apply_prerequisites_screen.dart');
    expect(p, contains('return u != null && u.hasIdDocument && !u.idCardNeedsReupload;'));
    // 표시만 — 공용 준비 getter(지원 gate 쪽)는 그대로.
    final m = _read('lib/models/core/user_model.dart');
    final g = m.substring(m.indexOf('bool get hasApplicationDocumentsReady'));
    expect(g.substring(0, 400), isNot(contains('idCardNeedsReupload')));
  });
}
