import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../services/read_bundle_hub.dart';
import '../services/session_epoch.dart';
import '../utils/perf_log.dart';
import 'api_fn.dart';
import 'api_reason.dart';
import 'api_result.dart';

// ═══════════════════════════════════════════════════════════
// [A2 CALL · 2026-12-03] 서버 호출 한 경로 — 앱의 httpsCallable 은 이 파일 한 곳에만 있다
// ═══════════════════════════════════════════════════════════
//
//   · 경로: region asia-northeast3 · 시간 한도 = 명세(함수별) 또는 호출부 `timeout:` · App Check 는 플러그인이
//     붙이는 그대로(설정 변경 0).
//   · 묶음: 명세가 묶음 대상인 읽기는 ReadBundleHub.viaBundle 로 보낸다 — 화면이 미리 받아 둔 같은 이름·인자가 있으면
//     그것을 꺼내고, 없으면 데워진 묶음 인스턴스로 한 항목을 보낸다(구서버·묶음 실패면 개별 호출).
//     묶음 인자 한도(서버 RB_MAX_DATA_JSON)를 넘는 인자는 처음부터 개별 호출.
//   · 세션: 읽기는 출발 때 세션 세대를 잡고 도착 때 다시 본다 — 바뀌었으면 응답을 버리고 [ReadBundleSessionChanged]
//     (묶음 허브와 같은 예외 · 새 계정으로 대신 부르지 않는다). 쓰기는 결과를 그대로 돌려준다(서버에 이미 반영).
//   · 무효화: 명세의 invalidates 는 성공 뒤 ReadBundleHub.invalidate.
//   · 계측: PerfLog.timed('PERF_API.call', <서버 이름>) · 묶음 경로는 허브가 'PERF_TAB.call' · '<이름>/readBundle'.
//   · 오류(A4): 두 길. [call] = 원래 예외(FirebaseFunctionsException 등) 그대로(기존 호출부 호환) ·
//     [result] = 같은 경로를 지나 실패를 [ApiResult]/[ApiError] 로(분류표 api_error_classifier.dart 한 곳).
//     ③에서 도메인별로 호출부를 result 로 옮긴다 — 오류를 빈 값으로 바꾸던 곳이 '권한 없음/없음/일시/입력'을 받는다.

/// 성공 응답이 Map 도 null 도 아니다 — 지금 앱 호출부는 모두 Map 을 읽는다(빈 값으로 바꾸지 않고 알린다).
class ApiUnexpectedShape implements Exception {
  const ApiUnexpectedShape(this.fn, this.type);
  final String fn;
  final String type;
  @override
  String toString() => 'ApiUnexpectedShape($fn: $type)';
}

/// 호출 한 번의 선택 — [timeout] = 명세 대신 쓸 시간 한도 · [viaBundle] = 묶음 대상 읽기를 묶음으로 보낼지(대상이 아니면 무시).
class ApiCallOptions {
  const ApiCallOptions({this.timeout, this.viaBundle = true});
  final Duration? timeout;
  final bool viaBundle;
}

typedef ApiInvoker = Future<Object?> Function(String fn, Object? data, Duration timeout);

class ApiTransport {
  ApiTransport._();
  static final ApiTransport instance = ApiTransport._();

  static const String region = 'asia-northeast3';

  /// 직접 호출 계측 이벤트 이름.
  static const String perfEvent = 'PERF_API.call';

  /// 묶음 경로 계측(허브가 찍는다) 이벤트 이름.
  static const String bundlePerfEvent = 'PERF_TAB.call';

  /// 묶음 항목 인자 JSON 한도 — 서버 read_bundle.ts RB_MAX_DATA_JSON 과 같아야 한다(시험이 대조).
  static const int bundleMaxDataJson = 4096;

  /// 묶음 경로 계측 call 이름.
  static String bundlePerfCall(String fn) => '$fn/readBundle';

  /// 시험용 호출 대역(null = 실제 callable).
  @visibleForTesting
  ApiInvoker? debugInvoker;

  /// 시험용 계측 기록(이벤트 · call 이름). 꺼진 빌드에서도 이름을 확인하려고 둔다.
  @visibleForTesting
  void Function(String event, String call)? debugPerfSink;

  @visibleForTesting
  void debugReset() {
    debugInvoker = null;
    debugPerfSink = null;
  }

  Future<Object?> _invoke(String fn, Object? data, Duration timeout) {
    final fake = debugInvoker;
    if (fake != null) return fake(fn, data, timeout);
    return FirebaseFunctions.instanceFor(region: region)
        .httpsCallable(fn, options: HttpsCallableOptions(timeout: timeout))
        .call<Object?>(data)
        .then((r) => r.data);
  }

  /// 서버 호출 예외가 나오는 한 곳. 예외 길([call])을 위해 원래 예외를 그대로(같은 stack) 올린다 —
  ///   결과 길([result])은 바깥의 [ApiResult.guard] 가 이 예외를 분류표([ApiError.from])로 바꾼다(분류는 그 한 곳).
  Future<Object?> _invokeGuarded(String fn, Object? data, Duration timeout) async {
    try {
      return await _invoke(fn, data, timeout);
    } on FirebaseFunctionsException catch (e) {
      // [12-06 감사7 F7-05] 탈퇴 진행 중 계정 = 서버 공통 진입 판정이 모든 비허용 호출을 거절한다.
      //   화면마다 '실패'로 보이지 않게 한 곳에서 삭제 재개 화면으로 보낸다(예외는 그대로 올린다).
      if (isAccountDeletionInProgress(e)) onAccountDeletionInProgress?.call();
      rethrow;
    }
  }

  /// [12-06 감사7 F7-05] 탈퇴 진행 중 거절을 받았을 때 부르는 훅 — UserProvider.initialize 가 설치한다(api → providers 의존 0).
  static void Function()? onAccountDeletionInProgress;

  /// 서버 details.reason 이 탈퇴 진행 중인가.
  static bool isAccountDeletionInProgress(Object e) {
    if (e is! FirebaseFunctionsException) return false;
    final d = e.details;
    return d is Map && d['reason'] == ApiReason.accountDeletionInProgress;
  }

  /// [12-06 FSM B3] 실제 앱 한도 — 쓰기는 명세(= 서버 처리 창) 아래로 줄이지 않는다.
  ///   앱이 먼저 끊으면 서버는 반영했는데 화면은 '결과 모름'이 된다. 명세 timeout 은 서버 timeoutSeconds(없으면 60)
  ///   이상으로 고정되고(AF-1), 호출부가 더 짧은 값을 넘겨도 쓰기는 명세 값을 쓴다. 읽기는 의도한 짧은 한도를 존중한다.
  static Duration effectiveTimeout(ApiFn f, Duration? requested) {
    if (requested == null) return f.timeout;
    if (!f.isRead && requested < f.timeout) return f.timeout;
    return requested;
  }

  /// 단일 직접 호출 — 응답 data 그대로(Map · null · 그 밖). 명세가 없는 호출은 여기로 오지 않는다.
  Future<Object?> callRaw(ApiFn f, Object? data, {Duration? timeout}) async {
    final epoch = SessionEpoch.current;
    final name = f.directName;
    debugPerfSink?.call(perfEvent, name);
    final raw = await PerfLog.timed(perfEvent, name, () => _invokeGuarded(name, data, effectiveTimeout(f, timeout)));
    if (f.isRead && epoch != SessionEpoch.current) throw ReadBundleSessionChanged(f.name);
    _afterSuccess(f);
    return raw;
  }

  /// 영역 메서드가 부르는 경로 — 응답을 지금 호출부와 같은 `Map<String, dynamic>`(얕은 변환)으로 돌려준다.
  ///   [viaBundle] = 묶음 대상 읽기를 묶음으로 보낼지(기본 true · 묶음 대상이 아니면 무시).
  Future<Map<String, dynamic>> call(ApiFn f, Map<String, dynamic>? data,
      {Duration? timeout, bool viaBundle = true}) async {
    if (viaBundle && f.routesViaBundle && bundleFits(data)) {
      final d = data ?? const <String, dynamic>{};
      final perfCall = bundlePerfCall(f.name);
      debugPerfSink?.call(bundlePerfEvent, perfCall);
      return ReadBundleHub.instance.viaBundle(f.name, d, () => _direct(f, d, timeout), perfCall: perfCall);
    }
    return _direct(f, data, timeout);
  }

  /// [A4] 결과형 길 — [call] 과 같은 경로(묶음 · 세션 폐기 · 무효화 · 계측)를 지나고, 실패는 예외 대신 [ApiFailure].
  ///   세션이 바뀌어 버린 응답은 [ApiErrorKind.sessionChanged](화면 표시 0).
  Future<ApiResult<Map<String, dynamic>>> result(ApiFn f, Map<String, dynamic>? data,
          {Duration? timeout, bool viaBundle = true}) =>
      ApiResult.guard(() => call(f, data, timeout: timeout, viaBundle: viaBundle), fn: f.name);

  Future<Map<String, dynamic>> _direct(ApiFn f, Map<String, dynamic>? data, Duration? timeout) async =>
      asMap(f, await callRaw(f, data, timeout: timeout));

  /// 묶음 항목 인자 한도 안인가(서버가 넘는 인자를 invalid-argument 로 거절하므로 처음부터 개별로 보낸다).
  static bool bundleFits(Map<String, dynamic>? data) =>
      data == null || jsonEncode(data).length <= bundleMaxDataJson;

  /// 응답 → Map. null(반환 없는 쓰기) = 빈 맵 · Map = 얕은 변환 · 그 밖 = [ApiUnexpectedShape].
  static Map<String, dynamic> asMap(ApiFn f, Object? raw) {
    if (raw == null) return <String, dynamic>{};
    if (raw is Map) return Map<String, dynamic>.from(raw);
    throw ApiUnexpectedShape(f.name, raw.runtimeType.toString());
  }

  void _afterSuccess(ApiFn f) {
    if (f.invalidates.isNotEmpty) ReadBundleHub.instance.invalidate(f.invalidates);
  }
}
