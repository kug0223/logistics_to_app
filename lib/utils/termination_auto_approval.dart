import '../presentation/dday_text.dart';
import '../time/kst.dart';

/// 대기 중 계약해지 요청의 자동 승인 일정 상태.
enum TerminationAutoApprovalKind {
  /// 자동 승인 경계(KST 자정) 전.
  scheduled,

  /// 경계가 지났는데 아직 PENDING — 서버 자정 처리(00:00–00:09)를 기다린다. 승인 완료로 합성하지 않는다.
  awaitingProcessing,

  /// 경계도 요청 시각도 모른다.
  unknown,
}

/// [B6 · 개념 지도 판정 §2 · 2026-12-07] 계약해지 자동 승인 일정 — **서버 경계 하나**를 보여 준다.
///
///   서버가 요청 거래에서 저장한 `terminationAutoApproveAt = ceilKSTMidnight(r + 72h)` 를 쓴다.
///   필드가 없는 옛 요청은 같은 원본 r(terminationRequestedAt)로 **서버 공용식**을 계산한다(functions/src/termination_agg.ts).
///   r 도 모르면 '자동 승인일 확인 필요' — 현재 시각으로 과거 요청을 만들지 않는다.
///   예) 12/7 10:00 KST 요청 → 12/11 00:00 · 12/7 00:00 정각 요청 → 12/10 00:00 (하루 앞당기지 않는다).
///   예전 화면 사본(관리자 `3 − KST날짜차` · 근로자 `3 − 경과일수`)을 대신한다.
class TerminationAutoApproval {
  final TerminationAutoApprovalKind kind;

  /// 자동 승인 경계 시각(KST 자정 instant). [TerminationAutoApprovalKind.unknown] 이면 null.
  final DateTime? autoApproveAt;

  /// 오늘(KST)부터 경계 날짜까지 KST 날짜 차(`Kst.daysFromToday`). unknown 이면 0.
  final int daysFromToday;

  const TerminationAutoApproval._(this.kind, this.autoApproveAt, this.daysFromToday);

  static const Duration _delay = Duration(hours: 72);

  /// 서버 공용식 ceilKSTMidnight(r + 72h) — 정확히 KST 자정이면 그대로, 아니면 다음 KST 자정.
  static DateTime serverAutoApproveAt(DateTime requestedAt) {
    final t = requestedAt.toUtc().add(_delay);
    final start = Kst.startOf(t);
    return t.isAtSameMomentAs(start) ? start : Kst.nextMidnight(t);
  }

  factory TerminationAutoApproval.of({
    required DateTime? autoApproveAt,
    required DateTime? requestedAt,
    required DateTime now,
  }) {
    final at = autoApproveAt ?? (requestedAt == null ? null : serverAutoApproveAt(requestedAt));
    if (at == null) {
      return const TerminationAutoApproval._(TerminationAutoApprovalKind.unknown, null, 0);
    }
    final n = Kst.daysFromToday(at, now: now);
    if (!now.isBefore(at)) {
      return TerminationAutoApproval._(TerminationAutoApprovalKind.awaitingProcessing, at, n);
    }
    return TerminationAutoApproval._(TerminationAutoApprovalKind.scheduled, at, n);
  }

  /// 경계 날짜 'M/D 0시'(KST).
  String get dueLabel {
    final at = autoApproveAt;
    if (at == null) return '';
    final d = Kst.dayOf(at);
    return '${d.month}/${d.day} 0시';
  }

  /// 한 줄 표기 — 근로자 요청 카드 칩 · 관리자 해지 배너 공용.
  String get text => switch (kind) {
        TerminationAutoApprovalKind.scheduled => '자동 승인 ${DdayText.of(daysFromToday)} · $dueLabel',
        TerminationAutoApprovalKind.awaitingProcessing =>
          daysFromToday < 0 ? '자동 승인 처리 대기 · ${DdayText.of(daysFromToday)}' : '자동 승인 처리 대기',
        TerminationAutoApprovalKind.unknown => '자동 승인일 확인 필요',
      };
}
