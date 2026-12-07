// [12-07 U4 · 장부 C4] 표시 스캐너가 '상태 비교 → bool 변수 → 삼항 이름·색' 꼴을 잡는다.
//   예전엔 비교 줄 범위만 봐서 홈 최근 행의 '기타' 사례(isConfirmed ? '확정' : isPending ? '대기' : '기타')를 놓쳤다.
import 'package:flutter_test/flutter_test.dart';

import '../../tools/arch/presentation_scan.dart';

const _oldHome = '''
Widget row(ApplicationModel app) {
  final isConfirmed = app.status == AppStatus.confirmed;
  final isPending = app.status == AppStatus.pending;
  final pad = 8;
  return Text(isConfirmed ? '확정' : isPending ? '대기' : '기타');
}
''';

const _notStatus = '''
Widget row(ApplicationModel app) {
  final isWide = width > 400;
  return Text(isWide ? '넓게' : '좁게');
}
''';

const _marked = '''
Widget row(ApplicationModel app) {
  final isPending = app.status == AppStatus.pending;
  // presentation-ok: 버튼 행동 문구
  return Text(isPending ? '취소하기' : '닫기');
}
''';

Iterable<StatusSite> _bt(String src) =>
    scanStatusSites('lib/x.dart', src).where((s) => s.form == 'bool_ternary');

void main() {
  test('U4-1 양성: 옛 홈 기타 꼴을 잡는다(삼항 줄 · 두 상태 모두)', () {
    final hits = _bt(_oldHome).toList();
    expect(hits.map((s) => s.status).toSet(), containsAll(['CONFIRMED', 'PENDING']));
    expect(hits.every((s) => s.line == 5), isTrue);
    expect(hits.first.labels, containsAll(['확정', '대기', '기타']));
  });

  test('U4-2 음성: 상태 비교가 아닌 bool 삼항은 세지 않는다', () {
    expect(_bt(_notStatus), isEmpty);
  });

  test('U4-3 표식: presentation-ok 줄은 가드가 세지 않는다(검출은 하되 표식 판정은 가드 몫)', () {
    final hits = _bt(_marked).toList();
    expect(hits, isNotEmpty);
    expect(hits.single.line, 4);
  });
}
