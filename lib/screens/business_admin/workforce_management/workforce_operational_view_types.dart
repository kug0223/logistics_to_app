part of 'workforce_operational_view.dart';

// 근무 탭 화면의 자료 구조 — 근태↔근무 연결 · 근로자 행 · 업무 그룹 · 목록 항목.

// ── 내부 데이터 구조 ────────────────────────────────────────────

/// 선택 날짜 기준 근태 상태 (화면 표시용)
enum _AttStatus {
  notCheckedIn, // 미출근 — 체크인 없음
  present,      // 출근
  late,         // 지각
  checkedOut,   // 퇴근
  missedCheckout, // [12-06 표시 B] 출근 뒤 퇴근 기록 없이 근무 종료 시각이 지남(또는 서버 missed_checkout) — 근태 표 '퇴근 미확인'
  noShow,       // 노쇼
  absent,       // 결근 (관리자 확정 absent)
  review,       // [P2-귀책] 출근 확인 필요(사업주 원인 의심 · 관리자 처리 대상)
  /// 근태가 있지만 **어느 근무의 것인지 특정할 수 없다**
  ///   (applicationId 없는 옛 근태 + 같은 날 같은 사람의 근무가 둘 이상).
  ///   임의로 한 행에 붙이지 않고, 이 행에서 근태 수정도 열지 않는다.
  unresolved,
}

/// 그 날 근태를 **그 지원서**에 붙인 결과.
typedef WorkforceAttendanceLink = ({
  Map<String, AttendanceModel> byApplicationId,
  Set<String> unresolvedApplicationIds,
});

/// 근태 ↔ 근무 연결 — 근무 탭의 행·집계·버튼이 모두 쓴다.
///
///   uid 로 묶으면 같은 날 같은 근로자의 근무가 둘일 때 근태 1건이 두 행 모두에 붙는다.
///
///   규칙(지원서 식별자가 기준이다 — 근태 문서 id 도 `{applicationId}_{KST일}`):
///   1. `applicationId` 가 있으면 그 지원서에만 붙는다. 이 목록에 없는
///      지원서의 근태(다른 날·다른 근무)는 어디에도 붙지 않는다.
///   2. `applicationId` 가 없는 옛 근태는 같은 사업장·같은 근로자의 그 날
///      근무가 **정확히 하나**일 때만 그 근무에 붙는다. 둘 이상이면 모호하다 —
///      어느 행에도 붙이지 않고 후보 근무를 `unresolved` 로 표시한다.
///   3. 한 지원서에 근태가 여럿이면 출근 시각이 가장 늦은 것을 쓴다.
///   4. 자기 근태가 명시적으로 연결된 근무는 모호 표시에서 뺀다.
@visibleForTesting
WorkforceAttendanceLink linkWorkforceAttendances(
  List<ApplicationModel> apps,
  List<AttendanceModel> atts,
) {
  final appIds = {for (final a in apps) a.id};
  final byApp = <String, AttendanceModel>{};
  final unresolved = <String>{};

  void put(String appId, AttendanceModel att) {
    final cur = byApp[appId];
    if (cur == null) {
      byApp[appId] = att;
      return;
    }
    final curCI = cur.checkInAt?.millisecondsSinceEpoch ?? 0;
    final newCI = att.checkInAt?.millisecondsSinceEpoch ?? 0;
    if (newCI > curCI) byApp[appId] = att;
  }

  final legacy = <AttendanceModel>[];
  for (final att in atts) {
    if (att.applicationId.isNotEmpty) {
      if (appIds.contains(att.applicationId)) put(att.applicationId, att);
      continue;
    }
    legacy.add(att);
  }
  final explicit = byApp.keys.toSet();
  for (final att in legacy) {
    final candidates = apps
        .where((a) => a.uid == att.userId && a.businessId == att.businessId)
        .toList();
    if (candidates.length == 1) {
      if (!explicit.contains(candidates.single.id)) {
        put(candidates.single.id, att);
      }
    } else if (candidates.length > 1) {
      for (final c in candidates) {
        if (!explicit.contains(c.id)) unresolved.add(c.id);
      }
    }
  }
  // 모호한 근무에는 근태를 붙이지 않는다(옛 단일 후보 연결이 겹쳤어도).
  for (final id in unresolved) {
    byApp.remove(id);
  }
  return (byApplicationId: byApp, unresolvedApplicationIds: unresolved);
}

/// [P1 · 12-07] [now] 뒤의 가장 가까운 시간 경계 — 이 화면의 행 상태가 시각만으로 바뀌는 순간.
///
///   · 근무 시작(그 날 KST 벽시계 · `_isBeforeStart` 와 같은 식) — '출근 전' ↔ '미출근' 집계·필터.
///   · 근무 종료(`ApplicationModel.shiftEndInstantOn` · `attStatus` 의 종료 판정과 같은 식) — '근무 중' → '퇴근 미확인'.
///   [dayKey] = 선택 날짜의 근무일 키(`FormatHelper.kstDayKeyOfCivil`). 없으면 null.
///   화면 다시 그림용이다 — 서버 상태·근태를 바꾸지 않는다.
@visibleForTesting
DateTime? workforceNextBoundaryAfter(
  List<ApplicationModel> apps,
  DateTime dayKey,
  DateTime now,
) {
  DateTime? best;
  void take(DateTime? t) {
    if (t != null && t.isAfter(now) && (best == null || t.isBefore(best!))) {
      best = t;
    }
  }

  for (final a in apps) {
    take(FormatHelper.kstWallClockInstant(dayKey, a.startTime));
    take(a.shiftEndInstantOn(dayKey));
  }
  return best;
}

/// 근로자 1명 행 데이터
class _WorkerEntry {
  final ApplicationModel application;
  final AttendanceModel? attendance;

  /// 근태가 이 근무의 것인지 특정할 수 없다.
  final bool attendanceUnresolved;

  _WorkerEntry({
    required this.application,
    this.attendance,
    this.attendanceUnresolved = false,
  });

  String get name => application.applicantName ?? application.uid;
  String get uid => application.uid;
  bool get isContractPending => application.status == AppStatus.contractPending;

  /// 출근 상태 계산 — AttendanceModel 실제 필드 기반
  _AttStatus get attStatus {
    if (attendanceUnresolved) return _AttStatus.unresolved;
    final att = attendance;
    if (att == null) return _AttStatus.notCheckedIn;
    if (att.status == AttendanceModel.statusNoShow) return _AttStatus.noShow;
    if (att.status == AttendanceModel.statusAbsent) return _AttStatus.absent;
    if (att.status == AttendanceModel.statusNoShowReview) return _AttStatus.review;
    if (att.checkOutAt != null) return _AttStatus.checkedOut;
    // [12-06 표시 B] 퇴근 기록 없이 근무 종료가 지났으면 '근무 중'이 아니다 — 근태 대화상자('퇴근 미확인')와 같은 판정.
    //   종료 시각 = ApplicationModel.shiftEndInstantOn(근태 근무일) · 장기도 그날 기준.
    if (att.checkInAt != null &&
        (att.status == AttendanceModel.statusMissedCheckout ||
            application.hasShiftEndedOn(att.workDate, AppClock.now()))) {
      return _AttStatus.missedCheckout;
    }
    if (att.status == AttendanceModel.statusLate) return _AttStatus.late;
    if (att.checkInAt != null) return _AttStatus.present;
    return _AttStatus.notCheckedIn;
  }

  /// 정렬 우선순위 — 미출근이 최상단
  int get sortPriority {
    switch (attStatus) {
      case _AttStatus.unresolved:   return 0;
      case _AttStatus.notCheckedIn: return 0;
      case _AttStatus.review:       return 0;
      case _AttStatus.missedCheckout: return 0;
      case _AttStatus.late:         return 1;
      case _AttStatus.noShow:       return 2;
      case _AttStatus.present:      return 3;
      case _AttStatus.absent:       return 4;
      case _AttStatus.checkedOut:   return 5;
    }
  }
}

/// 업무 그룹
///
/// group identity는 표시값(workType+time)이 아닌
/// 실제 데이터 ID(businessId|toId|slotId|workDetailId) 기준.
/// - businessId: non-nullable → cross-business merge 불가
/// - toId: nullable(레거시 대비) → 없으면 workType_time fallback
/// - slotId/workDetailId: nullable → 없으면 빈 문자열
///
/// 동일 사업장·동일 TO라도 slotId 또는 workDetailId가 다르면 별도 그룹.
class _WorkGroup {
  final String workType;
  final String startTime;
  final String endTime;
  final String toTitle;      // UI 표시: TO 제목
  final String businessName; // UI 표시: 사업장명
  // ── identity fields ────────────────────────────────────────────
  final String businessId;   // 항상 존재 — cross-business 분리 보장
  final String? toId;        // cross-TO 분리 (null = 레거시)
  final String? slotId;      // cross-slot 분리 (null = 장기/레거시)
  final String? workDetailId; // cross-workDetail 분리 (null = 레거시)
  // ───────────────────────────────────────────────────────────────
  final bool isClosedTO;
  final List<_WorkerEntry> workers;

  _WorkGroup({
    required this.workType,
    required this.startTime,
    required this.endTime,
    required this.toTitle,
    required this.businessName,
    required this.businessId,
    this.toId,
    this.slotId,
    this.workDetailId,
    required this.isClosedTO,
    required this.workers,
  });

  /// Canonical group key.
  ///
  /// businessId + toId + slotId + workDetailId 조합.
  /// toId가 없는 레거시 데이터는 workType_startTime_endTime을 toSegment로 사용해
  /// 최소한 businessId로 cross-business 분리를 보장하고,
  /// workType+time이 같은 레거시 간에는 자연스럽게 grouping.
  String get key {
    final toSeg = toId ?? '${workType}_${startTime}_$endTime';
    final slotSeg = slotId ?? '';
    final wdSeg = workDetailId ?? '';
    return '$businessId|$toSeg|$slotSeg|$wdSeg';
  }

  int get workerCount => workers.length;
}

// ── 필터 열거형 ─────────────────────────────────────────────────

enum _SummaryFilter { all, checkedIn, notCheckedIn, noShow }

/// 달력 marker 하나를 뜻하는 sentinel.
///
/// marker의 의미는 "이 날짜에 볼 일이 있다" 하나뿐이다.
/// 같은 날 업무가 셋이어도 dot은 하나다 — 개수나 상태별 색을 만들지 않는다.
const Object _kWorkMarker = Object();

// ══════════════════════════════════════════════════════════════════
// 내부 리스트 아이템 타입 (SliverList lazy rendering용)
// ══════════════════════════════════════════════════════════════════

abstract class _ListItem {}

class _ListItemHeader extends _ListItem {
  final _WorkGroup group;
  _ListItemHeader(this.group);
}

class _ListItemWorker extends _ListItem {
  final _WorkGroup group;
  final _WorkerEntry worker;
  _ListItemWorker(this.group, this.worker);
}

// ══════════════════════════════════════════════════════════════════
// Summary Chip 데이터
// ══════════════════════════════════════════════════════════════════

class _SummaryChipData {
  final _SummaryFilter filter;
  final String label;
  final int count;
  final Color color;
  const _SummaryChipData({
    required this.filter,
    required this.label,
    required this.count,
    required this.color,
  });
}
