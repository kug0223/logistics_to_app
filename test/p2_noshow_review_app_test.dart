// [P2-귀책 · 판정302 §2-2 · 12-05] 출근 확인 필요(NO_SHOW_REVIEW) — 앱 쪽 포함표 시험.
//
//   P2A-1 표시표: '출근 확인 필요' · 아는 값(모름 '근태 확인 필요'로 접지 않음) · 노쇼/미출근 문구 아님
//   P2A-2 예상 수입 제외 · 근로자 지급 라벨이 '지급 예정'이 아님
//   P2A-3 관리자 처리 대상(requiresReviewNow) · 정산 완료로 보지 않음
//   P2A-4 관리자 명단/근무 탭 — 노쇼·미출근으로 접지 않고 처리 입구를 연다(소스)

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/utils/attendance_review_helper.dart';
import 'package:ALfit/utils/calendar_helper.dart';
import 'package:ALfit/utils/worker_wage_status.dart';

final _day = DateTime(2026, 12, 4);

AttendanceModel _att(String status, {String wageStatus = AttendanceModel.wagePending}) => AttendanceModel(
      id: 'a',
      applicationId: 'app',
      userId: 'u',
      businessId: 'b',
      businessName: 'B',
      workDate: _day,
      workType: 'x',
      status: status,
      wageStatus: wageStatus,
      createdAt: _day,
    );

void main() {
  test('P2A-1 표시표 — 출근 확인 필요 · 아는 값', () {
    expect(AttendanceModel.knownStatuses.contains(AttendanceModel.statusNoShowReview), isTrue);
    expect(AttendanceModel.displayStatusOfRaw('NO_SHOW_REVIEW'), 'NO_SHOW_REVIEW');
    final p = StatusPresentations.ofAttendance('NO_SHOW_REVIEW');
    expect(p.label, '출근 확인 필요');
    expect(p.label.contains('노쇼'), isFalse);
    expect(_att('NO_SHOW_REVIEW').statusLabel, '출근 확인 필요');
    expect(_att('NO_SHOW_REVIEW').isNoShow, isFalse);
    expect(_att('NO_SHOW_REVIEW').isNoShowReview, isTrue);
  });

  test('P2A-2 예상 수입 제외 · 지급 예정 라벨 아님', () {
    final a = _att('NO_SHOW_REVIEW');
    expect(CalendarHelper.isNonEarning(a), isTrue);
    final w = WorkerWageStatus.of(a);
    expect(w?.label, '출근 확인 필요');
    expect(WorkerWageStatus.showsDueDate(a), isFalse);
  });

  test('P2A-3 관리자 처리 대상 · 정산 완료 아님', () {
    final a = _att('NO_SHOW_REVIEW');
    expect(AttendanceReviewHelper.isSettled(a), isFalse);
    expect(
        AttendanceReviewHelper.requiresReviewNow(
            now: DateTime(2026, 12, 5, 9), workDate: _day, scheduledStart: '09:00', scheduledEnd: '18:00', attendance: a),
        isTrue);
  });

  test('P2A-4 관리자 명단 · 근무 탭 배선', () {
    final dlg = File('lib/screens/business_admin/dialogs/attendance_status_dialog.dart').readAsStringSync();
    final i = dlg.indexOf('if (attendance?.status == AttendanceModel.statusNoShowReview) {');
    expect(i, greaterThan(0));
    expect(dlg.indexOf("'status': 'pending',", i), greaterThan(i), reason: '처리 입구(출근 입력·노쇼 지정) 그대로');
    final types = File('lib/screens/business_admin/workforce_management/workforce_operational_view_types.dart').readAsStringSync();
    expect(types.contains('if (att.status == AttendanceModel.statusNoShowReview) return _AttStatus.review;'), isTrue);
    final sec = File('lib/screens/business_admin/workforce_management/workforce_operational_view_sections.dart').readAsStringSync();
    expect(sec.contains('return table(AttendanceModel.statusNoShowReview);'), isTrue);
  });
}
