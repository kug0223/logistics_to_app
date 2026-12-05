// [③ R0 T1 · 2026-12-03] 공용 소유자 11 파일을 공통 장치(A2 창구 · A4 분류표 · A6 AppClock/Kst · A7 표·Money)로
//   위임한 뒤에도 **같은 결과**임을 고정한다. 비교 기준(oracle) = 위임 전 구현을 이 파일에 그대로 옮긴 사본(_Old*).
//   의도한 차이 1 건만 따로 고정한다: FormatHelper.formatWage/formatNumber 의 int64 최솟값(옛 것은 abs() 넘침 '--9,…').
import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart';
import 'package:ALfit/models/core/id_card_access_request_model.dart';
import 'package:ALfit/models/core/schedule_change_request_model.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:ALfit/time/time.dart';
import 'package:ALfit/utils/contract_status_visual.dart';
import 'package:ALfit/utils/dialog_snapshot_cache.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/payroll_due_scope.dart';
import 'package:ALfit/utils/slot_status_util.dart';
import 'package:ALfit/utils/staffing_clock.dart';
import 'package:ALfit/utils/week_helper.dart';
import 'package:ALfit/utils/worker_wage_status.dart';
import 'package:ALfit/widgets/common/slot_status_badge.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// ───────────────────────────── 위임 전 사본(oracle) ─────────────────────────────

abstract final class _OldFh {
  static final _commaRe = RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))');
  static const _weekdays = ['월', '화', '수', '목', '금', '토', '일'];
  static const _kst = Duration(hours: 9);
  static DateTime _toKst(DateTime dt) => dt.toUtc().add(_kst);
  static String weekday(DateTime date) => _weekdays[_toKst(date).weekday - 1];
  static DateTime toKstDate(DateTime dt) {
    final kst = _toKst(dt);
    return DateTime.utc(kst.year, kst.month, kst.day);
  }

  static String toKstDateKey(DateTime dt) {
    final d = toKstDate(dt);
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static DateTime kstDayKeyOfCivil(DateTime c) => DateTime.utc(c.year, c.month, c.day);
  static (DateTime, DateTime) kstDayRange(DateTime dt) {
    final start = toKstDate(dt).subtract(_kst);
    return (start, start.add(const Duration(days: 1)));
  }

  static DateTime kstMidnightOfKstDay(DateTime k) => toKstDate(k).subtract(_kst);
  static (DateTime, DateTime) kstMonthRange(DateTime dt) {
    final d = toKstDate(dt);
    return (DateTime.utc(d.year, d.month, 1).subtract(_kst), DateTime.utc(d.year, d.month + 1, 1).subtract(_kst));
  }

  static String formatDate(DateTime date) {
    final kst = _toKst(date);
    return '${kst.month}/${kst.day} (${_weekdays[kst.weekday - 1]})';
  }

  static String formatDateTimeFull(DateTime dateTime) {
    final kst = _toKst(dateTime);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${kst.year}.${two(kst.month)}.${two(kst.day)} ${two(kst.hour)}:${two(kst.minute)}';
  }

  static String formatWage(int wage) {
    final abs = wage.abs().toString().replaceAllMapped(_commaRe, (Match m) => '${m[1]},');
    return '${wage < 0 ? '-' : ''}$abs원';
  }

  static String formatNumber(int number) {
    final abs = number.abs().toString().replaceAllMapped(_commaRe, (Match m) => '${m[1]},');
    return '${number < 0 ? '-' : ''}$abs';
  }

  static String getWageTypeLabel(String wageType) {
    switch (wageType.toLowerCase()) {
      case 'hourly':
        return '시급';
      case 'daily':
        return '일급';
      case 'monthly':
        return '월급';
      case 'per_case':
        return '건당';
      default:
        return '급여';
    }
  }

  static String formatWageWithType(int wage, String t) => '${getWageTypeLabel(t)} ${formatNumber(wage)}원';
  static String formatWageRange(int a, int b, String t) {
    final l = getWageTypeLabel(t);
    if (a == b) return '$l ${formatNumber(a)}원';
    return '$l ${formatNumber(a)}~${formatNumber(b)}원';
  }

  static String formatPhone(String phone) {
    final n = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (n.length == 11) return '${n.substring(0, 3)}-${n.substring(3, 7)}-${n.substring(7)}';
    if (n.length == 10) {
      if (n.startsWith('02')) return '${n.substring(0, 2)}-${n.substring(2, 6)}-${n.substring(6)}';
      return '${n.substring(0, 3)}-${n.substring(3, 6)}-${n.substring(6)}';
    }
    if (n.length == 9) return '${n.substring(0, 2)}-${n.substring(2, 5)}-${n.substring(5)}';
    return phone;
  }

  static String formatBusinessNumber(String number) {
    final c = number.replaceAll('-', '');
    if (c.length >= 10) return '${c.substring(0, 3)}-${c.substring(3, 5)}-${c.substring(5, 10)}';
    if (c.length >= 5) return '${c.substring(0, 3)}-${c.substring(3, 5)}-${c.substring(5)}';
    if (c.length >= 3) return '${c.substring(0, 3)}-${c.substring(3)}';
    return c;
  }
}

DateTime _oldWeekStart(DateTime date) {
  final d = _OldFh.toKstDate(date);
  return d.subtract(Duration(days: d.weekday - 1));
}

({Color fg, Color bg}) _oldContractColors(ContractStatus s) => switch (s) {
      ContractStatus.pendingEmployer => (fg: AppColors.warningDark, bg: AppColors.warningBg),
      ContractStatus.pendingWorker => (fg: AppColors.brand, bg: AppColors.brandSurface), // [R6 J36 · 대표 12-04 「앱 브랜드 디자인 조화 통일」]
      ContractStatus.completed => (fg: AppColors.successDark, bg: AppColors.successBg),
      ContractStatus.voided => (fg: AppColors.textSecondary, bg: AppColors.grey100),
    };

({String label, Color color})? _oldWorkerWage(AttendanceModel att) {
  if (att.wageStatus == AttendanceModel.wageTransferred) return (label: '이체 완료', color: AppColors.successDark); // [R6-B J31 · A7 §5] 상태 이름 = 상태 표(의도된 기대 변경) · A7 §5-13
  if (att.status == AttendanceModel.statusNoShow) return (label: '노쇼 처리됨', color: AppColors.errorDark);
  if (att.status == AttendanceModel.statusAbsent) return (label: '결근 처리됨', color: AppColors.errorDark);
  switch (att.wageStatus) {
    case AttendanceModel.wageConfirmed:
      if (att.wageAccountReviewRequired == true) return (label: '지급정보 확인 필요', color: AppColors.warning);
      return (label: '지급 예정', color: AppColors.brand);
    case AttendanceModel.wageCalculated:
      return (label: '정산 중', color: AppColors.textSecondary);
    default:
      return null;
  }
}

String _oldDueDateLabel(DateTime t) {
  const dow = ['', '월', '화', '수', '목', '금', '토', '일'];
  final d = _OldFh.toKstDate(t);
  return '${d.month}월 ${d.day}일(${dow[d.weekday]})';
}

const _oldScheduleLabel = {
  RequestStatus.PENDING: '대기 중', // [R6-B J31 · A7 §5] 상태 이름 = 상태 표(의도된 기대 변경) · A7 §5-3
  RequestStatus.APPROVED: '승인됨',
  RequestStatus.REJECTED: '거절됨',
  RequestStatus.CANCELED: '취소됨',
};

String _oldIdCardText(IdCardAccessStatus s, bool expired) => switch (s) {
      IdCardAccessStatus.pending => '승인 대기',
      IdCardAccessStatus.approved => expired ? '만료됨' : '승인됨',
      IdCardAccessStatus.rejected => '거절됨',
      IdCardAccessStatus.expired => '만료됨',
      IdCardAccessStatus.revoked => '열람 권한 폐기됨',
    };

const _oldDefinitive = {
  'permission-denied', 'invalid-argument', 'not-found', 'unauthenticated', 'failed-precondition', //
  'out-of-range', 'already-exists',
};

/// Cloud Functions(HttpsError) 가 앱에 줄 수 있는 코드 전부 + 묶음 결과의 'unknown' 기본값 + 모르는 문자열.
const _callableCodes = [
  'ok', 'cancelled', 'unknown', 'invalid-argument', 'deadline-exceeded', 'not-found', 'already-exists', //
  'permission-denied', 'resource-exhausted', 'failed-precondition', 'aborted', 'out-of-range', 'unimplemented',
  'internal', 'unavailable', 'data-loss', 'unauthenticated', 'something-new',
];

// ───────────────────────────── 격자 ─────────────────────────────

/// KST 자정·월말·연말·윤년 경계 근처 시각(UTC 표현 + local 표현).
List<DateTime> _instants() {
  final out = <DateTime>[];
  for (final base in [
    DateTime.utc(2026, 1, 1),
    DateTime.utc(2026, 2, 28),
    DateTime.utc(2024, 2, 29),
    DateTime.utc(2026, 3, 1),
    DateTime.utc(2026, 6, 30),
    DateTime.utc(2026, 12, 31),
    DateTime.utc(2027, 1, 1),
  ]) {
    for (final h in [-10, -9, -1, 0, 1, 8, 9, 14, 15, 23]) {
      for (final m in [0, 59]) {
        final t = base.add(Duration(hours: h, minutes: m));
        out
          ..add(t)
          ..add(t.toLocal());
      }
    }
  }
  return out;
}

AttendanceModel _att(
        {String status = 'present', String wage = 'pending', bool? review, DateTime? due, DateTime? day, DateTime? inAt}) =>
    AttendanceModel(
      id: 'a',
      applicationId: 'app',
      userId: 'u',
      businessId: 'b',
      businessName: 'B',
      workDate: day ?? DateTime.utc(2026, 10, 1),
      checkInAt: inAt,
      workType: 'w',
      status: status,
      createdAt: DateTime.utc(2026, 10, 1),
      wageStatus: wage,
      wageAccountReviewRequired: review,
      paymentDueDate: due,
    );

void main() {
  tearDown(AppClock.resetForTest);

  group('[R0-T1] FormatHelper 위임(Money · DisplayFormat · Kst) = 옛 결과', () {
    test('F1 금액 — 경계 격자(int64 최솟값 제외)', () {
      final ns = <int>[
        for (var i = -2000; i <= 2000; i += 7) i,
        for (var p = 1, k = 0; k < 18; p *= 10, k++) ...[p - 1, p, p + 1, -p, -(p - 1)],
        9223372036854775807,
        -9223372036854775807,
      ];
      for (final n in ns) {
        expect(FormatHelper.formatWage(n), _OldFh.formatWage(n), reason: '$n');
        expect(FormatHelper.formatNumber(n), _OldFh.formatNumber(n), reason: '$n');
        for (final t in ['hourly', 'DAILY', 'monthly', 'per_case', 'x', '']) {
          expect(FormatHelper.formatWageWithType(n, t), _OldFh.formatWageWithType(n, t), reason: '$n $t');
          expect(FormatHelper.formatWageRange(n, n, t), _OldFh.formatWageRange(n, n, t));
          expect(FormatHelper.formatWageRange(n, 12000, t), _OldFh.formatWageRange(n, 12000, t));
        }
      }
      for (final t in ['hourly', 'Hourly', 'daily', 'monthly', 'per_case', 'weekly', '']) {
        expect(FormatHelper.getWageTypeLabel(t), _OldFh.getWageTypeLabel(t));
      }
    });

    test('F1b 의도한 차이 — int64 최솟값은 넘침 없이', () {
      const min = -9223372036854775807 - 1;
      expect(_OldFh.formatNumber(min), startsWith('--'));
      expect(FormatHelper.formatNumber(min), '-9,223,372,036,854,775,808');
      expect(FormatHelper.formatWage(min), '-9,223,372,036,854,775,808원');
    });

    test('F2 전화 · 사업자번호', () {
      final phones = [
        '01012345678', '010-1234-5678', '0212345678', '021234567', '0311234567', '031-123-4567', '1588', '', //
        '+82 10 1234 5678', '010123456789', 'abc', '02-123-4567', '0101234567',
      ];
      for (final p in phones) {
        expect(FormatHelper.formatPhone(p), _OldFh.formatPhone(p), reason: p);
      }
      for (final b in ['1234567890', '123-45-67890', '12345', '123', '12', '', '123456789', 'ab-cd']) {
        expect(FormatHelper.formatBusinessNumber(b), _OldFh.formatBusinessNumber(b), reason: b);
      }
      // [R6-T1b J33 · 의도된 기대 변경] 10자리 초과는 옛 결과(앞 10자리로 잘라 정상 번호처럼 표시)와 달리 자르지 않는다.
      expect(_OldFh.formatBusinessNumber('12345678901'), '123-45-67890');
      expect(FormatHelper.formatBusinessNumber('12345678901'), '12345678901');
    });

    test('F3 KST 날짜 계산 · 표기 — 격자 시각(UTC·local 표현)', () {
      for (final t in _instants()) {
        expect(FormatHelper.toKstDate(t), _OldFh.toKstDate(t), reason: '$t');
        expect(FormatHelper.toKstDate(t).isUtc, isTrue);
        expect(FormatHelper.toKstDateKey(t), _OldFh.toKstDateKey(t), reason: '$t');
        expect(FormatHelper.kstDayKeyOfCivil(t), _OldFh.kstDayKeyOfCivil(t), reason: '$t');
        expect(FormatHelper.kstDayRange(t), _OldFh.kstDayRange(t), reason: '$t');
        expect(FormatHelper.kstMidnightOfKstDay(t), _OldFh.kstMidnightOfKstDay(t), reason: '$t');
        expect(FormatHelper.kstMonthRange(t), _OldFh.kstMonthRange(t), reason: '$t');
        expect(FormatHelper.weekday(t), _OldFh.weekday(t), reason: '$t');
        expect(FormatHelper.formatDate(t), _OldFh.formatDate(t), reason: '$t');
        expect(FormatHelper.formatDateTimeFull(t), _OldFh.formatDateTimeFull(t), reason: '$t');
      }
      // 반환 표현(UTC)까지 같다 — `==` 비교·Map 키로 쓰는 곳이 그대로 동작.
      final (s, e) = FormatHelper.kstDayRange(DateTime.utc(2026, 5, 1, 3));
      expect(s.isUtc && e.isUtc, isTrue);
    });
  });

  group('[R0-T1] WeekHelper → Kst', () {
    test('W1 주 시작·끝 · 근무일 수', () {
      for (final t in _instants()) {
        expect(WeekHelper.weekStart(t), _oldWeekStart(t), reason: '$t');
        expect(WeekHelper.weekEnd(t), _oldWeekStart(t).add(const Duration(days: 6)), reason: '$t');
      }
      final recs = [
        for (final t in _instants().take(20)) _att(day: t, inAt: t),
        _att(status: AttendanceModel.statusAbsent, day: DateTime.utc(2026, 1, 9), inAt: DateTime.utc(2026, 1, 9)),
        _att(day: DateTime.utc(2026, 1, 10)), // 출근 기록 없음
      ];
      final oldDays = {
        for (final a in recs.where((a) => a.checkIn != null && a.status != AttendanceModel.statusAbsent))
          _OldFh.toKstDateKey(a.workDate)
      };
      expect(oldDays, isNotEmpty);
      expect(WeekHelper.workedDayCount(recs), oldDays.length);
    });
  });

  group('[R0-T1] 상태 소유자 → 표(StatusPresentations)', () {
    test('S1 계약 배지 색 — enum 전부 · 문자열 입구(모르는 값 = 중립 유지 · J32)', () {
      for (final s in ContractStatus.values) {
        expect(s.badgeColors, _oldContractColors(s), reason: '$s');
        expect(contractStatusColorsOf(s.value), _oldContractColors(s), reason: s.value);
      }
      for (final raw in [null, '', 'PENDING_WORKER', 'void', 'x']) {
        expect(contractStatusColorsOf(raw), _oldContractColors(ContractStatus.voided), reason: '$raw');
      }
    });

    test('S2 근로자 지급 상태 — 급여 단계 × 근태 × 계좌 재확인', () {
      final wages = [
        AttendanceModel.wagePending,
        AttendanceModel.wageCalculated,
        AttendanceModel.wageConfirmed,
        AttendanceModel.wageTransferred,
        'weird',
      ];
      final statuses = [
        AttendanceModel.statusPresent,
        AttendanceModel.statusLate,
        AttendanceModel.statusEarlyLeave,
        AttendanceModel.statusAbsent,
        AttendanceModel.statusNoShow,
        AttendanceModel.statusMissedCheckout,
        'odd',
      ];
      for (final w in wages) {
        for (final s in statuses) {
          for (final r in [null, false, true]) {
            final a = _att(status: s, wage: w, review: r);
            expect(WorkerWageStatus.of(a), _oldWorkerWage(a), reason: '$w $s $r');
          }
        }
      }
      for (final t in _instants()) {
        expect(WorkerWageStatus.dueDateLabel(t), _oldDueDateLabel(t), reason: '$t');
      }
    });

    test('S3 일정 변경 요청 · 신분증 열람 문구', () {
      for (final s in RequestStatus.values) {
        final m = ScheduleChangeRequestModel(
            id: 'r',
            businessId: 'b',
            applicationId: 'a',
            applicantUid: 'u',
            applicantName: 'n',
            targetDate: DateTime.utc(2026, 10, 1),
            requestType: RequestType.LEAVE,
            requestedBy: RequesterType.APPLICANT,
            requestedByUid: 'u',
            requestedAt: DateTime.utc(2026, 10, 1),
            status: s);
        expect(m.statusLabel, _oldScheduleLabel[s], reason: '$s');
      }
      final now = DateTime.utc(2026, 10, 1, 12);
      AppClock.fixForTest(now);
      for (final s in IdCardAccessStatus.values) {
        for (final exp in [null, now.subtract(const Duration(seconds: 1)), now.add(const Duration(seconds: 1))]) {
          final m = IdCardAccessRequestModel(
              id: 'i',
              requesterId: 'r',
              requesterName: 'n',
              requesterBusinessId: 'b',
              requesterBusinessName: 'B',
              targetUserId: 't',
              targetUserName: 'T',
              reason: IdCardAccessReason.other,
              status: s,
              requestedAt: now,
              expiresAt: exp);
          final expired = exp != null && now.isAfter(exp);
          expect(m.statusText, _oldIdCardText(s, expired), reason: '$s $exp');
          expect(m.isExpired, expired);
          expect(m.isValidAccess, s == IdCardAccessStatus.approved && exp != null && now.isBefore(exp));
        }
      }
    });

    test('S4 Timestamp.toDate() 는 이미 기기 local — 지운 .toLocal() 은 값·표현이 같다', () {
      final ts = Timestamp.fromMillisecondsSinceEpoch(1790000000123);
      final d = ts.toDate();
      expect(d.isUtc, isFalse);
      expect(d.toLocal(), d);
      final m = IdCardAccessRequestModel.fromMap({
        'requestedAt': ts,
        'respondedAt': ts,
        'expiresAt': ts,
        'status': 'approved',
      }, 'i');
      for (final v in [m.requestedAt, m.respondedAt!, m.expiresAt!]) {
        expect(v, ts.toDate().toLocal());
        expect(v.isUtc, isFalse);
      }
      final r = ScheduleChangeRequestModel.fromMap({'targetDate': ts, 'requestedAt': ts, 'respondedAt': ts}, 'r');
      expect(r.requestedAt, ts.toDate().toLocal());
      expect(r.respondedAt, ts.toDate().toLocal());
    });

    testWidgets('S5 공고 배지 — 예약 갈래(표 위임) 문구·색·아이콘 · 나머지 갈래 그대로', (tester) async {
      final now = DateTime.utc(2026, 9, 20, 3); // KST 12:00
      AppClock.fixForTest(now);
      Future<({String label, Color fg, Color? bg, IconData icon})> render(SlotStatusBadge b) async {
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: b))));
        final text = tester.widget<Text>(find.byType(Text));
        final icon = tester.widget<Icon>(find.byType(Icon));
        final box = tester.widget<Container>(find.byType(Container)).decoration as BoxDecoration;
        return (label: text.data!, fg: text.style!.color!, bg: box.color, icon: icon.icon!);
      }

      var r = await render(const SlotStatusBadge(status: SlotDisplayStatus.scheduled));
      expect((r.label, r.fg, r.bg, r.icon), ('예약 공개', AppColors.scheduledDark, AppColors.scheduledBg, Icons.schedule));
      r = await render(SlotStatusBadge(status: SlotDisplayStatus.scheduled, scheduledAt: now.add(const Duration(hours: 5))));
      expect((r.label, r.fg, r.bg, r.icon),
          ('${FormatHelper.formatDateTime(now.add(const Duration(hours: 5)))} 공개 예정', AppColors.scheduledDark,
              AppColors.scheduledBg, Icons.schedule));
      r = await render(SlotStatusBadge(status: SlotDisplayStatus.scheduled, scheduledAt: now.subtract(const Duration(minutes: 1))));
      expect((r.label, r.fg, r.bg, r.icon), ('공개 대기', AppColors.scheduledDark, AppColors.scheduledBg, Icons.hourglass_empty));
      r = await render(const SlotStatusBadge(status: SlotDisplayStatus.recruiting));
      expect((r.label, r.fg, r.bg, r.icon), ('모집중', AppColors.brand, AppColors.brandSurface, Icons.campaign)); // [R6 J36 · 대표 12-04 「앱 브랜드 디자인 조화 통일」]
      r = await render(const SlotStatusBadge(status: SlotDisplayStatus.draft));
      expect((r.label, r.fg, r.bg, r.icon), ('미공개', AppColors.textSecondary, Colors.transparent, Icons.edit_note)); // [R6-B J32 · A7 §5-26] 표 neutral fg
      r = await render(const SlotStatusBadge(status: SlotDisplayStatus.closed));
      expect((r.label, r.fg, r.bg, r.icon), ('마감', AppColors.textSecondary, AppColors.grey100, Icons.lock)); // [R6-B J32 · A7 §5-26] 표 neutral fg
      r = await render(const SlotStatusBadge(status: SlotDisplayStatus.closed, recruitmentComplete: true));
      expect((r.label, r.fg, r.bg, r.icon), ('모집 완료', AppColors.successDark, AppColors.successBg, Icons.check_circle)); // [R6-B J32 · A7 §5-26] 표 FULL
    });
  });

  group('[R0-T1] 시계 소유자 → AppClock', () {
    test('C1 시험 주입점이 없으면 AppClock · 있으면 주입점이 이긴다', () {
      final fixed = DateTime.utc(2026, 1, 1, 15);
      AppClock.fixForTest(fixed);
      expect(StaffingClock.now(), fixed);
      expect(PayrollDueScope.now(), fixed);
      final other = DateTime.utc(2030);
      StaffingClock.debugOverride = () => other;
      PayrollDueScope.debugNow = () => other;
      addTearDown(() {
        StaffingClock.debugOverride = null;
        PayrollDueScope.debugNow = null;
      });
      expect(StaffingClock.now(), other);
      expect(PayrollDueScope.now(), other);
    });

    test('C2 대화상자 스냅샷 신선도는 AppClock 기준(주입점 없을 때)', () {
      DialogSnapshotCache.clearAll();
      addTearDown(DialogSnapshotCache.clearAll);
      final t0 = DateTime.utc(2026, 1, 1);
      AppClock.fixForTest(t0);
      DialogSnapshotCache.write<String>('k', 'v');
      AppClock.fixForTest(t0.add(DialogSnapshotCache.maxAge));
      expect(DialogSnapshotCache.read<String>('k')?.value, 'v');
      AppClock.fixForTest(t0.add(DialogSnapshotCache.maxAge + const Duration(seconds: 1)));
      expect(DialogSnapshotCache.read<String>('k'), isNull);
    });
  });

  group('[R0-T1] 읽기 묶음 허브 → 창구(ApiTransport) · 오류 분류표', () {
    test('H1 다시 부를 실패 판정 = 옛 7 코드 집합(Cloud Functions 코드 전부)', () {
      for (final c in _callableCodes) {
        expect(apiErrorOf(code: c).isRetryable, !_oldDefinitive.contains(c), reason: c);
      }
    });

    test('H2 묶음 함수 없음 판정 = 옛 not-found · unimplemented', () {
      for (final c in _callableCodes) {
        final e = FirebaseFunctionsException(code: c, message: 'x');
        expect(classifyApiError(e).isNotFound || e.code == 'unimplemented', c == 'not-found' || c == 'unimplemented',
            reason: c);
      }
    });

    test('H3 허브 호출은 창구 한 경로 — 이름 · 60초 · 응답 꼴 그대로', () async {
      final hub = ReadBundleHub.instance;
      final t = ApiTransport.instance;
      hub.debugReset();
      t.debugReset();
      addTearDown(() {
        hub.debugReset();
        t.debugReset();
      });
      hub.debugUid = () => 'u1';
      final invoked = <String>[];
      t.debugInvoker = (fn, data, timeout) async {
        invoked.add('$fn|${timeout.inSeconds}');
        if (fn == 'callableGetReadBundle') throw FirebaseFunctionsException(code: 'not-found', message: 'x');
        if (fn == 'callableGetMyBusiness') return 'not-a-map';
        return {'fn': fn};
      };
      final h = hub.prefetch([
        const ReadBundleItem('callableGetMyContracts', {'a': 1}),
        const ReadBundleItem('callableGetMyBusiness', {'b': 2}),
        const ReadBundleItem(ReadBundleHub.idCardViewFn, {'c': 3}),
      ]);
      await h.arrived;
      expect(invoked.first, 'callableGetReadBundle|60');
      expect(invoked.skip(1).toSet(), {
        'callableGetMyContracts|60',
        'callableGetMyBusiness|60',
        'callableCheckIdCardAccessBatch|60',
      });
      expect(hub.debugSupported, isFalse);
      Future<Map<String, dynamic>> never() async => throw StateError('미리 받은 값을 써야 한다');
      expect(await hub.takeOr('callableGetMyContracts', {'a': 1}, never), {'fn': 'callableGetMyContracts'});
      expect(await hub.takeOr('callableGetMyBusiness', {'b': 2}, never), <String, dynamic>{}); // Map 아님 → 빈 맵(옛 꼴)
      h.release();
    });
  });
}
