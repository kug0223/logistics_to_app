/// [B2 · 개념 지도 판정 §1 행1 · B2 보조 계약 · 2026-12-07] 지원 마감 임박 · 남은 시간 · '곧 시작' 표기 한 곳.
///
///   임박(마감임박) — **닫히지 않은** 모집 단위(공고·슬롯·업무)의 **실제 지원 마감**까지 정확히 0 이상 · 24시간 이하.
///     · 닫힘은 호출부가 기존 공용 판정(CloseStateUtils · TOModel.isClosed · SlotModel 마감)으로 넘긴다 — 여기서 다시 만들지 않는다.
///       닫힘이 임박보다 먼저다. 마감 시각 null/불명 → 임박 아님.
///     · `inHours`/`inMinutes` 절삭값으로 임계를 비교하지 않는다(24시간 59분이 24시간으로 잘리던 사본 제거) — Duration 그대로 비교한다.
///     · 서버의 마감 경계는 `deadline < now` 이므로 정확히 같은 순간(0)은 아직 임박이다.
///   곧 시작 — 닫히지 않은 업무의 시작까지 0 초과 · 2시간 이하. 마감 대용이 아닌 보조정보이며 모집 상태 배지와 따로 보인다.
///   남은 시간 — 음수 null(호출부의 기존 마감 상태 표기) · 0 '마감 시각' · 1분 미만 '1분 미만 남음' ·
///     그 뒤 남은 총분을 내림해 24시간 이상 'n일 h시간 남음' · 1시간 이상 'h시간 m분 남음' · 그 아래 'm분 남음'(0인 하위 단위는 생략).
///   한 평가(닫힘·임박·남은 시간)는 같은 [now] 를 받는다 — 이 파일은 시계를 읽지 않는다.
///
///   재발 방지: test/arch/time_text_guard_test.dart — '마감임박' 리터럴 · 남은 시간 조립 · 임계 사본은 이 파일 밖에서 금지.
abstract final class DeadlineText {
  /// 임박 창 — 실제 지원 마감까지 24시간(포함).
  static const Duration imminentWindow = Duration(hours: 24);

  /// '곧 시작' 창 — 시작까지 2시간(포함 · 0 은 제외).
  static const Duration startingSoonWindow = Duration(hours: 2);

  /// 임박 배지 문구.
  static const String imminentLabel = '마감임박';

  /// 곧 시작 보조 문구.
  static const String startingSoonLabel = '곧 시작';

  /// 마감 정각 문구.
  static const String atDeadlineLabel = '마감 시각';

  /// 실제 지원 마감 [deadline] 이 [now] 기준 0 이상 · 24시간 이하이고 [closed] 가 아니면 true.
  static bool isImminent(DateTime? deadline, DateTime now, {required bool closed}) {
    if (closed || deadline == null) return false;
    final left = deadline.difference(now);
    return !left.isNegative && left <= imminentWindow;
  }

  /// 여러 열린 단위 중 하나라도 임박이면 true — [deadlines] 에는 **열린 단위의** 마감만 넣는다.
  static bool anyImminent(Iterable<DateTime?> deadlines, DateTime now) =>
      deadlines.any((d) => isImminent(d, now, closed: false));

  /// 시작 [start] 까지 0 초과 · 2시간 이하이고 [closed] 가 아니면 true.
  static bool isStartingSoon(DateTime? start, DateTime now, {required bool closed}) {
    if (closed || start == null) return false;
    final left = start.difference(now);
    return left > Duration.zero && left <= startingSoonWindow;
  }

  /// 남은 시간 문구. 지났으면(음수) null — 호출부가 기존 마감 상태 표기를 쓴다.
  static String? remaining(DateTime deadline, DateTime now) {
    final left = deadline.difference(now);
    if (left.isNegative) return null;
    if (left == Duration.zero) return atDeadlineLabel;
    if (left < const Duration(minutes: 1)) return '1분 미만 남음';
    final totalMinutes = left.inMinutes; // 내림
    final days = totalMinutes ~/ (24 * 60);
    final hours = (totalMinutes ~/ 60) % 24;
    final minutes = totalMinutes % 60;
    if (days > 0) return hours > 0 ? '$days일 $hours시간 남음' : '$days일 남음';
    if (hours > 0) return minutes > 0 ? '$hours시간 $minutes분 남음' : '$hours시간 남음';
    return '$minutes분 남음';
  }
}
