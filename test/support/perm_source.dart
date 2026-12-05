// 권한 장치 원문 읽기 도우미 — 원문을 고정하던 시험이 `(p) => p.canManageX` 손 람다 대신
//   공용 장치 `Perm.manageX.flagOf`(lib/permissions/admin_permissions.dart)를 볼 때, 그 장치가
//   **같은 플래그 하나를 그대로 읽는다**는 것을 함께 단언하려고 둔다(R2-T2 · 검사 의미 유지).
import 'dart:io';

/// `Perm.<perm>.flagOf` 가 읽는 MemberPermissions 필드 이름(예: manageTo → canManageTo). 못 찾으면 null.
String? permFlagOfField(String perm) {
  final src = File('lib/permissions/admin_permissions.dart').readAsStringSync();
  final start = src.indexOf('bool flagOf(MemberPermissions p) => switch (this) {');
  if (start < 0) return null;
  final end = src.indexOf('};', start);
  final body = src.substring(start, end);
  final m = RegExp('Perm\\.$perm => p\\.(\\w+),').firstMatch(body);
  return m?.group(1);
}

/// [R3-T2] `Perm.<perm>.allowedBy` 가 읽는 MemberPermissions 필드 이름(예: manageWage → canManageWage). 못 찾으면 null.
///   T1 이 손 `!perms.canManageWage` 를 `!Perm.manageWage.allowedBy(perms)` 로 옮겼다 — 같은 플래그 하나인지 함께 단언한다.
String? permAllowedByField(String perm) {
  final src = File('lib/permissions/admin_permissions.dart').readAsStringSync();
  final start = src.indexOf('bool allowedBy(MemberPermissions p) => switch (this) {');
  if (start < 0) return null;
  final end = src.indexOf('};', start);
  final body = src.substring(start, end);
  final m = RegExp('Perm\\.$perm => p\\.(\\w+),').firstMatch(body);
  return m?.group(1);
}

/// [R6-T2 · J20/J25] 관리자 홈 게이트 `_verified(up, Perm.manageX)`(AdminPermissions 사실 판정)를
///   옛 원문 시험이 고정하던 `_verified(up, (p) => p.canManageX)` 꼴로 **보이게만** 바꾼다.
///   바꿀 때 [permAllowedByField] 로 `Perm.manageX.allowedBy` 가 정말 그 플래그 하나를 읽는지 확인한다(못 찾으면 실패) —
///   게이트가 어떤 권한인지·어디 있는지를 보던 시험의 뜻은 그대로다.
String legacyPermGateView(String src) => src.replaceAllMapped(RegExp(r'_verified\(up, Perm\.(\w+)\)'), (m) {
      final field = permAllowedByField(m[1]!);
      if (field == null) throw StateError('Perm.${m[1]}.allowedBy 의 플래그를 찾지 못함');
      return '_verified(up, (p) => p.$field)';
    });

/// 관리자 홈 원문(본문·part)이면 [legacyPermGateView] 를 씌운다.
String homeGateView(String path, String src) =>
    path.startsWith('lib/screens/business_admin/business_admin_home') ? legacyPermGateView(src) : src;

/// [R6-T2 · J25] 관리자 홈 실행 직전 막힘 토스트: 옛 `ToastHelper.showWarning('<msg>')` 직접 호출 →
///   `_permBlockedToast(up, Perm.<perm>, '<msg>')`. 확인된 거부(denied)일 때 같은 문구를 같은 경고 토스트로 띄우는지
///   (helper 본문 + PermissionCheck.blockedMessage 의 denied 갈래)를 함께 확인한다 — 문구·토스트 종류 그대로.
bool homeBlockedToastPinned(String block, String perm, String msg) {
  final top = File('lib/screens/business_admin/business_admin_home_top.dart').readAsStringSync();
  final ap = File('lib/permissions/admin_permissions.dart').readAsStringSync();
  return block.contains("_permBlockedToast(up, Perm.$perm, '$msg')") &&
      top.contains('void _permBlockedToast(UserProvider up, Perm perm, String deniedMessage) {') &&
      top.contains('final m = _focusCheck(up, perm).blockedMessage(deniedMessage);') &&
      top.contains('if (m != null) ToastHelper.showWarning(m);') &&
      ap.contains('PermissionCheck.denied => deniedMessage,');
}
