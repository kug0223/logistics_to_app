// [U1 · 판정302 §3 · 12-05] 빈 '내 지원'의 '날짜 선택하기'는 어디서 열렸든 일자리 탭으로 간다.
//   이전: 일자리 탭 안(onBack 있음)에서만 동작 · 홈·알림·설정에서 push 로 열면 onBack null → 무반응.
//   SW-01..03 탭 전환 자리(UserTabScope.switcherFor): 셸 안 = 가장 가까운 범위 · 셸 밖 = 등록된 root · 해제는 자기 것만
//   CTA-01 버튼 → _goToJobSearch: onBack 우선 · 없으면 화면 닫고 일자리 탭(1)
//   CTA-02 root 등록/해제 배선
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/screens/user/user_tab_scope.dart';

Widget _scope({required void Function(int) sw, required Widget child}) => UserTabScope(
      switchToTab: sw,
      switchToTabWithDate: (_, __) {},
      pendingJobDate: null,
      clearPendingJobDate: () {},
      pendingScheduleMonth: null,
      clearPendingScheduleMonth: () {},
      switchToScheduleNow: () {},
      child: child,
    );

void main() {
  testWidgets('SW-01..03 셸 안 = 범위 · 셸 밖 = root · 해제는 자기 것만', (t) async {
    final got = <String>[];
    void rootSw(int i) => got.add('root$i');
    void scopeSw(int i) => got.add('scope$i');
    void otherSw(int i) => got.add('other$i');

    late BuildContext inside;
    late BuildContext outside;
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Column(children: [
        Builder(builder: (c) {
          outside = c;
          return const SizedBox();
        }),
        _scope(sw: scopeSw, child: Builder(builder: (c) {
          inside = c;
          return const SizedBox();
        })),
      ]),
    ));

    expect(UserTabScope.switcherFor(outside), isNull, reason: '등록 전 셸 밖 = 없음');
    UserTabScope.registerRoot(rootSw);
    UserTabScope.switcherFor(inside)!(1);
    UserTabScope.switcherFor(outside)!(1);
    expect(got, ['scope1', 'root1']);

    UserTabScope.unregisterRoot(otherSw); // 남의 것 해제 시도 = 무시
    expect(UserTabScope.switcherFor(outside), isNotNull);
    UserTabScope.unregisterRoot(rootSw);
    expect(UserTabScope.switcherFor(outside), isNull);
  });

  String src(String p) => File(p).readAsStringSync();

  test('CTA-01 버튼 → onBack 우선 · 없으면 닫고 일자리 탭', () {
    final s = src('lib/screens/user/my_applications_screen_states.dart');
    expect(s.contains('onPressed: () => widget.onBack?.call(),'), isFalse, reason: '무반응 경로');
    expect(s.contains('onPressed: _goToJobSearch,'), isTrue);
    final i = s.indexOf('Future<void> _goToJobSearch() async {');
    expect(i, greaterThan(-1));
    final body = s.substring(i, s.indexOf('\n  }\n', i));
    final iBack = body.indexOf('back();');
    final iSw = body.indexOf('UserTabScope.switcherFor(context)');
    final iPop = body.indexOf('await Navigator.of(context).maybePop();');
    final iCall = body.indexOf('switchTab?.call(1);');
    expect([iBack, iSw, iPop, iCall].every((x) => x > -1), isTrue);
    expect(iBack < iSw && iSw < iPop && iPop < iCall, isTrue,
        reason: '탭 전환 자리는 화면을 닫기 전에 잡는다(닫힌 뒤 context 사용 0)');
  });

  test('CTA-02 UserRootScreen 이 살아 있는 동안만 등록', () {
    final s = src('lib/screens/user/user_root_screen.dart');
    expect(s.contains('UserTabScope.registerRoot(switchToTab);'), isTrue);
    expect(s.contains('UserTabScope.unregisterRoot(switchToTab);'), isTrue);
  });
}
