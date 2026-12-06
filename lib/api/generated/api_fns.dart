// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../api_fn.dart';

/// 앱이 부르는 서버 함수 전부(223). 창구 밖에서 이름 문자열을 쓰지 않는다.
abstract final class ApiFns {
  /// 쓰기 · 30초
  static const ApiFn callableAcceptConfirmedReassignment = ApiFn('callableAcceptConfirmedReassignment', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30, invalidates: ['callableGetMyConfirmedReassignmentProposals', 'callableGetMyApplications', 'getMyContracts']);
  /// 쓰기 · 60초
  static const ApiFn callableAcceptTOInvitation = ApiFn('callableAcceptTOInvitation', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableAcknowledgeApplicationPolicy = ApiFn('callableAcknowledgeApplicationPolicy', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableApplyToTO = ApiFn('callableApplyToTO', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableApproveApplicationForReview = ApiFn('callableApproveApplicationForReview', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableApproveScheduleChangeRequest = ApiFn('callableApproveScheduleChangeRequest', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callableCancelConfirmedApplication = ApiFn('callableCancelConfirmedApplication', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableCancelConfirmedReassignment = ApiFn('callableCancelConfirmedReassignment', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 30초
  static const ApiFn callableCancelScheduleChangeRequest = ApiFn('callableCancelScheduleChangeRequest', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableCancelTOInvitation = ApiFn('callableCancelTOInvitation', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableConfirmApplication = ApiFn('callableConfirmApplication', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableCreateScheduleChangeRequest = ApiFn('callableCreateScheduleChangeRequest', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 20초
  static const ApiFn callableDeclineConfirmedReassignment = ApiFn('callableDeclineConfirmedReassignment', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 20, invalidates: ['callableGetMyConfirmedReassignmentProposals']);
  /// 쓰기 · 60초
  static const ApiFn callableDeclineTOInvitation = ApiFn('callableDeclineTOInvitation', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableExpireApplications = ApiFn('callableExpireApplications', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 20초
  static const ApiFn callableGetApplicantDocumentReview = ApiFn('callableGetApplicantDocumentReview', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 20초
  static const ApiFn callableGetApplicantDocumentUrl = ApiFn('callableGetApplicantDocumentUrl', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 60초 · 묶음 경유
  static const ApiFn callableGetApplicationsByBiz = ApiFn('callableGetApplicationsByBiz', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 60, bundle: ApiBundle.bundle);
  /// 읽기 · 60초
  static const ApiFn callableGetAvailableWorkers = ApiFn('callableGetAvailableWorkers', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 20초
  static const ApiFn callableGetConfirmedReassignmentProposalsByBiz = ApiFn('callableGetConfirmedReassignmentProposalsByBiz', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 30초 · 묶음 경유
  static const ApiFn callableGetMyApplications = ApiFn('callableGetMyApplications', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.bundle);
  /// 읽기 · 20초 · 묶음 경유
  static const ApiFn callableGetMyConfirmedReassignmentProposals = ApiFn('callableGetMyConfirmedReassignmentProposals', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 20, bundle: ApiBundle.bundle);
  /// 읽기 · 30초
  static const ApiFn callableGetMyScheduleChanges = ApiFn('callableGetMyScheduleChanges', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초
  static const ApiFn callableGetPendingApplicationsForReview = ApiFn('callableGetPendingApplicationsForReview', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초
  static const ApiFn callableGetScheduleChangeRequests = ApiFn('callableGetScheduleChangeRequests', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초
  static const ApiFn callableGetScheduleChangeRequestsForDate = ApiFn('callableGetScheduleChangeRequestsForDate', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초 · 묶음 경유
  static const ApiFn callableGetUnsentApplicationsByBiz = ApiFn('callableGetUnsentApplicationsByBiz', domain: ApiDomain.application, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.bundle);
  /// 쓰기 · 60초
  static const ApiFn callableInviteWorker = ApiFn('callableInviteWorker', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableOfferAlternativeWork = ApiFn('callableOfferAlternativeWork', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callableProposeConfirmedReassignment = ApiFn('callableProposeConfirmedReassignment', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableRejectApplication = ApiFn('callableRejectApplication', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableRespondToReconfirm = ApiFn('callableRespondToReconfirm', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableReviewApplicantDocument = ApiFn('callableReviewApplicantDocument', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 30초
  static const ApiFn callableSetAvailability = ApiFn('callableSetAvailability', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableSetInviteRegions = ApiFn('callableSetInviteRegions', domain: ApiDomain.application, kind: ApiKind.write, timeoutSec: 30);
  /// 읽기 · 60초
  static const ApiFn callableAdminHasAttendanceRecord = ApiFn('callableAdminHasAttendanceRecord', domain: ApiDomain.attendance, kind: ApiKind.read, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableBatchAdjustAttendanceTime = ApiFn('callableBatchAdjustAttendanceTime', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableBatchAdminConfirm = ApiFn('callableBatchAdminConfirm', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableBatchCancelNoShow = ApiFn('callableBatchCancelNoShow', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableBatchCheckIn = ApiFn('callableBatchCheckIn', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableBatchCheckOut = ApiFn('callableBatchCheckOut', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableBatchResetAttendance = ApiFn('callableBatchResetAttendance', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableBatchSetNoShow = ApiFn('callableBatchSetNoShow', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableCheckIn = ApiFn('callableCheckIn', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 30, invalidates: ['getMyMonthlyAttendances']);
  /// 쓰기 · 30초
  static const ApiFn callableCheckOut = ApiFn('callableCheckOut', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 30, invalidates: ['getMyMonthlyAttendances']);
  /// 쓰기 · 60초
  static const ApiFn callableConfirmAttendancePolicy = ApiFn('callableConfirmAttendancePolicy', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 30초 · 묶음 경유
  static const ApiFn callableGetAdminAttendances = ApiFn('callableGetAdminAttendances', domain: ApiDomain.attendance, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.bundle);
  /// 읽기 · 60초
  static const ApiFn callableGetAttendanceForClosing = ApiFn('callableGetAttendanceForClosing', domain: ApiDomain.attendance, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 30초 · 묶음 경유
  static const ApiFn callableGetDayStaffingDetail = ApiFn('callableGetDayStaffingDetail', domain: ApiDomain.attendance, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.bundle);
  /// 읽기 · 60초
  static const ApiFn callableGetStaffingReadiness = ApiFn('callableGetStaffingReadiness', domain: ApiDomain.attendance, kind: ApiKind.read, timeoutSec: 60);
  /// 쓰기 · 540초
  static const ApiFn callableMigrateNoShowLedger = ApiFn('callableMigrateNoShowLedger', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 540);
  /// 쓰기 · 60초
  static const ApiFn callableReleaseManualRestriction = ApiFn('callableReleaseManualRestriction', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callableReleaseNoshowSeat = ApiFn('callableReleaseNoshowSeat', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 10초
  static const ApiFn callableReportLate = ApiFn('callableReportLate', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 10);
  /// 쓰기 · 60초
  static const ApiFn callableResetPenalty = ApiFn('callableResetPenalty', domain: ApiDomain.attendance, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 10초
  static const ApiFn callableWorkerHasAttendanceRecord = ApiFn('callableWorkerHasAttendanceRecord', domain: ApiDomain.attendance, kind: ApiKind.read, timeoutSec: 10);
  /// 읽기 · 15초 · 묶음 경유
  static const ApiFn getMyMonthlyAttendances = ApiFn('getMyMonthlyAttendances', domain: ApiDomain.attendance, kind: ApiKind.read, timeoutSec: 15, bundle: ApiBundle.bundle);
  /// 쓰기 · 15초
  static const ApiFn callableAbortForeignRegistration = ApiFn('callableAbortForeignRegistration', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 20초
  static const ApiFn callableAuthKakao = ApiFn('callableAuthKakao', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 30초
  static const ApiFn callableCompleteSignup = ApiFn('callableCompleteSignup', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 20초
  static const ApiFn callableDeletionReauthStart = ApiFn('callableDeletionReauthStart', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 읽기 · 60초
  static const ApiFn callableFindUsername = ApiFn('callableFindUsername', domain: ApiDomain.auth, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 15초
  static const ApiFn callableGetEffectiveLegalTerms = ApiFn('callableGetEffectiveLegalTerms', domain: ApiDomain.auth, kind: ApiKind.read, timeoutSec: 15);
  /// 읽기 · 15초
  static const ApiFn callableGetLegalReadiness = ApiFn('callableGetLegalReadiness', domain: ApiDomain.auth, kind: ApiKind.read, timeoutSec: 15);
  /// 쓰기 · 60초
  static const ApiFn callableGiveApplicationDocumentConsent = ApiFn('callableGiveApplicationDocumentConsent', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callablePublishLegalRevision = ApiFn('callablePublishLegalRevision', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 15초
  static const ApiFn callableRecordTermsConsent = ApiFn('callableRecordTermsConsent', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 15초
  static const ApiFn callableResetPasswordWithOtp = ApiFn('callableResetPasswordWithOtp', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 15초
  static const ApiFn callableSendOtpForPasswordReset = ApiFn('callableSendOtpForPasswordReset', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 20초
  static const ApiFn callableSignupFinalizeAuth = ApiFn('callableSignupFinalizeAuth', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableSignupSessionCancel = ApiFn('callableSignupSessionCancel', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableSignupSessionConsent = ApiFn('callableSignupSessionConsent', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 읽기 · 20초
  static const ApiFn callableSignupSessionGet = ApiFn('callableSignupSessionGet', domain: ApiDomain.auth, kind: ApiKind.read, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableSignupSessionPrepareCertification = ApiFn('callableSignupSessionPrepareCertification', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableSignupSessionSetPurpose = ApiFn('callableSignupSessionSetPurpose', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableSignupSessionStartAddRole = ApiFn('callableSignupSessionStartAddRole', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 10초
  static const ApiFn revokeUserSession = ApiFn('revokeUserSession', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 10);
  /// 쓰기 · 20초
  static const ApiFn verifyPassAuth = ApiFn('verifyPassAuth', domain: ApiDomain.auth, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableAcceptInvitation = ApiFn('callableAcceptInvitation', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 310초
  static const ApiFn callableArchiveOwnBusiness = ApiFn('callableArchiveOwnBusiness', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 310);
  /// 쓰기 · 60초
  static const ApiFn callableBlacklistUser = ApiFn('callableBlacklistUser', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 15초
  static const ApiFn callableCheckPendingInvitation = ApiFn('callableCheckPendingInvitation', domain: ApiDomain.business, kind: ApiKind.read, timeoutSec: 15);
  /// 쓰기 · 60초
  static const ApiFn callableDeleteBusinessImage = ApiFn('callableDeleteBusinessImage', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 30초
  static const ApiFn callableGetAllBusinesses = ApiFn('callableGetAllBusinesses', domain: ApiDomain.business, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초
  static const ApiFn callableGetBusinessAdmins = ApiFn('callableGetBusinessAdmins', domain: ApiDomain.business, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 15초
  static const ApiFn callableGetBusinessLicenseSignedUrl = ApiFn('callableGetBusinessLicenseSignedUrl', domain: ApiDomain.business, kind: ApiKind.read, timeoutSec: 15);
  /// 읽기 · 15초 · 묶음 경유
  static const ApiFn callableGetMyBusiness = ApiFn('callableGetMyBusiness', domain: ApiDomain.business, kind: ApiKind.read, timeoutSec: 15, bundle: ApiBundle.bundle);
  /// 읽기 · 30초
  static const ApiFn callableGetOwnerInfosByIds = ApiFn('callableGetOwnerInfosByIds', domain: ApiDomain.business, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 15초
  static const ApiFn callableGetSentPendingInvitations = ApiFn('callableGetSentPendingInvitations', domain: ApiDomain.business, kind: ApiKind.read, timeoutSec: 15);
  /// 쓰기 · 15초
  static const ApiFn callableLeaveAsSubAdmin = ApiFn('callableLeaveAsSubAdmin', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 60초
  static const ApiFn callableManageBusiness = ApiFn('callableManageBusiness', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRecheckBusinessApproval = ApiFn('callableRecheckBusinessApproval', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRegisterBusinessLicense = ApiFn('callableRegisterBusinessLicense', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 15초
  static const ApiFn callableRemoveMember = ApiFn('callableRemoveMember', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 15초
  static const ApiFn callableSetAdminTOLimit = ApiFn('callableSetAdminTOLimit', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 60초
  static const ApiFn callableUnblacklistUser = ApiFn('callableUnblacklistUser', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableUploadBusinessImage = ApiFn('callableUploadBusinessImage', domain: ApiDomain.business, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableAcceptRenewalProposal = ApiFn('callableAcceptRenewalProposal', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableApproveResignation = ApiFn('callableApproveResignation', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableApproveTermination = ApiFn('callableApproveTermination', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableCancelResignRequest = ApiFn('callableCancelResignRequest', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableCancelTermination = ApiFn('callableCancelTermination', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableCreateRenewalProposal = ApiFn('callableCreateRenewalProposal', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableDeclineRenewalProposal = ApiFn('callableDeclineRenewalProposal', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableFinalizeEmployerSignature = ApiFn('callableFinalizeEmployerSignature', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableFinalizeWorkerSignature = ApiFn('callableFinalizeWorkerSignature', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60, invalidates: ['getMyContracts', 'callableGetMyApplications']);
  /// 읽기 · 20초
  static const ApiFn callableGetContractPdfSignedUrl = ApiFn('callableGetContractPdfSignedUrl', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 20초
  static const ApiFn callableGetContractSignatureUrl = ApiFn('callableGetContractSignatureUrl', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 20초 · 묶음 경유
  static const ApiFn callableGetContractsByBiz = ApiFn('callableGetContractsByBiz', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 20, bundle: ApiBundle.bundle);
  /// 읽기 · 60초
  static const ApiFn callableGetEmployerSealReadiness = ApiFn('callableGetEmployerSealReadiness', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetHistoricalContractById = ApiFn('callableGetHistoricalContractById', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetHistoricalContracts = ApiFn('callableGetHistoricalContracts', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 30초
  static const ApiFn callableGetMyRenewalProposals = ApiFn('callableGetMyRenewalProposals', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초
  static const ApiFn callableGetRenewalProposalsByBiz = ApiFn('callableGetRenewalProposalsByBiz', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableRejectResignation = ApiFn('callableRejectResignation', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRejectTermination = ApiFn('callableRejectTermination', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRequestResignation = ApiFn('callableRequestResignation', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRequestTermination = ApiFn('callableRequestTermination', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRetryVoidFailedApplications = ApiFn('callableRetryVoidFailedApplications', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableSaveSeal = ApiFn('callableSaveSeal', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableSaveUserSignature = ApiFn('callableSaveUserSignature', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableVoidApplicationContracts = ApiFn('callableVoidApplicationContracts', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableVoidContractWithApplications = ApiFn('callableVoidContractWithApplications', domain: ApiDomain.contract, kind: ApiKind.write, timeoutSec: 30);
  /// 읽기 · 20초 · 묶음 경유
  static const ApiFn getMyContracts = ApiFn('getMyContracts', domain: ApiDomain.contract, kind: ApiKind.read, timeoutSec: 20, bundle: ApiBundle.bundle);
  /// 읽기 · 60초 · 묶음 허브 내부
  static const ApiFn callableGetAdminHomeBundle = ApiFn('callableGetAdminHomeBundle', domain: ApiDomain.home, kind: ApiKind.read, timeoutSec: 60, bundle: ApiBundle.hub);
  /// 읽기 · 60초
  static const ApiFn callableGetAdminHomeSummary = ApiFn('callableGetAdminHomeSummary', domain: ApiDomain.home, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초 · 묶음 허브 내부
  static const ApiFn callableGetReadBundle = ApiFn('callableGetReadBundle', domain: ApiDomain.home, kind: ApiKind.read, timeoutSec: 60, bundle: ApiBundle.hub);
  /// 읽기 · 90초
  static const ApiFn callableGetUnclosedActionQueue = ApiFn('callableGetUnclosedActionQueue', domain: ApiDomain.home, kind: ApiKind.read, timeoutSec: 90);
  /// 읽기 · 30초 · 묶음 허브 내부
  static const ApiFn callableGetWorkerHomeBundle = ApiFn('callableGetWorkerHomeBundle', domain: ApiDomain.home, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.hub);
  /// 읽기 · 10초
  static const ApiFn getServerTime = ApiFn('getServerTime', domain: ApiDomain.home, kind: ApiKind.read, timeoutSec: 10);
  /// 쓰기 · 10초
  static const ApiFn callableRegisterFcmToken = ApiFn('callableRegisterFcmToken', domain: ApiDomain.notification, kind: ApiKind.write, timeoutSec: 10);
  /// 쓰기 · 10초
  static const ApiFn callableUnregisterFcmToken = ApiFn('callableUnregisterFcmToken', domain: ApiDomain.notification, kind: ApiKind.write, timeoutSec: 10);
  /// 쓰기 · 10초
  static const ApiFn createNotification = ApiFn('createNotification', domain: ApiDomain.notification, kind: ApiKind.write, timeoutSec: 10);
  /// 쓰기 · 60초
  static const ApiFn callableCloseSlots = ApiFn('callableCloseSlots', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableCloseTOManually = ApiFn('callableCloseTOManually', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 120초
  static const ApiFn callableCreateFlexSlots = ApiFn('callableCreateFlexSlots', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 120);
  /// 쓰기 · 60초
  static const ApiFn callableCreateTO = ApiFn('callableCreateTO', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableDeleteSlots = ApiFn('callableDeleteSlots', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callableDeleteTO = ApiFn('callableDeleteTO', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 20);
  /// 읽기 · 30초 · 묶음 경유
  static const ApiFn callableGetAdminTOs = ApiFn('callableGetAdminTOs', domain: ApiDomain.posting, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.bundle);
  /// 읽기 · 15초 · 묶음 경유
  static const ApiFn callableGetPostingQuotaSummary = ApiFn('callableGetPostingQuotaSummary', domain: ApiDomain.posting, kind: ApiKind.read, timeoutSec: 15, bundle: ApiBundle.bundle);
  /// 읽기 · 20초
  static const ApiFn callableGetPublishedTOs = ApiFn('callableGetPublishedTOs', domain: ApiDomain.posting, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 20초 · 묶음 경유
  static const ApiFn callableGetPublishedTOsPaged = ApiFn('callableGetPublishedTOsPaged', domain: ApiDomain.posting, kind: ApiKind.read, timeoutSec: 20, bundle: ApiBundle.bundle);
  /// 읽기 · 30초
  static const ApiFn callableGetTOsByBiz = ApiFn('callableGetTOsByBiz', domain: ApiDomain.posting, kind: ApiKind.read, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableIncrementSlotPending = ApiFn('callableIncrementSlotPending', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callablePublishTO = ApiFn('callablePublishTO', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 60초
  static const ApiFn callableRecalculateTOStats = ApiFn('callableRecalculateTOStats', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableReopenSlots = ApiFn('callableReopenSlots', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableUpdateSlotWorkDetails = ApiFn('callableUpdateSlotWorkDetails', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callableUpdateTO = ApiFn('callableUpdateTO', domain: ApiDomain.posting, kind: ApiKind.write, timeoutSec: 20);
  /// 읽기 · 30초 · 묶음 전용(개별 대체 없음 · 실패 시 앱 직접 읽기)
  static const ApiFn flexSlotsView = ApiFn('flexSlotsView', domain: ApiDomain.posting, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.only);
  /// 읽기 · 30초 · 묶음 전용(개별 대체 없음 · 실패 시 앱 직접 읽기)
  static const ApiFn workTypesView = ApiFn('workTypesView', domain: ApiDomain.posting, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.only);
  /// 쓰기 · 60초
  static const ApiFn callableBeginIdDocumentSubmission = ApiFn('callableBeginIdDocumentSubmission', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 15초
  static const ApiFn callableCheckIdCardAccess = ApiFn('callableCheckIdCardAccess', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 15);
  /// 쓰기 · 20초
  static const ApiFn callableCheckIdCardAccessBatch = ApiFn('callableCheckIdCardAccessBatch', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableCleanupApplicationData = ApiFn('callableCleanupApplicationData', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableCreateIdCardAccessRequest = ApiFn('callableCreateIdCardAccessRequest', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 120초
  static const ApiFn callableDeleteAccountApplications = ApiFn('callableDeleteAccountApplications', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 120);
  /// 쓰기 · 300초
  static const ApiFn callableDeleteAccountFinal = ApiFn('callableDeleteAccountFinal', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 300);
  /// 쓰기 · 120초
  static const ApiFn callableDeleteAccountPreData = ApiFn('callableDeleteAccountPreData', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 120);
  /// 쓰기 · 60초
  static const ApiFn callableDeleteIdCard = ApiFn('callableDeleteIdCard', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableDiscardIdCardUpload = ApiFn('callableDiscardIdCardUpload', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 20초
  static const ApiFn callableGetAccountDeletionRecoveryState = ApiFn('callableGetAccountDeletionRecoveryState', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 30초
  static const ApiFn callableGetAllUsers = ApiFn('callableGetAllUsers', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 60초
  static const ApiFn callableGetIdCardSignedUrl = ApiFn('callableGetIdCardSignedUrl', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetMyDocumentCorrections = ApiFn('callableGetMyDocumentCorrections', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 30초
  static const ApiFn callableGetMyIdCardRequests = ApiFn('callableGetMyIdCardRequests', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 15초
  static const ApiFn callableGetMyIdCardRequestsAsAdmin = ApiFn('callableGetMyIdCardRequestsAsAdmin', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 15);
  /// 읽기 · 15초
  static const ApiFn callableGetUserByPhone = ApiFn('callableGetUserByPhone', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 15);
  /// 읽기 · 30초 · 묶음 경유
  static const ApiFn callableGetUsersBatch = ApiFn('callableGetUsersBatch', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.bundle);
  /// 읽기 · 120초
  static const ApiFn callableGetWithdrawBlockers = ApiFn('callableGetWithdrawBlockers', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 120);
  /// 읽기 · 60초
  static const ApiFn callableGetWorkerBasicProfile = ApiFn('callableGetWorkerBasicProfile', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 60);
  /// 쓰기 · 15초
  static const ApiFn callableMarkIdCardVerified = ApiFn('callableMarkIdCardVerified', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 15);
  /// 쓰기 · 60초
  static const ApiFn callableMigrateUserWorkHours = ApiFn('callableMigrateUserWorkHours', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 20초
  static const ApiFn callableRegisterForeignIdDocument = ApiFn('callableRegisterForeignIdDocument', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 20초
  static const ApiFn callableRequestDocumentCorrection = ApiFn('callableRequestDocumentCorrection', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 20);
  /// 쓰기 · 15초
  static const ApiFn callableRespondIdCardAccessRequest = ApiFn('callableRespondIdCardAccessRequest', domain: ApiDomain.profile, kind: ApiKind.write, timeoutSec: 15);
  /// 읽기 · 60초 · 묶음 전용(개별 대체 callableCheckIdCardAccessBatch)
  static const ApiFn idCardAccessBatchView = ApiFn('idCardAccessBatchView', domain: ApiDomain.profile, kind: ApiKind.read, timeoutSec: 60, bundle: ApiBundle.only, individualFn: 'callableCheckIdCardAccessBatch');
  /// 읽기 · 20초
  static const ApiFn callableGetMonthlyReviewStatsByBiz = ApiFn('callableGetMonthlyReviewStatsByBiz', domain: ApiDomain.stats, kind: ApiKind.read, timeoutSec: 20);
  /// 읽기 · 60초
  static const ApiFn callableGetMonthlyReviewsByBiz = ApiFn('callableGetMonthlyReviewsByBiz', domain: ApiDomain.stats, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 30초
  static const ApiFn callableGetMonthlyReviewsForUser = ApiFn('callableGetMonthlyReviewsForUser', domain: ApiDomain.stats, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 60초
  static const ApiFn callableGetReviewRequestsByBiz = ApiFn('callableGetReviewRequestsByBiz', domain: ApiDomain.stats, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 15초
  static const ApiFn callableGetReviewsForUser = ApiFn('callableGetReviewsForUser', domain: ApiDomain.stats, kind: ApiKind.read, timeoutSec: 15);
  /// 읽기 · 30초
  static const ApiFn callableGetWorkerReviewSummary = ApiFn('callableGetWorkerReviewSummary', domain: ApiDomain.stats, kind: ApiKind.read, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableAdminDirectInterimSettlement = ApiFn('callableAdminDirectInterimSettlement', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableApproveInterimSettlement = ApiFn('callableApproveInterimSettlement', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableApprovePaymentChangeRequest = ApiFn('callableApprovePaymentChangeRequest', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableCalculateAndConfirmWage = ApiFn('callableCalculateAndConfirmWage', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableCancelApprovedInterimSettlement = ApiFn('callableCancelApprovedInterimSettlement', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableCancelFinalConfirmation = ApiFn('callableCancelFinalConfirmation', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableCancelTransfer = ApiFn('callableCancelTransfer', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableConfirmFinalWage = ApiFn('callableConfirmFinalWage', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableDeleteBankInfo = ApiFn('callableDeleteBankInfo', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetBankbookSignedUrl = ApiFn('callableGetBankbookSignedUrl', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 30초
  static const ApiFn callableGetInterimSettlements = ApiFn('callableGetInterimSettlements', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초
  static const ApiFn callableGetMyInterimSettlements = ApiFn('callableGetMyInterimSettlements', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 30초
  static const ApiFn callableGetPaymentChangeRequests = ApiFn('callableGetPaymentChangeRequests', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 30);
  /// 읽기 · 60초
  static const ApiFn callableGetPayrollBankbookUrl = ApiFn('callableGetPayrollBankbookUrl', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초 · 묶음 경유
  static const ApiFn callableGetPayrollMonthLedgerCounts = ApiFn('callableGetPayrollMonthLedgerCounts', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60, bundle: ApiBundle.bundle);
  /// 읽기 · 60초
  static const ApiFn callableGetPayrollReadinessBatch = ApiFn('callableGetPayrollReadinessBatch', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 30초 · 묶음 경유
  static const ApiFn callableGetPayrollSummaries = ApiFn('callableGetPayrollSummaries', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 30, bundle: ApiBundle.bundle);
  /// 읽기 · 60초
  static const ApiFn callableGetTaxIdentityIdCardUrl = ApiFn('callableGetTaxIdentityIdCardUrl', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetTaxIdentityNumber = ApiFn('callableGetTaxIdentityNumber', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetTaxIdentityReview = ApiFn('callableGetTaxIdentityReview', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetTaxIdentityStatus = ApiFn('callableGetTaxIdentityStatus', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 읽기 · 60초
  static const ApiFn callableGetWorkerPayrollAccount = ApiFn('callableGetWorkerPayrollAccount', domain: ApiDomain.wage, kind: ApiKind.read, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableMarkBankbookVerified = ApiFn('callableMarkBankbookVerified', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableMarkTransferredBatch = ApiFn('callableMarkTransferredBatch', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableProcessInterimSettlement = ApiFn('callableProcessInterimSettlement', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRecoverForeignTaxIdentity = ApiFn('callableRecoverForeignTaxIdentity', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRefreshWagePaymentSnapshot = ApiFn('callableRefreshWagePaymentSnapshot', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableRegisterTaxIdentity = ApiFn('callableRegisterTaxIdentity', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 30초
  static const ApiFn callableRejectInterimSettlement = ApiFn('callableRejectInterimSettlement', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableRejectPaymentChangeRequest = ApiFn('callableRejectPaymentChangeRequest', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableRepairPayrollSummaries = ApiFn('callableRepairPayrollSummaries', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 30초
  static const ApiFn callableRequestInterimSettlement = ApiFn('callableRequestInterimSettlement', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 30);
  /// 쓰기 · 60초
  static const ApiFn callableReviewPayrollBankDocument = ApiFn('callableReviewPayrollBankDocument', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableReviewTaxIdentity = ApiFn('callableReviewTaxIdentity', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableSetMinimumWages = ApiFn('callableSetMinimumWages', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableUpdateBankAccount = ApiFn('callableUpdateBankAccount', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableUpdateTaxIdentity = ApiFn('callableUpdateTaxIdentity', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableUpdateWageDetail = ApiFn('callableUpdateWageDetail', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);
  /// 쓰기 · 60초
  static const ApiFn callableWageCancel = ApiFn('callableWageCancel', domain: ApiDomain.wage, kind: ApiKind.write, timeoutSec: 60);

  static const List<ApiFn> all = [
    callableAcceptConfirmedReassignment,
    callableAcceptTOInvitation,
    callableAcknowledgeApplicationPolicy,
    callableApplyToTO,
    callableApproveApplicationForReview,
    callableApproveScheduleChangeRequest,
    callableCancelConfirmedApplication,
    callableCancelConfirmedReassignment,
    callableCancelScheduleChangeRequest,
    callableCancelTOInvitation,
    callableConfirmApplication,
    callableCreateScheduleChangeRequest,
    callableDeclineConfirmedReassignment,
    callableDeclineTOInvitation,
    callableExpireApplications,
    callableGetApplicantDocumentReview,
    callableGetApplicantDocumentUrl,
    callableGetApplicationsByBiz,
    callableGetAvailableWorkers,
    callableGetConfirmedReassignmentProposalsByBiz,
    callableGetMyApplications,
    callableGetMyConfirmedReassignmentProposals,
    callableGetMyScheduleChanges,
    callableGetPendingApplicationsForReview,
    callableGetScheduleChangeRequests,
    callableGetScheduleChangeRequestsForDate,
    callableGetUnsentApplicationsByBiz,
    callableInviteWorker,
    callableOfferAlternativeWork,
    callableProposeConfirmedReassignment,
    callableRejectApplication,
    callableRespondToReconfirm,
    callableReviewApplicantDocument,
    callableSetAvailability,
    callableSetInviteRegions,
    callableAdminHasAttendanceRecord,
    callableBatchAdjustAttendanceTime,
    callableBatchAdminConfirm,
    callableBatchCancelNoShow,
    callableBatchCheckIn,
    callableBatchCheckOut,
    callableBatchResetAttendance,
    callableBatchSetNoShow,
    callableCheckIn,
    callableCheckOut,
    callableConfirmAttendancePolicy,
    callableGetAdminAttendances,
    callableGetAttendanceForClosing,
    callableGetDayStaffingDetail,
    callableGetStaffingReadiness,
    callableMigrateNoShowLedger,
    callableReleaseManualRestriction,
    callableReleaseNoshowSeat,
    callableReportLate,
    callableResetPenalty,
    callableWorkerHasAttendanceRecord,
    getMyMonthlyAttendances,
    callableAbortForeignRegistration,
    callableAuthKakao,
    callableCompleteSignup,
    callableDeletionReauthStart,
    callableFindUsername,
    callableGetEffectiveLegalTerms,
    callableGetLegalReadiness,
    callableGiveApplicationDocumentConsent,
    callablePublishLegalRevision,
    callableRecordTermsConsent,
    callableResetPasswordWithOtp,
    callableSendOtpForPasswordReset,
    callableSignupFinalizeAuth,
    callableSignupSessionCancel,
    callableSignupSessionConsent,
    callableSignupSessionGet,
    callableSignupSessionPrepareCertification,
    callableSignupSessionSetPurpose,
    callableSignupSessionStartAddRole,
    revokeUserSession,
    verifyPassAuth,
    callableAcceptInvitation,
    callableArchiveOwnBusiness,
    callableBlacklistUser,
    callableCheckPendingInvitation,
    callableDeleteBusinessImage,
    callableGetAllBusinesses,
    callableGetBusinessAdmins,
    callableGetBusinessLicenseSignedUrl,
    callableGetMyBusiness,
    callableGetOwnerInfosByIds,
    callableGetSentPendingInvitations,
    callableLeaveAsSubAdmin,
    callableManageBusiness,
    callableRecheckBusinessApproval,
    callableRegisterBusinessLicense,
    callableRemoveMember,
    callableSetAdminTOLimit,
    callableUnblacklistUser,
    callableUploadBusinessImage,
    callableAcceptRenewalProposal,
    callableApproveResignation,
    callableApproveTermination,
    callableCancelResignRequest,
    callableCancelTermination,
    callableCreateRenewalProposal,
    callableDeclineRenewalProposal,
    callableFinalizeEmployerSignature,
    callableFinalizeWorkerSignature,
    callableGetContractPdfSignedUrl,
    callableGetContractSignatureUrl,
    callableGetContractsByBiz,
    callableGetEmployerSealReadiness,
    callableGetHistoricalContractById,
    callableGetHistoricalContracts,
    callableGetMyRenewalProposals,
    callableGetRenewalProposalsByBiz,
    callableRejectResignation,
    callableRejectTermination,
    callableRequestResignation,
    callableRequestTermination,
    callableRetryVoidFailedApplications,
    callableSaveSeal,
    callableSaveUserSignature,
    callableVoidApplicationContracts,
    callableVoidContractWithApplications,
    getMyContracts,
    callableGetAdminHomeBundle,
    callableGetAdminHomeSummary,
    callableGetReadBundle,
    callableGetUnclosedActionQueue,
    callableGetWorkerHomeBundle,
    getServerTime,
    callableRegisterFcmToken,
    callableUnregisterFcmToken,
    createNotification,
    callableCloseSlots,
    callableCloseTOManually,
    callableCreateFlexSlots,
    callableCreateTO,
    callableDeleteSlots,
    callableDeleteTO,
    callableGetAdminTOs,
    callableGetPostingQuotaSummary,
    callableGetPublishedTOs,
    callableGetPublishedTOsPaged,
    callableGetTOsByBiz,
    callableIncrementSlotPending,
    callablePublishTO,
    callableRecalculateTOStats,
    callableReopenSlots,
    callableUpdateSlotWorkDetails,
    callableUpdateTO,
    flexSlotsView,
    workTypesView,
    callableBeginIdDocumentSubmission,
    callableCheckIdCardAccess,
    callableCheckIdCardAccessBatch,
    callableCleanupApplicationData,
    callableCreateIdCardAccessRequest,
    callableDeleteAccountApplications,
    callableDeleteAccountFinal,
    callableDeleteAccountPreData,
    callableDeleteIdCard,
    callableDiscardIdCardUpload,
    callableGetAccountDeletionRecoveryState,
    callableGetAllUsers,
    callableGetIdCardSignedUrl,
    callableGetMyDocumentCorrections,
    callableGetMyIdCardRequests,
    callableGetMyIdCardRequestsAsAdmin,
    callableGetUserByPhone,
    callableGetUsersBatch,
    callableGetWithdrawBlockers,
    callableGetWorkerBasicProfile,
    callableMarkIdCardVerified,
    callableMigrateUserWorkHours,
    callableRegisterForeignIdDocument,
    callableRequestDocumentCorrection,
    callableRespondIdCardAccessRequest,
    idCardAccessBatchView,
    callableGetMonthlyReviewStatsByBiz,
    callableGetMonthlyReviewsByBiz,
    callableGetMonthlyReviewsForUser,
    callableGetReviewRequestsByBiz,
    callableGetReviewsForUser,
    callableGetWorkerReviewSummary,
    callableAdminDirectInterimSettlement,
    callableApproveInterimSettlement,
    callableApprovePaymentChangeRequest,
    callableCalculateAndConfirmWage,
    callableCancelApprovedInterimSettlement,
    callableCancelFinalConfirmation,
    callableCancelTransfer,
    callableConfirmFinalWage,
    callableDeleteBankInfo,
    callableGetBankbookSignedUrl,
    callableGetInterimSettlements,
    callableGetMyInterimSettlements,
    callableGetPaymentChangeRequests,
    callableGetPayrollBankbookUrl,
    callableGetPayrollMonthLedgerCounts,
    callableGetPayrollReadinessBatch,
    callableGetPayrollSummaries,
    callableGetTaxIdentityIdCardUrl,
    callableGetTaxIdentityNumber,
    callableGetTaxIdentityReview,
    callableGetTaxIdentityStatus,
    callableGetWorkerPayrollAccount,
    callableMarkBankbookVerified,
    callableMarkTransferredBatch,
    callableProcessInterimSettlement,
    callableRecoverForeignTaxIdentity,
    callableRefreshWagePaymentSnapshot,
    callableRegisterTaxIdentity,
    callableRejectInterimSettlement,
    callableRejectPaymentChangeRequest,
    callableRepairPayrollSummaries,
    callableRequestInterimSettlement,
    callableReviewPayrollBankDocument,
    callableReviewTaxIdentity,
    callableSetMinimumWages,
    callableUpdateBankAccount,
    callableUpdateTaxIdentity,
    callableUpdateWageDetail,
    callableWageCancel,
  ];
}
