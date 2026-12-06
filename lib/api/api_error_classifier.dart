import 'dart:async' show TimeoutException;

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart' show FirebaseException;

import '../services/read_bundle_hub.dart' show ReadBundleSessionChanged;
import '../utils/network_checker.dart' show NetworkOfflineException;
import '../utils/server_reject_codes.dart'
    show PostingInputInvalid, serverOutcomeUnknownCodes, userFacingServerMessage;
import 'api_result.dart';
import 'api_transport.dart' show ApiUnexpectedShape;

// ═══════════════════════════════════════════════════════════
// [A4 ERR · 2026-12-03] 예외 → ApiError 분류표 (앱 한 곳)
// ═══════════════════════════════════════════════════════════
//
//   판정은 **코드로만** 한다 — 서버 문구·예외 문자열(`'$e'.contains(...)`)로 판별하지 않는다.
//   [serverOutcomeUnknownCodes](server_reject_codes.dart)와 같은 집합을 '결과 모름'으로 쓴다(관리자 처리 안내와 한 기준).

/// Firebase 오류 코드(HttpsError · Firestore · Storage · Auth) → 종류. 표에 없는 코드는 [ApiErrorKind.unexpected].
const Map<String, ApiErrorKind> apiErrorKindByCode = {
  // 권한 없음
  'permission-denied': ApiErrorKind.denied,
  'unauthenticated': ApiErrorKind.denied,
  'unauthorized': ApiErrorKind.denied, // Storage
  'user-disabled': ApiErrorKind.denied, // Auth
  'requires-recent-login': ApiErrorKind.denied, // Auth — 다시 로그인해야 함
  // 없음
  'not-found': ApiErrorKind.notFound,
  'object-not-found': ApiErrorKind.notFound, // Storage
  'user-not-found': ApiErrorKind.notFound, // Auth
  // 입력·상태 거절(서버가 받아 보고 거절 — 결과를 안다)
  'invalid-argument': ApiErrorKind.invalid,
  'failed-precondition': ApiErrorKind.invalid,
  'already-exists': ApiErrorKind.invalid,
  'out-of-range': ApiErrorKind.invalid,
  'wrong-password': ApiErrorKind.invalid, // Auth
  'invalid-credential': ApiErrorKind.invalid, // Auth
  'invalid-verification-code': ApiErrorKind.invalid, // Auth
  'email-already-in-use': ApiErrorKind.invalid, // Auth
  'credential-already-in-use': ApiErrorKind.invalid, // Auth
  // 일시(다시 하면 될 수 있다)
  'deadline-exceeded': ApiErrorKind.transient,
  'unavailable': ApiErrorKind.transient,
  'aborted': ApiErrorKind.transient, // 서버 거래 경합
  'cancelled': ApiErrorKind.transient,
  'canceled': ApiErrorKind.transient, // Storage 철자
  'resource-exhausted': ApiErrorKind.transient, // 서버 횟수·한도 제한('1분 후 다시 시도해주세요') — 결과는 앎(거절)
  'retry-limit-exceeded': ApiErrorKind.transient, // Storage
  'network-request-failed': ApiErrorKind.transient, // Auth
  'too-many-requests': ApiErrorKind.transient, // Auth
  'session-expired': ApiErrorKind.transient, // Auth(전화 인증 세션)
  'quota-exceeded': ApiErrorKind.transient, // Auth
  // 예상 밖
  'internal': ApiErrorKind.unexpected,
  'unknown': ApiErrorKind.unexpected,
  'data-loss': ApiErrorKind.unexpected,
  'unimplemented': ApiErrorKind.unexpected,
};

/// 연결 계층 예외(dart:io · http) — 타입 이름으로 본다(웹 빌드에서 dart:io 를 들이지 않으려고).
const Set<String> _networkExceptionTypes = {
  'SocketException',
  'HttpException',
  'HandshakeException',
  'TlsException',
  'ClientException',
};

/// 코드·사유로 [ApiError] 를 만든다(예외가 아닌 응답 — 예: 가입 API 의 `{code, reason}` — 도 같은 표로).
ApiError apiErrorOf({
  required String code,
  String? reason,
  String? message,
  Map<String, dynamic>? details,
  String? fn,
  Object? cause,
}) {
  final kind = apiErrorKindByCode[code] ?? ApiErrorKind.unexpected;
  final unknown = serverOutcomeUnknownCodes.contains(code);
  return ApiError(
    kind: kind,
    code: code,
    reason: reason,
    serverMessage: unknown ? null : userFacingServerMessage(message), // [12-06] 앞 사유 코드 꼬리표는 떼고 본다
    outcomeUnknown: unknown,
    details: details,
    fn: fn,
    cause: cause,
  );
}

/// 예외 → [ApiError]. 이미 [ApiError] 면 그대로(fn 만 채움).
ApiError classifyApiError(Object error, {String? fn}) {
  if (error is ApiError) {
    return error.fn != null || fn == null
        ? error
        : ApiError(
            kind: error.kind,
            code: error.code,
            reason: error.reason,
            serverMessage: error.serverMessage,
            outcomeUnknown: error.outcomeUnknown,
            details: error.details,
            fn: fn,
            cause: error.cause,
          );
  }
  if (error is ReadBundleSessionChanged) {
    return ApiError(kind: ApiErrorKind.sessionChanged, code: 'session', fn: fn ?? error.fn, cause: error);
  }
  if (error is NetworkOfflineException) {
    // 보내기 전에 막았다 — 서버는 모른다(결과 앎: 처리 안 됨).
    return ApiError(kind: ApiErrorKind.transient, code: 'offline', fn: fn, cause: error);
  }
  if (error is TimeoutException) {
    return ApiError(kind: ApiErrorKind.transient, code: 'timeout', outcomeUnknown: true, fn: fn, cause: error);
  }
  if (error is PostingInputInvalid) {
    return ApiError(kind: ApiErrorKind.invalid, code: 'invalid-argument', reason: error.code, fn: fn, cause: error);
  }
  if (error is ApiUnexpectedShape || error is FormatException || error is TypeError) {
    return ApiError(
        kind: ApiErrorKind.unexpected,
        code: 'shape',
        fn: fn ?? (error is ApiUnexpectedShape ? error.fn : null),
        cause: error);
  }
  if (error is FirebaseFunctionsException) {
    final d = error.details;
    final details = d is Map ? Map<String, dynamic>.from(d) : null;
    final r = details?['code'] ?? details?['reason'];
    return apiErrorOf(
      code: error.code,
      reason: r is String ? r : null,
      message: error.message,
      details: details,
      fn: fn,
      cause: error,
    );
  }
  if (error is FirebaseException) {
    // Firestore · Storage · Auth — 서버 문구는 영문 SDK 문장이라 보이지 않는다(userFacingServerMessage 가 거른다).
    return apiErrorOf(code: error.code, message: error.message, fn: fn, cause: error);
  }
  if (_networkExceptionTypes.contains(error.runtimeType.toString())) {
    return ApiError(kind: ApiErrorKind.transient, code: 'network', outcomeUnknown: true, fn: fn, cause: error);
  }
  return ApiError(kind: ApiErrorKind.unexpected, code: 'unknown', outcomeUnknown: true, fn: fn, cause: error);
}
