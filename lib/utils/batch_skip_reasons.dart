/// [12-06 FSM P11 · 판정 FSM_policy_bundle_decision_1 P11] 일괄 노쇼 결과의 건너뜀 이유 → 화면 문구.
///
///   예전: 서버는 보호·이미 처리·오류를 이유 없이 `skipped` 로 접었고, 앱은 이유를 추측했다
///   (노쇼 취소는 모든 제외를 '이체 완료 건'이라 말했다). 이제 서버가 `skippedReasons{id: 이유}` 를 함께 돌려주고
///   (추가 필드 · 옛 `skipped` 의미 그대로), 앱은 그 이유만 말한다. 이유가 없는 옛 응답은 호출부의 기존 문구.
library;

/// 이유 코드 → 사람이 읽는 묶음 이름. 모르는 코드는 '처리하지 못한'으로(추측 0).
const Map<String, String> noShowSkipReasonLabels = {
  'already_no_show': '이미 노쇼로 처리된',
  'not_no_show': '노쇼 상태가 아닌',
  'before_judgeable': '아직 미출근으로 확정할 시각이 아닌',
  'start_unknown': '근무 시작 시각을 확인하지 못한',
  'checked_in': '출근 기록이 있는',
  'wage_locked': '급여가 확정·이체된',
  'not_work_day': '근무일이 아닌',
  'not_eligible': '대상 정보가 맞지 않는',
  'not_found': '근태 기록을 찾지 못한',
  'error': '처리하지 못한',
};

/// 이미 목표 상태라 '제외'가 아닌 것(멱등 성공) — 경고가 아니라 안내로 말한다.
const Set<String> noShowIdempotentReasons = {'already_no_show', 'not_no_show'};

/// 결과 → (안내 · 경고). 서버가 이유를 안 줬으면 null 둘 다(호출부가 옛 문구를 쓴다).
({String? info, String? warning})? noShowSkipSummary(Map<String, dynamic> result) {
  final raw = result['skippedReasons'];
  if (raw is! Map || raw.isEmpty) return null;
  final counts = <String, int>{};
  for (final v in raw.values) {
    final code = noShowSkipReasonLabels.containsKey('$v') ? '$v' : 'error';
    counts[code] = (counts[code] ?? 0) + 1;
  }
  String join(Iterable<String> codes) =>
      codes.map((c) => '${noShowSkipReasonLabels[c]} ${counts[c]}명').join(' · ');
  final idem = noShowSkipReasonLabels.keys.where((c) => counts.containsKey(c) && noShowIdempotentReasons.contains(c));
  final rest = noShowSkipReasonLabels.keys.where((c) => counts.containsKey(c) && !noShowIdempotentReasons.contains(c));
  return (
    info: idem.isEmpty ? null : '${join(idem)}은 그대로 두었어요',
    warning: rest.isEmpty ? null : '제외 — ${join(rest)}${counts.containsKey('error') ? ' (다시 시도해 주세요)' : ''}',
  );
}
