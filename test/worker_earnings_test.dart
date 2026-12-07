// [P3 · 2026-12-07] 근로자 월 수입 공용 계산(WorkerEarnings) — 판정 P3_earnings_definition_decision_1 §3 정적 반례 · §4 계약.
//
//   반례(예전 결과 → 새 결과):
//     장기 미래 2회 · 하루 10,000 · 근태 0          홈 예정 10,000(1회 누락)        → 근무 예정 2건 20,000
//     첫날 확정 10,000 + 둘째 날 미래                 홈 예정 0 / 일정 예상 20,000     → 확정 1건 10,000 + 근무 예정 1건 10,000
//     장기 지난 1회 · 근태 0 · 종료 경과               예정 10,000 잔류                 → 합계 밖('출근 기록 없음' 줄)
//     장기 같은 달 확정 근태 2개                       내역 1행 · 첫 근태               → 확정 2건 · 내역 2행(그 날의 근태)
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/utils/worker_earnings.dart';

DateTime kstMidnight(int y, int m, int d) => DateTime.utc(y, m, d).subtract(const Duration(hours: 9));
DateTime kstAt(int y, int m, int d, int hh, [int mm = 0]) =>
    DateTime.utc(y, m, d, hh, mm).subtract(const Duration(hours: 9));
Timestamp ts(DateTime d) => Timestamp.fromDate(d);

ApplicationModel app(
  String id, {
  String status = AppStatus.confirmed,
  bool longTerm = false,
  DateTime? workDate,
  DateTime? workEndDate,
  List<String>? workDays,
  String wageType = 'daily',
  int wage = 10000,
  String start = '10:00',
  String end = '11:00',
  int? brk = 0,
}) {
  final wd = workDate ?? kstMidnight(2026, 12, 3);
  return ApplicationModel.fromMap({
    'uid': 'w1',
    'businessId': 'b1',
    'businessName': 'QA',
    'status': status,
    'type': longTerm ? AppType.longTerm : AppType.shortTerm,
    'workDate': ts(wd),
    'appliedAt': ts(wd),
    'startTime': start,
    'endTime': end,
    'wage': wage,
    'wageType': wageType,
    if (brk != null) 'breakMinutes': brk,
    if (workDays != null) 'workDays': workDays,
    if (workEndDate != null) 'workEndDate': ts(workEndDate),
    'selectedWorkType': '분류',
  }, id);
}

/// 장기 · 목요일 · 12/3~12/10(목 2회) · 일급 10,000.
ApplicationModel longThu([String id = 'L']) => app(id,
    longTerm: true,
    workDate: kstMidnight(2026, 12, 3),
    workEndDate: kstMidnight(2026, 12, 10),
    workDays: const ['목']);

AttendanceModel att(
  String appId,
  DateTime workDate, {
  String id = '',
  DateTime? checkIn,
  String status = AttendanceModel.statusPresent,
  String wageStatus = AttendanceModel.wagePending,
  int? finalWage,
  Map<String, dynamic>? wageDetail,
}) =>
    AttendanceModel.fromMap({
      'applicationId': appId,
      'userId': 'w1',
      'businessId': 'b1',
      'businessName': 'QA',
      'workDate': ts(workDate),
      'checkIn': checkIn == null ? null : ts(checkIn),
      'status': status,
      'wageStatus': wageStatus,
      'finalWage': finalWage,
      if (wageDetail != null) 'wageDetail': wageDetail,
      'createdAt': ts(workDate),
    }, id.isEmpty ? '${appId}_${workDate.millisecondsSinceEpoch}' : id);

Map<String, dynamic> detail({Object? total = 10000, int net = 10000, int tax = 0}) => {
      'wageType': 'daily',
      'baseWage': 10000,
      if (total != null) 'totalAmount': total,
      'incomeTaxDeduction': tax,
      'netWage': net,
      'calculatedAt': ts(kstAt(2026, 12, 3, 12)),
      'confirmedAt': ts(kstAt(2026, 12, 3, 12)),
    };

MonthlyEarnings dec(List<ApplicationModel> apps, List<AttendanceModel> atts, DateTime now, {bool partial = false}) =>
    WorkerEarnings.compute(
        year: 2026, month: 12, now: now, applications: apps, attendances: atts, applicationsPartial: partial);

({int count, int known, int unknown}) t(MonthlyEarnings e, EarningsBucket b) {
  final x = e.of(b);
  return (count: x.count, known: x.known, unknown: x.unknown);
}

void main() {
  final beforeAll = kstAt(2026, 12, 1, 9); // 12/1 09:00 — 두 목요일 모두 미래

  group('P3-§3 정적 반례', () {
    test('R1 장기 미래 2회 · 근태 0 → 근무 예정 2건 20,000(지원서당 1회 아님)', () {
      final e = dec([longThu()], const [], beforeAll);
      expect(t(e, EarningsBucket.scheduled), (count: 2, known: 20000, unknown: 0));
      expect(e.totalKnown, 20000);
      expect(e.promiseCount, 2);
    });

    test('R2 첫날 확정 + 둘째 날 미래 → 확정 1 + 예정 1 · 같은 날 두 칸 중복 0', () {
      final now = kstAt(2026, 12, 5, 9);
      final e = dec([
        longThu()
      ], [
        att('L', kstMidnight(2026, 12, 3),
            checkIn: kstAt(2026, 12, 3, 10),
            wageStatus: AttendanceModel.wageConfirmed,
            finalWage: 10000,
            wageDetail: detail()),
      ], now);
      expect(t(e, EarningsBucket.confirmed), (count: 1, known: 10000, unknown: 0));
      expect(t(e, EarningsBucket.scheduled), (count: 1, known: 10000, unknown: 0));
      expect(e.totalKnown, 20000);
      expect(e.occurrences.length, 2);
    });

    test('R3 장기 지난 1회 · 근태 0 · 그 날 종료 경과 → 예정에서 빠지고 "출근 기록 없음" 줄', () {
      final now = kstAt(2026, 12, 5, 9); // 12/3 은 지났고 12/10 은 미래
      final e = dec([longThu()], const [], now);
      expect(t(e, EarningsBucket.scheduled), (count: 1, known: 10000, unknown: 0));
      final past = e.occurrences.firstWhere((o) => o.day == DateTime.utc(2026, 12, 3));
      expect(past.bucket, isNull);
      expect(past.note, EarningsNote.noCheckIn);
      expect(past.listed, isTrue);
      // 그 날 종료 전(12/3 10:30)에는 아직 예정이다.
      final during = dec([longThu()], const [], kstAt(2026, 12, 3, 10, 30));
      expect(t(during, EarningsBucket.scheduled).count, 2);
    });

    test('R4 장기 같은 달 확정 근태 2개 → 확정 2건 · 내역 2행 · 각 행은 그 날의 근태', () {
      final a3 = att('L', kstMidnight(2026, 12, 3),
          id: 'a3', checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 10000,
          wageDetail: detail());
      final a10 = att('L', kstMidnight(2026, 12, 10),
          id: 'a10', checkIn: kstAt(2026, 12, 10, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 10000,
          wageDetail: detail());
      final e = dec([longThu()], [a10, a3], kstAt(2026, 12, 20, 0));
      expect(t(e, EarningsBucket.confirmed), (count: 2, known: 20000, unknown: 0));
      final rows = e.listed;
      expect(rows.map((o) => o.att?.id), ['a3', 'a10']);
      expect(rows.map((o) => o.day), [DateTime.utc(2026, 12, 3), DateTime.utc(2026, 12, 10)]);
    });
  });

  group('P3-§4 단위·상태', () {
    test('U1 세전 10,000 / 실수령 9,670 — 합계는 세전, 실수령은 회차 보조값', () {
      final e = dec([app('S')], [
        att('S', kstMidnight(2026, 12, 3),
            checkIn: kstAt(2026, 12, 3, 10),
            wageStatus: AttendanceModel.wageConfirmed,
            finalWage: 9670,
            wageDetail: detail(total: 10000, net: 9670, tax: 330)),
      ], kstAt(2026, 12, 20, 0));
      expect(e.totalKnown, 10000);
      expect(e.occurrences.single.gross, 10000);
      expect(e.occurrences.single.net, 9670);
      expect(EarningsText.total(e), '10,000원');
      expect(EarningsText.net(e.occurrences.single.net!), '실수령 9,670원');
    });

    test('U2 세전 누락(내역 없음 · totalAmount 없음) — finalWage 로 채우지 않고 건수로', () {
      final noDetail = att('S', kstMidnight(2026, 12, 3),
          checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 18000);
      final e = dec([app('S')], [noDetail], kstAt(2026, 12, 20, 0));
      expect(t(e, EarningsBucket.confirmed), (count: 1, known: 0, unknown: 1));
      expect(e.grossUnknown, 1);
      expect(e.occurrences.single.net, 18000, reason: '실수령은 공개 displayWage');
      expect(EarningsText.amount(e, EarningsBucket.confirmed), '확인 필요');
      expect(EarningsText.total(e), '확인 필요', reason: "'18,000원' 도 '0원' 도 아니다");
      expect(EarningsText.notes(e), contains('세전 금액 확인 필요 1건'));

      final noTotal = att('S', kstMidnight(2026, 12, 3),
          checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 18000,
          wageDetail: detail(total: null));
      expect(dec([app('S')], [noTotal], kstAt(2026, 12, 20, 0)).grossUnknown, 1, reason: 'fromMap 의 누락→0 을 알려진 0 으로 읽지 않는다');
    });

    test('U3 정상 세전 0원은 알려진 0 이다(누락과 구분)', () {
      final zero = att('S', kstMidnight(2026, 12, 3),
          checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 0,
          wageDetail: detail(total: 0, net: 0));
      final e = dec([app('S')], [zero], kstAt(2026, 12, 20, 0));
      expect(t(e, EarningsBucket.confirmed), (count: 1, known: 0, unknown: 0));
      expect(EarningsText.total(e), '0원');
    });

    test('U4 예상 계산 불가(시급 약속 휴게 모름) → 0원이 아니라 확인 필요', () {
      final e = dec([app('H', wageType: 'hourly', wage: 12000, brk: null)], const [], beforeAll);
      expect(t(e, EarningsBucket.scheduled), (count: 1, known: 0, unknown: 1));
      expect(EarningsText.amount(e, EarningsBucket.scheduled), '확인 필요');
      expect(EarningsText.notes(e), contains('금액 확인 필요 1건'));
    });

    test('U5 지급 완료(transferred) vs 확정(confirmed) — 서로 다른 단계', () {
      final e = dec([app('A'), app('B')], [
        att('A', kstMidnight(2026, 12, 3),
            checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageTransferred, finalWage: 10000,
            wageDetail: detail()),
        att('B', kstMidnight(2026, 12, 3),
            checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 10000,
            wageDetail: detail()),
      ], kstAt(2026, 12, 20, 0));
      expect(t(e, EarningsBucket.paid).count, 1);
      expect(t(e, EarningsBucket.confirmed).count, 1);
      expect(e.totalKnown, 20000, reason: '같은 날 다른 지원서는 각각 센다');
    });

    test('U6 마감 취소(calculated)에 남은 finalWage 는 공개하지 않는다 — 정산 중 = 약속 예상액', () {
      final e = dec([app('S', wage: 12000)], [
        att('S', kstMidnight(2026, 12, 3),
            checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageCalculated, finalWage: 99999,
            wageDetail: detail(total: 99999, net: 99999)),
      ], kstAt(2026, 12, 20, 0));
      expect(t(e, EarningsBucket.settling), (count: 1, known: 12000, unknown: 0));
      expect(e.occurrences.single.net, isNull);
    });

    test('U7 노쇼 0원 종결은 합계 밖 · 노쇼인데 공개 양수 금액은 보존 + 확인 안내', () {
      final e = dec([app('N')], [
        att('N', kstMidnight(2026, 12, 3),
            status: AttendanceModel.statusNoShow, wageStatus: AttendanceModel.wageConfirmed, finalWage: 0),
      ], kstAt(2026, 12, 20, 0));
      expect(e.isEmpty, isTrue);
      expect(e.occurrences.single.note, EarningsNote.nonEarning);
      expect(e.listed.length, 1, reason: '약속에서 나온 노쇼 회차는 내역에 남는다');

      final c = dec([app('N')], [
        att('N', kstMidnight(2026, 12, 3),
            status: AttendanceModel.statusNoShow, wageStatus: AttendanceModel.wageConfirmed, finalWage: 5000,
            wageDetail: detail(total: 5000, net: 5000)),
      ], kstAt(2026, 12, 20, 0));
      expect(t(c, EarningsBucket.confirmed), (count: 1, known: 5000, unknown: 0));
      expect(c.conflictCount, 1);
      expect(EarningsText.notes(c), contains('근태·급여 확인 필요 1건'));
    });

    test('U8 지원서 없이 남은 실제 근태(취소·조회 누락)도 보존 — 예정만 유효 약속을 요구', () {
      final e = dec([app('X', status: AppStatus.canceled)], [
        att('X', kstMidnight(2026, 12, 3), checkIn: kstAt(2026, 12, 3, 10)),
        att('GONE', kstMidnight(2026, 12, 4),
            checkIn: kstAt(2026, 12, 4, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 10000,
            wageDetail: detail()),
      ], kstAt(2026, 12, 20, 0));
      expect(t(e, EarningsBucket.settling), (count: 1, known: 10000, unknown: 0));
      expect(t(e, EarningsBucket.confirmed), (count: 1, known: 10000, unknown: 0));
      expect(e.promiseCount, 0);
      // 취소된 약속의 미래 날짜는 예정이 아니다.
      expect(dec([app('X', status: AppStatus.canceled)], const [], beforeAll).isEmpty, isTrue);
    });

    test('U9 대기(PENDING) 지원은 수입 합계 밖', () {
      expect(dec([app('P', status: AppStatus.pending)], const [], beforeAll).occurrences, isEmpty);
    });

    test('U10 지원서 상한 잘림이면 예정·합계를 부분합으로 말한다', () {
      final e = dec([app('S')], const [], beforeAll, partial: true);
      expect(EarningsText.amount(e, EarningsBucket.scheduled), '10,000원 + 확인 필요');
      expect(EarningsText.total(e), '10,000원 + 확인 필요');
    });
  });

  group('P3-§1 Q4 월 경계(KST · workDate 기준)', () {
    test('M1 12/31 23:00~07:00 야간(출근 12/31 · 퇴근 1/1)은 12월', () {
      final night = att('Y', kstMidnight(2026, 12, 31), checkIn: kstAt(2026, 12, 31, 23));
      final a = app('Y', workDate: kstMidnight(2026, 12, 31), start: '23:00', end: '07:00');
      expect(dec([a], [night], kstAt(2027, 1, 1, 8)).of(EarningsBucket.settling).count, 1);
      expect(
          WorkerEarnings.compute(year: 2027, month: 1, now: kstAt(2027, 1, 1, 8), applications: [a], attendances: [night])
              .occurrences,
          isEmpty);
    });

    test('M2 KST 1/1 자정(UTC 12/31 15:00) 근무는 1월이지 12월이 아니다', () {
      final jan = att('J', kstMidnight(2027, 1, 1), checkIn: kstAt(2027, 1, 1, 10));
      expect(dec(const [], [jan], kstAt(2027, 1, 2, 0)).occurrences, isEmpty);
      expect(
          WorkerEarnings.compute(year: 2027, month: 1, now: kstAt(2027, 1, 2, 0), applications: const [], attendances: [jan])
              .of(EarningsBucket.settling)
              .count,
          1);
    });

    test('M3 장기 계약은 달마다 그 달 근무일만', () {
      final lt = app('L2',
          longTerm: true,
          workDate: kstMidnight(2026, 11, 26),
          workEndDate: kstMidnight(2026, 12, 10),
          workDays: const ['목']);
      expect(dec([lt], const [], kstAt(2026, 11, 1, 0)).of(EarningsBucket.scheduled).count, 2); // 12/3 · 12/10
      expect(WorkerEarnings.compute(year: 2026, month: 11, now: kstAt(2026, 11, 1, 0), applications: [lt], attendances: const [])
              .of(EarningsBucket.scheduled)
              .count,
          1); // 11/26
    });
  });

  test('P3-§2 기기4 표본 — BN 장기 정산 중 12,000 + 12/7 확정 세전 18,000 = 30,000', () {
    final bn = app('BN',
        longTerm: true,
        workDate: kstMidnight(2026, 12, 3),
        workEndDate: kstMidnight(2026, 12, 5),
        workDays: const ['목'],
        wageType: 'hourly',
        wage: 12000);
    final today = app('T7', workDate: kstMidnight(2026, 12, 7), wage: 18000);
    final e = dec([
      bn,
      today
    ], [
      att('BN', kstMidnight(2026, 12, 3),
          checkIn: kstAt(2026, 12, 3, 10), wageStatus: AttendanceModel.wageCalculated, finalWage: 12000),
      att('T7', kstMidnight(2026, 12, 7),
          checkIn: kstAt(2026, 12, 7, 10), wageStatus: AttendanceModel.wageConfirmed, finalWage: 18000,
          wageDetail: detail(total: 18000, net: 18000)),
    ], kstAt(2026, 12, 7, 12));
    expect(t(e, EarningsBucket.settling), (count: 1, known: 12000, unknown: 0));
    expect(t(e, EarningsBucket.confirmed), (count: 1, known: 18000, unknown: 0));
    expect(EarningsText.total(e), '30,000원');
    expect(EarningsText.totalTitle(12), '12월 수입(세전)');
  });
}
