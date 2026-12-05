// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 stats — 서버 함수 6.
class StatsApi {
  const StatsApi(this._t);
  final ApiTransport _t;

  /// `callableGetMonthlyReviewStatsByBiz` · 읽기 · 20초
  Future<Map<String, dynamic>> getMonthlyReviewStatsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMonthlyReviewStatsByBiz, data, timeout: options.timeout);

  /// `callableGetMonthlyReviewsByBiz` · 읽기 · 60초
  Future<Map<String, dynamic>> getMonthlyReviewsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMonthlyReviewsByBiz, data, timeout: options.timeout);

  /// `callableGetMonthlyReviewsForUser` · 읽기 · 30초
  Future<Map<String, dynamic>> getMonthlyReviewsForUser([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMonthlyReviewsForUser, data, timeout: options.timeout);

  /// `callableGetReviewRequestsByBiz` · 읽기 · 60초
  Future<Map<String, dynamic>> getReviewRequestsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetReviewRequestsByBiz, data, timeout: options.timeout);

  /// `callableGetReviewsForUser` · 읽기 · 15초
  Future<Map<String, dynamic>> getReviewsForUser([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetReviewsForUser, data, timeout: options.timeout);

  /// `callableGetWorkerReviewSummary` · 읽기 · 30초
  Future<Map<String, dynamic>> getWorkerReviewSummary([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetWorkerReviewSummary, data, timeout: options.timeout);
}
