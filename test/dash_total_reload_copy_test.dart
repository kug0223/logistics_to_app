// [B7 표시 합계 · P567-COPY · 2026-12-07] 급여 지급 현황 표시 합계와 이체 실행값 분리 · 재조회 성공 선단정 문구 제거.
//   A. 탭/그룹/헤더 표시 합계 = SettledNetSum(알려진 finalWage 포함 · 금액 누락만 '부분합 · 확인 필요 N건' · 알려진 0 = '0원').
//      이체 실행값(_sumNet = wageDetail 만)·transfer_export_plan 의 dataError/0원 판정은 그대로다.
//   B. 결과 모름 안내가 '목록을 다시 불러왔으니'처럼 읽기 성공을 단정하지 않는다.
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/services/payroll_payment_service.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/server_reject_codes.dart';
import 'package:ALfit/utils/settled_net_sum.dart';
import 'package:ALfit/utils/transfer_export_plan.dart';

AttendanceModel _att(String id, {String wageStatus = 'confirmed', int? finalWage, WageDetailModel? wd}) => AttendanceModel(
      id: id, applicationId: 'app', userId: 'u1', businessId: 'b1', businessName: 'B',
      workDate: DateTime.utc(2026, 9, 1), workType: '사무', status: AttendanceModel.statusPresent,
      createdAt: DateTime.utc(2026, 9, 1), wageStatus: wageStatus, finalWage: finalWage, wageDetail: wd,
    );

const _dir = 'lib/screens/business_admin/payroll/';
String _src(String f) => File('$_dir$f').readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  final wd = WageDetailModel(wageType: 'hourly', baseWage: 10320, totalAmount: 100000, netWage: 91000);
  final wd0 = WageDetailModel(wageType: 'hourly', baseWage: 10320, totalAmount: 0, netWage: 0);

  group('A 표시 합계(SettledNetSum)', () {
    test('finalWage-only 옛 확정 기록은 알려진 금액으로 포함 · 확인 필요로 세지 않는다', () {
      final s = SettledNetSum.of([_att('a', wd: wd), _att('b', finalWage: 50000)]);
      expect(s.known, wd.effectiveNetWage + 50000);
      expect(s.missing, 0);
      expect(s.missingNote, isNull);
    });
    test('금액 결측만 부분합 · 확인 필요 N건', () {
      final s = SettledNetSum.of([_att('a', wd: wd), _att('c'), _att('d', wageStatus: 'transferred')]);
      expect(s.known, wd.effectiveNetWage);
      expect(s.missingNote, '부분합 · 확인 필요 2건');
    });
    test("알려진 0 은 '0원' — 결측이 아니다", () {
      final s = SettledNetSum.of([_att('z', wd: wd0)]);
      expect((s.known, s.missing), (0, 0));
      expect(FormatHelper.formatWage(s.known), '0원');
      expect(_src('payroll_payment_dashboard_detail.dart').contains("net > 0 ? FormatHelper.formatWage(net) : '-'"), isFalse,
          reason: "상세 시트 행도 알려진 0 을 '-' 로 숨기지 않는다");
    });
    test('탭/그룹/헤더 표시 자리는 SettledNetSum 과 누락 안내를 쓴다', () {
      final tabs = _src('payroll_payment_dashboard_tabs.dart');
      expect(RegExp(r'_sumNet\(').hasMatch(tabs.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n')), isFalse);
      expect('SettledNetSum.of('.allMatches(tabs).length, 5, reason: '전체미이체 헤더·카드 · 미이체 헤더·카드 · 이체현황 카드');
      expect('amountNote:'.allMatches(tabs).length, 3);
      expect(tabs.contains('pendingNote:       _cachedConfirmedNet.missingNote,'), isTrue);
      expect(tabs.contains('transferredNote:   _cachedTransferredNet.missingNote,'), isTrue);
      final screen = _src('payroll_payment_dashboard_screen.dart');
      expect(screen.contains('_cachedConfirmedNet   = SettledNetSum.of(allFiltered'), isTrue);
      expect(screen.contains('_cachedTransferredNet = SettledNetSum.of(allFiltered'), isTrue);
    });
  });

  group('A 실행 합계 불변(이체·선택·확인창)', () {
    test('_sumNet 정의는 wageDetail 만 — finalWage-only 를 새로 더하지 않는다', () {
      final act = _src('payroll_payment_dashboard_actions.dart');
      expect(act.contains('  int _sumNet(List<AttendanceModel> recs) => recs.fold(0, (acc, r) {\n'
          '    final wd = r.wageDetail;\n'
          '    return wd == null ? acc : acc + wd.effectiveNetWage;\n'
          '  });'), isTrue);
      expect(act.contains('_sumNet(_allRecords.where((r) => _selectedIds.contains(r.id)).toList());'), isTrue, reason: '선택 합계');
      expect(act.contains('final net = _sumNet(recs);'), isTrue, reason: '단건 이체 확인창');
      expect(act.contains('final selectedNet = _sumNet(selectedRecords);'), isTrue, reason: '일괄 이체 확인창');
    });
    test('finalWage-only 기록은 이체 판정에서 그대로 dataError · 알려진 0 은 0원 미설명 차단', () {
      String? dec(String s) => s;
      expect(classifyRecord(_att('b', finalWage: 50000), dec).blocked, TransferBlockReason.dataError);
      expect(classifyRecord(_att('c'), dec).blocked, TransferBlockReason.dataError);
      expect(classifyRecord(_att('z', wd: wd0), dec).blocked, TransferBlockReason.zeroAmountUnexplained);
    });
  });

  group('B 재조회 성공 선단정 문구', () {
    FirebaseFunctionsException fx(String code) => FirebaseFunctionsException(code: code, message: 'x');
    test('7개 정의에서 다시 불러왔다는 단정 0', () {
      for (final m in [
        actionOutcomeUnknownReloadedMessage,
        transferMarkFailedMessage,
        transferBatchFailedMessage,
        transferMarkOutcomeUnknownMessage,
        transferBatchOutcomeUnknownMessage,
        interimOutcomeUnknownMessage,
        documentActionErrorMessage(fx('deadline-exceeded'), action: '신분증 등록'),
      ]) {
        expect(m.contains('불러왔으니'), isFalse, reason: m);
        expect(m.contains('확인해 주세요'), isTrue, reason: m);
      }
      expect(actionOutcomeUnknownReloadedMessage, '처리 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요');
      expect(documentActionErrorMessage(fx('unavailable'), action: '신분증 등록'),
          '신분증 등록 결과를 확인하지 못했어요 · 화면에서 상태를 확인해 주세요');
      for (final f in [
        'lib/services/confirmed_reassignment_service.dart',
        'lib/screens/super_admin/all_users_screen.dart',
      ]) {
        expect(File(f).readAsStringSync().contains('목록을 다시 불러왔으니'), isFalse, reason: f);
      }
    });
    test("이체 완료 처리: 결과 모름은 '하지 못했어요'로 접지 않는다 · 알려진 거절은 기존 사유", () {
      final act = _src('payroll_payment_dashboard_actions.dart');
      expect(act.contains('if (e is FirebaseFunctionsException && actionOutcomeUnknown(e)) {\n'
          '          ToastHelper.showWarning(transferMarkOutcomeUnknownMessage);'), isTrue);
      expect(act.contains('if (cause is FirebaseFunctionsException && actionOutcomeUnknown(cause)) {\n'
          '            ToastHelper.showWarning(transferBatchOutcomeUnknownMessage);'), isTrue);
      expect(actionOutcomeUnknown(fx('deadline-exceeded')), isTrue);
      expect(actionOutcomeUnknown(fx('permission-denied')), isFalse);
      expect(adminActionErrorMessage(FirebaseFunctionsException(code: 'permission-denied', message: '급여 관리 권한이 없습니다.'),
          fallback: transferMarkFailedMessage), '급여 관리 권한이 없습니다.');
    });
    test("내 지원 조회 실패 토스트 주어 = 화면 이름 '내 지원'", () {
      final s = File('lib/screens/user/tabs/user_job_tab.dart').readAsStringSync();
      expect(s.contains("ApiErrorCopy.title(err, subject: '내 지원')"), isTrue);
      expect(s.contains("subject: '내 지원 내역'"), isFalse);
    });
  });
}
