// [A1 BIZ] AdminBusinessContext — 단일 출처 · uid 별 저장 키 하나 · 범위 밖 무시 · 로그아웃/계정 전환 초기화 · 서브관리자 동기.
import 'package:ALfit/business_scope/admin_business_context.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

AdminScopeSnapshot owner(String uid, List<String> ids) =>
    AdminScopeSnapshot(uid: uid, isSubAdmin: false, scopeIds: ids);

AdminScopeSnapshot sub(String uid, List<String> ids, String? selected) =>
    AdminScopeSnapshot(uid: uid, isSubAdmin: true, scopeIds: ids, subAdminSelectedId: selected);

Future<Set<String>> prefKeys() async => (await SharedPreferences.getInstance()).getKeys();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('[A1-C] 사장 focus', () {
    test('C1 처음엔 전체(null) · setFocus 범위 안 → 바뀌고 uid 키 하나에 저장', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      expect(c.focusId, isNull);
      expect(await c.setFocus('B'), isTrue);
      expect(c.focusId, 'B');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AdminBusinessContext.storageKeyFor('u1')), 'B');
      expect(await prefKeys(), {AdminBusinessContext.storageKeyFor('u1')});
    });

    test('C2 범위 밖 id 는 무시(값·저장 그대로)', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      await c.setFocus('A');
      expect(await c.setFocus('Z'), isFalse);
      expect(c.focusId, 'A');
      expect((await SharedPreferences.getInstance()).getString(AdminBusinessContext.storageKeyFor('u1')), 'A');
    });

    test('C3 null(전체)로 되돌리면 저장값도 지운다', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      await c.setFocus('A');
      await c.setFocus(null);
      expect(c.focusId, isNull);
      expect(await prefKeys(), isEmpty);
    });

    test('C4 저장값 복원 · 범위 밖 저장값은 무시', () async {
      SharedPreferences.setMockInitialValues({
        AdminBusinessContext.storageKeyFor('u1'): 'B',
        AdminBusinessContext.storageKeyFor('u2'): 'Z',
      });
      final c1 = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c1.ready;
      expect(c1.focusId, 'B');
      final c2 = AdminBusinessContext()..sync(owner('u2', ['A', 'B']));
      await c2.ready;
      expect(c2.focusId, isNull);
    });

    test('C5 로그아웃(uid null) → 메모리 초기화 · 같은 계정 재로그인 → 그 계정 값 복원', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      await c.setFocus('B');
      c.sync(AdminScopeSnapshot.empty);
      expect(c.focusId, isNull);
      expect(c.scopeIds, isEmpty);
      expect(await c.setFocus('A'), isFalse);
      c.sync(owner('u1', ['A', 'B']));
      await c.ready;
      expect(c.focusId, 'B');
    });

    test('C6 계정 전환(u1→u2) — 앞 계정 값이 넘어가지 않는다', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      await c.setFocus('B');
      c.sync(owner('u2', ['B', 'C']));
      expect(c.focusId, isNull);
      await c.ready;
      expect(c.focusId, isNull, reason: 'u2 저장값 없음 → 전체');
    });

    test('C7 범위가 줄면(사업장 회수) 범위 밖 focus 는 전체로 · 저장값 삭제', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      await c.setFocus('B');
      c.sync(owner('u1', ['A']));
      expect(c.focusId, isNull);
      await pumpEventQueue();
      expect(await prefKeys(), isEmpty);
    });

    test('C8 읽는 중 사용자가 고르면 사용자 선택이 이긴다', () async {
      SharedPreferences.setMockInitialValues({AdminBusinessContext.storageKeyFor('u1'): 'A'});
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.setFocus('B');
      await c.ready;
      expect(c.focusId, 'B');
    });

    test('C9 옛 기기 키는 범위 안이면 한 번 옮기고 지운다 — 저장 키는 uid 키 하나만 남는다', () async {
      SharedPreferences.setMockInitialValues({AdminBusinessContext.legacyKey: 'B'});
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      expect(c.focusId, 'B');
      expect(await prefKeys(), {AdminBusinessContext.storageKeyFor('u1')});
    });

    test('C10 옛 기기 키가 범위 밖이면 옮기지 않고 지운다', () async {
      SharedPreferences.setMockInitialValues({AdminBusinessContext.legacyKey: 'Z'});
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      expect(c.focusId, isNull);
      expect(await prefKeys(), isEmpty);
    });

    test('C11 값이 바뀔 때만 알린다', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      var n = 0;
      c.addListener(() => n++);
      await c.setFocus('A');
      await c.setFocus('A');
      expect(n, 1);
      c.sync(owner('u1', ['A', 'B']));
      await pumpEventQueue();
      expect(n, 1, reason: '같은 범위 재동기는 알림 0');
    });
  });

  group('[A1-S] 서브관리자 — UserProvider 선택을 그대로 따른다', () {
    test('S1 focusId = UserProvider effectiveBusinessId · 자체 저장 0', () async {
      final c = AdminBusinessContext()..sync(sub('s1', ['A', 'B'], 'B'));
      await c.ready;
      expect(c.isSubAdmin, isTrue);
      expect(c.focusId, 'B');
      expect(await prefKeys(), isEmpty);
    });

    test('S2 setFocus 는 UserProvider 전환으로 넘기고, 값은 다음 sync 로 들어온다', () async {
      final switched = <String>[];
      final c = AdminBusinessContext();
      Future<void> sw(String id) async => switched.add(id);
      c.sync(sub('s1', ['A', 'B'], 'A'), subAdminSwitch: sw);
      expect(await c.setFocus('B'), isTrue);
      expect(switched, ['B']);
      expect(c.focusId, 'A', reason: 'UserProvider 가 바꾸기 전엔 그대로');
      c.sync(sub('s1', ['A', 'B'], 'B'), subAdminSwitch: sw);
      expect(c.focusId, 'B');
      expect(await prefKeys(), isEmpty);
    });

    test('S3 범위 밖 · null(전체)은 서브관리자에게 허용하지 않는다', () async {
      final switched = <String>[];
      final c = AdminBusinessContext()
        ..sync(sub('s1', ['A', 'B'], 'A'), subAdminSwitch: (id) async => switched.add(id));
      expect(await c.setFocus('Z'), isFalse);
      expect(await c.setFocus(null), isFalse);
      expect(await c.setFocus('A'), isTrue, reason: '이미 그 사업장 — 전환 호출 0');
      expect(switched, isEmpty);
    });

    test('S4 배정 회수로 선택이 범위 밖이 되면 focus 도 따라 비운다', () async {
      final c = AdminBusinessContext()..sync(sub('s1', ['A', 'B'], 'B'));
      c.sync(sub('s1', ['A'], 'B'));
      expect(c.focusId, isNull);
      c.sync(sub('s1', ['A'], 'A'));
      expect(c.focusId, 'A');
    });
  });
}
