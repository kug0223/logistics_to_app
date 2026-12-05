// [CROSS-DOMAIN-R5.1F.1] 탭 화면의 권한 반응성 / zero-scope Hero
//
// 두 가지를 닫는다.
//
//   1. [CORRECTION-TAB-SCREEN-PERMISSION-NOT-REACTIVE]
//      탭 화면들이 권한을 진입 시점에 한 번만 읽고 있었다. Home은 R5.1E에서
//      구독으로 바꿨지만, 나머지 화면은 그대로였다 — 머무는 동안 권한이
//      회수돼도 화면은 옛 권한으로 남았다(서버는 막는다 — CORRECTION).
//      다섯 화면은 패턴이 서로 달라서, 각자의 기존 패턴 안에서 가장 작은
//      방식으로 고쳤다:
//        · 공고 탭        build-time CTA      → context.read → context.select
//        · 급여 개요      provider listener   → 회수 방향만 보던 것을 양방향으로
//        · 계약 관리      entry guard(pop)    → listener + 거부 상태
//        · 미마감 큐      entry guard(pop)    → listener + 거부 상태
//        · 운영 뷰        action-time 무응답  → CTA 구독 + 이유 있는 거절
//
//   2. [CORRECTION-READINESS-ZERO-SCOPE-COPY]
//      publishedPostingCount는 authorized scope의 합이다. 공고를 볼 수 있는
//      사업장이 하나도 없으면 그 값은 언제나 0이고, Home은 그 0을
//      "현재 등록된 공고가 없어요"라고 말했다 — 권한 부재를 사업 상태로
//      번역한 것이다. scope 판정을 emptiness 판정보다 앞에 둔다.
//
// readiness의 서버 의미(available = 조회 성공 여부)는 이번에 건드리지 않았고,
// 그 계약은 admin_home_staffing_rollout_contract_test / admin_home_empty_scope_test
// 가 계속 지킨다. 여기서는 클라이언트가 그 값을 권한 판정으로 재해석하지
// 않는다는 것만 추가로 고정한다.
//
// 테스트 가능 범위:
//   UserProvider는 필드 초기화에서 Firebase를 잡아 테스트에서 생성되지 않는다
//   (permission_provider_seam_probe_test 실측). 따라서 전이 자체가 아니라
//   "무엇을 구독하는가 / 어떤 상태를 구분하는가"를 소스에서 고정한다.
//   실기기 전이 확인은 R7 PRODUCT PENDING이다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/perm_source.dart';
import 'support/server_source.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  return readRepoSource(p);
}

// [R2] 줄 끝 판정 대기 표식(`// judgment-pending: Jxx …` · 코드 아님)도 뺀다 — 표식이 붙어도 코드 글은 같다.
String _codeOf(String b) => b
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .map((l) => l.replaceFirst(RegExp(r'\s*// judgment-pending:.*$'), ''))
    // [R6-T2] 줄 끝 회차 주석(`// [R6 J25·J23] …` · 코드 아님)도 뺀다 — 코드 글은 같다.
    .map((l) => l.replaceFirst(RegExp(r'\s+// \[R6[^\]]*\].*$'), ''))
    .join('\n');

String _flat(String b) => b.replaceAll(RegExp(r'\s+'), ' ');

String _load(String p) => _flat(_codeOf(_src(p)));

const _home = 'lib/screens/business_admin/business_admin_home_screen.dart';
const _jobs = 'lib/screens/business_admin/jobs_root_screen.dart';
const _payroll = 'lib/screens/business_admin/payroll/payroll_overview_screen.dart';
const _contract = 'lib/screens/business_admin/admin_contract_management_screen.dart';
const _queue = 'lib/screens/business_admin/unclosed_action_queue_screen.dart';
const _workforce =
    'lib/screens/business_admin/workforce_management/workforce_operational_view.dart';

void main() {
  // ── PART A. 탭 화면이 권한을 구독한다 ──────────────────────────────

  group('공고 탭 — CTA가 현재 권한을 본다', () {
    final s = _load(_jobs);

    test('read가 아니라 select다', () {
      // [CROSS-DOMAIN-R5.1F.5] bool → 4상태. 구독한다는 성질은 그대로이고,
      //   허용 값이 그대로인 채 전송 상태만 바뀌는 전이도 이제 닿는다.
      // [R6 J22] 판정 = AdminPermissions.checkAny(Perm.manageTo)(공고 탭과 같은 '배정 범위 중 하나라도') — 여전히 select 로 구독한다.
      expect(
          s.contains('if (context.select<UserProvider, PermissionCheck>( '
              '(p) => AdminPermissions.fromUserProvider(p).checkAny(Perm.manageTo)) == '
              'PermissionCheck.allowed'),
          true);
    });

    test('진입 시점 스냅샷으로 CTA를 그리지 않는다', () {
      expect(
          s.contains('final canCreate = context.read<UserProvider>()'), false,
          reason: '한 번 읽고 끝내면 회수가 화면에 닿지 않는다');
    });
  });

  group('급여 개요 — 회수와 부여를 같은 판정으로 본다', () {
    final s = _load(_payroll);

    test('listener가 양방향이다', () {
      // [CROSS-DOMAIN-R5.1F.5] 판정이 4상태가 됐다 — 양방향이라는 성질은 그대로.
      // [R6 J25·J23] 지금 보는 사업장(focus) 기준 AdminPermissions.checkFocus(Perm.manageWage) — 네 상태.
      expect(
          s.contains('final check = AdminPermissions.fromUserProvider(_userProvider).checkFocus(Perm.manageWage); '
              'final allowed = check == PermissionCheck.allowed;'),
          true);
      expect(s.contains('if (!allowed) { if (_accessDenied) return;'), true,
          reason: '회수 방향');
      // [DU243 — DU238 R1 추종] 거부→허용은 그대로 다시 읽고, 진입 때 확인 실패·모름이었던 화면도
      //   첫 확인된 허용에서 다시 읽는다(사업장을 아직 고르지 않았을 때만). 부여 방향의 성질은 같다.
      expect(s.contains('if (!_accessDenied && !(wasUnverified && _businessId == null)) return; '
          'setState(() { _accessDenied = false;'), true, reason: '부여 방향');
    });

    test('거부는 빈 목록이 아니라 거부 상태다', () {
      expect(s.contains("title: '접근 권한이 없습니다',"), true);
      expect(s.contains("subtitle: '급여 관리 권한이 있는 관리자에게 문의하세요.',"), true);
    });
  });

  group('계약 관리 — 대상 사업장 기준으로 머무는 동안에도 본다', () {
    final s = _load(_contract);

    test('진입 guard는 그대로 대상 사업장 기준이다', () {
      // [R7-FS-1 E2] 앵커를 옮겼다. 이 셀이 지키는 것은 "진입 판정이
      //   current-selected-A 가 아니라 **대상 사업장 B** 의
      //   `canManageContract` 를 본다" 이고, 그 성질은 그대로다.
      //   바뀐 것은 판정의 모양이다 — R7-P3-3 에서 거부·미확인·비소속을
      //   가르느라 bool 하나였던 것이 `_EntryAccess` 3상태가 됐다.
      //   (그 전에는 셋을 한 덩어리로 말없이 pop 했다.)
      expect(s.contains('final access = await _resolveTargetAccess();'), true,
          reason: '진입 판정은 대상 사업장 기준 한 곳에서 나온다');
      expect(s.contains('Future<_EntryAccess> _resolveTargetAccess() async'),
          true);
      // 그 판정이 읽는 권한은 여전히 대상 사업장의 canManageContract 다.
      // [R6 J24·J25] 1회 읽기 대신 대상 사업장 구독(재사용) + AdminPermissions.check(Perm.manageContract, widget.businessId).
      expect(
          s.contains('var c = perms.check(Perm.manageContract, widget.businessId);'),
          true,
          reason: '조회 대상은 widget.businessId(B) 다');
      expect(s.contains('_releasePermsWatch ??= up.watchBusinessPermissions(widget.businessId);'), true);
      expect(permAllowedByField('manageContract'), 'canManageContract');
      // 모름을 거부로 바꾸지 않는다 — 3상태로 가른 이유다.
      expect(s.contains('_EntryAccess.unknown'), true);
    });

    test('진입 후 변화를 listener로 받는다', () {
      expect(s.contains('up.addListener(_onPermissionChanged);'), true);
      expect(s.contains('_userProvider?.removeListener(_onPermissionChanged);'),
          true, reason: 'dispose에서 해제하지 않으면 죽은 화면이 setState를 부른다');
    });

    test('선택 사업장이 아니라 이 화면의 사업장을 본다', () {
      // [R6 J24] listener 도 대상 사업장(widget.businessId)으로 AdminPermissions.check.
      expect(
          s.contains(
              'final c = AdminPermissions.fromUserProvider(up).check(Perm.manageContract, widget.businessId);'),
          true);
    });

    test('UNKNOWN을 거부로 바꾸지 않는다', () {
      // [R6 J24] 네 상태 — 확인된 허용/거부만 화면을 바꾼다(모름·확인 실패 = 그대로).
      expect(s.contains('if (c != PermissionCheck.allowed && c != PermissionCheck.denied) return;'), true,
          reason: '권한을 모르는 상태는 거부가 아니다');
    });

    test('회수·부여 양방향이다', () {
      expect(s.contains('if (allowed != _accessRevoked) return;'), true);
      expect(s.contains('if (allowed) unawaited(_refresh());'), true);
    });

    test('거부를 "계약 없음"으로 말하지 않는다', () {
      expect(s.contains('body: _accessRevoked ? const AppEmptyState( '
          'icon: Icons.lock_outline, '
          "title: '접근 권한이 없습니다', "
          "subtitle: '계약 관리 권한이 있는 관리자에게 문의하세요.', )"), true);
    });

    test('거부 상태에서 재조회 버튼이 살아 있지 않다', () {
      expect(s.contains('onPressed: _accessRevoked ? null : _refresh,'), true);
    });
  });

  group('미마감 큐 — entry guard와 같은 predicate로 계속 본다', () {
    final s = _load(_queue);

    test('entry guard와 listener가 같은 권한을 쓴다', () {
      // [CROSS-DOMAIN-R5.1F.5] 둘 다 checkCurrentBusiness(canManageWage)다.
      // [R6 J25] 둘 다 AdminPermissions.checkFocus(Perm.manageWage).
      expect(
          s.contains('final entry = AdminPermissions.fromUserProvider(up).checkFocus(Perm.manageWage);'),
          true);
      expect(
          s.contains('final check = AdminPermissions.fromUserProvider(up).checkFocus(Perm.manageWage);'),
          true, reason: '두 자리가 다른 규칙을 쓰면 다시 어긋난다');
    });

    test('하이드레이션 전(UNKNOWN)을 거부로 읽지 않는다', () {
      // unknown은 checkCurrentBusiness가 직접 돌려주고, 여기서는 거부와
      // 다른 화면으로 간다 — pop하지 않는다.
      expect(s.contains('if (entry == PermissionCheck.denied) { '
          'Navigator.of(context).pop(); return; }'), true);
      expect(s.contains('final unverified = check == PermissionCheck.error || '
          'check == PermissionCheck.unknown;'), true);
    });

    test('회수·부여 양방향이다', () {
      expect(s.contains('if (allowed == _accessRevoked) {'), true);
      expect(s.contains('if (allowed) _load();'), true);
    });

    test('거부를 "마감 필요 0건"으로 말하지 않는다', () {
      expect(s.contains(': _accessRevoked ? const AppEmptyState( '
          'icon: Icons.lock_outline, '
          "title: '접근 권한이 없습니다',"), true);
      expect(s.contains('onPressed: (isLoading || _accessRevoked) ? null : _load,'),
          true);
    });

    test('확인 실패는 거부와 다른 화면이다', () {
      expect(s.contains("title: '권한 정보를 확인하지 못했습니다',"), true);
    });

    test('listener를 dispose에서 해제한다', () {
      expect(s.contains('_userProvider?.removeListener(_onPermissionChanged);'),
          true);
    });
  });

  group('운영 뷰 — 누를 수 없는 버튼을 남기지 않는다', () {
    final s = _load(_workforce);

    test('고정 근로자 CTA가 권한을 구독한다', () {
      // [CROSS-DOMAIN-R5.1F.5] bool → 4상태.
      // [R6 J25] 지금 보는 사업장 기준 AdminPermissions.checkFocus(Perm.manageWorkers) — 여전히 select 로 구독.
      expect(
          s.contains('if (context.select<UserProvider, PermissionCheck>( '
              '(p) => AdminPermissions.fromUserProvider(p).checkFocus(Perm.manageWorkers)) == '
              'PermissionCheck.allowed) _buildIconButton( '
              'icon: Icons.settings_outlined,'),
          true);
    });

    test('action-time guard는 이유를 말한다', () {
      expect(s.contains("? '근로자 관리 권한이 없습니다'"), true,
          reason: '아무 일도 일어나지 않는 탭은 고장과 구분되지 않는다');
      expect(s.contains('if (!up.can((p) => p.canManageWorkers)) return;'), false,
          reason: '조용한 return은 남겨두지 않는다');
    });

    test('server guard를 UI 숨김으로 대신하지 않는다', () {
      final cf = _src('functions/src/index.ts');
      // [R6-T2 J02] 서버는 공용 인가(canManageWorkers)로 같은 권한을 요구한다.
      expect(cf.contains('await authorizeBusiness(callerUid, bid, {perm: "canManageWorkers"});'), true,
          reason: '같은 권한을 서버도 요구해야 한다');
    });
  });

  // ── PART C. zero-scope Hero ────────────────────────────────────────

  group('Home Hero — scope 판정이 emptiness보다 먼저다', () {
    final s = _load(_home);

    test('scope 상태가 별도 상태로 존재한다', () {
      expect(s.contains('noPostingScope,'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('publishedPostingCount == 0 보다 앞에서 판정한다', () {
      final scopeAt = s.indexOf('return _HeroState.noPostingScope;');
      final emptyAt = s.indexOf('sr.publishedPostingCount == 0');
      expect(scopeAt, greaterThan(-1));
      expect(emptyAt, greaterThan(-1));
      expect(scopeAt < emptyAt, true,
          reason: '뒤에 오면 이미 "공고 없음"이라고 말한 뒤다');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('기존 permission architecture를 그대로 쓴다', () {
      expect(
          s.contains(
              "if (!up.canForAnyBusiness((p) => p.canManageTo, whenUnknown: true)) "
              "{ return _HeroState.noPostingScope; }"),
          true,
          reason: '새 데이터 source를 만들지 않는다');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('하이드레이션 전에는 아무 주장도 하지 않는다', () {
      expect(
          s.contains('if (!up.subAdminPermissionsLoaded) return _HeroState.loading;'),
          true,
          reason: 'UNKNOWN ≠ EMPTY, UNKNOWN ≠ NO_PERMISSION');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('BUSINESS_ADMIN은 이 분기를 타지 않는다', () {
      final i = s.indexOf('if (!up.subAdminPermissionsLoaded)');
      expect(s.substring(0, i).endsWith('if (isSub) { '), true,
          reason: '소유자는 noPosting 그대로여야 한다');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('copy가 공고 없음을 단정하지 않는다', () {
      expect(s.contains("message: '공고 정보를 볼 수 있는 권한이 없어요',"), true);
      // [impl_57 · 홈 A안] '…배정되어 있지 않습니다.' / '…요청하세요.' → '…않아요.' / '…요청해 주세요'(해요체)
      expect(
          s.contains("supporting: '공고를 관리할 수 있는 사업장이 배정되어 있지 않아요.\\n' "
              "'필요하면 사업장 관리자에게 권한을 요청해 주세요');"),
          true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('CTA를 주지 않는다', () {
      final i = s.indexOf('case _HeroState.noPostingScope:');
      final body = s.substring(i, s.indexOf('case _HeroState.draftOnly:', i));
      expect(body.contains('ctaLabel'), false);
      expect(body.contains('onCta'), false);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('Selector가 scope 판정 값도 구독한다', () {
      expect(s.contains('subAdminPermissionsLoaded: p.subAdminPermissionsLoaded,'),
          true);
      // [R6 J22] 옛 canForAnyBusiness(whenUnknown: true) → AdminPermissions.checkAny(네 상태 · 하이드레이션 전 = 모름).
      expect(
          s.contains('canManageToAnywhere: '
              'AdminPermissions.fromUserProvider(p).checkAny(Perm.manageTo),'),
          true,
          reason: '판정에 쓰는 값이 구독 밖이면 변화가 화면에 닿지 않는다');
    });
  });

  // ── PART D. readiness 의미는 그대로다 ──────────────────────────────

  group('readiness available 의미를 다시 바꾸지 않았다', () {
    test('서버의 두 early return은 여전히 available: true다', () {
      final cf = _codeOf(_src('functions/src/index.ts'));
      expect(
        'return {available: true, partial: false, failedBusinessCount: 0, days: []};'
            .allMatches(cf)
            .length,
        1,
        reason: '사업장 0개 / 권한 사업장 0개 — 둘 다 조회 실패가 아니다 · [R6-T2 J01] 공용 srvAdminScope 로 모여 한 empty 응답',
      );
      expect(File('functions/src/common/guard.ts').readAsStringSync().contains(
          'if (userData.role === "BUSINESS_ADMIN" || isSuperAdmin(userData)) return {businessIds: [], authz: new Map()};'), true);
    });

    test('클라이언트는 available을 권한 판정으로 쓰지 않는다', () {
      final s = _load(_home);
      final i = s.indexOf('return _HeroState.noPostingScope;');
      final head = s.lastIndexOf('if (isSub) {', i);
      final branch = s.substring(head, i);
      expect(branch.contains('available'), false,
          reason: 'zero-scope는 permission으로 판정한다 — fetch 성공 여부가 아니다');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('ERROR 판정은 여전히 available/partial이 한다', () {
      final s = _load(_home);
      expect(s.contains('if (sr == null || !sr.hasUsableData) return _HeroState.error;'),
          true);
      expect(s.contains('if (sr.partial) return _HeroState.partialInfo;'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });

  // ── PART E. canForBusiness 사용처 ──────────────────────────────────

  group('canForBusiness는 여전히 admin surface 전용이다', () {
    test('applicant(mode) 화면에서 쓰이지 않는다', () {
      final dir = Directory('lib');
      final users = <String>[];
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        if (f.path.replaceAll('\\', '/').endsWith('providers/user_provider.dart')) {
          continue;
        }
        // [R6 J20] 옛 canForBusiness 는 지워지고 사업장 단위 판정은 AdminPermissions.check/can/checkMember 로 옮겨 갔다.
        final code = _codeOf(f.readAsStringSync());
        if (code.contains('canForBusiness(') ||
            RegExp(r'\.(check|can)\(Perm\.|\.checkMember\(').hasMatch(code)) {
          users.add(f.path.replaceAll('\\', '/'));
        }
      }
      expect(users, isNotEmpty);
      // 관리자 전용 분기 안의 두 곳 — 관리자 알림 검증기 · 설정의 관리자 통계 입구(ASC-9 가 그 자리를 고정한다).
      const adminBranches = {
        'lib/screens/common/notification_screen_destinations.dart': 'Future<_AdminAccessResult> _validateAdminNotificationAccess(',
        'lib/screens/common/settings_screen.dart': "title: '통계',",
      };
      for (final p in users) {
        final rel = p.substring(p.indexOf('lib/'));
        if (adminBranches.containsKey(rel)) {
          final src = File(rel).readAsStringSync();
          final at = src.indexOf(adminBranches[rel]!);
          expect(at, greaterThan(-1), reason: rel);
          final firstUse = src.indexOf(RegExp(r'\.(check|can)\(Perm\.|\.checkMember\('));
          expect(firstUse, greaterThan(at), reason: '$rel — 관리자 분기 밖에서 쓰였다');
          continue;
        }
        expect(
            p.contains('/business_admin/') || p.contains('/widgets/admin/') || p.contains('lib/permissions/'),
            true,
            reason: '$p — applicant 경로에서 쓰이면 mode asymmetry가 실제 bypass가 된다');
      }
    });

    test('BUSINESS_ADMIN early-return이 유지된다', () {
      // [R6-C2] 옛 provider canForBusiness·_ownerOrSuper 삭제 — 사장·슈퍼 먼저 끝나는 판정은 장치(AdminPermissions._check)의 역할 갈래.
      final ap = _load('lib/permissions/admin_permissions.dart').replaceAll(RegExp(r'\s+'), ' ');
      expect(ap.contains('case AdminRole.superAdmin: return PermissionCheck.allowed;'), true);
      expect(ap.contains('case AdminRole.owner: if (businessId == null || businessId.isEmpty) return PermissionCheck.unknown; '
          'return facts.ownedIds.contains(businessId) ? PermissionCheck.allowed : PermissionCheck.unknown;'), true);
      expect(ap.indexOf('case AdminRole.owner:') < ap.indexOf('case AdminRole.subAdmin:'), true,
          reason: '사장 갈래가 SubAdmin 권한 값을 보지 않는다');
    });
  });
}
