// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 home — 서버 함수 3.
class HomeApi {
  const HomeApi(this._t);
  final ApiTransport _t;

  /// `callableGetAdminHomeSummary` · 읽기 · 60초
  Future<Map<String, dynamic>> getAdminHomeSummary([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAdminHomeSummary, data, timeout: options.timeout);

  /// `callableGetUnclosedActionQueue` · 읽기 · 90초
  Future<Map<String, dynamic>> getUnclosedActionQueue([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetUnclosedActionQueue, data, timeout: options.timeout);

  /// `getServerTime` · 읽기 · 10초
  Future<Map<String, dynamic>> getServerTime([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.getServerTime, data, timeout: options.timeout);
}
