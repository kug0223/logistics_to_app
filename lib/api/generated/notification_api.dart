// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 notification — 서버 함수 3.
class NotificationApi {
  const NotificationApi(this._t);
  final ApiTransport _t;

  /// `callableRegisterFcmToken` · 쓰기 · 10초
  Future<Map<String, dynamic>> registerFcmToken([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRegisterFcmToken, data, timeout: options.timeout);

  /// `callableUnregisterFcmToken` · 쓰기 · 10초
  Future<Map<String, dynamic>> unregisterFcmToken([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUnregisterFcmToken, data, timeout: options.timeout);

  /// `createNotification` · 쓰기 · 10초
  Future<Map<String, dynamic>> createNotification([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.createNotification, data, timeout: options.timeout);
}
