import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/core/wage_detail_model.dart';
import 'format_helper.dart';
import '../time/time.dart';
import '../presentation/money_format.dart';

/// 급여 계산 유틸리티 클래스
/// 
/// 최저시급 적용:
/// - 근무일 기준 연도의 최저시급 적용
/// - Firestore settings/wage_config에서 연도별 최저시급 관리
/// - 로컬 백업으로 네트워크 오류 대비
class WageCalculator {
  // ============================================================
  // 최저시급 관리
  // ============================================================
  
  /// 로컬 백업 - 연도별 최저시급 (고용노동부 고시 기준)
  /// 2020: 8,590원 / 2021: 8,720원 / 2022: 9,160원 / 2023: 9,620원
  /// 2024: 9,860원 / 2025: 10,030원 / 2026: 10,320원 / 2027: 10,700원
  /// 2027: 고용노동부 고시 제2026-60호(2026-08-05, 시행 2027-01-01) — 서버 SETMW·가드 표와 같은 값(.73)
  /// Firestore settings/wage_config.minimumWages 우선, 이 값은 네트워크 오류 시 폴백
  static const Map<int, int> _minimumWageByYear = {
    2027: 10700,
    2026: 10320,
    2025: 10030,
    2024: 9860,
    2023: 9620,
    2022: 9160,
    2021: 8720,
    2020: 8590,
  };
  
  /// Firestore에서 로드된 최저시급 캐시
  static Map<int, int>? _cachedMinimumWages;

  /// [MW-52] 문서에 있으나 값이 손상된 연도(문자열·소수·0 이하).
  static Set<int> _corruptMinimumWageYears = const {};

  /// [MW-52] 새 약속 판정용 — 그 연도의 기준만 쓴다(서버 후보 srvMinWageFromCfg52 와 같은 규칙).
  ///   문서 값이 그 연도 내장 고시값보다 낮으면 내장값(법정 하한은 설정으로 내려가지 않는다) · 문서 값이 손상이면 null ·
  ///   문서에 없으면 그 연도 내장값 · 그것도 없으면 null(확인 불가). 다른 연도 값으로 대신하지 않는다.
  ///   기존 [getMinimumWage](급여 표시 등)는 바꾸지 않는다.
  static int? minimumWageForYear(int year) {
    if (_corruptMinimumWageYears.contains(year)) return null;
    final builtin = _minimumWageByYear[year];
    final doc = _cachedMinimumWages?[year];
    if (doc != null) return (builtin != null && doc < builtin) ? builtin : doc;
    return builtin;
  }

  /// [12-06 같은 유형 점검] 근무 연도들 중 **최저시급 판정 기준이 가장 엄한 연도** — 서버 srvMinWageSlotViolations52 는
  ///   근무일마다 그 해 기준으로 본다. 앱 사전검사(업무 편집)는 날짜별로 나누지 않으므로 가장 높은 기준 하나로 보면
  ///   서버가 통과시킬 때만 통과한다. 기준을 확인할 수 없는 연도가 있으면 그 연도를 돌려준다(호출부가 저장을 막는다).
  ///   [years] 가 비면 오늘(KST) 연도.
  static int strictestMinimumWageYear(Iterable<int> years) {
    final ys = years.toSet();
    if (ys.isEmpty) return currentKstYear;
    for (final y in ys) {
      if (minimumWageForYear(y) == null) return y;
    }
    return ys.reduce((a, b) => (minimumWageForYear(a)! >= minimumWageForYear(b)!) ? a : b);
  }

  /// 시험 전용 — 캐시를 직접 채운다.
  @visibleForTesting
  static void debugSetMinimumWageCache(Map<int, int>? valid, {Set<int> corrupt = const {}}) {
    _cachedMinimumWages = valid;
    _corruptMinimumWageYears = corrupt;
  }
  
  /// Firestore에서 최저시급 로드 (앱 시작 시 1회 호출)
  static Future<void> loadMinimumWages() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('wage_config')
          .get();
      
      if (doc.exists && doc.data()?['minimumWages'] != null) {
        final data = doc.data()!['minimumWages'] as Map<String, dynamic>;
        // [MW-52] 양의 정수만 값으로 받는다. 문자열·소수·0 이하는 '손상'으로 따로 적어 그 연도를 확인 불가로 둔다
        //   (예전: 소수는 버림, 문자열은 로드 전체 실패 → 내장값으로 조용히 통과).
        final valid = <int, int>{};
        final corrupt = <int>{};
        for (final e in data.entries) {
          final y = int.tryParse(e.key);
          if (y == null) continue;
          final v = e.value;
          if (v is int && v > 0) {
            valid[y] = v;
          } else {
            corrupt.add(y);
          }
        }
        _cachedMinimumWages = valid;
        _corruptMinimumWageYears = corrupt;
        if (kDebugMode) debugPrint('✅ 최저시급 로드 완료: $_cachedMinimumWages');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('⚠️ 최저시급 로드 실패, 로컬 백업 사용: $e');
    }
  }
  
  /// 특정 연도의 최저시급 반환
  /// 
  /// [year]: 근무일 기준 연도
  static int getMinimumWage(int year) {
    // 1순위: Firestore 캐시
    if (_cachedMinimumWages != null && _cachedMinimumWages!.containsKey(year)) {
      return _cachedMinimumWages![year]!;
    }
    
    // 2순위: 로컬 백업
    if (_minimumWageByYear.containsKey(year)) {
      return _minimumWageByYear[year]!;
    }
    
    // 3순위: 가장 최근 연도 값
    final latestYear = _minimumWageByYear.keys.reduce((a, b) => a > b ? a : b);
    return _minimumWageByYear[latestYear]!;
  }
  
  /// 현재 연도 최저시급 — [SA-MINWAGE.51] 연도는 기기 시간대가 아니라 KST(서버와 같은 달력).
  static int get currentMinimumWage => getMinimumWage(currentKstYear);

  /// [SA-MINWAGE.51] 오늘의 KST 연도.
  static int get currentKstYear => FormatHelper.toKstDate(AppClock.now()).year;

  /// [SA-MINWAGE.51] 소정근로시간 기준 최저일급 — 서버 srvValidateMinimumWagePromise 와 같은 올림.
  static int minimumDailyWage(int minimumWage, int workMinutes) =>
      (minimumWage * workMinutes / 60).ceil();

  /// [SA-MINWAGE.51] 약속하려는 임금이 최저임금 미만이면 사유, 아니면 null.
  ///   서버(지원·초대 writer의 srvValidateMinimumWagePromise)와 같은 식이다 — 앱이 다르게 판정하면
  ///   앱은 통과시킨 공고를 서버가 모든 지원·초대에서 거절한다(c51 D450-1: 예전 반올림 식).
  ///   소정분 = 시작~종료(종료가 시작 이하면 +24h) − 휴게, 0 이하이면 일급은 판정하지 않는다(서버와 같음).
  static String? minimumWageViolation({
    required String wageType,
    required int wage,
    required int minimumWage,
    required String startTime,
    required String endTime,
    required int breakMinutes,
  }) {
    if (minimumWage <= 0) return null;
    if (wageType == 'hourly') {
      return wage < minimumWage
          ? '시급 ${Money.won(wage)}은 최저임금 ${Money.won(minimumWage)} 미만입니다.'
          : null;
    }
    if (wageType == 'daily') {
      final s = Kst.parseMinutesLoose(startTime), e0 = Kst.parseMinutesLoose(endTime);
      if (s == null || e0 == null) return null;
      final e = Kst.shiftEndMinutes(s, e0, overnightWhenEqual: false); // [B5] 같은 시각 = 0분(옛 규칙 그대로)
      final work = e - s - breakMinutes;
      // [MW-52] 소정근로시간을 못 구하면 판정 불가 — 통과가 아니다(서버 후보와 같음).
      if (work <= 0) return '일급 근무시간(시작·종료·휴게)으로 소정근로시간을 확인할 수 없어 최저임금을 판정할 수 없습니다.';
      final minDaily = minimumDailyWage(minimumWage, work);
      // 일급 ÷ 소정시간 ≥ 시간급 ⇔ 일급 × 60 ≥ 시간급 × 소정분 — 정수 비교(중간 반올림 없음).
      return wage * 60 < minimumWage * work
          ? '일급 ${Money.won(wage)}은 소정근로시간 ${(work / 60).toStringAsFixed(1)}시간 기준 '
              '최저일급 ${Money.won(minDaily)} 미만입니다.'
          : null;
    }
    return null;
  }

  /// 근로기준법 제54조 기준 최대 허용 휴게시간 (분)
  ///
  /// - 4시간 미만 : 0분 (휴게 의무 없음)
  /// - 4시간 ~ 8시간 미만 : 30분
  /// - 8시간 이상 : 60분
  static int legalMaxBreakMinutes(int elapsedMinutes) {
    if (elapsedMinutes < 240) return 0;
    if (elapsedMinutes < 480) return 30;
    return 60;
  }

  /// 실제 출퇴근 시간으로 체류 시간(분) 계산
  static int elapsedMinutes(String actualStart, String actualEnd) =>
      _calculateMinutesBetween(actualStart, actualEnd);

  // ============================================================
  // 상수
  // ============================================================
  
  /// 연장수당 배율 (1.5배)
  static const double overtimeRate = 1.5;
  
  /// 야간수당 배율 (0.5배 가산)
  static const double nightRate = 0.5;
  
  /// 기본 근무시간 (8시간 = 480분)
  static const int standardWorkMinutes = 480;

  // ============================================================
  // 메인 계산 메서드
  // ============================================================
  
  /// 급여 계산 (WageDetailModel 반환)
  ///
  /// [wageType]: 'hourly' | 'daily'
  /// [baseWage]: 시급 또는 일급
  /// [workDate]: 근무일 (최저시급 연도 기준)
  /// [scheduledStart]: 예정 시작 시간 (HH:mm)
  /// [scheduledEnd]: 예정 종료 시간 (HH:mm)
  /// [actualStart]: 실제 출근 시간 (HH:mm)
  /// [actualEnd]: 실제 퇴근 시간 (HH:mm)
  /// [breakMinutes]: 실제 적용 휴게시간 (기본 + 추가공제)
  /// [scheduledBreakMinutes]: 예정 휴게시간 (공고 기준, null이면 breakMinutes와 동일)
  ///   - 일급제 기준근무시간 계산에 사용. 추가공제가 있는 경우 기본값만 전달해야 함.
  /// [nightAllowanceApplied]: 야간수당 별도 적용 여부
  /// [nightIncluded]: 일급에 야간수당이 포함된 경우 true — 계약 구간 내 야간분 제외, 초과분만 적용
  /// [additionalAmount]: 추가수당
  /// [memo]: 메모
  static WageDetailModel calculate({
    required String wageType,
    required int baseWage,
    required DateTime workDate,
    required String scheduledStart,
    required String scheduledEnd,
    required String actualStart,
    required String actualEnd,
    int breakMinutes = 0,
    int? scheduledBreakMinutes,
    bool nightAllowanceApplied = true,
    bool nightIncluded = false,
    int additionalAmount = 0,
    String? memo,
    /// 일급제 수당 기초 시급 (연장·야간·휴일수당 기준). null이면 최저시급 적용
    int? baseHourlyWage,
  }) {
    // 근무일 기준 최저시급
    final minimumWage = getMinimumWage(workDate.year);

    // scheduledBreakMinutes: 공고 기준 예정 휴게 (null이면 breakMinutes와 동일)
    // 추가공제가 있으면 기본 휴게만 전달해야 기준근무시간이 변하지 않음
    final schedBreak = scheduledBreakMinutes ?? breakMinutes;

    // 연장·야간수당 기초 시급 — 사업주 설정값 우선, 없으면 통상임금 계산
    final int appliedSupplementWage;
    if (wageType == 'hourly') {
      appliedSupplementWage = baseWage;
    } else {
      final schedMins = _calculateMinutesBetween(scheduledStart, scheduledEnd);
      final schedWorkMins = (schedMins - schedBreak).clamp(0, 9999);
      final rawOrdinary = schedWorkMins > 0 ? (baseWage / schedWorkMins * 60).round() : 0;
      appliedSupplementWage = baseHourlyWage ?? max(rawOrdinary, minimumWage);
    }

    // 1. 시간 계산
    final scheduledMinutes = _calculateMinutesBetween(scheduledStart, scheduledEnd);
    final actualMinutes = _calculateMinutesBetween(actualStart, actualEnd);
    // breakMinutes > actualMinutes인 경우(입력 오류 등) clamp(0,…)로 workMinutes=0
    // 의도된 안전장치 — 급여 0으로 처리해 음수 임금 방지. 관리자가 실수 입력 시 확인 필요
    final workMinutes = (actualMinutes - breakMinutes).clamp(0, 9999);

    // Phase 6: canonical extra-work breakdown (wageType 무관, 동일 공식)
    final schedWorkMins = (scheduledMinutes - schedBreak).clamp(0, 9999);
    final srvContractExcessMins = (workMinutes - schedWorkMins).clamp(0, 9999);
    final srvPremiumOvertimeMins = (workMinutes - standardWorkMinutes).clamp(0, 9999);

    // 2. 연장근무 계산
    int overtimeMinutes = 0;
    if (wageType == 'hourly') {
      // 시급제: 8시간(480분) 초과분
      overtimeMinutes = (workMinutes - standardWorkMinutes).clamp(0, 9999);
    } else {
      // 일급제: 예정 시간 초과분 (예정 휴게 기준 — 추가공제 제외)
      final scheduledWorkMinutes = (scheduledMinutes - schedBreak).clamp(0, 9999);
      overtimeMinutes = (workMinutes - scheduledWorkMinutes).clamp(0, 9999);
    }

    // 조출 분 계산 (예정 시작보다 일찍 출근한 분)
    // earlyArrivalMinutes: 실제 조출 시간 (시간 표시용 — 수당 계산 시 내부에서 clamp)
    final schedStartMin = _parseTime(scheduledStart) ?? 0;
    // 자정 경계 보정 (CF 로직과 동일):
    //   예정 22~23시에 지각한 경우(예: 예정 22:00, 실제 22:30): rawDiff = -30 → 0 (지각) ✅
    //   야간 교대 조출(예: 예정 01:00, 실제 23:30): rawDiff = 60-1410 = -1350 < -720 → +1440 = 90분 ✅
    //   -720(12h) 기준: 그보다 크면 단순 지각, 그보다 작으면 자정을 넘긴 조출
    //   [PARITY1 G3-b · 12-07] 같은 규칙을 [_actualStartOffset] 한 곳으로 — 조출 쪽은 이전 식과 같은 값이고,
    //   반대쪽(예정 23:00 · 실제 01:00 = 2시간 지각)을 1320분 조출로 읽던 구멍만 지각으로 바로잡는다(서버 같은 식).
    final actualStartOffset = _actualStartOffset(scheduledStart, actualStart);
    final int earlyArrivalMinutes = max(0, -actualStartOffset);

    // 3. 야간근무 계산 (휴게는 주간 구간 먼저 소진 — 야간 시간대 공제 최소화)
    int nightMinutes = 0;
    if (nightAllowanceApplied) {
      if (wageType == 'daily' && nightIncluded) {
        // 일급에 야간수당 포함 → 계약 구간 내 야간분은 제외, 초과분만 적용
        // 초과분 = 연장(scheduledEnd~actualEnd) + 조출(actualStart~scheduledStart) 양쪽 포함
        if (overtimeMinutes > 0) {
          // [PARITY1 G3-b · 12-07] 예정·실제 구간을 같은 축(예정 시작 = 0분)에 놓는다 — 서버 srvWageCalculate 와 같은 식.
          //   조출 구간 = [실제 시작, min(0, 실제 끝)] · 연장 구간 = [예정 끝, 실제 끝] — 실제 끝이 예정 끝 뒤일 때만.
          //   이전: _calculateNightMinutes(scheduledEnd, actualEnd) 가 조퇴를 익일로 해석(09–18 예정 · 07–17:30 실제 → 450분 오답).
          final endOff = actualStartOffset + actualMinutes;
          final earlyNight = earlyArrivalMinutes > 0
              ? _nightMinutesInSpan(schedStartMin + actualStartOffset, schedStartMin + min(0, endOff))
              : 0;
          final lateFrom = max(scheduledMinutes, actualStartOffset);
          final int rawLateExtraMinutes = max(0, endOff - lateFrom);
          final lateNight = rawLateExtraMinutes > 0
              ? _nightMinutesInSpan(schedStartMin + lateFrom, schedStartMin + endOff)
              : 0;
          final rawExtraNightMinutes = earlyNight + lateNight;
          // ALfit 급여 정책: 무급휴게는 비야간 추가근무시간 우선 배정
          // break 발생 시간대 미저장으로 실제 야간 발생 여부 불명 — payroll convention
          // [PARITY1 G3-a · 12-07] 비야간 추가분 = max(0, 조출 + 양수 연장 − 추가 야간) — 서버와 같은 구간식.
          //   이전 앱 식(overtimeMinutes + 추가휴게 = 실제−예정 총길이)은 지각분을 빼 서버보다 야간을 적게 셌다.
          final additionalBreakMins = (breakMinutes - schedBreak).clamp(0, 9999);
          final rawExtraNonNightMinutes =
              (earlyArrivalMinutes + rawLateExtraMinutes - rawExtraNightMinutes)
                  .clamp(0, 9999);
          final nightAllocatedBreak =
              (additionalBreakMins - rawExtraNonNightMinutes).clamp(0, 9999);
          nightMinutes = (rawExtraNightMinutes - nightAllocatedBreak).clamp(0, 9999);
          if (kDebugMode) {
            debugPrint(
              '🌙 야간(nightIncluded OT): 연장야간=${lateNight}min, 조출야간=${earlyNight}min'
              ' → raw야간=${rawExtraNightMinutes}min, additionalBreak=${additionalBreakMins}min'
              ', nightAllocatedBreak=${nightAllocatedBreak}min → 최종=${nightMinutes}min',
            );
          }
        }
      } else {
        final rawNightMinutes = _calculateNightMinutes(actualStart, actualEnd);
        // 휴게를 주간 구간에서 먼저 차감, 남은 경우에만 야간에서 차감
        final dayPortion = actualMinutes - rawNightMinutes;
        final breakInNight = max(0, breakMinutes - dayPortion.clamp(0, actualMinutes));
        nightMinutes = max(0, rawNightMinutes - breakInNight);
        if (rawNightMinutes > 0 && kDebugMode) {
          debugPrint('🌙 야간: actualStart=$actualStart, actualEnd=$actualEnd → raw=${rawNightMinutes}min, final=${nightMinutes}min');
        }
      }
    }
    
    // 4. 금액 계산
    int baseAmount = 0;
    int overtimeAmount = 0;
    int earlyArrivalAmt = 0;
    int nightAmount = 0;
    
    if (wageType == 'hourly') {
      // 시급제 계산
      final result = _calculateHourlyWage(
        hourlyWage: baseWage,
        workMinutes: workMinutes,
        overtimeMinutes: overtimeMinutes,
        nightMinutes: nightMinutes,
        nightAllowanceApplied: nightAllowanceApplied,
        minimumWage: minimumWage,
      );
      baseAmount = result['baseAmount']!;
      overtimeAmount = result['overtimeAmount']!;
      nightAmount = result['nightAmount']!;
    } else {
      // 일급제 계산
      final result = _calculateDailyWage(
        dailyWage: baseWage,
        scheduledMinutes: scheduledMinutes,
        workMinutes: workMinutes,
        scheduledBreakMinutes: schedBreak,
        overtimeMinutes: overtimeMinutes,
        earlyArrivalMinutes: earlyArrivalMinutes,
        nightMinutes: nightMinutes,
        nightAllowanceApplied: nightAllowanceApplied,
        minimumWage: minimumWage,
        baseHourlyWage: baseHourlyWage,
      );
      baseAmount = result['baseAmount']!;
      overtimeAmount = result['overtimeAmount']!;
      nightAmount = result['nightAmount']!;
      earlyArrivalAmt = result['earlyArrivalAmount'] ?? 0;
    }
    
    // deductionAmount(수동 공제)와 weeklyHolidayAmount(주휴수당)는 여기서 계산하지 않음.
    // - deductionAmount: 관리자가 wage 수정 다이얼로그에서 양수 입력 → UI가 빼기 처리 후 copyWith(totalAmount)
    // - weeklyHolidayAmount: 주휴수당 자동계산 없음 정책(CLAUDE.md) — 관리자 수동 입력
    // additionalAmount는 추가수당(인센티브 등, 양수) 필드이며 공제 필드가 아님.
    // totalAmount는 UI에서 deductionAmount를 차감한 최종값으로 덮어쓰므로 여기서는 additionalAmount만 반영.
    final totalAmount = baseAmount + overtimeAmount + nightAmount + additionalAmount;
    
    return WageDetailModel(
      wageType: wageType,
      baseWage: baseWage,
      scheduledMinutes: scheduledMinutes,
      scheduledBreakMinutes: schedBreak,
      actualMinutes: actualMinutes,
      breakMinutes: breakMinutes,
      workMinutes: workMinutes,
      overtimeMinutes: overtimeMinutes,
      earlyArrivalMinutes: earlyArrivalMinutes,
      nightMinutes: nightMinutes,
      baseAmount: baseAmount,
      overtimeAmount: overtimeAmount,
      earlyArrivalAmount: earlyArrivalAmt,
      nightAmount: nightAmount,
      additionalAmount: additionalAmount,
      totalAmount: totalAmount,
      nightAllowanceApplied: nightAllowanceApplied,
      nightIncluded: nightIncluded,
      memo: memo,
      appliedMinimumWage: minimumWage,
      appliedSupplementWage: appliedSupplementWage,
      contractExcessMinutes: srvContractExcessMins,
      premiumOvertimeMinutes: srvPremiumOvertimeMins,
    );
  }

  // ============================================================
  // 시급제 계산
  // ============================================================
  
  /// 시급제 급여 계산
  ///
  /// - 기본급 + 연장수당 + 야간수당 모두 설정된 시급 기준
  /// - 시급이 최저시급 미만이어도 입력 허용 (UI에서 경고 표시)
  static Map<String, int> _calculateHourlyWage({
    required int hourlyWage,
    required int workMinutes,
    required int overtimeMinutes,
    required int nightMinutes,
    required bool nightAllowanceApplied,
    required int minimumWage,
  }) {
    // 기본급: 정규 근무(8시간 이하) × 실제 시급
    final regularMinutes = workMinutes - overtimeMinutes;
    // int × int / int → Dart `/` 연산자는 항상 double 반환 — int overflow 없음
    final baseAmount = (regularMinutes * hourlyWage / 60).round();

    // 연장수당: 8시간 초과분 × 실제 시급 × 1.5
    // overtimeRate = 1.5 (double) → int × int × double은 double 계산 — int overflow 없음
    final overtimeAmount = overtimeMinutes > 0
        ? (overtimeMinutes * hourlyWage * overtimeRate / 60).round()
        : 0;

    // 야간수당: 야간시간 × 실제 시급 × 0.5
    final nightAmount = (nightAllowanceApplied && nightMinutes > 0)
        ? (nightMinutes * hourlyWage * nightRate / 60).round()
        : 0;

    return {
      'baseAmount': baseAmount,
      'overtimeAmount': overtimeAmount,
      'nightAmount': nightAmount,
    };
  }

  // ============================================================
  // 일급제 계산
  // ============================================================
  
  /// 일급제 급여 계산
  static Map<String, int> _calculateDailyWage({
    required int dailyWage,
    required int scheduledMinutes,
    required int workMinutes,
    required int scheduledBreakMinutes,
    required int overtimeMinutes,
    required int earlyArrivalMinutes,
    required int nightMinutes,
    required bool nightAllowanceApplied,
    required int minimumWage,
    int? baseHourlyWage,
  }) {
    final scheduledWorkMinutes = (scheduledMinutes - scheduledBreakMinutes).clamp(0, 9999);

    // 수당 기초 시급: 관리자 설정값 > max(통상임금, 최저시급) 순 우선
    final rawOrdinaryHourly = scheduledWorkMinutes > 0
        ? (dailyWage / scheduledWorkMinutes * 60).round()
        : 0;
    final ordinaryHourlyCalc = max(rawOrdinaryHourly, minimumWage);
    final supplementWage = baseHourlyWage ?? ordinaryHourlyCalc;

    int baseAmount = 0;

    if (scheduledWorkMinutes == 0 || workMinutes >= scheduledWorkMinutes) {
      // 정상 근무 이상: 일급 전액
      baseAmount = dailyWage;
    } else {
      // 미달: 비율 계산
      baseAmount = (dailyWage * workMinutes / scheduledWorkMinutes).round();
    }

    // 연장수당: 총 근무 8시간 이하면 1배, 8시간 초과분만 1.5배 (근로기준법 제56조)
    // 조출도 연장의 일종으로 동일 기준 적용
    // scheduledWorkMinutes==0이면 일급 전액이 이미 baseAmount — 연장수당 중복 방지
    // earlyArrivalMinutes는 실제 조출 시간(raw), 수당 계산 시 overtimeMinutes와 min 처리
    final effectiveEarlyMins = min(earlyArrivalMinutes, overtimeMinutes);
    int earlyArrivalAmt = 0;
    int overtimeAmount = 0;
    if (overtimeMinutes > 0 && scheduledWorkMinutes > 0) {
      if (workMinutes <= standardWorkMinutes) {
        // 총 근무 8시간 이하: 연장분 전체 1배
        overtimeAmount = (overtimeMinutes * supplementWage / 60).round();
        earlyArrivalAmt = (effectiveEarlyMins * supplementWage / 60).round();
      } else {
        // 총 근무 8시간 초과: 8시간 초과분만 1.5배
        final over8Hours = workMinutes - standardWorkMinutes;
        final within8Hours = (overtimeMinutes - over8Hours).clamp(0, overtimeMinutes);

        final amount1x = (within8Hours * supplementWage / 60).round();
        final amount15x = (over8Hours.clamp(0, overtimeMinutes) * supplementWage * overtimeRate / 60).round();
        overtimeAmount = amount1x + amount15x;

        // 조출이 within8Hours 내이면 1배, 8h 초과에 걸치면 해당 부분 1.5배
        final earlyIn8h = min(effectiveEarlyMins, within8Hours);
        final earlyOver8h = (effectiveEarlyMins - earlyIn8h).clamp(0, 9999);
        earlyArrivalAmt = (earlyIn8h * supplementWage / 60).round() +
            (earlyOver8h * supplementWage * overtimeRate / 60).round();
      }
    }

    // 야간수당: 야간시간 × 기초시급 × 0.5
    int nightAmount = 0;
    if (nightAllowanceApplied && nightMinutes > 0) {
      nightAmount = (nightMinutes * supplementWage * nightRate / 60).round();
    }

    return {
      'baseAmount': baseAmount,
      'overtimeAmount': overtimeAmount,
      'earlyArrivalAmount': earlyArrivalAmt,
      'nightAmount': nightAmount,
    };
  }

  // ============================================================
  // 시간 계산 유틸
  // ============================================================
  
  /// [PARITY1 G3-b] 실제 출근이 예정 시작에서 몇 분 떨어졌나(음수 = 조출 · 양수 = 지각) — 예정 시작 = 0 축.
  ///   자정 귀속 규칙: 차이가 12시간을 넘으면 가까운 날로 옮긴다(서버 srvActualStartOffset 과 같은 식).
  ///   파싱 실패는 이전처럼 0분 취급.
  static int _actualStartOffset(String scheduledStart, String actualStart) {
    final s = _parseTime(scheduledStart) ?? 0;
    final a = _parseTime(actualStart) ?? 0;
    var d = a - s;
    if (d > 720) {
      d -= 1440;
    } else if (d < -720) {
      d += 1440;
    }
    return d;
  }

  /// [PARITY1 G3-b] 절대 분 구간 [a, b) 의 22–06시 야간분(날짜 수 제한 없음 · a ≥ b 면 0).
  ///   일반 [_calculateNightMinutes](시각 문자열 · 자정 넘김 해석)는 그대로 두고, 같은 축에 놓은 구간에만 쓴다.
  static int _nightMinutesInSpan(int a, int b) {
    if (b <= a) return 0;
    var total = 0;
    for (var d = (a / 1440).floor() - 1; d * 1440 < b; d++) {
      final o = d * 1440;
      total += max(0, min(b, o + 360) - max(a, o));
      total += max(0, min(b, o + 1440) - max(a, o + 1320));
    }
    return total;
  }

  /// 두 시간 사이의 분(minutes) 계산
  static int _calculateMinutesBetween(String startTime, String endTime) {
    final s = _parseTime(startTime);
    final e0 = _parseTime(endTime);
    if (s == null || e0 == null) {
      if (kDebugMode) debugPrint('⚠️ _calculateMinutesBetween: 파싱 실패 — start=$startTime, end=$endTime');
      return 0;
    }
    var e = e0;
    // e < s 만 자정 넘김으로 처리 (e == s는 0분, e <= s 이면 24h로 잘못 계산됨)
    if (e < s) e += 24 * 60;
    return e - s;
  }

  /// 시간 문자열을 분으로 변환 (파싱 실패 시 null 반환)
  static int? _parseTime(String time) {
    try {
      final parts = Kst.hmText(time);
      if (parts.count < 2) return null;
      final hour = int.parse(parts.h);
      final minuteStr = parts.m!;
      final minute = int.parse(
          minuteStr.length >= 2 ? minuteStr.substring(0, 2) : minuteStr);
      if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
      return hour * 60 + minute;
    } catch (_) {
      return null;
    }
  }

  
  /// 분을 시간 문자열로 변환
  static String minutesToTimeString(int minutes) {
    final hours = minutes ~/ 60;
    final mins = minutes % 60;
    
    if (hours == 0) {
      return '$mins분';
    } else if (mins == 0) {
      return '$hours시간';
    } else {
      return '$hours시간 $mins분';
    }
  }
  
  /// 야간 근무 시간 계산 (22:00 ~ 06:00)
  ///
  /// 야간 구간을 세 개의 절대 구간으로 표현해 O(1) 교집합으로 계산:
  ///   [0, 360)      — 당일 00:00~06:00
  ///   [1320, 1440)  — 당일 22:00~24:00
  ///   [1440, 1800)  — 익일 00:00~06:00 (자정 넘긴 근무 대응)
  static int _calculateNightMinutes(String startTime, String endTime) {
    final s = _parseTime(startTime);
    final e0 = _parseTime(endTime);
    if (s == null || e0 == null) {
      if (kDebugMode) debugPrint('⚠️ _calculateNightMinutes: 파싱 실패 — start=$startTime, end=$endTime');
      return 0;
    }
    var e = e0;
    if (e < s) e += 24 * 60;

    int overlap(int a, int b) => max(0, min(e, b) - max(s, a));

    return overlap(0, 360) + overlap(1320, 1440) + overlap(1440, 1800);
  }

  // ============================================================
  // 포맷팅 헬퍼
  // ============================================================
  
  /// 금액 포맷팅 (천단위 콤마)
  static String formatAmount(int amount) => FormatHelper.formatWage(amount);
  
  /// 일급제 통상 시급 계산 (연장·야간수당 기준 안내용)
  /// 반환 null = 계산 불가 (입력값 부족)
  static int? computeOrdinaryHourlyWage({
    required String scheduledStart,
    required String scheduledEnd,
    required int breakMinutes,
    required int dailyWage,
  }) {
    if (dailyWage <= 0) return null;
    final scheduledMinutes = _calculateMinutesBetween(scheduledStart, scheduledEnd);
    final scheduledWorkMinutes = (scheduledMinutes - breakMinutes).clamp(0, 9999);
    if (scheduledWorkMinutes <= 0) return null;
    return (dailyWage / scheduledWorkMinutes * 60).round();
  }

  /// 급여 타입 라벨
  static String getWageTypeLabel(String wageType) =>
      FormatHelper.getWageTypeLabel(wageType);
  
  // ============================================================
  // 주휴수당 계산
  // ============================================================

  /// 주휴수당 참고 금액 계산 (자동 적용 없음)
  ///
  /// ⚠️ 설계 방침: 주휴수당은 급여 계산에 자동 포함되지 않음.
  /// 주휴수당의 인정 범위·지급 방식은 계약 형태·근무 일정에 따라 복잡하며,
  /// 이미 시급/일급에 포함해 계약한 경우도 많으므로 사업주가 직접 판단해
  /// additionalAmount로 수동 적용하도록 설계함.
  /// 이 메서드는 참고값(사업주 안내용) 계산 전용.
  ///
  /// [ordinaryHourlyWage]: 통상시급 (WageDetailModel.appliedMinimumWage 기준)
  /// [weeklyWorkMinutes]: 해당 주 총 근무 분 (조건 확인용)
  /// - 15시간(900분) 미만이면 0 반환
  /// - 주 40시간 기준 비례 계산, 최대 8시간 상한
  static int calculateWeeklyHolidayPay({
    required int ordinaryHourlyWage,
    required int weeklyWorkMinutes,
  }) {
    if (weeklyWorkMinutes < 15 * 60) return 0;
    final weeklyHours = (weeklyWorkMinutes / 60.0).clamp(0.0, 40.0);
    return ((weeklyHours / 40.0) * 8.0 * ordinaryHourlyWage).round();
  }

  /// 급여 요약 문자열
  static String formatWageWithType(int wage, String wageType) {
    return '${getWageTypeLabel(wageType)} ${formatAmount(wage)}';
  }
}
