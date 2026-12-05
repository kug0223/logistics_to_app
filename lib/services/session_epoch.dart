import 'package:flutter/foundation.dart';

// ═══════════════════════════════════════════════════════════
// 세션 세대(epoch) — 로그인 세션 하나를 가르는 번호
// ═══════════════════════════════════════════════════════════
//
//   uid 만으로는 "같은 사람의 다른 세션"(로그아웃 → 같은 계정 재로그인)을 구분하지 못한다.
//   그래서 늦게 도착한 옛 세션의 응답이 새 세션의 캐시·화면에 들어갈 수 있었다(감사317 F317-SESSION).
//
//   · 로그아웃 **시작** 순간([bump]) 과 인증 사용자 전환([observeAuthUid] — uid 가 바뀐 순간)에 동기로 올린다.
//   · 읽기 묶음 허브·사용자 이름 캐시가 요청 출발 때 값을 잡고, 응답 반환·캐시 저장 직전에 같은지 다시 본다.
//     다르면 그 응답은 옛 세션 것이다 — 반환·저장하지 않고, 새 세션 계정으로 다시 부르지도 않는다.
//   · 값을 올리는 일만 한다(쓰기·네트워크 0). 화면·서버 판정은 바꾸지 않는다.
class SessionEpoch {
  SessionEpoch._();

  static int _value = 0;
  static String? _lastUid;
  static bool _observed = false;
  static final List<void Function()> _listeners = [];

  /// 지금 세션 세대.
  static int get current => _value;

  /// 세션이 끝나거나 바뀌었다 — 세대를 올리고 등록된 정리(허브 슬롯 버리기 등)를 동기로 부른다.
  ///   [uid] 는 바뀐 뒤 사용자(로그아웃 시작이면 null).
  static void bump({String? uid, String reason = ''}) {
    _value++;
    _lastUid = uid;
    _observed = true;
    debugPrint('🔐 [세션 세대] $_value ($reason)');
    for (final l in List.of(_listeners)) {
      try {
        l();
      } catch (e) {
        debugPrint('⚠️ [세션 세대] 정리 실패(무시): $e');
      }
    }
  }

  /// 인증 상태 이벤트(authStateChanges)에서 부른다 — uid 가 이전 관측과 다를 때만 올린다.
  ///   첫 관측(앱 시작 자동 복원)은 올리지 않는다(그 전에 출발한 요청이 없다).
  static void observeAuthUid(String? uid) {
    if (!_observed) {
      _observed = true;
      _lastUid = uid;
      return;
    }
    if (uid == _lastUid) return;
    bump(uid: uid, reason: 'auth ${_lastUid == null ? 'none' : 'user'}→${uid == null ? 'none' : 'user'}');
  }

  /// 세대가 오를 때 동기로 부를 정리 — 앱 수명 동안 한 번 등록한다(같은 함수 두 번 등록 0).
  static void addListener(void Function() l) {
    if (!_listeners.contains(l)) _listeners.add(l);
  }

  @visibleForTesting
  static void debugReset() {
    _value = 0;
    _lastUid = null;
    _observed = false;
  }
}
