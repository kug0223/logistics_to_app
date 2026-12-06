// [12-05 일용 8일 규칙 · 대표 결정] 공제 방식 안내 문구와 하루 공제 상한 — 앱 안 한 곳.
//   명세: records/reports/WAGE_D8_carry_spec_2026-12-05.md §5
//   서버 계산 기준: functions/src/wage/deduction_carry.ts (SRV_DEFAULT_DAILY_DEDUCTION_CAP · 첫 달 규칙 · 이월)
//   공고 작성(사업주) · 공고 상세/지원 전(근로자) · 급여 확정 확인창(사업주)이 모두 여기서 읽는다.
import 'insurance_rate_model.dart';
import '../../presentation/money_format.dart';

class DeductionPolicy {
  DeductionPolicy._();

  /// 하루 공제 상한 기본값(원) — 서버 SRV_DEFAULT_DAILY_DEDUCTION_CAP 와 같은 값(시험으로 고정).
  static const int defaultDailyDeductionCap = 60000;

  static String get _cap => Money.won(defaultDailyDeductionCap);

  /// 사업주 — 공고 작성·공제 방식 선택 설명.
  static String? employerGuide(String type) => type == InsuranceRateModel.typeDailyAuto8
      ? '같은 달 8일째 근무부터 국민연금·건강보험을 공제하고, 8일째 급여에서 1~7일분을 함께 공제해요. '
          '이 사업장에서 처음 일하는 달은 1일 시작이 아니면 고용보험·소득세만 공제해요. '
          '하루 공제는 최대 $_cap이고, 넘는 금액은 다음 근무 급여에서 공제해요.'
      : null;

  /// 근로자 — 공고 상세·지원 전 안내.
  static String? workerGuide(String type) => type == InsuranceRateModel.typeDailyAuto8
      ? '한 달에 8일 이상 일하면 8일째부터 국민연금·건강보험이 공제돼요(8일째에 1~7일분 함께). '
          '처음 일하는 달(1일 시작 제외)은 고용보험·소득세만 공제돼요. '
          '하루 공제는 최대 $_cap이고 남은 금액은 다음 근무에서 공제돼요.'
      : null;

  /// 사업주 — 8일째 소급 확인창 아래 안내(미리보기와 실제 확정의 차이).
  static String get day8ConfirmNote =>
      '이 사업장 첫 달(1일 시작 제외)이면 소급하지 않고 고용보험·소득세만 공제해요. '
      '하루 공제는 최대 $_cap이고 넘는 금액은 다음 근무로 넘어가요. 실제 금액은 확정 뒤 급여 상세에서 확인해 주세요.';

  /// 미리보기 실수령 — 하루 상한을 적용한 값(이월·첫 달 판정은 서버가 한다).
  static int previewNetWithCap({required int gross, required int totalDue}) {
    final g = gross < 0 ? 0 : gross;
    final limit = g < defaultDailyDeductionCap ? g : defaultDailyDeductionCap;
    return g - (totalDue > limit ? limit : totalDue);
  }
}
