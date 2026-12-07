// [B9 · 개념 지도 판정 · 2026-12-07] 출퇴근 보조줄·사람 이름 대체 사본 재발 방지 구조 가드.
//   G1 이름 대체 리터럴(`?? '근무자'` · `: '이름 없음'` · `=> '알 수 없음'` · `?? '지원자'` 등) 0 — PersonName 하나.
//      허용 = 사람 이름이 아닌 곳 · 판정 필요로 남긴 저장 writer(아래 표 · 정확 개수 — 줄면 표도 줄인다).
//   G2 원본 펀치 비교 인라인 0 — AttendancePunchText.differs/actualLine 하나. 관리자 2곳은 actualLine.
//   G3 옛 관리자 보조줄 이름('근무자 원본 기록' · '근무자 기록 ') 0.
//   NEG 검출기 양성/음성 대조.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 파일(lib/ 상대) → 허용 개수.
const _nameAllow = <String, int>{
  // 사업장 이름 대체(사람 아님).
  'lib/screens/super_admin/all_businesses_screen.dart': 1,
  // 결과·시각 '알 수 없음'(사람 아님).
  'lib/screens/super_admin/noshow_pending_review_screen.dart': 5,
  // [판정 필요] 일정 변경 요청 문서에 저장되는 workerName 대체값 — 저장 값 변경이라 이번에 바꾸지 않음.
  'lib/screens/business_admin/dialogs/fixed_worker_management_dialog.dart': 2,
};

final _nameRe = RegExp(
    r"""((\?\?|[^A-Za-z_\s]\s*:|\s:|=>)\s*'(근무자|해당 근무자|이름 없음|알 수 없음)'\s*[,;)}])|(\?\?\s*'지원자')""");

final _punchCmpRe = RegExp(
    r'(originalCheck(In|Out)\b[^;\n]*?\s(==|!=)\s*(?!null\b)[A-Za-z_(])|((==|!=)\s*[^;\n]*originalCheck(In|Out))');

Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'));

String _rel(File f) => f.path.replaceAll('\\', '/').replaceFirst(RegExp(r'^.*?lib/'), 'lib/');

String _code(String s) => s.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

int _count(RegExp re, String code) => re.allMatches(code).length;

void main() {
  test('NEG 검출기 — 옛 꼴은 잡고 공용 호출은 안 잡는다', () {
    const old = r"""
final a = user?.name ?? '근무자';
final b = x.isNotEmpty ? x : '이름 없음';
map.putIfAbsent(uid, () => '알 수 없음');
final c = u?.name ?? '지원자';
final d = '${u?.name ?? '해당 근무자'}님의';
if (attendance.originalCheckIn != attendance.checkIn) {}
if (_trim(a.checkOut) != _trim(a.originalCheckOut)) {}
""";
    expect(_count(_nameRe, old), 5);
    expect(_count(_punchCmpRe, old), 2);
    const ok = r"""
final a = PersonName.worker(user?.name);
final b = PersonName.applicant(x);
_toggleOpt(label: '근무자', selected: true);
const roles = {'USER': '지원자'};
if (attendance.originalCheckIn != null) {}
AttendancePunchText.actualLine(originalCheckIn: a.originalCheckIn, checkIn: a.checkIn);
""";
    expect(_count(_nameRe, ok), 0);
    expect(_count(_punchCmpRe, ok), 0);
  });

  test('G1 이름 대체 리터럴 0(허용 표 정확 일치)', () {
    final hits = <String, int>{};
    for (final f in _dartFiles('lib')) {
      final r = _rel(f);
      if (r == 'lib/presentation/person_name.dart') continue;
      final n = _count(_nameRe, _code(f.readAsStringSync()));
      if (n > 0) hits[r] = n;
    }
    expect(hits, _nameAllow, reason: 'PersonName.worker/applicant/of 를 쓴다');
  });

  test('G2 원본 펀치 비교 인라인 0 · 관리자 2곳 = actualLine', () {
    final hits = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final f in _dartFiles(root)) {
        if (_punchCmpRe.hasMatch(_code(f.readAsStringSync()))) hits.add(_rel(f));
      }
    }
    expect(hits, isEmpty, reason: 'AttendancePunchText.differs/actualLine 를 쓴다');
    for (final p in [
      'lib/screens/business_admin/dialogs/attendance_status_dialog_rows.dart',
      'lib/screens/business_admin/dialogs/wage_confirm_dialog.dart',
    ]) {
      final c = _code(File(p).readAsStringSync());
      expect(c.contains('AttendancePunchText.actualLine('), isTrue, reason: p);
      expect(c.contains("'실제 출퇴근"), isFalse, reason: '문구는 공용 한 곳: $p');
    }
    final w = _code(File('lib/screens/user/attendance_check_screen_actions.dart').readAsStringSync());
    expect(w.contains('AttendancePunchText.differs('), isTrue);
  });

  test('G3 옛 관리자 보조줄 이름 0', () {
    final hits = <String>[];
    for (final f in _dartFiles('lib')) {
      final c = _code(f.readAsStringSync());
      if (c.contains('근무자 원본 기록') || c.contains("'근무자 기록 ")) hits.add(_rel(f));
    }
    expect(hits, isEmpty);
  });
}
