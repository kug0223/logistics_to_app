// lib/screens/payroll/payslip_period_helper.dart
//
// 임금명세서 기간 계산 유틸리티
// - 월별 주차 분리 (1일 기준 7일 블록)
// - payScheduleType 기반 발행 유형 결정

import '../../models/core/attendance_model.dart';
import '../../models/core/wage_detail_model.dart';
import '../../utils/format_helper.dart';
import '../../time/kst.dart' show Kst;

// ─── 발행 유형 ───────────────────────────────────────────────────

enum PayslipIssueType {
  daily,    // 일별 (same_day / next_day)
  weekly,   // 주간 (weekly)
  monthly,  // 월간 (monthly)
}

extension PayslipIssueTypeX on PayslipIssueType {
  String get label {
    switch (this) {
      case PayslipIssueType.daily:   return '일별 임금명세서';
      case PayslipIssueType.weekly:  return '주간 임금명세서';
      case PayslipIssueType.monthly: return '월간 임금명세서';
    }
  }

}

// ─── 주차 정보 ────────────────────────────────────────────────────

class WeekPeriod {
  final int weekNo;       // 1 ~ 5
  final DateTime start;   // 주 시작일
  final DateTime end;     // 주 종료일 (같은 달 내)
  final int year;
  final int month;

  const WeekPeriod({
    required this.weekNo,
    required this.start,
    required this.end,
    required this.year,
    required this.month,
  });

  String get label => '$year년 $month월 $weekNo주차 (${_fmt(start)}~${_fmt(end)})';

  String _fmt(DateTime d) => '${d.month}/${d.day}';

  @override
  String toString() => label;
}

// ─── 기간 계산 헬퍼 ───────────────────────────────────────────────

class PayslipPeriodHelper {
  /// [impl_40 · AUD-4 H7/H11] 근무일(attendance.workDate = **KST 자정 instant**)이 속한 주차.
  ///   [weeksOfMonth] 와 **같은 기준**(월요일이 속한 달 · 월~일)을 KST 달력으로 고른다 — 화면마다 따로 계산하지 않는다.
  ///   예전 근무자 상세(_WorkerPayDetailScreen)는 '1일 이전 월요일'부터 세어(subtract) 칩보다 1주차 컸고, 기기 시간대 날짜를 썼다.
  static WeekPeriod weekOfWorkDate(DateTime workDate) {
    // [R6 J27 D14] 주·월 경계 = 근무일 키(`DateTime.utc` · 성분 = KST 달력일 · 시간대·일광절약 영향 없음).
    final monday = Kst.weekStart(workDate); // 근무일(KST 자정 instant) → 그 주 월요일 키
    for (final w in weeksOfMonth(monday.year, monday.month)) {
      if (w.start.year == monday.year && w.start.month == monday.month && w.start.day == monday.day) return w;
    }
    // 월요일은 그 달 주 목록에 항상 있다(weeksOfMonth = 그 달 첫 월요일부터 7일씩) — 방어용.
    return WeekPeriod(weekNo: ((monday.day - 1) ~/ 7) + 1, start: monday,
        end: DateTime.utc(monday.year, monday.month, monday.day + 6), year: monday.year, month: monday.month);
  }

  /// 특정 연월의 주차 목록 반환 — 월요일 기준 월~일(Mon~Sun)
  ///
  /// 이체현황(_calcWeekRanges)과 동일한 기준:
  ///   - 해당 월의 첫 번째 월요일부터 7일씩 끊음
  ///   - 주 종료일이 다음 달로 넘어가도 클립하지 않음 (항상 월~일 전체)
  ///   - 최소 4주차 보장 (UI 칩 표시 용)
  ///   - 월 초 이전 달 주차에 속하는 날(예: 7/1~7/5)은 포함 안 됨
  ///     → 이체현황과 동일하게 제외 처리
  static List<WeekPeriod> weeksOfMonth(int year, int month) {
    final lastDay = DateTime.utc(year, month + 1, 0); // 해당 월 말일(근무일 키 · R6 J27 D14)

    // 주 귀속 원칙: 월요일이 해당 월에 속하는 주만 이 월의 주차로 계산.
    // → 7/1이 수요일이면 7/6(첫 월요일)부터 시작. 6/29주는 6월 마지막주.
    // → 이체현황·급여명세서 모두 동일 기준. 절대 subtract(월요일 포함) 방식으로 바꾸지 말 것.
    final firstDay = DateTime.utc(year, month, 1); // 근무일 키(R6 J27 D14)
    final daysToMonday = (1 - firstDay.weekday + 7) % 7;
    DateTime weekStart = firstDay.add(Duration(days: daysToMonday));

    final weeks = <WeekPeriod>[];
    int weekNo = 1;
    while (!weekStart.isAfter(lastDay)) {
      final weekEnd = weekStart.add(const Duration(days: 6)); // 일요일
      weeks.add(WeekPeriod(
        weekNo: weekNo,
        start: weekStart,
        end: weekEnd, // 다음 달로 넘어갈 수 있음
        year: year,
        month: month,
      ));
      weekStart = weekStart.add(const Duration(days: 7));
      weekNo++;
    }

    // 최소 4주차 보장
    while (weeks.length < 4) {
      final next = weeks.last.start.add(const Duration(days: 7));
      weeks.add(WeekPeriod(
        weekNo: weeks.length + 1,
        start: next,
        end: next.add(const Duration(days: 6)),
        year: year,
        month: month,
      ));
    }

    return weeks;
  }

  /// [W1 12-07] 그 달 주차 전체가 덮는 근무일 구간(KST 근무일 키 · 양끝 포함).
  ///   = [weeksOfMonth] 첫 주 월요일 ~ 마지막 주 일요일. 마지막 주가 다음 달로 넘어가면 그대로 넘어간다
  ///   (예: 2026-12 → 12/7 ~ 2027-01-03). 그 달 첫 월요일 전 날짜는 들어가지 않는다(전달 주차).
  static ({DateTime first, DateTime last}) weekWindowOf(int year, int month) {
    final weeks = weeksOfMonth(year, month);
    return (first: weeks.first.start, last: weeks.last.end);
  }

  /// [W1 12-07] 주급 보기·주간 명세서가 서버에서 읽을 반열린 시각 구간 `[start, end)`.
  ///   = 달력 월 ∪ 주차 구간 — 한 번 읽어 [isInCalendarMonth]·[isInWeekWindow] 로 나눈다.
  ///   첫 월요일은 늘 1일 이후라 시작은 달력 월 1일, 끝은 말일 다음 날과 마지막 주 일요일 다음 날 중 늦은 쪽.
  ///   최대 길이 = 31일 + 6일 = 37일(서버 callableGetAdminAttendances 상한 2년 안).
  static ({DateTime start, DateTime end}) weeklyFetchRangeOf(int year, int month) {
    final month0 = Kst.monthRangeOf(year, month);
    final w = weekWindowOf(year, month);
    final windowEnd = Kst.midnightOf(w.last.year, w.last.month, w.last.day + 1);
    return (start: month0.start, end: windowEnd.isAfter(month0.end) ? windowEnd : month0.end);
  }

  /// 근무일(KST 자정 instant 또는 근무일 키)이 그 달 주차 구간 안인가.
  static bool isInWeekWindow(DateTime workDate, int year, int month) {
    final d = Kst.dayOf(workDate);
    final w = weekWindowOf(year, month);
    return !d.isBefore(w.first) && !d.isAfter(w.last);
  }

  /// 근무일이 그 달력 월(KST)인가 — 월 보기·월 합계용.
  static bool isInCalendarMonth(DateTime workDate, int year, int month) =>
      Kst.isInMonth(workDate, year, month);

  /// [W1 12-07] [weeklyFetchRangeOf] 로 한 번 읽은 기록을 둘로 나눈다.
  ///   month = 달력 월(월 보기·월 합계·다른 탭) · weekWindow = 주차 구간(주급 보기·주간 명세서).
  ///   두 목록은 겹칠 수 있다(같은 기록 객체). 월 목록에는 다음 달 날짜가 들어가지 않는다.
  static ({List<AttendanceModel> month, List<AttendanceModel> weekWindow}) splitMonthAndWeekWindow(
      List<AttendanceModel> records, int year, int month) {
    return (
      month: records.where((r) => isInCalendarMonth(r.workDate, year, month)).toList(),
      weekWindow: records.where((r) => isInWeekWindow(r.workDate, year, month)).toList(),
    );
  }

  /// AttendanceModel 리스트를 특정 주차로 필터링
  static List<AttendanceModel> filterByWeek(
    List<AttendanceModel> records,
    WeekPeriod week,
  ) {
    return records.where((r) {
      // [impl_53 · AUD-4 H8] workDate = KST 자정 instant — 기기 성분으로 읽으면 UTC 기기에서 D-1(월요일 근무가 빠지고
      //   다음 주 월요일이 들어온다). KST 달력 키(FormatHelper.toKstDate · UTC 필드)로 비교한다. 주 경계는 달력일 그대로.
      final d = FormatHelper.toKstDate(r.workDate);
      final s = DateTime.utc(week.start.year, week.start.month, week.start.day);
      final e = DateTime.utc(week.end.year, week.end.month, week.end.day);
      return !d.isBefore(s) && !d.isAfter(e);
    }).toList();
  }

  /// 특정 연월의 모든 레코드를 주차별로 그룹화
  static Map<WeekPeriod, List<AttendanceModel>> groupByWeek(
    List<AttendanceModel> records,
    int year,
    int month,
  ) {
    final weeks = weeksOfMonth(year, month);
    return {
      for (final w in weeks)
        w: filterByWeek(records, w),
    };
  }

  /// 주차 레이블 (e.g. "2026년 5월 3주차 (5/15~5/21)")
  static String weekLabel(int year, int month, int weekNo) {
    final weeks = weeksOfMonth(year, month);
    if (weekNo < 1 || weekNo > weeks.length) return '$year년 $month월 $weekNo주차';
    return weeks[weekNo - 1].label;
  }

}

// ─── 집계 임금명세서 데이터 ────────────────────────────────────────

/// 여러 AttendanceModel을 집계한 임금명세서용 데이터
class AggregatedPayslipData {
  // 사업장
  final String businessName;
  final String businessNumber;
  final String businessAddress;
  final String ownerName;

  // 근무자
  final String workerName;
  final String workerBirthDate;

  // 기간
  final PayslipIssueType issueType;
  final int year;
  final int month;
  final int? weekNo;      // 주간일 때만 사용
  final DateTime periodStart;
  final DateTime periodEnd;

  // 집계 데이터 (wageDetail 합산)
  final int totalWorkDays;
  final int totalWorkMinutes;
  final int totalScheduledMinutes;
  final int totalBreakMinutes;
  final int totalOvertimeMinutes;
  final int totalNightMinutes;

  // 지급 항목 합산
  final int totalBaseAmount;
  final int totalOvertimeAmount;
  final int totalNightAmount;
  final int totalWeeklyHolidayAmount;
  final int totalAdditionalAmount;
  final int totalDeductionAmount;
  final int totalGrossAmount;       // 세전 총액

  // 공제 항목 합산
  final int totalNationalPension;
  final int totalHealthInsurance;
  final int totalLtcInsurance;
  final int totalEmploymentInsurance;
  final int totalIncomeTax;
  final int totalRetroactiveDeduction;
  final int totalInsuranceDeduction; // 총 공제액 = 실제로 뗀 공제 합(이월·한도 넘김 반영 · 세전 − 이 값 = 실수령)

  /// [12-05] 공제 줄(모델 canonical 합 — WageDetailModel.sumDeductionLines). 명세서·화면은 이 목록만 나열한다.
  final List<WageDeductionLine> deductionLines;

  // 실수령액
  final int totalNetWage;

  // 공제 방식 라벨 (첫 번째 레코드 기준)
  final String taxDeductionTypeLabel;

  // 일별 상세 (PDF 2페이지용)
  final List<DailyRecord> dailyRecords;

  // 지급일
  final DateTime? paymentDate;

  /// [R7-PRE1A.2] 지급 대상이 아니라서 일별 상세에서 빠진 날 수.
  ///
  ///   무단결근·결근으로 0원 마감된 날이다. 관리자 물리 노쇼
  ///   (`callableBatchSetNoShow`)는 wageDetail 없이 wageStatus=confirmed 를
  ///   쓰기 때문에, 명세서 모집단에는 들어오면서 집계에서는 빠진다.
  ///   DEV 실측(2026-09): 모집단 7건 중 2건이 그랬다.
  ///
  ///   빼는 것 자체는 맞다 — 일하지 않은 날에 지급액이 없다. 다만 **말없이**
  ///   빼면 안 된다. 임금명세서는 근로기준법 제48조 서면 교부 대상이고,
  ///   받는 사람이 "내 근무일이 왜 하나 적지?"를 물어볼 화면이 없다.
  final int notPayableDays;

  /// 금액을 읽을 수 없어 빠진 날 수 — **오류다.**
  ///
  ///   지급 대상인데 wageDetail 이 없는 경우. 지금 알려진 경로는 없지만,
  ///   생기면 0원으로 조용히 흡수되지 않고 이 숫자로 드러나야 한다.
  final int unreadableDays;

  const AggregatedPayslipData({
    required this.businessName,
    this.businessNumber = '',
    this.businessAddress = '',
    this.ownerName = '',
    required this.workerName,
    this.workerBirthDate = '',
    required this.issueType,
    required this.year,
    required this.month,
    this.weekNo,
    required this.periodStart,
    required this.periodEnd,
    required this.totalWorkDays,
    required this.totalWorkMinutes,
    required this.totalScheduledMinutes,
    required this.totalBreakMinutes,
    required this.totalOvertimeMinutes,
    required this.totalNightMinutes,
    required this.totalBaseAmount,
    required this.totalOvertimeAmount,
    required this.totalNightAmount,
    required this.totalWeeklyHolidayAmount,
    required this.totalAdditionalAmount,
    required this.totalDeductionAmount,
    required this.totalGrossAmount,
    required this.totalNationalPension,
    required this.totalHealthInsurance,
    required this.totalLtcInsurance,
    required this.totalEmploymentInsurance,
    required this.totalIncomeTax,
    required this.totalRetroactiveDeduction,
    required this.totalInsuranceDeduction,
    this.deductionLines = const [],
    required this.totalNetWage,
    required this.taxDeductionTypeLabel,
    required this.dailyRecords,
    this.paymentDate,
    this.notPayableDays = 0,
    this.unreadableDays = 0,
  });

  /// [12-06 감사8 F7] 집계 명세서의 지급일 = 전부 이체 완료일 때 마지막 이체일 · 아니면 null.
  static DateTime? aggregatedTransferDateOf(List<AttendanceModel> records) {
    if (records.isEmpty) return null;
    DateTime? last;
    for (final r in records) {
      final t = r.transferDate;
      if (r.wageStatus != AttendanceModel.wageTransferred || t == null) return null; // presentation-ok: 지급일 근거 판정(상태 표시 아님)
      if (last == null || t.isAfter(last)) last = t;
    }
    return last;
  }

  /// AttendanceModel 리스트 → AggregatedPayslipData
  factory AggregatedPayslipData.fromRecords({
    required List<AttendanceModel> records,
    required String workerName,
    required PayslipIssueType issueType,
    required int year,
    required int month,
    int? weekNo,
    required DateTime periodStart,
    required DateTime periodEnd,
    String businessNumber = '',
    String businessAddress = '',
    String ownerName = '',
    String workerBirthDate = '',
    DateTime? paymentDate,
  }) {
    if (records.isEmpty) throw ArgumentError('records는 비어있을 수 없습니다');

    // wageDetail이 있는 레코드만 집계
    final valid = records.where((r) => r.wageDetail != null).toList();

    // [R7-PRE1A.2] 빠진 것을 **세어 둔다.** 예전에는 그냥 사라졌다.
    //
    //   빠지는 이유가 두 가지인데 뜻이 전혀 다르다:
    //     · 무단결근·결근 0원  → 지급 대상이 아니다. 오류가 아니다.
    //     · 그 밖에 금액을 못 읽음 → 오류다. 0원으로 흡수하면 안 된다.
    //   하나로 뭉뚱그리면 둘 다 "그냥 없는 날"이 된다.
    final missing = records.where((r) => r.wageDetail == null).toList();
    final notPayable = missing.where((r) =>
        (r.status == AttendanceModel.statusNoShow ||
         r.status == AttendanceModel.statusAbsent) &&
        (r.finalWage ?? 0) == 0).length;
    final unreadable = missing.length - notPayable;

    int sumInt(int Function(AttendanceModel) f) =>
        valid.fold(0, (acc, r) => acc + f(r));

    WageDetailModel wd(AttendanceModel r) => r.wageDetail!;

    return AggregatedPayslipData(
      businessName: records.first.businessName,
      businessNumber: businessNumber,
      businessAddress: businessAddress,
      ownerName: ownerName,
      workerName: workerName,
      workerBirthDate: workerBirthDate,
      issueType: issueType,
      year: year,
      month: month,
      weekNo: weekNo,
      periodStart: periodStart,
      periodEnd: periodEnd,
      totalWorkDays: valid.length,
      totalWorkMinutes:        sumInt((r) => wd(r).workMinutes),
      totalScheduledMinutes:   sumInt((r) => wd(r).scheduledMinutes),
      totalBreakMinutes:       sumInt((r) => wd(r).breakMinutes),
      totalOvertimeMinutes:    sumInt((r) => wd(r).overtimeMinutes),
      totalNightMinutes:       sumInt((r) => wd(r).nightMinutes),
      totalBaseAmount:         sumInt((r) => wd(r).baseAmount),
      totalOvertimeAmount:     sumInt((r) => wd(r).overtimeAmount),
      totalNightAmount:        sumInt((r) => wd(r).nightAmount),
      totalWeeklyHolidayAmount:sumInt((r) => wd(r).weeklyHolidayAmount),
      totalAdditionalAmount:   sumInt((r) => wd(r).additionalAmount),
      totalDeductionAmount:    sumInt((r) => wd(r).deductionAmount),
      totalGrossAmount:        sumInt((r) => wd(r).totalAmount),
      totalNationalPension:    sumInt((r) => wd(r).nationalPensionDeduction),
      totalHealthInsurance:    sumInt((r) => wd(r).healthInsuranceDeduction),
      totalLtcInsurance:       sumInt((r) => wd(r).ltcInsuranceDeduction),
      totalEmploymentInsurance:sumInt((r) => wd(r).employmentInsuranceDeduction),
      totalIncomeTax:          sumInt((r) => wd(r).incomeTaxDeduction),
      totalRetroactiveDeduction:sumInt((r) => wd(r).retroactiveDeduction),
      totalInsuranceDeduction: WageDetailModel.sumCollectedDeduction(valid.map(wd)),
      deductionLines: WageDetailModel.sumDeductionLines(valid.map(wd)),
      totalNetWage:            sumInt((r) => wd(r).effectiveNetWage),
      // [Q-03 fix] 기간 내 공제 유형이 혼재할 때 first 레코드 라벨만 사용하던 문제 수정.
      // 유의미한(non-none) 라벨 집합을 구해 단일이면 그 라벨, 복수이면 '·' 구분 결합.
      taxDeductionTypeLabel: () {
        final meaningful = valid
            .map((r) => r.wageDetail!.taxDeductionLabel)
            .where((l) => l != '세금 없음')
            .toSet();
        if (meaningful.isEmpty) return '세금 없음';
        return meaningful.join('·');
      }(),
      // wageDetail 있는 레코드만 일별 상세에 포함 (빈 행 방지)
      dailyRecords: valid.map((r) => DailyRecord.fromAttendance(r)).toList()
        ..sort((a, b) => a.workDate.compareTo(b.workDate)),
      // [12-06 감사8 F7] 지급일은 실제 이체일에서만 — 모든 건이 이체 완료이고 이체일이 있으면 마지막 이체일.
      //   하나라도 미이체·이체일 없음이면 null(PDF 가 행을 숨긴다 · 단건 명세서 PAYSLIP-07 과 같은 규칙).
      //   예전에는 호출자가 넘기지 않아 '지급일: 연.월'(달 이름)을 지급일처럼 찍었다.
      paymentDate: paymentDate ?? aggregatedTransferDateOf(valid),
      notPayableDays: notPayable,
      unreadableDays: unreadable,
    );
  }

  /// 기간 제목 (PDF 헤더용)
  String get periodTitle {
    switch (issueType) {
      case PayslipIssueType.weekly:
        final w = weekNo ?? 1;
        final s = '${periodStart.month}/${periodStart.day}';
        final e = '${periodEnd.month}/${periodEnd.day}';
        return '$year년 $month월 $w주차 임금명세서 ($s~$e)';
      case PayslipIssueType.monthly:
        return '$year년 $month월 임금명세서';
      case PayslipIssueType.daily:
        return '$year년 $month월 ${periodStart.day}일 임금명세서';
    }
  }

  bool get hasDeductions => deductionLines.isNotEmpty;

  /// 메모가 있는 일별 레코드 목록 (특이사항 섹션용)
  List<DailyRecord> get memoRecords =>
      dailyRecords.where((r) => r.memo != null && r.memo!.isNotEmpty).toList();

  bool get hasMemos => memoRecords.isNotEmpty;
}

/// 일별 상세 행 (PDF 2페이지 테이블용)
class DailyRecord {
  final DateTime workDate;
  final String? checkIn;
  final String? checkOut;
  final int workMinutes;
  final int overtimeMinutes;
  final int nightMinutes;
  /// ✅ 의도된 netWage 필드명:
  ///   WageDetailModel.netWage와 이름이 같지만 별개 클래스의 필드다.
  ///   fromAttendance()에서 wageDetail.effectiveNetWage로 채우므로
  ///   미확정 레코드도 totalAmount - totalInsuranceDeduction으로 올바르게 계산된다.
  ///   이 필드를 직접 참조해도 effectiveNetWage 규칙 위반이 아니다.
  final int netWage;
  final String status;
  final String? memo;

  const DailyRecord({
    required this.workDate,
    this.checkIn,
    this.checkOut,
    required this.workMinutes,
    required this.overtimeMinutes,
    required this.nightMinutes,
    required this.netWage,
    required this.status,
    this.memo,
  });

  factory DailyRecord.fromAttendance(AttendanceModel a) {
    final wd = a.wageDetail;
    final net = wd?.effectiveNetWage ?? 0;
    return DailyRecord(
      workDate: a.workDate,
      checkIn: Kst.trimToHm(a.checkIn),
      checkOut: Kst.trimToHm(a.checkOut),
      workMinutes: wd?.workMinutes ?? 0,
      overtimeMinutes: wd?.overtimeMinutes ?? 0,
      nightMinutes: wd?.nightMinutes ?? 0,
      netWage: net,
      status: a.status,
      memo: wd?.memo,
    );
  }
}
