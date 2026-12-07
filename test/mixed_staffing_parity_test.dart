// [R7-P1-PRODUCT] 단기 + 장기가 섞인 날짜의 staffing truth.
//
//   Same entity + Same event = Same business truth across every surface.
//
// 실기기에서 관찰된 것: Home이 `부족 1 ›`이라고 보낸 화면에 그 부족을 만든
// 대상이 없었다. 원인은 callableGetDayStaffingDetail이 `type !== "flex"`
// 한 줄로 장기 공고를 통째로 건너뛴 것이었다. Home(readiness)은 장기를
// 세고 있었으므로, 두 reader가 같은 날짜를 다르게 말했다.
//
// DEV 실측(수정 전, 2026-09-23~30): 8일 **전부** 정확히 1 차이 —
// 장기 공고의 부족(필요 2 − 확정 1)과 같았다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/ui/day_staffing_row.dart';
import 'package:ALfit/models/ui/invite_capacity_state.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'support/server_source.dart';

const _cfPath = 'functions/src/index.ts';
// [R7-APPLICATION-LIFECYCLE.1C.1] 장기 약속 날짜 규칙의 canonical 위치.
//   식은 이 모듈 하나에만 있고, index.ts 는 그것을 부른다.
const _cdPath = 'functions/src/commitment_dates.ts';
const _dayPath =
    'lib/screens/business_admin/dialogs/day_applicants_dialog.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  // [R7-FS-1 E1] 여러 줄을 이어 붙여 대조하는 앵커가 있어서, 내용이 같아도
  //   작업트리가 CRLF 로 체크아웃되면 앵커의 줄바꿈이 어긋나 실패한다.
  //   읽는 자리에서 정규화한다 — 제품 수정이 아니라 **대조 방식**의 문제다
  //   (renewal_decision_surface_test.dart 의 선례와 같은 처리).
  return readRepoSource(p).replaceAll('\r\n', '\n');
}

String _codeOf(String s) =>
    s.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

/// [name]으로 시작하는 TS 선언 이후 [span]줄.
String _tsAfter(String src, String name, int span) {
  final i = src.indexOf(name);
  if (i < 0) throw StateError('$name 를 찾지 못함');
  return src.substring(i, (i + span).clamp(0, src.length));
}

DayStaffingRow _row({
  required int required,
  required int confirmed,
  bool closed = false,
  bool longTerm = false,
  String slotId = 'slot1',
}) =>
    DayStaffingRow(
      toId: 'to1',
      toTitle: 't',
      slotId: longTerm ? '' : slotId,
      wdId: 'wd1',
      workType: '사무업무',
      startTime: '09:00',
      endTime: '18:00',
      requiredCount: required,
      confirmedCount: confirmed,
      pendingCount: 0,
      isClosed: closed,
      isLongTerm: longTerm,
    );

void main() {
  // ══════════════════════════════════════════════════════════════
  // 01. mixed 집계 — 단기 부족 2 + 장기 부족 1 = 3
  // ══════════════════════════════════════════════════════════════
  group('01. mixed staffing 집계', () {
    test('01-a 단기 shortage 2 + 장기 shortage 1 → 합계 3', () {
      final rows = [
        _row(required: 3, confirmed: 1), // 단기 → 부족 2
        _row(required: 2, confirmed: 1, longTerm: true), // 장기 → 부족 1
      ];
      final total = rows.fold<int>(0, (a, r) => a + r.shortage);
      expect(total, 3);
    });

    test('01-b 장기를 빼면 실기기에서 본 그 숫자가 된다 — 회귀 고정', () {
      final rows = [
        _row(required: 3, confirmed: 1),
        _row(required: 2, confirmed: 1, longTerm: true),
      ];
      final flexOnly = rows.where((r) => !r.isLongTerm);
      expect(flexOnly.fold<int>(0, (a, r) => a + r.shortage), 2,
          reason: '이것이 수정 전 다이얼로그가 말하던 값이다');
    });

    test('01-c 장기만 있는 날도 대상이 사라지지 않는다', () {
      // 2026-09-23~25가 이 경우였다 — rows 0, 화면이 통째로 비었다.
      final rows = [_row(required: 2, confirmed: 1, longTerm: true)];
      expect(rows.length, 1);
      expect(rows.first.shortage, 1);
    });

    test('01-d 장기 row는 slotId가 없어도 버려지지 않는다', () {
      // tryFromMap이 slotId 빈 문자열을 거르고 있었다 — 서버가 보내도
      // 클라이언트에서 전부 사라졌을 것이다.
      final parsed = DayStaffingRow.tryFromMap({
        'toId': 'to1',
        'toTitle': 't',
        'slotId': '',
        'wdId': 'wd1',
        'workType': '사무업무',
        'requiredCount': 2,
        'confirmedCount': 1,
        'isLongTerm': true,
      });
      expect(parsed, isNotNull);
      expect(parsed!.isLongTerm, true);
      expect(parsed.shortage, 1);
    });

    test('01-e 단기는 여전히 slotId가 필요하다 — 깨진 데이터를 통과시키지 않는다', () {
      final parsed = DayStaffingRow.tryFromMap({
        'toId': 'to1',
        'slotId': '',
        'wdId': 'wd1',
        'requiredCount': 2,
        'confirmedCount': 1,
      });
      expect(parsed, isNull,
          reason: '단기에 슬롯이 없으면 그 날짜의 모집 단위를 특정할 수 없다');
    });
  });

  // ══════════════════════════════════════════════════════════════
  // 02. 장기 날짜 자격 — 기간 안이라고 근무일이 아니다
  // ══════════════════════════════════════════════════════════════
  group('02. 장기 date eligibility', () {
    final cf = _codeOf(_src(_cfPath));

    test('02-a 판정이 공용 함수로 올라갔다 — 두 reader가 같은 규칙을 쓴다', () {
      expect(cf.contains('function srvContractActiveOnDay('), true);
      expect(cf.contains('function srvContractConfirmedOnDay('), true);
      // readiness는 지역 사본 대신 공용 함수에 위임한다.
      expect(cf.contains('const srfKstDateNum = srvKstDateNum;'), true);
      expect(cf.contains('const srfKstWeekdayKo = srvKstWeekdayKo;'), true);
    });

    test('02-b workDays에 없는 요일은 대상이 아니다', () {
      final body = _tsAfter(cf, 'function srvContractActiveOnDay(', 900);
      expect(body.contains('rangeStart'), true);
      expect(body.contains('rangeEnd'), true);
      // 기간 안이라는 이유만으로 근무일이라고 추정하지 않는다.
      expect(body.contains('wd.includes(dayWkd)'), true);
    });

    test('02-c 확정 수는 지원서별 기간·요일·휴무를 전부 본다', () {
      // [LONGTERM-DATE-ELIGIBILITY] 이 판정은 더 이상 여기서 직접 하지 않는다.
      //   같은 규칙을 여러 곳이 따로 베껴 쓰다 각자 다른 부분만 적용했고,
      //   이 자리에는 퇴사 효력일과 확정일 보정이 빠져 있었다.
      //   묻는 곳을 하나로 모았으므로, 확인할 것은 **그 함수에 묻는가**다.
      final body = _tsAfter(cf, 'function srvContractConfirmedOnDay(', 700);
      expect(body.contains('srvLongTermEligibleOnDay('), true);

      final resolver = _codeOf(_src(_cdPath));
      for (final f in [
        'workDate',
        'workEndDate',
        'extraWorkDates',
        'leaveDates',
        'workDays',
        'desiredStartDate',
        'actualResignDate',
        'confirmedAt',
      ]) {
        expect(resolver.contains(f), true, reason: f);
      }
    });

    test('02-d detail이 더 이상 장기를 건너뛰지 않는다', () {
      final body = _tsAfter(cf, 'export const callableGetDayStaffingDetail', 12000);
      expect(body.contains('contractTOs'), true);
      expect(body.contains('srvContractActiveOnDay('), true);
      expect(body.contains('isLongTerm: true'), true);
      // 버리던 한 줄이 사라졌다.
      expect(body.contains('!== "flex") continue'), false);
    });
  });

  // ══════════════════════════════════════════════════════════════
  // 03. capacity 계약 — mixed에서도 그대로
  // ══════════════════════════════════════════════════════════════
  group('03. capacity regression', () {
    test('03-a FULL → 부족 0', () {
      expect(_row(required: 2, confirmed: 2, longTerm: true).shortage, 0);
      expect(
        inviteCapacityStateOf(
            canonicalConfirmed: 2, requiredCount: 2, isClosed: false),
        InviteCapacityState.full,
      );
    });

    test('03-b CLOSED → 부족 0, 자리가 남아 있어도', () {
      expect(
          _row(required: 5, confirmed: 1, closed: true, longTerm: true).shortage,
          0);
      expect(
        inviteCapacityStateOf(
            canonicalConfirmed: 1, requiredCount: 5, isClosed: true),
        InviteCapacityState.closed,
      );
    });

    test('03-c UNKNOWN → 부족을 주장하지 않는다', () {
      expect(
        staffingShortageOf(
            capacity: InviteCapacityState.unknown,
            requiredCount: 2,
            seatedConfirmed: 0),
        isNull,
      );
    });
  });

  // ══════════════════════════════════════════════════════════════
  // 04. 화면 계약
  // ══════════════════════════════════════════════════════════════
  group('04. 다이얼로그 계약', () {
    final day = _codeOf(_src(_dayPath));

    test('04-a 그룹의 장기 여부는 canonical row가 정한다', () {
      expect(day.contains('isLongTerm: row.isLongTerm'), true);
      expect(day.contains('isLongTerm: false,\n        wdId: row.wdId'), false,
          reason: '하드코딩된 false가 남아 있으면 장기가 단기로 표시된다');
      expect(day.contains('existing.isLongTerm = row.isLongTerm;'), true);
    });

    // [R7-P1R §14] 임시 fail-safe가 해제됐다 — contextual이 약속 범위를
    //   받으므로 장기도 그 자리에서 초대한다. 상세 계약은 group 14.
    test('04-b 장기 초대는 약속 범위를 아는 경우에만 선다', () {
      expect(day.contains('return _buildInviteButton(g, null);'), true);
      // 범위를 모르면 여전히 다른 경로를 안내한다 — 막다른 길로 두지 않는다.
      expect(day.contains('_buildLongTermInviteHint('), true);
    });

    test('04-c 장기 부족도 UNKNOWN 안내 대상이다', () {
      expect(day.contains('(g.isLongTerm || g.slotId != null)'), true);
    });
  });
  _extra();
  _workDays();
  _vocabulary();
  _shortageSummary();
  _deadlineColor();
  _weeklyBadge();
  _population();
  _residuals();
  _inviteSnapshot();
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1-PRODUCT §10 §17 §18] 실기기에서 관찰된 나머지 두 가지.
// ════════════════════════════════════════════════════════════════════════

void _extra() {
  const workPath =
      'lib/screens/business_admin/dialogs/work_applicants_dialog.dart';
  const detailPath = 'lib/widgets/admin/cards/admin_work_detail.dart';

  group('05. §10 지원자 N semantics', () {
    final detail = _codeOf(_src(detailPath));

    test('05-a 확정자를 지원자라고 부르던 칩이 사라졌다', () {
      // `_confirmedCount + _pendingCount`를 `지원자 N`으로 표시하고 있었다.
      expect(detail.contains('지원자 \$totalApplicants'), false);
      expect(detail.contains('final totalApplicants ='), false);
    });

    test('05-b 확정과 대기를 합치는 표시가 남아 있지 않다', () {
      // 이 불변식은 admin_to_group_card의 staffing line이 이미 선언했다.
      final card = _codeOf(
          _src('lib/widgets/admin/cards/admin_to_group_card.dart'));
      expect(card.contains('확정과 대기를 합치지 않는다') ||
          _src('lib/widgets/admin/cards/admin_to_group_card.dart')
              .contains('확정`과 `대기`를 합치지 않는다'), true,
          reason: '불변식 선언이 사라지면 이 테스트의 근거가 없어진다');
      // 합계가 **화면 문구**로 나오지 않는다. progress bar는 같은 식으로
      // 비율을 계산하지만 그것은 숫자를 주장하지 않는 시각 보조다.
      expect(detail.contains('지원자'), false,
          reason: '이 위젯에서 지원자라는 낱말이 쓰일 자리가 없다');
    });

    // [R7-P1-2 DEVICE.1C] 운영 집계의 이름이 `확정` → `충원` 으로 바뀌었다.
    //   지키려던 것은 "셋을 합치지 않고 각각 말한다" 이지 단어가 아니다.
    //   사람의 `확정`(지원=관심, 확정=약속)은 그대로다 — 아래 05-d 가 본다.
    test('05-c 충원·대기·미충원은 여전히 각각 말한다', () {
      expect(detail.contains("'충원 \$_confirmedCount'"), true);
      expect(detail.contains("'대기 \$_pendingCount'"), true);
      expect(detail.contains("'미충원 \$missing'"), true);
      // 합친 숫자를 **텍스트로** 말하지 않는다. (미니바 비율 계산은 별개다)
      expect(detail.contains("'지원 \${_confirmedCount + _pendingCount}'"), false);
    });

    test('05-d 사람의 확정 상태는 그대로다', () {
      final work = _codeOf(_src(workPath));
      expect(work.contains("_buildSectionHeader(context, '확정'"), true,
          reason: '확정된 사람 목록의 머리말은 사람 상태다');
      expect(work.contains("label: '확정'"), true, reason: '확정 action 유지');
    });
  });

  group('06. §17 bulk 1명', () {
    test('06-a 업무별 명단: PENDING 2명 이상에서만 일괄선택', () {
      final s = _codeOf(_src(workPath));
      expect(s.contains('pending.length >= 2 || _isBatchMode'), true);
      expect(s.contains('if (pending.isNotEmpty && widget.work != null)'), false);
    });

    test('06-b 당일 명단: 게이트가 생겼다', () {
      final s = _codeOf(_src(_dayPath));
      expect(s.contains('_pendingApps.length >= 2 || _isBatchMode'), true);
    });

    test('06-c bulk 모드 중에는 대상이 줄어도 사라지지 않는다 — 취소가 거기 있다', () {
      for (final p in [workPath, _dayPath]) {
        expect(_codeOf(_src(p)).contains('|| _isBatchMode'), true, reason: p);
      }
    });
  });

  group('07. §18 mixed 단기+장기 bulk', () {
    test('07-a 일괄 확정은 건별 callable — 한 batch로 묶지 않는다', () {
      final s = _codeOf(_src(_dayPath));
      // 지원서 하나씩 순차 처리하므로 단기/장기가 섞여도 각자 자기 규칙으로 간다.
      expect(s.contains('for (final appId in ids)'), true);
      expect(s.contains('applicationId: appId'), true);
      // 병렬로 바꾸면 동일 슬롯 중복 확정이 생긴다 — 계약 유지.
      expect(s.contains('Future.wait(ids'), false);
    });

    test('07-b 부분 실패를 전체 성공으로 말하지 않는다', () {
      final s = _codeOf(_src(_dayPath));
      expect(s.contains('successCount < total'), true);
      expect(s.contains('successCount == 0'), true);
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1-PRODUCT §6] 장기 근무요일 압축.
//
// 실기기에서 `9/9 ~ 10/23 · 월,화,수,목,금,토,일 · 06:00~0…`로 시간이
// 잘렸다. 글자 크기가 아니라 정보 선택 문제다.
//
// 레퍼런스: 알바몬은 `주5일`·`요일협의`로 요약한다 — 일곱 개를 나열하지
// 않는다. 다만 `주N일`은 어느 요일인지를 잃으므로 그대로 쓰지 않았다.
// 패턴에 이름이 있을 때만 그 이름을 쓰고, 없으면 나열한다.
// ════════════════════════════════════════════════════════════════════════

void _workDays() {
  group('08. §6 근무요일 압축', () {
    test('08-a 이름이 있는 패턴은 그 이름으로', () {
      expect(FormatHelper.compactWorkDays(['월', '화', '수', '목', '금', '토', '일']),
          '매일');
      expect(FormatHelper.compactWorkDays(['월', '화', '수', '목', '금']), '평일');
      expect(FormatHelper.compactWorkDays(['토', '일']), '주말');
    });

    test('08-b 이름이 없으면 나열한다 — 숫자로만 줄이지 않는다', () {
      expect(FormatHelper.compactWorkDays(['월', '수', '금']), '월·수·금');
      // `주3일`처럼 어느 요일인지 잃는 표기를 쓰지 않는다.
      expect(FormatHelper.compactWorkDays(['월', '수', '금']).contains('주'), false);
    });

    test('08-c 요일 순서로 정렬한다', () {
      expect(FormatHelper.compactWorkDays(['금', '월', '수']), '월·수·금');
    });

    test('08-d 비어 있으면 아무 말도 하지 않는다 — UNKNOWN != 매일', () {
      expect(FormatHelper.compactWorkDays(null), '');
      expect(FormatHelper.compactWorkDays([]), '');
    });

    test('08-e 중복이 들어와도 흔들리지 않는다', () {
      expect(FormatHelper.compactWorkDays(['월', '월', '화', '수', '목', '금']),
          '평일');
    });

    test('08-f 장기 기간 문구가 실제로 짧아졌다', () {
      final s = FormatHelper.formatWorkPeriod(
        startDate: DateTime(2026, 9, 9),
        endDate: DateTime(2026, 10, 23),
        isLongTerm: true,
        workDays: const ['월', '화', '수', '목', '금', '토', '일'],
      );
      expect(s.contains('매일'), true);
      expect(s.contains('월,화,수,목,금,토,일'), false);
      // 잘리던 원인이 11자 줄었다 (월,화,수,목,금,토,일 13자 → 매일 2자).
      final before = s.replaceAll('매일', '월,화,수,목,금,토,일');
      expect(before.length - s.length, 11);
    });

    test('08-g 토요일만 일하는 공고를 주말이라고 하지 않는다', () {
      expect(FormatHelper.compactWorkDays(['토']), '토');
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1-PRODUCT §8] 고정 / 장기 vocabulary.
//
// 같은 isLongTerm 타입이 공고 카드에서는 `고정`, 인력 현황에서는 `장기`로
// 보였다. 코드베이스에서도 11곳 `장기` / 6곳 `고정`으로 갈려 있었다.
// ════════════════════════════════════════════════════════════════════════

void _vocabulary() {
  /// 사용자에게 보이는 문자열 리터럴만 센다.
  int _count(String needle, List<String> paths) {
    var n = 0;
    for (final p in paths) {
      n += RegExp(RegExp.escape(needle)).allMatches(_codeOf(_src(p))).length;
    }
    return n;
  }

  const surfaces = [
    'lib/widgets/admin/cards/admin_to_group_card.dart',
    'lib/widgets/inputs/filter_dialog.dart',
    'lib/widgets/user/cards/user_to_card.dart',
    'lib/screens/user/my_schedule_screen.dart',
    'lib/screens/business_admin/to_management/create_to_screen.dart',
  ];

  group('09. §8 장기 vocabulary', () {
    test('09-a 공고 타입 배지에 `고정`이 남아 있지 않다', () {
      expect(_count("'고정'", surfaces), 0);
    });

    test('09-b 공고 타입 라벨이 장기다', () {
      final to = _codeOf(_src('lib/models/core/to_model.dart'));
      expect(to.contains("isFlexType ? '단기 근무' : '장기 근무'"), true);
    });

    test('09-c `고정 근무자`(상시 인력 명부)는 그대로다 — 다른 개념이다', () {
      // 이것까지 바꾸면 공고 타입과 인력 명부가 다시 같은 말이 된다.
      final help = _codeOf(_src('lib/screens/common/help_screen.dart'));
      expect(help.contains('고정 근무자'), true);
    });

    test('09-d enum/state 이름은 건드리지 않았다', () {
      final to = _src('lib/models/core/to_model.dart');
      expect(to.contains("contract = 'contract'"), true);
      expect(to.contains('isContractType'), true);
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1-PRODUCT §9] staffing summary가 부족을 직접 말한다.
//
// `확정 2 / 필요 9 · 대기 1`은 관리자에게 9−2를 시킨다.
// 단, 집계 뺄셈으로 세면 과충원된 업무가 다른 업무의 부족을 상쇄한다.
// ════════════════════════════════════════════════════════════════════════

void _shortageSummary() {
  const cardPath = 'lib/widgets/admin/cards/admin_to_group_card.dart';
  const modelPath = 'lib/models/ui/admin_to_list_ui_models.dart';

  group('10. §9 카드 부족 노출', () {
    final card = _codeOf(_src(cardPath));
    final model = _codeOf(_src(modelPath));

    test('10-a 부족을 직접 말한다', () {
      expect(card.contains("'부족 \$shortage'"), true);
    });

    test('10-b 업무별로 clamp해 더한다 — 과충원이 부족을 상쇄하지 않는다', () {
      expect(model.contains('int shortage'), true);
      final i = model.indexOf('resolveStats()');
      final body = model.substring(i, (i + 1400).clamp(0, model.length));
      // 업무 루프 안에서 clamp한 뒤 누적한다.
      expect(body.contains('s += clamp(work.requiredCount - wc)'), true);
      // 집계 뺄셈을 루프 밖에서 하지 않는다.
      expect(body.contains('shortage: r - c'), false);
    });

    test('10-c 정원을 모르면 부족을 주장하지 않는다', () {
      final i = card.indexOf('final showShortage =');
      expect(card.substring(i, i + 120).contains('required > 0'), true);
    });

    test('10-d 다 찼으면 `부족 0`을 덧붙이지 않는다', () {
      final i = card.indexOf('final showShortage =');
      final seg = card.substring(i, i + 120);
      expect(seg.contains('!isFull'), true);
      expect(seg.contains('shortage > 0'), true);
    });

    // [R7-P1-2 DEVICE.1C] 이 앵커는 `충원` 이라는 단어 자체를 금지하고 있었다.
    //
    //   금지의 이유는 단어가 아니라 **계산식**이었다 — `미충원`
    //   (required−confirmed−pending)을 `부족`(required−confirmed)과 섞지
    //   말라는 것. 공고 요약의 운영 집계 이름이 `충원`이 된 지금도 그
    //   계산식 계약은 그대로다. 앵커를 식 쪽으로 다시 쓴다.
    test('10-e 부족은 대기를 빼지 않는다 — 미충원과 다른 수다', () {
      final i = card.indexOf('Widget _buildStaffingLine(');
      final body = card.substring(i, i + 2000);
      expect(body.contains('미충원'), false, reason: '요약은 부족을 말한다');
      expect(body.contains('- pending'), false);
      expect(body.contains('충원 \$safeConfirmed'), true,
          reason: '운영 집계 이름은 충원');
      expect(body.contains('부족 \$shortage'), true);
    });

    test('10-f 부족은 orange — red는 실패에 남긴다', () {
      final i = card.indexOf("'부족 \$shortage'");
      expect(card.substring(i, i + 200).contains('AppColors.warningDark'), true);
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1-PRODUCT §20] 마감 색 — orange는 지금 처리할 것에만.
//
// 한 달 남은 `지원 마감 10/22`가 orange로 떴다. 새 D-N 기준을 만들지
// 않고, 이미 있는 canonical 상태만 쓴다.
// ════════════════════════════════════════════════════════════════════════

void _deadlineColor() {
  const cardPath = 'lib/widgets/admin/cards/admin_to_group_card.dart';

  group('11. §20 마감 색', () {
    final card = _codeOf(_src(cardPath));

    test('11-a 장기 게시 만료일은 참고 정보 — 미래인데 orange가 아니다', () {
      final i = card.indexOf('Widget _buildLongTermMeta(');
      final body = card.substring(i, (i + 900).clamp(0, card.length));
      expect(body.contains('isPast ? AppColors.grey500 : AppColors.grey600'),
          true);
      expect(body.contains('AppColors.warningDark'), false);
    });

    test('11-b 장기에 없는 임박 기준을 지어내지 않았다', () {
      final i = card.indexOf('Widget _buildLongTermMeta(');
      final body = card.substring(i, (i + 900).clamp(0, card.length));
      // applicationDeadline 기준을 게시 만료일에 섞어 쓰지 않는다.
      expect(body.contains('isDeadlineUrgent'), false);
      expect(body.contains('inDays'), false);
      expect(body.contains('Duration(days:'), false);
    });

    test('11-c 단기 마감은 임박할 때만 orange — 기존 isSoon을 그대로 쓴다', () {
      final i = card.indexOf('Widget _buildDeadlineMeta(');
      final body = card.substring(i, (i + 3200).clamp(0, card.length));
      expect(body.contains('isSoon ? AppColors.warningDark : AppColors.grey600'),
          true);
      // [B2 · 12-07] isSoon 정의는 공용 임박 판정 하나(열린 행 마감 0 이상 · 24시간 이하)로 바뀌었다 — 옛 2시간 절삭 사본 금지.
      expect(body.contains('DeadlineText.isImminent('), true);
      expect(body.contains('remaining.inHours < 2'), false);
    });

    test('11-d 지난 마감은 회색 — 상태가 바뀌지 않았다', () {
      final i = card.indexOf('Widget _buildDeadlineMeta(');
      final body = card.substring(i, (i + 2200).clamp(0, card.length));
      expect(body.contains('isPast'), true);
      expect(body.contains('AppColors.grey500'), true);
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1-PRODUCT §13] 주N회는 상태가 아니다.
// ════════════════════════════════════════════════════════════════════════

void _weeklyBadge() {
  const workPath =
      'lib/screens/business_admin/dialogs/work_applicants_dialog.dart';

  group('12. §13 주N회 배지', () {
    test('12-a 빈도에 의미색을 쓰지 않는다', () {
      for (final p in [workPath, _dayPath]) {
        final s = _codeOf(_src(p));
        // **정의**를 기준으로 잡는다 — 호출부가 먼저 나온다.
        final i = s.contains('Widget _buildWeeklyCountBadge(')
            ? s.indexOf('Widget _buildWeeklyCountBadge(')
            : s.indexOf('Widget _weeklyCountBadge(');
        expect(i, greaterThan(-1), reason: p);
        final body = s.substring(i, (i + 900).clamp(0, s.length));
        for (final banned in [
          'AppColors.successDark',
          'AppColors.infoDark',
          'AppColors.warningDark',
        ]) {
          expect(body.contains(banned), false, reason: '$p / $banned');
        }
        expect(body.contains('AppColors.grey600'), true, reason: p);
      }
    });

    test('12-b 숫자 자체는 그대로 보여 준다 — 정보를 숨기지 않았다', () {
      expect(_codeOf(_src(workPath)).contains("'주\$count회'"), true);
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1R] Silent exclusion — reader population.
//
// 1차 수정은 서버가 장기 row를 보내게 했지만, 그 검증은 스크립트가 서버
// 응답을 직접 읽어 통과한 것이었다. 클라이언트 파서를 지나지 않았고,
// 거기서 장기 row가 전부 버려지고 있었다.
//
//   Population before formula.
// ════════════════════════════════════════════════════════════════════════

void _population() {
  Map<String, Object?> rowMap({
    bool longTerm = false,
    String slotId = 'slot1',
    String wdId = 'wd1',
    int required = 2,
    int confirmed = 1,
    int? workEndDateMs,
    List<String>? workDays,
  }) =>
      {
        'toId': 'to1',
        'toTitle': 't',
        'slotId': slotId,
        'wdId': wdId,
        'workType': '사무업무',
        'startTime': '06:00',
        'endTime': '08:00',
        'requiredCount': required,
        'confirmedCount': confirmed,
        'pendingCount': 0,
        'isLongTerm': longTerm,
        if (workEndDateMs != null) 'workEndDateMs': workEndDateMs,
        if (workDays != null) 'workDays': workDays,
      };

  group('13. reader population — 정상 entity가 조용히 탈락하지 않는다', () {
    test('13-a 장기: slotId·wdId 둘 다 비어도 살아남는다', () {
      // DEV 실측: contract TO 3건 전부 workDetails에 wdId가 없다.
      final r = DayStaffingRow.tryFromMap(
          rowMap(longTerm: true, slotId: '', wdId: ''));
      expect(r, isNotNull);
      expect(r!.shortage, 1);
    });

    test('13-b 장기 wdId 대체값은 코드베이스 공통 fallback이다', () {
      final r = DayStaffingRow.tryFromMap(
          rowMap(longTerm: true, slotId: '', wdId: ''));
      // WorkDetailData.id · _GroupData.groupKey · workStats 키와 같은 형식.
      expect(r!.wdId, '사무업무_06:00_08:00');
    });

    test('13-c 단기는 여전히 거부한다 — 그 자리의 빈 값은 깨진 데이터다', () {
      expect(DayStaffingRow.tryFromMap(rowMap(slotId: '')), isNull);
      expect(DayStaffingRow.tryFromMap(rowMap(wdId: '')), isNull);
    });

    test('13-d 장기 약속 범위가 row에 실린다', () {
      final end = DateTime(2026, 10, 23).millisecondsSinceEpoch;
      final r = DayStaffingRow.tryFromMap(rowMap(
        longTerm: true,
        slotId: '',
        wdId: '',
        workEndDateMs: end,
        workDays: const ['월', '화'],
      ));
      expect(r!.workEndDate!.millisecondsSinceEpoch, end);
      expect(r.workDays, ['월', '화']);
    });

    test('13-e 단기에는 약속 범위 개념이 없다', () {
      final r = DayStaffingRow.tryFromMap(rowMap());
      expect(r!.workEndDate, isNull);
      expect(r.workDays, isEmpty);
    });

    test('13-f 서버가 장기 row에 약속 범위를 싣는다', () {
      final cf = _codeOf(_src(_cfPath));
      final i = cf.indexOf('export const callableGetDayStaffingDetail');
      final body = cf.substring(i, (i + 12000).clamp(0, cf.length));
      expect(body.contains('workEndDateMs: dsRangeEnd'), true);
      expect(body.contains('workDays: dsWorkDays'), true);
      // 단기에는 null/빈 배열 — 없는 개념을 지어내지 않는다.
      expect(body.contains('workEndDateMs: null'), true);
    });
  });

  group('14. §14 장기 contextual 초대', () {
    const invitePath =
        'lib/screens/business_admin/dialogs/invite_worker_dialog.dart';
    final invite = _codeOf(_src(invitePath));
    final day = _codeOf(_src(_dayPath));

    test('14-a contextual이 약속 범위를 받는다 — groupItem 의존 없이', () {
      expect(invite.contains('final DateTime? prefilledWorkEndDate;'), true);
      expect(invite.contains('final List<String>? prefilledWorkDays;'), true);
      // groupItem 전체를 끌어오지 않았다.
      final i = invite.indexOf('static InviteWorkerDialog contextual(');
      final body = invite.substring(i, (i + 900).clamp(0, invite.length));
      expect(body.contains('groupItem'), false);
    });

    test('14-b payload가 일반 모드와 같은 키를 쓴다', () {
      // 일반 모드 장기 분기: workDate / workEndDate / workDays
      expect(invite.contains("'workEndDate': widget.prefilledWorkEndDate!"), true);
      expect(invite.contains("'workDays': widget.prefilledWorkDays,"), true);
    });

    test('14-c 약속 범위를 모르면 초대하지 않는다 — 하루짜리를 만들지 않는다', () {
      expect(day.contains('if (g.workEndDate == null) return _buildLongTermInviteHint(ctx);'),
          true);
    });

    test('14-d 장기는 근무가능인력 시트로 가지 않는다 — slotId를 요구한다', () {
      expect(day.contains("if (slotId == null) {\n      choice = 'direct';"), true);
      expect(day.contains("if (choice == 'availability' && slotId != null)"), true);
    });

    test('14-e 장기 CTA가 다시 섰다', () {
      // 1차에서는 `!g.isLongTerm &&`로 막혀 있었다.
      expect(day.contains('if (!g.isLongTerm && g.toId != null && g.requiredCount > 0'),
          false);
      expect(day.contains('return _buildInviteButton(g, null);'), true);
    });
  });

  group('15. §4 UNKNOWN 표면이 subtype 때문에 사라지지 않는다', () {
    test('15-a 업무 명단: 장기에서도 정원 확인 불가 + 다시 시도', () {
      const workPath =
          'lib/screens/business_admin/dialogs/work_applicants_dialog.dart';
      final s = _codeOf(_src(workPath));
      final i = s.indexOf('Widget _buildStaffingActionRow(');
      final body = s.substring(i, (i + 1400).clamp(0, s.length));
      final unknownIdx = body.indexOf('capacity == InviteCapacityState.unknown');
      final longTermIdx = body.indexOf('widget.toItem.to.isLongTerm');
      expect(unknownIdx, greaterThan(-1));
      expect(longTermIdx, greaterThan(-1));
      expect(unknownIdx, lessThan(longTermIdx),
          reason: 'UNKNOWN 안내가 subtype 게이트보다 뒤에 있으면 장기에서 사라진다');
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1R.1] RESIDUAL-A · RESIDUAL-B
// ════════════════════════════════════════════════════════════════════════

void _residuals() {
  group('16. RESIDUAL-A — CLOSED != UNKNOWN', () {
    final cf = _codeOf(_src(_cfPath));
    final detail =
        cf.substring(cf.indexOf('export const callableGetDayStaffingDetail'));

    test('16-a 직접 진입 reader가 CLOSED를 population에 담는다', () {
      expect(
          detail.contains('"status", "in", ["ACTIVE", "SCHEDULED", "FULL", "CLOSED"]'),
          true);
    });

    test('16-b 공고 단위 종료가 row의 isClosed에 실린다', () {
      expect(detail.contains('const toLevelClosed ='), true);
      expect(detail.contains('const slotClosed = to.closed ||'), true);
      // 장기 쪽도 같은 사실을 본다.
      expect(detail.contains('const toClosed = to.data["isManualClosed"] === true'),
          true);
    });

    test('16-c CLOSED는 shortage 0 — Home 부족에 더해지지 않는다', () {
      expect(_row(required: 5, confirmed: 1, closed: true).shortage, 0);
      expect(_row(required: 5, confirmed: 1, closed: true, longTerm: true).shortage, 0);
      expect(
        staffingShortageOf(
            capacity: InviteCapacityState.closed,
            requiredCount: 5,
            seatedConfirmed: 1),
        0,
      );
    });

    test('16-d CLOSED와 UNKNOWN이 서로 섞이지 않는다', () {
      // 종료는 아는 사실 — 정원을 읽었을 때만 CLOSED다.
      expect(
        inviteCapacityStateOf(
            canonicalConfirmed: 1, requiredCount: 5, isClosed: true),
        InviteCapacityState.closed,
      );
      // 정원을 못 읽었으면 종료 여부도 모른다.
      expect(
        inviteCapacityStateOf(
            canonicalConfirmed: null, requiredCount: 5, isClosed: true),
        InviteCapacityState.unknown,
      );
      // UNKNOWN은 shortage를 주장하지 않는다(0이 아니라 null).
      expect(
        staffingShortageOf(
            capacity: InviteCapacityState.unknown,
            requiredCount: 5,
            seatedConfirmed: 0),
        isNull,
      );
    });

    test('16-e CLOSED가 지원자 0인 새 그룹을 만들지 않는다 — R2 FINAL 유지', () {
      final day = _codeOf(_src(_dayPath));
      // [R7-P1-2 DEVICE.1I] 술어에 이름이 붙었다(`DayStaffingRow.seedsGroup`).
      //   머리말 범위 count 가 본문과 같은 projection 을 쓰게 하려고 한 곳에
      //   모았다. 계약(종료 단위로 새 그룹을 세우지 않는다)은 그대로다.
      expect(day.contains('if (!row.seedsGroup) continue;'), true);
    });

    test('16-f 날짜 범위 밖 사전 차단은 fail-open이다', () {
      // rangeStart/rangeEnd가 둘 다 있을 때만 거른다 — 모르면 거르지 않는다.
      expect(detail.contains('if (fRs && fRe) {'), true);
    });
  });

  group('17. RESIDUAL-B — CONTRACT canonical identity', () {
    final cf = _codeOf(_src(_cfPath));

    test('17-a wdId writer는 슬롯 경로에만 있다', () {
      final calls = RegExp(r'generateWdId\(\)').allMatches(cf).length;
      // 정의 1 + 호출 3 (createFlexSlots, updateSlotWorkDetails x2)
      expect(calls, greaterThanOrEqualTo(3));
      // 공고 생성/수정 경로에는 없다.
      for (final name in [
        'export const callableCreateTO',
        'export const callableUpdateTO',
      ]) {
        final i = cf.indexOf(name);
        expect(i, greaterThan(-1), reason: name);
        final body = cf.substring(i, (i + 6000).clamp(0, cf.length));
        expect(body.contains('generateWdId()'), false, reason: name);
      }
    });

    test('17-b 장기 identity는 composite — canonicalId 규칙 그대로다', () {
      final wd = _codeOf(
          _src('lib/models/core/work_detail_data.dart'));
      expect(wd.contains('String get canonicalId => wdId ?? id;'), true);
      final row = _codeOf(_src('lib/models/ui/day_staffing_row.dart'));
      expect(row.contains(r"'${workType}_${startTime}_$endTime'"), true);
    });

    test('17-c composite가 같은 TO 안의 다른 업무를 구분한다', () {
      String key(String wt, String st, String et) {
        final r = DayStaffingRow.tryFromMap({
          'toId': 'to1',
          'slotId': '',
          'wdId': '',
          'workType': wt,
          'startTime': st,
          'endTime': et,
          'requiredCount': 1,
          'confirmedCount': 0,
          'isLongTerm': true,
        });
        return '${r!.toId}_${r.wdId}';
      }

      // 같은 업무 · 다른 시간
      expect(key('사무업무', '09:00', '12:00'),
          isNot(key('사무업무', '13:00', '18:00')));
      // 다른 업무 · 같은 시간
      expect(key('사무업무', '09:00', '18:00'),
          isNot(key('포장', '09:00', '18:00')));
      // 끝 시간만 다른 경우
      expect(key('포장', '09:00', '18:00'), isNot(key('포장', '09:00', '19:00')));
    });

    test('17-d 지원서 그룹키와 row 키가 같은 형식이다', () {
      // _GroupData.groupKey 의 fallback: '${toId}_${workType}_${start}_$end'
      final day = _codeOf(_src(_dayPath));
      expect(day.contains(r"'${workType}_${startTime}_$endTime'"), true);
      expect(day.contains(r"final key = '${row.toId}_${row.wdId}';"), true);
    });

    test('17-e wdId가 있으면 그쪽이 우선이다 — composite로 덮어쓰지 않는다', () {
      final r = DayStaffingRow.tryFromMap({
        'toId': 'to1',
        'slotId': 'slot1',
        'wdId': 'realWdId',
        'workType': '사무업무',
        'startTime': '09:00',
        'endTime': '18:00',
        'requiredCount': 1,
        'confirmedCount': 0,
      });
      expect(r!.wdId, 'realWdId');
    });
  });
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1R.1 RESIDUAL-C] 장기 contextual 초대가 만드는 약속.
//
// DEV golden mutation 실측(2026-09-23):
//   toId=zqaJEjUV… target=kN2gNpEh…
//   workDate 2026-09-26 / workEndDate 2026-10-23 / workDays 7일
//   slotId 없음 / type=long_term / wage 12000 hourly / status INVITED
//   Application 1건, 알림 1건, 중복 0, 부족 3 유지
//   cleanup(callableCancelTOInvitation) 후 counters·shortage baseline 복귀
// ════════════════════════════════════════════════════════════════════════

void _inviteSnapshot() {
  const invitePath =
      'lib/screens/business_admin/dialogs/invite_worker_dialog.dart';

  group('18. 장기 초대 snapshot 계약', () {
    final invite = _codeOf(_src(invitePath));

    test('18-a contextual과 일반 모드가 같은 키를 쓴다', () {
      // 일반 모드 장기 분기
      expect(invite.contains("'workEndDate': _endDate!.toIso8601String(),"), true);
      expect(invite.contains("'workDays': widget.groupItem!.masterTO.workDays,"),
          true);
      // contextual 분기 — 같은 키
      expect(invite.contains("'workEndDate': widget.prefilledWorkEndDate!"), true);
      expect(invite.contains("'workDays': widget.prefilledWorkDays,"), true);
    });

    test('18-b 임금은 양쪽 모두 서버가 파생한다 — 클라이언트가 싣지 않는다', () {
      // [E1-AMBIGUOUS-INVITE] 호출은 `_callInvite` 를 거친다(테스트 seam).
      final i = invite.indexOf('await _callInvite({');
      expect(i, greaterThan(0));
      final body = invite.substring(i, (i + 2200).clamp(0, invite.length));
      expect(body.contains("'wage'"), false);
      expect(body.contains("'wageType'"), false);
      // 업무 식별은 workType + 시작/종료 시각 3중 매칭으로만 보낸다.
      expect(body.contains("'selectedWorkType'"), true);
      expect(body.contains("'workDetailStartTime'"), true);
    });

    test('18-c 장기 payload에 slotId를 싣지 않는다', () {
      // slotId는 값이 있을 때만 붙는다 — 장기는 null이라 생략된다.
      expect(
          invite.contains(
              "if (widget.prefilledSlotId != null && widget.prefilledSlotId!.isNotEmpty)"),
          true);
    });

    test('18-d 약속 범위를 모르면 CTA 자체가 서지 않는다', () {
      final day = _codeOf(_src(_dayPath));
      expect(
          day.contains(
              'if (g.workEndDate == null) return _buildLongTermInviteHint(ctx);'),
          true);
    });
  });
}
