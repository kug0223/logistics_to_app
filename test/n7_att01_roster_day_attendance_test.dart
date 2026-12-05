// [N7 · D296-ATT-01] 관리자 근무 현황(AttendanceStatusDialog) — 명단 행 ↔ 근태 = (applicationId, KST 근무일).
//   DEV 실측: 장기 P4(매일 같은 applicationId)의 어제(11/30) 자동 노쇼가 오늘(12/01) 행 '노쇼'로 보였고,
//   처리완료 탭 노쇼취소가 어제 근태를 취소했다. 원인: 조회 창을 전날 0시부터 넓히고 applicationId 하나로 접었다.
//   이 파일: 고르기 규칙(동작) + 화면이 그 규칙을 쓰고 장기 id 를 근태 조회 전에 정하는지(원문).
//   칩이 행 선택을 무시하는 UX 는 범위 밖(보고서 후보).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/screens/business_admin/dialogs/attendance_day_select.dart';
import 'package:ALfit/utils/format_helper.dart';

// KST 자정 instant(서버 저장 꼴) — 12-01 KST = 11-30T15:00Z
DateTime _kstMidnight(int y, int m, int d) => DateTime.utc(y, m, d).subtract(const Duration(hours: 9));

AttendanceModel _att(String appId, DateTime workDate, String status, {String? id}) => AttendanceModel(
      id: id ?? '${appId}_${FormatHelper.toKstDateKey(workDate)}',
      applicationId: appId,
      userId: 'u-$appId',
      businessId: 'biz1',
      businessName: 'QA',
      workDate: workDate,
      workType: 'QA',
      status: status,
      createdAt: workDate,
    );

void main() {
  final today = FormatHelper.toKstDate(_kstMidnight(2026, 12, 1)); // 화면의 _kstDay 꼴(UTC 자정 키)
  final d1201 = _kstMidnight(2026, 12, 1);
  final d1130 = _kstMidnight(2026, 11, 30);
  final d1129 = _kstMidnight(2026, 11, 29);

  Map<String, AttendanceModel> pick(List<AttendanceModel> atts, {Set<String> longIds = const {'L'}}) =>
      selectRosterDayAttendance(
        attendances: atts,
        rosterAppIds: {'L', 'S', 'N'},
        multiDayAppIds: longIds,
        kstDay: today,
      );

  group('ATT-D 고르기 규칙', () {
    test('ATT-D1 장기 · 어제 NO_SHOW + 오늘 근태 없음 → 오늘 행 근태 없음(어제 노쇼를 오늘로 보지 않음)', () {
      final m = pick([_att('L', d1130, AttendanceModel.statusNoShow)]);
      expect(m.containsKey('L'), isFalse);
    });

    test('ATT-D2 장기 · 어제 NO_SHOW + 오늘 출근 → 오늘 근태(조회 순서를 뒤집어도 같다)', () {
      final y = _att('L', d1130, AttendanceModel.statusNoShow);
      final t = _att('L', d1201, AttendanceModel.statusPresent);
      for (final order in [
        [y, t],
        [t, y],
      ]) {
        final m = pick(order);
        expect(m['L']?.id, t.id);
        expect(m['L']?.status, AttendanceModel.statusPresent);
      }
    });

    test('ATT-D3 단기 야간 · 전날 근태만 있음 → 그 근태를 쓴다(기존 야간 포함 유지)', () {
      final n = _att('N', d1130, AttendanceModel.statusPresent);
      final m = pick([n]);
      expect(m['N']?.id, n.id);
    });

    test('ATT-D4 단기 · 오늘 근태와 전날 근태가 함께 오면 오늘 것이 이긴다(순서 무관)', () {
      final y = _att('S', d1130, AttendanceModel.statusNoShow, id: 'S-y');
      final t = _att('S', d1201, AttendanceModel.statusPresent, id: 'S-t');
      expect(pick([y, t])['S']?.id, 'S-t');
      expect(pick([t, y])['S']?.id, 'S-t');
    });

    test('ATT-D5 명단 밖 지원서 · 그제 근태는 버린다', () {
      final m = pick([
        _att('X', d1201, AttendanceModel.statusPresent),
        _att('S', d1129, AttendanceModel.statusNoShow),
        _att('L', d1129, AttendanceModel.statusNoShow),
      ]);
      expect(m, isEmpty);
    });

    test('ATT-D6 장기 · 오늘 근태는 KST 날짜로 맞춘다(기기 시간대 무관한 키)', () {
      final local = _att('L', d1201.toLocal(), AttendanceModel.statusPresent);
      expect(pick([local])['L']?.id, local.id);
    });

    test('ATT-D7 장기 표시가 없으면(=단기로 분류) 전날 근태를 받아 쓴다 — 장기 id 집합이 규칙을 가른다', () {
      final y = _att('L', d1130, AttendanceModel.statusNoShow);
      expect(pick([y], longIds: const {})['L']?.id, y.id);
      expect(pick([y])['L'], isNull);
    });
  });

  group('ATT-S 화면 원문', () {
    final src = File('lib/screens/business_admin/dialogs/attendance_status_dialog.dart').readAsStringSync();
    test('ATT-S1 근태 조회는 고르기 규칙으로 돌려준다 · appId 하나로 접는 쓰기 0', () {
      final a = src.indexOf('Future<Map<String, AttendanceModel>> _getAttendanceRecords(');
      final b = src.indexOf('Future<Map<String, BusinessWorkTypeModel>> _getWorkTypeInfo', a);
      final body = src.substring(a, b);
      expect(body, contains('return selectRosterDayAttendance('));
      expect(body, contains('multiDayAppIds: _multiDayAppIds,'));
      expect(body, contains('kstDay: _kstDay,'));
      expect(body.contains('attendanceMap[attendance.applicationId] = attendance;'), isFalse);
      // 전날 야간 포함 창은 그대로
      expect(body, contains('final queryRangeStart = dateStart.subtract(const Duration(days: 1));'));
    });

    test('ATT-S2 장기 id 집합은 근태 조회(2단계) 전에 정한다', () {
      final set = src.indexOf('_multiDayAppIds = {for (final a in confirmedWorkers) if (a.isLongTermApplication) a.id};');
      // [U304b perf1 · L1] 근태 **원천**은 1라운드에서 출발하고, 이 명단 행 ↔ 근태 **고르기**만 명단 뒤에 한다 —
      //   계약(장기 id 집합을 근태 고르기 전에 정한다)은 고르기 호출 위치로 고정한다.
      final step2 = src.indexOf('attRawFuture.then((raw) => _selectAttendanceRecords(raw, appIds))');
      expect(set, greaterThan(-1));
      expect(step2, greaterThan(set));
    });
  });
}
