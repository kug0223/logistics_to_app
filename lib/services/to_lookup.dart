import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../api/api_result.dart' show ApiError;
import '../models/core/to_model.dart';
import 'session_epoch.dart';

// ═══════════════════════════════════════════════════════════
// 공고 단건 조회 결과 — 왜 못 읽었는지를 버리지 않는다
// ═══════════════════════════════════════════════════════════
//
//   예전 `getTOOrFailure` 는 권한 거절(permission-denied)과 일시 실패(연결·시간 초과)를 `failed: true` 하나로 합쳤다.
//   그래서 내 지원 화면은 권한 때문에 볼 수 없는 공고에도 '새로고침하면 다시 보여요'를 약속했고(지켜지지 않는 약속),
//   매 진입마다 같은 공고를 다시 읽어 같은 거절을 받았다(저장 근로자 로그 3개 각 4건).
//
//   · 판정은 바꾸지 않는다 — 읽기 권한은 서버 규칙이 정한다. 여기서는 **결과의 종류**만 보존한다.
//   · 권한 거절은 '지금 볼 수 없다'는 사실일 뿐이다 — 영구 숨김·비공개·삭제라고 단정하지 않는다(권한은 돌아올 수 있다).

/// 단건 공고 조회 결과의 종류.
enum TOLookupKind {
  /// 문서 있음 · 삭제 아님.
  found,

  /// 문서 없음 또는 소프트 삭제.
  missing,

  /// 읽기 권한 거절(permission-denied) — 지금 이 계정으로는 볼 수 없다.
  denied,

  /// 그 밖의 읽기 실패(연결 · 시간 초과 · 모름) — 다시 읽으면 될 수 있다.
  failed,

  /// [J18] 인증 실패(unauthenticated) — 로그인 세션이 없거나 만료됐다. 권한 거절과 다르고 영구 비공개·삭제도 아니다.
  ///   세션 음성 기억에 넣지 않는다 — 재인증·세션 변경·명시 새로고침 때 다시 읽는다.
  unauthenticated,
}

class TOLookup {
  const TOLookup.found(TOModel this.to) : kind = TOLookupKind.found;
  const TOLookup.missing()
      : to = null,
        kind = TOLookupKind.missing;
  const TOLookup.denied()
      : to = null,
        kind = TOLookupKind.denied;
  const TOLookup.failed()
      : to = null,
        kind = TOLookupKind.failed;
  const TOLookup.unauthenticated()
      : to = null,
        kind = TOLookupKind.unauthenticated;

  final TOModel? to;
  final TOLookupKind kind;

  /// 예전 `(to, failed)` 모양과 같은 뜻 — 권한 거절 · 인증 실패 · 일시 실패 모두 '못 읽음'.
  bool get failed => kind == TOLookupKind.denied || kind == TOLookupKind.failed || kind == TOLookupKind.unauthenticated;

  /// 예전 모양(종류 없음)을 받는 읽기 경계(시험 대역 등) — 못 읽음은 **일시 실패**로 둔다(예전 화면 의미 그대로).
  static TOLookup fromLegacy(({TOModel? to, bool failed}) r) {
    final to = r.to;
    if (to != null) return TOLookup.found(to);
    return r.failed ? const TOLookup.failed() : const TOLookup.missing();
  }

  @override
  String toString() => 'TOLookup($kind${to == null ? '' : ' ${to!.id}'})';
}

/// 공고 읽기 예외 → 종류. `permission-denied` = 권한 거절 · `unauthenticated` = 인증 실패(J18 · 권한 거절과 구분) ·
/// 그 밖(연결 · 시간 초과 · 모름)은 일시 실패다.
///   분류는 앱 공통 분류기(ApiError) — Firestore 예외만 종류를 나누고, 그 밖 예외는 예전처럼 일시 실패.
TOLookupKind classifyTOReadError(Object error) {
  if (error is! FirebaseException) return TOLookupKind.failed;
  final e = ApiError.from(error);
  if (e.isUnauthenticated) return TOLookupKind.unauthenticated;
  if (e.isDenied) return TOLookupKind.denied;
  return TOLookupKind.failed;
}

/// 권한 거절된 공고 id 의 **세션 단위** 음성 기억(메모리 전용).
///
///   · 같은 로그인 세션([SessionEpoch]) · 같은 계정 안에서만 유효하다. 세션 세대가 바뀌면(로그아웃 · 계정 전환 ·
///     같은 계정 새 로그인) 전부 버린다 — 권한이 바뀌었을 수 있으니 다시 확인한다.
///   · 사용자가 직접 새로고침하면([clearFor]) 그 계정의 기억을 버리고 다시 읽는다.
///   · 디스크·Firestore 에 저장하지 않는다(영구 숨김 판단 0). 앱을 다시 켜면 다시 확인한다.
class TODeniedSessionCache {
  TODeniedSessionCache._();

  /// '$uid|$toId' → 기록한 세션 세대.
  static final Map<String, int> _denied = {};
  static bool _listening = false;

  static void _ensureListening() {
    if (_listening) return;
    _listening = true;
    SessionEpoch.addListener(_onSessionChanged);
  }

  static void _onSessionChanged() => _denied.clear();

  static String _key(String uid, String toId) => '$uid|$toId';

  /// 이 세션 · 이 계정에서 이미 권한 거절을 받은 공고인가.
  static bool isDenied(String uid, String toId) {
    final at = _denied[_key(uid, toId)];
    if (at == null) return false;
    if (at != SessionEpoch.current) {
      _denied.remove(_key(uid, toId));
      return false;
    }
    return true;
  }

  static void markDenied(String uid, String toId) {
    _ensureListening();
    _denied[_key(uid, toId)] = SessionEpoch.current;
  }

  /// 다시 읽혔다(권한이 돌아왔다) — 기억을 지운다.
  static void forget(String uid, String toId) => _denied.remove(_key(uid, toId));

  /// 사용자의 명시적 새로고침 — 그 계정의 기억을 모두 버린다.
  static void clearFor(String uid) => _denied.removeWhere((k, _) => k.startsWith('$uid|'));

  @visibleForTesting
  static int get debugCount => _denied.length;

  @visibleForTesting
  static void debugReset() => _denied.clear();
}
