// [12-06 N3 · 실기기2] 내 지원 장기 카드 — '계약 기간이 끝났어요'를 배너와 카드 아래 맥락 줄이 두 번 말했다.
//
//   CEO-1 배너와 맥락 줄이 같은 판정(_showsContractEndedBanner) 하나를 쓴다 · 맥락 줄은 배너가 보이면 생략한다.
//   CEO-2 빈 맥락 줄이면 구분선도 그리지 않는다(빈 줄 위 선만 남지 않게).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String p) => File(p).readAsStringSync();

void main() {
  test('CEO-1 배너·맥락 줄 같은 판정 · 배너가 보이면 맥락 줄 생략', () {
    final status = _read('lib/screens/user/my_applications_screen_status.dart');
    expect(status.contains('bool _showsContractEndedBanner(ApplicationModel app)'), isTrue);
    final banner = status.indexOf("'계약 기간이 끝났어요 · 연장 여부를 사업장이 정하는 중이에요'");
    final gate = status.lastIndexOf('if (_showsContractEndedBanner(app))', banner);
    expect(gate, greaterThan(-1), reason: '배너는 공용 판정으로 연다');

    final ctx = _read('lib/screens/user/my_applications_screen_context.dart');
    final line = ctx.indexOf("'계약 기간이 끝났어요',");
    expect(line, greaterThan(-1));
    final skip = ctx.lastIndexOf('if (_showsContractEndedBanner(app)) return const SizedBox.shrink();', line);
    expect(skip, greaterThan(ctx.lastIndexOf('if (app.isLongTermApplication && rdDate != today) {', line)),
        reason: '같은 분기 안에서 먼저 생략');
  });

  test('CEO-2 빈 맥락 줄이면 구분선 0', () {
    final cards = _read('lib/screens/user/my_applications_screen_cards.dart');
    final i = cards.indexOf('final ctxRow = _buildContextRow(app, contract, now: now);');
    expect(i, greaterThan(-1));
    final j = cards.indexOf('Container(height: 1, color: AppColors.grey100)', i);
    final empty = cards.indexOf('return const <Widget>[];', i);
    expect(empty, greaterThan(i));
    expect(empty, lessThan(j), reason: '빈 줄 판정이 구분선보다 먼저');
    expect(RegExp(r'_buildContextRow\(app, contract, now: now\)').allMatches(cards).length, 1,
        reason: '맥락 줄을 구분선 밖에서 또 그리지 않는다');
  });
}
