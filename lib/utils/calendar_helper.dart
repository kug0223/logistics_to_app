import '../models/core/application_model.dart';
import '../models/core/attendance_model.dart';
import 'expected_daily_wage.dart';
import 'format_helper.dart';
import '../time/time.dart';

// ══════════════════════════════════════════════════════════════════════════
// [검증 이력 — 재검증 시 참고]
//
// ▶ 설계 원칙
//   · 단기: 날짜 1개(workDate), 예상수입 = _dailyWage(app) × 1건
//   · 장기 확정: 이번 달 workDays 해당 요일 수 × _dailyWage(app)
//   · effectiveStart = desiredStartDate ?? workDate, confirmedAt > workDate이면 confirmedAt으로 보정
//     (isWorkingOnDate · isScheduledOnDate · _workDaysInMonth · workPeriodDisplay 모두 동일 로직)
//
// ▶ 검증 완료 항목
//   [C1] 단기 wageType='hourly' 예상수입 오류 → getTotalIncome에서 _dailyWage 경유로 수정 (2026-06)
//   [B3] _workDaysInMonth confirmedAt 보정 추가 — confirmedAt > workDate이면 미근무 기간 제외 (2026-06)
//
// ▶ 설계 수용 사항 (수정 불필요)
//   · workEndDate=null 장기 확정: 전 시스템(isWorkingOnDate 포함)에서 일관되게 false/0 처리 — "기간 미정" 계약 전용
//   · getConfirmedCount 장기 제외: 장기는 건수보다 예상수입/실근무일수로 표현하는 것이 의도된 설계
//   · getActualWorkDays 복수 잡: Set 중복 제거로 같은 날 2개 잡도 1일로 정확히 처리
//   · [AUD-3 M3 · 판정293 §6] 근무 1회 금액은 하루 예상 helper(ExpectedDailyWage)와 같다 — 시급은 약속 휴게를 빼고
//     (null = 모름 · 종료=시작 = 계산 불가), 일급은 그 금액, 월급·유형 모름은 근무 1회 금액을 만들지 않는다.
//     월 합계는 근무별 원 단위 반올림 금액의 합이고 계산 불가 근무는 합계에서 빼고 건수로 따로 말한다.
//   · buildDateIndex start = workDate 기준 (confirmedAt 보정 없음):
//     isScheduledOnDate 내부에서 효과적으로 필터링되므로 오버인덱싱 없음
// ══════════════════════════════════════════════════════════════════════════

/// 캘린더 관련 헬퍼 함수
class CalendarHelper {
  /// 지원 목록 → 날짜별 인덱스 맵 생성 (O(n) 1회 → 이후 O(1) 조회)
  /// 사용: 달력 렌더 전 한 번 빌드하고, 각 날짜 셀에서 map[dateKey] 조회
  static Map<String, List<ApplicationModel>> buildDateIndex(
    List<ApplicationModel> applications,
    String selectedFilter, {
    int rangeMonths = 3,
  }) {
    final index = <String, List<ApplicationModel>>{};
    final now = AppClock.now();

    for (final app in applications) {
      if (!_passesFilter(app, selectedFilter)) continue;

      if (!app.isLongTermApplication) {
        // [.82] workDate 는 KST 자정 instant 다 — 기기 시간대 성분으로 키를 만들면 GMT 기기에서
        //   11/4 근무가 11/3 칸에 찍혔다(Pixel5 DEV 재현). 달력 셀은 달력일 성분이므로 KST 날짜로 맞춘다.
        final key = _dateKey(FormatHelper.toKstDate(app.workDate));
        (index[key] ??= []).add(app);
      } else {
        // 장기: 계약 기간의 요일별로 날짜 전개
        // [④b 12-05 TZ] 시작·끝·키를 KST 근무일 키로 잰다. 예전에는 KST 자정 시각의 기기 시간대 성분으로
        //   키를 만들어 UTC+9 서쪽 기기(PST 에뮬레이터 재현)에서 장기 근무 표식이 하루 앞 칸(12/3 → 12/2)에 찍혔다.
        final startDay = Kst.dayOf(app.desiredStartDate ?? app.workDate);
        final endDay = Kst.dayOf(app.actualResignDate ??
            app.workEndDate ??
            now.add(Duration(days: rangeMonths * 30)));
        if (app.workDays == null || app.workDays!.isEmpty) {
          (index[Kst.dayKey(startDay)] ??= []).add(app);
          continue;
        }
        var current = startDay;
        while (!current.isAfter(endDay)) {
          if (app.isScheduledOnDate(current)) {
            (index[Kst.dayKey(current)] ??= []).add(app);
          }
          current = Kst.addDays(current, 1);
        }
      }
    }
    return index;
  }

  /// 날짜 키 문자열 생성
  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// 인덱스 맵에서 특정 날짜 이벤트 조회 (O(1))
  static List<ApplicationModel> getEventsForDayFromIndex(
    DateTime day,
    Map<String, List<ApplicationModel>> index,
  ) {
    return index[_dateKey(day)] ?? [];
  }

  /// 특정 날짜의 지원 내역 가져오기 — 인덱스 없을 때 fallback (O(n))
  static List<ApplicationModel> getEventsForDay(
    DateTime day,
    List<ApplicationModel> applications,
    String selectedFilter,
  ) {
    return applications
        .where((app) => app.isScheduledOnDate(day) && _passesFilter(app, selectedFilter))
        .toList();
  }

  /// 필터 통과 여부
  static bool _passesFilter(ApplicationModel app, String selectedFilter) {
    // 종료가 **발효된** 장기 근무만 제외한다.
    //   승인만 된 상태(미래 효력일 D)는 D 까지 여전히 근무 일정이다 —
    //   승인됐다는 이유로 아직 남은 근무를 달력에서 지우지 않는다.
    if (app.isLongTermApplication && app.isExitEffectiveNow) return false;

    if (selectedFilter == AppStatus.confirmed) {
      return AppStatus.confirmedStatuses.contains(app.status);
    } else if (selectedFilter == AppStatus.pending) {
      return app.status == AppStatus.pending;
    }

    // ALL: 취소/거절/초대/만료 제외 — INVITED·EXPIRED는 '내 지원 > 초대'에서 관리
    return !AppStatus.inactiveStates.contains(app.status) &&
        app.status != AppStatus.invited &&
        app.status != AppStatus.expired;
  }

  /// 이번 달 통계 대상 지원서 필터링
  ///
  /// - 단기: workDate가 이번 달
  /// - 장기 미확정: workDate가 이번 달 (지원일 기준 — 달 이동 시 PENDING이 사라지는 것이 의도된 동작)
  /// - 장기 확정: 계약 기간이 이번 달과 겹치는 경우
  ///
  /// ⚠️ 장기 확정에서 startDate는 confirmedAt 보정 없이 desiredStartDate ?? workDate 사용.
  ///    "겹치는지" 체크가 목적이므로 영향 없음 — _workDaysInMonth에서 confirmedAt 보정이 실제 계산을 담당.
  ///
  /// ⚠️ workEndDate=null인 장기 확정은 항상 false → 통계에서 제외.
  ///    isWorkingOnDate도 동일하게 false를 반환하므로 전 시스템 일관성 있음.
  ///    "기간 미정" 계약이 실제 데이터에 존재한다면 별도 처리 필요.
  static List<ApplicationModel> getThisMonthApplications(
    List<ApplicationModel> applications,
    DateTime focusedDay,
  ) {
    // [R6-B J27] 달 = 달력의 연·월 성분 → KST 달 [1일 00:00, 다음 달 1일 00:00) 시각 쌍(기기 시간대 무관).
    final month = Kst.monthRangeOf(focusedDay.year, focusedDay.month);

    return applications.where((app) {
      if (!app.isLongTermApplication) {
        return FormatHelper.isSameKstMonth(app.workDate, focusedDay);
      }

      // 장기 미확정: 지원일 기준 (해당 달에만 PENDING으로 집계 — 의도된 설계)
      if (!AppStatus.confirmedStatuses.contains(app.status)) {
        return FormatHelper.isSameKstMonth(app.workDate, focusedDay);
      }

      // 장기 확정: 계약 기간이 이번 달과 겹치는지
      // 종료가 발효된 뒤에만 통계에서 제외한다. 승인만 된 미래 D 는
      // 아래 endDate(= actualResignDate ?? workEndDate) 범위 판정이 맡는다.
      if (app.isExitEffectiveNow) return false;
      final endDate = app.actualResignDate ?? app.workEndDate;
      if (endDate == null) return false; // workEndDate=null → 제외 (isWorkingOnDate도 동일)
      final startDate = app.desiredStartDate ?? app.workDate;
      return startDate.isBefore(month.end) && !endDate.isBefore(month.start);
    }).toList();
  }

  /// 확정 근무 수 계산 (단기만 카운트)
  ///
  /// 장기를 제외하는 것은 의도된 설계: 장기는 건수 카운트보다 예상수입·실근무일수로 표현.
  /// 장기 포함이 필요해지면 이 함수가 아닌 UI 레이어에서 별도 카운트 표시 추가 권장.
  static int getConfirmedCount(List<ApplicationModel> applications) {
    return applications.where((app) =>
      AppStatus.confirmedStatuses.contains(app.status) &&
      !app.isLongTermApplication
    ).length;
  }

  /// [DEFECT1-SCHED] '내 일정 > N월 요약 > 확정 근무 N건' — 이번 달 확정 **근무 회차** 수.
  ///
  ///   단기 = 확정 지원서 1건 = 1회. 장기 확정 = 이번 달 근무 예정일 수([_workDaysInMonth] ·
  ///   예상수입과 같은 날짜 판정 · 휴무 제외 · 추가 근무 포함 · 종료 발효 반영).
  ///   [getConfirmedCount] 는 장기를 빼는 기존 정의를 그대로 둔다(설계 수용 사항) — 그 정의로
  ///   요약을 그리면 장기 확정만 있는 달이 '확정 근무 0건' 인데 같은 화면 달력·목록·예상수입에는
  ///   그 근무가 보였다(N 스모크 12/3 장기 1건). 요약 칸은 이 함수를 쓴다.
  static int getConfirmedShiftCount(
    List<ApplicationModel> applications,
    DateTime focusedDay,
  ) {
    var n = 0;
    for (final app in applications) {
      if (!AppStatus.confirmedStatuses.contains(app.status)) continue;
      n += app.isLongTermApplication ? _workDaysInMonth(app, focusedDay) : 1;
    }
    return n;
  }

  /// 총 예상 수입 계산 (세전)
  ///
  /// - 단기: expectedShiftWage(app) × 1건 — 시급은 약속 휴게를 뺀 하루 예상, 일급은 그 금액
  /// - 장기 확정: expectedShiftWage(app) × 이번 달 근무일수 · 계산 불가 근무는 합계에서 뺀다(getTotalIncomeDetail)
  ///
  /// ⚠️ 단기도 반드시 _dailyWage 경유: wageType='hourly'인 경우 app.wage는 시급이므로
  ///    app.wage를 그대로 합산하면 실제 예상수입보다 대폭 과소 계산됨.
  /// [PREDEVICE-INCOME-NOSHOW] 근무가 없었던 것으로 정산된 날인가.
  ///
  /// NO_SHOW와 결근은 관리자가 `finalWage: 0, wageStatus: "confirmed"`로
  /// 마감한 상태다. 벌 돈이 없다는 결론이 이미 났다는 뜻이다.
  /// 그런데 NO_SHOW는 이력 보존을 위해 application.status를 CONFIRMED로
  /// 그대로 두므로(index.ts: "status 변경 금지 — NO_SHOW 이력 보존"),
  /// 지원서만 보는 집계는 그 날을 계속 "벌 예정"으로 센다.
  /// [P2-귀책] 출근 확인 필요(사업주 원인 의심)도 정리 전까지 예상 수입에 넣지 않는다 — 일한 기록이 없다.
  static bool isNonEarning(AttendanceModel att) =>
      att.status == AttendanceModel.statusNoShow ||
      att.status == AttendanceModel.statusAbsent ||
      att.status == AttendanceModel.statusNoShowReview;

  /// 실제로 일했는데 금액이 아직 확정되지 않은 근무인가 — "정산 중".
  ///
  /// [PREDEVICE-PENDING-WAGE-VISIBILITY] 근무를 마친 날은 예상수입에서 빠지고
  /// (출근했으므로) 실수입에도 들어가지 않는다(아직 확정 전이므로). 그 결과
  /// 일한 하루가 두 합계 어디에도 없어서, 근로자에게는 돈이 사라진 것처럼
  /// 보인다. 금액을 억지로 어느 쪽에 더하지 않는다 — 확정 전 금액은 확정
  /// 금액이 아니다. 대신 그런 근무가 몇 건인지를 말한다.
  ///
  /// 조건: 출근 기록이 있고(= 실제 근무), NO_SHOW·결근이 아니며,
  ///       급여가 아직 confirmed/transferred가 아니다.
  static bool isSettlementPending(AttendanceModel att) {
    if (att.checkInAt == null) return false;
    if (isNonEarning(att)) return false;
    return att.wageStatus != AttendanceModel.wageConfirmed &&
        att.wageStatus != AttendanceModel.wageTransferred;
  }

  /// 해당 월의 정산 중 근무 건수.
  static int settlementPendingCount(
    List<AttendanceModel> attendances,
    DateTime focusedDay,
  ) =>
      attendances
          .where((att) =>
              FormatHelper.isSameKstMonth(att.workDate, focusedDay) &&
              isSettlementPending(att))
          .length;

  /// 아직 벌 예정으로 셀 수 있는 지원서인가 — 예상수입의 단일 판정.
  ///
  /// 제외 대상:
  ///   · 이미 출근한 날 (checkIn 있음) — 그 금액은 확정수입 쪽에서 센다
  ///   · NO_SHOW / 결근으로 마감된 날 — 벌 돈이 0으로 확정됐다
  ///   · [DEVICE-MISMATCH-FIX] [now]를 주면, 출근 기록 없이 예정 시간이 끝난
  ///     단기 근무 — 자동 노쇼 처리(다음 날 06:00) 전이라도 벌 예정이 아니다.
  ///     DEV 실측 Zdn7(10:00~11:00, 근태 없음)이 오후에도 예상수입에 있었다.
  static bool isScheduledIncome(
    ApplicationModel app,
    List<AttendanceModel> attendances, {
    DateTime? now,
  }) {
    for (final att in attendances) {
      if (att.applicationId != app.id) continue;
      if (att.checkInAt != null) return false;
      if (isNonEarning(att)) return false;
    }
    if (now != null && app.hasShiftEndedAt(now)) return false;
    return true;
  }

  /// 예상수입 합계.
  ///
  /// [attendances]를 주면 NO_SHOW·결근으로 마감된 날을 빼고 센다.
  /// 주지 않으면 지원서만으로 세므로, 근태를 가진 화면은 반드시 넘긴다.
  static int getTotalIncome(
    List<ApplicationModel> applications,
    DateTime focusedDay, {
    List<AttendanceModel> attendances = const [],
    DateTime? now,
  }) =>
      getTotalIncomeDetail(applications, focusedDay, attendances: attendances, now: now).total;

  /// [AUD-3 M3] 예상수입 합계 + 금액을 계산할 수 없는 근무 수.
  ///   합계 = 근무별 [expectedShiftWage] 의 합(근무마다 원 단위 반올림 뒤 더한다).
  ///   계산할 수 없는 근무(시급 약속 휴게 모름 · 종료=시작 · 누락 단가 · 월급 · 유형 모름)는 합계에 0 으로 넣지 않고
  ///   [unknownShifts] 로 센다 — 화면은 '금액 확인 필요 N건' 으로 따로 말한다.
  static ({int total, int unknownShifts}) getTotalIncomeDetail(
    List<ApplicationModel> applications,
    DateTime focusedDay, {
    List<AttendanceModel> attendances = const [],
    DateTime? now,
  }) {
    var total = 0;
    var unknown = 0;
    for (final app in applications.where((a) => AppStatus.confirmedStatuses.contains(a.status))) {
      final perShift = expectedShiftWage(app);
      final int shifts;
      if (!app.isLongTermApplication) {
        shifts = isScheduledIncome(app, attendances, now: now) ? 1 : 0;
      } else {
        // 장기는 날짜 단위로 뺀다 — 계약 전체가 아니라 결근한 그 날만이다.
        final workDaysCount = _workDaysInMonth(app, focusedDay);
        final nonEarningDays = attendances
            .where((att) =>
                att.applicationId == app.id &&
                FormatHelper.isSameKstMonth(att.workDate, focusedDay) &&
                isNonEarning(att))
            .length;
        final payable = workDaysCount - nonEarningDays;
        shifts = payable > 0 ? payable : 0;
      }
      if (shifts == 0) continue;
      if (perShift == null) {
        unknown += shifts;
      } else {
        total += perShift * shifts;
      }
    }
    return (total: total, unknownShifts: unknown);
  }

  /// 실근무일수 계산 (출근 기록 있는 날짜 수, 같은 날 2잡도 1일로 카운트)
  ///
  /// · checkIn != null 조건: 출근 미완료(생성만 된 attendance) 제외
  /// · `Set<String>` 중복 제거: 같은 날 A사·B사 동시 근무여도 1일로 집계
  /// · 야간 근무(11/30 23:50 checkIn): workDate=11/30으로 저장 → 11월에 카운트 (논리적으로 올바름)
  /// · _buildAttendanceMap의 key 포맷과 일치: 'year-month-day' (미패딩) — 변경 시 함께 수정
  ///
  /// 대부분의 경우 [getAttendanceStats]를 사용해 두 값을 단일 순회로 계산하는 것을 권장.
  static int getActualWorkDays(List<AttendanceModel> attendances, DateTime focusedDay) {
    final uniqueDates = <String>{};
    for (var att in attendances) {
      if (FormatHelper.isSameKstMonth(att.workDate, focusedDay) &&
          att.checkIn != null) {
        uniqueDates.add('${att.workDate.year}-${att.workDate.month}-${att.workDate.day}');
      }
    }
    return uniqueDates.length;
  }

  /// 확정수입 계산 (wageStatus == 'confirmed' 또는 'transferred'인 attendance의 finalWage 합산)
  ///
  /// wageStatus 전환 순서: pending → calculated → confirmed → transferred
  /// · 'calculated': 관리자가 금액 계산만 한 단계 — 아직 확정 전이므로 제외
  /// · 'confirmed': 관리자가 확정한 금액 — 집계 포함
  /// · 'transferred': 이체 완료 — 집계 포함
  /// · finalWage=null 체크: confirmed인데 finalWage 없는 비정상 데이터 graceful 처리
  ///
  /// 대부분의 경우 [getAttendanceStats]를 사용해 두 값을 단일 순회로 계산하는 것을 권장.
  static int getConfirmedIncome(List<AttendanceModel> attendances, DateTime focusedDay) {
    final confirmedList = attendances.where((att) =>
      FormatHelper.isSameKstMonth(att.workDate, focusedDay) &&
      (att.wageStatus == 'confirmed' || att.wageStatus == 'transferred') &&
      att.finalWage != null
    ).toList();

    return confirmedList.fold(0, (sum, att) => sum + (att.finalWage ?? 0));
  }

  // ─── Private helpers ──────────────────────────────────────────────────────

  /// 근무 1회의 예상 금액(세전) — 호출처: getTotalIncomeDetail(단기·장기) · 홈 · 수입 상세.
  ///
  /// [AUD-3 M3 · 판정293 §6] 하루 예상 helper 로 정렬했다(예전: 휴게 미차감 · 종료=시작 24시간 · 월급을 하루치로).
  ///   · hourly: `ExpectedDailyWage.forPromise` — round(시급 × (체류 − 약속 휴게)/60). 휴게 null · 종료=시작 ·
  ///     형식 오류 · 단가 0 이하는 null(계산 불가). 익일 종료는 종료 < 시작일 때만 +1,440.
  ///   · daily: 그 금액(양수만 · 0 이하는 null).
  ///   · monthly · 유형 모름(레거시 null 포함): null — 근무 1회 금액을 만들지 않는다(월급을 근무일마다 더하지 않는다).
  static int? expectedShiftWage(ApplicationModel app) {
    switch (app.wageType) {
      case 'hourly':
        final e = ExpectedDailyWage.forPromise(
            wageType: 'hourly',
            rate: app.wage,
            startTime: app.startTime,
            endTime: app.endTime,
            breakMinutes: app.breakMinutes);
        return e.isEstimate ? e.amount : null;
      case 'daily':
        return app.wage > 0 ? app.wage : null;
      default:
        return null;
    }
  }

  /// 장기공고의 이번 달 근무 예정 일수
  ///
  /// · endDate = actualResignDate ?? workEndDate
  ///   - actualResignDate 우선: 조기 퇴사 시 남은 기간 미계산
  ///   - workEndDate=null → 0 반환: isWorkingOnDate도 동일하게 false — 의도된 "기간 미정" 처리
  /// · leaveDates: 해당 날짜 카운트 제외
  /// · extraWorkDates: 정규 요일 무관 1일 추가 카운트
  static int _workDaysInMonth(ApplicationModel app, DateTime focusedDay) {
    if (app.workDays == null || app.workDays!.isEmpty) return 0;

    // [R6-B J27] KST 달 1일 00:00 · 말일 00:00 시각(저장 DATE_ONLY 와 같은 꼴) — 기기 local 월 경계 대신.
    final month = Kst.monthRangeOf(focusedDay.year, focusedDay.month);
    final firstOfMonth = month.start;
    final lastOfMonth = month.end.subtract(const Duration(days: 1));

    // effectiveStart: isWorkingOnDate·isScheduledOnDate와 동일한 결정 로직 사용 [B3 수정]
    // workDate가 지원일이고 관리자 확정(confirmedAt)이 workDate 이후면
    // 그 기간 동안 실제 근무는 없었으므로 confirmedAt 당일을 실질 시작일로 본다.
    // desiredStartDate가 있으면 confirmedAt 보정 비활성 — 사용자가 직접 지정한 시작일 우선.
    DateTime startDate = app.desiredStartDate ?? app.workDate;
    if (app.confirmedAt != null && app.desiredStartDate == null) {
      final confirmedDay = Kst.startOf(app.confirmedAt!); // [R6-B J27] 확정 시각의 KST 날 00:00(시각)
      if (confirmedDay.isAfter(startDate)) startDate = confirmedDay;
    }
    final endDate = app.actualResignDate ?? app.workEndDate;
    if (endDate == null) return 0; // workEndDate=null은 전 시스템 일관되게 0/false 처리

    final rangeStart = startDate.isAfter(firstOfMonth) ? startDate : firstOfMonth;
    final rangeEnd = endDate.isBefore(lastOfMonth) ? endDate : lastOfMonth;

    final startOnly = FormatHelper.toKstDate(rangeStart);
    final endOnly = FormatHelper.toKstDate(rangeEnd);

    if (startOnly.isAfter(endOnly)) return 0;

    const weekDayNames = ['월', '화', '수', '목', '금', '토', '일'];
    int count = 0;
    DateTime d = startOnly;
    while (!d.isAfter(endOnly)) {
      final dayName = weekDayNames[d.weekday - 1]; // 1=Mon
      if (app.isLeaveDateOn(d)) {
        // 휴무: 카운트 없음
      } else if (app.isExtraWorkDateOn(d)) {
        // 추가 근무: 정규 근무일 여부와 무관하게 1일 카운트
        count++;
      } else if (app.workDays!.contains(dayName)) {
        count++;
      }
      d = d.add(const Duration(days: 1));
    }
    return count;
  }
}
