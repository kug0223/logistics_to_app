import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../api/alfit_api.dart';
import '../models/core/attendance_model.dart';
import '../utils/settled_pay_sum.dart';
import '../time/time.dart';
import 'firestore_service.dart';
import '../presentation/person_name.dart';

// ─── 리뷰 통계 상태 ─────────────────────────────────────────────
// [SECURITY-ADMIN-REVIEW-STATS-AGGREGATE 2026-09-05]
// NO_DATA / SUPPRESSED / UNAVAILABLE 세 가지 상태를 명시적으로 구분.
// nullable bool 2개로 표현하면 불가능한 상태가 생기므로 enum 사용.
enum ReviewStatsState {
  available,    // 쿼리 성공 + reviewCount >= 1 + 미억제
  noData,       // 쿼리 성공 + reviewCount == 0 (또는 초기값)
  suppressed,   // 쿼리 성공 + reviewCount < 3 + wage-only SUB_ADMIN
  unavailable,  // callable 실패 (어느 사업장이라도)
}

// ─── 출근 통계 완전성 상태 ───────────────────────────────────────
// [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
// AVAILABLE: 모든 사업장 callable 성공 + limitReached=false + 완전한 행 파싱.
// UNAVAILABLE: callable 실패 / limitReached=true / envelope 오류 / 행 파싱 실패.
// 정상 응답 0건도 AVAILABLE — 집계 데이터 없음은 실패가 아님.
enum AttendanceStatsState {
  available,    // 완전하고 신뢰할 수 있는 출근 데이터
  unavailable,  // 부분적이거나 조회 실패한 데이터 — 집계 표시 금지
}

/// 단일 사업장 callableGetMonthlyReviewStatsByBiz 응답 DTO.
/// suppressed=true 시 ratingSum 등 민감 필드는 null.
/// transport 실패와 NO_DATA를 절대 혼동하지 않음 —
/// transport 실패는 throw로 전파, empty()는 reviewCount==0 성공 응답 전용.
class ReviewStatsDto {
  final int reviewCount;
  final bool suppressed;
  final int? ratingSum;
  final int? rehireYesCount;
  final int? rehireNoCount;
  final Map<String, int>? positiveTagCounts;

  const ReviewStatsDto({
    required this.reviewCount,
    required this.suppressed,
    this.ratingSum,
    this.rehireYesCount,
    this.rehireNoCount,
    this.positiveTagCounts,
  });

  /// NO_DATA (reviewCount==0) 성공 응답용 — transport 실패에 사용 금지
  const ReviewStatsDto.empty()
      : reviewCount = 0,
        suppressed = false,
        ratingSum = 0,
        rehireYesCount = 0,
        rehireNoCount = 0,
        positiveTagCounts = const {};

  /// callableGetMonthlyReviewStatsByBiz 응답을 엄격하게 파싱한다.
  /// 필수 키 누락·잘못된 타입·불변식 위반 → FormatException throw.
  /// throw는 호출부의 독립 review try/catch가 ReviewStatsState.unavailable로 매핑.
  /// [SECURITY-MONTHLY-REVIEWS-STATS-DTO-VALIDATION 2026-09-05]
  static ReviewStatsDto fromMap(Map<String, dynamic> m) {
    // ── 공통 필수 키 존재 확인 ──────────────────────────────────────
    if (!m.containsKey('reviewCount')) {
      throw FormatException('ReviewStatsDto: reviewCount 키 누락');
    }
    if (!m.containsKey('suppressed')) {
      throw FormatException('ReviewStatsDto: suppressed 키 누락');
    }

    // ── reviewCount: num, finite, integer, >= 0 ─────────────────────
    final rawCount = m['reviewCount'];
    if (rawCount is! num) {
      throw FormatException(
          'ReviewStatsDto: reviewCount가 num이 아님 (${rawCount.runtimeType})');
    }
    if (!rawCount.isFinite || rawCount != rawCount.toInt()) {
      throw FormatException(
          'ReviewStatsDto: reviewCount 유효하지 않음 ($rawCount)');
    }
    final reviewCount = rawCount.toInt();
    if (reviewCount < 0) {
      throw FormatException('ReviewStatsDto: reviewCount가 음수 ($reviewCount)');
    }

    // ── suppressed: bool only (0/1/null/"true" 등 거부) ────────────
    final rawSuppressed = m['suppressed'];
    if (rawSuppressed is! bool) {
      throw FormatException(
          'ReviewStatsDto: suppressed가 bool이 아님 (${rawSuppressed.runtimeType})');
    }
    final suppressed = rawSuppressed;

    // ── 억제 응답 경로 ──────────────────────────────────────────────
    if (suppressed) {
      // 억제 응답 불변식: reviewCount > 0 (서버 zero-count 수정과 동기)
      if (reviewCount == 0) {
        throw FormatException(
            'ReviewStatsDto: suppressed=true이나 reviewCount=0 (서버 불변식 위반)');
      }
      // 민감 필드는 키 존재 + 명시적 null 필수 (키 누락도 거부)
      for (final key in [
        'ratingSum', 'rehireYesCount', 'rehireNoCount', 'positiveTagCounts',
      ]) {
        if (!m.containsKey(key)) {
          throw FormatException('ReviewStatsDto: suppressed 응답에 $key 키 없음');
        }
        if (m[key] != null) {
          throw FormatException(
              'ReviewStatsDto: suppressed=true이나 $key가 null이 아님');
        }
      }
      return ReviewStatsDto(reviewCount: reviewCount, suppressed: true);
    }

    // ── 미억제 응답 경로 — 로컬 헬퍼로 각 메트릭 검증 ───────────────
    int requireNonNegInt(String key) {
      if (!m.containsKey(key)) {
        throw FormatException('ReviewStatsDto: $key 키 누락');
      }
      final v = m[key];
      if (v is! num) {
        throw FormatException(
            'ReviewStatsDto: $key가 num이 아님 (${v.runtimeType})');
      }
      if (!v.isFinite || v != v.toInt()) {
        throw FormatException('ReviewStatsDto: $key 유효하지 않음 ($v)');
      }
      final i = v.toInt();
      if (i < 0) throw FormatException('ReviewStatsDto: $key가 음수 ($i)');
      return i;
    }

    final ratingSum = requireNonNegInt('ratingSum');
    final rehireYesCount = requireNonNegInt('rehireYesCount');
    final rehireNoCount = requireNonNegInt('rehireNoCount');

    // 재고용 답변 합산 <= 전체 리뷰 수 (wouldRehire=null 허용 설계와 일치)
    if (rehireYesCount + rehireNoCount > reviewCount) {
      throw FormatException(
          'ReviewStatsDto: rehire count 불변식 위반 '
          '(yes=$rehireYesCount + no=$rehireNoCount > count=$reviewCount)');
    }

    // positiveTagCounts: Map, 키=String, 값=non-negative integer
    if (!m.containsKey('positiveTagCounts')) {
      throw FormatException('ReviewStatsDto: positiveTagCounts 키 누락');
    }
    final rawTags = m['positiveTagCounts'];
    if (rawTags is! Map) {
      throw FormatException('ReviewStatsDto: positiveTagCounts가 Map이 아님');
    }
    final positiveTagCounts = <String, int>{};
    for (final entry in rawTags.entries) {
      if (entry.key is! String) {
        throw FormatException(
            'ReviewStatsDto: positiveTagCounts 키가 String이 아님 '
            '(${entry.key.runtimeType})');
      }
      final v = entry.value;
      if (v is! num) {
        throw FormatException(
            'ReviewStatsDto: positiveTagCounts["${entry.key}"] 값이 num이 아님');
      }
      if (!v.isFinite || v != v.toInt()) {
        throw FormatException(
            'ReviewStatsDto: positiveTagCounts["${entry.key}"] 값 유효하지 않음 ($v)');
      }
      final i = v.toInt();
      if (i < 0) {
        throw FormatException(
            'ReviewStatsDto: positiveTagCounts["${entry.key}"] 값이 음수 ($i)');
      }
      positiveTagCounts[entry.key as String] = i;
    }

    // NO_DATA 불변식: reviewCount=0이면 모든 집계는 0/빈맵이어야 함
    if (reviewCount == 0 &&
        (ratingSum != 0 ||
            rehireYesCount != 0 ||
            rehireNoCount != 0 ||
            positiveTagCounts.isNotEmpty)) {
      throw FormatException(
          'ReviewStatsDto: reviewCount=0이나 집계값 존재 (서버 불변식 위반)');
    }

    return ReviewStatsDto(
      reviewCount: reviewCount,
      suppressed: false,
      ratingSum: ratingSum,
      rehireYesCount: rehireYesCount,
      rehireNoCount: rehireNoCount,
      positiveTagCounts: positiveTagCounts,
    );
  }
}

// ─── 데이터 모델 ────────────────────────────────────────────────

class BusinessOption {
  final String id;
  final String name;
  /// [J14] 이름을 읽지 못했다(사업장은 있다고 본다 · 통계는 id 로 그대로 걸러진다).
  final bool nameUnknown;
  const BusinessOption({required this.id, required this.name, this.nameUnknown = false});

  static const String unknownName = '이름 확인 불가 사업장';
}

class MonthlyTrend {
  final int year;
  final int month;
  final int workCount;
  final int totalWage;
  final int workerCount;
  /// [LABOR1] 그 달 확정 급여 세전·실수령 합(SettledPaySum). 없으면(옛 생성자) 세전 모름.
  final SettledPaySum? paySum;
  const MonthlyTrend({
    required this.year,
    required this.month,
    required this.workCount,
    required this.totalWage,
    required this.workerCount,
    this.paySum,
  });

  SettledPaySum get pay => paySum ?? SettledPaySum(count: totalWage > 0 ? 1 : 0, netKnown: totalWage, grossKnown: null);

  /// [LABOR1 · _54 교정] 월별 막대 툴팁 문구 — 세전·실수령 + 일부 누락이면 공용 부분합 안내(grossNote/netNote).
  ///   화면은 이 문구를 그대로 쓴다(툴팁을 화면에서 따로 조립하지 않는다).
  String tooltipText(String Function(int) format) {
    final p = pay;
    return [
      '$month월',
      '${SettledPaySum.grossLabel} ${p.grossText(format)}',
      '${SettledPaySum.netLabel} ${p.netText(format)}',
      if (p.grossNote != null) p.grossNote!,
      if (p.netNote != null) p.netNote!,
      '전체 근태 $workCount건',
    ].join('\n');
  }
}

class WorkerException {
  final String userId;
  final String userName;
  final String businessName;
  final int lateCount;
  final int absentCount;
  const WorkerException({
    required this.userId,
    required this.userName,
    required this.businessName,
    required this.lateCount,
    required this.absentCount,
  });
}

/// Level 1 — 연간 개요
class AnnualStatsData {
  final int year;
  final String? filterBusinessId;

  // 연간 KPI (선택 연도)
  final int totalWage;
  final int totalWorkCount;
  final int totalWorkerCount; // 중복 제거한 인원

  // 전년 대비
  final int prevYearTotalWage;
  final int prevYearTotalWorkCount;

  // [ADMIN-STATS-CLOSEOUT] 출근율·노쇼율의 분모 = 그해 근태 문서 수.
  //   0 이면 계산 불가('-'), 아니면 0% 도 실제 값이다.
  final int attendanceRecordCount;

  // [UNKNOWN-ATTENDANCE] status 를 확인할 수 없는 근태 수(올해·전년). 분자(출근·노쇼)에 넣지 않는다.
  //   0 보다 크면 출근율·노쇼율은 숫자 대신 '확인 필요'로 보인다 — 분모에서 조용히 빼지 않는다.
  final int unconfirmedAttendanceCount;
  final int prevUnconfirmedAttendanceCount;

  // 출근율 (연간 누적)
  final double attendanceRate;    // 정시 / 전체 %
  final double prevYearAttendanceRate;

  // 재고용률 (연간 리뷰 기준)
  final double rehireRate;
  final double avgRating;

  // 노쇼율
  final int noShowCount;
  final double noShowRate;       // noShow / 전체 * 100
  final double prevYearNoShowRate;

  // 업무별 인건비 (상위 5개, workType → wage)
  final Map<String, int> wageByWorkType;

  // 월별 추이 (12개월)
  final List<MonthlyTrend> monthlyTrends;

  // 주의 직원 (최근 데이터 있는 달 기준, 지각 2회↑ or 결근 1회↑)
  final List<WorkerException> exceptions;
  final int exceptionMonth; // 예외가 집계된 월


  // 리뷰 통계 상태 — NO_DATA / SUPPRESSED / UNAVAILABLE / AVAILABLE
  final ReviewStatsState reviewStatsState;

  // 출근 통계 완전성 상태 — [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
  final AttendanceStatsState attendanceStatsState;
  final AttendanceStatsState prevAttendanceStatsState;

  const AnnualStatsData({
    required this.year,
    this.filterBusinessId,
    required this.totalWage,
    required this.totalWorkCount,
    required this.totalWorkerCount,
    required this.prevYearTotalWage,
    required this.prevYearTotalWorkCount,
    this.attendanceRecordCount = 0,
    this.unconfirmedAttendanceCount = 0,
    this.prevUnconfirmedAttendanceCount = 0,
    required this.attendanceRate,
    required this.prevYearAttendanceRate,
    required this.rehireRate,
    required this.avgRating,
    required this.noShowCount,
    required this.noShowRate,
    required this.prevYearNoShowRate,
    required this.wageByWorkType,
    required this.monthlyTrends,
    required this.exceptions,
    required this.exceptionMonth,
    this.reviewStatsState = ReviewStatsState.noData,
    this.attendanceStatsState = AttendanceStatsState.available,
    this.prevAttendanceStatsState = AttendanceStatsState.available,
    this.paySum,
  });

  /// [LABOR1 · 대표 12-08] 올해 확정 급여 세전·실수령 합(SettledPaySum.of). [totalWage] = 그 실수령 알려진 합(전년 대비·정렬용).
  final SettledPaySum? paySum;

  /// 화면이 읽는 합 — 서비스는 늘 [paySum] 을 채운다. 없으면(옛 생성자) 실수령만 알고 세전은 모름.
  SettledPaySum get pay => paySum ??
      SettledPaySum(count: totalWorkCount > 0 ? totalWorkCount : (totalWage > 0 ? 1 : 0), netKnown: totalWage, grossKnown: null);

  double get wageDeltaPct {
    if (prevYearTotalWage == 0) return 0;
    return (totalWage - prevYearTotalWage) / prevYearTotalWage * 100;
  }

  double get workCountDeltaPct {
    if (prevYearTotalWorkCount == 0) return 0;
    return (totalWorkCount - prevYearTotalWorkCount) /
        prevYearTotalWorkCount *
        100;
  }
}

class UserInfo {
  final String name;
  final String? gender;
  final String? phone;
  /// [R7-PRE1A.1] 이 사업장에서의 사람 번호(`W-014`). 모르면 null.
  ///
  ///   사업장 범위 조회가 실어 준다. 월 근태 파일이 사람을 가릴 수단이
  ///   이름뿐이면 동명이인이 한 줄로 읽힌다.
  final String? personNo;

  const UserInfo({
    required this.name,
    this.gender,
    this.phone,
    this.personNo,
  });
}

/// Level 2 — 월 상세
class WorkerMonthSummary {
  final String userId;
  final String userName;
  final int totalDays;
  final int presentDays;
  final int lateDays;
  final int absentDays;
  /// [ADMIN-MONTHLY-1] 출근했지만 퇴근이 확인되지 않은 건(missed_checkout) — 결근과 따로 센다.
  final int missedCheckoutDays;
  /// [UNKNOWN-ATTENDANCE] status 를 확인할 수 없는 건 — 결근이 아니라 '근태 확인 필요'.
  final int unconfirmedDays;
  final int totalWage;
  final List<AttendanceModel> records;
  /// [ADMIN-MONTHLY-1] 이 사업장의 인력번호(`P-002`). 동명이인을 화면에서 가르는 수단. 모르면 null.
  final String? personNo;
  /// [ADMIN-STATS-CLOSEOUT] 확정·이체된 근무가 하나라도 있는가. 금액 0 과 '미확정'을 가르는 근거다
  ///   (노쇼 확정 0원은 확정이다 — 금액만 보고 미확정이라 하지 않는다).
  final bool hasSettledWage;
  const WorkerMonthSummary({
    required this.userId,
    required this.userName,
    required this.totalDays,
    required this.presentDays,
    required this.lateDays,
    required this.absentDays,
    this.missedCheckoutDays = 0,
    this.unconfirmedDays = 0,
    required this.totalWage,
    required this.records,
    this.personNo,
    this.hasSettledWage = false,
  });
}

class MonthDetailData {
  final int year;
  final int month;
  final int presentCount;
  final int lateCount;
  final int absentCount;
  /// [ADMIN-MONTHLY-1] 퇴근 미확인(missed_checkout) 건수 — 결근에 넣지 않는다.
  final int missedCheckoutCount;
  /// [UNKNOWN-ATTENDANCE] status 를 확인할 수 없는 건수 — 결근에 넣지 않고, 전체(분모)에서도 빼지 않는다.
  final int unconfirmedCount;
  final int totalWage;
  /// [ADMIN-STATS-CLOSEOUT] 확정·이체 근무 건수 — 총 인건비 0원이 '확정 0원'인지 '확정 없음'인지 가른다.
  final int settledCount;
  final List<WorkerMonthSummary> workers;
  final double avgRating;
  final int rehireCount;
  final int noRehireCount;
  final Map<String, int> posTagFreq;
  final Map<String, int> impTagFreq;
  final List<AttendanceModel> rawAttendance;
  final Map<String, UserInfo> userInfoMap;

  // 리뷰 통계 상태
  final ReviewStatsState reviewStatsState;

  // 출근 통계 완전성 상태 — [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
  final AttendanceStatsState attendanceStatsState;

  const MonthDetailData({
    required this.year,
    required this.month,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
    this.missedCheckoutCount = 0,
    this.unconfirmedCount = 0,
    required this.totalWage,
    this.settledCount = 0,
    required this.workers,
    required this.avgRating,
    required this.rehireCount,
    required this.noRehireCount,
    required this.posTagFreq,
    required this.impTagFreq,
    required this.rawAttendance,
    required this.userInfoMap,
    this.reviewStatsState = ReviewStatsState.noData,
    this.attendanceStatsState = AttendanceStatsState.available,
    this.paySum,
  });

  /// [LABOR1 · 대표 12-08] 그 달 확정 급여 세전·실수령 합(SettledPaySum.of). [totalWage] = 실수령 알려진 합.
  final SettledPaySum? paySum;

  /// 화면이 읽는 합 — 서비스는 늘 [paySum] 을 채운다. 없으면(옛 생성자) 실수령만 알고 세전은 모름.
  SettledPaySum get pay => paySum ??
      SettledPaySum(count: settledCount > 0 ? settledCount : (totalWage > 0 ? 1 : 0), netKnown: totalWage, grossKnown: null);

  int get totalAttendanceCount =>
      presentCount + lateCount + absentCount + missedCheckoutCount + unconfirmedCount;
  double get attendanceRate => totalAttendanceCount == 0
      ? 0
      : presentCount / totalAttendanceCount * 100;
}

/// [STATS-TO-ATTENDANCE.27] 월 상세 근태 현황 칸 하나 — 집계와 내역 목록이 같은 분류를 쓴다.
enum StatsAttendanceBucket { present, late, missedCheckout, absent, unconfirmed }

/// [STATS-TO-ATTENDANCE.27] 통계가 센 원본 근태 문서와 사람 표시 정보.
///   내역 목록이 이것을 조건으로 고른다 — 숫자와 목록이 같은 문서를 본다.
class StatsAttendanceSnapshot {
  final List<AttendanceModel> records;
  final Map<String, UserInfo> userInfo;
  const StatsAttendanceSnapshot({required this.records, required this.userInfo});
}

// ─── 출근 조회 결과 래퍼 ──────────────────────────────────────────
// AdminStatsService 파일 전용 — 외부 노출 금지.
// [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
class _AttFetchResult {
  final List<AttendanceModel> rows;
  final AttendanceStatsState state;

  const _AttFetchResult({
    required this.rows,
    required this.state,
  });
}

// ─── 서비스 ─────────────────────────────────────────────────────

class AdminStatsService {
  final _db = FirebaseFirestore.instance;

  // ── 사업장 목록 로드 ─────────────────────────────────────────

  Future<List<BusinessOption>> getBusinessOptions(
      List<String> businessIds) async {
    if (businessIds.isEmpty) return [];
    // [J14] 한 사업장 읽기 실패 = 목록에서 빼지 않는다(필터에서 사라지면 '없는 사업장'처럼 보인다).
    //   그 칸의 이름만 확인 불가로 두고 나머지는 그대로. 정말 없는 문서(성공 · exists=false)만 뺀다.
    final docs = await Future.wait(
      businessIds.map((id) => ApiResult.guard(() => _db
          .collection('businesses')
          .doc(id)
          .get()
          .timeout(const Duration(seconds: 15)))),
    );
    final options = <BusinessOption>[];
    for (int i = 0; i < businessIds.length; i++) {
      switch (docs[i]) {
        case ApiOk(value: final doc) when doc.exists:
          options.add(BusinessOption(
            id: businessIds[i],
            name: doc.data()?['name'] as String? ?? businessIds[i],
          ));
        case ApiOk():
          break; // 정말 없음
        case ApiFailure(:final error):
          debugPrint('⚠️ 사업장 조회 실패 (${businessIds[i]}): ${error.code}');
          options.add(BusinessOption(id: businessIds[i], name: BusinessOption.unknownName, nameUnknown: true));
      }
    }
    return options;
  }

  // ── Level 1: 연간 통계 ───────────────────────────────────────

  Future<AnnualStatsData> getAnnualStats({
    required List<String> businessIds,
    String? filterBusinessId,
    required int year,
  }) async {
    try {
      return await _getAnnualStatsInternal(
        businessIds: businessIds,
        filterBusinessId: filterBusinessId,
        year: year,
      ).timeout(const Duration(seconds: 30));
    } catch (e, st) {
      debugPrint('❌ getAnnualStats 실패: $e\n$st');
      return _emptyAnnual(year, filterBusinessId);
    }
  }

  Future<AnnualStatsData> _getAnnualStatsInternal({
    required List<String> businessIds,
    String? filterBusinessId,
    required int year,
  }) async {
    final ids = filterBusinessId != null ? [filterBusinessId] : businessIds;
    if (ids.isEmpty) return _emptyAnnual(year, filterBusinessId);

    // [TZ-FIX] device timezone 독립 — KST(UTC+9) 자정을 UTC boundary로 명시 계산.
    // 기존 DateTime(year,1,1)은 device local timezone 기준이어서 비KST 기기에서
    // 연도 경계 attendance가 잘못 포함/제외되는 P2를 유발했음.
    final yearStart = _kstBoundary(year, 1, 1);
    final yearEnd = _kstBoundary(year + 1, 1, 1);
    final prevYearStart = _kstBoundary(year - 1, 1, 1);
    final prevYearEnd = _kstBoundary(year, 1, 1);

    // [PERF] 출근 통계 — 병렬 조회 (리뷰 통계와 독립)
    // [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
    // _fetchAttendanceSafe: 기간 단위 독립 실패 포착 — thisYear 실패 ≠ prevYear 실패
    final attResults = await Future.wait([
      _fetchAttendanceSafe(ids, yearStart, yearEnd),
      _fetchAttendanceSafe(ids, prevYearStart, prevYearEnd),
    ]);

    final thisResult = attResults[0];
    final prevResult = attResults[1];
    final thisYearAtt = thisResult.rows;
    final prevYearAtt = prevResult.rows;
    final attendanceStatsState = thisResult.state;
    final prevAttendanceStatsState = prevResult.state;

    // 월별 집계
    final trendMap = <int, List<AttendanceModel>>{};
    for (int m = 1; m <= 12; m++) { trendMap[m] = []; }
    // [TZ-FIX] device-local workDate.month 대신 KST canonical month 사용.
    // yearMonth("YYYY-MM") 우선, null이면 workDate UTC+9 명시 변환 fallback.
    for (final a in thisYearAtt) {
      final m = _kstMonthOf(a);
      if (m >= 1 && m <= 12) trendMap[m]?.add(a);
    }

    final monthlyTrends = List.generate(12, (i) {
      final m = i + 1; // 1~12, 위 trendMap 키 범위와 일치 — !안전
      final records = trendMap[m]!;
      // [B7 · LABOR1] 확정 급여 세전·실수령 — 공용 합(SettledPaySum: isWageSettled · settledGross · settledNet).
      final pay = SettledPaySum.of(records);
      final workerIds = records.map((r) => r.userId).toSet().length;
      return MonthlyTrend(
        year: year,
        month: m,
        workCount: records.length,
        totalWage: pay.netKnown,
        workerCount: workerIds,
        paySum: pay,
      );
    });

    // 연간 KPI — [B7 · LABOR1] 확정 급여 세전·실수령 합(confirmed+transferred · '지급 완료액' 아님).
    //   전년 대비는 실수령 기준 그대로(LABOR1 Q3).
    bool isPaid(AttendanceModel r) => r.isWageSettled;
    final yearPay = SettledPaySum.of(thisYearAtt);
    final totalWage = yearPay.netKnown;
    final prevYearWage = SettledPaySum.of(prevYearAtt).netKnown;
    final workerIds = thisYearAtt.map((r) => r.userId).toSet().length;

    // 출근율
    final attRate = _calcAttendanceRate(thisYearAtt);
    final prevAttRate = _calcAttendanceRate(prevYearAtt);

    // 재고용률 + 평점 — 독립 에러 경계 (FAIL-A: 어느 사업장 실패 시 unavailable)
    // 출근/급여 통계는 review 실패에 무관하게 유지됨.
    ReviewStatsState reviewStatsState = ReviewStatsState.noData;
    double rehireRate = 0.0;
    double avgRating = 0.0;
    try {
      final dto = await _queryReviewStatsMerged(ids, year);
      if (dto.suppressed) {
        reviewStatsState = ReviewStatsState.suppressed;
      } else if (dto.reviewCount == 0) {
        reviewStatsState = ReviewStatsState.noData;
      } else {
        reviewStatsState = ReviewStatsState.available;
        avgRating = dto.ratingSum! / dto.reviewCount;
        final denominator = dto.rehireYesCount! + dto.rehireNoCount!;
        rehireRate = denominator == 0
            ? 0.0
            : dto.rehireYesCount! / denominator * 100;
      }
    } catch (e) {
      debugPrint('⚠️ 연간 리뷰 통계 조회 실패: $e');
      reviewStatsState = ReviewStatsState.unavailable;
    }

    // 노쇼율
    final noShowCount = thisYearAtt.where((r) =>
        r.status == AttendanceModel.statusNoShow).length;
    final noShowRate = thisYearAtt.isEmpty ? 0.0 : noShowCount / thisYearAtt.length * 100;
    final prevNoShowCount = prevYearAtt.where((r) =>
        r.status == AttendanceModel.statusNoShow).length;
    final prevNoShowRate = prevYearAtt.isEmpty ? 0.0 : prevNoShowCount / prevYearAtt.length * 100;

    // 업무별 확정 급여(실수령) (workType별 합산, 상위 5개)
    // 확정(confirmed + transferred)만 집계 — totalWage와 동일 기준 적용
    final wageTypeMap = <String, int>{};
    for (final r in thisYearAtt) {
      if (r.workType.isNotEmpty && r.isWageSettled) {
        wageTypeMap[r.workType] = (wageTypeMap[r.workType] ?? 0) + (r.settledNet ?? 0);
      }
    }
    final sortedEntries = wageTypeMap.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
    final wageByWorkType = Map.fromEntries(sortedEntries.take(5));

    // 예외 알림 — 가장 최근 데이터 있는 달 기준
    final exceptionMonth = _latestActiveMonth(monthlyTrends);
    final exceptionRecords = exceptionMonth > 0 ? trendMap[exceptionMonth]! : <AttendanceModel>[];

    // 예외 이름 — getUsersBatch를 공유하여 중복 CF 호출 방지 ([BADGE1] 언제나 비던 점수 분포 맵 제거)
    final workerGrouped = <String, Set<String>>{};
    for (final r in thisYearAtt) {
      if (r.businessId.isNotEmpty) {
        workerGrouped.putIfAbsent(r.businessId, () => {}).add(r.userId);
      }
    }
    final fsService = FirestoreService();
    final nameMap = <String, String>{};
    await Future.wait(workerGrouped.entries.map((entry) async {
      try {
        // [PII-DOC-R0.1 / INV-1] 통계 — 이름 표시만 필요하다.
        final userMap = await fsService.getUsersBatch(
          entry.value.toList(), businessId: entry.key,
          purpose: FirestoreService.purposeWorkerDirectory);
        for (final e in userMap.entries) {
          nameMap[e.key] = PersonName.worker(e.value.name);
        }
      } catch (e) {
        debugPrint('⚠️ 사용자 조회 실패 (${entry.key}): $e');
      }
    }));

    final exceptions =
        _buildExceptions(exceptionRecords, nameMap, exceptionMonth);

    return AnnualStatsData(
      year: year,
      filterBusinessId: filterBusinessId,
      totalWage: totalWage,
      // [MED-STAT] totalWorkCount: confirmed+transferred만 집계 — totalWage와 동일 기준
      // 이전: thisYearAtt.length (노쇼·pending 포함 → 과대 계상)
      totalWorkCount: thisYearAtt.where(isPaid).length,
      totalWorkerCount: workerIds,
      prevYearTotalWage: prevYearWage,
      prevYearTotalWorkCount: prevYearAtt.where(isPaid).length,
      attendanceRecordCount: thisYearAtt.length,
      unconfirmedAttendanceCount: thisYearAtt.where(_isUnconfirmed).length,
      prevUnconfirmedAttendanceCount: prevYearAtt.where(_isUnconfirmed).length,
      attendanceRate: attRate,
      prevYearAttendanceRate: prevAttRate,
      rehireRate: rehireRate,
      avgRating: avgRating,
      noShowCount: noShowCount,
      noShowRate: noShowRate,
      prevYearNoShowRate: prevNoShowRate,
      wageByWorkType: wageByWorkType,
      monthlyTrends: monthlyTrends,
      exceptions: exceptions,
      exceptionMonth: exceptionMonth,
      reviewStatsState: reviewStatsState,
      attendanceStatsState: attendanceStatsState,
      prevAttendanceStatsState: prevAttendanceStatsState,
      paySum: yearPay,
    );
  }

  // ── Level 2: 월 상세 ─────────────────────────────────────────

  Future<MonthDetailData> getMonthDetail({
    required List<String> businessIds,
    String? filterBusinessId,
    required int year,
    required int month,
  }) async {
    final ids = filterBusinessId != null ? [filterBusinessId] : businessIds;
    if (ids.isEmpty) return _emptyDetail(year, month);

    // [TZ-FIX] device timezone 독립 — KST canonical boundary 사용.
    final start = _kstBoundary(year, month, 1);
    final end = _kstBoundary(year, month + 1, 1);

    // 출근 통계 (독립 경로 — review 실패 시에도 유지)
    // [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
    final attResult = await _fetchAttendanceSafe(ids, start, end);
    final attendance = attResult.rows;
    final attendanceStatsState = attResult.state;

    // 리뷰 통계 독립 에러 경계 (FAIL-A: 어느 사업장 실패 시 unavailable)
    ReviewStatsState reviewStatsState = ReviewStatsState.noData;
    double avgRating = 0.0;
    int rehireCount = 0;
    int noRehireCount = 0;
    Map<String, int> posTagFreq = {};
    try {
      final dto = await _queryMonthReviewStatsMerged(ids, year, month);
      if (dto.suppressed) {
        reviewStatsState = ReviewStatsState.suppressed;
      } else if (dto.reviewCount == 0) {
        reviewStatsState = ReviewStatsState.noData;
      } else {
        reviewStatsState = ReviewStatsState.available;
        avgRating = dto.ratingSum! / dto.reviewCount;
        rehireCount = dto.rehireYesCount ?? 0;
        noRehireCount = dto.rehireNoCount ?? 0;
        posTagFreq = dto.positiveTagCounts ?? {};
      }
    } catch (e) {
      debugPrint('⚠️ 월 리뷰 통계 조회 실패: $e');
      reviewStatsState = ReviewStatsState.unavailable;
    }

    final infoMap = await _fetchUserInfoByRecords(attendance);

    return buildMonthDetail(
      year: year,
      month: month,
      attendance: attendance,
      infoMap: infoMap,
      avgRating: avgRating,
      rehireCount: rehireCount,
      noRehireCount: noRehireCount,
      posTagFreq: posTagFreq,
      reviewStatsState: reviewStatsState,
      attendanceStatsState: attendanceStatsState,
    );
  }

  /// [STATS-TO-ATTENDANCE.27] 월 상세 집계 — 조회와 분리해 시험이 같은 코드를 지나게 한다.
  @visibleForTesting
  static MonthDetailData buildMonthDetail({
    required int year,
    required int month,
    required List<AttendanceModel> attendance,
    required Map<String, UserInfo> infoMap,
    double avgRating = 0.0,
    int rehireCount = 0,
    int noRehireCount = 0,
    Map<String, int> posTagFreq = const {},
    ReviewStatsState reviewStatsState = ReviewStatsState.noData,
    AttendanceStatsState attendanceStatsState = AttendanceStatsState.available,
  }) {
    // 중복 제거 — **같은 문서**가 두 번 들어온 경우만 거른다.
    //
    // 예전 키는 (userId, workDate)였다. 그런데 같은 날 같은 사업장에서 두 건을
    // 근무하는 것은 정상이다(오전 사무, 오후 행사 — 각각 다른 지원서라 근태
    // 문서도 별개다). 그 키로 거르면 두 번째 근무가 통째로 사라진다 —
    // 정상/지각/결근 건수에서도, **급여 합계에서도**.
    //
    // DEV 실측(2026-09): 확정·이체 288,000원 중 120,000원이 이렇게 빠졌다.
    // 같은 달 근태 Excel 은 rawAttendance 를 그대로 써서 12행을 냈고, 화면은
    // 9건만 셌다. 한 사업장의 한 달을 두 자리가 다르게 말했다.
    //
    // 진짜 막아야 할 것은 사업장 병렬 조회가 같은 문서를 두 번 담는 경우이고,
    // 그건 문서 id 로 거르면 된다.
    final seen = <String>{};
    final dedupedAttendance =
        attendance.where((a) => seen.add(a.id)).toList();

    // 직원별 집계
    final workerMap = <String, List<AttendanceModel>>{};
    for (final a in dedupedAttendance) {
      workerMap.putIfAbsent(a.userId, () => []).add(a);
    }

    final workers = workerMap.entries.map((e) {
      final records = e.value;
      int present = 0, late = 0, absent = 0, missed = 0, unconfirmed = 0, wage = 0;
      var settled = false;
      for (final r in records) {
        switch (bucketOf(r)) {
          case StatsAttendanceBucket.present:
            present++;
          case StatsAttendanceBucket.late:
            late++;
          case StatsAttendanceBucket.missedCheckout:
            missed++;
          case StatsAttendanceBucket.absent:
            absent++;
          case StatsAttendanceBucket.unconfirmed:
            unconfirmed++;
        }
        if (r.isWageSettled) { // [B7]
          wage += r.settledNet ?? 0;
          settled = true;
        }
      }
      return WorkerMonthSummary(
        userId: e.key,
        userName: PersonName.worker(infoMap[e.key]?.name),
        // 화면이 '${totalDays}일' 로 찍는다 — 건수가 아니라 **날짜 수**여야 한다.
        //   같은 날 두 건을 근무해도 그 사람이 나온 날은 하루다.
        //   (금액·정상/지각/결근은 건 단위로 센다 — 위 dedup 참조.)
        totalDays: records
            .map((r) => r.workDate.millisecondsSinceEpoch)
            .toSet()
            .length,
        presentDays: present,
        lateDays: late,
        absentDays: absent,
        missedCheckoutDays: missed,
        unconfirmedDays: unconfirmed,
        totalWage: wage,
        records: records..sort((a, b) => a.workDate.compareTo(b.workDate)),
        personNo: infoMap[e.key]?.personNo,
        hasSettledWage: settled,
      );
    }).toList()
      ..sort((a, b) => b.totalDays.compareTo(a.totalDays));

    // 근태 합계 (직원별 집계와 동일 기준: dedupedAttendance + earlyLeave = present)
    int tp = 0, tl = 0, ta = 0, tm = 0, tu = 0;
    // [B7 · LABOR1] 확정 급여 세전·실수령 합 — 공용 합(SettledPaySum). 확정 건수 = pay.count.
    final monthPay = SettledPaySum.of(dedupedAttendance);
    for (final a in dedupedAttendance) {
      switch (bucketOf(a)) {
        case StatsAttendanceBucket.present:
          tp++;
        case StatsAttendanceBucket.late:
          tl++;
        case StatsAttendanceBucket.missedCheckout:
          tm++;
        case StatsAttendanceBucket.absent:
          ta++;
        case StatsAttendanceBucket.unconfirmed:
          tu++;
      }
    }

    return MonthDetailData(
      year: year,
      month: month,
      presentCount: tp,
      lateCount: tl,
      absentCount: ta,
      missedCheckoutCount: tm,
      unconfirmedCount: tu,
      totalWage: monthPay.netKnown,
      settledCount: monthPay.count,
      paySum: monthPay,
      workers: workers,
      avgRating: avgRating,
      rehireCount: rehireCount,
      noRehireCount: noRehireCount,
      posTagFreq: posTagFreq,
      // [SECURITY-ADMIN-REVIEW-STATS-AGGREGATE] impTagFreq: active consumer 없음
      // 신규 aggregate 엔드포인트에서 미반환. 기존 모델 필드는 유지 (구조 변경 최소화).
      impTagFreq: const {},
      // Excel 이 이것을 그대로 쓴다. 화면 집계와 **같은 목록**이어야 한다 —
      //   예전에는 비중복제거 원본이 들어가서 파일 행 수와 화면 건수가 달랐다.
      rawAttendance: dedupedAttendance,
      userInfoMap: infoMap,
      reviewStatsState: reviewStatsState,
      attendanceStatsState: attendanceStatsState,
    );
  }

  // ── 내부 쿼리 ────────────────────────────────────────────────

  // [D01 → CF 이전] 관리자 통계용 출근 기록 조회 — callableGetAdminAttendances CF 경유.
  // attendance allow list: if false 이후 Admin SDK 서버사이드 처리로 전환.
  // 사업장별 병렬 CF 호출 (기존 병렬 Firestore 쿼리 패턴 유지).
  // [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
  // fail-closed: per-business catch 제거 — 어느 사업장이라도 실패하면 throw 전파.
  // 엄격한 envelope 검증 + limitReached fail-closed + 행 파싱 fail-closed.
  Future<List<AttendanceModel>> _queryAttendance(
      List<String> ids, DateTime start, DateTime end) async {
    final results = await Future.wait(ids.map((id) async {
      // per-business catch 없음 — 실패 시 Future.wait가 throw, 기간 전체 UNAVAILABLE
      final data = await AlfitApi.instance.attendance.getAdminAttendances({
        'businessId': id,
        'startMs': start.millisecondsSinceEpoch,
        'endMs': end.millisecondsSinceEpoch,
      }, const ApiCallOptions(timeout: Duration(seconds: 30)));

      // ── 엄격한 응답 envelope 검증 (기본값 ?? [] / ?? false 금지) ──────
      if (!data.containsKey('items')) {
        throw StateError(
            'callableGetAdminAttendances: items 키 누락 (bizId=$id)');
      }
      final rawItems = data['items'];
      if (rawItems is! List) {
        throw StateError(
            'callableGetAdminAttendances: items가 List가 아님 (bizId=$id)');
      }
      if (!data.containsKey('limitReached')) {
        throw StateError(
            'callableGetAdminAttendances: limitReached 키 누락 (bizId=$id)');
      }
      final rawLimitReached = data['limitReached'];
      if (rawLimitReached is! bool) {
        throw StateError(
            'callableGetAdminAttendances: limitReached가 bool이 아님 (bizId=$id)');
      }

      // ── limitReached fail-closed (LIMIT-A) ────────────────────────
      if (rawLimitReached) {
        throw StateError(
            '출근 기록 한계(10,000건) 초과 — 완전한 집계 불가 (bizId=$id)');
      }

      // ── 행 파싱 fail-closed (ROW-A) ──────────────────────────────
      final parsed = <AttendanceModel>[];
      for (final e in rawItems) {
        final m = Map<String, dynamic>.from(e as Map);
        final docId = m.remove('id') as String? ?? '';
        // [UNKNOWN-ATTENDANCE] fromMap 은 status 가 없으면 'absent' 로 채운다 — 통계에서는 그 기본값이
        //   '결근'으로 세졌다(근태 초기화가 status 를 지운 문서). 파싱 전에 원본으로 판정해 따로 둔다.
        if (!isKnownAttendanceStatus(m['status'])) {
          m['status'] = AttendanceModel.statusUnconfirmed;
        }
        final model = AttendanceModel.tryFromMap(m, docId);
        if (model == null) {
          throw StateError(
              '출근 기록 파싱 실패 (bizId=$id, docId=$docId)');
        }
        parsed.add(model);
      }
      return parsed;
    }));
    return results.expand((list) => list).toList();
  }

  /// 기간 단위 출근 조회 — throw를 AttendanceStatsState.unavailable 로 변환.
  /// annual: Future.wait([_fetchAttendanceSafe, _fetchAttendanceSafe])로 양 기간 독립 실패 지원.
  /// [SECURITY-ADMIN-STATS-ATTENDANCE-COMPLETENESS 2026-09-05]
  Future<_AttFetchResult> _fetchAttendanceSafe(
      List<String> ids, DateTime start, DateTime end) async {
    try {
      final rows = await _queryAttendance(ids, start, end);
      return _AttFetchResult(
          rows: rows, state: AttendanceStatsState.available);
    } catch (e) {
      debugPrint('⚠️ 출근 조회 실패 ($start~$end): $e');
      return const _AttFetchResult(
          rows: [], state: AttendanceStatsState.unavailable);
    }
  }

  // [SECURITY-ADMIN-REVIEW-STATS-AGGREGATE 2026-09-05]
  // aggregate 전용 — 개별 리뷰 행 미반환.
  // FAIL-A: per-business catch 없음 — 어느 사업장이라도 실패하면 전파.
  // 호출부는 독립 try/catch로 감싸 출근 통계를 보존함.
  Future<ReviewStatsDto> _queryReviewStatsMerged(
      List<String> ids, int year) async {
    final dtos = await Future.wait(ids.map((id) async {
      // per-business catch 없음 (FAIL-A)
      final raw = await ApiTransport.instance.callRaw(ApiFns.callableGetMonthlyReviewStatsByBiz, {
        'businessId': id,
        'reviewYear': year,
      });
      return ReviewStatsDto.fromMap(Map<String, dynamic>.from(raw as Map));
    }));
    return _mergeReviewStats(dtos);
  }

  Future<ReviewStatsDto> _queryMonthReviewStatsMerged(
      List<String> ids, int year, int month) async {
    final dtos = await Future.wait(ids.map((id) async {
      // per-business catch 없음 (FAIL-A)
      final raw = await ApiTransport.instance.callRaw(ApiFns.callableGetMonthlyReviewStatsByBiz, {
        'businessId': id,
        'reviewYear': year,
        'reviewMonth': month,
      });
      return ReviewStatsDto.fromMap(Map<String, dynamic>.from(raw as Map));
    }));
    return _mergeReviewStats(dtos);
  }

  /// 다중 사업장 집계 merge.
  /// suppression-aware: 어느 하나라도 suppressed → 전체 suppressed.
  /// 빈 list → ReviewStatsDto.empty() (idempotent).
  ReviewStatsDto _mergeReviewStats(List<ReviewStatsDto> dtos) {
    if (dtos.isEmpty) return const ReviewStatsDto.empty();
    // suppression-aware: any suppressed → merged suppressed
    // (현재 SUB_ADMIN=단일 사업장이므로 list는 항상 1개.
    //  [FUTURE-PRIV-NOTE] 다중 SUB_ADMIN 도입 시 suppression 재검토 필요)
    if (dtos.any((d) => d.suppressed)) {
      return ReviewStatsDto(
        reviewCount: dtos.fold(0, (s, d) => s + d.reviewCount),
        suppressed: true,
      );
    }
    final totalCount = dtos.fold(0, (s, d) => s + d.reviewCount);
    final totalRatingSum = dtos.fold(0, (s, d) => s + (d.ratingSum ?? 0));
    final totalYes = dtos.fold(0, (s, d) => s + (d.rehireYesCount ?? 0));
    final totalNo = dtos.fold(0, (s, d) => s + (d.rehireNoCount ?? 0));
    final mergedTags = <String, int>{};
    for (final d in dtos) {
      for (final e in (d.positiveTagCounts ?? {}).entries) {
        mergedTags[e.key] = (mergedTags[e.key] ?? 0) + e.value;
      }
    }
    return ReviewStatsDto(
      reviewCount: totalCount,
      suppressed: false,
      ratingSum: totalRatingSum,
      rehireYesCount: totalYes,
      rehireNoCount: totalNo,
      positiveTagCounts: mergedTags,
    );
  }

  /// FirestoreService.getUsersBatch를 통해 이름·성별·전화번호 조회 (캐시 공유)
  /// attendance 레코드로부터 (businessId → userIds) 그룹핑 후 각 사업장별 조회
  Future<Map<String, UserInfo>> _fetchUserInfoByRecords(
      List<AttendanceModel> records) async {
    if (records.isEmpty) return {};
    final map = <String, UserInfo>{};

    final grouped = <String, Set<String>>{};
    for (final r in records) {
      if (r.businessId.isNotEmpty) {
        grouped.putIfAbsent(r.businessId, () => {}).add(r.userId);
      }
    }

    final fsService = FirestoreService();
    await Future.wait(grouped.entries.map((entry) async {
      try {
        // [PII-DOC-R0.1 / INV-1] 통계 — 이름·성별·연락처만 쓴다.
        final userMap = await fsService.getUsersBatch(
          entry.value.toList(),
          businessId: entry.key,
          purpose: FirestoreService.purposeWorkerDirectory,
        );
        for (final e in userMap.entries) {
          map[e.key] = UserInfo(
            name: PersonName.worker(e.value.name),
            gender: e.value.gender,
            phone: e.value.effectivePhone,
            // 사업장별 조회라 번호가 그 사업장 기준으로 온다.
            personNo: e.value.personLabel,
          );
        }
      } catch (e) {
        debugPrint('⚠️ 사용자 정보 조회 실패 (${entry.key}): $e');
      }
    }));
    return map;
  }

  // ── 헬퍼 ─────────────────────────────────────────────────────

  @visibleForTesting
  static bool isKnownAttendanceStatus(Object? raw) =>
      AttendanceModel.displayStatusOfRaw(raw) != AttendanceModel.statusUnconfirmed;

  static bool _isUnconfirmed(AttendanceModel r) =>
      bucketOf(r) == StatsAttendanceBucket.unconfirmed;

  /// [STATS-TO-ATTENDANCE.27] 월 상세의 칸 판정 — 집계·직원별 배지·내역 목록이 모두 이것 하나를 쓴다.
  ///   조퇴는 정상(출근) 칸, 노쇼는 결근 칸. [ADMIN-MONTHLY-1] 미퇴근은 결근이 아니다.
  ///   [UNKNOWN-ATTENDANCE] 결근은 명시된 status 만 — 확인할 수 없는 건은 따로 센다.
  static StatsAttendanceBucket bucketOf(AttendanceModel r) {
    switch (r.status) {
      case AttendanceModel.statusPresent:
      case AttendanceModel.statusEarlyLeave:
        return StatsAttendanceBucket.present;
      case AttendanceModel.statusLate:
        return StatsAttendanceBucket.late;
      case AttendanceModel.statusMissedCheckout:
        return StatsAttendanceBucket.missedCheckout;
      case AttendanceModel.statusAbsent:
      case AttendanceModel.statusNoShow:
        return StatsAttendanceBucket.absent;
      default:
        return StatsAttendanceBucket.unconfirmed;
    }
  }

  /// [STATS-TO-ATTENDANCE.27] 통계와 **같은 조회**(같은 범위·같은 status 정규화·문서 id 중복 제거)로
  ///   원본 근태와 사람 표시 정보를 읽는다. 내역 목록이 정정 뒤 다시 읽을 때 쓴다.
  ///   [month] 가 null 이면 그해 전체. 읽지 못하면(부분 실패 포함) null — 0건으로 말하지 않는다.
  Future<StatsAttendanceSnapshot?> getAttendanceSnapshot({
    required List<String> businessIds,
    String? filterBusinessId,
    required int year,
    int? month,
  }) async {
    final ids = filterBusinessId != null ? [filterBusinessId] : businessIds;
    if (ids.isEmpty) return null;
    final start = _kstBoundary(year, month ?? 1, 1);
    final end = month == null
        ? _kstBoundary(year + 1, 1, 1)
        : _kstBoundary(year, month + 1, 1);
    final res = await _fetchAttendanceSafe(ids, start, end);
    if (res.state != AttendanceStatsState.available) return null;
    final seen = <String>{};
    final rows = res.rows.where((a) => seen.add(a.id)).toList();
    final info = await _fetchUserInfoByRecords(rows);
    return StatsAttendanceSnapshot(records: rows, userInfo: info);
  }

  double _calcAttendanceRate(List<AttendanceModel> list) {
    if (list.isEmpty) return 0;
    // [MED-STAT] 출근율 = (정시출근 + 지각 + 조퇴) / 전체 — 지각·조퇴도 "출근"으로 집계
    // 이전: statusPresent만 분자 → 지각이 많은 사업장에서 출근율 과소 집계
    // [STAT-FIX] earlyLeave도 출근 인정 — badge_service/work_applicants_dialog와 동일 기준
    final attended = list.where((r) =>
        r.status == AttendanceModel.statusPresent ||
        r.status == AttendanceModel.statusLate ||
        r.status == AttendanceModel.statusEarlyLeave ||
        // [ADMIN-MONTHLY-1] 퇴근 미확인도 출근은 했다 — 근태 현황 다이얼로그와 같은 기준
        r.status == AttendanceModel.statusMissedCheckout).length;
    return attended / list.length * 100;
  }

  int _latestActiveMonth(List<MonthlyTrend> trends) {
    for (int m = trends.length; m >= 1; m--) {
      if (trends[m - 1].workCount > 0) return m;
    }
    return 0;
  }

  List<WorkerException> _buildExceptions(List<AttendanceModel> records,
      Map<String, String> nameMap, int month) {
    if (records.isEmpty) return [];
    final lateMap = <String, int>{};
    final absentMap = <String, int>{};
    final bizMap = <String, String>{};
    for (final r in records) {
      bizMap[r.userId] = r.businessName;
      if (r.status == AttendanceModel.statusLate) {
        lateMap[r.userId] = (lateMap[r.userId] ?? 0) + 1;
      } else if (r.status == AttendanceModel.statusAbsent ||
          r.status == AttendanceModel.statusNoShow) {
        // [STAT-FIX] earlyLeave 제거 — 조퇴는 출근으로 인정, absent/noShow만 결근 집계
        absentMap[r.userId] = (absentMap[r.userId] ?? 0) + 1;
      }
    }
    final allIds = {...lateMap.keys, ...absentMap.keys};
    return allIds
        .where((id) => (lateMap[id] ?? 0) >= 2 || (absentMap[id] ?? 0) >= 1)
        .map((id) => WorkerException(
              userId: id,
              userName: PersonName.worker(nameMap[id]),
              businessName: bizMap[id] ?? '',
              lateCount: lateMap[id] ?? 0,
              absentCount: absentMap[id] ?? 0,
            ))
        .toList()
      ..sort((a, b) =>
          (b.lateCount + b.absentCount * 2)
              .compareTo(a.lateCount + a.absentCount * 2));
  }

  AnnualStatsData _emptyAnnual(int year, String? bizId) => AnnualStatsData(
        year: year,
        filterBusinessId: bizId,
        totalWage: 0,
        totalWorkCount: 0,
        totalWorkerCount: 0,
        prevYearTotalWage: 0,
        prevYearTotalWorkCount: 0,
        attendanceRate: 0,
        prevYearAttendanceRate: 0,
        rehireRate: 0,
        avgRating: 0,
        noShowCount: 0,
        noShowRate: 0,
        prevYearNoShowRate: 0,
        wageByWorkType: {},
        monthlyTrends: List.generate(
            12,
            (i) => MonthlyTrend(
                year: year,
                month: i + 1,
                workCount: 0,
                totalWage: 0,
                workerCount: 0)),
        exceptions: [],
        exceptionMonth: 0,
        attendanceStatsState: AttendanceStatsState.unavailable,
        prevAttendanceStatsState: AttendanceStatsState.unavailable,
      );

  MonthDetailData _emptyDetail(int year, int month) => MonthDetailData(
        year: year,
        month: month,
        presentCount: 0,
        lateCount: 0,
        absentCount: 0,
        totalWage: 0,
        workers: [],
        avgRating: 0,
        rehireCount: 0,
        noRehireCount: 0,
        posTagFreq: {},
        impTagFreq: {},
        rawAttendance: [],
        userInfoMap: {},
      );

  // ── KST Timezone 헬퍼 ───────────────────────────────────────────
  // [TZ-FIX] attendance.workDate는 "KST 자정을 UTC Timestamp으로 저장".
  // 클라이언트 DateTime(year,month,1)은 device local timezone 기준이어서
  // 비KST 기기에서 월 경계 attendance가 잘못 포함/제외되는 P2가 발생함.
  // 아래 두 헬퍼로 device timezone 의존성을 제거.

  /// KST(UTC+9) 기준 [year-month-day] 자정을 UTC DateTime으로 반환.
  /// device timezone 독립적.
  /// 예: _kstBoundary(2026, 9, 1) → 2026-08-31T15:00:00.000Z
  ///   월 넘침은 정규화된다(month=13 → 이듬해 1월).
  static DateTime _kstBoundary(int year, int month, int day) => Kst.midnightOf(year, month, day);

  /// attendance의 KST 월(1~12)을 반환.
  /// yearMonth("YYYY-MM") 우선 — KST canonical이므로 timezone 무관.
  /// null이면 workDate.toUtc() + 9h 명시 변환 fallback.
  /// device-local DateTime.month 미사용.
  static int _kstMonthOf(AttendanceModel a) {
    final ym = a.yearMonth; // "2026-09"
    if (ym != null && ym.length >= 7) {
      return int.tryParse(ym.substring(5, 7)) ?? 0;
    }
    return Kst.wall(a.workDate).month;
  }
}
