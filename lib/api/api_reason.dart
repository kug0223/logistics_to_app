// [A4 ERR · 2026-12-03] 서버 사유 코드(HttpsError details.code · 가입 reason) 표 — 앱이 아는 코드는 여기 한 곳.
//
//   · 판정은 코드로만 한다(서버 문구 판별 0). 화면은 문자열을 직접 쓰지 않고 `ApiReason.xxx` 를 쓴다.
//   · 기존 표(ServerRejectCode · SignupCopy.reasonMessage · request_relation_error · posting_readiness_reason ·
//     approve_review_error_message)와 화면 직접 비교에서 모았다(tools 수집 · records a4/reason_codes.tsv).
//     ③에서 그 표들과 화면 비교를 이 상수로 옮긴다 — 시험(test/api/api_reason_test.dart)이 표 밖 코드를 막는다.
//   · [appLocal] = 서버가 보내지 않고 앱 안에서만 만드는 코드(응답 검사 실패 등).
abstract final class ApiReason {
  // ── 가입·로그인·본인확인·탈퇴(SignupCopy.reasonMessage) ──
  static const String accountBlacklisted = 'ACCOUNT_BLACKLISTED';
  static const String accountDeleted = 'ACCOUNT_DELETED';
  /// [12-06 감사7 F7-05] 탈퇴 진행 중(tombstone) 계정의 비허용 callable — 서버 공통 진입 판정(common/callable.ts · details.reason).
  static const String accountDeletionInProgress = 'ACCOUNT_DELETION_IN_PROGRESS';
  static const String accountIncomplete = 'ACCOUNT_INCOMPLETE';
  static const String accountRejected = 'ACCOUNT_REJECTED';
  static const String accountRestricted = 'ACCOUNT_RESTRICTED';
  static const String addRoleIdentityMismatch = 'ADD_ROLE_IDENTITY_MISMATCH';
  static const String authProvisionRetry = 'AUTH_PROVISION_RETRY';
  static const String certAttemptsExceeded = 'CERT_ATTEMPTS_EXCEEDED';
  static const String certExpired = 'CERT_EXPIRED';
  static const String certNotIssued = 'CERT_NOT_ISSUED';
  static const String ciKeyUnavailable = 'CI_KEY_UNAVAILABLE';
  static const String consentRequired = 'CONSENT_REQUIRED';
  static const String deletionReauthNotStarted = 'DELETION_REAUTH_NOT_STARTED';
  static const String deletionReauthRequired = 'DELETION_REAUTH_REQUIRED';
  static const String deletionRecovery = 'DELETION_RECOVERY';
  static const String documentKindMismatch = 'DOCUMENT_KIND_MISMATCH';
  static const String documentKindRequired = 'DOCUMENT_KIND_REQUIRED';
  static const String foreignIdBirthdateMismatch = 'FOREIGN_ID_BIRTHDATE_MISMATCH';
  static const String foreignIdDocumentRequired = 'FOREIGN_ID_DOCUMENT_REQUIRED';
  static const String foreignIdFormat = 'FOREIGN_ID_FORMAT';
  static const String foreignIdGenderMismatch = 'FOREIGN_ID_GENDER_MISMATCH';
  static const String identityMismatch = 'IDENTITY_MISMATCH';
  static const String identityProviderMismatch = 'IDENTITY_PROVIDER_MISMATCH';
  static const String identityRoleDeleting = 'IDENTITY_ROLE_DELETING';
  static const String identityRoleTaken = 'IDENTITY_ROLE_TAKEN';
  static const String impUidBoundElsewhere = 'IMP_UID_BOUND_ELSEWHERE';
  static const String kakaoAppMismatch = 'KAKAO_APP_MISMATCH';
  static const String kakaoNotConfigured = 'KAKAO_NOT_CONFIGURED';
  static const String kakaoTokenInvalid = 'KAKAO_TOKEN_INVALID';
  static const String kakaoUnavailable = 'KAKAO_UNAVAILABLE';
  static const String kgBindingMismatch = 'KG_BINDING_MISMATCH';
  static const String kgCiMissing = 'KG_CI_MISSING';
  static const String kgDataIncomplete = 'KG_DATA_INCOMPLETE';
  static const String kgNotCertified = 'KG_NOT_CERTIFIED';
  static const String legacyAccount = 'LEGACY_ACCOUNT';
  static const String legacyPassFlowClosed = 'LEGACY_PASS_FLOW_CLOSED';
  static const String legacySignupClosed = 'LEGACY_SIGNUP_CLOSED';
  static const String legalRequiredRevisionMismatch = 'LEGAL_REQUIRED_REVISION_MISMATCH';
  static const String linkConflict = 'LINK_CONFLICT';
  static const String mockEvidenceForbidden = 'MOCK_EVIDENCE_FORBIDDEN';
  static const String nationalityAlreadySet = 'NATIONALITY_ALREADY_SET';
  static const String nationalityUnconfirmed = 'NATIONALITY_UNCONFIRMED';
  static const String notProviderAccount = 'NOT_PROVIDER_ACCOUNT';
  static const String noProviderLink = 'NO_PROVIDER_LINK';
  static const String passRequired = 'PASS_REQUIRED';
  static const String passResultStale = 'PASS_RESULT_STALE';
  static const String passRoleMismatch = 'PASS_ROLE_MISMATCH';
  static const String portoneNotConfigured = 'PORTONE_NOT_CONFIGURED';
  static const String portoneUnavailable = 'PORTONE_UNAVAILABLE';
  static const String purposeFixed = 'PURPOSE_FIXED';
  static const String reregisterBlacklisted = 'REREGISTER_BLACKLISTED';
  static const String reregisterCooldown = 'REREGISTER_COOLDOWN';
  static const String roleAddBlocked = 'ROLE_ADD_BLOCKED';
  static const String roleAddRequired = 'ROLE_ADD_REQUIRED';
  static const String roleAlreadyLinked = 'ROLE_ALREADY_LINKED';
  static const String roleInvalid = 'ROLE_INVALID';
  static const String roleNotLinked = 'ROLE_NOT_LINKED';
  static const String roleSelectionRequired = 'ROLE_SELECTION_REQUIRED';
  static const String sessionExpired = 'SESSION_EXPIRED';
  static const String sessionInvalid = 'SESSION_INVALID';
  static const String sessionResponseInvalid = 'SESSION_RESPONSE_INVALID';
  static const String sessionState = 'SESSION_STATE';
  static const String signupRequired = 'SIGNUP_REQUIRED';
  static const String subjectIdentityMismatch = 'SUBJECT_IDENTITY_MISMATCH';
  static const String termsUnavailable = 'TERMS_UNAVAILABLE';
  static const String termsVersionStale = 'TERMS_VERSION_STALE';
  static const String underAge = 'UNDER_AGE';

  // ── 공고 등록 준비 ──
  static const String applicationPolicyNotAcknowledged = 'APPLICATION_POLICY_NOT_ACKNOWLEDGED';
  static const String attendancePolicyNotConfirmed = 'ATTENDANCE_POLICY_NOT_CONFIRMED';
  static const String businessLicenseNotReady = 'BUSINESS_LICENSE_NOT_READY';
  static const String businessNotApproved = 'BUSINESS_NOT_APPROVED';
  static const String noActiveWorkType = 'NO_ACTIVE_WORK_TYPE';
  static const String noAttendancePolicy = 'NO_ATTENDANCE_POLICY';
  static const String noContractTemplate = 'NO_CONTRACT_TEMPLATE';
  static const String noEmployerSeal = 'NO_EMPLOYER_SEAL';

  // ── 관리자 처리 거절(ServerRejectCode) ──
  static const String applicationMismatch = 'APPLICATION_MISMATCH';
  static const String checkinEntryConflict = 'CHECKIN_ENTRY_CONFLICT';
  static const String contractScanTruncated = 'CONTRACT_SCAN_TRUNCATED';
  static const String grantApplicationInactive = 'GRANT_APPLICATION_INACTIVE';
  static const String invalidCalendarDate = 'INVALID_CALENDAR_DATE';
  static const String legacyAutoGrant = 'LEGACY_AUTO_GRANT';
  static const String manualGrantExpired = 'MANUAL_GRANT_EXPIRED';
  static const String notCurrentMember = 'NOT_CURRENT_MEMBER';
  static const String overlapCheckIncomplete = 'OVERLAP_CHECK_INCOMPLETE';
  static const String postingPeriodEnded = 'POSTING_PERIOD_ENDED';
  static const String requiredCountInvalid = 'REQUIRED_COUNT_INVALID';
  static const String tooManyDates = 'TOO_MANY_DATES';
  static const String toFieldNotAllowed = 'TO_FIELD_NOT_ALLOWED';
  static const String wageFieldMissing = 'WAGE_FIELD_MISSING';
  static const String wageTypeChanged = 'WAGE_TYPE_CHANGED';
  static const String wageValueInvalid = 'WAGE_VALUE_INVALID';

  // ── 변경 요청 승인·거절 ──
  static const String pcrRelationMismatch = 'PCR_RELATION_MISMATCH';
  static const String scrRelationMismatch = 'SCR_RELATION_MISMATCH';
  static const String scrTypeInvalid = 'SCR_TYPE_INVALID';

  // ── 화면 직접 비교(③ 이전 대상) ──
  static const String archiveBlocked = 'ARCHIVE_BLOCKED';
  static const String archivePreviewChanged = 'ARCHIVE_PREVIEW_CHANGED';
  static const String bankWindowClosed = 'BANK_WINDOW_CLOSED';
  static const String contractNotVoided = 'CONTRACT_NOT_VOIDED';
  static const String fcmSessionInvalid = 'FCM_SESSION_INVALID';
  static const String idCardEmpty = 'ID_CARD_EMPTY';
  static const String legacyCountDatesMismatch = 'LEGACY_COUNT_DATES_MISMATCH';
  static const String legacyRecentWithoutDates = 'LEGACY_RECENT_WITHOUT_DATES';
  static const String legacyResetDatesRemain = 'LEGACY_RESET_DATES_REMAIN';
  static const String legacySlotsExist = 'LEGACY_SLOTS_EXIST';
  static const String migrationEqualityFailed = 'MIGRATION_EQUALITY_FAILED';
  static const String pendingChanged = 'PENDING_CHANGED';
  static const String permissionRevokedMidway = 'PERMISSION_REVOKED_MIDWAY';
  static const String relationAfterCheck = 'RELATION_AFTER_CHECK';
  static const String slotsIncomplete = 'SLOTS_INCOMPLETE';
  static const String slotsUnverified = 'SLOTS_UNVERIFIED';
  static const String wageChanged = 'WAGE_CHANGED';
  /// [R6 J19] 급여 정정 산식 불일치 — 세전 ≠ 항목 합(callableUpdateWageDetail).
  static const String wageTotalMismatch = 'WAGE_TOTAL_MISMATCH';
  /// [R6 J19] 급여 정정 산식 불일치 — 실수령 ≠ 세전 − 공제(callableUpdateWageDetail).
  static const String wageNetMismatch = 'WAGE_NET_MISMATCH';
  /// [12-06] 급여 확정 — 이미 처리된 급여(대기 아님 · 응답을 못 받고 다시 누른 경우)(callableCalculateAndConfirmWage).
  static const String wageAlreadyProcessed = 'WAGE_ALREADY_PROCESSED';
  /// [12-06] 지원 — 새 약관 미동의(callableApplyToTO 문구 앞 꼬리표 · 화면은 꼬리표를 떼고 보인다).
  static const String legalReconsentRequired = 'LEGAL_RECONSENT_REQUIRED';
  /// [12-06 감사2] 중간정산 요청 — 고른 근무일을 승인된 다른 중간정산이 잡고 있음(callableRequestInterimSettlement · 요청 0).
  static const String interimAlreadyLocked = 'INTERIM_ALREADY_LOCKED';

  /// 앱이 아는 사유 코드 전부.
  static const Set<String> all = {
    accountBlacklisted,
    accountDeleted,
    accountIncomplete,
    accountRejected,
    accountRestricted,
    accountDeletionInProgress,
    addRoleIdentityMismatch,
    applicationMismatch,
    applicationPolicyNotAcknowledged,
    archiveBlocked,
    archivePreviewChanged,
    attendancePolicyNotConfirmed,
    authProvisionRetry,
    bankWindowClosed,
    businessLicenseNotReady,
    businessNotApproved,
    certAttemptsExceeded,
    certExpired,
    certNotIssued,
    checkinEntryConflict,
    ciKeyUnavailable,
    consentRequired,
    contractNotVoided,
    contractScanTruncated,
    deletionReauthNotStarted,
    deletionReauthRequired,
    deletionRecovery,
    documentKindMismatch,
    documentKindRequired,
    fcmSessionInvalid,
    foreignIdBirthdateMismatch,
    foreignIdDocumentRequired,
    foreignIdFormat,
    foreignIdGenderMismatch,
    grantApplicationInactive,
    identityMismatch,
    identityProviderMismatch,
    identityRoleDeleting,
    identityRoleTaken,
    idCardEmpty,
    impUidBoundElsewhere,
    invalidCalendarDate,
    kakaoAppMismatch,
    kakaoNotConfigured,
    kakaoTokenInvalid,
    kakaoUnavailable,
    kgBindingMismatch,
    kgCiMissing,
    kgDataIncomplete,
    kgNotCertified,
    legacyAccount,
    legacyAutoGrant,
    legacyCountDatesMismatch,
    legacyPassFlowClosed,
    legacyRecentWithoutDates,
    legacyResetDatesRemain,
    legacySignupClosed,
    legacySlotsExist,
    legalRequiredRevisionMismatch,
    linkConflict,
    manualGrantExpired,
    migrationEqualityFailed,
    mockEvidenceForbidden,
    nationalityAlreadySet,
    nationalityUnconfirmed,
    notCurrentMember,
    notProviderAccount,
    noActiveWorkType,
    noAttendancePolicy,
    noContractTemplate,
    noEmployerSeal,
    noProviderLink,
    overlapCheckIncomplete,
    passRequired,
    passResultStale,
    passRoleMismatch,
    pcrRelationMismatch,
    pendingChanged,
    permissionRevokedMidway,
    portoneNotConfigured,
    portoneUnavailable,
    postingPeriodEnded,
    purposeFixed,
    relationAfterCheck,
    requiredCountInvalid,
    reregisterBlacklisted,
    reregisterCooldown,
    roleAddBlocked,
    roleAddRequired,
    roleAlreadyLinked,
    roleInvalid,
    roleNotLinked,
    roleSelectionRequired,
    scrRelationMismatch,
    scrTypeInvalid,
    sessionExpired,
    sessionInvalid,
    sessionResponseInvalid,
    sessionState,
    signupRequired,
    slotsIncomplete,
    slotsUnverified,
    subjectIdentityMismatch,
    termsUnavailable,
    termsVersionStale,
    tooManyDates,
    toFieldNotAllowed,
    underAge,
    wageChanged,
    wageTotalMismatch,
    wageNetMismatch,
    wageAlreadyProcessed,
    legalReconsentRequired,
    interimAlreadyLocked,
    wageFieldMissing,
    wageTypeChanged,
    wageValueInvalid,
  };

  /// 앱 안에서 만드는 코드(서버가 보내지 않는 것이 정상).
  static const Set<String> appLocal = {
    sessionResponseInvalid,
  };

  /// 앱이 비교하지만 서버(functions/src)가 보내지 않는 코드 — 죽은 분기이거나 서버 이름과 어긋남.
  ///   [R6 J19] 급여 정정의 옛 사유 5개를 서버 이름(WAGE_TOTAL_MISMATCH·WAGE_NET_MISMATCH)으로 맞추고 죽은 분기를 지워 비었다. 늘리기 금지.
  static const Set<String> notEmittedByServer = {};
}
