import '../models/core/application_model.dart';
import '../models/core/attendance_model.dart';
import '../models/core/long_term_day.dart';
import '../presentation/money_format.dart';
import '../time/kst.dart';
import 'calendar_helper.dart';
import 'expected_daily_wage.dart';

// ══════════════════════════════════════════════════════════════════════════
// [P3 · 2026-12-07 판정 P3_earnings_definition_decision_1] 근로자 월 수입 — 근무 회차별 공용 계산 한 곳.
//
//   홈 '수입 현황' · 수입 현황 화면 · 내 일정 'N월 요약' 이 모두 이 결과만 쓴다(화면마다 합계 식 금지 —
//   test/arch/worker_earnings_guard_test.dart). 같은 월·같은 입력·같은 now 면 같은 결과다.
//
//   회차 = (applicationId, KST 근무일). 실제 월 근태 + 지금 유효한 확정 약속의 날짜를 합치되 같은 회차는 한 번만.
//     · 장기 약속은 LongTermDay(서버 longTermEligibleOnDay 와 같은 규칙)로 날짜마다 펼친다 — 지원서당 1회로 세지 않는다.
//     · 실제 근태(출근·확정·지급)는 지원서가 취소·종료·조회 누락이어도 남는다. 예정만 유효한 확정 약속을 요구한다.
//   회차마다 한 버킷:
//     지급 완료(transferred) · 확정(confirmed) · 정산 중(출근·미확정) · 근무 예정(출근 전 · 그 날 종료 전)
//     합계 밖: 노쇼·결근·출근 확인 필요(공개 양수 확정 기록이면 버킷 보존 + 확인 안내) · 출근 없이 그 날 종료가 지남('출근 기록 없음')
//   금액은 세전:
//     확정·지급 = 공개 displayWageDetail.totalAmount(원천에 있을 때만 · 없으면 '세전 금액 확인 필요' — finalWage(실수령)로 채우지 않는다)
//     예정·정산 중 = 약속 하루 예상(CalendarHelper.expectedShiftWage · 계산 불가 = '금액 확인 필요' · 0원 아님)
//   실수령은 확정·지급 회차의 별도 값(displayWageDetail.effectiveNetWage · 내역 없으면 displayWage)이며 세전 합계에 더하지 않는다.
//   마감 취소로 calculated 에 남은 finalWage·wageDetail 은 공개하지 않는다(정산 중 = 예상액).
// ══════════════════════════════════════════════════════════════════════════

/// 서로 배타적인 네 수입 단계.
enum EarningsBucket { scheduled, settling, confirmed, paid }

/// 합계 밖 회차·확인 안내의 이유.
enum EarningsNote {
  none,

  /// 출근 기록 없이 그 날 예정 종료가 지났다 — 예정액에서 뺀다.
  noCheckIn,

  /// 노쇼·결근·출근 확인 필요 — 예정·정산 예상에서 뺀다.
  nonEarning,

  /// 노쇼·결근인데 공개 확정/이체 금액이 양수 — 기록은 보존하고 확인을 안내한다(비정상 충돌).
  conflict,
}

/// 근무 1회.
class EarningsOccurrence {
  const EarningsOccurrence({
    required this.key,
    required this.day,
    required this.bucket,
    required this.note,
    required this.fromPromise,
    this.app,
    this.att,
    this.gross,
    this.net,
  });

  /// `applicationId_YYYY-MM-DD`(KST).
  final String key;

  /// KST 근무일 키(`DateTime.utc(y, m, d)`).
  final DateTime day;

  /// null = 합계 밖([note] 가 이유).
  final EarningsBucket? bucket;
  final EarningsNote note;

  /// 지금 유효한 확정 약속에서 나온 회차인가(확정 근무 회차 수에 쓴다).
  final bool fromPromise;
  final ApplicationModel? app;

  /// 그 날의 근태(없을 수 있다).
  final AttendanceModel? att;

  /// 세전 금액. null = 모름(계산 불가·세전 누락). 합계 밖 회차는 null.
  final int? gross;

  /// 확정·지급 회차의 공개 실수령. 그 밖은 null.
  final int? net;

  /// 수입 내역 목록에 보이는가 — 버킷 회차 + 약속에서 나온 합계 밖 회차(출근 기록 없음 · 노쇼 등).
  bool get listed => bucket != null || (fromPromise && note != EarningsNote.none);
}

/// 버킷 하나의 건수·알려진 금액·금액 모름 건수.
class EarningsBucketTotal {
  const EarningsBucketTotal(this.count, this.known, this.unknown);
  final int count;
  final int known;
  final int unknown;
}

/// 한 달(KST)의 결과.
class MonthlyEarnings {
  MonthlyEarnings._(this.year, this.month, this.occurrences, this.applicationsPartial);

  final int year;
  final int month;

  /// 날짜 오름차순.
  final List<EarningsOccurrence> occurrences;

  /// 지원서를 일부만 받았다(상한 잘림) — 예정 합계를 전체처럼 말하지 않는다.
  final bool applicationsPartial;

  EarningsBucketTotal of(EarningsBucket b) {
    var count = 0, known = 0, unknown = 0;
    for (final o in occurrences) {
      if (o.bucket != b) continue;
      count++;
      final g = o.gross;
      if (g == null) {
        unknown++;
      } else {
        known += g;
      }
    }
    return EarningsBucketTotal(count, known, unknown);
  }

  int get totalKnown =>
      EarningsBucket.values.fold(0, (a, b) => a + of(b).known);

  /// 예정·정산 중 중 예상 금액을 계산할 수 없는 회차 수.
  int get expectedUnknown => of(EarningsBucket.scheduled).unknown + of(EarningsBucket.settling).unknown;

  /// 확정·지급 중 세전 금액이 없는 회차 수.
  int get grossUnknown => of(EarningsBucket.confirmed).unknown + of(EarningsBucket.paid).unknown;

  /// 버킷에 든 회차가 하나도 없는가(합계 밖 회차만 있는 달 포함).
  bool get isEmpty => occurrences.every((o) => o.bucket == null);

  /// 지금 유효한 확정 약속의 이번 달 근무 회차 수(지난 날 포함).
  int get promiseCount => occurrences.where((o) => o.fromPromise).length;

  /// 상태 충돌(노쇼·결근 + 공개 양수 금액) 회차 수.
  int get conflictCount => occurrences.where((o) => o.note == EarningsNote.conflict).length;

  List<EarningsOccurrence> get listed => occurrences.where((o) => o.listed).toList();
}

/// 계산.
abstract final class WorkerEarnings {
  static String keyOf(String applicationId, DateTime day) => '${applicationId}_${Kst.dayKey(day)}';

  /// [year]·[month] = KST 달력월. [attendances] = 그 달 근태(다른 달은 무시). [applications] = 내 지원서 전체.
  static MonthlyEarnings compute({
    required int year,
    required int month,
    required DateTime now,
    required List<ApplicationModel> applications,
    required List<AttendanceModel> attendances,
    bool applicationsPartial = false,
  }) {
    final appById = <String, ApplicationModel>{for (final a in applications) a.id: a};

    // 1) 지금 유효한 확정 약속의 회차.
    final promise = <String, (ApplicationModel, DateTime)>{};
    for (final app in applications) {
      if (!AppStatus.confirmedStatuses.contains(app.status)) continue;
      final days = app.isLongTermApplication
          ? LongTermDay.workDaysInMonth(app, year, month)
          : (Kst.isInMonth(app.workDate, year, month) ? [Kst.dayOf(app.workDate)] : const <DateTime>[]);
      for (final d in days) {
        promise[keyOf(app.id, d)] = (app, d);
      }
    }

    // 2) 그 달 근태 — 같은 회차가 둘이면 더 진행된 기록 하나.
    final atts = <String, AttendanceModel>{};
    for (final att in attendances) {
      if (!Kst.isInMonth(att.workDate, year, month)) continue;
      final key = _attKey(att, appById, year, month);
      final prev = atts[key];
      atts[key] = prev == null || _rank(att) > _rank(prev) ? att : prev;
    }

    final out = <EarningsOccurrence>[];
    for (final key in {...promise.keys, ...atts.keys}) {
      final p = promise[key];
      final att = atts[key];
      final app = p?.$1 ?? (att == null ? null : appById[att.applicationId]);
      final day = p?.$2 ?? Kst.dayOf(att!.workDate);
      out.add(_classify(key, day, app, att, p != null, now));
    }
    out.sort((a, b) {
      final c = a.day.compareTo(b.day);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
    return MonthlyEarnings._(year, month, List.unmodifiable(out), applicationsPartial);
  }

  /// 근태의 회차 키. 단기 지원서의 근태는 그 지원서의 근무일 회차에 붙인다(단기 = 회차 하나).
  static String _attKey(AttendanceModel att, Map<String, ApplicationModel> appById, int year, int month) {
    if (att.applicationId.isEmpty) return 'att:${att.id}_${Kst.dayKey(att.workDate)}';
    final app = appById[att.applicationId];
    if (app != null && !app.isLongTermApplication && Kst.isInMonth(app.workDate, year, month)) {
      return keyOf(app.id, app.workDate);
    }
    return keyOf(att.applicationId, att.workDate);
  }

  static bool _public(AttendanceModel a) => a.isWageConfirmed || a.isWageTransferred;

  static int _rank(AttendanceModel a) {
    if (_public(a)) return 3;
    if (a.checkInAt != null) return 2;
    if (CalendarHelper.isNonEarning(a)) return 1;
    return 0;
  }

  static EarningsOccurrence _classify(
      String key, DateTime day, ApplicationModel? app, AttendanceModel? att, bool fromPromise, DateTime now) {
    EarningsOccurrence make(EarningsBucket? b, EarningsNote n, {int? gross, int? net}) => EarningsOccurrence(
        key: key, day: day, bucket: b, note: n, fromPromise: fromPromise, app: app, att: att, gross: gross, net: net);

    if (att != null) {
      final public = _public(att);
      if (public && (!CalendarHelper.isNonEarning(att) || (att.finalWage ?? 0) > 0)) {
        final wd = att.displayWageDetail;
        return make(
          att.isWageTransferred ? EarningsBucket.paid : EarningsBucket.confirmed,
          CalendarHelper.isNonEarning(att) ? EarningsNote.conflict : EarningsNote.none,
          gross: (wd != null && wd.totalAmountKnown) ? wd.totalAmount : null,
          net: wd?.effectiveNetWage ?? att.displayWage,
        );
      }
      if (CalendarHelper.isNonEarning(att)) return make(null, EarningsNote.nonEarning);
      if (att.checkInAt != null) {
        return make(EarningsBucket.settling, EarningsNote.none,
            gross: app == null ? null : CalendarHelper.expectedShiftWage(app));
      }
    }
    // 출근 기록 없음 — 예정은 지금 유효한 확정 약속만.
    if (!fromPromise || app == null) return make(null, EarningsNote.none);
    if (app.hasShiftEndedOn(day, now)) return make(null, EarningsNote.noCheckIn);
    return make(EarningsBucket.scheduled, EarningsNote.none, gross: CalendarHelper.expectedShiftWage(app));
  }
}

/// 세 화면이 같은 이름·같은 표기로 말하게 하는 문구 한 벌.
abstract final class EarningsText {
  static String name(EarningsBucket b) => switch (b) {
        EarningsBucket.scheduled => '근무 예정',
        EarningsBucket.settling => '정산 중',
        EarningsBucket.confirmed => '확정',
        EarningsBucket.paid => '지급 완료',
      };

  /// 예: '정산 중 1건'.
  static String label(EarningsBucket b, int count) => '${name(b)} $count건';

  /// 버킷 금액(세전) — 모르는 회차가 있으면 부분합을 전체처럼 말하지 않는다.
  static String amount(MonthlyEarnings e, EarningsBucket b) {
    final t = e.of(b);
    final extra = (b == EarningsBucket.scheduled && e.applicationsPartial) ? 1 : 0;
    return ExpectedWageText.partialTotal(t.known, t.unknown + extra);
  }

  /// 합계 제목 — 예: '12월 수입(세전)'.
  static String totalTitle(int month) => '$month월 수입(세전)';

  static const String totalNote = '예정·정산 중 예상액 포함';

  /// 합계(세전).
  static String total(MonthlyEarnings e) => ExpectedWageText.partialTotal(
      e.totalKnown, e.expectedUnknown + e.grossUnknown + (e.applicationsPartial ? 1 : 0));

  /// 요약 아래 확인 안내 줄.
  static List<String> notes(MonthlyEarnings e) => [
        if (e.expectedUnknown > 0) '금액 확인 필요 ${e.expectedUnknown}건',
        if (e.grossUnknown > 0) '세전 금액 확인 필요 ${e.grossUnknown}건',
        if (e.conflictCount > 0) '근태·급여 확인 필요 ${e.conflictCount}건',
      ];

  /// 실수령 한 줄 — 예: '실수령 18,000원'.
  static String net(int amount) => '실수령 ${Money.won(amount)}';
}
