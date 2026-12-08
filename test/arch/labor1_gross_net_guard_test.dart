// [LABOR1 · 대표 12-08 '총인건비는 세전 세후 둘다'] 관리자 급여 합계 세전·실수령 — 사본 재발 방지 구조 가드.
//   L1 관리자 합계 표면 7곳은 공용 두 줄(GrossNetTotal)로 그린다 — 화면마다 세전/실수령 줄을 따로 만들지 않는다.
//   L2 건별 세전 정의는 AttendanceModel.settledGross 하나 · 합은 SettledPaySum 하나(통계 서비스 포함).
//   L3 세전(totalAmount) 합을 화면·서비스에서 인라인으로 더하지 않는다(허용 목록 외).
//   L4 서버 급여 요약 writer 두 곳(트리거 · 재계산)이 세전 합과 모름 건수를 같이 쓴다 — totalPayout 은 그대로.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _code(String path) => File(path)
    .readAsStringSync()
    .replaceAll('\r\n', '\n')
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

Iterable<File> _dart(String root) =>
    Directory(root).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));

String _rel(File f) => f.path.replaceAll('\\', '/').replaceFirst(RegExp(r'^.*?lib/'), 'lib/');

/// 근로자 쪽 중간정산 요청 금액(관리자 합계 아님 · LABOR1 범위 밖).
const _grossInlineAllowed = {'lib/screens/user/interim_settlement_request_screen.dart'};

void main() {
  test('L1 관리자 합계 표면은 GrossNetTotal', () {
    const surfaces = [
      'lib/screens/business_admin/admin_stats_screen.dart',
      'lib/screens/business_admin/admin_month_detail_screen.dart',
      'lib/screens/business_admin/payroll/payroll_payment_dashboard_detail.dart',
      'lib/screens/business_admin/payroll/payroll_worker_detail_screen.dart',
      'lib/screens/business_admin/payroll/payroll_overview_screen.dart',
      'lib/screens/business_admin/payroll/payroll_overview_month_screen.dart',
    ];
    for (final f in surfaces) {
      expect(_code(f).contains('GrossNetTotal('), isTrue, reason: f);
    }
    // 월 화면은 머리 + 사람 행 두 자리.
    expect(RegExp(r'GrossNetTotal\(').allMatches(_code(surfaces[5])).length, 2);
    // '세전'/'실수령' 줄 이름은 공용 상수 하나 — 표면 파일에 줄 이름 리터럴을 따로 두지 않는다.
    for (final f in surfaces) {
      expect(RegExp(r"""Text\(\s*'(세전|실수령)'""").hasMatch(_code(f)), isFalse, reason: f);
    }
  });

  test('L2 건별 세전 = settledGross 하나 · 합 = SettledPaySum', () {
    final defs = <String>[];
    for (final f in _dart('lib')) {
      if (RegExp(r'int\?\s+get\s+settledGross\b').hasMatch(_code(f.path))) defs.add(_rel(f));
    }
    expect(defs, ['lib/models/core/attendance_model.dart']);
    final svc = _code('lib/services/admin_stats_service.dart');
    expect(RegExp(r'SettledPaySum\.of\(').allMatches(svc).length, greaterThanOrEqualTo(4),
        reason: '월별 · 올해 · 전년 · 월 상세');
    expect(svc.contains('tw += '), isFalse, reason: '월 상세 합계 인라인 0');
    final helper = _code('lib/utils/settled_pay_sum.dart');
    expect(helper.contains('r.settledGross'), isTrue);
    expect(helper.contains('r.settledNet'), isTrue);
  });

  test('L3 세전 합 인라인 0(허용 목록 외)', () {
    final re = RegExp(r'\+=\s*[\w?.!()]*totalAmount\b|fold[^;\n]*totalAmount');
    final hits = <String>{};
    for (final f in _dart('lib')) {
      if (re.hasMatch(_code(f.path))) hits.add(_rel(f));
    }
    expect(hits.difference(_grossInlineAllowed), isEmpty, reason: 'SettledPaySum 을 쓴다');
  });

  test('L4 서버 급여 요약 writer — 세전 합 · 모름 건수 · totalPayout 유지', () {
    final trig = File('functions/src/wage/wage_confirm.ts').readAsStringSync();
    // [GROSS1 12-08] 세전 읽기 식은 shared.ts 하나 — 두 writer 는 import 해 쓴다(사본 정의 0).
    final shared = File('functions/src/wage/shared.ts').readAsStringSync();
    expect(shared.contains('function srvSettledGrossOf('), isTrue);
    expect(trig.contains('function srvSettledGrossOf('), isFalse, reason: '사본 정의 금지');
    expect(trig.contains('srvSettledGrossOf} from "./shared"'), isTrue);
    expect(trig.contains('srvSettledGrossOf(d)'), isTrue);
    expect(trig.contains('totalGross, grossMissingCount,'), isTrue, reason: 'root');
    expect(trig.contains('totalGross: w.gross, grossMissingCount: w.grossMissing'), isTrue, reason: '근무자 행');
    expect(trig.contains('totalPayout, confirmedCount, workerCount: byWorker.size, notTransferredCount,'), isTrue);
    final repair = File('functions/src/wage/payroll_transfer.ts').readAsStringSync();
    expect(repair.contains('totalGross,\n        grossMissingCount,'), isTrue, reason: 'repair root');
    expect(repair.contains('totalGross: w.totalGross,'), isTrue, reason: 'repair 근무자 행');
    // 세전을 실수령으로 만들지 않는다.
    expect(RegExp(r'totalGross\s*[+]?=\s*[^;\n]*finalWage').hasMatch(trig + repair), isFalse);
  });
}
