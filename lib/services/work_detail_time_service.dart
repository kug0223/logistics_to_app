// lib/services/work_detail_time_service.dart
//
// [AH-V2-04A.1] workDetail 실제 근무시간(timeMap) 로더 — 단일 소스.
//
// 이 map은 WorkDetailHelper.effectiveStart/effectiveEnd 의 입력이며,
// 급여 확정(wage_confirm_dialog)과 근태 판정(attendance_status_dialog,
// 관리자 Home)이 같은 "실제 적용 근무시간"을 보도록 보장한다.
//
// 이전에는 AttendanceStatusDialog 안의 private 메서드였다. Home은 이 map을
// 갖지 못해 지원서 원본 시각으로 근태를 판정했고, workDetail override가
// 걸린 근무에서 Home과 Dialog의 시간 경계가 갈릴 수 있었다.
//
// [쿼리 비용] 근로자 수가 아니라 고유 (toId, slotId) 쌍 수에 비례한다.
//   slotPairs → 슬롯 문서 병렬 get
//   slotId 없는 toId → TO 문서 get
//   slotPairs의 toId → TO 마스터 get (workType 단독 폴백 키 보정, ??= 이므로 슬롯값 우선)
//
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/core/application_model.dart';
import '../utils/work_detail_helper.dart';

/// 슬롯·공고 문서의 존재 여부와 workDetails 원자료.
typedef _WdDoc = ({bool exists, List<dynamic>? wd});

class WorkDetailTimeService {
  const WorkDetailTimeService._();

  /// [targetWorkers] 기준 workDetail 시간 맵을 로드한다.
  static Future<Map<String, dynamic>> load(List<ApplicationModel> targetWorkers) =>
      _load(targetWorkers, _firestoreSlotWd, _firestoreToWd);

  /// [BUNDLE1] 관리자 홈 묶음이 서버에서 읽어 온 원자료(슬롯·공고 문서의 workDetails)로 같은 맵을 만든다.
  ///   맵 구성(정규화·키·폴백 순서·마스터 보정)은 [load] 와 **같은 코드**다 — 바뀐 것은 문서를 어디서 받는가뿐.
  ///   원자료에 없는 문서(서버가 보내지 않은 키)는 원래대로 Firestore 에서 직접 읽는다.
  static Future<Map<String, dynamic>> loadFromRaw(
    List<ApplicationModel> targetWorkers, {
    required Map<String, List<dynamic>?> slots,
    required Map<String, List<dynamic>?> tos,
    required Set<String> slotMissing,
    required Set<String> toMissing,
  }) {
    Future<_WdDoc> slot(String toId, String slotId) {
      final k = '$toId/$slotId';
      if (slotMissing.contains(k)) return Future.value(const (exists: false, wd: null));
      if (slots.containsKey(k)) return Future.value((exists: true, wd: slots[k]));
      return _firestoreSlotWd(toId, slotId);
    }

    Future<_WdDoc> to(String toId) {
      if (toMissing.contains(toId)) return Future.value(const (exists: false, wd: null));
      if (tos.containsKey(toId)) return Future.value((exists: true, wd: tos[toId]));
      return _firestoreToWd(toId);
    }

    return _load(targetWorkers, slot, to);
  }

  static Future<_WdDoc> _firestoreSlotWd(String toId, String slotId) async {
    final doc = await FirebaseFirestore.instance
        .collection('tos').doc(toId)
        .collection('slots').doc(slotId)
        .get();
    return (exists: doc.exists, wd: doc.data()?['workDetails'] as List<dynamic>?);
  }

  static Future<_WdDoc> _firestoreToWd(String toId) async {
    final doc = await FirebaseFirestore.instance.collection('tos').doc(toId).get();
    return (exists: doc.exists, wd: doc.data()?['workDetails'] as List<dynamic>?);
  }

  static Future<Map<String, dynamic>> _load(
    List<ApplicationModel> targetWorkers,
    Future<_WdDoc> Function(String toId, String slotId) readSlot,
    Future<_WdDoc> Function(String toId) readTo,
  ) async {
    final Map<String, dynamic> timeInfoMap = {};


    if (targetWorkers.isEmpty) return timeInfoMap;

    // 고유한 (toId, slotId) 쌍 수집 — 동일 toId에 여러 슬롯 가능하므로 Set으로 보관
    final slotPairs = <String, Set<String>>{}; // toId → Set<slotId>
    final toIds = <String>{};                  // slotId 없는 경우 TO 폴백용
    for (final app in targetWorkers) {
      if (app.toId == null || app.toId!.isEmpty) continue;
      if (app.slotId != null && app.slotId!.isNotEmpty) {
        slotPairs.putIfAbsent(app.toId!, () => {}).add(app.slotId!);
      } else {
        toIds.add(app.toId!);
      }
    }

    void extractFromWorkDetails(List<dynamic> raw) {
      for (var wd in raw) {
        final data = Map<String, dynamic>.from(wd as Map);
        final workType = data['workType'] as String? ?? '';
        // 'HH:mm:ss' → 'HH:mm' 정규화 (레거시 데이터 대응)
        final rawStart = data['startTime'] as String? ?? '';
        final rawEnd = data['endTime'] as String? ?? '';
        final startTime = rawStart.length >= 5 ? rawStart.substring(0, 5) : rawStart;
        final endTime = rawEnd.length >= 5 ? rawEnd.substring(0, 5) : rawEnd;
        if (workType.isEmpty) continue;
        final compositeKey = '${workType}_${startTime}_$endTime';
        final entry = {
          'startTime': startTime,
          'endTime': endTime,
          'wage': data['wage'] ?? 0,
          'wageType': data['wageType'] ?? 'hourly',
          'breakMinutes': data['breakMinutes'] ?? 0,
          'nightAllowanceApplied': data['nightAllowanceApplied'] ?? true,
          'nightIncluded': data['nightIncluded'] ?? false,
          'shiftType': data['shiftType'],
          'baseHourlyWage': (data['baseHourlyWage'] as num?)?.toInt(),
          'weeklyHolidayIncluded': data['weeklyHolidayIncluded'] as bool? ?? false,
          'scheduledDaysPerWeek': (data['scheduledDaysPerWeek'] as num?)?.toInt(),
          'taxDeductionType': data['taxDeductionType'] as String?,
          'payScheduleType': data['payScheduleType'] as String?,
          'payScheduleDay': (data['payScheduleDay'] as num?)?.toInt(),
        };
        timeInfoMap[compositeKey] = entry;
        timeInfoMap[workType] ??= entry; // 레거시 폴백 키 (마지막 값 덮어씀)
      }
    }

    try {
      // 슬롯 문서 병렬 조회 (toId당 여러 슬롯 가능)
      // 슬롯 문서와 슬롯 없는 TO 문서는 서로의 결과를 쓰지 않는다 — **함께** 보낸다
      //   (예전엔 슬롯 왕복이 끝난 뒤 TO 를 읽었다). 맵에 넣는 순서는 그대로(슬롯 → TO)라 결과가 같다
      //   (복합키는 나중 값 · workType 폴백키는 먼저 값 규칙이 순서에 의존한다).
      final slotFutures = slotPairs.entries.expand((e) =>
          e.value.map((slotId) => readSlot(e.key, slotId)));
      final slotDocsFuture = Future.wait(slotFutures);
      final toDocsFuture = toIds.isEmpty
          ? Future.value(<_WdDoc>[])
          : Future.wait(toIds.map(readTo));
      // 슬롯 쪽이 먼저 실패해도 TO 쪽 오류가 '처리되지 않은 오류' 로 새지 않게(await 하면 그대로 throw).
      toDocsFuture.ignore();
      final slotDocs = await slotDocsFuture;
      for (final doc in slotDocs) {
        if (!doc.exists) continue;
        final raw = doc.wd;
        if (raw != null && raw.isNotEmpty) extractFromWorkDetails(raw);
      }

      // slotId 없는 경우 TO 문서 폴백
      if (toIds.isNotEmpty) {
        final toDocs = await toDocsFuture;
        for (final doc in toDocs) {
          if (!doc.exists) continue;
          final raw = doc.wd;
          if (raw != null) extractFromWorkDetails(raw);
        }
      }

      // TO 마스터로 workType 단독 폴백키를 보정한다.
      // 슬롯 문서가 이미 데이터를 채웠으면 덮어쓰지 않음 (??=)
      // → 슬롯 수정 시 TO 마스터(구시간)가 최신 슬롯값을 되돌리는 버그 방지
      //
      // [R8-P10] **아직 풀리지 않은 지원서가 있을 때만** 읽는다.
      //
      //   이전에는 슬롯을 가진 모든 toId 의 마스터를 무조건 한 번 더 읽었다.
      //   DEV 실측에서 그 10회가 맵에 더한 키는 0개였다 — 전체 읽기 25회 중
      //   10회(40%)가 아무것도 바꾸지 않고 왕복만 했다.
      //
      //   이 라운드가 채우는 것은 `timeMap[workType]` 하나뿐이고,
      //   그 키는 WorkDetailHelper._resolveLive 의 **마지막** 폴백이다.
      //   앞의 두 키(복합키·workDetailId)로 이미 풀린 지원서에게는 쓰이지 않는다.
      //   그러니 풀린 지원서만 있으면 읽을 이유가 없다.
      //
      //   슬롯이 없는 지원서는 여기 대상이 아니다 — 그쪽 TO 는 위에서 이미 읽었고,
      //   거기서도 못 찾았다면 이 라운드가 읽을 문서가 같아서 달라지지 않는다.
      final masterIds = <String>{};
      for (final app in targetWorkers) {
        final toId = app.toId;
        if (toId == null || toId.isEmpty) continue;
        if (app.slotId == null || app.slotId!.isEmpty) continue;
        if (!slotPairs.containsKey(toId)) continue;
        if (WorkDetailHelper.resolveLive(app, timeInfoMap) != null) continue;
        masterIds.add(toId);
      }
      if (masterIds.isNotEmpty) {
        final masterFutures = masterIds.map(readTo);
        final masterDocs = await Future.wait(masterFutures);
        for (final doc in masterDocs) {
          if (!doc.exists) continue;
          final raw = doc.wd;
          if (raw == null) continue;
          for (var wd in raw) {
            final data = Map<String, dynamic>.from(wd as Map);
            final workType = data['workType'] as String? ?? '';
            if (workType.isEmpty) continue;
            timeInfoMap[workType] ??= {
              'startTime': data['startTime'] ?? '',
              'endTime': data['endTime'] ?? '',
              'wage': data['wage'] ?? 0,
              'wageType': data['wageType'] ?? 'hourly',
              'breakMinutes': data['breakMinutes'] ?? 0,
              'nightAllowanceApplied': data['nightAllowanceApplied'] ?? true,
              'nightIncluded': data['nightIncluded'] ?? false,
              'shiftType': data['shiftType'],
              'baseHourlyWage': (data['baseHourlyWage'] as num?)?.toInt(),
              'weeklyHolidayIncluded': data['weeklyHolidayIncluded'] as bool? ?? false,
              'scheduledDaysPerWeek': (data['scheduledDaysPerWeek'] as num?)?.toInt(),
              'taxDeductionType': data['taxDeductionType'] as String?,
              'payScheduleType': data['payScheduleType'] as String?,
              'payScheduleDay': (data['payScheduleDay'] as num?)?.toInt(),
            };
          }
        }
      }
    } catch (e) {
      // [R6 J14] 못 읽은 것을 '시간 정보 없음'(빈 맵)으로 돌려주지 않는다 — 빈 맵이면 근태 판정·홈 I/O 가
      //   예정 시각 없이 계산된다. 던져서 소비부(당일 명단 실패 화면 · 홈 세 숫자 함께 모름)가 실패를 말한다.
      debugPrint('❌ WorkDetail 시간 조회 실패: $e');
      rethrow;
    }

    return timeInfoMap;
  }
}
