// lib/services/schedule_conflict_service.dart

import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../api/alfit_api.dart';
import '../models/core/application_model.dart';
import '../models/core/work_detail_model.dart';
import '../utils/format_helper.dart';
import '../widgets/dialogs/apply/commitment_conflict.dart';
import '../time/time.dart';

// CF Timestamp 역직렬화 헬퍼 — serializeFirestoreData(_seconds/_nanoseconds) 복원
Map<String, dynamic> _cfHydrate(Map<String, dynamic> m) {
  return Map.fromEntries(m.entries.map((e) {
    final v = e.value;
    if (v is Map && v.containsKey('_seconds') && v.containsKey('_nanoseconds')) {
      return MapEntry(e.key, Timestamp((v['_seconds'] as num).toInt(), (v['_nanoseconds'] as num? ?? 0).toInt()));
    }
    if (v is Map) return MapEntry(e.key, _cfHydrate(Map<String, dynamic>.from(v)));
    if (v is List) {
      return MapEntry(e.key,
          v.map((el) => el is Map ? _cfHydrate(Map<String, dynamic>.from(el)) : el).toList());
    }
    return MapEntry(e.key, v);
  }));
}

/// 시간 충돌 레벨
enum ConflictLevel {
  /// 충돌 없음 - 선택 가능
  ok,
  
  /// 시간이 딱 붙음 (이전 종료 = 현재 시작) - 경고 표시, 선택 가능
  warning,
  
  /// 시간 겹침 + 확정됨 - 선택 불가
  blocked,
}

/// 충돌 정보 모델
class ConflictInfo {
  final ConflictLevel level;
  final String? businessName;      // 충돌하는 사업장명
  final String? conflictTime;      // 충돌 시간대 (예: "09:00~14:00")
  final String? message;           // 표시할 메시지

  const ConflictInfo({
    required this.level,
    this.businessName,
    this.conflictTime,
    this.message,
  });

  /// 충돌 없음
  static const ConflictInfo ok = ConflictInfo(level: ConflictLevel.ok);

  /// 충돌 여부
  bool get hasConflict => level != ConflictLevel.ok;
  
  /// 선택 가능 여부
  bool get canSelect => level != ConflictLevel.blocked;
}

/// 시간 충돌 체크 서비스
class ScheduleConflictService {
  /// [R7-APPLICATION-LIFECYCLE.1C] 약속 목록의 출처 — 테스트가 끼울 수 있는
  ///   자리 하나. production 은 null → CF 를 그대로 쓴다.
  ScheduleConflictService({
    Future<List<ApplicationModel>> Function()? commitmentsSource,
  }) : _commitmentsSource = commitmentsSource;

  final Future<List<ApplicationModel>> Function()? _commitmentsSource;

  // ═══════════════════════════════════════════════════════════
  // 메인 충돌 체크
  // ═══════════════════════════════════════════════════════════

  /// 여러 업무에 대해 한번에 충돌 체크
  ///
  /// 반환: `Map<workDetailId, ConflictInfo>`
  Future<Map<String, ConflictInfo>> checkConflictsForWorkDetails({
    required DateTime workDate,
    required List<WorkDetailModel> workDetails,
  }) async {
    final results = <String, ConflictInfo>{};

    try {
      // 해당 날짜의 확정된 근무 한번만 조회
      final confirmedSchedules = await _getConfirmedSchedules(
        workDate: workDate,
      );

      for (final work in workDetails) {
        if (confirmedSchedules.isEmpty) {
          results[work.id] = ConflictInfo.ok;
          continue;
        }

        ConflictInfo? worstConflict;

        for (final entry in confirmedSchedules) {
          final schedule = entry.app;
          final conflictLevel = _checkTimeConflict(
            existingStart: schedule.startTime,
            existingEnd: schedule.endTime,
            newStart: work.startTime,
            newEnd: work.endTime,
            coveredOffsets: entry.coveredOffsets,
          );

          if (conflictLevel == ConflictLevel.blocked) {
            worstConflict = ConflictInfo(
              level: ConflictLevel.blocked,
              businessName: schedule.businessName,
              conflictTime: '${schedule.startTime}~${schedule.endTime}',
              message: '${schedule.startTime}~${schedule.endTime} 확정 근무 (${schedule.businessName})와 시간 충돌',
            );
            break; // BLOCKED면 더 이상 확인 불필요
          }

          if (conflictLevel == ConflictLevel.warning && worstConflict == null) {
            worstConflict = ConflictInfo(
              level: ConflictLevel.warning,
              businessName: schedule.businessName,
              conflictTime: '${schedule.startTime}~${schedule.endTime}',
              message: '이전 근무(~${schedule.endTime}) 종료 직후입니다. 이동 시간을 고려하세요.',
            );
          }
        }

        results[work.id] = worstConflict ?? ConflictInfo.ok;
      }
    } catch (e) {
      debugPrint('❌ 충돌 체크 실패 (벌크): $e');
      const fallback = ConflictInfo(
        level: ConflictLevel.warning,
        message: '충돌 여부를 확인할 수 없습니다. 관리자에게 문의하세요.',
      );
      for (final work in workDetails) {
        results[work.id] = fallback;
      }
    }

    return results;
  }

  // ═══════════════════════════════════════════════════════════
  // 내부 헬퍼 메서드
  // ═══════════════════════════════════════════════════════════

  /// 해당 날짜에 그 시간대를 차지하는 **내 약속**.
  ///
  /// [R7-APPLICATION-LIFECYCLE.1C] 출처를 바꿨다.
  ///   예전에는 `callableGetApplicationsForConflictCheck` 를 썼는데, 그 쿼리는
  ///   `workEndDate >= workDate` 로 걸러낸다. **단기 지원서에는 그 필드가
  ///   없다**(`callableApplyToTO` 는 단기 재활성화에서 `workEndDate` 를
  ///   `FieldValue.delete()` 한다). Firestore 는 필드가 없는 문서를 범위
  ///   조건에서 제외하므로, 이 충돌 체크는 **단기 확정 근무를 아예 보지
  ///   못했다** — 같은 날 같은 시간의 단기 확정이 있어도 지원 시트가
  ///   `지원 가능` 이라고 말하고 서버가 거부했다(서버 Policy X 는 단기·장기를
  ///   모두 본다).
  ///
  ///   그래서 공고 상세·홈과 **같은 완전한 목록**(`callableGetMyApplications`,
  ///   statuses = CONFIRMED + CONTRACT_PENDING)을 쓴다. 날짜 커버 판정은
  ///   공용 owner(`CommitmentConflictResolver.coversDay`)가 한다 — 화면마다
  ///   다른 날짜 술어를 두지 않는다.
  ///
  /// [12-06 R3] 근무일 D 의 후보는 전날(D−1) 야간·다음 날(D+1) 새벽 약속과도 실제 구간이 겹칠 수 있다 —
  ///   약속마다 D−1·D·D+1 중 어느 근무일에 있는지(coveredOffsets)를 같이 돌려준다.
  Future<List<({ApplicationModel app, Set<int> coveredOffsets})>> _getConfirmedSchedules({
    required DateTime workDate,
  }) async {
    try {
      final apps = await (_commitmentsSource ?? _fetchCommitments)();
      final commitments = CommitmentConflictResolver.commitmentsOf(apps);
      final onDate = <({ApplicationModel app, Set<int> coveredOffsets})>[];
      for (final app in commitments) {
        final covered = {
          for (final k in const [-1, 0, 1])
            if (CommitmentConflictResolver.coversDay(app, Kst.addDays(workDate, k))) k,
        };
        if (covered.isNotEmpty) onDate.add((app: app, coveredOffsets: covered));
      }
      debugPrint('📅 [충돌체크] ${workDate.month}/${workDate.day} 확정 근무: ${onDate.length}건');
      return onDate;
    } catch (e) {
      debugPrint('❌ 확정 스케줄 조회 실패: $e');
      rethrow;
    }
  }

  /// 내 약속 전체 — 상태 필터는 서버가 한다(uid 도 서버 검증).
  Future<List<ApplicationModel>> _fetchCommitments() => fetchMyCommitments();

  /// [L19] 같은 조회를 화면이 한 번 받아 여러 날짜 판정에 나눠 쓸 수 있게 공개한다
  ///   (`commitmentsSource` 로 넘긴다). 조회 내용·인자는 그대로다.
  static Future<List<ApplicationModel>> fetchMyCommitments() async {
    final data = await ApiTransport.instance.call(
        ApiFns.callableGetMyApplications,
        {
          'statuses': AppStatus.confirmedStatuses,
          'limit': 200,
        },
        timeout: const Duration(seconds: 20),
        viaBundle: false);
    return (data['applications'] as List? ?? [])
        .whereType<Map>()
        .map((m) {
          final raw = _cfHydrate(Map<String, dynamic>.from(m));
          final id = raw.remove('id') as String? ?? '';
          return ApplicationModel.tryFromMap(raw, id);
        })
        .whereType<ApplicationModel>()
        .toList();
  }

/// 시간 충돌 레벨 판정
  /// 
  /// - BLOCKED: 시간이 겹침
  /// - WARNING: 시간이 딱 붙음 (기존 종료 = 새 시작)
  /// - OK: 충돌 없음
  ConflictLevel _checkTimeConflict({
    required String existingStart,
    required String existingEnd,
    required String newStart,
    required String newEnd,
    Set<int> coveredOffsets = const {0},
  }) {
    // [R7-APPLICATION-LIFECYCLE.1C] **겹침 판정은 한 벌이다.**
    //   여기 있던 자체 구현이 `ApplicationModel.hasTimeOverlap`(공고 상세·홈·
    //   지원 dialog·약속 resolver 가 쓰는 식)과 따로 자라면, 같은 두 시간을
    //   놓고 화면이 서로 다르게 말하는 날이 온다. 인접(`warning`) 판정만
    //   이 자리의 고유한 일로 남긴다.
    // [12-06 R3] 후보 근무일 D ↔ 약속 근무일 D+k — 그 근무일에 약속이 있을 때만 겹침이다.
    if (ApplicationModel.overlapDayOffsets(
            newStart, newEnd, existingStart, existingEnd)
        .any(coveredOffsets.contains)) {
      return ConflictLevel.blocked;
    }
    // 인접(딱 붙음) 안내는 같은 근무일 약속에만 — 아래 식은 날짜 없이 시각만 본다.
    if (!coveredOffsets.contains(0)) return ConflictLevel.ok;

    int existStartMin = _timeToMinutes(existingStart);
    int existEndMin = _timeToMinutes(existingEnd);
    int newStartMin = _timeToMinutes(newStart);
    int newEndMin = _timeToMinutes(newEnd);

    // 자정 넘김 정규화: 종료시간 <= 시작시간이면 +1440(다음날)으로 보정
    if (existEndMin <= existStartMin) existEndMin += 1440;
    if (newEndMin <= newStartMin) newEndMin += 1440;

    // 비교 기준 통일: 두 근무를 공통 기준점으로 정렬
    // 기존 근무가 새 근무보다 12시간 이상 늦으면 전날로 이동 (예: exist=01:00, new=22:00)
    if (existStartMin > newStartMin + 720) {
      existStartMin -= 1440;
      existEndMin -= 1440;
    }
    // 새 근무가 기존 근무보다 12시간 이상 늦으면 전날로 이동 (예: exist=00:00~06:00, new=22:00~02:00)
    if (newStartMin > existStartMin + 720) {
      newStartMin -= 1440;
      newEndMin -= 1440;
    }

    // 겹침은 위에서 공용 식이 판정했다 — 여기서는 인접만 본다.
    // 시간이 딱 붙는지 확인
    if (existEndMin == newStartMin || newEndMin == existStartMin) {
      return ConflictLevel.warning;
    }

    return ConflictLevel.ok;
  }

  /// 시간 문자열을 분 단위로 변환 (예: "09:30" → 570)
  int _timeToMinutes(String time) {
    final parts = time.split(':');
    if (parts.length != 2) return 0;

    final hours = int.tryParse(parts[0]) ?? 0;
    final minutes = int.tryParse(parts[1]) ?? 0;

    return hours * 60 + minutes;
  }

  // ═══════════════════════════════════════════════════════════
  // 사용자 이용 제한 체크
  // ═══════════════════════════════════════════════════════════

  /// [E1-CUTOFF] 이 취소가 **노쇼 상당**인가 — 서버와 같은 식.
  ///
  ///   canonical 은 `callableCancelConfirmedApplication` 이다:
  ///
  ///     scheduledStartMs = workDate.toMillis() + (hh * 60 + mm) * 60000
  ///     noShowEquivalent = Date.now() >= scheduledStartMs - 5 * 60 * 1000
  ///
  ///   `workDate.toMillis()` 는 **KST 자정 instant** 다. 그래서 여기서도
  ///   `kstMidnightOfKstDay` 에서 출발하는 [FormatHelper.kstWallClockInstant]
  ///   를 쓴다 — `toKstDate()` 가 돌려주는 `DateTime.utc(y, m, d)` 에 시각을
  ///   그냥 더하면 그 값은 UTC 벽시계라 **모든 기기에서 9시간 늦다**.
  ///
  ///   서버가 어차피 독립 판정하므로 이 값은 **안내용**이지만, 틀리면
  ///   노쇼가 기록된 취소를 "그냥 취소됐다"고 알려 주게 된다.
  ///
  ///   시각을 못 읽으면 null — 호출부가 기존 fallback 을 쓴다.
  ///   `now` 는 테스트 주입용이다.
  bool? isNoShowEquivalentCancel({
    required DateTime workDate,
    required String startTime,
    DateTime? now,
  }) {
    final start = FormatHelper.kstWallClockInstant(
        FormatHelper.toKstDate(workDate), startTime);
    if (start == null) return null;
    final cutoff = start.subtract(const Duration(minutes: 5));
    // 서버 연산자와 같다: `>=`
    return !(now ?? AppClock.now()).isBefore(cutoff);
  }

  /// 확정 취소 시 패널티 여부 확인
  ///
  /// [workDate] 근무 날짜
  /// 반환: true면 패널티 적용 (당일 취소)
  ///
  /// [E1-CUTOFF] 이것은 **날짜 단위** 근사다(당일이면 패널티). 서버의
  ///   `start - 5분` 경계보다 넓게 잡는 보수적 판정이라, 시각을 읽을 수
  ///   없을 때의 fallback 으로만 쓴다. 정확한 판정은
  ///   [isNoShowEquivalentCancel] 이다.
  bool shouldApplyPenalty(DateTime workDate) {
    final today = FormatHelper.toKstDate(AppClock.now());
    final workDay = FormatHelper.toKstDate(workDate);

    // 당일이면 패널티
    return workDay.isAtSameMomentAs(today) || workDay.isBefore(today);
  }

}