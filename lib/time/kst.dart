import 'package:intl/intl.dart';

import 'app_clock.dart';

/// [A6 TIME] 한국 사업장 달력(KST, UTC+9 · 일광절약 없음) 계산의 한 곳 — 기기 시간대와 무관하다.
///
///   두 가지 값만 다룬다.
///     · **시각(instant)** — 절대 시각. 저장된 DATE_ONLY(`slot.date` · `workDate`)는 그 날의 KST 자정 시각이다.
///     · **근무일 키** — `DateTime.utc(y, m, d)`. 성분이 곧 KST 달력일이고 비교·Map 키로 쓴다.
///       이 키를 시각으로 다루지 않는다(시각이 필요하면 [startOf]).
///   이 파일이 돌려주는 시각은 모두 UTC 표현이다. 같은 시각인지 볼 때는 `==` 대신 `isAtSameMomentAs` 를 쓴다
///   (옛 홈 도우미는 local 표현을 돌려줬다 — `==` 로 섞어 비교하면 같은 시각이어도 false).
///
///   기기 local 생성자 `DateTime(y, m, d)` · `.toLocal()` 성분 · `DateFormat(..).format(시각)` 은 KST 가 아닌 기기에서
///   날짜가 밀린다 — 구조 시험 test/arch/clock_guard_test.dart 가 이 파일 밖의 그 꼴을 막는다.
///   옛 도우미(FormatHelper.toKstDate · kstDayRange · kstMonthRange · home* 등)는 ③ 에서 이 위로 옮기고 지운다.
abstract final class Kst {
  /// KST = UTC+9(일광절약 없음).
  static const Duration offset = Duration(hours: 9);
  static const Duration _day = Duration(days: 1);

  /// 월요일부터.
  static const List<String> weekdaysKo = ['월', '화', '수', '목', '금', '토', '일'];

  // ───────────────────────────── 변환 ─────────────────────────────

  /// 시각 → KST 벽시계 성분(UTC 표현에 KST 성분을 담은 값). **성분 읽기·표시 전용** — 이 값을 시각으로 비교하지 않는다.
  static DateTime wall(DateTime instant) => instant.toUtc().add(offset);

  /// 시각 → 그 시각의 KST 근무일 키. 근무일 키를 넣으면 그대로 돌려준다.
  static DateTime dayOf(DateTime instant) {
    final w = wall(instant);
    return DateTime.utc(w.year, w.month, w.day);
  }

  /// 달력에서 고른 날(연·월·일 **성분**)·키 → 근무일 키. 시각을 거치지 않는다(기기 local 자정 값도 성분 그대로).
  static DateTime dayOfCivil(DateTime civil) => DateTime.utc(civil.year, civil.month, civil.day);

  /// 연·월·일 → 근무일 키. 없는 날짜(2월 30일 · 13월)는 null — 넘친 값을 다음 달로 굴리지 않는다.
  static DateTime? dayOfYmd(int year, int month, int day) {
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final k = DateTime.utc(year, month, day);
    return (k.year == year && k.month == month && k.day == day) ? k : null;
  }

  /// `'YYYY-MM-DD'`(서버·공고 `dates` 형식) → 근무일 키. 형식이 어긋나거나 없는 날짜면 null.
  static DateTime? parseDayKey(String? ymd) {
    if (ymd == null) return null;
    final m = _ymd.firstMatch(ymd.trim());
    if (m == null) return null;
    return dayOfYmd(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
  }

  static final RegExp _ymd = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

  /// 시각·근무일 키 → `'YYYY-MM-DD'`(KST).
  static String dayKey(DateTime instantOrDay) {
    final d = dayOf(instantOrDay);
    return '${_four(d.year)}-${_two(d.month)}-${_two(d.day)}';
  }

  /// 근무일 키 꼴인가(UTC 표현 · 자정).
  static bool isDayKey(DateTime d) =>
      d.isUtc && d.hour == 0 && d.minute == 0 && d.second == 0 && d.millisecond == 0 && d.microsecond == 0;

  // ───────────────────────────── 오늘 ─────────────────────────────

  /// 오늘(KST) 근무일 키. [now] 를 주지 않으면 [AppClock.now].
  static DateTime today({DateTime? now}) => dayOf(now ?? AppClock.now());

  /// 오늘(KST) `'YYYY-MM-DD'`.
  static String todayKey({DateTime? now}) => dayKey(now ?? AppClock.now());

  /// 그 시각·키가 오늘(KST)인가.
  static bool isToday(DateTime instantOrDay, {DateTime? now}) => dayOf(instantOrDay) == today(now: now);

  /// 두 시각·키 사이의 KST 달력일 수(to − from). 같은 날 0 · 다음 날 1 · 전날 −1.
  static int daysBetween(DateTime from, DateTime to) => dayOf(to).difference(dayOf(from)).inDays;

  /// 오늘(KST)로부터 그 날까지 며칠(내일 1 · 어제 −1).
  static int daysFromToday(DateTime instantOrDay, {DateTime? now}) =>
      daysBetween(now ?? AppClock.now(), instantOrDay);

  /// 근무일 키 + n 일(월·연 넘김 포함 · 키로 돌려줌).
  static DateTime addDays(DateTime instantOrDay, int days) {
    final d = dayOf(instantOrDay);
    return DateTime.utc(d.year, d.month, d.day + days);
  }

  // ─────────────────────────── 자정 경계 ───────────────────────────

  /// 그 근무일(또는 그 시각이 속한 날)의 KST 00:00 시각 — 저장소 DATE_ONLY 관례 · 서버 `srvKstDayStartMs` 와 같은 값.
  static DateTime startOf(DateTime instantOrDay) => dayOf(instantOrDay).subtract(offset);

  /// 연·월·일 → 그 날 KST 00:00 시각(성분은 넘침 허용 — 13월 = 다음 해 1월).
  static DateTime midnightOf(int year, int month, int day) => DateTime.utc(year, month, day).subtract(offset);

  /// `[그 날 KST 00:00, 다음 날 KST 00:00)` 시각 쌍 — 하루 범위 질의에 쓴다.
  static ({DateTime start, DateTime end}) dayRange(DateTime instantOrDay) {
    final start = startOf(instantOrDay);
    return (start: start, end: start.add(_day));
  }

  /// 그 시각 다음의 KST 자정(다음 근무일 시작) 시각.
  static DateTime nextMidnight(DateTime instant) => dayRange(instant).end;

  /// `'HH:MM'`(KST 벽시계) → 00:00 부터 분. 형식이 어긋나면 null. [allow24] 면 `24:00`(=1440) 허용.
  static int? parseMinutes(String? hhmm, {bool allow24 = false}) {
    if (hhmm == null) return null;
    final m = _hm.firstMatch(hhmm.trim());
    if (m == null) return null;
    final h = int.parse(m.group(1)!), mi = int.parse(m.group(2)!);
    if (mi > 59) return null;
    if (h == 24 && mi == 0 && allow24) return 1440;
    if (h > 23) return null;
    return h * 60 + mi;
  }

  static final RegExp _hm = RegExp(r'^(\d{1,2}):(\d{2})$');

  // ── [U2] 느슨한 'H:M' 읽기 — 옛 화면·서비스 사본(`split(':')` + int.parse)의 공용 자리 ──
  //   엄격한 [parseMinutes] 와 달리 자릿수·범위 검사가 없다(옛 사본 결과를 그대로 두려고).
  //   ':' 로 나눈 앞 두 칸만 본다 — 'HH:MM:SS' 의 초는 무시. 잘못된 입력의 폴백은 호출부가 정한다.
  //   lib 에서 `split(':')` 는 이 파일만 쓴다(test/arch/hhmm_parse_guard_test.dart).

  /// [s] 를 ':' 로 나눈 칸 수와 앞 두 칸 원문(두 번째 칸이 없으면 null).
  static ({int count, String h, String? m}) hmText(String s) {
    final p = s.split(':');
    return (count: p.length, h: p[0], m: p.length > 1 ? p[1] : null);
  }

  /// [hmText] 앞 두 칸을 각각 `int.tryParse` — 칸별 실패(또는 칸 없음)는 그 칸만 null.
  static ({int count, int? h, int? m}) hmFields(String s) {
    final t = hmText(s);
    final m = t.m;
    return (count: t.count, h: int.tryParse(t.h), m: m == null ? null : int.tryParse(m));
  }

  /// 앞 두 칸이 모두 정수면 `h * 60 + m`(범위 검사 없음 · 'H:MM'·'HH:MM:SS' 허용), 아니면 null.
  /// [exact] 면 칸이 정확히 두 개('HH:MM')일 때만.
  static int? parseMinutesLoose(String? s, {bool exact = false}) {
    if (s == null) return null;
    final f = hmFields(s);
    if (f.count < 2 || (exact && f.count != 2)) return null;
    final h = f.h, m = f.m;
    return (h == null || m == null) ? null : h * 60 + m;
  }

  /// [parseMinutesLoose] 와 같은 값이되 못 읽으면 옛 `int.parse` 사본과 같은 예외
  /// (숫자 아님 = FormatException · ':' 없음 = RangeError).
  static int parseMinutesLooseOrThrow(String s) {
    final p = s.split(':');
    return int.parse(p[0]) * 60 + int.parse(p[1]);
  }

  /// 예정 회차 시작~종료 길이(분). 종료가 시작보다 이르면 다음 날 종료(+1440 · 밤샘).
  /// 한쪽이라도 못 읽거나 시작 == 종료(유효하지 않은 회차 · [B5 · 12-07 invalid])면 null. 읽기 규칙은 [parseMinutesLoose].
  static int? spanMinutes(String? start, String? end) {
    final s = parseMinutesLoose(start), e = parseMinutesLoose(end);
    if (s == null || e == null) return null;
    final em = scheduledEndMinutes(s, e);
    return em == null ? null : em - s;
  }

  /// 'HH:MM:SS' → 'HH:MM'(앞 두 칸). ':' 가 없으면 그대로 · null 이면 null.
  static T trimToHm<T extends String?>(T s) {
    if (s == null) return s;
    return s.split(':').take(2).join(':') as T;
  }

  /// 근무일 + `'HH:MM'`(KST 벽시계) → 시각. 형식이 어긋나면 null(`24:00` 도 null — 종료 시각은 [shiftSpan]).
  static DateTime? at(DateTime instantOrDay, String? hhmm) {
    final min = parseMinutes(hhmm);
    return min == null ? null : startOf(instantOrDay).add(Duration(minutes: min));
  }

  /// 근무일 + 00:00 부터 분(1440 이상이면 다음 날로) → 시각.
  static DateTime atMinutes(DateTime instantOrDay, int minutes) => startOf(instantOrDay).add(Duration(minutes: minutes));

  // ── [B5 · 12-07] 회차 종료 시각의 밤샘 규칙 — 앱의 한 곳 ──
  //   종료가 시작보다 이르면 다음 날 종료(야간). 같은 시각(시작 == 종료)은 의미가 셋으로 나뉜다(판정 B3B5 audit_1 §2):
  //     · **예정 회차**(약속 startTime~endTime) — 유효하지 않은 회차(invalid). 24시간·0분 근무로 해석하지 않는다.
  //       [scheduledEndMinutes] · [scheduledSpanAt] · [shiftSpan] · [spanMinutes] 가 null 을 돌려주고,
  //       소비처는 '근무 중·종료·퇴근 미확인·급여 0'을 시간만으로 만들지 않는다([isScheduledShiftInvalid] → '근무시간 확인 필요').
  //       입력(업무 추가·편집)·서버 새 약속(공고·슬롯·지원·초대·승인·확정·초대 수락·연장)은 같은 판정으로 거절한다(SHIFT_TIME_INVALID).
  //     · **일반 차이**(예정 퇴근→실제 퇴근 추가분 · 근태 반올림 계약 종료 · 일급 소정시간) — 같은 시각 = 0분([shiftEndMinutes]/[shiftEndAfter] false).
  //     · **실제 펀치**(출근 instant 기준 퇴근 벽시계) — 같은 시각 = 다음 날([punchEndAfter] · 날짜가 붙은 사실 기록).
  //   lib/time 밖의 손 사본과 `overnightWhenEqual: true` 는 test/arch/boundary_timer_guard_test.dart 가 막는다.

  /// [B5 invalid] 예정 회차의 시작·종료를 읽은 뒤 같은 분인가(= 유효하지 않은 회차). 못 읽는 값은 false(형식 판정은 따로).
  ///   읽기 규칙은 [parseMinutesLoose](저장값 'HH:MM:SS' 포함). '00:00'~'24:00' 은 0 ≠ 1440 이라 invalid 아님.
  static bool isScheduledShiftInvalid(String? start, String? end) {
    final s = parseMinutesLoose(start), e = parseMinutesLoose(end);
    return s != null && e != null && s == e;
  }

  /// [B5 invalid] 예정 회차 시작·종료 분 → 종료 분(종료 < 시작이면 +1440). 같으면 null(유효하지 않은 회차).
  static int? scheduledEndMinutes(int start, int end) =>
      end == start ? null : shiftEndMinutes(start, end, overnightWhenEqual: false);

  /// [B5 invalid] 같은 날로 만든 예정 시작·종료 시각 → [시작, 종료). 한쪽이라도 모르거나 같은 순간이면 null.
  ///   종료가 이르면 +1일. 표현(local/UTC)은 [end] 그대로.
  static ({DateTime start, DateTime end})? scheduledSpanAt(DateTime? start, DateTime? end) {
    if (start == null || end == null || end.isAtSameMomentAs(start)) return null;
    return (start: start, end: shiftEndAfter(start, end, overnightWhenEqual: false));
  }

  /// 분(00:00 기준) 시작·종료 → 종료 분(밤샘이면 +1440). **일반 차이·실제 값 전용** — 예정 회차는 [scheduledEndMinutes].
  static int shiftEndMinutes(int start, int end, {required bool overnightWhenEqual}) =>
      (end < start || (overnightWhenEqual && end == start)) ? end + 1440 : end;

  /// 같은 날로 만든 시작·종료 시각 → 밤샘이면 종료 +1일. 표현(local/UTC)은 [end] 그대로.
  ///   **일반 차이·실제 값 전용** — 예정 회차는 [scheduledSpanAt].
  static DateTime shiftEndAfter(DateTime start, DateTime end, {required bool overnightWhenEqual}) =>
      (end.isBefore(start) || (overnightWhenEqual && end.isAtSameMomentAs(start))) ? end.add(_day) : end;

  /// [shiftEndAfter] 의 짝 — 한쪽이라도 모르면 null. 예정 회차는 [scheduledSpanAt].
  static ({DateTime start, DateTime end})? shiftSpanAt(DateTime? start, DateTime? end,
      {required bool overnightWhenEqual}) {
    if (start == null || end == null) return null;
    return (start: start, end: shiftEndAfter(start, end, overnightWhenEqual: overnightWhenEqual));
  }

  /// [B5 · 실제 펀치] 출근 시각 [checkIn] + 같은 근무일로 만든 퇴근 벽시계 [checkoutSameDay] → 실제 퇴근 시각.
  ///   퇴근이 출근 **이후가 아니면** 다음 날(같은 벽시계 = 24시간 뒤 — 날짜가 붙은 사실 기록 규칙 · 예정 회차 규칙 아님).
  static DateTime punchEndAfter(DateTime checkIn, DateTime checkoutSameDay) =>
      checkoutSameDay.isAfter(checkIn) ? checkoutSameDay : checkoutSameDay.add(_day);

  /// 근무 회차(예정) [시작, 종료) 시각. 종료가 시작보다 이르면 다음 날 종료(야간) · 종료 `24:00` 허용.
  /// 시각을 모르거나 시작 == 종료(유효하지 않은 회차 · [isScheduledShiftInvalid])면 null.
  static ({DateTime start, DateTime end})? shiftSpan(DateTime instantOrDay, String? start, String? end) {
    final s = parseMinutes(start);
    final e = parseMinutes(end, allow24: true);
    if (s == null || e == null) return null;
    final em = scheduledEndMinutes(s, e);
    if (em == null) return null;
    return (start: atMinutes(instantOrDay, s), end: atMinutes(instantOrDay, em));
  }

  // ───────────────────────────── 월 ─────────────────────────────

  /// 그 시각·키가 속한 KST 달의 `[1일 00:00, 다음 달 1일 00:00)` 시각 쌍.
  static ({DateTime start, DateTime end}) monthRange(DateTime instantOrDay) {
    final d = dayOf(instantOrDay);
    return monthRangeOf(d.year, d.month);
  }

  /// 연·월 → KST 달 범위 시각 쌍(월 넘침 허용 — 13월 = 다음 해 1월).
  static ({DateTime start, DateTime end}) monthRangeOf(int year, int month) =>
      (start: midnightOf(year, month, 1), end: midnightOf(year, month + 1, 1));

  /// 그 시각·키가 KST [year]년 [month]월인가.
  static bool isInMonth(DateTime instantOrDay, int year, int month) {
    final d = dayOf(instantOrDay);
    return d.year == year && d.month == month;
  }

  /// 두 시각·키가 같은 KST 달인가.
  static bool isSameMonth(DateTime a, DateTime b) {
    final x = dayOf(a), y = dayOf(b);
    return x.year == y.year && x.month == y.month;
  }

  /// 그 달 1일 근무일 키.
  static DateTime monthStartDay(DateTime instantOrDay) {
    final d = dayOf(instantOrDay);
    return DateTime.utc(d.year, d.month, 1);
  }

  /// `'YYYY-MM'`(KST) — 급여 문서 키 등.
  static String monthKey(DateTime instantOrDay) {
    final d = dayOf(instantOrDay);
    return '${_four(d.year)}-${_two(d.month)}';
  }

  /// 그 달의 마지막 날(28–31).
  static int lastDayOfMonth(int year, int month) => DateTime.utc(year, month + 1, 0).day;

  // ───────────────────────────── 주 ─────────────────────────────

  /// 그 날이 속한 주의 월요일 근무일 키(KST).
  static DateTime weekStart(DateTime instantOrDay) {
    final d = dayOf(instantOrDay);
    return DateTime.utc(d.year, d.month, d.day - (d.weekday - 1));
  }

  // ───────────────────────────── 표시 ─────────────────────────────

  /// 요일 한 글자(월–일 · KST).
  static String weekdayKo(DateTime instantOrDay) => weekdaysKo[dayOf(instantOrDay).weekday - 1];

  /// intl 패턴으로 KST 표시(`'M/d (E)'` · `'yyyy.MM.dd HH:mm'` 등). 근무일 키에는 날짜 패턴만 쓴다.
  /// 시간대 표기 패턴(`z` · `Z`)은 쓰지 않는다(벽시계 성분만 담은 값이라 UTC 로 찍힌다).
  static String format(DateTime instantOrDay, String pattern, [String? locale]) =>
      DateFormat(pattern, locale).format(wall(instantOrDay));

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _four(int v) => v.toString().padLeft(4, '0');
}
