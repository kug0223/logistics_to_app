import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../api/api_error_classifier.dart' show apiErrorOf, classifyApiError;
import '../api/api_fn.dart';
import '../api/api_transport.dart';
import '../api/generated/api_fns.dart';
import '../utils/perf_log.dart';
import 'session_epoch.dart';
import '../api/api_code.dart';

// ═══════════════════════════════════════════════════════════
// [bundle3 · 2026-12-02] 읽기 묶음 — 탭·화면 첫 진입의 흩어진 읽기 callable 을 한 왕복으로 미리 받는다
// ═══════════════════════════════════════════════════════════
//
//   · 화면이 첫 진입 때 **나갈 호출들**(이름 + 인자)을 미리 알려 준다(`prefetch`). 서버에 callableGetReadBundle 이 있으면
//     한 번의 호출로, 없으면(구서버 not-found) 그 호출들을 **동시에 개별로** 미리 보낸다.
//   · 화면의 원래 읽기 경계는 그대로 부른다 — 경계가 같은 이름·같은 인자의 결과를 한 번 꺼내 쓰고(`takeOr`),
//     맞는 것이 없으면 원래 개별 호출이다. 그래서 해석·판정·화면 코드는 바뀌지 않는다.
//   · 항목 결과 = 기존 endpoint 응답 그대로(서버가 같은 handler 를 부른다). 실패 항목은 같은 code 의 예외 —
//     빈 값으로 바꾸지 않는다. 일시 오류(internal·unavailable·deadline 등)는 원래 개별 호출로 한 번 더 간다.
//   · 꺼내는 조건: 같은 계정 · 아직 꺼내지 않음 · 도착 뒤 [freshFor] 안. 화면은 첫 읽기가 끝나면 `release` 로
//     남은 것을 버린다(늦게 다시 읽는 새로고침이 미리 받은 값을 받지 않게).
//
//   · 세션: 출발 때 uid + 세션 세대([SessionEpoch])를 잡고, 응답 도착 · 파생 callback · 꺼내 쓰기 완료에서 다시 본다.
//     세션이 바뀌었으면(계정 전환 · 로그아웃 · 같은 계정 새 세션) 응답을 반환·주입하지 않고, 기다리던 쪽은
//     [ReadBundleSessionChanged] 로 끝난다 — 새 계정으로 원래 호출을 대신 보내지 않는다(옛 loader 재생 0).
//   · 해제: release 된 prefetch 의 파생 callback 은 부르지 않고, 이미 꺼내 기다리던 쪽은 원래 호출로 간다(같은 세션).
//   · 도메인 무효화: 출퇴근 · 지원/취소/확정 · 관리자 변경이 [invalidate] 로 그 이름(fn)의 세대를 올리고 슬롯을 버린다.
//     세대는 prefetch **출발 때** 슬롯에 묶이고, 꺼낼 때 · 기다림이 끝날 때 다시 본다 — 변경 전에 출발한 응답은
//     쓰이지 않고(원래 호출로 새로 읽는다), 따라서 호출부의 캐시에도 들어가지 않는다.
//   · 파생 결과(onDerived · arrived)도 같은 세대 규칙 — 파생 이름과 그 원천 항목 이름의 도메인 세대를
//     **출발 때** 묶고, 도착 때 하나라도 바뀌었으면(무효화) 그 파생 결과를 버린다(옛 명단 유래 이름 주입 0).

/// 묶음 항목 하나 — [fn] = 기존 callable 이름, [data] = 그 호출 인자(원래 호출과 **같은 맵**).
class ReadBundleItem {
  const ReadBundleItem(this.fn, this.data);
  final String fn;
  final Map<String, dynamic> data;
}

/// 파생 항목 — 서버만 만들 수 있는 결과(같은 묶음 앞 항목에 기대는 것). 구서버·개별 대체에서는 없다(null).
class ReadBundleDerived {
  const ReadBundleDerived(this.name, this.fn, this.data, {this.fromItems = const []});
  final String name;
  final String fn;
  final Map<String, dynamic> data;

  /// 서버 data['from'] 에 들어갈 앞 항목들(같은 prefetch 의 items 안).
  final List<ReadBundleItem> fromItems;
}

/// [F317-SESSION] 세션이 바뀌어 옛 세션의 미리 받은 응답을 버렸다 — 기다리던 옛 loader 는 여기서 끝난다.
///   새 세션 계정으로 원래 호출을 대신 보내지 않는다. 화면은 이미 떠났거나(로그아웃) 새 세션이 다시 읽는다.
class ReadBundleSessionChanged implements Exception {
  const ReadBundleSessionChanged(this.fn);
  final String fn;
  @override
  String toString() => 'ReadBundleSessionChanged($fn)';
}

/// prefetch 한 번의 주인 — release 되면 파생 callback · 기다리던 소비가 이 표시를 본다.
class _Owner {
  bool released = false;
}

class _Slot {
  _Slot(this.uid, this.owner, this.fn, this.sessionEpoch, this.fnEpoch);
  final String uid;
  final _Owner owner;
  final String fn;

  /// 출발 때의 세션 세대.
  final int sessionEpoch;

  /// 출발 때의 도메인 세대(이 fn 의 [ReadBundleHub.invalidate] 횟수).
  final int fnEpoch;
  final Completer<Map<String, dynamic>?> done = Completer<Map<String, dynamic>?>();
  DateTime? arrivedAt;
}

/// prefetch 결과 손잡이 — [derived] 는 파생 이름 → 성공 data(없거나 실패면 빠진다).
class ReadBundleHandle {
  ReadBundleHandle._(this._hub, this._owner, this.arrived);
  final ReadBundleHub _hub;
  final _Owner _owner;

  /// 묶음(또는 개별 대체)이 모두 도착한 순간에 끝난다. 값 = 파생 결과.
  final Future<Map<String, Map<String, dynamic>>> arrived;

  /// 이 prefetch 가 남긴(아직 꺼내지 않은) 항목을 버린다. 파생 callback 도 더 부르지 않는다.
  void release() => _hub._releaseOwner(_owner);
}

class ReadBundleHub {
  ReadBundleHub._() {
    // [F317-SESSION] 세션 세대가 오르는 순간(로그아웃 시작 · 계정 전환) 남은 슬롯을 동기로 버린다.
    SessionEpoch.addListener(_onSessionChanged);
  }
  static final ReadBundleHub instance = ReadBundleHub._();

  static const Duration freshFor = Duration(seconds: 15);
  static const int maxItems = 40;

  /// [bundle7 · 감사317 §5 후보③] 신분증 상태 일괄 판정(쓰기 0) — 묶음 전용 이름. 개별 endpoint 가 따로 없다.
  static const String idCardViewFn = 'idCardAccessBatchView';

  /// [bundle7] 묶음 전용 이름 → 묶음이 없을 때(구서버 · 전체 실패) 같은 응답을 주는 기존 개별 callable.
  ///   idCardAccessBatchView 의 개별 대체는 callableCheckIdCardAccessBatch(같은 판정 + 예전 만료 정리 쓰기)다.
  static const Map<String, String> individualFnOf = {idCardViewFn: 'callableCheckIdCardAccessBatch'};

  /// [J10 · R6-T1b] 묶음 전용 · **개별 대체 없음** — 앱 Firestore 직접 읽기를 대신하는 서버 읽기(flex 슬롯 · 업무 유형).
  ///   묶음이 없거나(구 서버) 실패하면 개별로 부르지 않고 '미리 받지 않음'으로 끝낸다 — 꺼내는 쪽이 기존 직접 읽기로.
  static const Set<String> directReadOnlyFns = {'flexSlotsView', 'workTypesView'};

  /// null = 모름 · false = 서버에 묶음 함수가 없다(이 실행에서는 개별 대체).
  bool? _supported;
  final Map<String, _Slot> _slots = {};
  int _gen = 0;

  /// [F317-INVALIDATION] fn → 도메인 세대(무효화 횟수).
  final Map<String, int> _fnEpoch = {};

  @visibleForTesting
  Future<Map<String, dynamic>> Function(String fn, Map<String, dynamic> payload)? debugCall;
  @visibleForTesting
  String? Function()? debugUid;
  @visibleForTesting
  void debugReset() {
    _supported = null;
    _slots.clear();
    _fnEpoch.clear();
    debugCall = null;
    debugUid = null;
  }

  @visibleForTesting
  bool? get debugSupported => _supported;
  @visibleForTesting
  int get debugSlotCount => _slots.length;
  @visibleForTesting
  int debugFnEpoch(String fn) => _fnEpoch[fn] ?? 0;

  String? _currentUid() {
    final f = debugUid;
    if (f != null) return f();
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  void _onSessionChanged() {
    // 이미 꺼내 기다리는 소비는 슬롯 completer 를 들고 있다 — 완료 때 세션을 다시 보고 끝난다.
    _slots.clear();
  }

  /// 슬롯이 출발한 세션이 아직 지금 세션인가(uid · 세션 세대).
  bool _sessionAlive(String uid, int sessionEpoch) =>
      sessionEpoch == SessionEpoch.current && uid == _currentUid();

  /// [F317-INVALIDATION] 이 이름들의 미리 받은(또는 받는 중인) 결과를 쓰지 않게 한다 — 기존 도메인 캐시 무효화
  ///   (출퇴근 · 지원/취소/확정 · 관리자 변경)와 **같은 순간** 부른다. 세대를 올리고 남은 슬롯을 버린다.
  ///   이미 꺼내 기다리는 쪽은 완료 때 세대가 달라진 것을 보고 원래 호출로 새로 읽는다.
  ///   uid 를 가리지 않는다(넓게 버림 = 원래 호출 1회 · 옛 값 사용 0).
  void invalidate(Iterable<String> fns) {
    final set = fns.toSet();
    if (set.isEmpty) return;
    for (final fn in set) {
      _fnEpoch[fn] = (_fnEpoch[fn] ?? 0) + 1;
    }
    _slots.removeWhere((_, s) => set.contains(s.fn));
  }

  /// 같은 호출인지 가르는 열쇠 — 이름 + 인자(키 정렬 JSON).
  static String keyOf(String fn, Map<String, dynamic> data) => '$fn|${_canon(data)}';

  static String _canon(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => '$k').toList()..sort();
      return '{${keys.map((k) => '${jsonEncode(k)}:${_canon(v[k])}').join(',')}}';
    }
    if (v is List) return '[${v.map(_canon).join(',')}]';
    return jsonEncode(v);
  }

  /// 묶음·개별 대체 호출의 시간 한도 — 묶음 함수와 같은 60초(개별 대체도 같은 한도로 미리 받는다).
  static const Duration _callTimeout = Duration(seconds: 60);

  static final Map<String, ApiFn> _specByName = {for (final f in ApiFns.all) f.name: f};

  /// 서버 호출은 창구(ApiTransport) 한 경로로 — 묶음 재경유 없이 직접(callRaw).
  ///   명세에 없는 이름은 같은 읽기 값으로 부른다(이 허브가 부르는 이름은 모두 읽기 묶음 대상·그 개별 대체).
  Future<Map<String, dynamic>> _call(String fn, Map<String, dynamic> payload) async {
    final fake = debugCall;
    if (fake != null) return fake(fn, payload);
    final spec = _specByName[fn] ??
        ApiFn(fn, domain: ApiDomain.home, kind: ApiKind.read, timeoutSec: _callTimeout.inSeconds);
    final d = await ApiTransport.instance.callRaw(spec, payload, timeout: _callTimeout);
    return d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{};
  }

  /// 첫 진입 호출들을 미리 받는다. 같은 열쇠가 이미 기다리고 있으면 새 것으로 바꾼다.
  ///   [onDerived] 는 파생 결과를 **항목을 꺼내 쓰는 쪽보다 먼저** 받는다(예: 이름 캐시 채우기 — 명단 뒤 이름 조회가 캐시를 보게).
  ///   [F317] 같은 세션 · release 전일 때만 부른다.
  ///   [individualFallback] = 묶음 함수가 없을 때(구서버) 항목들을 동시에 개별로 미리 보낼지. false 면 미리 받기를 접고
  ///   각 loader 가 원래 순서·동시성대로 부른다(예: 급여 월 집계는 원래 3개씩 — 콜드 함수에 한꺼번에 몰면 더 느렸다).
  ReadBundleHandle prefetch(List<ReadBundleItem> items,
      {List<ReadBundleDerived> derived = const [],
      String perfCall = 'readBundle',
      bool individualFallback = true,
      void Function(Map<String, Map<String, dynamic>> derived)? onDerived}) {
    final owner = _Owner();
    final uid = _currentUid();
    final sessionEpoch = SessionEpoch.current;
    if (uid == null || items.isEmpty) {
      return ReadBundleHandle._(this, owner, Future.value(const {}));
    }
    // [F317] 이 prefetch 의 결과를 아직 써도 되는가 — 같은 세션 · release 전.
    bool alive() => !owner.released && _sessionAlive(uid, sessionEpoch);
    // 같은 열쇠 중복 제거 · 상한
    final uniq = <String, ReadBundleItem>{};
    for (final it in items) {
      if (uniq.length >= maxItems) break;
      uniq.putIfAbsent(keyOf(it.fn, it.data), () => it);
    }
    // [F318] 파생 항목이 기대는 이름들(파생 fn · 원천 항목 fn)의 도메인 세대 — 출발 때 묶는다.
    final derivedFnEpochs = <String, int>{
      for (final d in derived)
        for (final fn in [d.fn, ...d.fromItems.map((f) => f.fn)]) fn: _fnEpoch[fn] ?? 0,
    };
    bool derivedFresh(ReadBundleDerived d) => [d.fn, ...d.fromItems.map((f) => f.fn)]
        .every((fn) => (_fnEpoch[fn] ?? 0) == derivedFnEpochs[fn]);
    final slots = <String, _Slot>{};
    for (final e in uniq.entries) {
      final fn = e.value.fn;
      // 도메인 세대는 **출발 때** 묶는다 — 출발 뒤 무효화되면 이 슬롯은 쓰이지 않는다.
      final s = _Slot(uid, owner, fn, sessionEpoch, _fnEpoch[fn] ?? 0);
      _slots[e.key] = s;
      slots[e.key] = s;
    }
    void finish(String k, Map<String, dynamic>? r) {
      final s = slots[k]!;
      // clock-ok: 경과 측정(미리 받은 결과의 신선도 [freshFor] — 업무 판정·표시에 쓰지 않음)
      s.arrivedAt = DateTime.now();
      if (!s.done.isCompleted) s.done.complete(r);
    }

    Future<Map<String, Map<String, dynamic>>> viaIndividual() async {
      // [F317-SESSION] 묶음이 실패한 사이 세션이 바뀌었으면 옛 요청을 새 계정으로 다시 보내지 않는다.
      if (!individualFallback || !_sessionAlive(uid, sessionEpoch)) {
        for (final k in uniq.keys) {
          finish(k, null); // 미리 받지 않음 — 꺼내는 쪽이 원래 호출로(세션이 바뀌었으면 거기서 끝난다)
        }
        return const {};
      }
      await Future.wait(uniq.entries.map((e) async {
        if (directReadOnlyFns.contains(e.value.fn)) {
          finish(e.key, null); // [J10] 개별 대체 없음 — 꺼내는 쪽이 기존 직접 읽기로
          return;
        }
        try {
          final d = await _call(individualFnOf[e.value.fn] ?? e.value.fn, e.value.data);
          finish(e.key, {'ok': true, 'data': d});
        } on FirebaseFunctionsException catch (x) {
          finish(e.key, {'ok': false, 'code': x.code, 'message': x.message});
        } catch (_) {
          finish(e.key, null); // 모름 — 꺼내는 쪽이 원래 개별 호출로
        }
      }));
      return const {};
    }

    Future<Map<String, Map<String, dynamic>>> run() async {
      if (_supported == false) return viaIndividual();
      final generation = '$uid#${++_gen}';
      final keys = uniq.keys.toList();
      final kOf = <String, String>{for (var i = 0; i < keys.length; i++) keys[i]: 'i$i'};
      final derivedOk = derived.where((d) => d.fromItems.every((f) => kOf.containsKey(keyOf(f.fn, f.data)))).toList();
      final payload = <String, dynamic>{
        'generation': generation,
        'items': [
          for (final k in keys) {'k': kOf[k], 'fn': uniq[k]!.fn, 'data': uniq[k]!.data},
          for (var j = 0; j < derivedOk.length; j++)
            {
              'k': 'd$j',
              'fn': derivedOk[j].fn,
              'data': {
                ...derivedOk[j].data,
                'from': [for (final f in derivedOk[j].fromItems) kOf[keyOf(f.fn, f.data)]],
              },
            },
        ],
      };
      Map<String, dynamic> data;
      try {
        data = await PerfLog.timed('PERF_TAB.call', perfCall, () => _call('callableGetReadBundle', payload));
      } on FirebaseFunctionsException catch (e) {
        // 서버에 묶음 함수가 없다 = 없음(not-found) 또는 미구현(unimplemented — 분류표에서는 '예상 밖'이라 코드로 본다).
        if (classifyApiError(e).isNotFound || e.code == ApiCode.unimplemented) {
          _supported = false;
          debugPrint('ℹ️ [읽기 묶음] 서버에 묶음 함수가 없다 — 이 실행에서는 동시 개별 호출');
        } else {
          debugPrint('⚠️ [읽기 묶음] 전체 실패(${e.code}) — 이번에는 동시 개별 호출');
        }
        return viaIndividual();
      } catch (e) {
        debugPrint('⚠️ [읽기 묶음] 전체 실패 — 이번에는 동시 개별 호출: $e');
        return viaIndividual();
      }
      if (data['version'] != 1 || data['uid'] != uid || '${data['generation']}' != generation ||
          !_sessionAlive(uid, sessionEpoch)) {
        debugPrint('⚠️ [읽기 묶음] 다른 계정/옛 회차/옛 세션 응답 — 버리고 개별 경로');
        for (final k in keys) {
          finish(k, null);
        }
        return const {};
      }
      _supported = true;
      final results = data['results'] is Map ? Map<String, dynamic>.from(data['results'] as Map) : const {};
      final out = <String, Map<String, dynamic>>{};
      for (var j = 0; j < derivedOk.length; j++) {
        final r = results['d$j'];
        if (r is Map && r['ok'] == true && r['data'] is Map) {
          // [F318] 출발 뒤 그 원천이 무효화됐으면 이 파생 결과는 옛 값이다 — 버린다(쓰는 쪽은 개별 경로로 읽는다).
          if (!derivedFresh(derivedOk[j])) {
            debugPrint('ℹ️ [읽기 묶음] 파생 ${derivedOk[j].name} — 출발 뒤 무효화됨, 버림');
            continue;
          }
          out[derivedOk[j].name] = Map<String, dynamic>.from(r['data'] as Map);
        }
      }
      // [F317-SESSION] 파생 주입(이름 캐시 등)은 같은 세션 · release 전일 때만.
      if (out.isNotEmpty && onDerived != null && alive()) {
        try {
          onDerived(out);
        } catch (e) {
          debugPrint('⚠️ [읽기 묶음] 파생 결과 처리 실패(무시 · 개별 경로가 읽는다): $e');
        }
      }
      for (final k in keys) {
        final r = results[kOf[k]];
        finish(k, r is Map ? Map<String, dynamic>.from(r) : null);
      }
      return out;
    }

    final arrived = run().catchError((Object e) {
      for (final k in slots.keys) {
        finish(k, null);
      }
      return <String, Map<String, dynamic>>{};
    });
    return ReadBundleHandle._(this, owner, arrived);
  }

  void _releaseOwner(_Owner owner) {
    owner.released = true;
    _slots.removeWhere((_, s) => identical(s.owner, owner));
  }

  /// 다시 불러도 같은 답인 실패(권한·입력·없음)는 그대로 던지고, 그 밖(일시·예상 밖)은 원래 개별 호출로 다시 —
  ///   판정은 오류 분류표 한 곳(A4 `apiErrorOf(...).isRetryable`).
  static bool _retryable(String code) => apiErrorOf(code: code).isRetryable;

  /// 단건 호출을 묶음 함수로 보낸다 — 이미 데워진 묶음 인스턴스를 같이 쓰게(따로 콜드를 치르지 않게).
  ///   결과·오류 의미는 [takeOr] 와 같다. 구서버면(이 실행에서 확인됨) 바로 [direct].
  ///   [bundle7] 같은 이름·인자를 화면이 이미 미리 받고 있으면(같은 묶음 왕복에 실렸으면) 새 묶음을 보내지 않고 그것을 꺼낸다.
  Future<Map<String, dynamic>> viaBundle(
      String fn, Map<String, dynamic> data, Future<Map<String, dynamic>> Function() direct,
      {String perfCall = 'readBundle'}) {
    if (_supported == false || _currentUid() == null) return direct();
    if (_slots.containsKey(keyOf(fn, data))) return takeOr(fn, data, direct);
    final h = prefetch([ReadBundleItem(fn, data)], perfCall: perfCall);
    return takeOr(fn, data, direct).whenComplete(h.release);
  }

  /// 같은 이름·인자의 미리 받은 결과를 한 번 꺼낸다(기존 응답 data 그대로). 없으면 [direct].
  ///   [F317] 꺼낼 때: 다른 세션 · 지난 도메인 세대 · 오래된 슬롯이면 버리고 [direct](지금 세션의 호출).
  ///   기다림이 끝날 때: 세션이 바뀌었으면 [ReadBundleSessionChanged](새 계정으로 대신 부르지 않는다) ·
  ///   release 되었거나 도메인 세대가 바뀌었으면 [direct](같은 세션 — 새로 읽는다).
  Future<Map<String, dynamic>> takeOr(
      String fn, Map<String, dynamic> data, Future<Map<String, dynamic>> Function() direct) {
    if (_slots.isEmpty) return direct();
    final key = keyOf(fn, data);
    final s = _slots[key];
    if (s == null) return direct();
    final arrived = s.arrivedAt;
    if (!_sessionAlive(s.uid, s.sessionEpoch) ||
        (_fnEpoch[s.fn] ?? 0) != s.fnEpoch ||
        // clock-ok: 경과 측정(신선도 TTL)
        (arrived != null && DateTime.now().difference(arrived) > freshFor)) {
      _slots.remove(key);
      return direct();
    }
    _slots.remove(key);
    return s.done.future.then((r) {
      if (!_sessionAlive(s.uid, s.sessionEpoch)) throw ReadBundleSessionChanged(fn);
      if (s.owner.released || (_fnEpoch[s.fn] ?? 0) != s.fnEpoch) return direct();
      if (r == null) return direct();
      if (r['ok'] == true) {
        final d = r['data'];
        return d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{};
      }
      final code = '${r['code'] ?? 'unknown'}';
      if (_retryable(code)) return direct();
      throw FirebaseFunctionsException(code: code, message: r['message'] as String? ?? 'readBundle:$fn');
    });
  }
}
