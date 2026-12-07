// [12-07 B4 · 개념 지도 C4] 일괄 처리 건별 결과 수집기.
//
//   예전: 일괄 루프 안의 catch 가 예외를 버리고 false·'failed'·(success: false) 만 돌려줬다.
//   서버가 한국어로 말해 준 사유('서명 전이라 제안할 수 없어요' 등)가 '1명 실패'로 사라졌다(D1 · D4-1 과 같은 뿌리).
//   이제 건별 실패는 여기 한 곳에서 '이름 · 사유' 로 남긴다. 사유 문장은 공용 처리
//   ([actionErrorMessage] · [wageActionErrorMessage])만 만든다 — 화면이 서버 문구를 직접 붙이지 않는다.
//   결과 모름(시간 초과 등)·이미 처리됨이면 [mayHaveApplied] 를 세워 화면이 목록을 다시 읽게 한다.
library;

import 'server_reject_codes.dart';

/// 건별 실패 한 줄 — 화면에는 [line]('이름 · 사유')으로 보인다.
class BatchFailure {
  final String id;
  final String name;
  final String reason;
  const BatchFailure({required this.id, required this.name, required this.reason});

  String get line => '$name · $reason';
}

/// 일괄 처리 결과 — 성공 · 이미 처리됨 · 실패(이름 · 사유) · 결과가 바뀌었을 수 있음.
///   `Future.wait` 안에서 여러 건이 동시에 기록해도 된다(단일 isolate · await 사이 원자적 추가).
class BatchOutcome {
  final List<String> doneIds = [];
  final List<String> alreadyIds = [];
  final List<BatchFailure> failures = [];

  /// 실패 가운데 서버가 실제로 처리했을 수 있는 건이 있다 — 화면은 목록을 다시 읽어야 한다.
  bool mayHaveApplied = false;

  void done(String id) => doneIds.add(id);

  /// 서버가 '이미 처리됨'이라고 답한 건 — 실패가 아니다. 지금 상태는 모르므로 다시 읽게 한다.
  void already(String id) {
    alreadyIds.add(id);
    mayHaveApplied = true;
  }

  /// 예외가 아닌 실패(보내기 전 조건 미충족 등) — 사유를 직접 적는다.
  void fail(String id, {required String name, required String reason}) =>
      failures.add(BatchFailure(id: id, name: name, reason: reason));

  /// 예외로 끝난 건 — 사유는 공용 처리([batchItemErrorMessage])로 만든다.
  ///   [message] 를 주면 그 공용 함수(예: [wageActionErrorMessage])를 쓴다.
  ///   [mayHaveAppliedOf] 기본 = [actionOutcomeUnknown](결과 모름이면 다시 읽기).
  void failWith(
    String id, {
    required String name,
    required Object error,
    String fallback = '처리하지 못했어요 · 잠시 뒤 다시 시도해 주세요',
    String Function(Object error)? message,
    bool Function(Object error)? mayHaveAppliedOf,
  }) {
    // 서버 응답을 못 받은 건(시간 초과 등)은 '못 했다'고 단정하지 않는다 — 화면이 목록을 다시 읽는다(mayHaveApplied).
    final reason = message != null ? message(error) : batchItemErrorMessage(error, fallback: fallback);
    failures.add(BatchFailure(id: id, name: name, reason: reason));
    if ((mayHaveAppliedOf ?? actionOutcomeUnknown)(error)) mayHaveApplied = true;
  }

  int get doneCount => doneIds.length;
  int get alreadyCount => alreadyIds.length;
  int get failCount => failures.length;
  bool get hasFailures => failures.isNotEmpty;

  /// 실패 목록 화면용 줄('이름 · 사유').
  List<String> get failedLines => [for (final f in failures) f.line];
}
