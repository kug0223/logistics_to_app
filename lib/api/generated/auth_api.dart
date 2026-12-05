// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 auth — 서버 함수 21.
class AuthApi {
  const AuthApi(this._t);
  final ApiTransport _t;

  /// `callableAbortForeignRegistration` · 쓰기 · 15초
  Future<Map<String, dynamic>> abortForeignRegistration([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAbortForeignRegistration, data, timeout: options.timeout);

  /// `callableAuthKakao` · 쓰기 · 20초
  Future<Map<String, dynamic>> authKakao([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAuthKakao, data, timeout: options.timeout);

  /// `callableCompleteSignup` · 쓰기 · 30초
  Future<Map<String, dynamic>> completeSignup([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCompleteSignup, data, timeout: options.timeout);

  /// `callableDeletionReauthStart` · 쓰기 · 20초
  Future<Map<String, dynamic>> deletionReauthStart([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeletionReauthStart, data, timeout: options.timeout);

  /// `callableFindUsername` · 읽기 · 60초
  Future<Map<String, dynamic>> findUsername([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableFindUsername, data, timeout: options.timeout);

  /// `callableGetEffectiveLegalTerms` · 읽기 · 15초
  Future<Map<String, dynamic>> getEffectiveLegalTerms([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetEffectiveLegalTerms, data, timeout: options.timeout);

  /// `callableGetLegalReadiness` · 읽기 · 15초
  Future<Map<String, dynamic>> getLegalReadiness([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetLegalReadiness, data, timeout: options.timeout);

  /// `callableGiveApplicationDocumentConsent` · 쓰기 · 60초
  Future<Map<String, dynamic>> giveApplicationDocumentConsent([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGiveApplicationDocumentConsent, data, timeout: options.timeout);

  /// `callablePublishLegalRevision` · 쓰기 · 20초
  Future<Map<String, dynamic>> publishLegalRevision([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callablePublishLegalRevision, data, timeout: options.timeout);

  /// `callableRecordTermsConsent` · 쓰기 · 15초
  Future<Map<String, dynamic>> recordTermsConsent([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRecordTermsConsent, data, timeout: options.timeout);

  /// `callableResetPasswordWithOtp` · 쓰기 · 15초
  Future<Map<String, dynamic>> resetPasswordWithOtp([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableResetPasswordWithOtp, data, timeout: options.timeout);

  /// `callableSendOtpForPasswordReset` · 쓰기 · 15초
  Future<Map<String, dynamic>> sendOtpForPasswordReset([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSendOtpForPasswordReset, data, timeout: options.timeout);

  /// `callableSignupFinalizeAuth` · 쓰기 · 20초
  Future<Map<String, dynamic>> signupFinalizeAuth([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSignupFinalizeAuth, data, timeout: options.timeout);

  /// `callableSignupSessionCancel` · 쓰기 · 20초
  Future<Map<String, dynamic>> signupSessionCancel([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSignupSessionCancel, data, timeout: options.timeout);

  /// `callableSignupSessionConsent` · 쓰기 · 20초
  Future<Map<String, dynamic>> signupSessionConsent([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSignupSessionConsent, data, timeout: options.timeout);

  /// `callableSignupSessionGet` · 읽기 · 20초
  Future<Map<String, dynamic>> signupSessionGet([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSignupSessionGet, data, timeout: options.timeout);

  /// `callableSignupSessionPrepareCertification` · 쓰기 · 20초
  Future<Map<String, dynamic>> signupSessionPrepareCertification([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSignupSessionPrepareCertification, data, timeout: options.timeout);

  /// `callableSignupSessionSetPurpose` · 쓰기 · 20초
  Future<Map<String, dynamic>> signupSessionSetPurpose([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSignupSessionSetPurpose, data, timeout: options.timeout);

  /// `callableSignupSessionStartAddRole` · 쓰기 · 20초
  Future<Map<String, dynamic>> signupSessionStartAddRole([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSignupSessionStartAddRole, data, timeout: options.timeout);

  /// `revokeUserSession` · 쓰기 · 10초
  Future<Map<String, dynamic>> revokeUserSession([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.revokeUserSession, data, timeout: options.timeout);

  /// `verifyPassAuth` · 쓰기 · 20초
  Future<Map<String, dynamic>> verifyPassAuth([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.verifyPassAuth, data, timeout: options.timeout);
}
