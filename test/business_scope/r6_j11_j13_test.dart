// [R6 J11·J12·J13 · 2026-12-04] 대상 사업장으로 열기 · 사용자 선택만 focus · 계정별 저장.
//   J11: 대상 B / 지금 보는 A / 저장 C → B(+정확 지원서) · 대상 없는 다중·focus 없음 → 선택 시트(시험 A1-D5/D6) ·
//        initial B 를 저장 A 가 덮지 않음(K5) · 열기만으로 focus 변경 0 · 저장값은 읽기 끝난 뒤 지금 계정·범위로 확인.
//   J12: 대화상자 드롭다운의 사용자 선택 → AdminBusinessContext.setFocus(근무·통계·홈 같은 값).
//   J13: 서브관리자 선택 사업장·모드 키를 uid 별로 — 옛 기기 키는 범위 안일 때만 한 번 옮기고 지운다.
import 'dart:io';

import 'package:ALfit/business_scope/business_scope.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

AdminScopeSnapshot owner(String uid, List<String> ids) =>
    AdminScopeSnapshot(uid: uid, isSubAdmin: false, scopeIds: ids);

String _src(String p) => File(p).readAsStringSync().replaceAll(String.fromCharCode(13), '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('[R6 J11] settledFocusIn — 읽기 끝난 뒤 지금 계정·범위로', () {
    test('저장 C 복원 뒤 목록 안이면 C · 목록 밖이면 null', () async {
      SharedPreferences.setMockInitialValues({AdminBusinessContext.storageKeyFor('u1'): 'C'});
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B', 'C']));
      expect(await c.settledFocusIn(['A', 'C']), 'C');
      expect(await c.settledFocusIn(['A', 'B']), isNull);
    });

    test('기다리는 사이 계정이 바뀌면 null(옛 계정 저장값을 쓰지 않음)', () async {
      SharedPreferences.setMockInitialValues({AdminBusinessContext.storageKeyFor('u1'): 'A'});
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      final f = c.settledFocusIn(['A', 'B']);
      c.sync(owner('u2', ['A', 'B']));
      expect(await f, isNull);
    });

    test('로그아웃(빈 범위) 뒤에는 null', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      await c.setFocus('A');
      c.sync(AdminScopeSnapshot.empty);
      expect(await c.settledFocusIn(['A', 'B']), isNull);
    });

    test('범위 축소 — 회수된 focus 는 null', () async {
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B']));
      await c.ready;
      await c.setFocus('B');
      c.sync(owner('u1', ['A']));
      expect(await c.settledFocusIn(['A', 'B']), isNull);
    });
  });

  group('[R6 J11] 대상 > focus > 저장 · 열기만으로 focus 변경 0', () {
    testWidgets('대상 B / focus A / 저장 C → B · focus 는 A 그대로', (t) async {
      SharedPreferences.setMockInitialValues({AdminBusinessContext.storageKeyFor('u1'): 'C'});
      final c = AdminBusinessContext()..sync(owner('u1', ['A', 'B', 'C']));
      await t.runAsync(() => c.ready);
      await t.runAsync(() => c.setFocus('A'));
      late BuildContext ctx;
      await t.pumpWidget(ChangeNotifierProvider<AdminBusinessContext>.value(
        value: c,
        child: MaterialApp(home: Builder(builder: (bc) {
          ctx = bc;
          return const SizedBox();
        })),
      ));
      final s = await AdminScopedDialogs.resolveBusiness(ctx, targetBusinessId: 'B', businessIds: ['A', 'B', 'C']);
      expect(s!.businessId, 'B');
      expect(s.source, ScopeSource.target);
      expect(c.focusId, 'A');
      final out = await AdminScopedDialogs.resolveBusiness(ctx, targetBusinessId: 'Z', businessIds: ['A', 'B']);
      expect(out!.businessIds, ['Z'], reason: '대상이 목록 밖이면 대상 한 목록');
    });
  });

  group('[R6 J11·J12] 호출부 구조', () {
    test('근무자 근태 확인(D9)은 근무자 지원서의 사업장 + 지원서 id 로 연다', () {
      final s = _src('lib/screens/business_admin/workforce_management/workforce_operational_view.dart');
      final i = s.indexOf('Future<void> _openAttendanceDialogForWorker(');
      final body = s.substring(i, s.indexOf('Future<void> _openApplicantsDialog()', i));
      expect(body, contains('targetBusinessId: worker.application.businessId'));
      expect(body, contains('applicationId: worker.application.id'));
      expect(body, isNot(contains('effectiveBusinessId')));
      expect(s, isNot(contains('checkCurrentBusiness(')));
      expect(s, isNot(contains('builder: (ctx) => AttendanceStatusDialog(')));
      expect(s, isNot(contains('builder: (ctx) => DayApplicantsDialog(')));
      expect(s, isNot(contains('builder: (ctx) => FixedWorkerManagementDialog(')));
    });

    test('고정 근로자(D11)는 연 사업장으로 권한을 다시 확인한다', () {
      final s = _src('lib/screens/business_admin/workforce_management/workforce_operational_view.dart');
      expect(s, contains('.check(Perm.manageWorkers, s.businessId)'));
      expect(s, contains('targetBusinessId: s.businessId'));
    });

    test('홈 처리할 일(D1·D2)은 AdminScopedDialogs 로 · 대상 = initialBusinessId', () {
      final s = _src('lib/screens/business_admin/business_admin_home_tasks.dart');
      expect('AdminScopedDialogs.open'.allMatches(s).length, 2);
      expect('targetBusinessId: initialBusinessId'.allMatches(s).length, 2);
      expect(s, isNot(contains('builder: (_) => AttendanceStatusDialog(')));
    });

    test('대화상자 세 곳: 옛 기기 키 0 · 첫 사업장 = settledFocusIn · 드롭다운 = userPicked · K5 덮어쓰기 0', () {
      const d = 'lib/screens/business_admin/dialogs/';
      for (final f in [
        'attendance_status_dialog.dart',
        'attendance_status_dialog_view.dart',
        'day_applicants_dialog.dart',
        'day_applicants_dialog_view.dart',
        'fixed_worker_management_dialog.dart',
        'fixed_worker_management_cards.dart',
      ]) {
        expect(_src('$d$f'), isNot(contains('alfit_last_business_id')), reason: f);
      }
      for (final f in ['attendance_status_dialog_view.dart', 'day_applicants_dialog_view.dart', 'fixed_worker_management_cards.dart']) {
        expect(_src('$d$f'), contains('AdminBusinessContext.userPicked(context, value)'), reason: f);
      }
      final fw = _src('${d}fixed_worker_management_dialog.dart');
      expect(fw, contains('if (_businessIds.length > 1 && widget.initialBusinessId == null) {'));
    });
  });

  group('[R6 J13] 서브관리자 키 uid 별', () {
    test('키 이름이 uid 를 포함한다', () {
      expect(UserProvider.subAdminLastBizKeyFor('u1'), isNot(UserProvider.subAdminLastBizKeyFor('u2')));
      expect(UserProvider.subAdminIsAdminModeKeyFor('u1'), endsWith('.u1'));
    });

    test('세션 복원·전환·로그아웃이 계정별 키만 쓰고 옛 키는 이전 뒤 지운다(구조)', () {
      final up = _src('lib/providers/user_provider.dart');
      final ses = _src('lib/providers/user_provider_session.dart');
      expect(ses, contains('UserProvider._migrateSubAdminLegacyKeys(prefs, user.uid, user.subAdminBusinessIds)'));
      expect(ses, contains('prefs.getString(UserProvider.subAdminLastBizKeyFor(user.uid))'));
      expect(up, contains('await prefs.setString(subAdminLastBizKeyFor(uid), businessId);'));
      expect(up, isNot(contains('prefs.setString(_kSubAdminLastBizLegacyKey')));
      expect(up, isNot(contains('prefs.setBool(_kSubAdminIsAdminModeLegacyKey')));
      final mig = up.substring(up.indexOf('static Future<void> _migrateSubAdminLegacyKeys('));
      expect(mig.substring(0, 900), contains('scope.contains(legacyBiz)'));
      expect(mig.substring(0, 900), contains('await prefs.remove(_kSubAdminLastBizLegacyKey);'));
    });
  });
}
