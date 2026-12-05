import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/user_provider.dart';

// 관리자가 "지금 보고 있는 사업장"의 단일 출처.
//
//   · 볼 수 있는 사업장(scopeIds)은 UserProvider 가 이미 가진 목록을 그대로 읽는다
//     (사장 = managedBusinessIds · 서브관리자 = subAdminBusinessIds). 새 권한 판정은 하지 않는다.
//   · 사장: focusId 를 uid 별 저장 키 하나에 둔다(null = 전체).
//   · 서브관리자: focusId = UserProvider.effectiveBusinessId. 바꾸기는 UserProvider.switchToAdminMode 로
//     넘긴다 — 선택 저장·권한 구독은 UserProvider 가 그대로 한다(이 클래스는 따로 저장하지 않는다).
//   · 범위 밖 id 는 무시한다. 계정이 바뀌거나 로그아웃하면 메모리 값을 비우고 그 uid 의 저장값을 다시 읽는다.
//   · 옛 기기 저장값 `alfit_last_business_id`(uid 구분 없음)는 처음 한 번 읽어 옮기고 지운다 — 이 키를
//     만지는 곳은 이 파일뿐이다(test/arch/business_scope_guard_test.dart).

/// UserProvider 에서 읽은 범위 한 장. 시험은 이것을 직접 만든다.
@immutable
class AdminScopeSnapshot {
  final String? uid;
  final bool isSubAdmin;
  final List<String> scopeIds;

  /// 서브관리자일 때 UserProvider.effectiveBusinessId(선택 사업장, 없으면 첫 배정).
  final String? subAdminSelectedId;

  const AdminScopeSnapshot({
    required this.uid,
    required this.isSubAdmin,
    required this.scopeIds,
    this.subAdminSelectedId,
  });

  static const empty = AdminScopeSnapshot(uid: null, isSubAdmin: false, scopeIds: []);

  factory AdminScopeSnapshot.fromUserProvider(UserProvider up) {
    final user = up.currentUser;
    if (user == null) return empty;
    if (user.isSubAdmin) {
      return AdminScopeSnapshot(
        uid: user.uid,
        isSubAdmin: true,
        scopeIds: List.unmodifiable(user.subAdminBusinessIds),
        subAdminSelectedId: up.effectiveBusinessId,
      );
    }
    return AdminScopeSnapshot(
      uid: user.uid,
      isSubAdmin: false,
      scopeIds: user.isBusinessAdmin ? List.unmodifiable(user.managedBusinessIds) : const [],
    );
  }
}

class AdminBusinessContext extends ChangeNotifier {
  AdminBusinessContext({Future<SharedPreferences> Function()? prefs})
      : _prefs = prefs ?? SharedPreferences.getInstance;

  /// 사장 focus 저장 키 — `<prefix><uid>` 하나.
  static const storageKeyPrefix = 'alfit_admin_focus_business_id.';
  static String storageKeyFor(String uid) => '$storageKeyPrefix$uid';

  /// 옛 기기 저장 키(uid 구분 없음). 읽어 옮기고 지우기만 한다.
  @visibleForTesting
  static const legacyKey = 'alfit_last_business_id';

  final Future<SharedPreferences> Function() _prefs;

  AdminScopeSnapshot _snap = AdminScopeSnapshot.empty;
  Future<void> Function(String businessId)? _subAdminSwitch;
  String? _ownerFocus;
  int _gen = 0;
  bool _disposed = false;
  Future<void> _ready = Future.value();

  String? get uid => _snap.uid;
  bool get isSubAdmin => _snap.isSubAdmin;

  /// 볼 수 있는 사업장(UserProvider 목록 그대로 · 수정 불가).
  List<String> get scopeIds => _snap.scopeIds;

  /// 지금 보고 있는 사업장. null = 전체(사장 · 여러 사업장) 또는 범위 없음.
  String? get focusId {
    if (_snap.isSubAdmin) {
      final s = _snap.subAdminSelectedId;
      return (s != null && _snap.scopeIds.contains(s)) ? s : null;
    }
    return _ownerFocus;
  }

  bool inScope(String? id) => id != null && id.isNotEmpty && _snap.scopeIds.contains(id);

  /// 저장값 읽기가 끝나면 완료된다(시험·첫 진입용).
  Future<void> get ready => _ready;

  /// 위젯 트리의 공용 맥락(없으면 null — 시험·Provider 밖 화면).
  static AdminBusinessContext? maybeOf(BuildContext context) {
    try {
      return Provider.of<AdminBusinessContext>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// [R6 J11] 대상 없이 연 사업장 선택형 화면의 첫 사업장 — 저장값 읽기([ready])가 끝난 뒤 **지금** uid·범위로 다시 확인한
  ///   focus. 기다리는 사이 계정이 바뀌었거나 [ids] 밖이면 null(호출부의 기존 첫 사업장 규칙 그대로).
  Future<String?> settledFocusIn(List<String> ids) async {
    final u = _snap.uid;
    await _ready;
    if (_disposed || _snap.uid != u) return null;
    final f = focusId;
    return (f != null && ids.contains(f)) ? f : null;
  }

  /// [R6 J12] 화면 안 사업장 드롭다운에서 **사용자가 고른** 사업장 — 공용 focus 로 올린다(근무·통계·홈이 같은 값을 본다).
  ///   대상을 열기만 한 동작은 부르지 않는다(J11 · 열기만으로 focus 변경 0).
  static void userPicked(BuildContext context, String id) {
    final c = maybeOf(context);
    if (c != null) unawaited(c.setFocus(id));
  }

  /// Provider 연결 — main.dart 의 ChangeNotifierProxyProvider 가 UserProvider 가 바뀔 때마다 부른다.
  void attachUserProvider(UserProvider up) =>
      sync(AdminScopeSnapshot.fromUserProvider(up), subAdminSwitch: up.switchToAdminMode);

  /// 범위 갱신. 계정이 바뀌면(로그아웃 포함) 메모리 값을 비우고 새 uid 저장값을 읽는다.
  ///   알림은 마이크로태스크로 미룬다 — Provider update(빌드 중)에서 불려도 안전하게.
  void sync(AdminScopeSnapshot next, {Future<void> Function(String businessId)? subAdminSwitch}) {
    if (_disposed) return;
    _subAdminSwitch = subAdminSwitch;
    final before = focusId;
    final beforeScope = _snap.scopeIds;
    final uidChanged = next.uid != _snap.uid || next.isSubAdmin != _snap.isSubAdmin;
    _snap = next;
    if (uidChanged) {
      _ownerFocus = null;
      _gen++;
      final u = next.uid;
      _ready = (u != null && !next.isSubAdmin) ? _loadOwnerFocus(u, _gen) : Future.value();
    } else if (_ownerFocus != null && !next.scopeIds.contains(_ownerFocus)) {
      // 범위가 줄었다(사업장 회수·삭제) — 범위 밖 focus 는 전체로 되돌리고 저장값도 지운다.
      _ownerFocus = null;
      _gen++;
      final u = next.uid;
      if (u != null) unawaited(_write(u, null));
    }
    if (before != focusId || !listEquals(beforeScope, next.scopeIds)) _notifyLater();
  }

  /// 모든 사업장 선택 UI(탭 칩 · 대화상자 드롭다운 · 홈 범위 시트)가 부르는 유일한 바꾸기.
  ///   범위 밖 id 는 무시하고 false. 사장은 null(전체)을 허용, 서브관리자는 허용하지 않는다.
  Future<bool> setFocus(String? id) async {
    if (_disposed) return false;
    final norm = (id == null || id.isEmpty) ? null : id;
    if (norm != null && !_snap.scopeIds.contains(norm)) return false;
    if (_snap.isSubAdmin) {
      if (norm == null) return false;
      if (norm == focusId) return true;
      final sw = _subAdminSwitch;
      if (sw == null) return false;
      await sw(norm); // 선택 저장·권한 구독은 UserProvider 그대로. 값은 다음 sync 로 들어온다.
      return true;
    }
    final u = _snap.uid;
    if (u == null) return false;
    _gen++; // 읽는 중인 저장값보다 사용자의 선택이 이긴다.
    if (_ownerFocus != norm) {
      _ownerFocus = norm;
      notifyListeners();
    }
    await _write(u, norm);
    return true;
  }

  Future<void> _loadOwnerFocus(String u, int gen) async {
    try {
      final prefs = await _prefs();
      var v = prefs.getString(storageKeyFor(u));
      final legacy = prefs.getString(legacyKey);
      if (legacy != null) {
        if (v == null && _snap.scopeIds.contains(legacy)) {
          v = legacy;
          await prefs.setString(storageKeyFor(u), legacy);
        }
        await prefs.remove(legacyKey);
      }
      if (_disposed || gen != _gen || _snap.uid != u) return;
      if (v != null && !_snap.scopeIds.contains(v)) v = null; // 범위 밖 저장값은 무시(지우지는 않는다)
      if (v != _ownerFocus) {
        _ownerFocus = v;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('⚠️ [AdminBusinessContext] 저장값 읽기 실패(전체로 시작): $e');
    }
  }

  Future<void> _write(String u, String? v) async {
    try {
      final prefs = await _prefs();
      if (v == null) {
        await prefs.remove(storageKeyFor(u));
      } else {
        await prefs.setString(storageKeyFor(u), v);
      }
    } catch (e) {
      debugPrint('⚠️ [AdminBusinessContext] 저장 실패(메모리 값은 유지): $e');
    }
  }

  void _notifyLater() {
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
