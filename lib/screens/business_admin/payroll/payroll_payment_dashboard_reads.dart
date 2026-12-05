import '../../../models/core/business_member_model.dart';
import '../../../services/member_service.dart';

/// 급여 지급 현황 화면의 **진입 권한 읽기 경계**(PB-V7 · R6 C1).
///
/// 화면이 직접 `MemberService().getMemberPermissions` 를 부르던 한 줄을 이 경계로 옮겼다 — 호출·인자·결과는 같다
///   (서브관리자 진입 때 대상 사업장 [businessId] 의 멤버 문서를 한 번 읽는다). 판정(null·manageWage 거부 = 나가기)은
///   화면에 그대로 있다. 시험은 이 경계를 주입해 '진입은 허용 · 머무는 동안 구독이 거부' 같은 사실 조합을 만든다.
class PayrollPaymentDashboardReads {
  const PayrollPaymentDashboardReads({required this.memberPermissions});

  /// 대상 사업장의 내 멤버 권한(문서 없음 = null). 실패는 던진다(화면이 fail-closed 로 나간다).
  final Future<MemberPermissions?> Function(String businessId, String uid) memberPermissions;

  factory PayrollPaymentDashboardReads.of() =>
      PayrollPaymentDashboardReads(memberPermissions: MemberService().getMemberPermissions);
}
