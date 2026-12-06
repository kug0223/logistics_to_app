// [HOME-V2-07.1] 좌석 반납 후 Home 인력 현황 신선도
//
// HOME-V2-07 READ에서 확인된 것:
//   · Home `근태 확인` → AttendanceStatusDialog 안에는 NO_SHOW 좌석 반납
//     (_releaseNoshowSeat → releaseNoshowSeat CF) 경로가 함께 있다.
//   · 좌석을 반납하면 slot confirmed가 줄어 staffing shortage가 바뀐다.
//   · 그런데 Home은 _loadTodayAttendance()만 다시 돌렸다. 그래서 같은 카드
//     안에서 `근태 확인`은 갱신되고 바로 옆 `부족`은 낡은 채로 남았고,
//     공고·근무 탭에도 아무 신호가 가지 않았다.
//
// 이것은 근태 mutation이 아니라 staffing mutation이다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/app_source.dart';

const _homePath = 'lib/screens/business_admin/business_admin_home_screen.dart';
const _dialogPath =
    'lib/screens/business_admin/dialogs/attendance_status_dialog.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  return readAppSource(p);
}

String _codeOf(String b) =>
    b.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _flat(String b) => b.replaceAll(RegExp(r'\s+'), ' ');

String _bodyOf(String source, String signature) {
  final start = source.indexOf(signature);
  if (start == -1) throw StateError('$signature 를 찾지 못함');
  var paren = 0;
  var afterParams = start;
  for (var i = source.indexOf('(', start); i < source.length; i++) {
    if (source[i] == '(') paren++;
    if (source[i] == ')') {
      paren--;
      if (paren == 0) {
        afterParams = i;
        break;
      }
    }
  }
  final open = source.indexOf('{', afterParams);
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    if (source[i] == '{') depth++;
    if (source[i] == '}') {
      depth--;
      if (depth == 0) return source.substring(start, i + 1);
    }
  }
  throw StateError('$signature 본문의 끝을 찾지 못함');
}

// ═══════════════════════════════════════════════════════════════
// caller replica — dialog 결과 처리
// ═══════════════════════════════════════════════════════════════

class HomeRefreshLog {
  bool attendance = false;
  bool staffing = false;
  bool notified = false;
  int notifyCount = 0;
}

/// `_openTodayAttendanceDialog`의 결과 처리 재현.
HomeRefreshLog onAttendanceDialogClosed(bool? changed, {bool mounted = true}) {
  final log = HomeRefreshLog();
  if ((changed ?? false) && mounted) {
    log.attendance = true;
    log.staffing = true;
    log.notified = true;
    log.notifyCount++;
  }
  return log;
}

/// self-origin skip 계약 재현 (`_onAdminMutation`).
bool homeRebuildsOnOwnMutation({required String origin}) {
  if (origin == 'home') return false;
  return true;
}

void main() {
  // ══════════════════════════════════════════════════════════════
  // §6 A~D — caller 동작
  // ══════════════════════════════════════════════════════════════
  group('01. dialog 결과 처리', () {
    test('01-a 변경 없음(null) → 아무 reload도 없다', () {
      final log = onAttendanceDialogClosed(null);
      expect(log.attendance, false);
      expect(log.staffing, false);
      expect(log.notified, false);
    });

    test('01-b 변경 없음(false) → 아무 reload도 없다', () {
      final log = onAttendanceDialogClosed(false);
      expect(log.attendance, false);
      expect(log.staffing, false);
      expect(log.notified, false);
    });

    test('01-c 변경 있음 → 근태 재조회', () {
      expect(onAttendanceDialogClosed(true).attendance, true);
    });

    test('01-d 변경 있음 → 인력 현황도 재조회', () {
      expect(onAttendanceDialogClosed(true).staffing, true,
          reason: '좌석 반납이 shortage를 바꾼다');
    });

    test('01-e 변경 있음 → home origin으로 1회만 알린다', () {
      final log = onAttendanceDialogClosed(true);
      expect(log.notified, true);
      expect(log.notifyCount, 1);
    });

    test('01-f unmounted면 아무것도 하지 않는다', () {
      final log = onAttendanceDialogClosed(true, mounted: false);
      expect(log.attendance, false);
      expect(log.staffing, false);
      expect(log.notified, false);
    });
  });

  // ══════════════════════════════════════════════════════════════
  // §4 §6-D — self-origin
  // ══════════════════════════════════════════════════════════════
  group('02. self-origin 중복 방지', () {
    test('02-a Home이 낸 mutation은 Home을 다시 refresh하지 않는다', () {
      expect(homeRebuildsOnOwnMutation(origin: 'home'), false);
    });

    test('02-b 다른 탭이 낸 mutation은 Home을 refresh한다', () {
      expect(homeRebuildsOnOwnMutation(origin: 'jobs'), true);
      expect(homeRebuildsOnOwnMutation(origin: 'workforce'), true);
    });

    test('02-c Home은 loader 두 개로 이미 갱신됐다 — 전체 refresh 불필요', () {
      final log = onAttendanceDialogClosed(true);
      expect(log.attendance && log.staffing, true);
      expect(homeRebuildsOnOwnMutation(origin: 'home'), false);
    });
  });

  // ══════════════════════════════════════════════════════════════
  // 소스 고정
  // ══════════════════════════════════════════════════════════════
  group('03. Home caller 소스', () {
    final home = _src(_homePath);
    final body = _flat(
        _codeOf(_bodyOf(home, 'Future<void> _openTodayAttendanceDialog(')));

    test('03-a 성공 분기에서 세 가지를 모두 한다', () {
      expect(body.contains('if ((changed ?? false) && mounted) {'), true);
      expect(body.contains('unawaited(_loadTodayAttendance());'), true);
      expect(body.contains('unawaited(_loadStaffingReadiness());'), true);
      expect(
        body.contains('WorkforceController.notifyDataChanged( '
            'origin: AdminMutationOrigin.home, );'),
        true,
      );
    });

    test('03-b 성공 분기 밖에는 아무것도 없다 (§7 열기/닫기 read 0)', () {
      final open = body.indexOf('if ((changed ?? false) && mounted) {');
      final before = body.substring(0, open);
      expect(before.contains('_loadStaffingReadiness'), false);
      expect(before.contains('_loadTodayAttendance'), false);
      expect(before.contains('notifyDataChanged'), false);
    });

    test('03-c notifyDataChanged는 이 경로에 1회뿐이다', () {
      expect('notifyDataChanged'.allMatches(body).length, 1);
    });

    // [R6-T1b J11 D1] 열기는 AdminScopedDialogs 공통 규칙(대상 → focus → 단일 → 선택 시트 · 취소 = 열기 0)으로 옮겼다.
    //   같은 계약 — 오늘 날짜 · 홈의 사업장 목록 · 바깥 눌러 닫기 금지 · 범위 = 해석된 사업장 목록 — 을 두 곳에서 본다.
    test('03-d dialog 인자 계약 무변경', () {
      expect(body.contains('await AdminScopedDialogs.openAttendance('), true);
      expect(body.contains('date: today,'), true);
      expect(body.contains('targetBusinessId: initialBusinessId,'), true);
      expect(body.contains('businesses: businesses,'), true);
      final open = _flat(_codeOf(_bodyOf(
          File('lib/business_scope/admin_scoped_dialogs.dart').readAsStringSync(),
          'static Future<bool?> openAttendance(')));
      expect(open.contains('barrierDismissible: false,'), true);
      expect(open.contains('date: date, businessIds: s.businessIds, initialBusinessId: s.businessId, businesses: businesses,'), true);
    });

    test('03-e self-origin skip 계약이 그대로다', () {
      final onMut = _codeOf(_bodyOf(home, 'void _onAdminMutation('));
      expect(
        _flat(onMut).contains(
            'if (WorkforceController.lastMutationOrigin == AdminMutationOrigin.home) { return; }'),
        true,
      );
    });
  });

  group('04. 좌석 반납 경로 전제', () {
    final dialog = _src(_dialogPath);

    test('04-a 좌석 반납이 이 다이얼로그 안에 있다', () {
      final body =
          _codeOf(_bodyOf(dialog, 'Future<void> _releaseNoshowSeat('));
      expect(body.contains('releaseNoshowSeat(') , true);
      expect(body.contains('_hasChanges = true;'), true,
          reason: 'dialog가 true를 반환해야 Home이 알 수 있다');
    });

    test('04-b 반납 성공 시에만 변경으로 기록한다', () {
      final body =
          _codeOf(_bodyOf(dialog, 'Future<void> _releaseNoshowSeat('));
      // [12-06 FSM B4] 결과 모름(null)도 서버가 반납했을 수 있어 변경으로 기록하고 다시 읽는다 — 확정 실패(false)만 기록 0.
      final fail = body.indexOf('if (!success) return;');
      final mark = body.lastIndexOf('_hasChanges = true;');
      final unknown = body.indexOf('if (success == null) {');
      expect(unknown, greaterThan(-1));
      expect(unknown, lessThan(fail));
      expect(fail, greaterThan(-1));
      expect(fail, lessThan(mark));
    });
  });

  // ══════════════════════════════════════════════════════════════
  // §5 §6-E — 범위 / 무회귀
  // ══════════════════════════════════════════════════════════════
  group('05. 무회귀', () {
    final home = _src(_homePath);

    test('05-a 부족 tap 경로의 기존 refresh 계약 유지', () {
      final body = _flat(_codeOf(
          _bodyOf(home, 'Future<void> _navigateToDayApplicantsForDate(')));
      expect(body.contains('unawaited(_loadStaffingReadiness());'), true);
      expect(
        body.contains('WorkforceController.notifyDataChanged( '
            'origin: AdminMutationOrigin.home, );'),
        true,
      );
      expect(body.contains('if ((changed ?? false) && mounted) {'), true);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('05-b Today는 여전히 staffing과 attendance를 한 그룹에서 말한다 (§5)', () {
      // [HOME-V2-08D.3] 07.1이 고치려던 것은 "좌석이 반납됐는데 옆 숫자가 낡는" 일이다.
      //   그 전제는 **두 영역이 같은 그룹 안에 있다**는 것 — 그건 그대로다.
      // [F1 · 판정304b] 오늘 그룹이 `오늘의 근무` 카드 하나(_todayCard)로 바뀌었다 — 업무 현황(회차 · 배정 C)과
      //   출퇴근 기록(근태)이 같은 카드 본문(body)에 쌓인다. HOME-V2 요약 줄·출근 줄·issue row 는 없어졌다.
      final card = _codeOf(_bodyOf(home, 'Widget _todayCard('));
      expect(card.contains("_sectionHeader(context, s, '오늘의 근무'),"), true);
      final ops = _codeOf(_bodyOf(home, 'Widget _buildTodayOps('));
      expect(ops.contains("key: const ValueKey('admin-home-today-scale'),"), true, reason: '업무 현황(staffing) 줄');
      expect(ops.contains("key: const ValueKey('admin-home-today-records'),"), true, reason: '출퇴근 기록(attendance) 줄');
      expect(ops.contains('return _todayCard(context, s, body);'), true, reason: '같은 카드 본문');
    });

    test('05-c 좌석 반납이 움직이는 두 수치가 같은 그룹에서 읽힌다', () {
      // 부족(staffing)과 근태 확인(attendance)이 여전히 같은 카드에서 함께 보인다.
      // 하나만 갱신되면 사용자가 바로 모순을 보게 되는 구조 — 그래서 07.1이 필요했다.
      // [F1 · 판정304b] 좌석 반납이 움직이는 수치 = 오늘 카드의 `배정 {C}건`(업무 회차)과 `출근 {I}건`(출퇴근 기록).
      //   두 수치가 같은 카드에서 읽히고, 근태 다이얼로그 복귀가 두 원천을 함께 다시 읽는다(07.1 의 뜻).
      final ops = _codeOf(_bodyOf(home, 'Widget _buildTodayOps('));
      expect(ops.contains(r"[('배정 ', lbl, false), ('${board.c}건', val, false)],"), true);
      expect(ops.contains("[('출근 ', lbl, false),"), true);
      final open = _flat(_codeOf(_bodyOf(home, 'Future<void> _openTodayAttendanceDialog(')));
      expect(open.contains('unawaited(_loadTodayAttendance());'), true);
      expect(open.contains('unawaited(_loadTodayUnits());'), true, reason: '배정 C 원천');
      expect(open.contains('unawaited(_loadStaffingReadiness());'), true);
    });

    test('05-d section name 무변경', () {
      // [F1 · 판정304b §4] 섹션 이름이 판정으로 바뀌었다 — 이름이 코드에 있다는 고정은 그대로.
      for (final name in ["'오늘의 근무'", "'처리할 일'", "'다가오는 근무'"]) {
        expect(home.contains(name), true, reason: name);
      }
    });

    test('05-e Home 초기 로드에 read를 더하지 않았다 (§7)', () {
      final refresh = _codeOf(_bodyOf(home, 'Future<void> _refresh('));
      expect(refresh.contains('_loadCanonicalSummary()'), true);
      expect(refresh.contains('_loadStaffingReadiness()'), true);
      expect(refresh.contains('_loadTodayAttendance()'), true);
      // loader 자체는 늘지 않았다
      final loaders = RegExp(r'Future<void> _load\w+\(')
          .allMatches(_codeOf(home))
          .length;
      expect(loaders, 5,
          reason:
              'canonicalSummary · staffingReadiness · todayAttendance · readiness · businesses');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('05-f 새 refresh architecture를 만들지 않았다 (§1)', () {
      final code = _codeOf(home);
      expect(code.contains('typedInvalidation'), false);
      expect(code.contains('MutationKind'), false);
      expect(
        RegExp(r'AdminMutationOrigin\.\w+').allMatches(code).every(
            (m) => m.group(0) == 'AdminMutationOrigin.home'),
        true,
        reason: 'Home은 home origin만 발행한다',
      );
    });
  });
}
