import 'dart:async';
import 'dart:math';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

import '../api/api_reason.dart';

/// 서버 callable 호출 — 이름과 인자를 받아 결과 data 를 돌려준다(시험에서 바꿔 끼운다).
typedef FcmTokenCallable = Future<Object?> Function(String name, Map<String, dynamic> data);

/// [N3R · 판정303r] 이 기기의 로그인 세션 — 등록·해제 요청에 함께 실어 **서버가 수락 순서를 정한다**.
///
///   · [id]  : 로그인(초기화)마다 새로 만든다 — 서버 형식 `[A-Za-z0-9_-]{8,128}`.
///   · [seq] : 그 기기에서 **단조 증가**하는 세대. 기기에 저장해 두고 `max(저장 + 1, 지금 ms)` 로 정한다
///             (서버 인계 N_server_impl_3 §6 권고). 같은 토큰의 요청은 모두 같은 기기에서 오므로
///             세대 순서 = 실제 세션 순서다 — 서버 도착 순서·계정 단위 갱신시각에 기대지 않는다.
@immutable
class FcmSession {
  const FcmSession(this.id, this.seq);
  final String id;
  final int seq;

  // 판정 대기 J42: 시험 전용(앱 호출 0)
  static final RegExp idShape = RegExp(r'^[A-Za-z0-9_-]{8,128}$');

  /// 다음 세션. [storedSeq] 는 기기에 저장된 마지막 세대(없으면 null).
  static FcmSession next({required int? storedSeq, required int nowMs, Random? random}) {
    final r = random ?? Random.secure();
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-';
    final id = String.fromCharCodes(List.generate(24, (_) => alphabet.codeUnitAt(r.nextInt(alphabet.length))));
    final seq = max((storedSeq ?? -1) + 1, nowMs);
    return FcmSession(id, seq);
  }

  Map<String, dynamic> toPayload() => {'sessionId': id, 'sessionSeq': seq};
}

/// [N3 · AUD-11 · N3R] 이 기기 FCM 토큰의 **계정 소유** 등록·해제 — 서버 callable 하나가 단일 writer 다.
///
///   앱은 토큰 값과 이 기기 세션({sessionId, sessionSeq})만 보낸다 — users 문서의 토큰 필드를 직접 쓰지 않는다
///   (rules 가 직접 추가를 거부한다).
///
///   순서 계약(최종 판정은 서버 · 앱은 보조)
///   · 서버: 등록은 색인 없음 · 더 새 세대 · (같은 세대 ∧ 같은 세션 ∧ 닫히지 않음)일 때만 수락. 해제는 그 세션을 **닫는다** —
///     그래서 해제 뒤 늦게 도착한 같은 세션의 등록, 옛 세대의 등록은 모두 거절된다(`accepted:false`).
///     옛 세대의 늦은 해제는 새 주인을 건드리지 않는다.
///   · 앱: 등록은 세션이 그대로이고([stillValid]) Auth 사용자가 기대한 계정일 때만 보낸다.
///     해제는 진행 중인 **모든** 등록을 상한의 절반까지 기다린 뒤 보낸다(1차의 '한 칸' 대기는 여러 등록을 놓쳤다 —
///     이제 놓쳐도 서버가 닫힌 세션의 늦은 등록을 거절한다).
///   · `accepted:false` = 옛 세션의 늦은 등록 — 오류로 띄우지 않는다. `FCM_SESSION_INVALID` = 앱 버그로 기록.
///   · 탈퇴 진행 중(ACCOUNT_DELETION_IN_PROGRESS)은 조용히 건너뛴다. 로그에 토큰 원문 0.
class FcmTokenRegistrar {
  FcmTokenRegistrar({required this.call, required this.authUid});

  static const String registerCallable = 'callableRegisterFcmToken';
  static const String unregisterCallable = 'callableUnregisterFcmToken';

  final FcmTokenCallable call;

  /// 지금 Firebase Auth 사용자 uid — callable 은 이 계정으로 처리된다.
  final String? Function() authUid;

  final Set<Future<bool>> _inflight = {};

  /// 진행 중 등록 수(시험·진단용).
  @visibleForTesting
  // 판정 대기 J42: 시험 전용(앱 호출 0)
  int get inflightCount => _inflight.length;

  /// 서버에 이 기기 토큰을 [expectUid] 계정 · [session] 소유로 등록한다.
  ///   반환 = 서버가 등록을 **수락**했는가(`accepted:false`·실패·생략은 false).
  Future<bool> register(
    String token, {
    required String expectUid,
    required FcmSession session,
    required bool Function() stillValid,
  }) {
    if (token.isEmpty || !stillValid() || authUid() != expectUid) return Future.value(false);
    final f = _send(registerCallable, token, session, null);
    _inflight.add(f);
    unawaited(f.whenComplete(() => _inflight.remove(f)));
    return f;
  }

  /// 서버에서 [expectUid] 계정 · [session] 의 이 기기 토큰을 해제한다(그 세션을 닫는다). 반환 = 서버가 받아들였는가.
  ///   [timeout] 은 진행 중 등록 대기와 해제 호출을 합친 상한이다(로그아웃이 오래 멈추지 않게).
  Future<bool> unregister(String token,
      {required String expectUid, required FcmSession session, Duration? timeout}) async {
    if (token.isEmpty) return false;
    final sw = Stopwatch()..start();
    final pending = List<Future<bool>>.of(_inflight);
    if (pending.isNotEmpty) {
      try {
        final all = Future.wait(pending);
        // 상한이 있으면 그 절반까지만 기다린다 — 나머지는 해제 호출 몫이다.
        await (timeout == null ? all : all.timeout(timeout ~/ 2));
      } catch (_) {
        // 상한 안에 끝나지 않은 등록 — 해제는 그대로 보낸다. 서버가 세션을 닫으므로 늦은 등록은 거절된다.
      }
    }
    if (authUid() != expectUid) return false; // 다른 계정 세션으로 바뀌었다 — 그 계정의 토큰을 건드리지 않는다
    Duration? rest;
    if (timeout != null) {
      rest = timeout - sw.elapsed;
      if (rest <= Duration.zero) return false;
    }
    return _send(unregisterCallable, token, session, rest);
  }

  Future<bool> _send(String name, String token, FcmSession session, Duration? timeout) async {
    try {
      final f = call(name, {'token': token, ...session.toPayload()});
      final data = await (timeout == null ? f : f.timeout(timeout));
      if (name == registerCallable && data is Map && data['accepted'] == false) {
        // 옛 세션의 늦은 등록 — 서버가 순서대로 거절했다(정상 · 오류 표시 0).
        debugPrint('ℹ️ FCM 토큰 등록: 옛 세션 요청이라 서버가 받지 않음');
        return false;
      }
      return true;
    } catch (e) {
      if (isFcmDeletionInProgress(e)) return false; // 탈퇴 진행 중 — 조용히
      if (isFcmSessionInvalid(e)) {
        debugPrint('🐞 FCM 토큰 $name: FCM_SESSION_INVALID — 앱 세션 값 버그');
        return false;
      }
      debugPrint('⚠️ FCM 토큰 $name 실패(best-effort): ${e is FirebaseFunctionsException ? e.code : e.runtimeType}');
      return false;
    }
  }
}

/// 서버 공통 진입 판정의 탈퇴 진행 중 거절인가.
bool isFcmDeletionInProgress(Object e) {
  if (e is FirebaseFunctionsException) {
    final d = e.details;
    if (d is Map && d['reason'] == 'ACCOUNT_DELETION_IN_PROGRESS') return true;
    if ((e.message ?? '').contains('ACCOUNT_DELETION_IN_PROGRESS')) return true;
  }
  return false;
}

/// [N3R] 서버 세션 형식 거절(앱 버그).
bool isFcmSessionInvalid(Object e) =>
    e is FirebaseFunctionsException && e.details is Map && (e.details as Map)['code'] == ApiReason.fcmSessionInvalid;
