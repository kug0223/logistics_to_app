// lib/models/ui/admin_home_board.dart
//
// 관리자 홈의 **일별 사실**과 **공고 게시 상태**를 계산하는 순수 함수.
//
//   home_contract §3·§4·§6 의 숫자 정의를 그대로 옮긴다.
//   화면 문구·배치·권한 판정은 홈이 한다. 여기는 같은 입력에서 같은 숫자를 낸다는 것만
//   책임진다 — 그래야 카드와 `업무별 현황`(일자별 인력 현황 다이얼로그)이 같은 기준을 쓴다.
//
//   [원천] 오늘의 업무 회차 = `callableGetDayStaffingDetail` 의 row(다이얼로그가 읽는 바로 그
//   응답)를 [DayStaffingRow.countsAsDayUnit] 으로 거른 것. 배정 수 C 는 row 의 canonical
//   확정 수(slot `workDetailCounts.confirmedCount` · 좌석 반납 제외)다 — 다이얼로그의
//   `canonicalConfirmed` 와 같은 값이다.
//
//   [시간] 모든 판정은 **예정 시간 기준**이다. 종료는 실제 완료가 아니다.
//     · 종료가 시작과 같거나 이르면 익일 종료(야간)로 정규화한다.
//     · 시각을 읽을 수 없으면 UNKNOWN — 임의 시각으로 채우지 않는다.
//     · 경계: 시작 정각은 현재, 종료 정각은 종료(end ≤ T).
import 'dart:math' as math;

import '../../time/time.dart';
import '../../utils/format_helper.dart';
import 'admin_to_list_ui_models.dart';
import 'day_staffing_row.dart';

/// 오늘(D) 업무 회차 하나 — 사업장 맥락을 붙인 [DayStaffingRow].
class HomeDayUnit {
  const HomeDayUnit({
    required this.businessId,
    required this.businessName,
    required this.row,
  });

  final String businessId;
  final String businessName;
  final DayStaffingRow row;

  int get required => math.max(0, row.requiredCount);
  int get confirmed => math.max(0, row.confirmedCount);

  /// v_u = max(r − c, 0) — 다른 업무의 초과가 이 공백을 상쇄하지 않는다.
  int get vacancy => math.max(required - confirmed, 0);

  /// 업무명 — 업무 유형, 없으면 공고 제목.
  String get workName =>
      row.workType.trim().isNotEmpty ? row.workType.trim() : row.toTitle.trim();

  /// 정렬용 안정 키 — 시작 시각 → 사업장 → 회차 키.
  String get stableKey => '${row.toId}_${row.slotId}_${row.wdId}';
}

enum HomeUnitPhase { ended, current, upcoming, unknown }

/// "HH:mm"(레거시 "HH:mm:ss") → 분. 읽을 수 없으면 null.
///   [R6 J29] 판정은 공통 장치 [Kst.parseMinutes] — 시작은 00:00–23:59, 종료([end])만 24:00(=1440) 허용.
///   예전 관대 파서가 받던 24:01–24:59·시작 24:00 은 이제 null(회차 시각 모름). 레거시 ':ss' 는 이 호환층에서만 떼어 낸다.
int? homeParseMinutes(String raw, {bool end = false}) {
  final legacy = RegExp(r'^(\d{1,2}:\d{2}):\d{2}$').firstMatch(raw.trim());
  return Kst.parseMinutes(legacy?.group(1) ?? raw, allow24: end);
}

/// KST 근무일 D(연·월·일 성분) → 그 날의 **KST 자정 instant**.
///   기기 local 자정(`DateTime(y, m, d)`)을 쓰면 KST 가 아닌 기기에서 회차 시각이 기기 시간대만큼 통째로 밀린다
///   (UTC−8 기기 KST 10:00 에 09–12 회차가 '시작 전'이 되던 반례).
DateTime homeKstDayStart(DateTime day) => Kst.midnightOf(day.year, day.month, day.day);

/// 시작·종료 분(00:00 기준 · 24:00 = 1440 허용) → 예정 [시작, 종료) 절대 시각.
///   종료가 시작보다 이르면 익일 종료(야간) — 같은 근무를 D+1 에 다시 세지 않는다.
///   [B5 invalid] 시작 == 종료는 유효하지 않은 회차 → null(홈 보드는 '시각 확인 필요' 묶음 = unknown · 시간 경계 후보 아님).
({DateTime start, DateTime end})? homeSpanFromMinutes(DateTime day, int s, int e) {
  final em = Kst.scheduledEndMinutes(s, e);
  if (em == null) return null;
  final base = homeKstDayStart(day);
  // clock-ok: 같은 instant 를 local 표현으로 — 홈·명단이 `==`·스냅샷 키로 비교(표현 전환은 호출부 회차)
  final start = base.add(Duration(minutes: s)).toLocal();
  // clock-ok: 위와 같음
  final end = base.add(Duration(minutes: em)).toLocal();
  return (start: start, end: end);
}

/// [now] 다음의 KST 자정(다음 근무일 시작) instant — 기기 시간대 무관.
// clock-ok: local 표현 유지(호출부 `==` 호환)
DateTime homeNextKstMidnight(DateTime now) => Kst.nextMidnight(now).toLocal();

/// 'YYYY-MM-DD'(서버가 준 KST 근무일) → civil 연월일 키(`DateTime.utc(y, m, d)`).
///   기기 local 자정 값을 instant 로 다시 읽으면 UTC+10 이상 기기에서 D−1 로 밀린다 — 키는 성분만 담고,
///   instant 가 필요한 곳은 [homeKstDayStart] 를 거친다. 형식이 어긋나면 null.
///   [R6 J28] 판정은 [Kst.parseDayKey] — 2026-02-30·13월·한 자리 월일 같은 비정규형은 null(굴려서 다른 날로 만들지 않는다).
DateTime? homeCivilDayOfYmd(String ymd) => Kst.parseDayKey(ymd);

/// 근무일 D(civil 성분) → 일자별 명단(DayApplicantsDialog)에 넘길 **KST 자정**.
///   명단은 이 값을 instant 로 읽고(하루 창 · 주 범위 · 당일 판정), 성분으로 비교하는 곳(계약 시작일 · 스냅샷 키)은
///   저장 DATE_ONLY 값(Timestamp.toDate)과 같은 local 표현을 기대한다.
// clock-ok: local 표현 유지(저장 DATE_ONLY 와 같은 표현 · 호출부 == 호환)
DateTime homeDialogDay(DateTime civilDay) => homeKstDayStart(civilDay).toLocal();

/// 다가오는 근무 날짜 라벨 — 내일이면 '내일', 그 외 'M/D (요일)'(KST).
///   라벨은 [homeDialogDay] 와 **같은 instant** 를 포맷한다 — 행이 말하는 날짜와 눌러 여는 명단의 날짜가 같다.
String homeFutureDateLabel(String ymd, DateTime now) {
  final civil = homeCivilDayOfYmd(ymd);
  if (civil == null) return ymd;
  final tomorrowKst = Kst.addDays(Kst.today(now: now), 1);
  if (civil.year == tomorrowKst.year && civil.month == tomorrowKst.month && civil.day == tomorrowKst.day) {
    return '내일';
  }
  return FormatHelper.formatDate(homeDialogDay(civil));
}

/// 한 회차의 예정 [시작, 종료) — 시각을 모르면 null. 시각은 KST 벽시계(기기 시간대 무관).
({DateTime start, DateTime end})? homeUnitSpan(DateTime day, DayStaffingRow row) {
  final s = homeParseMinutes(row.startTime);
  final e = homeParseMinutes(row.endTime, end: true);
  if (s == null || e == null) return null;
  return homeSpanFromMinutes(day, s, e);
}

/// 오늘의 근무 상황판 — home_contract §3·§4 의 J/C/Jend/Jnow/Jpre/Junknown/Snext/Jnext/Cnext.
class HomeTodayBoard {
  HomeTodayBoard._({
    required this.day,
    required this.basisAt,
    required this.units,
    required this.ended,
    required this.current,
    required this.upcoming,
    required this.unknown,
  });

  /// D — KST 근무일(시작일 기준).
  final DateTime day;

  /// T — 이 판정의 기준 시각.
  final DateTime basisAt;

  /// 유효 업무 회차 전부(정렬됨).
  final List<HomeDayUnit> units;
  final List<HomeDayUnit> ended;
  final List<HomeDayUnit> current;
  final List<HomeDayUnit> upcoming;
  final List<HomeDayUnit> unknown;

  static int _cmp(HomeDayUnit a, HomeDayUnit b) {
    final sa = homeParseMinutes(a.row.startTime) ?? 99999;
    final sb = homeParseMinutes(b.row.startTime) ?? 99999;
    if (sa != sb) return sa.compareTo(sb);
    final bn = a.businessName.compareTo(b.businessName);
    if (bn != 0) return bn;
    return a.stableKey.compareTo(b.stableKey);
  }

  static HomeUnitPhase phaseOf(DateTime day, DayStaffingRow row, DateTime now) {
    final span = homeUnitSpan(day, row);
    if (span == null) return HomeUnitPhase.unknown;
    if (!span.end.isAfter(now)) return HomeUnitPhase.ended; // end ≤ T
    if (!now.isBefore(span.start)) return HomeUnitPhase.current; // start ≤ T < end
    return HomeUnitPhase.upcoming; // T < start
  }

  /// [units] 는 이미 [DayStaffingRow.countsAsDayUnit] 으로 거른 회차여야 한다.
  static HomeTodayBoard build({
    required List<HomeDayUnit> units,
    required DateTime day,
    required DateTime now,
  }) {
    final sorted = [...units]..sort(_cmp);
    final e = <HomeDayUnit>[], c = <HomeDayUnit>[], u = <HomeDayUnit>[], k = <HomeDayUnit>[];
    for (final x in sorted) {
      switch (phaseOf(day, x.row, now)) {
        case HomeUnitPhase.ended:
          e.add(x);
        case HomeUnitPhase.current:
          c.add(x);
        case HomeUnitPhase.upcoming:
          u.add(x);
        case HomeUnitPhase.unknown:
          k.add(x);
      }
    }
    return HomeTodayBoard._(
      // clock-ok: civil 성분 복사(시각 버림) — 표현은 받은 그대로 local(홈 화면 _FillTarget.date 호환)
      day: DateTime(day.year, day.month, day.day),
      basisAt: now,
      units: sorted,
      ended: e,
      current: c,
      upcoming: u,
      unknown: k,
    );
  }

  /// J — 유효 업무 회차 수(건).
  int get j => units.length;

  /// C — 유효 점유 배정 건수(건). 고유 사람 수가 아니다.
  int get c => units.fold(0, (a, x) => a + x.confirmed);

  /// R — 필요 자리 합(자리).
  int get r => units.fold(0, (a, x) => a + x.required);

  /// V — 미배정 자리 합(자리). R = B + V.
  int get v => units.fold(0, (a, x) => a + x.vacancy);

  int get jEnd => ended.length;
  int get jNow => current.length;
  int get jPre => upcoming.length;
  int get jUnknown => unknown.length;

  /// 다음 시작 시각(HH:mm 원문) — 시작 전 회차 중 가장 이른 유효 시각. 없으면 null.
  String? get nextStart => upcoming.isEmpty ? null : upcoming.first.row.startTime.trim();

  /// 다음 시작 시각에 시작하는 회차들.
  List<HomeDayUnit> get nextUnits {
    if (upcoming.isEmpty) return const [];
    final m = homeParseMinutes(upcoming.first.row.startTime);
    return upcoming.where((x) => homeParseMinutes(x.row.startTime) == m).toList();
  }

  int get jNext => nextUnits.length;
  int get cNext => nextUnits.fold(0, (a, x) => a + x.confirmed);

  /// 첫 시작 이외의 시작 전 회차(건).
  int get jLater => jPre - jNext;

  bool get currentHasGap => current.any((x) => x.vacancy > 0);
  bool get nextHasGap => nextUnits.any((x) => x.vacancy > 0);

  /// 예정된 근무시간이 모두 지났다 — Jpre = Jnow = Junknown = 0 이고 Jend > 0.
  bool get allScheduledPassed => jPre == 0 && jNow == 0 && jUnknown == 0 && jEnd > 0;

  /// Vnow — 예정 시간상 진행 중 회차의 미배정 자리 합(자리). 시작 후 충원 허용이 아니다.
  int get vNow => current.fold(0, (a, x) => a + x.vacancy);

  List<String> get vNowBusinessIds => {
        for (final x in current)
          if (x.vacancy > 0) x.businessId,
      }.toList();

  /// 시작 전 공백 중 **서버가 지금 충원 경로를 연다고 말한** 자리 — 공개 모집 중(종료 아님)이거나
  /// 공개는 끝났지만 초대가 열린(row.inviteOpen) 회차. 실제 쓰기 직전 서버가 다시 판정한다.
  bool _fillable(HomeDayUnit x) => !x.row.isClosed || x.row.inviteOpen;

  /// F 의 오늘(D) 부분 — 자리.
  int get fToday => upcoming.where(_fillable).fold(0, (a, x) => a + x.vacancy);


  /// F(오늘) 대상 회차 중 가장 이른 시작(HH:mm). 없으면 null.
  String? get fTodayEarliest {
    for (final x in upcoming) {
      if (_fillable(x) && x.vacancy > 0) return x.row.startTime.trim();
    }
    return null;
  }

  List<String> get fTodayBusinessIds => {
        for (final x in upcoming)
          if (_fillable(x) && x.vacancy > 0) x.businessId,
      }.toList();

  /// 시작 전 공백 중 충원 경로가 닫힌 자리가 다음 시작 회차에 있는가.
  bool get nextGapAllClosed {
    final gaps = nextUnits.where((x) => x.vacancy > 0).toList();
    return gaps.isNotEmpty && gaps.every((x) => !_fillable(x));
  }

  bool get nextGapMixed {
    final gaps = nextUnits.where((x) => x.vacancy > 0).toList();
    return gaps.any(_fillable) && gaps.any((x) => !_fillable(x));
  }

  /// 지금(T) 뒤의 가장 가까운 시간 경계(시작·종료) — 카드의 시간 분할이 바뀌는 순간.
  ///   서버를 다시 읽지 않고 화면만 다시 나누기 위한 값이다. 없으면 null.
  DateTime? nextBoundaryAfter(DateTime now) {
    DateTime? best;
    for (final x in units) {
      final span = homeUnitSpan(day, x.row);
      if (span == null) continue;
      for (final t in [span.start, span.end]) {
        if (t.isAfter(now) && (best == null || t.isBefore(best))) best = t;
      }
    }
    return best;
  }
}

/// 공고 게시 상태 분류 — 관리자 목록의 게시 필터와 같은 술어.
enum HomePostingClass { published, scheduled, unpublished, unknown }

class HomePostingSummary {
  const HomePostingSummary({
    required this.published,
    required this.scheduled,
    required this.unpublished,
    required this.unknown,
    required this.blocked,
  });

  /// Ppub — 진행 중 공고 중 isPublished=true.
  final int published;

  /// Pres — scheduled · 미공개 · 유효 publishAt > T.
  final int scheduled;

  /// Phid — 미공개이며 예약 공개 대기가 아님(비공개·작성 중·예약 시각이 지난 미공개 포함).
  final int unpublished;

  /// Punknown — 권위 필드 누락·모순. 정상 3분류 숫자에 합치지 않는다.
  final int unknown;

  /// Pblocked — 서버가 알려진 공개 중단 사유를 남긴 미공개 예약 공고(distinct toId).
  ///   Phid 의 부분집합이지만 공고 카드에 숫자로 반복하지 않는다(처리할 일 소유).
  final List<TOGroupItem> blocked;

  int get known => published + scheduled + unpublished;
  int get total => known + unknown;

  /// 한 공고의 게시 상태. [now] 는 목록 필터와 같은 기준 시각이어야 한다.
  static HomePostingClass classify(TOGroupItem item, DateTime now) {
    final to = item.masterTO;
    if (!to.publishStateKnown) return HomePostingClass.unknown;
    if (to.isPublished) return HomePostingClass.published;
    if (to.publishMode == 'scheduled') {
      final at = to.publishAt;
      // 예약인데 공개 시각이 없다 — 모순. 미공개로 흡수하지 않는다.
      if (at == null) return HomePostingClass.unknown;
      return at.isAfter(now) ? HomePostingClass.scheduled : HomePostingClass.unpublished;
    }
    return HomePostingClass.unpublished;
  }

  /// [active] 는 관리자 목록의 진행 중 탭 집합(G) — `!isClosed` · 같은 사업장 범위.
  static HomePostingSummary build(
    Iterable<TOGroupItem> active, {
    required DateTime now,
    required bool Function(String? code) isKnownBlockCode,
  }) {
    var pub = 0, res = 0, hid = 0, unk = 0;
    final blocked = <TOGroupItem>[];
    final seen = <String>{};
    for (final g in active) {
      if (g.masterTO.isDeleted) continue;
      if (!seen.add(g.id)) continue; // 공고 한 건 = toId 하나
      switch (classify(g, now)) {
        case HomePostingClass.published:
          pub++;
        case HomePostingClass.scheduled:
          res++;
        case HomePostingClass.unpublished:
          hid++;
          final to = g.masterTO;
          if (to.publishMode == 'scheduled' && isKnownBlockCode(to.publishBlockedReason)) {
            blocked.add(g);
          }
        case HomePostingClass.unknown:
          unk++;
      }
    }
    return HomePostingSummary(
      published: pub,
      scheduled: res,
      unpublished: hid,
      unknown: unk,
      blocked: blocked,
    );
  }
}
