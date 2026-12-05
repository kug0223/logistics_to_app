import '../../../models/core/attendance_model.dart';
import '../../../utils/format_helper.dart';

/// [N7 · D296-ATT-01] 당일 근무 현황의 행 ↔ 근태 고르기 — 키 = (applicationId, KST 근무일).
///
///   예전에는 조회 창을 전날 0시부터 넓힌 결과를 `attendanceMap[applicationId]` 로 접었다.
///   장기 근무는 날마다 **같은 applicationId** 라, 오늘 근태가 없으면 전날 근태(예: 어제 자동 노쇼)가
///   오늘 행의 상태가 됐고(있으면 조회 순서에 따라 덮였다), 오늘 행에 한 노쇼 취소·리셋·시간 조정이
///   **다른 날 근태**에 적용됐다(DEV 실측).
///
///   규칙
///   · 그 날([kstDay]) KST 근무일 근태가 있으면 언제나 그것이다(조회 순서와 무관).
///   · 전날 근태는 **하루짜리(단기) 지원서**에만, 그 날 근태가 없을 때 쓴다 — 자정 넘는 야간 단기의
///     전날 근태를 명단에 포함하던 기존 동작(야간 단기)을 유지한다.
///   · 여러 날을 같은 applicationId 로 쓰는 지원서([multiDayAppIds] · 장기)는 그 날 근태만 쓴다.
///   · 명단 밖 지원서의 근태와 그 밖의 날짜는 버린다.
Map<String, AttendanceModel> selectRosterDayAttendance({
  required Iterable<AttendanceModel> attendances,
  required Set<String> rosterAppIds,
  required Set<String> multiDayAppIds,
  required DateTime kstDay,
}) {
  final day = FormatHelper.toKstDate(kstDay);
  final dayKey = FormatHelper.toKstDateKey(day);
  final prevKey = FormatHelper.toKstDateKey(day.subtract(const Duration(days: 1)));
  final exact = <String, AttendanceModel>{};
  final prev = <String, AttendanceModel>{};
  for (final a in attendances) {
    if (!rosterAppIds.contains(a.applicationId)) continue;
    final k = FormatHelper.toKstDateKey(a.workDate);
    if (k == dayKey) {
      exact[a.applicationId] = a;
    } else if (k == prevKey && !multiDayAppIds.contains(a.applicationId)) {
      prev[a.applicationId] = a;
    }
  }
  return {...prev, ...exact};
}
