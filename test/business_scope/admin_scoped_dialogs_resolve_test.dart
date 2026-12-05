// [A1 BIZ] AdminScopedDialogs.resolveBusiness — 여는 사업장 결정(대화상자 자체는 띄우지 않는다).
import 'package:ALfit/business_scope/business_scope.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

BusinessModel biz(String id, String name) => BusinessModel(
      id: id,
      businessNumber: '000-00-0000$id',
      name: name,
      category: 'c',
      subCategory: 's',
      address: 'addr',
      ownerId: 'u1',
      isApproved: true,
      createdAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  final bizA = biz('A', '가게 에이');
  final bizB = biz('B', '가게 비');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<(BuildContext, AdminBusinessContext)> host(WidgetTester t, {String? focus}) async {
    final c = AdminBusinessContext()
      ..sync(const AdminScopeSnapshot(uid: 'u1', isSubAdmin: false, scopeIds: ['A', 'B']));
    await t.runAsync(() => c.ready);
    if (focus != null) await t.runAsync(() => c.setFocus(focus));
    late BuildContext ctx;
    await t.pumpWidget(ChangeNotifierProvider<AdminBusinessContext>.value(
      value: c,
      child: MaterialApp(home: Builder(builder: (bc) {
        ctx = bc;
        return const Scaffold(body: SizedBox());
      })),
    ));
    return (ctx, c);
  }

  testWidgets('[A1-D1] 대상 사업장 > 지금 보는 사업장', (t) async {
    final (ctx, _) = await host(t, focus: 'A');
    final s = await AdminScopedDialogs.resolveBusiness(ctx, targetBusinessId: 'B', businesses: [bizA, bizB]);
    expect(s!.businessId, 'B');
    expect(s.source, ScopeSource.target);
    expect(s.businessIds, ['A', 'B'], reason: '목록 안 대상 — 드롭다운 목록 유지');
  });

  testWidgets('[A1-D2] 대상이 목록 밖이면 목록을 대상 하나로 좁힌다', (t) async {
    final (ctx, _) = await host(t);
    final s = await AdminScopedDialogs.resolveBusiness(ctx, targetBusinessId: 'Z', businessIds: ['A', 'B']);
    expect(s!.businessId, 'Z');
    expect(s.businessIds, ['Z']);
  });

  testWidgets('[A1-D3] 대상 없음 → 탭에서 보던 사업장(focus)', (t) async {
    final (ctx, _) = await host(t, focus: 'B');
    final s = await AdminScopedDialogs.resolveBusiness(ctx, businesses: [bizA, bizB]);
    expect(s!.businessId, 'B');
    expect(s.source, ScopeSource.focus);
  });

  testWidgets('[A1-D4] 목록을 안 주면 AdminBusinessContext 범위를 쓴다', (t) async {
    final (ctx, _) = await host(t, focus: 'A');
    final s = await AdminScopedDialogs.resolveBusiness(ctx);
    expect(s!.businessId, 'A');
    expect(s.businessIds, ['A', 'B']);
  });

  testWidgets('[A1-D5] 여럿 · focus 없음 → 공통 선택 시트(조용히 첫 사업장 0) · 고른 사업장으로', (t) async {
    final (ctx, _) = await host(t);
    final fut = AdminScopedDialogs.resolveBusiness(ctx, businesses: [bizA, bizB]);
    await t.pumpAndSettle();
    expect(find.text('사업장 선택'), findsOneWidget);
    await t.tap(find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == '가게 비'));
    await t.pumpAndSettle();
    final s = await fut;
    expect(s!.businessId, 'B');
    expect(s.source, ScopeSource.pick);
  });

  testWidgets('[A1-D6] 선택 시트를 닫으면 열지 않는다(null)', (t) async {
    final (ctx, _) = await host(t);
    final fut = AdminScopedDialogs.resolveBusiness(ctx, businesses: [bizA, bizB]);
    await t.pumpAndSettle();
    await t.tapAt(const Offset(5, 5)); // 시트 바깥
    await t.pumpAndSettle();
    expect(await fut, isNull);
  });

  testWidgets('[A1-D7] 단일 사업장 → 그것', (t) async {
    final (ctx, _) = await host(t);
    final s = await AdminScopedDialogs.resolveBusiness(ctx, businesses: [bizA]);
    expect(s!.businessId, 'A');
    expect(s.source, ScopeSource.single);
  });

  testWidgets('[A1-D8] Provider 가 없어도(시험 호스트) 대상·단일 규칙은 동작', (t) async {
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (bc) {
      ctx = bc;
      return const SizedBox();
    })));
    final s = await AdminScopedDialogs.resolveBusiness(ctx, targetBusinessId: 'A', businessIds: ['A', 'B']);
    expect(s!.businessId, 'A');
  });
}
