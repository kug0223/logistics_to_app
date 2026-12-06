// [12-06 표시 결함 A·B·E·F·2] 사실이 틀리게 보이던 표시 — 공통 판정 + 되돌림 방지.
//   DFG-A1 인정 근무시간 = 급여 계산 실근무(휴게 제외) · 계산 전 null
//   DFG-A2 근로자 출퇴근 화면은 최상위 workHours 를 '근무 시간'으로 부르지 않는다
//   DFG-B  근무 탭: 퇴근 기록 없이 종료 지남 → '근무 중'이 아니라 근태 표 '퇴근 미확인'(공통 종료 판정)
//   DFG-E1 근로자 맥락 이름 공통 판정(계약 미완료 · 초대 거절 · 다른 업무로 확정됨)
//   DFG-E2 내 지원 · 공고 상세 두 화면이 같은 판정을 지난다
//   DFG-F  공고 상세 근무일 = KST 달력일 · 퇴사/이체/요청 날짜 = Kst.format
import 'dart:io';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/presentation/presentation.dart';
import 'package:flutter_test/flutter_test.dart';

final _day = DateTime.utc(2026, 12, 6, 15); // KST 2026-12-07 00:00

AttendanceModel _att({String wageStatus = AttendanceModel.wagePending, WageDetailModel? wd}) => AttendanceModel(
      id: 'a', applicationId: 'app', userId: 'u', businessId: 'b', businessName: 'B',
      workDate: _day, workType: '일반', status: 'present', wageStatus: wageStatus,
      checkInAt: _day, checkOutAt: _day.add(const Duration(hours: 9)), workHours: 9.0,
      wageDetail: wd, createdAt: _day,
    );

ApplicationModel _app(String status, {DateTime? invitedAt, String endTime = '18:00'}) => ApplicationModel(
      id: 'APP', uid: 'W', toId: 'TO', slotId: 'S', businessId: 'BIZ', businessName: 'B', toTitle: 'T',
      selectedWorkType: '일반', wdId: 'wd1', startTime: '09:00', endTime: endTime, wage: 12000,
      wageType: 'hourly', status: status, workDate: _day, appliedAt: _day, invitedAt: invitedAt,
    );

String _src(String p) => File(p).readAsStringSync();

void main() {
  test('DFG-A1 인정 근무시간', () {
    expect(_att().recognizedWorkMinutes, isNull, reason: '계산 전 — 휴게 미반영 값을 근무시간이라 하지 않는다');
    final wd = WageDetailModel(wageType: 'hourly', baseWage: 10320, actualMinutes: 540, breakMinutes: 60, workMinutes: 480);
    expect(_att(wageStatus: AttendanceModel.wageCalculated, wd: wd).recognizedWorkMinutes, 480);
    expect(_att(wageStatus: AttendanceModel.wagePending, wd: wd).recognizedWorkMinutes, isNull);
  });

  test('DFG-A2 출퇴근 화면 문구', () {
    final s = _src('lib/screens/user/attendance_check_screen_view.dart');
    expect(s.contains("'근무 시간: \${attendance.workHours"), isFalse);
    expect(s.contains('attendance.recognizedWorkMinutes'), isTrue);
    expect(s.contains('(휴게 포함)'), isTrue);
  });

  test('DFG-B 근무 탭 퇴근 미확인', () {
    final t = _src('lib/screens/business_admin/workforce_management/workforce_operational_view_types.dart');
    expect(t.contains('application.hasShiftEndedOn(att.workDate, AppClock.now())'), isTrue);
    expect(t.contains('AttendanceModel.statusMissedCheckout'), isTrue);
    final iMissed = t.indexOf('return _AttStatus.missedCheckout;');
    final iPresent = t.indexOf('if (att.checkInAt != null) return _AttStatus.present;');
    expect(iMissed, greaterThan(0));
    expect(iMissed, lessThan(iPresent), reason: '근무 중 판정보다 먼저');
    final s = _src('lib/screens/business_admin/workforce_management/workforce_operational_view_sections.dart');
    expect(s.contains('return table(AttendanceModel.statusMissedCheckout);'), isTrue);
    expect(StatusPresentations.ofAttendance(AttendanceModel.statusMissedCheckout).label, '퇴근 미확인');
  });

  test('DFG-E1 맥락 이름', () {
    final after = _day.add(const Duration(days: 2));
    final before = _day.subtract(const Duration(days: 1));
    expect(StatusPresentations.workerApplicationContext(_app(AppStatus.contractPending), after)?.label, '계약 미완료');
    expect(StatusPresentations.workerApplicationContext(_app(AppStatus.contractPending), before), isNull);
    expect(StatusPresentations.workerApplicationContext(_app(AppStatus.rejected, invitedAt: before), after)?.label, '초대 거절');
    expect(StatusPresentations.workerApplicationContext(_app(AppStatus.rejected), after), isNull);
    expect(StatusPresentations.ofWorkerApplication(_app(AppStatus.rejected), after).label,
        StatusPresentations.ofApplication(AppStatus.rejected, audience: StatusAudience.worker).label);
  });

  test('DFG-E2 두 화면 같은 판정', () {
    expect(_src('lib/screens/user/my_applications_screen_status.dart').contains('StatusPresentations.ofWorkerApplication(app, _now())'), isTrue);
    final j = _src('lib/screens/common/job_posting_my_application.dart');
    expect(j.contains('StatusPresentations.workerApplicationContext(app, AppClock.now())'), isTrue);
  });

  test('DFG-F 날짜 KST', () {
    final j = _src('lib/screens/common/job_posting_my_application.dart');
    expect(j.contains('final dt = FormatHelper.toKstDate(app.workDate);'), isTrue);
    final pat = RegExp(r"DateFormat\('[^']*'\)\.format\((app\.|item\.application\.|request\.|req\.)");
    for (final p in [
      'lib/screens/user/my_applications_screen_status.dart',
      'lib/widgets/dialogs/long_term_work_management_dialog.dart',
      'lib/screens/business_admin/dialogs/resign_request_management_dialog.dart',
      'lib/screens/business_admin/dialogs/schedule_request_management_dialog.dart',
      'lib/screens/user/dialogs/my_requests_dialog.dart',
    ]) {
      expect(pat.hasMatch(_src(p)), isFalse, reason: '$p — 저장된 시각은 Kst.format 으로');
    }
    expect(_src('lib/widgets/dialogs/wage/wage_detail_dialog_sections.dart').contains('transferDate.month'), isFalse);
  });
}
