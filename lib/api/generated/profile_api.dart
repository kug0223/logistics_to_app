// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../../services/read_bundle_hub.dart';
import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 profile — 서버 함수 26.
class ProfileApi {
  const ProfileApi(this._t);
  final ApiTransport _t;

  /// `callableBeginIdDocumentSubmission` · 쓰기 · 60초
  Future<Map<String, dynamic>> beginIdDocumentSubmission([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBeginIdDocumentSubmission, data, timeout: options.timeout);

  /// `callableCheckIdCardAccess` · 읽기 · 15초
  Future<Map<String, dynamic>> checkIdCardAccess([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCheckIdCardAccess, data, timeout: options.timeout);

  /// `callableCheckIdCardAccessBatch` · 쓰기 · 60초
  Future<Map<String, dynamic>> checkIdCardAccessBatch([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCheckIdCardAccessBatch, data, timeout: options.timeout);

  /// `callableCleanupApplicationData` · 쓰기 · 60초
  Future<Map<String, dynamic>> cleanupApplicationData([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCleanupApplicationData, data, timeout: options.timeout);

  /// `callableCreateIdCardAccessRequest` · 쓰기 · 60초
  Future<Map<String, dynamic>> createIdCardAccessRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCreateIdCardAccessRequest, data, timeout: options.timeout);

  /// `callableDeleteAccountApplications` · 쓰기 · 120초
  Future<Map<String, dynamic>> deleteAccountApplications([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteAccountApplications, data, timeout: options.timeout);

  /// `callableDeleteAccountFinal` · 쓰기 · 300초
  Future<Map<String, dynamic>> deleteAccountFinal([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteAccountFinal, data, timeout: options.timeout);

  /// `callableDeleteAccountPreData` · 쓰기 · 120초
  Future<Map<String, dynamic>> deleteAccountPreData([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteAccountPreData, data, timeout: options.timeout);

  /// `callableDeleteIdCard` · 쓰기 · 60초
  Future<Map<String, dynamic>> deleteIdCard([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteIdCard, data, timeout: options.timeout);

  /// `callableDiscardIdCardUpload` · 쓰기 · 60초
  Future<Map<String, dynamic>> discardIdCardUpload([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDiscardIdCardUpload, data, timeout: options.timeout);

  /// `callableGetAccountDeletionRecoveryState` · 읽기 · 20초
  Future<Map<String, dynamic>> getAccountDeletionRecoveryState([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAccountDeletionRecoveryState, data, timeout: options.timeout);

  /// `callableGetAllUsers` · 읽기 · 30초
  Future<Map<String, dynamic>> getAllUsers([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAllUsers, data, timeout: options.timeout);

  /// `callableGetIdCardSignedUrl` · 읽기 · 60초
  Future<Map<String, dynamic>> getIdCardSignedUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetIdCardSignedUrl, data, timeout: options.timeout);

  /// `callableGetMyDocumentCorrections` · 읽기 · 60초
  Future<Map<String, dynamic>> getMyDocumentCorrections([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyDocumentCorrections, data, timeout: options.timeout);

  /// `callableGetMyIdCardRequests` · 읽기 · 30초
  Future<Map<String, dynamic>> getMyIdCardRequests([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyIdCardRequests, data, timeout: options.timeout);

  /// `callableGetMyIdCardRequestsAsAdmin` · 읽기 · 15초
  Future<Map<String, dynamic>> getMyIdCardRequestsAsAdmin([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyIdCardRequestsAsAdmin, data, timeout: options.timeout);

  /// `callableGetUserByPhone` · 읽기 · 15초
  Future<Map<String, dynamic>> getUserByPhone([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetUserByPhone, data, timeout: options.timeout);

  /// `callableGetUsersBatch` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getUsersBatch([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetUsersBatch, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetUsersBatch` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getUsersBatchItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetUsersBatch.name, data);

  /// `callableGetWithdrawBlockers` · 읽기 · 120초
  Future<Map<String, dynamic>> getWithdrawBlockers([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetWithdrawBlockers, data, timeout: options.timeout);

  /// `callableGetWorkerBasicProfile` · 읽기 · 60초
  Future<Map<String, dynamic>> getWorkerBasicProfile([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetWorkerBasicProfile, data, timeout: options.timeout);

  /// `callableMarkIdCardVerified` · 쓰기 · 60초
  Future<Map<String, dynamic>> markIdCardVerified([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableMarkIdCardVerified, data, timeout: options.timeout);

  /// `callableMigrateUserWorkHours` · 쓰기 · 60초
  Future<Map<String, dynamic>> migrateUserWorkHours([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableMigrateUserWorkHours, data, timeout: options.timeout);

  /// `callableRegisterForeignIdDocument` · 쓰기 · 60초
  Future<Map<String, dynamic>> registerForeignIdDocument([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRegisterForeignIdDocument, data, timeout: options.timeout);

  /// `callableRequestDocumentCorrection` · 쓰기 · 60초
  Future<Map<String, dynamic>> requestDocumentCorrection([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRequestDocumentCorrection, data, timeout: options.timeout);

  /// `callableRespondIdCardAccessRequest` · 쓰기 · 60초
  Future<Map<String, dynamic>> respondIdCardAccessRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRespondIdCardAccessRequest, data, timeout: options.timeout);

  /// `idCardAccessBatchView` · 읽기 · 60초 · 묶음 전용(개별 대체 callableCheckIdCardAccessBatch)
  Future<Map<String, dynamic>> idCardAccessBatchView([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.idCardAccessBatchView, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `idCardAccessBatchView` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem idCardAccessBatchViewItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.idCardAccessBatchView.name, data);
}
