// [A1 BIZ 재발 방지 · 2026-12-03] 사업장 맥락을 화면마다 따로 정하는 옛 꼴을 막는다.
//
//   규칙(lib/ 전체 · 주석 제외):
//     last_business_key — `alfit_last_business_id` 직접 사용(허용: lib/business_scope/admin_business_context.dart)
//     direct_dialog     — 사업장 선택형 대화상자 생성자 직접 호출
//                         (AttendanceStatusDialog · DayApplicantsDialog · FixedWorkerManagementDialog ·
//                          허용: lib/business_scope/admin_scoped_dialogs.dart)
//     initial_effective — `initialBusinessId: …effectiveBusinessId` (사장에게 항상 null → 직전/첫 사업장으로 열림)
//
//   기준선 모드: 현재 위반을 test/arch/baselines/business_scope.T1.txt + business_scope.T2.txt(트랙별 · `규칙|파일|개수`)를 합친 값과 **정확히** 비교한다
//     (장치 test/arch/support/arch_baseline.dart · judgment-pending 표식 · 엄격 범위 포함 · R0-T2).
//     · 새 위반(새 파일 · 개수 증가) → 실패.
//     · 고쳐서 줄었는데 기준선에 그대로 남아 있어도 실패 → 기준선을 줄여야 통과(목록이 낡지 않게).
//   ③단계에서 도메인마다 0 이 되면 기준선에서 지운다. 전부 0 이면 기준선 파일이 비고 엄격 모드와 같다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/arch_baseline.dart';


const _contextFile = 'lib/business_scope/admin_business_context.dart';
const _dialogsFile = 'lib/business_scope/admin_scoped_dialogs.dart';

final _lastKey = RegExp(r'alfit_last_business_id');
final _directDialog =
    RegExp(r'\b(?:AttendanceStatusDialog|DayApplicantsDialog|FixedWorkerManagementDialog)\s*\((?!\s*\{)');
final _initialEffective = RegExp(r'initialBusinessId\s*:\s*[^,;\n]*effectiveBusinessId');

/// 줄 주석(`//` 뒤)을 지운 코드. 문자열 안 `//` 도 잘리지만 이 규칙들의 꼴과는 겹치지 않는다.
String stripLineComments(String src) =>
    src.split('\n').map((l) {
      final i = l.indexOf('//');
      return i < 0 ? l : l.substring(0, i);
    }).join('\n');

/// 한 파일의 위반 지점(규칙 · 줄). [path] 는 `lib/...` 꼴.
List<ArchSite> scanSites(String path, String src) {
  final code = stripLineComments(src);
  return [
    if (path != _contextFile) ...regexSites('last_business_key', _lastKey, code),
    if (path != _dialogsFile) ...regexSites('direct_dialog', _directDialog, code),
    ...regexSites('initial_effective', _initialEffective, code),
  ];
}

/// 한 파일의 위반 수(규칙 → 개수). [path] 는 `lib/...` 꼴.
Map<String, int> scanSource(String path, String src) => countSites(scanSites(path, src));

/// 표식(judgment-pending) 반영 판정.
ArchFileScan scanFileSites(String path, String src) => scanWithSites(src, scanSites(path, src));

void main() {
  group('[A1-ARCH] 사업장 맥락 구조 시험(기준선 모드)', () {
    test('ARCH-0 검출기 자체 — 양성/음성', () {
      const pos = '''
final s = prefs.getString('alfit_last_business_id');
showDialog(builder: (_) => AttendanceStatusDialog(date: d, businessIds: ids));
showDialog(builder: (_) => DayApplicantsDialog (date: d));
showDialog(builder: (_) => FixedWorkerManagementDialog(onChanged: () {}));
x(initialBusinessId: up.effectiveBusinessId, a: 1);
x(initialBusinessId: context.read<UserProvider>().effectiveBusinessId);
''';
      expect(scanSource('lib/x.dart', pos),
          {'last_business_key': 1, 'direct_dialog': 3, 'initial_effective': 2});
      const neg = '''
// AttendanceStatusDialog(오늘) 로 연다 — alfit_last_business_id 는 주석
const AttendanceStatusDialog({super.key, required this.date});
State<DayApplicantsDialog> createState() => _DayApplicantsDialogState();
final n = AttendanceStatusDialog.checkoutFailureNote(data);
x(initialBusinessId: target, businessIds: [up.effectiveBusinessId!]);
''';
      expect(scanSource('lib/x.dart', neg), isEmpty);
      expect(scanSource(_contextFile, "const k = 'alfit_last_business_id';"), isEmpty);
      expect(scanSource(_dialogsFile, 'AttendanceStatusDialog(date: d)'), isEmpty);
      expect(scanSource(_dialogsFile, 'f(initialBusinessId: up.effectiveBusinessId)'),
          {'initial_effective': 1}, reason: '모음 파일도 effectiveBusinessId 를 넘기면 안 된다');
    });

    registerArchBaselineTests(
      name: 'business_scope',
      scanFile: scanFileSites,
      fixHint: 'AdminScopedDialogs/AdminBusinessContext 를 쓰세요',
    );

    test('ARCH-2 허용 파일은 실제로 있다', () {
      expect(File(_contextFile).existsSync(), isTrue);
      expect(File(_dialogsFile).existsSync(), isTrue);
    });
  });
}
