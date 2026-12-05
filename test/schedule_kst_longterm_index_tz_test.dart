// [④b 12-05 TZ] 근로자 내 일정 달력 — 장기 근무 표식도 KST 근무일 칸에 찍힌다.
//
//   근거: Play35 에뮬레이터 시간대 매트릭스(records/work/u304b/refactor/R4b_tz_matrix_1.md · tz/13_pst_sched vs 20_kst_sched).
//   장기 확정 12/3~12/5 가 KST 기기에서는 3일, PST 기기에서는 2일 칸에 별이 찍혔다.
//   [.82] 는 단기만 고쳤고 장기 전개 루프는 KST 자정 시각의 기기 성분으로 키를 만들었다.
//   UTC 로 만든 시각은 호스트 시간대와 무관하게 GMT 기기와 같은 성분을 가지므로 그대로 재현된다.
//   (호스트 TZ 를 바꿔 다시 돌려도 같은 결과여야 한다 — `TZ=PST8 flutter test <이 파일>`.)
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/utils/calendar_helper.dart';

ApplicationModel _long(String id, DateTime start, DateTime end, {List<String>? workDays}) => ApplicationModel(
      id: id,
      toId: 'to_$id',
      uid: 'u1',
      businessId: 'biz1',
      businessName: 'QA',
      toTitle: 'QA',
      status: AppStatus.confirmed,
      applicationType: AppType.longTerm,
      selectedWorkType: 'QA 분류',
      startTime: '10:00',
      endTime: '11:00',
      wage: 12000,
      wageType: 'hourly',
      workDate: start,
      workEndDate: end,
      workDays: workDays ?? const ['월', '화', '수', '목', '금', '토', '일'],
      appliedAt: start.subtract(const Duration(days: 1)),
    );

List<String> _ids(Map<String, List<ApplicationModel>> idx, DateTime civil) =>
    CalendarHelper.getEventsForDayFromIndex(civil, idx).map((a) => a.id).toList();

void main() {
  test('LT-1 KST 12/3~12/5(= UTC 12/2 15:00 ~ 12/4 15:00) 장기 확정 → 3·4·5일 칸 · 2일 칸 없음', () {
    final idx = CalendarHelper.buildDateIndex(
        [_long('a', DateTime.utc(2026, 12, 2, 15), DateTime.utc(2026, 12, 4, 15))], AppStatus.confirmed);
    expect(_ids(idx, DateTime(2026, 12, 2)), isEmpty);
    expect(_ids(idx, DateTime(2026, 12, 3)), ['a']);
    expect(_ids(idx, DateTime(2026, 12, 4)), ['a']);
    expect(_ids(idx, DateTime(2026, 12, 5)), ['a']);
    expect(_ids(idx, DateTime(2026, 12, 6)), isEmpty);
  });

  test('LT-2 요일 지정(목·토)도 KST 요일로 — 12/3(목)·12/5(토)만', () {
    final idx = CalendarHelper.buildDateIndex(
        [_long('b', DateTime.utc(2026, 12, 2, 15), DateTime.utc(2026, 12, 4, 15), workDays: const ['목', '토'])],
        AppStatus.confirmed);
    expect(_ids(idx, DateTime(2026, 12, 3)), ['b']);
    expect(_ids(idx, DateTime(2026, 12, 4)), isEmpty);
    expect(_ids(idx, DateTime(2026, 12, 5)), ['b']);
    expect(_ids(idx, DateTime(2026, 12, 2)), isEmpty);
  });

  test('LT-3 월말 경계 — KST 12/31~1/1 장기는 12/31·1/1 칸(12/30 없음)', () {
    final idx = CalendarHelper.buildDateIndex(
        [_long('c', DateTime.utc(2026, 12, 30, 15), DateTime.utc(2026, 12, 31, 15))], AppStatus.confirmed);
    expect(_ids(idx, DateTime(2026, 12, 30)), isEmpty);
    expect(_ids(idx, DateTime(2026, 12, 31)), ['c']);
    expect(_ids(idx, DateTime(2027, 1, 1)), ['c']);
  });

  test('LT-4 요일 미지정 장기 → 시작일 KST 칸 하나', () {
    final idx = CalendarHelper.buildDateIndex(
        [_long('d', DateTime.utc(2026, 12, 2, 15), DateTime.utc(2026, 12, 4, 15), workDays: const [])],
        AppStatus.confirmed);
    expect(_ids(idx, DateTime(2026, 12, 3)), ['d']);
    expect(_ids(idx, DateTime(2026, 12, 2)), isEmpty);
  });
}
