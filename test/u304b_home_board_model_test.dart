// [U304b-A · U304b-D] 관리자 홈 일별 사실·공고 게시 분류 — 순수 계산 시험.
//
//   home_contract §3·§4·§6 의 정의(J/C/Jend/Jnow/Jpre/Junknown/Snext/Jnext/Cnext/Vnow/F/L ·
//   Ppub/Pres/Phid/Punknown/Pblocked)를 실제 계산 함수(HomeTodayBoard · HomePostingSummary)에
//   대입한다. 화면용 복제 계산식 없음.
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/ui/admin_home_board.dart';
import 'package:ALfit/models/ui/admin_to_list_ui_models.dart';
import 'package:ALfit/models/ui/day_staffing_row.dart';

DayStaffingRow _row(String wd, String start, String end,
        {int req = 1, int conf = 0, int pend = 0, bool closed = false, bool inviteOpen = false,
        String toId = 'to1', String workType = '피킹'}) =>
    DayStaffingRow(
      toId: toId,
      toTitle: '공고 $toId',
      slotId: 's1',
      wdId: wd,
      workType: workType,
      startTime: start,
      endTime: end,
      requiredCount: req,
      confirmedCount: conf,
      pendingCount: pend,
      isClosed: closed,
      inviteOpen: inviteOpen,
    );

HomeDayUnit _u(DayStaffingRow r, {String biz = 'b1', String name = '강남'}) =>
    HomeDayUnit(businessId: biz, businessName: name, row: r);

final _day = DateTime(2026, 12, 1);
DateTime _at(int h, int m) => DateTime(2026, 12, 1, h, m);

TOGroupItem _to(String id,
    {bool published = true,
    bool known = true,
    String mode = 'immediate',
    DateTime? publishAt,
    String? blocked,
    bool deleted = false}) {
  final to = TOModel(
    id: id,
    businessId: 'b1',
    businessName: '강남',
    title: '공고 $id',
    creatorUID: 'u',
    createdAt: DateTime(2026, 11, 1),
    isPublished: published,
    publishStateKnown: known,
    publishMode: mode,
    publishAt: publishAt,
    publishBlockedReason: blocked,
    isDeleted: deleted,
  );
  return TOGroupItem(singleTO: to);
}

void main() {
  group('U304b-A countsAsDayUnit — 업무별 현황 본문과 같은 거름', () {
    test('종료 아님 / 초대 열림 / 사람 있는 종료 단위는 센다', () {
      expect(_row('a', '09:00', '12:00').countsAsDayUnit, isTrue);
      expect(_row('b', '09:00', '12:00', closed: true, inviteOpen: true).countsAsDayUnit, isTrue);
      expect(_row('c', '09:00', '12:00', closed: true, conf: 1).countsAsDayUnit, isTrue);
      expect(_row('d', '09:00', '12:00', closed: true, pend: 1).countsAsDayUnit, isTrue);
    });
    test('종료됐고 사람·초대 여지도 없는 단위는 세지 않는다(다이얼로그 본문에도 없다)', () {
      expect(_row('e', '09:00', '12:00', closed: true).countsAsDayUnit, isFalse);
    });
  });

  group('U304b-A HomeTodayBoard — 예정 시간 분할', () {
    final units = [
      _u(_row('a', '06:00', '09:00', req: 2, conf: 2)), // 종료
      _u(_row('b', '09:00', '18:00', req: 3, conf: 1)), // 진행(공백 2)
      _u(_row('c', '22:00', '06:00', req: 1, conf: 1)), // 야간(시작 전)
      _u(_row('d', '22:00', '23:00', req: 2, conf: 0)), // 같은 시각 시작(공백)
      _u(_row('e', '23:30', '23:59', req: 1, conf: 3)), // 이후 · 초과
      _u(_row('f', '??', '10:00')), // 시각 미상
    ];

    test('M01형 — J/C/R/V 와 시간 분할(12:00)', () {
      final b = HomeTodayBoard.build(units: units, day: _day, now: _at(12, 0));
      expect(b.j, 6);
      expect(b.c, 2 + 1 + 1 + 0 + 3 + 0);
      expect(b.r, 2 + 3 + 1 + 2 + 1 + 1);
      // 초과 배정(e: 1자리에 3건)은 다른 업무 공백을 상쇄하지 않는다.
      expect(b.v, 0 + 2 + 0 + 2 + 0 + 1);
      expect(b.jEnd, 1);
      expect(b.jNow, 1);
      expect(b.jPre, 3);
      expect(b.jUnknown, 1);
      expect(b.nextStart, '22:00');
      expect(b.jNext, 2);
      expect(b.cNext, 1);
      expect(b.jLater, 1);
      expect(b.currentHasGap, isTrue);
      expect(b.nextHasGap, isTrue);
      expect(b.vNow, 2);
      expect(b.allScheduledPassed, isFalse);
    });

    test('M02 경계 — 시작 정각은 현재, 종료 정각은 종료', () {
      final u = [_u(_row('x', '09:00', '12:00', req: 1))];
      expect(HomeTodayBoard.build(units: u, day: _day, now: _at(8, 59)).jPre, 1);
      final at9 = HomeTodayBoard.build(units: u, day: _day, now: _at(9, 0));
      expect(at9.jNow, 1);
      expect(at9.vNow, 1);
      final at12 = HomeTodayBoard.build(units: u, day: _day, now: _at(12, 0));
      expect(at12.jEnd, 1);
      expect(at12.vNow, 0, reason: '종료 뒤 진행 공백으로 남기지 않는다');
      expect(at12.allScheduledPassed, isTrue);
    });

    test('야간 — 종료가 시작보다 이르면 익일 종료로 정규화(23:00 진행 중)', () {
      final u = [_u(_row('n', '22:00', '06:00', req: 1, conf: 1))];
      final b = HomeTodayBoard.build(units: u, day: _day, now: _at(23, 0));
      expect(b.jNow, 1);
      expect(b.jEnd, 0);
    });

    test('시각 미상만 남으면 전체 종료로 단정하지 않는다', () {
      final u = [_u(_row('a', '06:00', '07:00')), _u(_row('f', '', ''))];
      final b = HomeTodayBoard.build(units: u, day: _day, now: _at(12, 0));
      expect(b.jEnd, 1);
      expect(b.jUnknown, 1);
      expect(b.allScheduledPassed, isFalse);
    });

    test('F/L — 공개 모집 중·초대 열림만 충원 가능(F), 모두 닫힌 공백은 L', () {
      final u = [
        _u(_row('o', '14:00', '18:00', req: 3, conf: 1)), // 열림 2
        _u(_row('i', '15:00', '18:00', req: 2, conf: 0, closed: true, inviteOpen: true)), // 초대 열림 2
        _u(_row('c', '16:00', '18:00', req: 1, conf: 0, closed: true, pend: 1)), // 닫힘 1
        _u(_row('p', '08:00', '10:00', req: 5, conf: 0)), // 지난 공백 — F 아님
      ];
      final b = HomeTodayBoard.build(units: u, day: _day, now: _at(12, 0));
      expect(b.fToday, 4); // [R6-B J42] lToday 삭제(앱 호출 0) — 닫힌 공백 1 은 F 에 들지 않음을 fToday 4 로 본다
      expect(b.fTodayEarliest, '14:00');
      expect(b.fTodayBusinessIds, ['b1']);
    });

    test('다음 시작 공백이 모두 닫힌 경로면 nextGapAllClosed, 섞이면 nextGapMixed', () {
      final closedOnly = [_u(_row('c', '14:00', '18:00', req: 1, closed: true, pend: 1))];
      expect(HomeTodayBoard.build(units: closedOnly, day: _day, now: _at(12, 0)).nextGapAllClosed, isTrue);
      final mixed = [
        _u(_row('c', '14:00', '18:00', req: 1, closed: true, pend: 1)),
        _u(_row('o', '14:00', '18:00', req: 1)),
      ];
      final m = HomeTodayBoard.build(units: mixed, day: _day, now: _at(12, 0));
      expect(m.nextGapMixed, isTrue);
      expect(m.nextGapAllClosed, isFalse);
    });

    test('다음 경계 — 지금 뒤의 가장 가까운 시작/종료', () {
      final b = HomeTodayBoard.build(units: units, day: _day, now: _at(12, 0));
      expect(b.nextBoundaryAfter(_at(12, 0)), _at(18, 0));
    });

    test('정렬 — 시작 시각 → 사업장 → 회차 키(안정)', () {
      final u = [
        _u(_row('z', '10:00', '11:00'), biz: 'b2', name: '역삼'),
        _u(_row('a', '10:00', '11:00'), biz: 'b1', name: '강남'),
        _u(_row('m', '09:00', '11:00'), biz: 'b2', name: '역삼'),
      ];
      final b = HomeTodayBoard.build(units: u, day: _day, now: _at(8, 0));
      expect(b.units.map((x) => x.row.wdId).toList(), ['m', 'a', 'z']);
      expect(b.nextUnits.map((x) => x.row.wdId).toList(), ['m']);
    });
  });

  group('U304b-D HomePostingSummary — 공개/공개 예약/미공개/UNKNOWN', () {
    final now = DateTime(2026, 12, 1, 12);
    bool known(String? c) => c == 'NO_EMPLOYER_SEAL' || c == 'SLOTS_INCOMPLETE';

    test('3분류는 상호배타이고 UNKNOWN 은 합치지 않는다', () {
      final items = [
        _to('p1'),
        _to('p2'),
        _to('r1', published: false, mode: 'scheduled', publishAt: DateTime(2026, 12, 2)),
        _to('h1', published: false),
        _to('h2', published: false, mode: 'scheduled', publishAt: DateTime(2026, 11, 30)), // 시각 지남 → 미공개
        _to('u1', known: false), // isPublished 누락 → 공개로 흡수하지 않음
        _to('u2', published: false, mode: 'scheduled'), // 예약인데 publishAt 없음 → 모순
      ];
      final s = HomePostingSummary.build(items, now: now, isKnownBlockCode: known);
      expect(s.published, 2);
      expect(s.scheduled, 1);
      expect(s.unpublished, 2);
      expect(s.unknown, 2);
      expect(s.total, 7);
      expect(s.known, s.published + s.scheduled + s.unpublished);
    });

    test('Pblocked — 예약·미공개·시각 지남·알려진 사유만(모르는 코드·시각 전·즉시 미공개 제외)', () {
      final items = [
        _to('b1', published: false, mode: 'scheduled', publishAt: DateTime(2026, 11, 30), blocked: 'NO_EMPLOYER_SEAL'),
        _to('b2', published: false, mode: 'scheduled', publishAt: DateTime(2026, 11, 30), blocked: 'WHAT_IS_THIS'),
        _to('b3', published: false, mode: 'scheduled', publishAt: DateTime(2026, 11, 30)),
        _to('b4', published: false, mode: 'scheduled', publishAt: DateTime(2026, 12, 3), blocked: 'NO_EMPLOYER_SEAL'),
        _to('b5', published: false, blocked: 'NO_EMPLOYER_SEAL'),
      ];
      final s = HomePostingSummary.build(items, now: now, isKnownBlockCode: known);
      expect(s.blocked.map((g) => g.id).toList(), ['b1']);
      // 미공개 상태 수에는 그대로 포함된다(징후·행동 수는 따로).
      expect(s.unpublished, 4);
      expect(s.scheduled, 1);
    });

    test('같은 toId 는 한 번, 삭제 공고는 세지 않는다', () {
      final s = HomePostingSummary.build(
          [_to('p1'), _to('p1'), _to('d1', deleted: true)],
          now: now, isKnownBlockCode: known);
      expect(s.total, 1);
    });

    test('TOModel.fromMap — isPublished 누락이면 publishStateKnown=false(기본 true 와 구별)', () {
      final base = {
        'businessId': 'b1',
        'businessName': '강남',
        'title': 't',
        'creatorUID': 'u',
      };
      expect(TOModel.fromMap(base, 'x').publishStateKnown, isFalse);
      expect(TOModel.fromMap(base, 'x').isPublished, isTrue, reason: '구 문서 호환 기본값은 그대로');
      expect(TOModel.fromMap({...base, 'isPublished': false}, 'y').publishStateKnown, isTrue);
    });
  });
}
