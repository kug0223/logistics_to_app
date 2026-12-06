// [12-06 FSM 실기기 확인 1 · records/reports/FSM_device_check_1.md] 기기에서 나온 결함 교정.
//   FD-1 D1 장기 지원 시트 — 고를 시작일 0일이면 달력 대신 안내 · focusedDay 는 늘 [firstDay, lastDay] 안(빨간 화면 0)
//   FD-2 O1 내 지원 — 다시 보일 때 캐시 세대가 바뀌었으면 다시 읽기(일자리 탭과 같은 TabRevisitWatch)
//   FD-3 O3 급여 마감 확인창 — '마감 후 취소 불가' 단정 0 · 마감 취소를 막는 서버 조건 = 이체 완료 + 중간정산 승인 잠금(소급 C4)
//   FD-4 O4 만료 처리 로그 — 실제 만료 건이 있을 때만
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('FD-1 D1 시작일 0일 공고', () {
    final s = _read('lib/widgets/dialogs/apply/longterm_apply_sheet.dart');
    expect(s, contains('focusedDay: _clampedFocusedDay,'));
    expect(s, isNot(contains('focusedDay: _focusedDay ?? _selectableStartDate,')));
    final g = s.substring(s.indexOf('DateTime get _clampedFocusedDay {'));
    expect(g.substring(0, 300), contains('if (f.isAfter(_calendarLastDay)) return _calendarLastDay;'));
    expect(g.substring(0, 300), contains('if (f.isBefore(_calendarFirstDay)) return _calendarFirstDay;'));
    final c = s.substring(s.indexOf('Widget _buildCalendar(BuildContext context) {'));
    expect(c.indexOf('if (!hasSelectableStartDay) {'), lessThan(c.indexOf('TableCalendar(')));
    expect(s, contains('return !_selectableStartDate.isAfter(FormatHelper.toKstDate(last));'));
  });

  test('FD-2 O1 내 지원 다시 보일 때', () {
    final s = _read('lib/screens/user/my_applications_screen.dart');
    expect(s, contains('late final TabRevisitWatch _revisit = TabRevisitWatch(onRevisit: _onRevisit);'));
    expect(s, contains('_revisit.attach();'));
    expect(s, contains('_revisit.updateFrom(context);'));
    expect(s, contains('_revisit.dispose();'));
    expect(s, contains('if (_firestoreService.myApplicationsGenerationOf(uid) != _appsRevAtLoad) unawaited(_loadApplications());'));
    expect(s, contains('_appsRevAtLoad = _firestoreService.myApplicationsGenerationOf(uid);'));
    // [소급 C5] 실패한 읽기는 세대를 소비하지 않는다 → 다음 재방문에 다시 시도.
    expect(s, contains('final revBeforeLoad = _appsRevAtLoad;'));
    final c = s.substring(s.indexOf("debugPrint('❌ 지원 내역 로드 실패: \$e');"));
    expect(c.substring(0, 120), contains('_appsRevAtLoad = revBeforeLoad;'));
  });

  test('FD-3 O3 마감 확인창', () {
    final s = _read('lib/screens/business_admin/dialogs/wage_confirm_dialog_actions.dart');
    expect(s, isNot(contains('마감 후에는 급여 취소가 불가합니다.')));
    expect(s, contains('이체·중간정산 승인 전에는 마감 취소로 되돌릴 수 있어요.'));
    final f = _read('functions/src/wage/wage_finalize.ts');
    expect(f, contains('if (data.wageStatus === "transferred") return "transferred" as const;'));
    expect(f, contains('if (data.activeInterimSettlementId) return "settlementLocked" as const;'), reason: '중간정산 잠금도 마감 취소를 막는다');
  });

  test('FD-4 O4 만료 로그', () {
    final s = _read('lib/services/firestore_service.dart');
    expect(s, contains("if (n > 0) debugPrint('✅ 만료 PENDING 지원서 자동 취소 (CF) \$n건');"));
  });
}
