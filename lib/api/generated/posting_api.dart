// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../../services/read_bundle_hub.dart';
import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 posting — 서버 함수 19.
class PostingApi {
  const PostingApi(this._t);
  final ApiTransport _t;

  /// `callableCloseSlots` · 쓰기 · 60초
  Future<Map<String, dynamic>> closeSlots([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCloseSlots, data, timeout: options.timeout);

  /// `callableCloseTOManually` · 쓰기 · 60초
  Future<Map<String, dynamic>> closeTOManually([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCloseTOManually, data, timeout: options.timeout);

  /// `callableCreateFlexSlots` · 쓰기 · 120초
  Future<Map<String, dynamic>> createFlexSlots([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCreateFlexSlots, data, timeout: options.timeout);

  /// `callableCreateTO` · 쓰기 · 60초
  Future<Map<String, dynamic>> createTO([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCreateTO, data, timeout: options.timeout);

  /// `callableDeleteSlots` · 쓰기 · 60초
  Future<Map<String, dynamic>> deleteSlots([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteSlots, data, timeout: options.timeout);

  /// `callableDeleteTO` · 쓰기 · 20초
  Future<Map<String, dynamic>> deleteTO([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteTO, data, timeout: options.timeout);

  /// `callableGetAdminTOs` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getAdminTOs([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAdminTOs, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetAdminTOs` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getAdminTOsItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetAdminTOs.name, data);

  /// `callableGetPostingQuotaSummary` · 읽기 · 15초 · 묶음 경유
  Future<Map<String, dynamic>> getPostingQuotaSummary([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPostingQuotaSummary, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetPostingQuotaSummary` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getPostingQuotaSummaryItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetPostingQuotaSummary.name, data);

  /// `callableGetPublishedTOs` · 읽기 · 20초
  Future<Map<String, dynamic>> getPublishedTOs([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPublishedTOs, data, timeout: options.timeout);

  /// `callableGetPublishedTOsPaged` · 읽기 · 20초 · 묶음 경유
  Future<Map<String, dynamic>> getPublishedTOsPaged([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPublishedTOsPaged, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetPublishedTOsPaged` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getPublishedTOsPagedItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetPublishedTOsPaged.name, data);

  /// `callableGetTOsByBiz` · 읽기 · 30초
  Future<Map<String, dynamic>> getTOsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetTOsByBiz, data, timeout: options.timeout);

  /// `callableIncrementSlotPending` · 쓰기 · 60초
  Future<Map<String, dynamic>> incrementSlotPending([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableIncrementSlotPending, data, timeout: options.timeout);

  /// `callablePublishTO` · 쓰기 · 20초
  Future<Map<String, dynamic>> publishTO([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callablePublishTO, data, timeout: options.timeout);

  /// `callableRecalculateTOStats` · 쓰기 · 60초
  Future<Map<String, dynamic>> recalculateTOStats([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRecalculateTOStats, data, timeout: options.timeout);

  /// `callableReopenSlots` · 쓰기 · 30초
  Future<Map<String, dynamic>> reopenSlots([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableReopenSlots, data, timeout: options.timeout);

  /// `callableUpdateSlotWorkDetails` · 쓰기 · 60초
  Future<Map<String, dynamic>> updateSlotWorkDetails([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUpdateSlotWorkDetails, data, timeout: options.timeout);

  /// `callableUpdateTO` · 쓰기 · 20초
  Future<Map<String, dynamic>> updateTO([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUpdateTO, data, timeout: options.timeout);

  /// `flexSlotsView` · 읽기 · 30초 · 묶음 전용(개별 대체 없음 · 실패 시 앱 직접 읽기)
  Future<Map<String, dynamic>> flexSlotsView([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.flexSlotsView, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `flexSlotsView` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem flexSlotsViewItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.flexSlotsView.name, data);

  /// `workTypesView` · 읽기 · 30초 · 묶음 전용(개별 대체 없음 · 실패 시 앱 직접 읽기)
  Future<Map<String, dynamic>> workTypesView([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.workTypesView, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `workTypesView` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem workTypesViewItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.workTypesView.name, data);
}
