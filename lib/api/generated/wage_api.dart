// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../../services/read_bundle_hub.dart';
import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 wage — 서버 함수 39.
class WageApi {
  const WageApi(this._t);
  final ApiTransport _t;

  /// `callableAdminDirectInterimSettlement` · 쓰기 · 30초
  Future<Map<String, dynamic>> adminDirectInterimSettlement([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAdminDirectInterimSettlement, data, timeout: options.timeout);

  /// `callableApproveInterimSettlement` · 쓰기 · 30초
  Future<Map<String, dynamic>> approveInterimSettlement([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableApproveInterimSettlement, data, timeout: options.timeout);

  /// `callableApprovePaymentChangeRequest` · 쓰기 · 30초
  Future<Map<String, dynamic>> approvePaymentChangeRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableApprovePaymentChangeRequest, data, timeout: options.timeout);

  /// `callableCalculateAndConfirmWage` · 쓰기 · 30초
  Future<Map<String, dynamic>> calculateAndConfirmWage([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCalculateAndConfirmWage, data, timeout: options.timeout);

  /// `callableCancelApprovedInterimSettlement` · 쓰기 · 30초
  Future<Map<String, dynamic>> cancelApprovedInterimSettlement([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelApprovedInterimSettlement, data, timeout: options.timeout);

  /// `callableCancelFinalConfirmation` · 쓰기 · 60초
  Future<Map<String, dynamic>> cancelFinalConfirmation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelFinalConfirmation, data, timeout: options.timeout);

  /// `callableCancelTransfer` · 쓰기 · 30초
  Future<Map<String, dynamic>> cancelTransfer([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelTransfer, data, timeout: options.timeout);

  /// `callableConfirmFinalWage` · 쓰기 · 60초
  Future<Map<String, dynamic>> confirmFinalWage([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableConfirmFinalWage, data, timeout: options.timeout);

  /// `callableDeleteBankInfo` · 쓰기 · 60초
  Future<Map<String, dynamic>> deleteBankInfo([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeleteBankInfo, data, timeout: options.timeout);

  /// `callableGetBankbookSignedUrl` · 읽기 · 60초
  Future<Map<String, dynamic>> getBankbookSignedUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetBankbookSignedUrl, data, timeout: options.timeout);

  /// `callableGetInterimSettlements` · 읽기 · 30초
  Future<Map<String, dynamic>> getInterimSettlements([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetInterimSettlements, data, timeout: options.timeout);

  /// `callableGetMyInterimSettlements` · 읽기 · 30초
  Future<Map<String, dynamic>> getMyInterimSettlements([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyInterimSettlements, data, timeout: options.timeout);

  /// `callableGetPaymentChangeRequests` · 읽기 · 30초
  Future<Map<String, dynamic>> getPaymentChangeRequests([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPaymentChangeRequests, data, timeout: options.timeout);

  /// `callableGetPayrollBankbookUrl` · 읽기 · 60초
  Future<Map<String, dynamic>> getPayrollBankbookUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPayrollBankbookUrl, data, timeout: options.timeout);

  /// `callableGetPayrollMonthLedgerCounts` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getPayrollMonthLedgerCounts([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPayrollMonthLedgerCounts, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetPayrollMonthLedgerCounts` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getPayrollMonthLedgerCountsItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetPayrollMonthLedgerCounts.name, data);

  /// `callableGetPayrollReadinessBatch` · 읽기 · 60초
  Future<Map<String, dynamic>> getPayrollReadinessBatch([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPayrollReadinessBatch, data, timeout: options.timeout);

  /// `callableGetPayrollSummaries` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getPayrollSummaries([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPayrollSummaries, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetPayrollSummaries` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getPayrollSummariesItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetPayrollSummaries.name, data);

  /// `callableGetTaxIdentityIdCardUrl` · 읽기 · 60초
  Future<Map<String, dynamic>> getTaxIdentityIdCardUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetTaxIdentityIdCardUrl, data, timeout: options.timeout);

  /// `callableGetTaxIdentityNumber` · 읽기 · 60초
  Future<Map<String, dynamic>> getTaxIdentityNumber([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetTaxIdentityNumber, data, timeout: options.timeout);

  /// `callableGetTaxIdentityReview` · 읽기 · 60초
  Future<Map<String, dynamic>> getTaxIdentityReview([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetTaxIdentityReview, data, timeout: options.timeout);

  /// `callableGetTaxIdentityStatus` · 읽기 · 60초
  Future<Map<String, dynamic>> getTaxIdentityStatus([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetTaxIdentityStatus, data, timeout: options.timeout);

  /// `callableGetWorkerPayrollAccount` · 읽기 · 60초
  Future<Map<String, dynamic>> getWorkerPayrollAccount([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetWorkerPayrollAccount, data, timeout: options.timeout);

  /// `callableMarkBankbookVerified` · 쓰기 · 60초
  Future<Map<String, dynamic>> markBankbookVerified([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableMarkBankbookVerified, data, timeout: options.timeout);

  /// `callableMarkTransferredBatch` · 쓰기 · 60초
  Future<Map<String, dynamic>> markTransferredBatch([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableMarkTransferredBatch, data, timeout: options.timeout);

  /// `callableProcessInterimSettlement` · 쓰기 · 60초
  Future<Map<String, dynamic>> processInterimSettlement([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableProcessInterimSettlement, data, timeout: options.timeout);

  /// `callableRecoverForeignTaxIdentity` · 쓰기 · 60초
  Future<Map<String, dynamic>> recoverForeignTaxIdentity([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRecoverForeignTaxIdentity, data, timeout: options.timeout);

  /// `callableRefreshWagePaymentSnapshot` · 쓰기 · 60초
  Future<Map<String, dynamic>> refreshWagePaymentSnapshot([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRefreshWagePaymentSnapshot, data, timeout: options.timeout);

  /// `callableRegisterTaxIdentity` · 쓰기 · 60초
  Future<Map<String, dynamic>> registerTaxIdentity([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRegisterTaxIdentity, data, timeout: options.timeout);

  /// `callableRejectInterimSettlement` · 쓰기 · 30초
  Future<Map<String, dynamic>> rejectInterimSettlement([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRejectInterimSettlement, data, timeout: options.timeout);

  /// `callableRejectPaymentChangeRequest` · 쓰기 · 30초
  Future<Map<String, dynamic>> rejectPaymentChangeRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRejectPaymentChangeRequest, data, timeout: options.timeout);

  /// `callableRepairPayrollSummaries` · 쓰기 · 30초
  Future<Map<String, dynamic>> repairPayrollSummaries([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRepairPayrollSummaries, data, timeout: options.timeout);

  /// `callableRequestInterimSettlement` · 쓰기 · 30초
  Future<Map<String, dynamic>> requestInterimSettlement([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRequestInterimSettlement, data, timeout: options.timeout);

  /// `callableReviewPayrollBankDocument` · 쓰기 · 60초
  Future<Map<String, dynamic>> reviewPayrollBankDocument([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableReviewPayrollBankDocument, data, timeout: options.timeout);

  /// `callableReviewTaxIdentity` · 쓰기 · 60초
  Future<Map<String, dynamic>> reviewTaxIdentity([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableReviewTaxIdentity, data, timeout: options.timeout);

  /// `callableSetMinimumWages` · 쓰기 · 60초
  Future<Map<String, dynamic>> setMinimumWages([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSetMinimumWages, data, timeout: options.timeout);

  /// `callableUpdateBankAccount` · 쓰기 · 60초
  Future<Map<String, dynamic>> updateBankAccount([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUpdateBankAccount, data, timeout: options.timeout);

  /// `callableUpdateTaxIdentity` · 쓰기 · 60초
  Future<Map<String, dynamic>> updateTaxIdentity([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUpdateTaxIdentity, data, timeout: options.timeout);

  /// `callableUpdateWageDetail` · 쓰기 · 60초
  Future<Map<String, dynamic>> updateWageDetail([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableUpdateWageDetail, data, timeout: options.timeout);

  /// `callableWageCancel` · 쓰기 · 60초
  Future<Map<String, dynamic>> wageCancel([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableWageCancel, data, timeout: options.timeout);
}
