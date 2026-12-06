// [12-06 감사9] 근로자 홈·일자리·일정 — 화면이 서버 결과를 그대로 말하는가.
//   WF-1 A9-03 리컨펌 결과판 — 이미 '출근 확인'인 근무의 '출근 불가'를 취소로 말하지 않는다 · 결과 모름 ≠ 실패
//   WF-2 A9-03 서버는 기록된 응답을 돌려준다 · 서비스 오프라인 확인은 결과판 안 · 없는 코드 'already-processed' 0
//   WF-3 A9-02 확정 취소 노쇼 안내 = 서버 판정(shouldApplyNoShowPenalty) 우선
//   WF-4 A9-04 신분증 열람 승인·거절 — 이미 처리·실패를 false 로 접지 않는다
//   WF-5 A9-05 대기 지원 취소 — 상태 덮어쓰기 0 · 다시 읽기 · 중복 성공 토스트 0
//   WF-6 A9-06 게시 만료 = 서버와 같은 순간 기준
//   WF-7 A9-07 연장 제안 서비스가 서버 예외를 감싸지 않는다
//   WF-8 A9-01 초대 수락 결과 모름 = 단정 0 · 계정 다시 읽기
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/services/firestore/reconfirm_result.dart';
import 'package:ALfit/utils/network_checker.dart';
import 'package:ALfit/utils/server_reject_codes.dart';

String _read(String p) => File(p).readAsStringSync();

void main() {
  test('WF-1 리컨펌 결과판', () {
    final cross = ReconfirmResult.fromResponse({'alreadyProcessed': true, 'action': 'confirmed'}, 'declined');
    expect(cross.outcome, ReconfirmOutcome.alreadyAnswered);
    expect(cross.canceled, isFalse);
    expect(cross.line.message, contains('취소되지 않았어요'));
    expect(cross.line.message, isNot(contains('근무가 취소되었습니다')));

    final applied = ReconfirmResult.fromResponse({'success': true, 'action': 'declined'}, 'declined');
    expect(applied.canceled, isTrue);
    expect(applied.line, (message: '근무가 취소되었습니다.', tone: 'info'));
    expect(ReconfirmResult.fromResponse({}, 'confirmed').line.tone, 'success');

    final again = ReconfirmResult.fromResponse({'alreadyProcessed': true, 'action': 'declined'}, 'declined');
    expect(again.canceled, isTrue, reason: '이미 취소된 근무의 재응답');

    final unknown = ReconfirmResult.fromError(FirebaseFunctionsException(code: 'deadline-exceeded', message: ''), 'declined');
    expect(unknown.outcome, ReconfirmOutcome.unknown);
    expect(unknown.line.message, actionOutcomeUnknownReloadedMessage);

    final offline = ReconfirmResult.fromError(const NetworkOfflineException('인터넷 연결이 필요합니다.'), 'confirmed');
    expect(offline.outcome, ReconfirmOutcome.rejected);
    expect(offline.line.message, '인터넷 연결이 필요합니다.');
  });

  test('WF-2 서버·서비스 계약', () {
    final srv = _read('functions/src/application/cancel.ts');
    expect(srv, contains('return {success: true, action: currentReconfirmStatus, alreadyProcessed: true};'));
    expect(srv, isNot(contains('return {success: true, action: response, alreadyProcessed: true};')));
    final svc = _read('lib/services/firestore/application_status_firestore.dart');
    final i = svc.indexOf('Future<ReconfirmResult> respondToReconfirm(');
    final body = svc.substring(i, svc.indexOf('Future<bool?> releaseNoshowSeat', i)); // [12-06 FSM B4] null = 결과 모름
    expect(body, isNot(contains("'already-processed'")));
    expect(body.indexOf('try {'), lessThan(body.indexOf('assertOnline(')), reason: '오프라인 확인이 결과판 안');
    expect(body, isNot(contains('ToastHelper')), reason: '안내는 화면이 한 번');
    final screen = _read('lib/screens/user/attendance_check_screen_actions.dart');
    final s = screen.substring(screen.indexOf('Future<void> _respondToReconfirm('));
    expect(s, contains('await _loadTodayWorks();'));
    expect(s, contains('final line = r.line;'));
  });

  test('WF-3 확정 취소 노쇼 안내 = 서버 판정', () {
    expect(const ConfirmCancelResult.succeeded(noShowApplied: true).noShowApplied, isTrue);
    expect(const ConfirmCancelResult.succeeded().noShowApplied, isNull);
    final svc = _read('lib/services/firestore/application_status_firestore.dart');
    expect(svc, contains("return ConfirmCancelResult.succeeded(noShowApplied: cfData['shouldApplyNoShowPenalty'] as bool?);"));
    expect(svc, contains('if (r.success) onSucceeded?.call(r.noShowApplied);'));
    final w = _read('lib/widgets/dialogs/apply/apply_work_dialog_actions.dart');
    expect(w, contains('final penalized = serverNoShow ?? hasPenalty;'));
    final tail = w.substring(w.indexOf('final penalized = serverNoShow ?? hasPenalty;'));
    expect(tail.substring(0, 2400), isNot(contains('if (hasPenalty)')), reason: '노쇼 수·안내는 서버 판정으로');
    expect(_read('functions/src/application/cancel.ts'), contains('shouldApplyNoShowPenalty: noShowEquivalent,'));
  });

  test('WF-4 신분증 열람 승인·거절 접기 0', () {
    final svc = _read('lib/services/firestore/id_card_firestore.dart');
    for (final fn in ['Future<bool> approveIdCardAccessRequest(', 'Future<bool> rejectIdCardAccessRequest(']) {
      final i = svc.indexOf(fn);
      final b = svc.substring(i, svc.indexOf('\n  }', i));
      expect(b, isNot(contains('catch')), reason: fn);
      expect(b, contains("return result['alreadyHandled'] != true;"), reason: fn);
    }
    final d = _read('lib/screens/user/dialogs/my_requests_dialog.dart');
    expect(d, contains("requestActionErrorMessage(e, action: '열람 승인')"));
    expect(d, contains("requestActionErrorMessage(e, action: '열람 거절')"));
    expect(d, isNot(contains("ToastHelper.showError('승인 실패')")));
    expect(d, isNot(contains("ToastHelper.showError('거절 실패')")));
  });

  test('WF-5 대기 지원 취소', () {
    final a = _read('lib/screens/user/my_applications_screen_actions.dart');
    final i = a.indexOf('Future<void> _cancelApplication(String applicationId)');
    final b = a.substring(i, a.indexOf('\n  }\n', i));
    expect(b, isNot(contains('copyWith(status: AppStatus.canceled)')));
    expect(b, contains('unawaited(_loadApplications());'));
    final j = _read('lib/screens/common/job_posting_my_application.dart');
    expect(j, isNot(contains("ToastHelper.showSuccess('지원을 취소했어요.');")), reason: '서비스가 이미 안내');
  });

  test('WF-6 게시 만료 = 서버 순간 기준', () {
    final m = _read('lib/models/core/to_model.dart');
    final i = m.indexOf('bool get isPostingExpired {');
    final b = m.substring(i, m.indexOf('\n  }', i));
    expect(b, contains('return d.isBefore(AppClock.now());'));
    expect(b, isNot(contains('toKstDate')));
    expect(_read('functions/src/application/apply_to.ts'), contains('publishEndDateTs.toDate() < new Date()'));
  });

  test('WF-7 연장 제안 서비스 감싸기 0', () {
    final svc = _read('lib/services/firestore/application_status_firestore.dart');
    expect(svc, isNot(contains("throw Exception(e.message ?? '연장")));
    expect(_read('lib/screens/user/renewal_proposal_screen.dart'), contains("adminActionFailureMessage(e, fallback: '연장 제안을 수락하지 못했어요')"));
  });

  test('WF-8 초대 수락 결과 모름', () {
    final n = _read('lib/screens/common/notification_screen_destinations.dart');
    final i = n.indexOf('await MemberService().acceptInvitation(invitation);');
    final b = n.substring(i, i + 700);
    expect(b, contains('if (!actionOutcomeUnknown(e)) rethrow;'));
    expect(b, contains('refreshUserData()'));
  });
}
