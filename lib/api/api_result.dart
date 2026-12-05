import 'api_error_classifier.dart';

// ═══════════════════════════════════════════════════════════
// [A4 ERR · 2026-12-03] 서버·DB 읽기/쓰기 결과 — 성공 아니면 '왜 못 했는지' 하나
// ═══════════════════════════════════════════════════════════
//
//   오류를 빈 목록·0·false·null 로 바꾸면 화면은 '없음'과 '못 읽음'을 구분하지 못한다(지원 0건 · 근무 없음 · 권한 없음이
//   모두 같은 빈 화면). 그래서 실패는 값이 아니라 [ApiError] 로 돌려준다.
//
//   종류(ApiErrorKind) — 화면에 보일 말이 다르다:
//     denied         권한 없음(permission-denied · unauthenticated · storage unauthorized)
//     notFound       없음(not-found · 문서 없음 · 소프트 삭제)
//     transient      일시(연결 · 시간 초과 · 오프라인 · 서버 혼잡 · 횟수 제한) — 다시 하면 될 수 있다
//     invalid        입력·상태 거절(invalid-argument · failed-precondition · already-exists …) — 같은 입력으로는 다시 안 된다
//     unexpected     예상 밖(internal · 응답 꼴 이상 · 모르는 예외)
//     sessionChanged 로그인 세션이 바뀌어 응답을 버렸다 — 화면에 아무것도 말하지 않는다(새 세션이 다시 읽는다)
//
//   분류표는 api_error_classifier.dart 한 곳 · 사유 코드 상수는 api_reason.dart 한 곳 · 화면 표시는 ApiErrorView.
//   창구(ApiTransport)는 두 길을 둔다: `call`(예외 그대로 · 기존 호출부 호환) · `result`(이 결과형).

/// 실패 종류.
enum ApiErrorKind { denied, notFound, transient, invalid, unexpected, sessionChanged }

/// 실패 하나. [code] = 원래 오류 코드(HttpsError·Firestore code 또는 'timeout'·'offline'·'network'·'shape'·'session'·
///   'unknown') · [reason] = 서버 사유 코드(details.code · 가입 reason — [ApiReason]) · [serverMessage] = 화면에 그대로
///   보여도 되는 서버 문장(내부 꼬리표·영문 식별자 섞인 문장은 null) · [outcomeUnknown] = 쓰기라면 서버가 처리했는지 모른다.
class ApiError implements Exception {
  const ApiError({
    required this.kind,
    required this.code,
    this.reason,
    this.serverMessage,
    this.outcomeUnknown = false,
    this.details,
    this.fn,
    this.cause,
  });

  /// 예외 → 분류(표 한 곳).
  factory ApiError.from(Object error, {String? fn}) => classifyApiError(error, fn: fn);

  /// 읽었더니 없었다(예외 없이 '문서 없음'을 알게 된 경우 — 단건 읽기 등).
  const ApiError.notFound({this.fn, this.reason})
      : kind = ApiErrorKind.notFound,
        code = 'not-found',
        serverMessage = null,
        outcomeUnknown = false,
        details = null,
        cause = null;

  /// 앱이 보내기 전에 같은 경계로 막은 입력(서버와 같은 사유 코드).
  const ApiError.invalid(String this.reason, {this.fn})
      : kind = ApiErrorKind.invalid,
        code = 'invalid-argument',
        serverMessage = null,
        outcomeUnknown = false,
        details = null,
        cause = null;

  final ApiErrorKind kind;
  final String code;
  final String? reason;
  final String? serverMessage;
  final bool outcomeUnknown;
  final Map<String, dynamic>? details;
  final String? fn;

  /// 원래 예외(기록·`valueOrThrow` 재던짐용 — 화면 문구에 쓰지 않는다).
  final Object? cause;

  bool get isDenied => kind == ApiErrorKind.denied;
  /// [J18] 권한 없음 중 **인증 실패**(로그인 세션 없음·만료) — 권한 거절과 구분할 때만(재인증하면 풀릴 수 있다).
  bool get isUnauthenticated => kind == ApiErrorKind.denied && code == 'unauthenticated';
  bool get isNotFound => kind == ApiErrorKind.notFound;
  bool get isTransient => kind == ApiErrorKind.transient;
  bool get isInvalid => kind == ApiErrorKind.invalid;
  bool get isSessionChanged => kind == ApiErrorKind.sessionChanged;

  /// 같은 요청을 다시 해 볼 만한가(일시 · 예상 밖). 권한 없음·없음·입력 거절은 다시 해도 같다.
  bool get isRetryable => kind == ApiErrorKind.transient || kind == ApiErrorKind.unexpected;

  /// 오프라인(보내지 않음).
  bool get isOffline => code == 'offline';

  /// 사유 코드가 [r] 인가(`e.reason == ApiReason.x` 와 같다 — 화면에서 문자열 비교 대신).
  bool hasReason(String r) => reason == r;

  /// 원래 오류 코드가 [c] 인가(`err.code == c` 와 같다 — [ApiCode] 상수로). 종류(kind)보다 좁게 갈라야 할 때만 쓴다.
  ///   FirebaseException(HttpsError · Firestore · Storage · Auth)에서 온 오류면 code 는 그 예외의 code 그대로다.
  bool hasCode(String c) => code == c;

  @override
  String toString() => 'ApiError(${kind.name} $code${reason == null ? '' : ' $reason'}${fn == null ? '' : ' @$fn'})';
}

/// 결과 — [ApiOk] 아니면 [ApiFailure]. `switch` 로 빠짐없이 나눈다.
sealed class ApiResult<T> {
  const ApiResult();

  const factory ApiResult.ok(T value) = ApiOk<T>;
  const factory ApiResult.failure(ApiError error) = ApiFailure<T>;

  /// [run] 을 실행해 예외를 분류한다(유일한 '예외 → 결과' 지점). 결과형 경로는 모두 이것을 쓴다.
  ///   `final r = await ApiResult.guard(() => AlfitApi.instance.attendance.getAdminAttendances(d));`
  static Future<ApiResult<T>> guard<T>(Future<T> Function() run, {String? fn}) async {
    try {
      return ApiOk<T>(await run());
    } catch (e) {
      return ApiFailure<T>(ApiError.from(e, fn: fn));
    }
  }

  bool get isOk => this is ApiOk<T>;

  T? get valueOrNull => switch (this) {
        ApiOk<T>(:final value) => value,
        ApiFailure<T>() => null,
      };

  ApiError? get errorOrNull => switch (this) {
        ApiOk<T>() => null,
        ApiFailure<T>(:final error) => error,
      };

  /// 성공 값을 바꾼다(실패는 그대로).
  ApiResult<R> map<R>(R Function(T value) f) => switch (this) {
        ApiOk<T>(:final value) => ApiOk<R>(f(value)),
        ApiFailure<T>(:final error) => ApiFailure<R>(error),
      };

  R when<R>({required R Function(T value) ok, required R Function(ApiError error) failure}) => switch (this) {
        ApiOk<T>(:final value) => ok(value),
        ApiFailure<T>(:final error) => failure(error),
      };

  /// 예외 길(`call`)과 같은 동작 — 실패면 원래 예외를 다시 던진다(③ 이전 중 두 길을 잇는 데만).
  T valueOrThrow() => switch (this) {
        ApiOk<T>(:final value) => value,
        ApiFailure<T>(:final error) => throw (error.cause ?? error),
      };
}

final class ApiOk<T> extends ApiResult<T> {
  const ApiOk(this.value);
  final T value;
  @override
  String toString() => 'ApiOk($value)';
}

final class ApiFailure<T> extends ApiResult<T> {
  const ApiFailure(this.error);
  final ApiError error;
  @override
  String toString() => 'ApiFailure($error)';
}
