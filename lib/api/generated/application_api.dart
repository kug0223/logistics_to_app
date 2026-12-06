// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../../services/read_bundle_hub.dart';
import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 application — 서버 함수 35.
class ApplicationApi {
  const ApplicationApi(this._t);
  final ApiTransport _t;

  /// `callableAcceptConfirmedReassignment` · 쓰기 · 60초
  Future<Map<String, dynamic>> acceptConfirmedReassignment([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAcceptConfirmedReassignment, data, timeout: options.timeout);

  /// `callableAcceptTOInvitation` · 쓰기 · 60초
  Future<Map<String, dynamic>> acceptTOInvitation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAcceptTOInvitation, data, timeout: options.timeout);

  /// `callableAcknowledgeApplicationPolicy` · 쓰기 · 60초
  Future<Map<String, dynamic>> acknowledgeApplicationPolicy([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAcknowledgeApplicationPolicy, data, timeout: options.timeout);

  /// `callableApplyToTO` · 쓰기 · 60초
  Future<Map<String, dynamic>> applyToTO([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableApplyToTO, data, timeout: options.timeout);

  /// `callableApproveApplicationForReview` · 쓰기 · 60초
  Future<Map<String, dynamic>> approveApplicationForReview([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableApproveApplicationForReview, data, timeout: options.timeout);

  /// `callableApproveScheduleChangeRequest` · 쓰기 · 60초
  Future<Map<String, dynamic>> approveScheduleChangeRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableApproveScheduleChangeRequest, data, timeout: options.timeout);

  /// `callableCancelConfirmedApplication` · 쓰기 · 60초
  Future<Map<String, dynamic>> cancelConfirmedApplication([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelConfirmedApplication, data, timeout: options.timeout);

  /// `callableCancelConfirmedReassignment` · 쓰기 · 60초
  Future<Map<String, dynamic>> cancelConfirmedReassignment([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelConfirmedReassignment, data, timeout: options.timeout);

  /// `callableCancelScheduleChangeRequest` · 쓰기 · 60초
  Future<Map<String, dynamic>> cancelScheduleChangeRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelScheduleChangeRequest, data, timeout: options.timeout);

  /// `callableCancelTOInvitation` · 쓰기 · 60초
  Future<Map<String, dynamic>> cancelTOInvitation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCancelTOInvitation, data, timeout: options.timeout);

  /// `callableConfirmApplication` · 쓰기 · 60초
  Future<Map<String, dynamic>> confirmApplication([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableConfirmApplication, data, timeout: options.timeout);

  /// `callableCreateScheduleChangeRequest` · 쓰기 · 60초
  Future<Map<String, dynamic>> createScheduleChangeRequest([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCreateScheduleChangeRequest, data, timeout: options.timeout);

  /// `callableDeclineConfirmedReassignment` · 쓰기 · 60초
  Future<Map<String, dynamic>> declineConfirmedReassignment([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeclineConfirmedReassignment, data, timeout: options.timeout);

  /// `callableDeclineTOInvitation` · 쓰기 · 60초
  Future<Map<String, dynamic>> declineTOInvitation([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableDeclineTOInvitation, data, timeout: options.timeout);

  /// `callableExpireApplications` · 쓰기 · 60초
  Future<Map<String, dynamic>> expireApplications([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableExpireApplications, data, timeout: options.timeout);

  /// `callableGetApplicantDocumentReview` · 읽기 · 20초
  Future<Map<String, dynamic>> getApplicantDocumentReview([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetApplicantDocumentReview, data, timeout: options.timeout);

  /// `callableGetApplicantDocumentUrl` · 읽기 · 20초
  Future<Map<String, dynamic>> getApplicantDocumentUrl([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetApplicantDocumentUrl, data, timeout: options.timeout);

  /// `callableGetApplicationsByBiz` · 읽기 · 60초 · 묶음 경유
  Future<Map<String, dynamic>> getApplicationsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetApplicationsByBiz, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetApplicationsByBiz` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getApplicationsByBizItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetApplicationsByBiz.name, data);

  /// `callableGetAvailableWorkers` · 읽기 · 60초
  Future<Map<String, dynamic>> getAvailableWorkers([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAvailableWorkers, data, timeout: options.timeout);

  /// `callableGetConfirmedReassignmentProposalsByBiz` · 읽기 · 20초
  Future<Map<String, dynamic>> getConfirmedReassignmentProposalsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetConfirmedReassignmentProposalsByBiz, data, timeout: options.timeout);

  /// `callableGetMyApplications` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getMyApplications([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyApplications, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetMyApplications` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getMyApplicationsItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetMyApplications.name, data);

  /// `callableGetMyConfirmedReassignmentProposals` · 읽기 · 20초 · 묶음 경유
  Future<Map<String, dynamic>> getMyConfirmedReassignmentProposals([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyConfirmedReassignmentProposals, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetMyConfirmedReassignmentProposals` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getMyConfirmedReassignmentProposalsItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetMyConfirmedReassignmentProposals.name, data);

  /// `callableGetMyScheduleChanges` · 읽기 · 30초
  Future<Map<String, dynamic>> getMyScheduleChanges([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetMyScheduleChanges, data, timeout: options.timeout);

  /// `callableGetPendingApplicationsForReview` · 읽기 · 30초
  Future<Map<String, dynamic>> getPendingApplicationsForReview([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetPendingApplicationsForReview, data, timeout: options.timeout);

  /// `callableGetScheduleChangeRequests` · 읽기 · 30초
  Future<Map<String, dynamic>> getScheduleChangeRequests([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetScheduleChangeRequests, data, timeout: options.timeout);

  /// `callableGetScheduleChangeRequestsForDate` · 읽기 · 30초
  Future<Map<String, dynamic>> getScheduleChangeRequestsForDate([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetScheduleChangeRequestsForDate, data, timeout: options.timeout);

  /// `callableGetUnsentApplicationsByBiz` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getUnsentApplicationsByBiz([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetUnsentApplicationsByBiz, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetUnsentApplicationsByBiz` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getUnsentApplicationsByBizItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetUnsentApplicationsByBiz.name, data);

  /// `callableInviteWorker` · 쓰기 · 60초
  Future<Map<String, dynamic>> inviteWorker([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableInviteWorker, data, timeout: options.timeout);

  /// `callableOfferAlternativeWork` · 쓰기 · 60초
  Future<Map<String, dynamic>> offerAlternativeWork([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableOfferAlternativeWork, data, timeout: options.timeout);

  /// `callableProposeConfirmedReassignment` · 쓰기 · 60초
  Future<Map<String, dynamic>> proposeConfirmedReassignment([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableProposeConfirmedReassignment, data, timeout: options.timeout);

  /// `callableRejectApplication` · 쓰기 · 60초
  Future<Map<String, dynamic>> rejectApplication([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRejectApplication, data, timeout: options.timeout);

  /// `callableRespondToReconfirm` · 쓰기 · 60초
  Future<Map<String, dynamic>> respondToReconfirm([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableRespondToReconfirm, data, timeout: options.timeout);

  /// `callableReviewApplicantDocument` · 쓰기 · 60초
  Future<Map<String, dynamic>> reviewApplicantDocument([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableReviewApplicantDocument, data, timeout: options.timeout);

  /// `callableSetAvailability` · 쓰기 · 60초
  Future<Map<String, dynamic>> setAvailability([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSetAvailability, data, timeout: options.timeout);

  /// `callableSetInviteRegions` · 쓰기 · 60초
  Future<Map<String, dynamic>> setInviteRegions([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableSetInviteRegions, data, timeout: options.timeout);
}
