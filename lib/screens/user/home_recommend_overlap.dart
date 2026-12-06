// 홈 추천 · 날짜칩 — 후보 업무가 내 확정 근무와 겹치는가.
//
// [12-06 C2] 예전에는 추천 화면 두 곳이 'HH:MM → 분'을 따로 계산해 같은 날 시각만 비교했다
//   (주석: "야간 교대는 단순 처리"). 그래서 확정 22:00~06:00 이 있어도 23:00~02:00 업무를 '겹치지 않음'으로
//   추천했고, 전날 밤샘·다음 날 새벽 확정 근무는 보지 않았다.
//   이제 서버 확정 판정과 같은 공용 식(ApplicationModel.overlapDayOffsets · 근무일 D ↔ D+k, k=−1·0·1)을 쓴다.
import '../../models/core/application_model.dart';
import '../../time/time.dart';

class HomeRecommendOverlap {
  const HomeRecommendOverlap._();

  /// 날짜칩 [day] 와 근무일이 하루 이내인 내 확정 근무(전날 야간·다음 날 새벽까지 겹칠 수 있는 것).
  static List<ApplicationModel> confirmedNear(Iterable<ApplicationModel> apps, DateTime day) => apps
      .where((a) => AppStatus.confirmedStatuses.contains(a.status) && Kst.daysBetween(day, a.workDate).abs() <= 1)
      .toList(growable: false);

  /// 근무일 [day] 에 [start]~[end] 로 일하는 후보가 [near] 의 확정 근무와 실제로 겹치는가.
  static bool clashes(DateTime day, List<ApplicationModel> near, String start, String end) => near.any((a) =>
      ApplicationModel.overlapDayOffsets(start, end, a.startTime, a.endTime)
          .contains(Kst.daysBetween(day, a.workDate)));
}
