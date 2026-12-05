// [A4 ERR · 2026-12-03] 오류 결과형 단위 시험 — 분류표 전 경우 · 사유 코드 · 시간 초과 · 연결 · 응답 꼴 · 세션 ·
//   결과형 연산 · 창구 두 길(call = 예외 그대로 · result = 결과형) · TOLookup 과의 대응.
import 'dart:async';
import 'dart:io';

import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:ALfit/services/session_epoch.dart';
import 'package:ALfit/services/to_lookup.dart';
import 'package:ALfit/utils/network_checker.dart';
import 'package:ALfit/utils/server_reject_codes.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';

FirebaseFunctionsException _fx(String code, {String? message, Object? details}) =>
    FirebaseFunctionsException(code: code, message: message ?? 'x', details: details);

void main() {
  group('[A4-R1] 분류표 — Firebase 코드 전부', () {
    test('표의 모든 코드: callable · Firestore 예외 모두 같은 종류 · 결과 모름 = serverOutcomeUnknownCodes', () {
      expect(apiErrorKindByCode, isNotEmpty);
      apiErrorKindByCode.forEach((code, kind) {
        for (final e in <Object>[_fx(code), FirebaseException(plugin: 'cloud_firestore', code: code)]) {
          final a = ApiError.from(e);
          expect(a.kind, kind, reason: '$code (${e.runtimeType})');
          expect(a.code, code);
          expect(a.outcomeUnknown, serverOutcomeUnknownCodes.contains(code), reason: code);
          expect(identical(a.cause, e), isTrue);
        }
      });
    });

    test('서버가 실제로 던지는 HttpsError 코드는 모두 표에 있다(모르는 코드로 떨어지지 않음)', () {
      // functions/src 의 `new HttpsError("<code>"` 12종(12-03 기준) — 늘면 표에 추가한다.
      const serverCodes = {
        'invalid-argument', 'failed-precondition', 'permission-denied', 'not-found', 'unauthenticated', 'internal',
        'already-exists', 'resource-exhausted', 'aborted', 'deadline-exceeded', 'unimplemented', 'unavailable',
      };
      expect(serverCodes.difference(apiErrorKindByCode.keys.toSet()), isEmpty);
      // 결과 모름 집합(관리자 처리 안내 기준)도 모두 표 안
      expect(serverOutcomeUnknownCodes.difference(apiErrorKindByCode.keys.toSet()), isEmpty);
    });

    test('종류별 대표 — 권한 없음/없음/입력/일시/예상 밖', () {
      expect(ApiError.from(_fx('permission-denied')).isDenied, isTrue);
      expect(ApiError.from(_fx('unauthenticated')).isDenied, isTrue);
      expect(ApiError.from(FirebaseException(plugin: 'firebase_storage', code: 'unauthorized')).isDenied, isTrue);
      expect(ApiError.from(_fx('not-found')).isNotFound, isTrue);
      expect(ApiError.from(FirebaseException(plugin: 'firebase_storage', code: 'object-not-found')).isNotFound, isTrue);
      expect(ApiError.from(_fx('failed-precondition')).isInvalid, isTrue);
      expect(ApiError.from(_fx('already-exists')).isInvalid, isTrue);
      expect(ApiError.from(_fx('unavailable')).isTransient, isTrue);
      expect(ApiError.from(_fx('resource-exhausted')).isTransient, isTrue);
      expect(ApiError.from(_fx('resource-exhausted')).outcomeUnknown, isFalse, reason: '횟수 제한 = 거절(결과 앎)');
      expect(ApiError.from(_fx('internal')).kind, ApiErrorKind.unexpected);
    });

    test('표에 없는 코드 → 예상 밖', () {
      final a = ApiError.from(_fx('something-new'));
      expect(a.kind, ApiErrorKind.unexpected);
      expect(a.code, 'something-new');
    });

    test('다시 시도 = 일시 · 예상 밖만', () {
      final retry = {for (final k in ApiErrorKind.values) k: false};
      for (final code in apiErrorKindByCode.keys) {
        final a = ApiError.from(_fx(code));
        retry[a.kind] = a.isRetryable;
      }
      expect(retry[ApiErrorKind.denied], isFalse);
      expect(retry[ApiErrorKind.notFound], isFalse);
      expect(retry[ApiErrorKind.invalid], isFalse);
      expect(retry[ApiErrorKind.transient], isTrue);
      expect(retry[ApiErrorKind.unexpected], isTrue);
    });
  });

  group('[A4-R2] 사유 코드 · 서버 문구', () {
    test('details.code → reason(ApiReason 상수로 비교)', () {
      final a = ApiError.from(_fx('failed-precondition', details: {'code': ApiReason.overlapCheckIncomplete}));
      expect(a.reason, 'OVERLAP_CHECK_INCOMPLETE');
      expect(a.hasReason(ApiReason.overlapCheckIncomplete), isTrue);
      expect(a.details, {'code': 'OVERLAP_CHECK_INCOMPLETE'});
    });

    test('details.reason(가입 API 꼴)도 reason 으로', () {
      expect(ApiError.from(_fx('failed-precondition', details: {'reason': ApiReason.kgCiMissing})).reason, 'KG_CI_MISSING');
    });

    test('details 가 Map 이 아니면 reason 없음(지어내지 않음)', () {
      expect(ApiError.from(_fx('failed-precondition', details: 'TOO_MANY_DATES')).reason, isNull);
      expect(ApiError.from(_fx('failed-precondition', details: {'code': 3})).reason, isNull);
    });

    test('서버 문구 — 사용자용 한국어 문장만 · 결과 모름 코드는 문구도 버림', () {
      expect(ApiError.from(_fx('resource-exhausted', message: '1분 후 다시 시도해주세요.')).serverMessage, '1분 후 다시 시도해주세요.');
      expect(ApiError.from(_fx('invalid-argument', message: '[Fix-A] new-schema slot에서 wdId 필요')).serverMessage, isNull);
      expect(ApiError.from(_fx('invalid-argument', message: 'attendanceIds가 필요합니다')).serverMessage, isNull);
      expect(ApiError.from(_fx('internal', message: '서버 오류가 발생했어요')).serverMessage, isNull);
      expect(ApiError.from(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied', message: 'Missing or insufficient permissions.')).serverMessage, isNull);
    });

    test('응답 꼴 오류(예외 아님)도 같은 표 — apiErrorOf', () {
      final a = apiErrorOf(code: 'failed-precondition', reason: ApiReason.sessionExpired);
      expect(a.kind, ApiErrorKind.invalid);
      expect(a.reason, 'SESSION_EXPIRED');
    });

    test('앱 사전 검사(PostingInputInvalid) = 입력 거절 + 서버와 같은 사유', () {
      final a = ApiError.from(const PostingInputInvalid(ServerRejectCode.tooManyDates));
      expect(a.kind, ApiErrorKind.invalid);
      expect(a.reason, ApiReason.tooManyDates);
      expect(a.outcomeUnknown, isFalse);
      expect(const ApiError.invalid(ApiReason.requiredCountInvalid).reason, 'REQUIRED_COUNT_INVALID');
    });
  });

  group('[A4-R3] 시간 초과 · 연결 · 오프라인 · 응답 꼴 · 세션', () {
    test('TimeoutException → 일시 · timeout · 결과 모름', () {
      final a = ApiError.from(TimeoutException('t'));
      expect((a.kind, a.code, a.outcomeUnknown), (ApiErrorKind.transient, 'timeout', true));
    });

    test('callable 시간 초과(deadline-exceeded) → 일시 · 결과 모름', () {
      final a = ApiError.from(_fx('deadline-exceeded'));
      expect((a.kind, a.outcomeUnknown), (ApiErrorKind.transient, true));
    });

    test('연결 예외(SocketException · HttpException · HandshakeException) → 일시 · network', () {
      for (final e in <Object>[const SocketException('down'), const HttpException('x'), const HandshakeException('x')]) {
        final a = ApiError.from(e);
        expect((a.kind, a.code, a.outcomeUnknown), (ApiErrorKind.transient, 'network', true), reason: '${e.runtimeType}');
      }
    });

    test('오프라인(보내기 전 차단) → 일시 · offline · 결과 앎(처리 안 됨)', () {
      final a = ApiError.from(const NetworkOfflineException('인터넷 연결을 확인해주세요.'));
      expect((a.kind, a.code, a.outcomeUnknown, a.isOffline), (ApiErrorKind.transient, 'offline', false, true));
    });

    test('응답 꼴 이상 — ApiUnexpectedShape · FormatException · TypeError → 예상 밖 shape', () {
      final s = ApiError.from(const ApiUnexpectedShape('callableX', 'List<int>'));
      expect((s.kind, s.code, s.fn), (ApiErrorKind.unexpected, 'shape', 'callableX'));
      expect(ApiError.from(const FormatException('bad')).code, 'shape');
      Object? typeErr;
      try {
        final Object o = 1;
        o as String;
      } catch (e) {
        typeErr = e;
      }
      expect(ApiError.from(typeErr!).code, 'shape');
    });

    test('세션 바뀜 → sessionChanged(화면 표시 0)', () {
      final a = ApiError.from(const ReadBundleSessionChanged('callableGetMyBusiness'));
      expect((a.kind, a.fn, a.isRetryable), (ApiErrorKind.sessionChanged, 'callableGetMyBusiness', false));
    });

    test('모르는 예외 → 예상 밖 unknown · 결과 모름', () {
      final a = ApiError.from(StateError('x'));
      expect((a.kind, a.code, a.outcomeUnknown), (ApiErrorKind.unexpected, 'unknown', true));
    });

    test('이미 ApiError 면 그대로(fn 만 채움)', () {
      const e = ApiError.notFound();
      expect(ApiError.from(e, fn: 'f').fn, 'f');
      expect(ApiError.from(e, fn: 'f').kind, ApiErrorKind.notFound);
      expect(identical(ApiError.from(e), e), isTrue);
    });
  });

  group('[A4-R4] 결과형 연산', () {
    test('guard 성공 · 실패(예외 → ApiFailure) · fn 기록', () async {
      final ok = await ApiResult.guard(() async => [1, 2]);
      expect(ok.valueOrNull, [1, 2]);
      expect(ok.isOk, isTrue);
      final fail = await ApiResult.guard<List<int>>(() async => throw _fx('permission-denied'), fn: 'callableX');
      expect(fail.isOk, isFalse);
      expect(fail.valueOrNull, isNull, reason: '실패를 빈 목록으로 바꾸지 않는다');
      expect(fail.errorOrNull!.kind, ApiErrorKind.denied);
      expect(fail.errorOrNull!.fn, 'callableX');
    });

    test('빈 결과와 실패는 다른 값', () async {
      final empty = await ApiResult.guard(() async => <int>[]);
      final fail = await ApiResult.guard<List<int>>(() async => throw _fx('unavailable'));
      expect(empty, isA<ApiOk<List<int>>>());
      expect(fail, isA<ApiFailure<List<int>>>());
    });

    test('map · when · switch 빠짐없음', () {
      const ApiResult<int> r = ApiResult.ok(2);
      expect(r.map((v) => v * 10).valueOrNull, 20);
      const ApiResult<int> f = ApiResult.failure(ApiError.notFound());
      expect(f.map((v) => v * 10).errorOrNull!.isNotFound, isTrue);
      expect(f.when(ok: (v) => 'ok', failure: (e) => e.kind.name), 'notFound');
      String label(ApiResult<int> x) => switch (x) {
            ApiOk(:final value) => 'v$value',
            ApiFailure(:final error) => error.code,
          };
      expect(label(r), 'v2');
      expect(label(f), 'not-found');
    });

    test('valueOrThrow — 실패면 원래 예외 그대로(예외 길과 같은 동작)', () async {
      final e = _fx('permission-denied');
      final fail = await ApiResult.guard<int>(() async => throw e);
      expect(() => fail.valueOrThrow(), throwsA(same(e)));
      expect(() => const ApiResult<int>.failure(ApiError.notFound()).valueOrThrow(), throwsA(isA<ApiError>()));
    });
  });

  group('[A4-R5] 창구 두 길 — call(예외 그대로) · result(결과형)', () {
    final t = ApiTransport.instance;
    final api = AlfitApi.instance;
    Object? Function(String fn)? reply;
    setUp(() {
      ReadBundleHub.instance.debugReset();
      t.debugReset();
      reply = null;
      t.debugInvoker = (fn, data, timeout) async => reply == null ? {'fn': fn} : reply!(fn);
    });
    tearDown(() {
      ReadBundleHub.instance.debugReset();
      t.debugReset();
    });

    test('성공 — result = ApiOk(같은 Map)', () async {
      final r = await t.result(ApiFns.callableCheckIn, {'a': 1});
      expect(r.valueOrNull, {'fn': 'callableCheckIn'});
    });

    test('서버 거절 — call 은 같은 예외 · result 는 분류된 실패(fn = 서버 이름)', () async {
      final e = _fx('permission-denied', details: {'code': ApiReason.applicationMismatch});
      reply = (fn) => throw e;
      await expectLater(api.attendance.checkIn({}), throwsA(same(e)));
      final r = await t.result(ApiFns.callableCheckIn, {});
      final err = r.errorOrNull!;
      expect((err.kind, err.reason, err.fn), (ApiErrorKind.denied, 'APPLICATION_MISMATCH', 'callableCheckIn'));
      expect(identical(err.cause, e), isTrue);
    });

    test('시간 초과(deadline-exceeded) → 일시 · 결과 모름', () async {
      reply = (fn) => throw _fx('deadline-exceeded');
      final err = (await t.result(ApiFns.callableCheckIn, {})).errorOrNull!;
      expect((err.kind, err.outcomeUnknown), (ApiErrorKind.transient, true));
    });

    test('응답 꼴 이상 → 예상 밖 shape(빈 값으로 바꾸지 않음)', () async {
      reply = (fn) => [1, 2];
      final err = (await t.result(ApiFns.callableCheckIn, {})).errorOrNull!;
      expect((err.kind, err.code), (ApiErrorKind.unexpected, 'shape'));
    });

    test('직접 읽기 중 세션이 바뀜 → sessionChanged', () async {
      reply = (fn) {
        SessionEpoch.bump(uid: 'u-other', reason: 'test');
        return {'v': 1};
      };
      final err = (await t.result(ApiFns.callableGetContractsByBiz, {'businessId': 'b'})).errorOrNull!;
      expect(err.kind, ApiErrorKind.sessionChanged);
    });

    test('null 응답(반환 없는 쓰기) → ApiOk(빈 맵) — 성공이므로 실패로 바꾸지 않는다', () async {
      reply = (fn) => null;
      expect((await t.result(ApiFns.callableCheckIn, {})).valueOrNull, <String, dynamic>{});
    });
  });

  group('[A4-R6] TOLookup 흡수 대응(③에서 TOLookup → ApiResult<TOModel>)', () {
    // TOLookupKind: found → ApiOk · missing → notFound · denied → denied · failed → transient/unexpected.
    test('권한 거절 판정이 같다 — permission-denied 는 둘 다 권한 없음', () {
      final e = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
      expect(classifyTOReadError(e), TOLookupKind.denied);
      expect(ApiError.from(e).kind, ApiErrorKind.denied);
    });

    test('일시 실패 — TOLookup failed 는 ApiError 일시·예상 밖과 같은 묶음', () {
      for (final e in <Object>[
        FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
        FirebaseException(plugin: 'cloud_firestore', code: 'deadline-exceeded'),
        TimeoutException('t'),
        StateError('x'),
      ]) {
        expect(classifyTOReadError(e), TOLookupKind.failed, reason: '$e');
        expect(ApiError.from(e).isRetryable, isTrue, reason: '$e');
      }
    });

    // [R6-T1b J18 · 의도된 기대 변경] unauthenticated 는 일시 실패가 아니라 **인증 실패** 종류 — 권한 거절과도 구분.
    test('J18 — unauthenticated: TOLookup 은 인증 실패(권한 거절 아님 · 못 읽음) · ApiError 는 권한 없음', () {
      final e = FirebaseException(plugin: 'cloud_firestore', code: 'unauthenticated');
      expect(classifyTOReadError(e), TOLookupKind.unauthenticated);
      expect(classifyTOReadError(e), isNot(TOLookupKind.denied));
      expect(const TOLookup.unauthenticated().failed, isTrue);
      expect(const TOLookup.unauthenticated().to, isNull);
      expect(ApiError.from(e).kind, ApiErrorKind.denied);
    });

    test('J18 — 네 종류 구분: permission-denied · unauthenticated · not-found 는 실패 아님(missing 경로) · unavailable', () {
      expect(classifyTOReadError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied')), TOLookupKind.denied);
      expect(classifyTOReadError(FirebaseException(plugin: 'cloud_firestore', code: 'unauthenticated')), TOLookupKind.unauthenticated);
      expect(classifyTOReadError(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable')), TOLookupKind.failed);
      expect(const TOLookup.missing().failed, isFalse);
    });

    test('J18 — 인증 실패는 세션 음성 기억에 들어가지 않는다(내 지원 화면 분기)', () {
      final src = File('lib/screens/user/my_applications_screen.dart').readAsStringSync().replaceAll('\r\n', '\n');
      final at = src.indexOf('case TOLookupKind.failed || TOLookupKind.unauthenticated:');
      expect(at, greaterThan(-1));
      final arm = src.substring(at, src.indexOf('case TOLookupKind.missing:', at));
      expect(arm.contains('markDenied'), isFalse);
      expect(arm.contains('_toLoadFailedIds.add(id)'), isTrue);
    });
  });
}
