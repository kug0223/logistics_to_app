// [F2] 공고 목록 READ scope 계약 — 원문 확인 공용 도우미.
//
//   R6 J24 로 `WorkforceController._scopeOf` 의 판정 본문(역할별 return 세 줄)이
//   `_scopeOfStatic` → `AdminPermissions.scope(Perm.manageTo)` 위임으로 옮겨졌다.
//   posting_* 시험 다섯 파일이 옛 본문 문자열을 각자 고정하고 있어 같은 뿌리로 깨졌다 —
//   같은 뜻(슈퍼관리자 = 전체 · 사장 = 관리 목록 · 서브관리자 = 공고 권한 확인 배정 + 확인 못 한 배정)을
//   현 정본 위치에서 한 번에 본다. 단언은 약화하지 않는다(역할 셋 + 위임 + 권한 플래그 모두 요구).
import 'dart:io';

String _flat(String s) => s
    .split(RegExp(r'\r?\n'))
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n')
    .replaceAll(RegExp(r'\s+'), ' ');

const _ctrlPath = 'lib/controllers/workforce_controller.dart';
const _apPath = 'lib/permissions/admin_permissions.dart';

class PostingScopeContract {
  PostingScopeContract._(this.ctrl, this.ap);

  factory PostingScopeContract.read() => PostingScopeContract._(
        _flat(File(_ctrlPath).readAsStringSync()),
        _flat(File(_apPath).readAsStringSync()),
      );

  /// 주석을 뺀 한 줄(공백 하나) 원문.
  final String ctrl;
  final String ap;

  /// 인스턴스 `_scopeOf` 는 정본 `_scopeOfStatic` 하나로 위임한다(계산이 한 곳).
  bool get singleResolver =>
      ctrl.contains('({List<String>? ids, List<String> unresolved}) _scopeOf( UserModel user, UserProvider up) => _scopeOfStatic(user, up);') &&
      ctrl.contains('final s = AdminPermissions.fromUserProvider(up).scope(Perm.manageTo); '
          'return (ids: s.ids, unresolved: s.unresolved);');

  /// 슈퍼관리자 = 전체(ids null — 서버가 전체를 조회).
  bool get superAdminAll =>
      ap.contains('case AdminRole.superAdmin: return const PermScope(ids: null);');

  /// 사장 = 관리 사업장 목록(managedBusinessIds) 그대로.
  bool get ownerManaged =>
      ap.contains('case AdminRole.owner: return PermScope(ids: facts.ownedIds);') &&
      ap.contains('ownedIds: List.unmodifiable(u.managedBusinessIds)');

  /// 서브관리자 = 배정 중 공고 권한(canManageTo)이 확인된 곳 + 확인하지 못한 곳(unresolved · 거부 아님).
  bool get subAdminByCanManageTo =>
      ap.contains('Perm.manageTo => p.canManageTo') &&
      ap.contains('for (final id in facts.assignedIds) { final c = check(perm, id); '
          'if (c == PermissionCheck.allowed) { allowed.add(id); } else if (c.isPending) { unresolved.add(id); } }') &&
      ap.contains('return PermScope(ids: List.unmodifiable(allowed), unresolved: List.unmodifiable(unresolved));');

  /// 역할 셋 + 단일 위임 전부.
  bool get all => singleResolver && superAdminAll && ownerManaged && subAdminByCanManageTo;
}
