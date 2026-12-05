// 관리자 다이얼로그(당일 명단 · 업무별 현황)의 **직전 결과 한 벌**을 이 앱 실행의
//   메모리에만 잠깐 보관한다 — 같은 사업장·같은 날짜를 다시 열 때 그 결과를 먼저 보여 주고(잠금 상태),
//   뒤에서 서버를 다시 읽어 새 결과로 바꾼다(stale-while-revalidate).
//
//   계약
//   · 보관 = 메모리만(디스크·SharedPreferences 0). 로그아웃(`SensitiveCacheCleanup.onSignOut`)에서 전부 지운다.
//   · 키 = 로그인 uid + 사업장 + KST 날짜(+ 화면별 범위) — 다른 계정·사업장·날짜의 값을 쓰지 않는다.
//   · 신선도 = [maxAge] 안의 값만 꺼낸다. 오래된 값은 꺼내지 않고 지운다.
//   · 꺼낸 값은 **보여 주기만** 한다 — 화면은 새로 읽기가 끝날 때까지 누르기를 잠그고, 새로 읽기가 실패하면
//     그 값을 버리고 기존 실패 화면으로 간다(모름을 이전 값으로 덮지 않는다 · UNKNOWN ≠ 이전 값).
//   · 항목 수 상한 [maxEntries] — 넘으면 가장 오래 쓰지 않은 것부터 버린다.
import 'package:flutter/foundation.dart';

import '../time/time.dart';

class DialogSnapshot<T> {
  const DialogSnapshot(this.value, this.savedAt);
  final T value;

  /// 이 값을 서버에서 읽어 앉힌 시각(기기 시각).
  final DateTime savedAt;
}

class DialogSnapshotCache {
  DialogSnapshotCache._();

  static const Duration maxAge = Duration(minutes: 30);
  static const int maxEntries = 8;

  static final Map<String, DialogSnapshot<Object>> _entries = <String, DialogSnapshot<Object>>{};

  /// 시험 주입점 — 주입 읽기 경계를 쓰는 시험에서도 이 캐시를 켠다(기본: 운영 읽기일 때만 켠다).
  ///   운영 코드는 이 값을 쓰지 않는다(읽기만 — 다이얼로그의 켜짐 판정).
  static bool debugForceEnabled = false;

  /// 시험 주입점 — 지금 시각(없으면 앱 시계).
  @visibleForTesting
  static DateTime Function()? debugClock;

  static DateTime _now() => (debugClock ?? AppClock.now)();

  static String key(String scope, String uid, String businessId, DateTime kstDay,
          [String extra = '']) =>
      '$scope|$uid|$businessId|${kstDay.year}-${kstDay.month}-${kstDay.day}|$extra';

  static DialogSnapshot<T>? read<T extends Object>(String key) {
    final e = _entries[key];
    if (e == null) return null;
    if (_now().difference(e.savedAt) > maxAge || e.value is! T) {
      _entries.remove(key);
      return null;
    }
    // 최근 사용 순서 갱신.
    _entries.remove(key);
    _entries[key] = e;
    return DialogSnapshot<T>(e.value as T, e.savedAt);
  }

  static void write<T extends Object>(String key, T value) {
    _entries.remove(key);
    _entries[key] = DialogSnapshot<Object>(value, _now());
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  static void remove(String key) => _entries.remove(key);

  /// 로그아웃·시험 정리.
  static void clearAll() => _entries.clear();

  @visibleForTesting
  static int get length => _entries.length;
}
