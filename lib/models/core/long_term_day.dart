import '../../time/kst.dart';
import 'application_model.dart';

/// [B1 · P3 2026-12-07] 장기 약속이 그 KST 날짜에 **근무일인가** — 앱 쪽 한 곳.
///
///   서버 정본 `functions/src/commitment_dates.ts` 의 `longTermEligibleOnDay` 와 **같은 규칙·같은 이유 값**이다
///   (서버는 읽기만 했고 바꾸지 않았다 · 사례 표는 test/long_term_day_test.dart 가 서버 시험을 그대로 옮겼다).
///
///     effectiveStart = desiredStartDate ?? workDate — 희망일이 **없을 때만** confirmedAt(KST 일)이 늦으면 그 날
///     effectiveEnd   = actualResignDate ?? workEndDate (양끝 포함) · 종료를 모르면 근무일이 아니다(NO_END —
///                      모르는 기간으로 근무·금액을 만들지 않는다)
///     추가근무일(extraWorkDates)이 휴무일(leaveDates)보다 먼저다 · 그 밖에는 workDays(한글 요일) 멤버십
///
///   지원서 상태(확정·대기)는 보지 않는다 — 상태 gate 는 호출부 몫이다(서버와 같다).
///   날짜는 모두 KST 달력일로 비교한다(기기 시간대 무관).
///
///   이번에 이 함수를 쓰는 곳: 근로자 수입 회차 펼치기(`WorkerEarnings`) — 홈·수입 현황·내 일정 요약(확정 근무 회차 수 포함)이 그 결과를 쓴다.
///   나머지 앱 사본(ApplicationModel.isWorkingOnDate 등)은 B1 후속 대상이다.
enum LongTermDayReason {
  eligible,
  beforeStart,
  afterResign,
  afterEnd,
  noEnd,
  leave,
  nonWorkday,
}

abstract final class LongTermDay {
  /// 장기 약속의 효력 시작일(KST 근무일 키).
  static DateTime effectiveStart(ApplicationModel app) {
    final desired = app.desiredStartDate;
    var start = Kst.dayOf(desired ?? app.workDate);
    if (desired == null && app.confirmedAt != null) {
      final c = Kst.dayOf(app.confirmedAt!);
      if (c.isAfter(start)) start = c;
    }
    return start;
  }

  /// [day](시각 또는 근무일 키)의 판정과 이유.
  static LongTermDayReason verdict(ApplicationModel app, DateTime day) {
    final d = Kst.dayOf(day);
    if (d.isBefore(effectiveStart(app))) return LongTermDayReason.beforeStart;

    final resign = app.actualResignDate;
    final end = resign ?? app.workEndDate;
    if (end == null) return LongTermDayReason.noEnd;
    if (d.isAfter(Kst.dayOf(end))) {
      return resign != null ? LongTermDayReason.afterResign : LongTermDayReason.afterEnd;
    }

    bool has(List<DateTime>? list) => list != null && list.any((x) => Kst.dayOf(x) == d);
    if (has(app.extraWorkDates)) return LongTermDayReason.eligible;
    if (has(app.leaveDates)) return LongTermDayReason.leave;

    final wd = app.workDays;
    if (wd == null || wd.isEmpty || !wd.contains(Kst.weekdayKo(d))) {
      return LongTermDayReason.nonWorkday;
    }
    return LongTermDayReason.eligible;
  }

  /// 그 날 근무일인가.
  static bool isWorkDay(ApplicationModel app, DateTime day) =>
      verdict(app, day) == LongTermDayReason.eligible;

  /// KST [year]년 [month]월 안의 근무일 키 목록(오름차순).
  static List<DateTime> workDaysInMonth(ApplicationModel app, int year, int month) {
    final out = <DateTime>[];
    var d = DateTime.utc(year, month, 1);
    while (d.month == month) {
      if (isWorkDay(app, d)) out.add(d);
      d = Kst.addDays(d, 1);
    }
    return out;
  }
}
