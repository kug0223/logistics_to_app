// [A4 ERR · R5 · 2026-12-04] Firebase 오류 코드(HttpsError · Firestore · Storage · Auth 의 `code`) 표 — 앱 한 곳.
//
//   ApiError.kind 는 여러 코드를 묶는다(예: denied = permission-denied · unauthenticated · unauthorized …).
//   화면·서비스가 코드 하나만 보고 갈라야 할 때(종류로 바꾸면 답이 달라지는 곳) 문자열 대신 이 상수를 쓴다.
//     · 예외를 직접 받은 곳: `e.code == ApiCode.permissionDenied`(기존 `e.code == 'permission-denied'` 와 같은 답)
//     · ApiError 를 받은 곳: `err.hasCode(ApiCode.permissionDenied)`(FirebaseException 이면 err.code == e.code)
//   값은 분류표(api_error_classifier.dart apiErrorKindByCode)의 키와 구조 시험 검출기(tools/arch/error_scan.dart
//   firebaseErrorCodes)와 같다 — test/api/api_code_test.dart 가 세 곳을 맞춘다.
abstract final class ApiCode {
  // HttpsError · Firestore
  static const String permissionDenied = 'permission-denied';
  static const String notFound = 'not-found';
  static const String unauthenticated = 'unauthenticated';
  static const String unavailable = 'unavailable';
  static const String deadlineExceeded = 'deadline-exceeded';
  static const String invalidArgument = 'invalid-argument';
  static const String failedPrecondition = 'failed-precondition';
  static const String alreadyExists = 'already-exists';
  static const String resourceExhausted = 'resource-exhausted';
  static const String internal = 'internal';
  static const String unknown = 'unknown';
  static const String cancelled = 'cancelled';
  static const String aborted = 'aborted';
  static const String outOfRange = 'out-of-range';
  static const String unimplemented = 'unimplemented';
  static const String dataLoss = 'data-loss';

  // Storage
  static const String objectNotFound = 'object-not-found';
  static const String unauthorized = 'unauthorized';
  static const String retryLimitExceeded = 'retry-limit-exceeded';
  static const String canceled = 'canceled';

  // Auth
  static const String networkRequestFailed = 'network-request-failed';
  static const String tooManyRequests = 'too-many-requests';
  static const String userNotFound = 'user-not-found';
  static const String wrongPassword = 'wrong-password';
  static const String invalidCredential = 'invalid-credential';
  static const String userDisabled = 'user-disabled';
  static const String requiresRecentLogin = 'requires-recent-login';
  static const String emailAlreadyInUse = 'email-already-in-use';
  static const String invalidVerificationCode = 'invalid-verification-code';
  static const String sessionExpired = 'session-expired';
  static const String quotaExceeded = 'quota-exceeded';
  static const String credentialAlreadyInUse = 'credential-already-in-use';

  /// 표 전부.
  static const Set<String> all = {
    permissionDenied,
    notFound,
    unauthenticated,
    unavailable,
    deadlineExceeded,
    invalidArgument,
    failedPrecondition,
    alreadyExists,
    resourceExhausted,
    internal,
    unknown,
    cancelled,
    aborted,
    outOfRange,
    unimplemented,
    dataLoss,
    objectNotFound,
    unauthorized,
    retryLimitExceeded,
    canceled,
    networkRequestFailed,
    tooManyRequests,
    userNotFound,
    wrongPassword,
    invalidCredential,
    userDisabled,
    requiresRecentLogin,
    emailAlreadyInUse,
    invalidVerificationCode,
    sessionExpired,
    quotaExceeded,
    credentialAlreadyInUse,
  };
}
