// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../../services/read_bundle_hub.dart';
import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 contract — 서버 함수 27.
class ContractApi {
  const ContractApi(this._t);
  final ApiTransport _t;

  /// `callableAcceptRenewalProposal` · 쓰기 · 30초
  Future<Map<String, dynamic>> acceptRenewalProposal([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAcceptRenewalProposal, data, timeout: options.timeout);

  /// `callableApproveResignation` · 쓰기 · 60초
  Future<Map<String, dynamic>> approveResignation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableApproveResignation, data, timeout: options.timeout);

  /// `callableApproveTermination` · 쓰기 · 60초
  Future<Map<String, dynamic>> approveTermination([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableApproveTermination, data, timeout: options.timeout);

  /// `callableCancelResignRequest` · 쓰기 · 60초
  Future<Map<String, dynamic>> cancelResignRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelResignRequest, data, timeout: options.timeout);

  /// `callableCancelTermination` · 쓰기 · 60초
  Future<Map<String, dynamic>> cancelTermination([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelTermination, data, timeout: options.timeout);

  /// `callableCreateRenewalProposal` · 쓰기 · 30초
  Future<Map<String, dynamic>> createRenewalProposal([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCreateRenewalProposal, data, timeout: options.timeout);

  /// `callableDeclineRenewalProposal` · 쓰기 · 30초
  Future<Map<String, dynamic>> declineRenewalProposal([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeclineRenewalProposal, data, timeout: options.timeout);

  /// `callableFinalizeEmployerSignature` · 쓰기 · 30초
  Future<Map<String, dynamic>> finalizeEmployerSignature([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableFinalizeEmployerSignature, data, timeout: options.timeout);

  /// `callableFinalizeWorkerSignature` · 쓰기 · 60초
  Future<Map<String, dynamic>> finalizeWorkerSignature([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableFinalizeWorkerSignature, data, timeout: options.timeout);

  /// `callableGetContractPdfSignedUrl` · 읽기 · 20초
  Future<Map<String, dynamic>> getContractPdfSignedUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetContractPdfSignedUrl, data, timeout: options.timeout);

  /// `callableGetContractSignatureUrl` · 읽기 · 20초
  Future<Map<String, dynamic>> getContractSignatureUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetContractSignatureUrl, data, timeout: options.timeout);

  /// `callableGetContractsByBiz` · 읽기 · 20초 · 묶음 경유
  Future<Map<String, dynamic>> getContractsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetContractsByBiz, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetContractsByBiz` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getContractsByBizItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetContractsByBiz.name, data);

  /// `callableGetEmployerSealReadiness` · 읽기 · 60초
  Future<Map<String, dynamic>> getEmployerSealReadiness([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetEmployerSealReadiness, data, timeout: options.timeout);

  /// `callableGetHistoricalContractById` · 읽기 · 60초
  Future<Map<String, dynamic>> getHistoricalContractById([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetHistoricalContractById, data, timeout: options.timeout);

  /// `callableGetHistoricalContracts` · 읽기 · 60초
  Future<Map<String, dynamic>> getHistoricalContracts([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetHistoricalContracts, data, timeout: options.timeout);

  /// `callableGetMyRenewalProposals` · 읽기 · 30초
  Future<Map<String, dynamic>> getMyRenewalProposals([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyRenewalProposals, data, timeout: options.timeout);

  /// `callableGetRenewalProposalsByBiz` · 읽기 · 30초
  Future<Map<String, dynamic>> getRenewalProposalsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetRenewalProposalsByBiz, data, timeout: options.timeout);

  /// `callableRejectResignation` · 쓰기 · 60초
  Future<Map<String, dynamic>> rejectResignation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRejectResignation, data, timeout: options.timeout);

  /// `callableRejectTermination` · 쓰기 · 60초
  Future<Map<String, dynamic>> rejectTermination([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRejectTermination, data, timeout: options.timeout);

  /// `callableRequestResignation` · 쓰기 · 60초
  Future<Map<String, dynamic>> requestResignation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRequestResignation, data, timeout: options.timeout);

  /// `callableRequestTermination` · 쓰기 · 60초
  Future<Map<String, dynamic>> requestTermination([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRequestTermination, data, timeout: options.timeout);

  /// `callableRetryVoidFailedApplications` · 쓰기 · 60초
  Future<Map<String, dynamic>> retryVoidFailedApplications([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRetryVoidFailedApplications, data, timeout: options.timeout);

  /// `callableSaveSeal` · 쓰기 · 60초
  Future<Map<String, dynamic>> saveSeal([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSaveSeal, data, timeout: options.timeout);

  /// `callableSaveUserSignature` · 쓰기 · 60초
  Future<Map<String, dynamic>> saveUserSignature([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSaveUserSignature, data, timeout: options.timeout);

  /// `callableVoidApplicationContracts` · 쓰기 · 60초
  Future<Map<String, dynamic>> voidApplicationContracts([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableVoidApplicationContracts, data, timeout: options.timeout);

  /// `callableVoidContractWithApplications` · 쓰기 · 30초
  Future<Map<String, dynamic>> voidContractWithApplications([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableVoidContractWithApplications, data, timeout: options.timeout);

  /// `getMyContracts` · 읽기 · 20초 · 묶음 경유
  Future<Map<String, dynamic>> getMyContracts([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.getMyContracts, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `getMyContracts` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getMyContractsItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.getMyContracts.name, data);
}
