import '../time/kst.dart';

/// [B2 · 개념 지도 판정 §1 행2 · 2026-12-07] 상대 시각('n분 전') 표기 한 곳.
///
///   경과 = [now] − 시각(instant 차 · KST 자정 횟수 아님). n 은 그 단위의 내림값.
///     < 1분 '방금 전' · < 1시간 'n분 전' · < 24시간 'n시간 전' · < 168시간 'n일 전' · 168시간 이상 KST 절대 날짜.
///   절대 날짜 — [now] 의 KST 연도와 같으면 `M/D`, 다르면 `YYYY/M/D`.
///     [dateTime] 역할(기존 지원/초대 표기)은 뒤에 KST `HH:mm` 을 붙인다.
///   미래 시각은 **표시 경과만** 0 으로 제한해 '방금 전'(저장 원본은 그대로).
///   결측(null)은 now/0 으로 채우지 않는다 — null 을 돌려주고 호출부가 메타를 숨긴다(초대는 '초대' 만 남기는 기존 fallback).
///   한 평가는 같은 [now] 를 쓴다 — 이 파일은 시계를 읽지 않는다.
///
///   재발 방지: test/arch/time_text_guard_test.dart — 'n분 전' 조립은 이 파일 밖에서 금지.
abstract final class RelativeTimeText {
  /// 절대 날짜로 바뀌는 경과(포함) — 7일.
  static const Duration absoluteAfter = Duration(hours: 168);

  static const String justNow = '방금 전';

  /// 상대 시각. [at] 이 null 이면 null.
  ///   [withTime] — 168시간 이상일 때 KST `HH:mm` 을 붙인다(지원/초대 시각의 기존 dateTime 역할).
  static String? ago(DateTime? at, DateTime now, {bool withTime = false}) {
    if (at == null) return null;
    var elapsed = now.difference(at);
    if (elapsed.isNegative) elapsed = Duration.zero; // 미래 → 표시 경과만 0
    if (elapsed < const Duration(minutes: 1)) return justNow;
    if (elapsed < const Duration(hours: 1)) return '${elapsed.inMinutes}분 전';
    if (elapsed < const Duration(hours: 24)) return '${elapsed.inHours}시간 전';
    if (elapsed < absoluteAfter) return '${elapsed.inDays}일 전';
    return withTime ? dateTime(at, now) : date(at, now);
  }

  /// 이름 붙은 상대 시각 — `'$label ${ago}'`(예: '지원 3분 전'). [at] 이 null 이면 null.
  static String? labeled(String label, DateTime? at, DateTime now, {bool withTime = false}) {
    final rel = ago(at, now, withTime: withTime);
    return rel == null ? null : '$label $rel';
  }

  /// KST 절대 날짜 — [now] 와 같은 KST 연도면 `M/D`, 아니면 `YYYY/M/D`.
  static String date(DateTime at, DateTime now) {
    final w = Kst.wall(at);
    final sameYear = w.year == Kst.wall(now).year;
    return sameYear ? '${w.month}/${w.day}' : '${w.year}/${w.month}/${w.day}';
  }

  /// KST 절대 날짜 + `HH:mm`.
  static String dateTime(DateTime at, DateTime now) {
    final w = Kst.wall(at);
    final hh = w.hour.toString().padLeft(2, '0');
    final mm = w.minute.toString().padLeft(2, '0');
    return '${date(at, now)} $hh:$mm';
  }
}
