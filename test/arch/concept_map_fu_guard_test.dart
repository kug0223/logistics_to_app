// [FU B1·B6·B7·B8 · 개념 지도 판정 · 2026-12-07] 공용 함수 우회 재발 방지 구조 가드.
//   F-B6 D-day 표기 리터럴('D-$n' · 'D-Day' · '오늘 종료') 0 — DdayText 하나(허용 목록 외).
//   F-B7 확정 판정 인라인(confirmed ∥ transferred) 0 — AttendanceModel.isWageSettled 하나(허용 목록 외) ·
//        payroll/* 의 실수령 `effectiveNetWage ?? 0` 폴백은 이체 경로 1곳만.
//   F-B1 장기 약속 요일·휴무·추가근무 직접 판정 0 — LongTermDay.verdict 하나(허용 목록 외).
//   F-B8 정원 산술(`requiredCount - `) 0 — models/ui 공용 식(staffingShortageOf · WorkCapacityReading) 하나.
//   허용 목록은 사유를 단다. 새 파일이 걸리면 공용 함수를 쓰거나(기본) 사유와 함께 여기에 올린다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'));

String _rel(File f) => f.path.replaceAll('\\', '/').replaceFirst(RegExp(r'^.*?lib/'), 'lib/');

/// 주석 줄을 뺀 코드.
String _code(String s) => s.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

Set<String> _hits(RegExp re, {bool Function(String rel)? skip}) {
  final out = <String>{};
  for (final f in _dartFiles('lib')) {
    final rel = _rel(f);
    if (skip != null && skip(rel)) continue;
    if (re.hasMatch(_code(f.readAsStringSync()))) out.add(rel);
  }
  return out;
}

// ── F-B6 ────────────────────────────────────────────────────────────
const _ddayAllowed = {
  // 지급 예정일 칩 'D-1  12/9' — 개념 지도 C7 의 지급일 D-day(계약 만료 D-day 아님) · B6 잔여 후속.
  'lib/screens/business_admin/payroll/payroll_payment_dashboard_cards.dart',
  // 공고 공개 시점 선택지 'D-N (근무 N일 전)' — 날짜 차 표기가 아니라 옵션 이름.
  'lib/screens/business_admin/to_management/widgets/to_publish_section.dart',
};

// ── F-B7 ────────────────────────────────────────────────────────────
const _settledAllowed = {
  // 정의 자체(isWageSettled · displayWage 등).
  'lib/models/core/attendance_model.dart',
  // 다른 배치가 지금 편집 중이거나(B3·B4·B5) 근로자 쪽(P3) — 이번 FU 범위 밖 · 후속 이전 대상.
  'lib/screens/business_admin/dialogs/attendance_status_dialog.dart',
  'lib/screens/business_admin/dialogs/attendance_status_dialog_actions.dart',
  'lib/screens/business_admin/dialogs/attendance_status_dialog_batch_process.dart',
  'lib/screens/business_admin/dialogs/attendance_status_dialog_batch_time.dart',
  'lib/screens/business_admin/dialogs/attendance_status_dialog_rows.dart',
  'lib/screens/business_admin/dialogs/wage_confirm_dialog.dart',
  'lib/screens/business_admin/dialogs/wage_confirm_dialog_actions.dart',
  'lib/screens/business_admin/dialogs/work_applicants_dialog.dart',
  'lib/screens/common/notification_screen_destinations.dart',
  'lib/services/firestore/attendance_firestore.dart',
  'lib/screens/user/my_applications_screen.dart',
  'lib/screens/user/my_applications_screen_actions.dart',
  'lib/screens/user/my_applications_screen_context.dart',
  'lib/screens/user/my_schedule_screen.dart',
  'lib/utils/attendance_review_helper.dart',
  'lib/utils/worker_earnings.dart',
  'lib/widgets/calendar/schedule_card.dart',
};

// ── F-B1 ────────────────────────────────────────────────────────────
const _longTermAllowed = {
  // 공고(TO)의 모집 요일 — 지원서 장기 약속의 근무일 판정이 아니다.
  'lib/models/core/to_model.dart',
  'lib/screens/user/home_recruitable_projection.dart',
  'lib/screens/user/user_home_recommend.dart',
  'lib/widgets/dialogs/apply/apply_work_dialog.dart',
  'lib/widgets/dialogs/apply/apply_work_dialog_actions.dart',
  'lib/widgets/dialogs/apply/apply_work_dialog_content.dart',
  'lib/widgets/dialogs/apply/longterm_apply_sheet.dart',
  // 지원 전 겹침(희망 요일 × 기존 약속) — 겹침용 의미(longTermCommitmentOnDay 쪽) · 판정 §2 의 의도적 차이.
  'lib/widgets/dialogs/apply/commitment_conflict.dart',
  // 달력 휴무 회색 표시(isScheduledOnDate 와 같은 표시 의미).
  'lib/widgets/calendar/schedule_calendar.dart',
  // 날짜 모드 상태 배지(요청 대기 층 포함 · 열린 계약 표시) — B1 잔여 후속(이번 범위 밖).
  'lib/screens/business_admin/dialogs/fixed_worker_management_date_mode.dart',
};

void main() {
  test('F-B6 D-day 표기 리터럴 0(DdayText 외 · 허용 목록 외)', () {
    final re = RegExp(r"""['"]D-(\$|Day|\d)|오늘 종료""");
    final hits = _hits(re, skip: (r) => r == 'lib/presentation/dday_text.dart');
    expect(hits.difference(_ddayAllowed), isEmpty, reason: 'DdayText.of(n) 를 쓴다');
    for (final f in const [
      'lib/screens/business_admin/dialogs/fixed_worker_management_cards.dart',
      'lib/screens/business_admin/expiring_contracts_screen.dart',
      'lib/screens/user/my_applications_screen_cards.dart',
    ]) {
      expect(File(f).readAsStringSync().contains('DdayText.of('), isTrue, reason: f);
    }
  });

  test('F-B7 확정 판정 인라인 0 · payroll 실수령 폴백은 이체 경로 1곳', () {
    final re = RegExp(
        r'wageStatus\s*==\s*AttendanceModel\.wageConfirmed\s*\|\||isWageConfirmed\s*\|\|\s*[\w!?.]*isWageTransferred|'
        r'\{\s*AttendanceModel\.wageConfirmed\s*,\s*AttendanceModel\.wageTransferred\s*,?\s*\}');
    final hits = _hits(re);
    expect(hits.difference(_settledAllowed), isEmpty, reason: 'AttendanceModel.isWageSettled 를 쓴다');
    final payroll = hits.where((h) => h.startsWith('lib/screens/business_admin/payroll/'));
    expect(payroll, isEmpty);

    final fallback = <String, int>{};
    for (final f in _dartFiles('lib/screens/business_admin/payroll')) {
      final n = RegExp(r'effectiveNetWage\s*\?\?\s*0').allMatches(_code(f.readAsStringSync())).length;
      if (n > 0) fallback[_rel(f)] = n;
    }
    // 단건 이체 요청의 알림 금액 — 이체 경로(검증은 서버 · transfer_export_plan 내역 누락 dataError 보존).
    expect(fallback, {'lib/screens/business_admin/payroll/payroll_payment_dashboard_actions.dart': 1});

    // [B7 표시 합계] 탭/그룹/헤더 표시 합계는 SettledNetSum — _sumNet(이체 실행값)은 actions 의 실행 경로에만.
    final sumNetUse = <String, int>{};
    for (final f in _dartFiles('lib/screens/business_admin/payroll')) {
      final n = RegExp(r'_sumNet\(').allMatches(_code(f.readAsStringSync())).length;
      if (n > 0) sumNetUse[_rel(f)] = n;
    }
    // 정의 1 · 선택 합(_selectedNet) 1 · 단건 이체 확인창 1 · 일괄 이체 확인창 1.
    expect(sumNetUse, {'lib/screens/business_admin/payroll/payroll_payment_dashboard_actions.dart': 4});
    for (final f in const [
      'lib/screens/business_admin/payroll/payroll_payment_dashboard_tabs.dart',
      'lib/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart',
    ]) {
      expect(File(f).readAsStringSync().contains('SettledNetSum.of('), isTrue, reason: f);
    }
    final act = File('lib/screens/business_admin/payroll/payroll_payment_dashboard_actions.dart').readAsStringSync();
    expect(act.contains('if (!r.isPayableNow) return false;'), isTrue);
    for (final f in const [
      'lib/screens/business_admin/payroll/payroll_payment_dashboard_detail.dart',
      'lib/screens/business_admin/payroll/payroll_worker_detail_screen.dart',
    ]) {
      final s = File(f).readAsStringSync();
      expect(s.contains('SettledNetSum.of('), isTrue, reason: f);
      expect(s.contains('SettledNetSum.missingAmountLabel'), isTrue, reason: '$f — 금액 누락은 확인 필요');
    }
    // 이체/export 검증 보존 — 내역 누락은 dataError.
    final plan = File('lib/utils/transfer_export_plan.dart').readAsStringSync();
    expect(plan.contains('if (wd == null) {\n    return const TransferRecordVerdict(blocked: TransferBlockReason.dataError);'), isTrue);
  });

  test('F-B1 장기 약속 요일·휴무·추가근무 직접 판정 0(LongTermDay 외 · 허용 목록 외)', () {
    final re = RegExp(r'workDays[!?]*\.contains\(|isLeaveDateOn\(|isExtraWorkDateOn\(|\.leaveDates[!?]*\.any\(|\.extraWorkDates[!?]*\.any\(');
    final hits = _hits(re, skip: (r) => r.startsWith('lib/models/core/'));
    expect(hits.difference(_longTermAllowed), isEmpty, reason: 'LongTermDay.verdict / isWorkDay 를 쓴다');
    for (final f in const [
      'lib/services/firestore/application_firestore.dart',
      'lib/screens/business_admin/dialogs/attendance_status_dialog.dart',
      'lib/screens/business_admin/dialogs/fixed_worker_management_requests.dart',
    ]) {
      expect(File(f).readAsStringSync().contains('LongTermDay.'), isTrue, reason: f);
    }
    // 모델 사본도 LongTermDay 로 — isScheduledOnDate 는 휴무(LEAVE)도 표시(의도적 차이).
    final m = File('lib/models/core/application_model.dart').readAsStringSync();
    expect(m.contains('return LongTermDay.isWorkDay(this, targetDate);'), isTrue);
    expect(m.contains('v == LongTermDayReason.eligible || v == LongTermDayReason.leave'), isTrue);
    expect(m.contains('workDays?.contains(FormatHelper.weekday(targetDate))'), isFalse);
  });

  test('F-B8 정원 산술은 models/ui 공용 식에서만', () {
    final hits = _hits(RegExp(r'requiredCount\s*-\s'), skip: (r) => r.startsWith('lib/models/ui/'));
    expect(hits, isEmpty, reason: 'staffingShortageOf / WorkCapacityReading.remaining 을 쓴다');
    for (final f in const [
      'lib/widgets/admin/cards/admin_work_detail.dart',
      'lib/widgets/dialogs/alternative_work_offer_sheet.dart',
      'lib/screens/business_admin/dialogs/available_workers_bottom_sheet.dart',
    ]) {
      expect(File(f).readAsStringSync().contains('staffingShortageOf('), isTrue, reason: f);
    }
  });
}
