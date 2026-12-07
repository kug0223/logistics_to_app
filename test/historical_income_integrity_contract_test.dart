// [.6-P2] 과거 수입 이력 계약.
//
//   지키는 문장은 둘이다.
//
//     실제로 일한 사실은 지금의 지원서 상태가 지우지 못한다.
//     모르는 것과 없는 것을 같은 화면으로 그리지 않는다.
//
//   줄 선택 규칙은 Dart 로 재구현해 경계를 직접 고정하고(순수 함수),
//   화면 배선은 소스 문자열로 고정한다. 둘 다 없으면 한쪽만 고쳐도 통과한다.
//
//   [P3 · 2026-12-07 핀 갱신] 줄 선택은 이제 공용 회차 계산(WorkerEarnings.listed)이다 — 시험 안 재구현 대신
//     실제 함수를 부른다. 바뀐 핀: (1) 장기 지원서의 여러 근무일은 날짜마다 한 줄(판정 §3·§4.7 · 예전 '달에 한 줄'
//     은 기각된 구조), (2) 실제 근무 판정은 상태 집합(present/late/early_leave)이 아니라 출근 기록 + 노쇼·결근·출근 확인
//     필요 제외(요약 '정산 중' 과 같은 집합 — 줄과 소계가 같은 회차를 쓴다). 지키는 두 문장은 그대로다.

import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/utils/worker_earnings.dart';
import 'support/server_source.dart';

String _codeOf(String src) => src
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

String _fnOf(String src, String name, int chars) {
  final i = src.indexOf(name);
  expect(i, greaterThan(-1), reason: '$name 을 찾지 못했다');
  final e = (i + chars) > src.length ? src.length : i + chars;
  return src.substring(i, e);
}

// ─────────────────────────────────────────────────────────────
// 줄 선택 — 화면 _incomeRows 가 쓰는 공용 회차 목록(WorkerEarnings.listed)
// ─────────────────────────────────────────────────────────────

/// 서버 ACTUAL_WORK_STATUSES 와 같은 집합(시험 입력에서 출근 기록을 붙이는 상태).
const actualWorkStatuses = {'present', 'late', 'early_leave'};

class App {
  const App(this.id, this.status, this.month, {this.longTerm = false});
  final String id;
  final String status;
  final int month;
  final bool longTerm;
}

class Att {
  const Att(this.applicationId, this.status, this.month, this.day);
  final String applicationId;
  final String status;
  final int month;
  final int day;
}

class Row {
  const Row(this.key, this.hasApp, this.historical);
  final String key;
  final bool hasApp;
  final bool historical;

  @override
  bool operator ==(Object o) =>
      o is Row && o.key == key && o.hasApp == hasApp &&
      o.historical == historical;

  @override
  int get hashCode => Object.hash(key, hasApp, historical);

  @override
  String toString() => '$key(app=$hasApp,hist=$historical)';
}

DateTime _kst(int m, int d, [int h = 0]) => DateTime.utc(2026, m, d, h).subtract(const Duration(hours: 9));

ApplicationModel _model(App a) => ApplicationModel.fromMap({
      'uid': 'w1',
      'businessId': 'b1',
      'businessName': 'QA',
      'status': a.status,
      'type': a.longTerm ? AppType.longTerm : AppType.shortTerm,
      'workDate': Timestamp.fromDate(_kst(a.month, 1)),
      'appliedAt': Timestamp.fromDate(_kst(a.month, 1)),
      'startTime': '09:00',
      'endTime': '10:00',
      'wage': 10000,
      'wageType': 'daily',
      if (a.longTerm) 'workDays': const ['월', '화', '수', '목', '금', '토', '일'],
      if (a.longTerm) 'workEndDate': Timestamp.fromDate(_kst(12, 31)),
      'selectedWorkType': '분류',
    }, a.id);

AttendanceModel _attModel(Att t, int i) => AttendanceModel.fromMap({
      'applicationId': t.applicationId,
      'userId': 'w1',
      'businessId': 'b1',
      'businessName': 'QA',
      'workDate': Timestamp.fromDate(_kst(t.month, t.day)),
      if (actualWorkStatuses.contains(t.status)) 'checkIn': Timestamp.fromDate(_kst(t.month, t.day, 9)),
      'status': t.status,
      'wageStatus': 'pending',
      'createdAt': Timestamp.fromDate(_kst(t.month, t.day)),
    }, 'att$i');

/// 화면이 그리는 수입 줄 — 공용 회차 목록(검토 중 지원 줄은 이 계약 밖). 지원서 상태는 **앞으로의 약속**에만 쓰인다.
///   historical = 그 줄이 실제 근태에서 왔다(약속에서 온 줄이 아니다).
List<Row> incomeRows(List<App> apps, List<Att> atts, int month) {
  final e = WorkerEarnings.compute(
    year: 2026,
    month: month,
    now: _kst(12, 31, 23),
    applications: apps.map(_model).toList(),
    attendances: [for (var i = 0; i < atts.length; i++) _attModel(atts[i], i)],
  );
  return [
    for (final o in e.listed) Row(o.app?.id ?? o.att!.applicationId, o.app != null, !o.fromPromise),
  ];
}

void main() {
  late String screen;
  late String cf;

  setUpAll(() {
    screen = _codeOf(
        readRepoSource('lib/screens/user/income_detail_screen.dart'));
    cf = _codeOf(readRepoSource('functions/src/index.ts'));
  });

  // ───────────────────────────────────────────────────────────
  group('P2-1x 과거 근무는 지원서 상태가 지우지 못한다 (§13)', () {
    test('1 실근무 + 유효 지원서 → 줄이 보인다', () {
      final r = incomeRows(
        const [App('a1', 'CONFIRMED', 9)],
        const [Att('a1', 'present', 9, 1)],
        9,
      );
      expect(r, [const Row('a1', true, false)]);
    });

    test('2 같은 근태 + 지원서 CANCELED → 줄이 그대로 보인다', () {
      final r = incomeRows(
        const [App('a1', 'CANCELED', 9)],
        const [Att('a1', 'present', 9, 3)],
        9,
      );
      expect(r, [const Row('a1', true, true)],
          reason: '일한 사실은 관계가 끝나도 남는다');
    });

    test('2b 지원서가 이전 달로 시작한 장기라도 근무한 달에 보인다', () {
      // 장기 지원서는 workDate 가 시작일이라 이 달의 _monthApps 에 없다.
      //   그래도 이 달에 일했으면 줄이 서야 한다.
      final r = incomeRows(
        const [App('a1', 'CANCELED', 6)],
        const [Att('a1', 'late', 9, 12)],
        9,
      );
      expect(r, [const Row('a1', true, true)]);
    });

    test('3 NO_SHOW 만 있으면 일반 근무 줄이 아니다', () {
      final r = incomeRows(
        const [App('a1', 'CANCELED', 9)],
        const [Att('a1', 'NO_SHOW', 9, 3)],
        9,
      );
      expect(r, isEmpty);
    });

    test('4 결근만 있으면 일반 근무 줄이 아니다', () {
      final r = incomeRows(
        const [App('a1', 'CANCELED', 9)],
        const [Att('a1', 'absent', 9, 3)],
        9,
      );
      expect(r, isEmpty);
    });

    test('5 지원서가 없어도 실근무는 조용히 사라지지 않는다', () {
      final r = incomeRows(
        const [],
        const [Att('gone', 'present', 9, 7)],
        9,
      );
      expect(r, [const Row('gone', false, true)],
          reason: '지원서 조회 실패·200건 밖 이탈이 근무를 지우면 안 된다');
    });

    test('5b 조퇴도 실근무다 — 서버 canonical 표기를 쓴다', () {
      final r = incomeRows(
        const [App('a1', 'CANCELED', 9)],
        const [Att('a1', 'early_leave', 9, 3)],
        9,
      );
      expect(r, [const Row('a1', true, true)]);
      expect(actualWorkStatuses.contains('early_leave'), isTrue);
    });

    test('중복 없음 — 유효 지원서가 근태도 가지면 한 줄이다', () {
      final r = incomeRows(
        const [App('a1', 'CONFIRMED', 9)],
        const [Att('a1', 'present', 9, 3), Att('a1', 'present', 9, 4)],
        9,
      );
      expect(r.length, 1, reason: '단기 약속은 회차 하나 — 같은 지원서의 근태는 그 회차에 붙는다');
    });

    test('[P3 핀 갱신] 장기 지원서의 여러 근무일은 날짜마다 한 줄(지원서가 끝나도 남는다)', () {
      final r = incomeRows(
        const [App('a1', 'CANCELED', 6, longTerm: true)],
        const [Att('a1', 'present', 9, 20), Att('a1', 'present', 9, 5)],
        9,
      );
      expect(r.length, 2, reason: '판정 §3: 지원서당 한 줄 + 첫 근태는 기각된 구조');
    });

    test('다른 달 근무는 이 달 줄이 아니다', () {
      final r = incomeRows(
        const [App('a1', 'CANCELED', 9)],
        const [Att('a1', 'present', 8, 3)],
        9,
      );
      expect(r, isEmpty);
    });
  });

  // ───────────────────────────────────────────────────────────
  group('P2-2x 월 합계 (§7)', () {
    test('7 합계는 근태에서 나오므로 종료 전후가 같다', () {
      // [P3 핀 갱신] 공용 계산의 근태 회차 판정은 지원서 상태를 보지 않는다(예정만 유효 약속을 요구).
      AttendanceModel confirmed(String appId) => AttendanceModel.fromMap({
            'applicationId': appId,
            'userId': 'w1',
            'businessId': 'b1',
            'businessName': 'QA',
            'workDate': Timestamp.fromDate(_kst(9, 3)),
            'checkIn': Timestamp.fromDate(_kst(9, 3, 9)),
            'status': 'present',
            'wageStatus': 'confirmed',
            'finalWage': 10000,
            'wageDetail': {'wageType': 'daily', 'baseWage': 10000, 'totalAmount': 10000, 'netWage': 10000},
            'createdAt': Timestamp.fromDate(_kst(9, 3)),
          }, 'c1');
      int confirmedOf(String status) => WorkerEarnings.compute(
            year: 2026,
            month: 9,
            now: _kst(9, 30),
            applications: [_model(App('a1', status, 9))],
            attendances: [confirmed('a1')],
          ).of(EarningsBucket.confirmed).known;
      expect(confirmedOf('CONFIRMED'), 10000);
      expect(confirmedOf('CANCELED'), 10000, reason: '합계가 지원서 상태를 보면 종료로 금액이 사라진다');
    });

    test('7b 줄 합계 == 월 합계 라는 불변식을 만들지 않는다', () {
      // 장기는 달에 한 줄이므로 줄에 찍힌 금액의 합이 월 합계와 다를 수 있다.
      //   화면이 둘을 같다고 주장하는 코드가 없어야 한다.
      expect(screen.contains('_wageCompleted =='), isFalse);
      expect(screen.contains('assert(') && screen.contains('_wageCompleted'),
          isFalse);
    });
  });

  // ───────────────────────────────────────────────────────────
  group('P2-3x 스냅샷 (§6)', () {
    test('6 과거 줄이 공고를 다시 읽지 않는다', () {
      for (final forbidden in <String>[
        "collection('tos')", 'TOModel', 'getTOById', 'posting',
      ]) {
        expect(screen.contains(forbidden), isFalse, reason: forbidden);
      }
    });

    test('6b 금액·상태는 근태 스냅샷에서 온다', () {
      final f = _fnOf(screen, 'Widget _buildWorkRecord(', 2600);
      // [HB3-VISIBILITY 2026-11-25] 근무자에게는 확정·이체 완료일 때만 보이는 공개 값으로 읽는다(마감 취소 건 숨김).
      // [P3 핀 갱신] 줄 금액은 공용 회차의 세전(gross) — 공용 계산이 displayWageDetail(세전) · displayWage(실수령)만 읽는다.
      expect(f.contains('occ.gross'), isTrue);
      expect(screen.contains('finalWage'), isFalse,
          reason: '확정 조건 없이 finalWage 를 직접 그리면 마감 취소된 금액이 보인다');
      final shared = _codeOf(readRepoSource('lib/utils/worker_earnings.dart'));
      expect(shared.contains('att.displayWageDetail'), isTrue);
      expect(shared.contains('att.displayWage'), isTrue);
      expect(shared.contains('att.wageDetail'), isFalse, reason: '공개 gate 를 거치지 않은 내역을 읽지 않는다');
      final model = _codeOf(
          readRepoSource('lib/models/core/attendance_model.dart'));
      expect(
          model.contains(
              'int? get displayWage =>\n      (isWageConfirmed || isWageTransferred) ? finalWage : null;'),
          isTrue,
          reason: 'displayWage = 근태 스냅샷 finalWage · 확정·이체 완료만');
      // [SIM-WORKER-WAGE-VIEW] 상태 판정은 급여 상세와 한 벌(WorkerWageStatus)로
      //   옮겼다 — 그 판정도 근태 스냅샷(wageStatus)을 읽는다.
      expect(f.contains('WorkerWageStatus.of(att)'), isTrue);
      final util = _codeOf(
          readRepoSource('lib/utils/worker_wage_status.dart'));
      expect(
          util.contains('att.wageStatus == AttendanceModel.wageTransferred'),
          isTrue);
    });

    test('6c 서버 근태 조회가 지원서를 조인하지 않는다', () {
      final f = _fnOf(cf, 'export const getMyMonthlyAttendances', 1600);
      expect(f.contains('.where("userId", "==", uid)'), isTrue);
      expect(f.contains('applications'), isFalse,
          reason: '서버가 지원서로 거르면 클라이언트를 고쳐도 소용없다');
    });
  });

  // ───────────────────────────────────────────────────────────
  group('P2-4x ERROR != EMPTY (§11)', () {
    test('8 성공 + 0건 → 없다고 말한다', () {
      expect(screen.contains("'아직 이번 달 수입이 없어요'"), isTrue);
      // 그 문구는 실패가 아닌 갈래에만 있어야 한다.
      final i = screen.indexOf("'아직 이번 달 수입이 없어요'");
      final before = screen.substring(0, i);
      final lastEmptyGate = before.lastIndexOf('_incomeRows.isEmpty');
      final lastFailGate = before.lastIndexOf('_loadFailed && _incomeRows.isEmpty');
      expect(lastEmptyGate, greaterThan(lastFailGate),
          reason: '실패 갈래가 빈 문구로 떨어지면 안 된다');
    });

    test('9 실패 + 0건 → 오류 상태와 재시도', () {
      expect(screen.contains('_loadFailed && _incomeRows.isEmpty'), isTrue);
      expect(screen.contains('_buildLoadErrorState('), isTrue);
      final f = _fnOf(screen, 'Widget _buildLoadErrorState(', 1200);
      expect(f.contains('불러오지 못했'), isTrue);
      expect(f.contains('수입이 없는 것이 아니라'), isTrue);
      expect(f.contains('onPressed: _isLoading ? null : _loadAll'), isTrue,
          reason: '재시도 경로가 있어야 한다');
      expect(f.contains('수입이 없어요'), isFalse);
    });

    test('10 이전 데이터가 있으면 유지하고 오류를 표시한다', () {
      expect(screen.contains('if (_loadFailed) _buildStaleBanner(s)'), isTrue);
      final f = _fnOf(screen, 'Widget _buildStaleBanner(', 1200);
      expect(f.contains('마지막으로 확인된 내역'), isTrue);
      expect(f.contains('_loadAll'), isTrue);
    });

    test('10b 금액도 모를 때는 0원이라고 말하지 않는다', () {
      expect(screen.contains("_loadFailed ? '확인 불가'"), isTrue);
    });

    test('10c 리더가 실패를 빈 목록으로 바꾸지 않는다', () {
      final att = _codeOf(readRepoSource(
          'lib/services/firestore/attendance_firestore.dart'));
      // [WORKER-HOME-STARTUP.23] 진행 중 공유를 넣으며 실제 읽기는 _fetchMyMonthlyAttendances 로 나뉘었다.
      final entry = _fnOf(att, 'Future<List<AttendanceModel>> getMyMonthlyAttendances(', 2000);
      expect(entry.contains('_fetchMyMonthlyAttendances('), isTrue);
      final f = _fnOf(att, 'Future<List<AttendanceModel>> _fetchMyMonthlyAttendances(', 2600);
      expect(f.contains('rethrow'), isTrue,
          reason: '빈 목록을 돌려주면 화면은 실패를 알 수 없다');
    });
  });

  // ───────────────────────────────────────────────────────────
  group('P2-5x 화면 배선', () {
    test('줄 선택이 근태 기반이다(공용 회차 목록)', () {
      expect(screen.contains('List<_IncomeRow> get _incomeRows'), isTrue);
      final f = _fnOf(screen, 'List<_IncomeRow> get _incomeRows', 1800);
      expect(f.contains('_earnings.listed'), isTrue);
    });

    test('[P3 핀 갱신] 실근무 줄 = 출근 기록 · 노쇼/결근은 일반 근무 줄이 아니다', () {
      // 예전 화면 전용 _isActualWork(상태 3종)는 공용 계산의 출근 기록 + isNonEarning 판정으로 옮겼다(요약 '정산 중' 과 같은 집합).
      expect(screen.contains('_isActualWork'), isFalse);
      // 서버 쪽 canonical 상수는 그대로다(시험 입력이 이 세 상태에 출근 기록을 붙인다).
      expect(
        cf.contains(
            'const ACTUAL_WORK_STATUSES = ["present", "late", "early_leave"];'),
        isTrue,
      );
    });

    test('옛 지원서-기반 목록이 남아 있지 않다', () {
      expect(screen.contains('List<ApplicationModel> get _workRecords'), isFalse,
          reason: '지원서 상태로 과거를 거르던 목록이 사라져야 한다');
    });

    test('지원서 없는 줄은 상세를 열지 않고 이름을 지어내지 않는다', () {
      final f = _fnOf(screen, 'Widget _buildWorkRecord(', 4800);
      expect(f.contains('onTap: app == null'), isTrue);
      expect(f.contains("'사업장 정보 없음'"), isTrue);
      expect(f.contains("'근무 기록 · 상세 확인 필요'"), isTrue);
    });
  });
}
