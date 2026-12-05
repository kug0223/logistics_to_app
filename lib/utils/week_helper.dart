import '../models/core/attendance_model.dart';
import '../time/time.dart';

/// 주 단위 계산 유틸리티 (월요일 시작 ~ 일요일 종료)
class WeekHelper {
  /// 해당 날짜가 속한 주의 월요일 KST 근무일 키(`DateTime.utc(y, m, d)`).
  static DateTime weekStart(DateTime date) => Kst.weekStart(date);

  /// 해당 날짜가 속한 주의 일요일 KST 근무일 키.
  static DateTime weekEnd(DateTime date) =>
      weekStart(date).add(const Duration(days: 6));

  /// `주N회` 배지의 **유일한** 산출식 — 화면마다 주간 창·세는 단위를 따로 정하면 같은 사람·같은 날짜에
  ///   다른 수가 나온다(문서 수를 세면 같은 날 출근 문서 여러 건이 하루를 `주4회`로 만든다).
  ///
  ///   세는 규칙: **실제 출근한 KST 달력일의 수.**
  ///     · checkIn 이 있어야 한다(예정이 아니라 실적이다).
  ///     · 결근·노쇼는 근무한 날이 아니다.
  ///     · 같은 날 문서가 여러 건이어도 하루다.
  ///
  ///   [records] 는 한 사람의 주간 출근 기록이다.
  static int workedDayCount(Iterable<AttendanceModel> records) {
    final days = <String>{};
    for (final a in records) {
      if (a.checkIn == null) continue;
      if (a.status == AttendanceModel.statusAbsent) continue;
      if (a.status == AttendanceModel.statusNoShow) continue;
      days.add(Kst.dayKey(a.workDate));
    }
    return days.length;
  }

  /// uid → 주간 근무일 수. 두 화면이 같은 map 을 만든다.
  static Map<String, int> workedDayCounts(
          Map<String, List<AttendanceModel>> byUid) =>
      byUid.map((uid, list) => MapEntry(uid, workedDayCount(list)));
}
