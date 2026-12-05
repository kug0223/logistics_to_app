// [A2 CALL 재발 방지 · 2026-12-03] 서버·DB 를 화면마다 따로 부르는 옛 꼴을 막는다.
//
//   규칙(주석 제외):
//     callable_outside_api — lib/api/ 밖의 `httpsCallable(` (서버 호출은 AlfitApi 창구 한 곳 · lib/api/api_transport.dart)
//     firestore_in_ui      — lib/screens/ · lib/widgets/ 의 `FirebaseFirestore.instance` · `.collection(`
//                            (DB 직접 접근은 reads/서비스 계층으로 — 화면 폴더의 `*_reads.dart` 는 읽기 경계 파일이라 제외)
//
//   기준선 모드: 현재 위반을 test/arch/baselines/api_gateway.T1.txt + api_gateway.T2.txt(트랙별 · `규칙|파일|개수`)를 합친 값과 **정확히** 비교한다
//     (장치 test/arch/support/arch_baseline.dart · judgment-pending 표식 · 엄격 범위 포함 · R0-T2).
//     · 새 위반(새 파일 · 개수 증가) → 실패.
//     · 고쳐서 줄었는데 기준선에 그대로 남아 있어도 실패 → 기준선을 줄여야 통과(목록이 낡지 않게).
//   ③단계에서 도메인마다 0 이 되면 기준선에서 지운다. 전부 0 이면 기준선 파일이 비고 엄격 모드와 같다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/arch_baseline.dart';

const _transportFile = 'lib/api/api_transport.dart';

final _callable = RegExp(r'httpsCallable\s*\(');
final _fsInstance = RegExp(r'FirebaseFirestore\.instance\b');
final _collection = RegExp(r'\.collection\s*\(');

/// 줄 주석(`//` 뒤)을 지운 코드. `'https://…'` 같은 문자열 안 `//` 는 앞 글자가 `:` 라 남긴다.
String stripLineComments(String src) => src.split('\n').map((l) {
      final m = RegExp(r'(?<![:])//').firstMatch(l);
      return m == null ? l : l.substring(0, m.start);
    }).join('\n');

bool _isUi(String path) =>
    (path.startsWith('lib/screens/') || path.startsWith('lib/widgets/')) && !path.endsWith('_reads.dart');

/// 한 파일의 위반 지점(규칙 · 줄). [path] 는 `lib/...` 꼴.
List<ArchSite> scanSites(String path, String src) {
  final code = stripLineComments(src);
  return [
    if (!path.startsWith('lib/api/')) ...regexSites('callable_outside_api', _callable, code),
    if (_isUi(path)) ...regexSites('firestore_in_ui', _fsInstance, code),
    if (_isUi(path)) ...regexSites('firestore_in_ui', _collection, code),
  ];
}

/// 한 파일의 위반 수(규칙 → 개수). [path] 는 `lib/...` 꼴.
Map<String, int> scanSource(String path, String src) => countSites(scanSites(path, src));

/// 표식(judgment-pending) 반영 판정.
ArchFileScan scanFileSites(String path, String src) => scanWithSites(src, scanSites(path, src));

void main() {
  group('[A2-ARCH] 서버 호출 창구 구조 시험(기준선 모드)', () {
    test('ARCH-0 검출기 자체 — 양성/음성', () {
      const pos = '''
final r = await FirebaseFunctions.instance.httpsCallable('callableX').call();
final c = _fn.httpsCallable (
  'callableY');
final s = await FirebaseFirestore.instance.collection('users').doc(uid).get();
final q = db.collection('tos');
''';
      expect(scanSource('lib/screens/x_screen.dart', pos), {'callable_outside_api': 2, 'firestore_in_ui': 3});
      expect(scanSource('lib/widgets/w.dart', pos), {'callable_outside_api': 2, 'firestore_in_ui': 3});
      expect(scanSource('lib/services/s.dart', pos), {'callable_outside_api': 2},
          reason: '서비스의 DB 접근은 허용 · 서버 호출은 창구로');
      expect(scanSource('lib/screens/x_reads.dart', pos), {'callable_outside_api': 2},
          reason: '읽기 경계 파일의 DB 접근은 허용 · 서버 호출은 창구로');
      expect(scanSource('lib/api/api_transport.dart', pos), isEmpty);
      expect(scanSource('lib/api/generated/x_api.dart', pos), isEmpty);
      const neg = '''
// FirebaseFirestore.instance.collection('users') 는 주석
// final r = _fn.httpsCallable('callableX');
final url = 'https://example.com//x'; // .collection( 도 주석
final collection = items.collectionName;
await AlfitApi.instance.attendance.checkIn({'a': 1});
''';
      expect(scanSource('lib/screens/x_screen.dart', neg), isEmpty);
    });

    registerArchBaselineTests(
      name: 'api_gateway',
      scanFile: scanFileSites,
      fixHint: '서버는 AlfitApi.instance.<영역>, DB 는 reads/서비스 계층을 쓰세요',
    );

    test('ARCH-2 창구 파일은 실제로 있고 httpsCallable 을 한 번만 쓴다', () {
      final src = stripLineComments(File(_transportFile).readAsStringSync());
      expect(_callable.allMatches(src).length, 1);
    });
  });
}
