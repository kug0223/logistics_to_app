// [12-07 P2 · 실기기 4차] 출퇴근 칸 이름 — 저장 시각(인정)과 실제 시각이 다르면 '실제'라고 부르지 않는다.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/presentation/attendance_punch_text.dart';

void main() {
  test('PT-1 같으면 출근 하나', () {
    final t = AttendancePunchText.of(isCheckIn: true, finalText: '01:31', finalHm: '01:31', originalHm: '01:31');
    expect(t.label, '출근');
    expect(t.value, '01:31');
  });

  test('PT-2 다르면 인정 + (실제)', () {
    final t = AttendancePunchText.of(isCheckIn: true, finalText: '02:00', finalHm: '02:00', originalHm: '01:31');
    expect(t.label, '인정 출근');
    expect(t.value, '02:00 (실제 01:31)');
    final o = AttendancePunchText.of(isCheckIn: false, finalText: '12/8 03:00', finalHm: '03:00', originalHm: '03:07');
    expect(o.label, '인정 퇴근');
    expect(o.value, '12/8 03:00 (실제 03:07)');
  });

  test('PT-3 원본 없음(옛 기록) = 단정하지 않고 출근', () {
    expect(AttendancePunchText.of(isCheckIn: true, finalText: '02:00', finalHm: '02:00').label, '출근');
  });

  test("PT-4 구조: 근로자 화면에 '실제 출근'·'실제 퇴근' 이름 직접 사용 0", () {
    for (final p in ['lib/screens/user/wage_detail_screen.dart', 'lib/screens/user/attendance_check_screen_view.dart']) {
      final code = File(p).readAsLinesSync().map((l) => l.split('//').first).join('\n');
      expect(code.contains("'실제 출근'"), isFalse, reason: p);
      expect(code.contains("'실제 퇴근'"), isFalse, reason: p);
      expect(code.contains('AttendancePunchText.of('), isTrue, reason: p);
    }
  });

  // [B9 · 12-07] 관리자 보조줄 — 같은 비교(differs)·같은 이름('실제').
  test('PT-5 differs — 초 무시 · 한쪽 없으면 false', () {
    expect(AttendancePunchText.differs(finalHm: '09:06', originalHm: '09:06:41'), isFalse);
    expect(AttendancePunchText.differs(finalHm: '09:30', originalHm: '09:06:41'), isTrue);
    expect(AttendancePunchText.differs(finalHm: '09:30'), isFalse);
    expect(AttendancePunchText.differs(originalHm: '09:06'), isFalse);
  });

  test('PT-6 actualLine — 다를 때만 · 둘 다 있으면 출퇴근 한 줄', () {
    expect(AttendancePunchText.actualLine(checkIn: '09:30', checkOut: '18:00', originalCheckIn: '09:30', originalCheckOut: '18:00'), isNull);
    expect(AttendancePunchText.actualLine(checkIn: '09:30', checkOut: '18:00', originalCheckIn: '09:06:12', originalCheckOut: '18:00'),
        '실제 출퇴근 09:06 ~ 18:00');
    expect(AttendancePunchText.actualLine(checkIn: '09:30', originalCheckIn: '09:06'), '실제 출근 09:06');
    expect(AttendancePunchText.actualLine(checkIn: '09:00', checkOut: '18:00', originalCheckOut: '18:30'), '실제 퇴근 18:30');
  });

  test('PT-7 원본 부재 = 실제 시각으로 단정하지 않는다(줄 없음)', () {
    expect(AttendancePunchText.actualLine(checkIn: '09:30', checkOut: '18:00'), isNull);
  });

  test('PT-8 인정 표기의 (실제) 값도 HH:mm', () {
    final t = AttendancePunchText.of(isCheckIn: true, finalText: '02:00', finalHm: '02:00', originalHm: '01:31:09');
    expect(t.value, '02:00 (실제 01:31)');
  });
}
