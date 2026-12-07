// [PREDEVICE-ATTENDANCE-WAGE.3] 돈을 확정하는 사람이 판단할 수 있어야 한다
//
// 이번 수정은 계산 규칙을 하나도 바꾸지 않는다. 바꾼 것은 세 가지 가시성이다.
//
//   1. 급여 확정 화면이 근무자가 실제로 누른 시각을 보여주지 않았다.
//      사업장 근태 기준이 적용되면 09:06 출근이 09:30으로, 18:30 퇴근이
//      18:00으로 계산된다. 금액을 정하는 자리에서 그 차이를 볼 수 없으면
//      관리자는 실제 근무를 확인할 근거도, 보정할 이유도 알 수 없다.
//
//   2. 근태 시간 수정은 곧 금액 변경인데 사유가 남지 않았다. 누가·언제는
//      있었지만 왜가 없어, 나중에 그 금액이 맞았는지 재구성할 수 없었다.
//      modifyReason은 이미 모델에도 있고 월별 상세 화면이 이미 읽고 있었다 —
//      writer만 비어 있었다.
//
//   3. 일을 마쳤지만 금액이 확정되기 전인 하루는 예상수입에서도(출근했으므로)
//      실수입에서도(확정 전이므로) 빠져, 근로자에게는 사라진 것처럼 보였다.
//      확정 전 금액을 확정 금액인 양 더하지 않고 건수만 말한다.
//
// DEV runtime: 사유 없는 시간 변경은 쓰기 전에 400으로 거절, 같은 값 재전송은
// 사유 없이 통과, 사유와 함께 수정하면 originalCheckIn 09:06 유지 · checkIn
// 09:00 적용 · modifyReason 저장 · wageStatus pending 복귀 · finalWage 삭제,
// 재계산 시 payable 480분 · confirmed는 skip.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

const _fnsPath = 'functions/src/index.ts';
const _wageDialogPath =
    'lib/screens/business_admin/dialogs/wage_confirm_dialog.dart';
const _attDialogPath =
    'lib/screens/business_admin/dialogs/attendance_status_dialog.dart';
const _calendarPath = 'lib/utils/calendar_helper.dart';
const _homePath = 'lib/screens/user/user_home_screen.dart';
const _incomePath = 'lib/screens/user/income_detail_screen.dart';

String _src(String p) =>
    p == _userHomeMain ? _userHomeFiles.map(_srcOne).join('\n') : _srcOne(p);

String _srcOne(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  return readRepoSource(p);
}

String _codeOf(String b) =>
    b.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _flat(String b) => b.replaceAll(RegExp(r'\s+'), ' ');

void main() {
  final fns = _src(_fnsPath);
  final fnsCode = _codeOf(fns);
  final fnsFlat = _flat(fnsCode);

  group('급여 확정 화면이 원본 펀치를 보여준다', () {
    final dialog = _src(_wageDialogPath);
    final code = _codeOf(dialog);
    final flat = _flat(code);

    test('원본과 적용 시각이 다를 때만 그린다', () {
      expect(flat.contains('Widget _buildPunchDivergenceRow('), true);
      // [B9 · 12-07] 비교·문구는 공용 AttendancePunchText.actualLine(출근·퇴근 각각 differs) — 관리자 근태 창과 같은 한 곳.
      expect(flat.contains('AttendancePunchText.actualLine('), true);
      expect(flat.contains('if (actualText == null) return const SizedBox.shrink();'),
          true, reason: '같은 값을 두 줄로 반복하지 않는다');
      final punch = _flat(_codeOf(_src('lib/presentation/attendance_punch_text.dart')));
      expect(punch.contains('differs(finalHm: checkIn, originalHm: originalCheckIn)'), true);
      expect(punch.contains('differs(finalHm: checkOut, originalHm: originalCheckOut)'), true,
          reason: '연장 clamp도 같은 방식으로 드러나야 한다');
    });

    test('근무자 목록의 모든 탭에 붙는다', () {
      // [12-07 대표 · 카드 접힘] 세 탭(미확정 · 확정 · 마감)이 같은 카드(_buildWorkerCard → 펼친 내용)를 쓴다 —
      //   예전 두 표시 지점(공용 카드 + 마감 탭 전용 카드)이 하나로 합쳐졌다. 표시 지점이 하나라 빠지는 탭이 없다.
      expect('_buildPunchDivergenceRow(context, attendance)'.allMatches(flat).length,
          1, reason: '카드 표시 지점이 다시 갈라지면 한쪽 목록에서 보이지 않게 된다');
      expect('_buildWorkerCard(context, theme, app, _transferredSelectedIds,'.allMatches(flat).length, 1,
          reason: '마감 탭도 같은 카드를 쓴다');
      expect('_buildWorkerCard(context, theme, app, _calculatedSelectedIds,'.allMatches(flat).length, 1,
          reason: '확정 탭도 같은 카드를 쓴다');
    });

    test('적용 시각이 기준이라는 사실을 흐리지 않는다', () {
      // [12-07 대표] 설명 어구 대신 '실제' 이름으로 적용 시각(위 줄)과 구분한다.
      expect(_codeOf(_src('lib/presentation/attendance_punch_text.dart')).contains("'실제 출퇴근 \$rawIn ~ \$rawOut'"), true);
      expect(code.contains('사업장 근태 기준 시간으로 계산'), false);
      expect(code.contains("'근무자 기록 "), false);
      // 법적 정당성을 주장하는 문구를 쓰지 않는다.
      expect(code.contains('법적으로'), false);
      expect(code.contains('법정'), false);
      // 내부 필드명을 그대로 노출하지 않는다.
      expect(code.contains("'originalCheckIn'"), false);
    });
  });

  group('근태 수정에는 사유가 남는다', () {
    test('서버가 쓰기 전에 사유를 요구한다 — 실제로 바뀌는 건만', () {
      expect(fnsFlat.contains('const ADJUST_REASON_MAX = 200;'), true);
      expect(fnsFlat.contains('"근태 시간을 바꾸려면 수정 사유가 필요합니다."'), true);
      expect(fnsFlat.contains('if (!changesIn && !changesOut) continue;'), true,
          reason: '같은 값 재전송에 사유를 요구하면 운영만 느려진다');
    });

    test('canonical 필드를 재사용한다 — 새 이름을 만들지 않는다', () {
      expect(fnsFlat.contains('updates["modifyReason"] = adjReason'), true,
          reason: 'modifyReason은 모델과 월별 상세 화면이 이미 쓰던 필드다');
    });

    test('사유는 시각이 실제로 바뀐 건에만 저장된다', () {
      expect(fnsFlat.contains('if (didChangeTime && adjReason.length > 0)'), true);
    });

    test('클라이언트가 사유를 받아 보낸다 — 서버만 막고 끝내지 않는다', () {
      final att = _flat(_codeOf(_src(_attDialogPath)));
      expect(att.contains("title: '근태 수정 사유'"), true);
      expect(att.contains("e['reason'] = reason.trim();"), true);
      expect(att.contains('if (reason == null || reason.trim().isEmpty) {'), true,
          reason: '취소하면 아무것도 바꾸지 않아야 한다');
    });

    test('수정 불가 상태는 사유를 묻기 전에 걸러진다', () {
      final att = _flat(_codeOf(_src(_attDialogPath)));
      final filterAt = att.indexOf('attendance.wageStatus == AttendanceModel.wageConfirmed');
      final askAt = att.indexOf("title: '근태 수정 사유'");
      expect(filterAt > 0 && askAt > filterAt, true,
          reason: '사유를 다 입력한 뒤 마지막에 실패시키지 않는다');
    });
  });

  group('일했지만 확정 전인 근무를 사라지게 두지 않는다', () {
    final cal = _codeOf(_src(_calendarPath));

    test('정산 중 판정은 근태 기준이다 — 지원서 상태로 만들지 않는다', () {
      expect(cal.contains('static bool isSettlementPending(AttendanceModel att)'),
          true);
      expect(cal.contains('if (att.checkInAt == null) return false;'), true,
          reason: '실제 근무가 있어야 정산 대상이다');
      expect(cal.contains('if (isNonEarning(att)) return false;'), true,
          reason: 'NO_SHOW·결근은 정산 중이 아니다');
      expect(
        _flat(cal).contains(
            'return att.wageStatus != AttendanceModel.wageConfirmed && '
            'att.wageStatus != AttendanceModel.wageTransferred;'),
        true,
      );
    });

    // [P3 · 2026-12-07 핀 갱신] 판정 P3_earnings_definition_decision_1: 정산 중은 '정산 중 N건 · 예상 금액'으로 보이고,
    //   월 합계는 'N월 수입(세전)' + '예정·정산 중 예상액 포함' 으로 예상액을 포함한다고 밝힌다(옛 '건수만 · 합계 제외' 대체).
    //   사라지지 않게 한다는 뜻(정산 중이 0건으로 숨거나 실패를 0건이라 말하지 않음)은 그대로 고정한다.
    test('정산 중은 건수와 예상 금액으로 보이고, 합계는 예상액 포함을 밝힌다', () {
      final home = _flat(_codeOf(_src(_homePath)));
      final shared = _flat(_codeOf(_src('lib/utils/worker_earnings.dart')));
      expect(home.contains('for (final b in EarningsBucket.values)'), true);
      expect(home.contains('EarningsText.label(b, earnings.of(b).count)'), true);
      expect(home.contains('EarningsText.amount(earnings, b)'), true);
      expect(home.contains('EarningsText.totalNote'), true);
      expect(shared.contains("static const String totalNote = '예정·정산 중 예상액 포함';"), true);
    });

    test('정산 중 행은 0건이어도 사라지지 않는다(네 단계 고정)', () {
      final home = _flat(_codeOf(_src(_homePath)));
      expect(home.contains('if (!_isLoadingData && settlementPending > 0)'), false);
      expect(home.contains('for (final b in EarningsBucket.values)'), true);
    });

    test('홈에서 본 사실을 수입 상세에서도 확인할 수 있다', () {
      final income = _flat(_codeOf(_src(_incomePath)));
      expect(income.contains('for (final b in EarningsBucket.values)'), true);
      expect(income.contains('EarningsText.label(b, earnings.of(b).count)'), true);
      expect(income.contains('WorkerEarnings.compute('), true);
    });

    test('조회 실패를 0건이라고 말하지 않는다', () {
      final income = _flat(_codeOf(_src(_incomePath)));
      expect(
        income.contains('(_isLoading || _loadFailed) ? EarningsText.name(b) : EarningsText.label(b, earnings.of(b).count)'),
        true,
        reason: 'ERROR를 0건으로 바꾸면 앞선 수정이 무의미해진다',
      );
      expect(income.contains("_loadFailed ? '확인 불가' : amount()"), true);
    });
  });
}

// [R1-T2 · 근로자 홈 분할] user_home_screen.dart 는 part 5개(머리·약속·카드·추천·배치)로 나뉘었다 —
//   같은 화면(같은 라이브러리) 원문으로 이어 읽어 기존 대조의 뜻을 그대로 유지한다.
const _userHomeMain = 'lib/screens/user/user_home_screen.dart';
const _userHomeFiles = [
  _userHomeMain,
  'lib/screens/user/user_home_header.dart',
  'lib/screens/user/user_home_hero.dart',
  'lib/screens/user/user_home_cards.dart',
  'lib/screens/user/user_home_recommend.dart',
  'lib/screens/user/user_home_layout.dart',
];
