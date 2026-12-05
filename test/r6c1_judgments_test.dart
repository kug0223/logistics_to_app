// [R6-C1 · 2026-12-05] 판정 ④a(CLEANUP_4a_judgment_1.md) 마지막 셀 C1 — J38 남은 목적별 토큰 · J14 결과/실패 구분 회귀.
//   토큰은 실행 값(toARGB32)으로, 화면이 토큰·던지는 변형을 쓰는지는 원문으로 고정한다.
import 'dart:io';

import 'package:ALfit/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _src(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  group('J38 C1 목적별 토큰 = 예전 인라인 값과 ARGB 같음', () {
    test('C1-38a 공고 사진 덮개 4 · 입력 바탕 · 자리표시 · 서명 펜 · 섞기 끝값', () {
      expect(AppColors.scrim28.toARGB32(), Colors.black.withValues(alpha: 0.28).toARGB32());
      expect(AppColors.scrim35.toARGB32(), Colors.black.withValues(alpha: 0.35).toARGB32());
      expect(AppColors.scrim40.toARGB32(), Colors.black.withValues(alpha: 0.4).toARGB32());
      expect(AppColors.scrim55.toARGB32(), Colors.black.withValues(alpha: 0.55).toARGB32());
      expect(AppColors.selectFieldFill.toARGB32(), const Color(0xFFF7F8FA).toARGB32());
      expect(AppColors.imagePlaceholderBg.toARGB32(), const Color(0xFFEEF4FD).toARGB32());
      expect(AppColors.signaturePen.toARGB32(), Colors.black.toARGB32());
      expect(AppColors.shadeMixTarget.toARGB32(), Colors.black.toARGB32());
      expect(AppColors.tintMixTarget.toARGB32(), Colors.white.toARGB32());
    });

    test('C1-38b styled_dialog 섞기 — 토큰 끝값의 Color.lerp 결과 = 예전 Colors.black/white', () {
      for (final c in const [Color(0xFF2E7D32), Color(0xFF1565C0), Color(0xFFE65100), Color(0x80123456)]) {
        for (final f in [0.12, 0.24]) {
          expect(Color.lerp(c, AppColors.shadeMixTarget, f)!.toARGB32(), Color.lerp(c, Colors.black, f)!.toARGB32());
        }
        for (final f in [0.2, 0.4]) {
          expect(Color.lerp(c, AppColors.tintMixTarget, f)!.toARGB32(), Color.lerp(c, Colors.white, f)!.toARGB32());
        }
      }
    });

    test('C1-38c 남은 J38 파일에 표식·인라인 0 · 토큰 사용', () {
      const uses = {
        'lib/screens/common/job_posting_header.dart': ['AppColors.scrim35', 'AppColors.scrim40', 'AppColors.scrim55'],
        'lib/screens/common/job_posting_work.dart': ['AppColors.scrim28'],
        'lib/widgets/app_select_field.dart': ['AppColors.selectFieldFill'],
        'lib/widgets/contract/signature_pad_widget.dart': ['AppColors.signaturePen'],
        'lib/widgets/dialogs/styled_dialog.dart': ['AppColors.shadeMixTarget', 'AppColors.tintMixTarget'],
        'lib/widgets/user/cards/job_image_placeholder.dart': ['AppColors.imagePlaceholderBg'],
      };
      for (final e in uses.entries) {
        final s = _src(e.key);
        expect(s.contains('judgment-pending: J38'), isFalse, reason: e.key);
        expect(RegExp(r'0xFFF7F8FA|0xFFEEF4FD|Colors\.black\.withValues').hasMatch(s), isFalse, reason: e.key);
        for (final t in e.value) {
          expect(s.contains(t), isTrue, reason: '${e.key} → $t');
        }
      }
    });
  });

  group('J14 C1 못 읽음 ≠ 없음', () {
    test('C1-14a 판정 대기 J14 표식 — C1 범위 파일 0', () {
      const files = [
        'lib/services/firestore/id_card_firestore.dart',
        'lib/services/firestore/user_firestore.dart',
        'lib/services/firestore/to_firestore.dart',
        'lib/services/firestore/application_firestore.dart',
        'lib/services/firestore/attendance_firestore.dart',
        'lib/services/monthly_review_service.dart',
        'lib/services/tax_identity_review_service.dart',
        'lib/services/work_detail_time_service.dart',
        'lib/utils/id_card_helper.dart',
        'lib/widgets/admin/cards/admin_to_group_card_lines.dart',
        'lib/widgets/dialogs/apply/apply_work_dialog.dart',
        'lib/widgets/dialogs/apply/apply_work_dialog_actions.dart',
        'lib/screens/user/attendance_check_screen.dart',
        'lib/screens/contract/contract_sign_screen.dart',
        'lib/screens/user/my_applications_screen_status.dart',
        'lib/screens/user/subadmin_leave_screen.dart',
        'lib/screens/user/tabs/user_job_tab.dart',
      ];
      for (final f in files) {
        expect(_src(f).contains('judgment-pending: J14'), isFalse, reason: f);
      }
    });

    test('C1-14b 실패를 null/[] 로 접던 관대 읽기는 지웠다(호출 0)', () {
      final review = _src('lib/services/monthly_review_service.dart');
      expect(review.contains('Future<ReviewRequestModel?> getReviewRequest('), isFalse);
      expect(review.contains('Future<MonthlyReviewModel?> getReviewById('), isFalse);
      expect(review.contains('loadReviewRequest('), isTrue);
      expect(review.contains('loadReviewById('), isTrue);
      final libHits = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) => RegExp(r'\.getReviewRequest\(|\.getReviewById\(|getConfirmedWorkersByDateAndBusiness\(')
              .hasMatch(f.readAsStringSync()))
          .map((f) => f.path)
          .toList();
      expect(libHits, isEmpty);
    });

    test('C1-14c 서비스는 실패를 던지거나 결과형으로 올린다', () {
      final wd = _src('lib/services/work_detail_time_service.dart');
      expect(wd.contains('rethrow;'), isTrue);
      final att = _src('lib/services/firestore/attendance_firestore.dart');
      final today = att.substring(att.indexOf('Future<AttendanceModel?> getTodayAttendance('));
      expect(today.substring(0, today.indexOf('\n  }\n')).contains('rethrow;'), isTrue);
      final tax = _src('lib/services/tax_identity_review_service.dart');
      expect(tax.contains('static Future<ApiResult<TaxIdentityReview>> load('), isTrue);
      final to = _src('lib/services/firestore/to_firestore.dart');
      expect(to.contains('onError: (_) => null'), isFalse, reason: '모든 읽기 실패를 비공개 공고로 접지 않는다');
      expect(to.contains('e.code == ApiCode.permissionDenied) return null;'), isTrue,
          reason: '규칙 거부(비공개·마감 공고)만 정상 제외');
    });

    test('C1-14d 소비부가 종류를 표시한다 — 계약·세무·공고 사업장·리뷰·지원 보조 정보', () {
      final sec = _src('lib/widgets/dialogs/worker_detail_dialog_sections.dart');
      expect(sec.contains("if (contract == null && _contractReadFailed)"), isTrue,
          reason: '계약서를 못 읽으면 "계약서가 없습니다"(작성하기)로 말하지 않는다');
      expect(sec.contains('ApiErrorCopy.title(taxErr'), isTrue);
      final jp = _src('lib/screens/common/job_posting_screen.dart');
      expect(jp.contains('_reads.businessById(_to!.businessId)'), isFalse);
      expect(jp.contains("ApiErrorCopy.title(error, subject: '사업장 정보')"), isTrue);
      final ctx = _src('lib/screens/user/my_applications_screen_context.dart');
      expect(ctx.contains('리뷰 작성 여부를 확인하지 못했어요'), isTrue);
      final apply = _src('lib/widgets/dialogs/apply/apply_work_dialog.dart');
      expect(apply.contains('_buildSideReadNotice(context)'), isTrue);
      expect("_markSide('".allMatches(apply).length, greaterThanOrEqualTo(8));
    });
  });
}
