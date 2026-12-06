// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../../services/read_bundle_hub.dart';
import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 business — 서버 함수 19.
class BusinessApi {
  const BusinessApi(this._t);
  final ApiTransport _t;

  /// `callableAcceptInvitation` · 쓰기 · 20초
  Future<Map<String, dynamic>> acceptInvitation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAcceptInvitation, data, timeout: options.timeout);

  /// `callableArchiveOwnBusiness` · 쓰기 · 310초
  Future<Map<String, dynamic>> archiveOwnBusiness([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableArchiveOwnBusiness, data, timeout: options.timeout);

  /// `callableBlacklistUser` · 쓰기 · 60초
  Future<Map<String, dynamic>> blacklistUser([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBlacklistUser, data, timeout: options.timeout);

  /// `callableCheckPendingInvitation` · 읽기 · 15초
  Future<Map<String, dynamic>> checkPendingInvitation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCheckPendingInvitation, data, timeout: options.timeout);

  /// `callableDeleteBusinessImage` · 쓰기 · 60초
  Future<Map<String, dynamic>> deleteBusinessImage([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteBusinessImage, data, timeout: options.timeout);

  /// `callableGetAllBusinesses` · 읽기 · 30초
  Future<Map<String, dynamic>> getAllBusinesses([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAllBusinesses, data, timeout: options.timeout);

  /// `callableGetBusinessAdmins` · 읽기 · 30초
  Future<Map<String, dynamic>> getBusinessAdmins([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetBusinessAdmins, data, timeout: options.timeout);

  /// `callableGetBusinessLicenseSignedUrl` · 읽기 · 15초
  Future<Map<String, dynamic>> getBusinessLicenseSignedUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetBusinessLicenseSignedUrl, data, timeout: options.timeout);

  /// `callableGetMyBusiness` · 읽기 · 15초 · 묶음 경유
  Future<Map<String, dynamic>> getMyBusiness([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyBusiness, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetMyBusiness` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getMyBusinessItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetMyBusiness.name, data);

  /// `callableGetOwnerInfosByIds` · 읽기 · 30초
  Future<Map<String, dynamic>> getOwnerInfosByIds([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetOwnerInfosByIds, data, timeout: options.timeout);

  /// `callableGetSentPendingInvitations` · 읽기 · 15초
  Future<Map<String, dynamic>> getSentPendingInvitations([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetSentPendingInvitations, data, timeout: options.timeout);

  /// `callableLeaveAsSubAdmin` · 쓰기 · 15초
  Future<Map<String, dynamic>> leaveAsSubAdmin([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableLeaveAsSubAdmin, data, timeout: options.timeout);

  /// `callableManageBusiness` · 쓰기 · 60초
  Future<Map<String, dynamic>> manageBusiness([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableManageBusiness, data, timeout: options.timeout);

  /// `callableRecheckBusinessApproval` · 쓰기 · 60초
  Future<Map<String, dynamic>> recheckBusinessApproval([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRecheckBusinessApproval, data, timeout: options.timeout);

  /// `callableRegisterBusinessLicense` · 쓰기 · 60초
  Future<Map<String, dynamic>> registerBusinessLicense([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRegisterBusinessLicense, data, timeout: options.timeout);

  /// `callableRemoveMember` · 쓰기 · 15초
  Future<Map<String, dynamic>> removeMember([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRemoveMember, data, timeout: options.timeout);

  /// `callableSetAdminTOLimit` · 쓰기 · 15초
  Future<Map<String, dynamic>> setAdminTOLimit([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSetAdminTOLimit, data, timeout: options.timeout);

  /// `callableUnblacklistUser` · 쓰기 · 60초
  Future<Map<String, dynamic>> unblacklistUser([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUnblacklistUser, data, timeout: options.timeout);

  /// `callableUploadBusinessImage` · 쓰기 · 60초
  Future<Map<String, dynamic>> uploadBusinessImage([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUploadBusinessImage, data, timeout: options.timeout);
}
