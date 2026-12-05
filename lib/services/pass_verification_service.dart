import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
// iamport_flutter 0.10.21 API 구조:
//   - IamportCertification.certification() static 메서드 없음
//   - IamportCertification은 StatelessWidget — Navigator.push로 표시
//   - callback 파라미터는 Map<String, String> (IamportResponse 클래스 없음)
//     { 'success': 'true'|'false', 'imp_uid': '...', 'error_msg': '...' }
import 'package:iamport_flutter/Iamport_certification.dart';
import 'package:iamport_flutter/model/certification_data.dart';
import 'package:iamport_flutter/model/url_data.dart';
import '../utils/navigation_key.dart';

/// [ALFIT-AUTH-KAKAO-ONBOARDING.1] KG 인증창(WebView) 한 번의 결과 — 서버 확인 전 단계.
///
///   가입 마법사는 '취소 / 실패 / 서버 확인 중 / 완료' 를 구분해 보여야 한다. 그래서 창 결과와
///   서버 확인(verifyPassAuth)을 나눈다. 이 값만으로 본인확인이 끝났다고 말하지 않는다.
enum PassLaunchStatus { canceled, failed, returned, unavailable }

class PassLaunchOutcome {
  const PassLaunchOutcome._(this.status, {this.impUid, this.errorMessage});
  const PassLaunchOutcome.canceled() : this._(PassLaunchStatus.canceled);
  const PassLaunchOutcome.failed([String? message])
      : this._(PassLaunchStatus.failed, errorMessage: message);
  const PassLaunchOutcome.returned(String impUid)
      : this._(PassLaunchStatus.returned, impUid: impUid);
  const PassLaunchOutcome.unavailable() : this._(PassLaunchStatus.unavailable);

  final PassLaunchStatus status;
  final String? impUid;
  final String? errorMessage;
}

/// PASS 본인인증 서비스 — PortOne(포트원) V1 SDK 기반
///
/// 흐름:
///   launchCertification(requestId)
///     → IamportCertification 위젯을 Navigator에 fullscreen push
///     → KG이니시스 통합인증 V1 WebView 표시
///     → 사용자 인증 완료 → callback(`Map<String, String>`) 호출 → pop
///     → PassLaunchOutcome(imp_uid) 반환 — 서버 확인(verifyPassAuth signup · account_deletion)은 호출자가 한다
///
class PassVerificationService {

  /// PortOne V1 고객사 식별코드 (포트원 콘솔 > 식별코드·API Keys > V1 API)
  static const _portoneUserCode = 'imp73242783';

  /// KG이니시스 본인인증 PG 코드
  /// 테스트: 'inicis_unified.MIIiasTest'
  /// 실연동: 계약 후 발급받은 MID로 교체 (예: 'inicis_unified.실제MID')
  ///
  /// [판정280 C280-01] 닫힌 옛 본인인증 안내(옛 목적 register · reauth · resetPassword = 서버 LEGACY_*_CLOSED).
  ///   [L1 · 12-04] 옛 목적으로 KG 창을 여는 authenticate() 와 그 결과 소비(finalizeRegistration ·
  ///   finalizePassReauth)는 앱에서 지웠다 — 남은 KG 창은 launchCertification(새 가입 · 탈퇴 재확인)뿐이다.
  static const String legacyPassClosedMessage =
      '이 본인인증 방법은 종료됐어요. 카카오로 시작하거나 고객센터에 문의해 주세요.';

  /// [ALFIT-AUTH-KAKAO-ONBOARDING.1 · X2] 실 MID 는 dart-define `PORTONE_PG_CODE` 로 넣는다(값 미보유 = PENDING).
  ///   없으면 기존 테스트 코드 그대로다.
  static const _pgCode = String.fromEnvironment(
    'PORTONE_PG_CODE',
    defaultValue: 'inicis_unified.MIIiasTest',
  );

  /// [ALFIT-AUTH-KAKAO-ONBOARDING.1 · §2.2/§2.3] KG 인증창만 연다 — merchantUid 는 **서버가 발급한 requestId** 다
  ///   (세션·목적·역할·기한 결합 · B277-02). 서버 확인(verifyPassAuth)은 호출자가 따로 한다.
  ///   [launcher] 는 시험 대역(실제 WebView 없이 결과를 돌려준다).
  static Future<PassLaunchOutcome> launchCertification({
    required String requestId,
    Future<Map<String, String>?> Function(String merchantUid)? launcher,
  }) async {
    // [§3 DEV 모의] 디버그 빌드 + dart-define `PASS_MOCK_SEED` → 창 없이 `mock-imp:{seed}`(서버 AUTH_MOCK_MODE 전용).
    const mockSeed = String.fromEnvironment('PASS_MOCK_SEED');
    if (launcher == null && kDebugMode && mockSeed.isNotEmpty) {
      return const PassLaunchOutcome.returned('mock-imp:$mockSeed');
    }
    Map<String, String>? result;
    if (launcher != null) {
      result = await launcher(requestId);
    } else {
      final navState = navigatorKey.currentState;
      if (navState == null) return const PassLaunchOutcome.unavailable();
      result = await navState.push<Map<String, String>>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (context) => IamportCertification(
            userCode: _portoneUserCode,
            data: CertificationData(
              pg: _pgCode,
              merchantUid: requestId,
              name: '',
              phone: '',
              minAge: 19,
              mRedirectUrl: UrlData.redirectUrl,
            ),
            callback: (Map<String, String> response) {
              navigatorKey.currentState?.pop(response);
            },
          ),
        ),
      );
    }
    if (result == null) return const PassLaunchOutcome.canceled();
    if (result['success'] != 'true') {
      final msg = result['error_msg'];
      debugPrint('[PassAuth] 인증창 실패: error_msg=$msg');
      // PortOne 은 사용자가 창을 닫아도 success=false 로 돌려줄 때가 있다 — 문구로 취소를 가른다.
      if (msg != null && (msg.contains('취소') || msg.toLowerCase().contains('cancel'))) {
        return const PassLaunchOutcome.canceled();
      }
      return PassLaunchOutcome.failed(msg);
    }
    final impUid = result['imp_uid'];
    if (impUid == null || impUid.isEmpty) return const PassLaunchOutcome.failed();
    return PassLaunchOutcome.returned(impUid);
  }
}
