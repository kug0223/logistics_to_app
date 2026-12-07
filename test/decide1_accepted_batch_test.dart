// [DECIDE1 12-07] Codex 수용 판정 묶음 회귀 시험 — 판정서:
//   SCAN_date_range_permission_audit_1(DR-1 §2 · DR-2/3/4 §1 · PM-1/2 §3) · SCAN_wage_dates_weekly_audit_1(W3 §4 · W7 §7)
//   · SAME_date_perm_cleanup_audit_1(§1 apply 말일 · §2 create_to) · B4_B9_server_punch_name_audit_1(§1 칩 이름).
//
//   D1  리뷰 대상 resolver — 실제 요청·기작성 리뷰의 연·월·id(지금 기준 5일 규칙·1월=작년12월 0)
//   D2  이번 달·기본 연도 = KST(비 KST 기기 흉내 = UTC 성분과 다름) · 보험 current = KST 연도
//   D4  같은 날 = KST 날짜 키(달력 키 ↔ 기기 성분 instant)
//   P1  준비 CTA = isOwner(슈퍼관리자·일반 사용자·미로드 = 닫힘)
//   P2  알림 목적지 = 공용 판정 표(사장 목록 밖 = 모름 · 배정 밖 = 거부 · 하이드레이션 전 = 모름)
//   S   apply 말일 = 공용 lastDayOfMonth(같은 값) · create_to 서브관리자 유지 조건
//   W3  이체 상세 라벨 — 같은 주·전부 주급일 때만 단일 주차 · 실제 근무일 범위 · 지급 예정일(미정 구분)
//   W7  중간정산 선택기 오늘 = KST 달력일(civil)
//   B9  통계 칩 이름 = 공용 상태표 '퇴근 미확인'
//   ARC 소스 — 옛 사본이 되살아나면 실패(음성 대조 대상)
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/monthly_review_model.dart';
import 'package:ALfit/models/core/review_request_model.dart';
import 'package:ALfit/permissions/admin_permissions.dart';
import 'package:ALfit/presentation/status_tables.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart';
import 'package:ALfit/services/insurance_rate_service.dart';
import 'package:ALfit/services/worker_review_targets.dart';
import 'package:ALfit/time/time.dart';

import 'support/app_source.dart';

const _biz = 'b1';
const _w = 'w1';

ReviewRequestModel _req(int y, int m,
        {String biz = _biz,
        String worker = _w,
        ReviewPartyStatus admin = ReviewPartyStatus.pending,
        DateTime? deadline}) =>
    ReviewRequestModel(
      id: ReviewRequestModel.generateKey(businessId: biz, workerId: worker, year: y, month: m),
      requestKey: ReviewRequestModel.generateKey(businessId: biz, workerId: worker, year: y, month: m),
      businessId: biz,
      businessName: '[합성] 사업장',
      workerId: worker,
      workerName: '[합성] 근무자',
      reviewYear: y,
      reviewMonth: m,
      deadline: deadline ?? DateTime.utc(2099, 1, 1),
      adminStatus: admin,
      workerStatus: ReviewPartyStatus.pending,
      isPublished: false,
      createdAt: DateTime.utc(2026, 1, 1),
    );

MonthlyReviewModel _rev(int y, int m, {String biz = _biz, String target = _w}) => MonthlyReviewModel.tryFromMap({
      'reviewType': 'ADMIN_TO_USER',
      'reviewerName': '[합성] 관리자',
      'businessId': biz,
      'businessName': '[합성] 사업장',
      'targetUserId': target,
      'reviewYear': y,
      'reviewMonth': m,
      'rating': 4,
      'createdAt': Timestamp.fromDate(DateTime.utc(2026, 1, 1)),
    }, MonthlyReviewModel.generateKeyForUser(businessId: biz, targetUserId: target, year: y, month: m))!;

String _code(String p) => readAppSource(p)
    .replaceAll('\r\n', '\n')
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  tearDown(AppClock.resetForTest);

  group('D1 리뷰 대상 = 실제 요청·기작성 리뷰', () {
    test('D1-1 장기 — 1월 5일 이후에도 실제 요청 달(12월)을 고른다(지금 기준 규칙 0)', () {
      // 옛 규칙: 지금이 1월이면 항상 작년 12월 · 2월 10일이면 2월. 실제 요청은 급여 확정 근무월(예: 1월).
      AppClock.fixForTest(DateTime.utc(2027, 2, 10, 3)); // KST 2027-02-10 12:00
      final t = WorkerReviewTargets.resolve(
          businessId: _biz, workerId: _w, requests: [_req(2027, 1)], reviews: const []);
      expect(t.map((e) => (e.year, e.month)), [(2027, 1)], reason: '옛 규칙이면 2027-02(요청 없는 달)');
      expect(t.single.requestId, '${_biz}_${_w}_2027_1');
      expect(WorkerReviewTargets.stateOf(t), WorkerReviewState.writable);
    });

    test('D1-2 표시·열기 같은 대상 — 쓸 달과 쓴 달이 함께면 작성 우선, 최근 달 먼저', () {
      final t = WorkerReviewTargets.resolve(
          businessId: _biz, workerId: _w, requests: [_req(2026, 11), _req(2026, 12)], reviews: [_rev(2026, 11)]);
      expect(t.map((e) => (e.year, e.month, e.isWritten, e.isWritable)),
          [(2026, 12, false, true), (2026, 11, true, false)],
          reason: '11월은 이미 썼다 — 요청이 남아 있어도 열람 대상');
      expect(WorkerReviewTargets.stateOf(t), WorkerReviewState.writable);
    });

    test('D1-3 요청 없이 쓴 리뷰만 있어도 열람(written) · 둘 다 없으면 none', () {
      expect(WorkerReviewTargets.stateOf(WorkerReviewTargets.resolve(
          businessId: _biz, workerId: _w, requests: const [], reviews: [_rev(2026, 3)])), WorkerReviewState.written);
      expect(WorkerReviewTargets.stateOf(WorkerReviewTargets.resolve(
          businessId: _biz, workerId: _w, requests: const [], reviews: const [])), WorkerReviewState.none);
    });

    test('D1-4 다른 근무자·다른 사업장·기한 지난 요청·관리자 작성 완료 요청은 빼낸다', () {
      final now = DateTime.utc(2026, 12, 7);
      final t = WorkerReviewTargets.resolve(businessId: _biz, workerId: _w, now: now, requests: [
        _req(2026, 10, worker: 'w2'),
        _req(2026, 10, biz: 'b2'),
        _req(2026, 9, deadline: DateTime.utc(2026, 12, 1)),
        _req(2026, 8, admin: ReviewPartyStatus.submitted),
      ], reviews: [
        _rev(2026, 7, target: 'w2'),
      ]);
      expect(t, isEmpty);
    });

    test('D1-5 단기 후보 달 = 근무일 KST 월(경계 instant · 기기 시간대 무관)', () {
      // KST 2026-12-01 00:00 = 2026-11-30T15:00Z — UTC 기기 성분으로는 11월.
      final inst = DateTime.utc(2026, 11, 30, 15);
      expect(inst.month, 11, reason: '기기(UTC) 성분');
      expect(WorkerReviewTargets.shortTermMonth(inst), (year: 2026, month: 12));
      expect(WorkerReviewTargets.shortTermMonth(inst.toLocal()), (year: 2026, month: 12));
      final t = WorkerReviewTargets.resolve(
          businessId: _biz, workerId: _w, requests: [_req(2026, 11), _req(2026, 12)], reviews: const [],
          onlyMonth: WorkerReviewTargets.shortTermMonth(inst));
      expect(t.map((e) => e.month), [12]);
    });
  });

  group('D2 이번 달·기본 연도 = KST', () {
    test('D2-1 KST 2027-01-01 00:30(= UTC 12-31 15:30) — UTC 기기 성분은 2026-12, Kst.today 는 2027-01', () {
      final inst = DateTime.utc(2026, 12, 31, 15, 30);
      AppClock.fixForTest(inst);
      expect((inst.year, inst.month), (2026, 12), reason: '비 KST(UTC) 기기의 옛 AppClock.now() 성분');
      expect((Kst.today().year, Kst.today().month), (2027, 1));
      expect(Kst.today().year + 1, 2028, reason: 'payroll 연도 상한 = KST 올해 + 1');
    });

    test('D2-2 미래월은 엄격 비교 그대로(이번 달은 미래 아님)', () {
      AppClock.fixForTest(DateTime.utc(2026, 12, 31, 15, 30));
      final now = Kst.today();
      bool isFuture(int y, int m) => y > now.year || (y == now.year && m > now.month);
      expect(isFuture(2027, 1), isFalse);
      expect(isFuture(2027, 2), isTrue);
      expect(isFuture(2026, 12), isFalse);
    });

    test('D2-3 보험 current = KST 올해 표', () {
      AppClock.fixForTest(DateTime.utc(2025, 12, 31, 15, 30)); // KST 2026-01-01
      expect(InsuranceRateService.current.year, 2026);
      AppClock.fixForTest(DateTime.utc(2025, 12, 31, 14, 59)); // KST 2025-12-31 23:59
      expect(InsuranceRateService.current.year, 2025);
    });
  });

  test('D4 같은 날 = KST 날짜 키 — 달력 키와 기기 성분 instant 가 엇갈려도 같은 날', () {
    final slotInstant = DateTime.utc(2026, 11, 28, 15); // KST 11-29 자정(UTC 기기 성분 11-28)
    final calendarKey = DateTime.utc(2026, 11, 29);
    expect(slotInstant.day == calendarKey.day, isFalse, reason: '기기 성분 비교(옛 isSameDay)는 하루 밀림');
    expect(Kst.dayKey(slotInstant) == Kst.dayKey(calendarKey), isTrue);
    expect(Kst.dayKey(slotInstant.toLocal()) == Kst.dayKey(calendarKey), isTrue);
  });

  group('P 권한', () {
    test('P1 isOwner — 사장만 · 슈퍼관리자·서브관리자·일반 사용자·미로드 = false', () {
      expect(AdminPermissions(const PermissionFacts(role: AdminRole.owner)).isOwner, isTrue);
      for (final r in [AdminRole.superAdmin, AdminRole.subAdmin, AdminRole.none, AdminRole.unknown]) {
        expect(AdminPermissions(PermissionFacts(role: r)).isOwner, isFalse, reason: '$r');
      }
      expect(PermissionFacts.roleOf(null), AdminRole.unknown, reason: '미로드 = 모름(소유자 아님)');
    });

    test('P2 알림이 위임하는 공용 판정 표 — 사장 목록 밖 = 모름 · 배정 밖 = 거부 · 하이드레이션 전 = 모름', () {
      final owner = AdminPermissions(const PermissionFacts(role: AdminRole.owner, uid: 'o', ownedIds: ['b1']));
      expect(owner.check(Perm.manageTo, 'b1'), PermissionCheck.allowed);
      expect(owner.check(Perm.manageTo, 'bX'), PermissionCheck.unknown, reason: '옛 helper 는 무조건 허용');
      final sa = AdminPermissions(const PermissionFacts(role: AdminRole.superAdmin, uid: 's'));
      expect(sa.check(Perm.manageWorkers, 'any'), PermissionCheck.allowed);
      expect(sa.checkMember('any'), PermissionCheck.allowed, reason: '만료 공고 읽기 진입 = 관계만');
      final sub = AdminPermissions(const PermissionFacts(role: AdminRole.subAdmin, uid: 'u', assignedIds: ['b1']));
      expect(sub.check(Perm.manageTo, 'b2'), PermissionCheck.denied, reason: '배정 밖');
      expect(sub.check(Perm.manageTo, 'b1'), PermissionCheck.unknown, reason: '하이드레이션 전 — snapshot 으로 허용 0');
      expect(AdminPermissions(const PermissionFacts(role: AdminRole.unknown)).checkAny(Perm.manageWorkers),
          PermissionCheck.unknown, reason: 'id 없는 리뷰 알림 · 사용자 미로드');
    });
  });

  test('S apply 말일 = 공용 lastDayOfMonth 와 같은 값(윤년·12월)', () {
    for (final inst in [
      DateTime.utc(2028, 2, 10), DateTime.utc(2027, 2, 10), DateTime.utc(2026, 12, 31, 15), DateTime.utc(2026, 4, 30, 16),
    ]) {
      final d = Kst.dayOf(inst);
      final legacy = DateTime.utc(d.year, d.month + 1, 0);
      final shared = Kst.monthStartDay(inst).copyWith(day: Kst.lastDayOfMonth(d.year, d.month));
      expect(shared, legacy, reason: '$inst');
      expect(shared.isUtc, isTrue);
    }
  });

  group('W3 이체 상세 라벨', () {
    DateTime kst(int y, int m, int d) => DateTime.utc(y, m, d).subtract(const Duration(hours: 9));

    test('W3-1 같은 주 · 전부 주급 → 단일 주차 + 실제 근무일 범위', () {
      final w = workerPayWeekInfo([kst(2026, 12, 10), kst(2026, 12, 8)]);
      expect(w.weekLabel, '12월 1주차', reason: '기존 주차 helper 규칙');
      expect(w.rangeLabel, '1주차 · 12/8 ~ 12/10 근무');
    });

    test('W3-2 두 주에 걸친 지급 묶음(금 지급 12/4~10) → 단일 주차 0 · 실제 범위만', () {
      final w = workerPayWeekInfo([kst(2026, 12, 4), kst(2026, 12, 7), kst(2026, 12, 10)]);
      expect(w.weekLabel, isNull, reason: '첫 근무일(11월 5주차)을 묶음 전체에 붙이지 않는다');
      expect(w.rangeLabel, '12/4 ~ 12/10 근무');
    });

    test('W3-3 혼합 지급유형 → 단일 주차 0', () {
      final w = workerPayWeekInfo([kst(2026, 12, 8)], allWeekly: false);
      expect(w.weekLabel, isNull);
      expect(w.rangeLabel, '12/8 근무');
    });

    test('W3-4 지급 예정일 — KST 달력일 · 없으면 미정 · 여럿이면 개수', () {
      expect(workerPayDueLabel([null, null]), '지급 예정일 미정');
      expect(workerPayDueLabel([DateTime.utc(2026, 12, 10, 15)]), '12/11 지급 예정', reason: 'KST 자정 instant');
      expect(workerPayDueLabel([kst(2026, 12, 11), kst(2026, 12, 18)]), '지급 예정일 2개');
    });
  });

  test('W7 중간정산 선택기 오늘 = KST 달력일(civil) · +90일', () {
    final r = interimTransferPickerRange(now: DateTime.utc(2026, 12, 31, 15, 30)); // KST 2027-01-01 00:30
    expect(r.today, DateTime(2027, 1, 1), reason: 'UTC 기기의 옛 AppClock.now() 는 12-31');
    expect(r.today.isUtc, isFalse, reason: '선택기는 local 달력일');
    expect(r.last, DateTime(2027, 4, 1));
    final r2 = interimTransferPickerRange(now: DateTime.utc(2026, 12, 31, 14, 59));
    expect(r2.today, DateTime(2026, 12, 31));
  });

  test('B9 통계 칩 이름 = 공용 상태표(퇴근 미확인)', () {
    expect(StatusPresentations.ofAttendance(AttendanceModel.statusMissedCheckout).label, '퇴근 미확인');
  });

  group('ARC 소스 — 옛 사본 재발 금지', () {
    test('ARC-1 DR-1 근무자 상세 두 곳 = 같은 resolver · 지금 기준 5일 규칙 0', () {
      for (final p in ['lib/widgets/dialogs/worker_detail_dialog.dart', 'lib/widgets/dialogs/worker_detail_dialog_actions.dart']) {
        final c = _code(p);
        expect(c.contains('WorkerReviewTargets.load('), isTrue, reason: p);
        expect(c.contains('now.day < 5'), isFalse, reason: p);
        expect(c.contains('reviewYear = now.year'), isFalse, reason: p);
      }
      expect(_code('lib/widgets/dialogs/worker_detail_dialog_actions.dart').contains('requestId: reviewRequest.id,'), isTrue,
          reason: '새 작성은 실제 요청이 있을 때만');
    });

    test('ARC-2 DR-2/3 이번 달·기본 연도 = Kst.today', () {
      expect(_code('lib/screens/business_admin/payroll/payroll_overview_screen.dart').contains('final DateTime _now = Kst.today();'), isTrue);
      expect(_code('lib/screens/business_admin/admin_stats_screen.dart').contains('DateTime _buildNow = Kst.today();'), isTrue);
      expect(_code('lib/services/insurance_rate_service.dart').contains('getRates(Kst.today().year)'), isTrue);
    });

    test('ARC-3 DR-4 같은 날 비교에 기기 성분 isSameDay 0', () {
      for (final p in ['lib/widgets/admin/cards/admin_to_group_card.dart', 'lib/widgets/admin/cards/admin_to_group_card_lines.dart']) {
        expect(_code(p).contains('DateUtils.isSameDay('), isFalse, reason: p);
      }
    });

    test('ARC-4 SAME(b) apply 달력 말일 사본 0', () {
      for (final p in ['lib/widgets/dialogs/apply/apply_work_dialog_content.dart', 'lib/widgets/dialogs/apply/apply_work_dialog_calendar.dart']) {
        expect(_code(p).contains('.month + 1, 0)'), isFalse, reason: p);
        expect(_code(p).contains('Kst.lastDayOfMonth('), isTrue, reason: p);
      }
    });

    test('ARC-5 W7 서비스는 고른 달력일 성분 그대로(civil 계약 보존)', () {
      final s = _code('lib/services/payroll_payment_service.dart');
      expect(s.contains("'\${scheduledTransferDate.year}-'"), isTrue);
      expect(_code('lib/screens/business_admin/payroll/payroll_payment_dashboard_actions.dart')
          .contains('final range = interimTransferPickerRange();'), isTrue);
    });

    test('ARC-6 B9 근태 창 칩에 옛 이름 리터럴 0', () {
      final v = _code('lib/screens/business_admin/dialogs/attendance_status_dialog_view.dart');
      expect(v.contains("_StatChip('미퇴근'"), isFalse);
      expect(v.contains('StatusPresentations.ofAttendance(AttendanceModel.statusMissedCheckout).label'), isTrue);
    });
  });
}
