/// [12-06 감사9 A9-03] 리컨펌(출근 재확인) 응답 결과판 — 화면이 서버 결과를 그대로 말하게 한다.
///
///   예전: 서비스가 bool 만 돌려줬다.
///   · 이미 '출근 확인'으로 응답한 근무에서 '출근 불가'를 누르면 서버는 취소 없이 alreadyProcessed 를 돌려줬는데,
///     화면은 '근무가 취소되었습니다'라고 말했다(실제로는 확정 그대로).
///   · 시간 초과(결과 모름)도 '처리에 실패했습니다'로 단정하고 목록을 다시 읽지 않았다.
///   · 오프라인 확인이 try 밖이라 예외가 화면까지 새어 나갔다.
library;

import '../../utils/network_checker.dart';
import '../../utils/server_reject_codes.dart';

enum ReconfirmOutcome {
  /// 이번 요청으로 반영됨.
  applied,

  /// 이미 응답된 근무 — [ReconfirmResult.answeredAs] 가 실제로 기록된 응답(새 서버).
  alreadyAnswered,

  /// 서버가 처리했는지 모른다 — 목록을 다시 읽는다.
  unknown,

  /// 보내지 못했거나 서버가 거절했다.
  rejected,
}

class ReconfirmResult {
  const ReconfirmResult._(this.outcome, {required this.response, this.answeredAs, this.rejectMessage});

  final ReconfirmOutcome outcome;

  /// 사용자가 누른 응답('confirmed' | 'declined').
  final String response;

  /// 이미 응답된 경우 서버가 알려 준 기존 응답.
  final String? answeredAs;
  final String? rejectMessage;

  factory ReconfirmResult.applied(String response) => ReconfirmResult._(ReconfirmOutcome.applied, response: response);

  factory ReconfirmResult.fromResponse(Map<String, dynamic> data, String response) {
    if (data['alreadyProcessed'] == true) {
      final a = data['action'];
      return ReconfirmResult._(ReconfirmOutcome.alreadyAnswered,
          response: response, answeredAs: a is String && a.isNotEmpty ? a : null);
    }
    return ReconfirmResult.applied(response);
  }

  factory ReconfirmResult.fromError(Object e, String response) {
    if (actionOutcomeUnknown(e)) return ReconfirmResult._(ReconfirmOutcome.unknown, response: response);
    return ReconfirmResult._(ReconfirmOutcome.rejected,
        response: response,
        rejectMessage: e is NetworkOfflineException
            ? e.message
            : adminActionErrorMessage(e, fallback: '처리하지 못했어요 · 잠시 뒤 다시 시도해 주세요'));
  }

  /// 이번 누름으로 근무가 취소됐는가(이미 취소돼 있던 것 포함) — 이때만 '근무가 취소되었습니다'.
  bool get canceled =>
      response == 'declined' &&
      (outcome == ReconfirmOutcome.applied ||
          (outcome == ReconfirmOutcome.alreadyAnswered && (answeredAs == null || answeredAs == 'declined')));

  /// 화면 한 줄. tone: success · info · error.
  ({String message, String tone}) get line => switch (outcome) {
        ReconfirmOutcome.applied => response == 'confirmed'
            ? (message: '출근 확인이 완료되었습니다!', tone: 'success')
            : (message: '근무가 취소되었습니다.', tone: 'info'),
        ReconfirmOutcome.alreadyAnswered => answeredAs != null && answeredAs != response
            ? (
                message: answeredAs == 'confirmed'
                    ? '이미 출근 확인으로 응답한 근무예요 · 근무는 취소되지 않았어요'
                    : '이미 출근 불가로 응답한 근무예요',
                tone: 'info'
              )
            : (message: '이미 응답한 근무예요', tone: 'info'),
        ReconfirmOutcome.unknown => (message: actionOutcomeUnknownReloadedMessage, tone: 'error'),
        ReconfirmOutcome.rejected => (message: rejectMessage ?? '처리하지 못했어요', tone: 'error'),
      };
}
