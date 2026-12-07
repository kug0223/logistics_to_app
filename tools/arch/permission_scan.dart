// [A5 PERM · 2026-12-03] 앱 권한 판정 스캐너 — 전수 목록(tools/arch/gen_permission_inventory.dart)과
//   구조 시험(test/arch/permission_guard_test.dart)이 **같은 판정**을 쓰도록 한 곳에 둔다.
//
//   구조 시험 규칙(AdminPermissions 밖에서 직접 판단에 쓰는 곳 — 주석·문자열 제외):
//     perm_field   — 권한 플래그 직접 읽기 `.canManageTo|Workers|Wage|Contract` · `.canCancelTransfer` · `canManagePostingAnywhere`
//                    (UserProvider.can/checkCurrentBusiness/checkForBusiness/canForBusiness 의 `(p) => p.canManageX` 포함)
//     role_check   — 역할 직접 비교: `.isSuperAdmin` · `.isBusinessAdmin` · `.isAdmin` 읽기 ·
//                    `== UserRole.X` · `== 'BUSINESS_ADMIN'` 꼴 역할 문자열 비교 · `.contains('SUPER_ADMIN')`
//                    (switch 의 역할별 라벨·분기 case 는 제외 — 비교식만)
//     managed_ids  — `.managedBusinessIds` 읽기(클라이언트 값 · 인가 근거 아님 — 범위는 AdminPermissions.scope / A1 맥락)
//   제외 파일: lib/permissions/(판정의 집) · 모델 정의(user_model · business_member_model) ·
//             lib/business_scope/(A1 범위 출처 — managedBusinessIds·isBusinessAdmin 을 범위로 읽음) ·
//             가입·로그인 역할 선택(lib/screens/auth/ · lib/services/auth/ · lib/services/auth_service.dart · lib/widgets/auth/ — role_check 만).
//   UserProvider 의 전달 getter(`bool get isSuperAdmin => _currentUser?.isSuperAdmin`)는 판정이 아니라 제외.
//   허용 표식(J52 · R6-T1b): 줄 자체 또는 바로 위 **연속 주석 묶음**에 `// perm-ok: <사유>` 가 있으면 그 줄은 세지 않는다
//     (인가가 아닌 안내 내용 고르기 같은 승인 예외만 · 사유 없는 `perm-ok:` 도 표식으로 보되 리뷰에서 사유를 요구한다).
//   `.isSubAdmin` 은 대부분 범위(배정 목록 고르기)·라우팅이라 구조 시험에서 세지 않는다 — 전수 목록에는 role_getter 로 남긴다.
//   이 파일은 dart:core 와 error_scan.dart(주석·문자열 가리기)만 쓴다.
import 'error_scan.dart' show maskSource, stripCommentsOnly;

const permFlagNames = ['canManageTo', 'canManageWorkers', 'canManageWage', 'canManageContract', 'canCancelTransfer'];

final _permField = RegExp(r'(?<!\bthis)\.\s*(?:canManageTo|canManageWorkers|canManageWage|canManageContract|canCancelTransfer)\b'
    r'|\bcanManagePostingAnywhere\b');
final _roleGetter = RegExp(r'\.\s*(?:isSuperAdmin|isBusinessAdmin|isAdmin)\b');
final _roleEnumCmp = RegExp(r'(?:==|!=)\s*UserRole\.\w+|UserRole\.\w+\s*(?:==|!=)');
final _roleStrCmp = RegExp(
    r"""(?:==|!=)\s*['"](?:SUPER_ADMIN|BUSINESS_ADMIN|USER|SUB_ADMIN)['"]|['"](?:SUPER_ADMIN|BUSINESS_ADMIN|USER|SUB_ADMIN)['"]\s*(?:==|!=)"""
    r"""|\.contains\(\s*['"](?:SUPER_ADMIN|BUSINESS_ADMIN|USER|SUB_ADMIN)['"]\s*\)""");
final _forwardGetter = RegExp(r'\bget\s+(?:isAdmin|isSuperAdmin|isBusinessAdmin|isUser|isSubAdmin)\s*=>');
final _managedIds = RegExp(r'\.\s*managedBusinessIds\b');

bool _home(String path) => path.startsWith('lib/permissions/');
bool _model(String path) =>
    path == 'lib/models/core/user_model.dart' || path == 'lib/models/core/business_member_model.dart';
bool _a1(String path) => path.startsWith('lib/business_scope/');
bool _authRoleChoice(String path) =>
    path.startsWith('lib/screens/auth/') ||
    path.startsWith('lib/services/auth/') ||
    path == 'lib/services/auth_service.dart' ||
    path.startsWith('lib/widgets/auth/');

final _okMark = RegExp(r'//.*\bperm-ok:');

/// `perm-ok:` 표식이 겨눈 줄 번호(0부터) — 표식 줄 자체 · 표식이 든 연속 주석 묶음 바로 다음의 첫 코드 줄.
Set<int> permOkLines(String src) {
  final lines = src.split('\n');
  final out = <int>{};
  for (var i = 0; i < lines.length; i++) {
    if (!_okMark.hasMatch(lines[i])) continue;
    out.add(i);
    if (!lines[i].trimLeft().startsWith('//')) continue; // 줄 끝 표식 — 그 줄만
    var j = i + 1;
    while (j < lines.length && lines[j].trimLeft().startsWith('//')) {
      j++;
    }
    if (j < lines.length) out.add(j);
  }
  return out;
}

int _countLines(String code, bool Function(String line) hit, [Set<int> skip = const {}]) {
  final ls = code.split('\n');
  var n = 0;
  for (var i = 0; i < ls.length; i++) {
    if (!skip.contains(i) && hit(ls[i])) n++;
  }
  return n;
}

/// 구조 시험 규칙별 위반 수(파일 하나). 같은 줄에 여러 번 나와도 **줄 단위**로 1(호출부 이전 단위가 줄이므로).
Map<String, int> permissionRuleCounts(String path, String src) {
  final out = <String, int>{};
  if (_home(path) || _model(path)) return out;
  final masked = maskSource(src); // 주석·문자열 가림
  final noComments = stripCommentsOnly(src); // 주석만 가림(역할 문자열 비교용)
  final ok = permOkLines(src); // 승인 예외 표식(perm-ok:)이 겨눈 줄
  void add(String rule, int n) {
    if (n > 0) out[rule] = n;
  }

  add('perm_field', _countLines(masked, _permField.hasMatch, ok));
  if (!_a1(path) && !_authRoleChoice(path)) {
    final mLines = masked.split('\n');
    final cLines = noComments.split('\n');
    var n = 0;
    for (var i = 0; i < mLines.length; i++) {
      final m = mLines[i];
      if (ok.contains(i)) continue;
      if (_forwardGetter.hasMatch(m)) continue;
      if (_roleGetter.hasMatch(m) || _roleEnumCmp.hasMatch(m) || _roleStrCmp.hasMatch(cLines[i])) n++;
    }
    add('role_check', n);
  }
  if (!_a1(path)) add('managed_ids', _countLines(masked, _managedIds.hasMatch, ok));
  return out;
}

// ─────────────────────────── 전수 목록(구조 시험보다 넓게) ───────────────────────────

class PermSite {
  PermSite(this.path, this.line, this.kind, this.form, this.basis, this.decision, this.flags, this.text);
  final String path;
  final int line;

  /// perm_field · perm_query · role_getter · role_string · managed_ids · assigned_ids
  final String kind;

  /// 판정 꼴(아래 [_forms] 이름)
  final String form;

  /// 사업장 기준: selected(선택 사업장) · target(대상 사업장) · any(아무 사업장) · scope(목록 범위) · role(역할만) · edit(권한 편집) · –
  final String basis;

  /// 무엇을 판단(추정): ui(버튼·메뉴 노출) · gate(진입·실행 차단) · scope(데이터 범위) · rebuild(구독) · value(값 전달) · route(라우팅) · label(표시) · log
  final String decision;

  /// 실패 쪽 열림 표식(아래 [failOpenFlags])
  final List<String> flags;
  final String text;
}

/// 판정 꼴 — 위에서부터 먼저 맞는 것.
const _forms = <(String, String, String)>[
  // (이름, 정규식, 기준)
  ('canForAnyBusiness', r'\bcanForAnyBusiness\s*\(', 'any'),
  ('canManagePostingAnywhere', r'\bcanManagePostingAnywhere\b', 'any'),
  ('subAdminBusinessesFor', r'\bsubAdminBusinessesFor\s*\(', 'scope'),
  ('checkForBusiness', r'\bcheckForBusiness\s*\(', 'target'),
  ('canForBusiness', r'\bcanForBusiness\s*\(', 'target'),
  ('permissionsForBusiness', r'\bpermissionsForBusiness\s*\(', 'target'),
  ('getMemberPermissions', r'\bgetMemberPermissions\s*\(', 'target'),
  ('checkCurrentBusiness', r'\bcheckCurrentBusiness\s*\(', 'selected'),
  ('can(selected)', r'(?<![A-Za-z_])(?:up|p|userProvider|provider|_userProvider|context\.read<UserProvider>\(\))\s*\.\s*can\s*\(', 'selected'),
  ('memberPermissions', r'\bmemberPermissions\b|\bpermissionsLoaded\b', 'selected'),
  ('wrapper:_verified', r'\b_verified\s*\(', 'selected'),
  ('wrapper:_canForSelectedBiz', r'\b_canForSelectedBiz\s*\(', 'target'),
  ('wrapper:_canForThisBiz', r'\b_canForThisBiz\s*\(', 'target'),
  ('wrapper:_permissionFor', r'\b_permissionFor\s*\(', 'target'),
  ('wrapper:requiredPermission', r'\brequiredPermission\b', 'target'),
  ('targetPermissions', r'\btargetPermissions\b', 'target'),
  ('AdminStatsAccess', r'\bAdminStatsAccess\b', 'target'),
];

/// 실패 쪽 열림 표식 — 이름 · 정규식 · 뜻.
const failOpenFlags = <(String, String, String)>[
  ('FO-ANY-TRUE', r'whenUnknown\s*:\s*true', '배정 권한을 아직 모를 때 "하나라도 있음 = 허용"'),
  ('FO-ANY-SEL', r'whenUnknown\s*:\s*can\(', '모를 때 선택 사업장 can() 값(구독 오류여도 옛 값)으로 대신'),
  ('FO-STALE-SEL', r'(?<![A-Za-z_])(?:up|p|userProvider|provider|context\.read<UserProvider>\(\))\s*\.\s*can\s*\(',
      'can(): 선택 사업장 구독이 오류여도 마지막 값으로 허용 · 슈퍼관리자는 거부'),
  ('FO-STALE-TGT', r'\bcanForBusiness\s*\(', 'canForBusiness(): 대상 사업장 구독 오류(error)를 보지 않고 옛 값으로 허용'),
  ('FO-NULL-USER', r'isSubAdmin\s*!=\s*true|!\s*up\.isSubAdmin\)\s*return\s+_AdminAccessResult\.allowed',
      '사용자 불러오기 전(currentUser == null)이 "서브관리자 아님 = 허용"으로 감'),
  ('OPEN-UI', r'\.hidesAffordance\b', '모름·확인 실패 동안 메뉴·탭 자리 유지(설계 R5-G · 실행은 화면 gate 가 다시 판정)'),
];

final _formRes = [for (final f in _forms) (f.$1, RegExp(f.$2), f.$3)];
final _flagRes = [for (final f in failOpenFlags) (f.$1, RegExp(f.$2))];
final _permQuery = RegExp(
    r'\b(?:canForAnyBusiness|subAdminBusinessesFor|checkForBusiness|canForBusiness|permissionsForBusiness|getMemberPermissions|'
    r'checkCurrentBusiness|memberPermissions|permissionsLoaded|subAdminPermissionsLoaded|hidesAffordance)\b'
    r'|(?<![A-Za-z_])(?:up|p|userProvider|provider|_userProvider)\s*\.\s*can\s*\(');
final _subAdminGetter = RegExp(r'\.\s*(?:isSubAdmin|isUser)\b|\bisSubAdminOf\s*\(');
final _assignedIds = RegExp(r'\.\s*subAdminBusinessIds\b');
final _roleSwitchCase = RegExp(r'''(?:case\s+|^\s*)(?:UserRole\.\w+|['"](?:SUPER_ADMIN|BUSINESS_ADMIN|USER)['"])\s*(?::|=>)''');

String _decision(String window, String kind, String basis) {
  if (RegExp(r'debugPrint|PerfLog').hasMatch(window.split('\n').first)) return 'log';
  if (kind == 'role_string' || kind == 'role_getter') {
    if (RegExp(r"=>\s*'|return\s+'|getRoleName|label|Text\(").hasMatch(window)) return 'label';
    if (RegExp(r'Navigator|Route|Screen\(|Shell\(|case\s+UserRole').hasMatch(window)) return 'route';
  }
  if (RegExp(r'\bSelector<|selector:').hasMatch(window)) return 'rebuild';
  if (basis == 'scope' || RegExp(r'\bids\b|Ids\b|scope|unresolved|\.where\(|businessIds').hasMatch(window.split('\n').first)) {
    return 'scope';
  }
  if (RegExp(r'Navigator\.\w*\.?pop|ToastHelper\.show|_accessDenied|_accessRevoked|_EntryAccess|_AdminAccessResult|return;|return false;')
      .hasMatch(window)) {
    return 'gate';
  }
  if (RegExp(r'SizedBox\.shrink|\.\.\.\[|onPressed|onTap|Visibility|hidesAffordance|IconButton|TextButton|Button\(|enabled|disabled|\) [0-9],')
      .hasMatch(window)) {
    return 'ui';
  }
  // 화면에서 `if (권한) {`·`final canX = 권한` = 그 아래 위젯·처리를 열고 닫는다 → 노출.
  final first = window.split('\n').first;
  if (RegExp(r'^\s*(?:\}\s*else\s+)?if\s*\(').hasMatch(first) || RegExp(r'^\s*final\s+can\w*\s*=').hasMatch(first)) {
    return 'ui';
  }
  return 'value';
}

/// 파일 하나의 권한 관련 줄 전부(주석 제외). 한 줄 = 한 행(가장 강한 종류 하나).
List<PermSite> scanPermissionSites(String path, String src) {
  if (_home(path)) return const [];
  final masked = maskSource(src).split('\n');
  final noComments = stripCommentsOnly(src).split('\n');
  final raw = src.split('\n');
  final out = <PermSite>[];
  for (var i = 0; i < masked.length; i++) {
    final m = masked[i];
    final c = noComments[i];
    String? kind;
    if (_permField.hasMatch(m)) {
      kind = 'perm_field';
    } else if (_permQuery.hasMatch(m)) {
      kind = 'perm_query';
    } else if (!_forwardGetter.hasMatch(m) && (_roleEnumCmp.hasMatch(m) || _roleStrCmp.hasMatch(c))) {
      kind = 'role_string';
    } else if (!_forwardGetter.hasMatch(m) && (_roleGetter.hasMatch(m) || _subAdminGetter.hasMatch(m))) {
      kind = 'role_getter';
    } else if (_roleSwitchCase.hasMatch(c)) {
      kind = 'role_string';
    } else if (_managedIds.hasMatch(m)) {
      kind = 'managed_ids';
    } else if (_assignedIds.hasMatch(m)) {
      kind = 'assigned_ids';
    }
    if (kind == null) continue;
    if (_model(path) && kind != 'perm_query') continue; // 모델 정의·직렬화
    var form = '';
    var basis = '';
    // 여러 줄에 걸친 호출(앞 줄에 checkForBusiness( · 이 줄에 p.canManageTo)은 앞 두 줄까지 본다.
    for (var back = 0; back <= 2 && form.isEmpty && i - back >= 0; back++) {
      if (back > 0 && kind != 'perm_field') break;
      final line = masked[i - back];
      for (final f in _formRes) {
        if (f.$2.hasMatch(line)) {
          form = f.$1;
          basis = f.$3;
          break;
        }
      }
    }
    if (path == 'lib/providers/user_provider.dart' && (kind == 'perm_field' || kind == 'perm_query')) {
      form = 'provider:$form';
    }
    if (form.isEmpty) {
      switch (kind) {
        case 'perm_field':
          final editor = RegExp(r'copyWith|_permissions\.|permissions\.can|\bp\.can\w+\)\s*\x27');
          form = path.endsWith('member_management_screen.dart') || editor.hasMatch(m) ? 'editor' : 'direct-field';
          basis = form == 'editor' ? 'edit' : 'target';
        case 'role_string':
        case 'role_getter':
          form = kind;
          basis = 'role';
        case 'managed_ids':
          form = 'managedBusinessIds';
          basis = 'scope';
        case 'assigned_ids':
          form = 'subAdminBusinessIds';
          basis = 'scope';
        default:
          form = 'other';
          basis = '–';
      }
    }
    final window = [for (var j = i; j < i + 4 && j < masked.length; j++) masked[j]].join('\n');
    final flags = [for (final f in _flagRes) if (f.$2.hasMatch(m)) f.$1];
    out.add(PermSite(path, i + 1, kind, form, basis, _decision(window, kind, basis), flags, raw[i].trim()));
  }
  return out;
}

// ─────────── [SAME 12-07] 판정 대기 목록(정확 개수) 장치 — 기준선 장치(permission.T*.txt)와 따로 ───────────
//   규칙(주석·문자열 제외 · 줄 단위 · 판정의 집 lib/permissions/ · 모델 정의 제외):
//     not_subadmin   — `!…isSubAdmin` · `isSubAdmin != true` · `isSubAdmin == false` · 같은 줄 조기 반환
//                      `if (…isSubAdmin[ == true]) return …`(서브관리자만 막고 나머지는 연다). '소유자만'을 '서브관리자 아님'으로 쓰면
//                      슈퍼관리자·사용자 미로드 상태가 소유자처럼 열린다(PM-1). 대신 `AdminPermissions.isOwner` · `check()`.
//     assigned_contains — `subAdminBusinessIds.contains(…)` 배정 목록 직접 대조. 대신 `AdminPermissions.check(perm, id)`
//                      (서브관리자 배정 밖 사업장 = 거부를 이미 본다).
//     member_perm_query — lib/services/ 밖의 `getMemberPermissions` 직접 조회(호출·함수 값 · check() 두 번째 구현 · PM-2).
//   남은 지점은 test/arch/baselines/permission_pending.txt(판정 대기 · `규칙|파일|개수` 정확 대조).
const permissionPendingRules = ['not_subadmin', 'assigned_contains', 'member_perm_query'];

final _notSubAdmin = RegExp(r'!\s*\(?\s*(?:[A-Za-z_$][\w$]*(?:<[^<>]*>)?(?:\(\s*\))?\s*\??\.\s*)*isSubAdmin\b'
    r'|\bisSubAdmin\s*(?:!=\s*true|==\s*false)\b'
    r'|\bisSubAdmin(?:\s*==\s*true)?\s*\)\s*(?:\{\s*)?return\b');
final _assignedContains = RegExp(r'\bsubAdminBusinessIds\s*\??\.\s*contains\s*\(');
final _memberPermQuery = RegExp(r'\bgetMemberPermissions\b');

/// 판정 대기 규칙별 위반 줄 수(파일 하나 · 0 은 뺌).
Map<String, int> permissionPendingCounts(String path, String src) {
  final out = <String, int>{};
  if (_home(path) || _model(path)) return out;
  final masked = maskSource(src);
  void add(String rule, int n) {
    if (n > 0) out[rule] = n;
  }

  add('not_subadmin', _countLines(masked, _notSubAdmin.hasMatch));
  add('assigned_contains', _countLines(masked, _assignedContains.hasMatch));
  if (!path.startsWith('lib/services/')) add('member_perm_query', _countLines(masked, _memberPermQuery.hasMatch));
  return out;
}
