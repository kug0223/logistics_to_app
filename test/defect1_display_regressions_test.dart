// [DEFECT1] N 배포 스모크(release_N/run1/smoke)에서 찾은 표시 결함의 회귀 시험.
//
//   D2 공고 탭 — 머리 한도 문장과 '진행중 (N)' 탭이 같은 말 '진행 중' 으로 다른 모집단을 불렀다.
//   D3 내 일정 — 12월 요약 '확정 근무 0건' 인데 같은 화면에 12/3 장기 확정 1건.
//   D5a 당일명단 — 시작 전(17:00 근무 · 15:06 관측) 인원을 머리 '미출근' 으로 셌다(근무 탭은 0).
//   D5b 근로자 일자리 카드 — 'N분 전' 이 공개 시각이 아니라 만든 시각 기준.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/services/posting_quota_summary.dart';
import 'package:ALfit/utils/attendance_status_helper.dart';
import 'package:ALfit/utils/calendar_helper.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/worker_earnings.dart';
import 'package:ALfit/widgets/admin/posting_quota_summary_bar.dart';

ApplicationModel _app(
  String id, {
  required String type,
  required DateTime workDate,
  String status = AppStatus.confirmed,
  DateTime? desiredStart,
  DateTime? workEnd,
  List<String>? workDays,
}) =>
    ApplicationModel.fromMap({
      'uid': 'u1',
      'businessId': 'b1',
      'businessName': 'QA 사업장',
      'status': status,
      'type': type,
      'workDate': Timestamp.fromDate(workDate),
      'appliedAt': Timestamp.fromDate(workDate),
      'startTime': '10:00',
      'endTime': '11:00',
      'wage': 12000,
      'wageType': 'hourly',
      'breakMinutes': 0,
      if (desiredStart != null) 'desiredStartDate': Timestamp.fromDate(desiredStart),
      if (workEnd != null) 'workEndDate': Timestamp.fromDate(workEnd),
      if (workDays != null) 'workDays': workDays,
      'selectedWorkType': 'QA BN',
    }, id);

void main() {
  group('D2 공고 한도 문장', () {
    test('한도 문장은 "진행 중 공고" 라고 부르지 않는다(탭 "진행중 (N)" 과 모집단이 다르다)', () {
      final s = PostingQuotaSummaryBar.sentenceOf(
          const PostingQuotaScope(scopeToken: 't', businessIds: ['a'], used: 7, limit: 12, remaining: 5));
      expect(s.startsWith('공고 한도 7 / 12개'), isTrue, reason: s);
      expect(s.contains('진행 중'), isFalse, reason: s);
    });
  });

  group('D3 내 일정 확정 근무 건수', () {
    final dec = DateTime(2026, 12, 1);
    // [P3 핀 갱신] 확정 근무 회차 수는 수입과 같은 열거기(WorkerEarnings · 장기 = LongTermDay)의 약속 회차 수다
    //   (옛 CalendarHelper.getConfirmedShiftCount 는 지웠다 — 뜻·기대값은 그대로).
    int shifts(List<ApplicationModel> apps) => WorkerEarnings.compute(
            year: 2026, month: 12, now: DateTime.utc(2026, 12, 1), applications: apps, attendances: const [])
        .promiseCount;
    test('장기 확정만 있는 달 — 근무 예정일만큼 센다(스모크: 12/3~12/5 목 = 1)', () {
      final long = _app('L1',
          type: AppType.longTerm,
          workDate: DateTime(2026, 12, 2),
          desiredStart: DateTime(2026, 12, 3),
          workEnd: DateTime(2026, 12, 5),
          workDays: const ['목']);
      final month = CalendarHelper.getThisMonthApplications([long], dec);
      expect(month, hasLength(1));
      expect(CalendarHelper.getConfirmedCount(month), 0, reason: '기존 정의(장기 제외)는 그대로');
      expect(shifts([long]), 1);
    });

    test('단기 2 + 장기(월~금 1주) 5 + 대기 단기 0 = 7', () {
      final apps = [
        _app('S1', type: AppType.shortTerm, workDate: DateTime(2026, 12, 10)),
        _app('S2', type: AppType.shortTerm, workDate: DateTime(2026, 12, 11)),
        _app('S3', type: AppType.shortTerm, workDate: DateTime(2026, 12, 12), status: AppStatus.pending),
        _app('L2',
            type: AppType.longTerm,
            workDate: DateTime(2026, 12, 1),
            desiredStart: DateTime(2026, 12, 14),
            workEnd: DateTime(2026, 12, 18),
            workDays: const ['월', '화', '수', '목', '금']),
      ];
      expect(shifts(apps), 7);
    });
  });

  group('D5a 당일명단 시작 전 판정(근무 탭과 같은 자)', () {
    final day = DateTime.utc(2026, 12, 2); // KST 12/2 키
    DateTime kst(int h, int m) => FormatHelper.kstWallClockInstant(day, '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}')!;

    test('오늘 15:06 · 17:00 근무 → 시작 전(미출근으로 세지 않는다)', () {
      expect(AttendanceStatusHelper.isBeforeShiftStart(kstDayKey: day, scheduledStart: '17:00', now: kst(15, 6)), isTrue);
    });
    test('오늘 17:01 · 17:00 근무 → 시작 지남(미출근)', () {
      expect(AttendanceStatusHelper.isBeforeShiftStart(kstDayKey: day, scheduledStart: '17:00', now: kst(17, 1)), isFalse);
    });
    test('정각은 시작 지남 · 시각을 못 읽으면 시작 전이라 단정하지 않는다', () {
      expect(AttendanceStatusHelper.isBeforeShiftStart(kstDayKey: day, scheduledStart: '17:00', now: kst(17, 0)), isFalse);
      expect(AttendanceStatusHelper.isBeforeShiftStart(kstDayKey: day, scheduledStart: '', now: kst(9, 0)), isFalse);
    });
    test('과거 날짜는 늘 지남 · 미래 날짜는 늘 시작 전', () {
      final now = kst(9, 0);
      expect(AttendanceStatusHelper.isBeforeShiftStart(kstDayKey: DateTime.utc(2026, 12, 1), scheduledStart: '23:00', now: now), isFalse);
      expect(AttendanceStatusHelper.isBeforeShiftStart(kstDayKey: DateTime.utc(2026, 12, 3), scheduledStart: '00:00', now: now), isTrue);
    });
  });

  group('D5b 일자리 카드 공개 시각', () {
    final created = DateTime.utc(2026, 12, 2, 5, 13); // 초안 생성
    final published = DateTime.utc(2026, 12, 2, 6, 11, 19); // 즉시 공개
    final now = DateTime.utc(2026, 12, 2, 6, 15);
    TOModel to({DateTime? publishedAt, DateTime? expiry, int? days, DateTime? publishAt}) => TOModel(
          id: 't', businessId: 'b', businessName: 'B', title: 'QA N L1P', creatorUID: 'a',
          createdAt: created, type: 'contract', publishedAt: publishedAt,
          postingExpiryDateServer: expiry, postingDurationDays: days, publishAt: publishAt);

    test('장기 — 서버 게시 만료 − 기간 = 공개 시각(스모크 12-09T06:11:19Z · 7일)', () {
      final t = to(expiry: published.add(const Duration(days: 7)), days: 7);
      expect(t.postedAt(now: now), published);
      expect(now.difference(t.postedAt(now: now)).inMinutes, 3);
    });
    test('서버 publishedAt 이 있으면 그것', () {
      expect(to(publishedAt: published).postedAt(now: now), published);
    });
    test('지난 예약 공개 시각 · 아직 오지 않은 예약은 쓰지 않는다', () {
      expect(to(publishAt: published).postedAt(now: now), published);
      expect(to(publishAt: now.add(const Duration(hours: 1))).postedAt(now: now), created);
    });
    test('근거 없음 → 만든 시각 · 어긋난 값은 [만든 시각, 지금] 으로 자른다', () {
      expect(to().postedAt(now: now), created);
      expect(to(publishedAt: created.subtract(const Duration(days: 1))).postedAt(now: now), created);
      expect(to(publishedAt: now.add(const Duration(days: 1))).postedAt(now: now), now);
    });
  });
}
