// [R6-A · 2026-12-04] 판정 ④a(CLEANUP_4a_judgment_1.md) 셀 A — 관리자 화면 묶음의 J31·J32·J38·J14 회귀.
//   표 값(문구·톤·색 짝)은 실행 값으로, 화면이 표에 위임하는지는 원문으로 고정한다.
import 'dart:io';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart';
import 'package:ALfit/models/core/schedule_change_request_model.dart' show RequestStatus;
import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _src(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

const _dlg = 'lib/screens/business_admin/dialogs/';

void main() {
  group('J31/J32 상태 = audience 별 정본 표(관리자)', () {
    test('A-31a 계약 칩: 관리자 서명 warning · 서명 대기 brand(J36) · 완료 success(A7-24)', () {
      final pe = StatusPresentations.ofContractRaw('pending_employer');
      final pw = StatusPresentations.ofContractRaw('pending_worker');
      final c = StatusPresentations.ofContractRaw('completed');
      expect((pe.short, pe.fg, pe.bg), ('관리자 서명', AppColors.warningDark, AppColors.warningBg));
      expect((pw.short, pw.fg, pw.bg, pw.icon), ('서명 대기', AppColors.brand, AppColors.brandSurface, Icons.draw_outlined));
      expect((c.short, c.fg, c.bg), ('완료', AppColors.successDark, AppColors.successBg));
      // 모르는 값은 합성하지 않는다(J32 UNKNOWN = check).
      expect(StatusPresentations.ofContractRaw('weird').tone, StatusTone.check);
    });

    test('A-31b 당일·업무별 지원자 칩이 표에 위임한다(손 문구·손 색 0)', () {
      for (final f in ['day_applicants_dialog_cards.dart', 'work_applicants_dialog_cards.dart']) {
        final s = _src('$_dlg$f');
        for (final old in ["'서명대기'", "'관리자서명'", "'계약완료'"]) {
          expect(s.contains(old), isFalse, reason: '$f $old');
        }
      }
      expect(_src('${_dlg}day_applicants_dialog_cards.dart')
          .contains('StatusPresentations.ofContract(ContractStatus.pendingWorker)'), isTrue);
      expect(_src('${_dlg}work_applicants_dialog_cards.dart')
          .contains('StatusPresentations.ofContractRaw(status)'), isTrue);
      expect(_src('${_dlg}attendance_status_dialog_rows.dart')
          .contains('StatusPresentations.ofContract(ContractStatus.pendingWorker)'), isTrue);
    });

    test('A-31c 일정 변경 요청 배지: 네 상태 모두 표(대기 중 warning · 거절됨 neutral = A7-20)', () {
      expect(StatusPresentations.ofScheduleRequest(RequestStatus.PENDING).label, '대기 중');
      expect(StatusPresentations.ofScheduleRequest(RequestStatus.REJECTED).solid, AppColors.grey500);
      final s = _src('${_dlg}schedule_request_management_dialog.dart');
      expect(s.contains("'대기중'"), isFalse);
      expect(s.contains('final p = StatusPresentations.ofScheduleRequest(status);'), isTrue);
    });

    test('A-31d 근태 명단: 노쇼·이체 완료 = 표 · 정산 중(급여확정 단계) neutral · 이체 teal→success', () {
      expect(StatusPresentations.ofWage(AttendanceModel.wageTransferred).label, '이체 완료');
      expect(StatusPresentations.ofWage(AttendanceModel.wageTransferred).solid, AppColors.success);
      expect(StatusPresentations.ofWage(AttendanceModel.wageCalculated).solid, AppColors.grey500);
      final s = _src('${_dlg}attendance_status_dialog.dart');
      expect(s.contains("'송금완료'"), isFalse);
      expect(s.contains('AppColors.teal'), isFalse);
      expect(s.contains('StatusPresentations.ofWage(AttendanceModel.wageCalculated).solid'), isTrue);
      // [JUDG1 J4] 단계 이름 = 급여 표(계산 완료 · 마감) · '(조퇴)' 원인 보존.
      expect(s.contains("isEarly ? '\$label(조퇴)' : label"), isTrue);
      expect(s.contains('StatusPresentations.ofWage(AttendanceModel.wageCalculated).label'), isTrue);
      expect(s.contains('StatusPresentations.ofWage(AttendanceModel.wageConfirmed).label'), isTrue);
      expect(s.contains("'최종확정"), isFalse);
      expect(s.contains("'급여확정"), isFalse);
    });

    test('A-32 근무 탭 결근 칩 = 근태 표 error 짝(A7-21 · PP-STATUS-PAIR)', () {
      final a = StatusPresentations.ofAttendance(AttendanceModel.statusAbsent);
      expect((a.fg, a.bg), (AppColors.errorDark, AppColors.errorBg));
      final s = _src('lib/screens/business_admin/workforce_management/workforce_operational_view_sections.dart');
      expect(s.contains('return table(AttendanceModel.statusAbsent);'), isTrue);
    });
  });

  group('J38 목적별 토큰 = 예전 인라인 값과 ARGB 같음', () {
    test('A-38a 그림자·덮개·이미지 뷰어 토큰', () {
      expect(AppColors.shadow03.toARGB32(), Colors.black.withValues(alpha: 0.03).toARGB32());
      expect(AppColors.shadow04.toARGB32(), Colors.black.withValues(alpha: 0.04).toARGB32());
      expect(AppColors.shadow05.toARGB32(), Colors.black.withValues(alpha: 0.05).toARGB32());
      expect(AppColors.shadow06.toARGB32(), Colors.black.withValues(alpha: 0.06).toARGB32());
      expect(AppColors.shadow08.toARGB32(), Colors.black.withValues(alpha: 0.08).toARGB32());
      expect(AppColors.scrim60.toARGB32(), Colors.black.withValues(alpha: 0.6).toARGB32());
      expect(AppColors.scrim54, Colors.black54);
      expect(AppColors.imageViewerBarrier, Colors.black87);
      expect(AppColors.textOnDarkMuted54, Colors.white54);
    });

    test('A-38b 셀 A J38 화면에 Colors.black/white 인라인 0', () {
      // J38 표식이 있던 셀 A 파일 전부.
      const files = [
        'lib/screens/business_admin/admin_contract_management_screen.dart',
        'lib/screens/business_admin/admin_month_detail_screen.dart',
        'lib/screens/business_admin/admin_review_list_screen.dart',
        'lib/screens/business_admin/admin_stats_screen.dart',
        'lib/screens/business_admin/business_form_screen.dart',
        'lib/screens/business_admin/business_form_steps.dart',
        'lib/screens/business_admin/contract_template_list_screen.dart',
        'lib/screens/business_admin/dialogs/attendance_status_dialog_actions.dart',
        'lib/screens/business_admin/dialogs/attendance_status_dialog_rows.dart',
        'lib/screens/business_admin/dialogs/day_applicants_dialog_actions.dart',
        'lib/screens/business_admin/dialogs/fixed_worker_management_cards.dart',
        'lib/screens/business_admin/dialogs/wage_confirm_dialog_tabs.dart',
        'lib/screens/business_admin/dialogs/work_applicants_dialog_batch.dart',
        'lib/screens/business_admin/historical_contract_detail_screen.dart',
        'lib/screens/business_admin/historical_contracts_screen.dart',
        'lib/screens/business_admin/member_management_cards.dart',
        'lib/screens/business_admin/member_management_screen.dart',
        'lib/screens/business_admin/payroll/payroll_overview_month_screen.dart',
        'lib/screens/business_admin/payroll/payroll_overview_screen.dart',
        'lib/screens/business_admin/payroll/payroll_payment_dashboard_cards.dart',
        'lib/screens/business_admin/payroll/payroll_payment_dashboard_detail.dart',
        'lib/screens/business_admin/payroll/payroll_worker_detail_screen.dart',
        'lib/screens/business_admin/to_management/widgets/to_date_selector.dart',
        'lib/screens/business_admin/work_type_management_screen.dart',
        'lib/screens/business_admin/workforce_management/workforce_list_view.dart',
        'lib/screens/payroll/payslip_view_screen.dart',
        'lib/screens/super_admin/all_businesses_screen.dart',
        'lib/screens/super_admin/business_approval_settings_screen.dart',
        'lib/screens/super_admin/minimum_wage_settings_screen.dart',
      ];
      for (final f in files) {
        final code = _src(f.trim()).split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');
        expect(RegExp(r'Colors\.(black|white)\w*').hasMatch(code), isFalse, reason: f);
      }
    });
  });

  group('J14 읽기 실패 ≠ 없음(선택 필드만 확인 불가 · 본문 유지)', () {
    test('A-14a 주간 근무 횟수 실패 = 배지만 "주 확인 불가"(0회 단정 0)', () {
      final day = _src('${_dlg}day_applicants_dialog.dart');
      expect(day.contains('Future<Map<String, int>?> _loadWeeklyCount'), isTrue);
      expect(day.contains("return {};\n    }\n  }\n\n  /// 슬롯 문서의"), isFalse);
      expect(_src('${_dlg}day_applicants_dialog_cards.dart').contains("weekly == null ? '주 확인 불가'"), isTrue);
      final work = _src('${_dlg}work_applicants_dialog.dart');
      expect(work.contains('if (!weeklyFailed)'), isTrue);
      expect(work.contains('_weeklyCountUnknown = weeklyFailed;'), isTrue);
      expect(_src('${_dlg}work_applicants_dialog_cards.dart').contains("count == null ? '주 확인 불가'"), isTrue);
    });

    test('A-14b 사업장 이름·동명이인 번호·근로자번호 실패 = 그 칸만 확인 불가', () {
      for (final f in ['attendance_status_dialog.dart', 'fixed_worker_management_dialog.dart']) {
        expect(_src('$_dlg$f').contains("_kBusinessNameUnknown = '이름 확인 불가 사업장'"), isTrue, reason: f);
      }
      expect(_src('lib/screens/business_admin/payroll/payroll_overview_month_screen.dart')
          .contains("_kPersonLabelUnknown = '번호 확인 불가'"), isTrue);
      expect(_src('lib/screens/business_admin/payroll/payroll_worker_detail_screen.dart')
          .contains("else if (_personNoFailed) '번호 확인 불가'"), isTrue);
    });

    test('A-14c 다른 사업장 수 실패 = null(모름) → 타일 보임 · OrThrow 소스', () {
      final s = _src('lib/screens/business_admin/contract_template_list_screen.dart');
      expect(s.contains('Future<int?> _countOtherBusinesses()'), isTrue);
      expect(s.contains('getMyBusinessOrThrow(uid);\n      return businesses.where((b) => b.id != widget.businessId).length;'), isTrue);
      expect(s.contains('showCrossBusiness: _otherBusinessCount != 0'), isTrue);
    });

    test('A-14d 다시 읽기 실패는 알린다(유지한 값이 최신이라고 말하지 않음)', () {
      expect(_src('${_dlg}attendance_status_dialog.dart').contains("'근태를 다시 불러오지 못했어요. 새로고침해 주세요.'"), isTrue);
      expect(_src('${_dlg}work_applicants_dialog_actions.dart').contains("'근무 변경 제안을 불러오지 못했어요. 새로고침해 주세요.'"), isTrue);
      expect(_src('${_dlg}wage_confirm_dialog_actions.dart').contains('미리보기에 8일차 소급 공제를 넣지 못했어요'), isTrue);
    });
  });

  test('ContractStatus 입구 확인(타입 사용)', () {
    expect(ContractStatus.pendingWorker.value, 'pending_worker');
  });
}
