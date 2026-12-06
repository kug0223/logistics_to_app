// [U7 · 판정302 §3 · 12-05] 퇴근 위치 확인 오류가 '출근 위치 오류 · 출근해주세요'로 나오던 것.
//   GPS·비콘 검증 함수는 출근·퇴근이 함께 쓴다 → 문구는 checkOut 인자로 정한다.
//   LOC-01 검증 함수 안 고정 '출근' 문구 0 · punch 로 만든다
//   LOC-02 퇴근 경로 4 호출 = checkOut: true · 출근 경로 4 호출 = 인자 없음(출근)
//   LOC-03 퇴근 경로 수동 방식 제목도 출근 고정 아님
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final s = File('lib/screens/user/attendance_check_screen_actions.dart').readAsStringSync();

  String fnBody(String sig) {
    final i = s.indexOf(sig);
    expect(i, greaterThan(-1), reason: sig);
    return s.substring(i, s.indexOf('\n  }\n', i));
  }

  test('LOC-01 검증 함수 문구는 출근/퇴근 맥락', () {
    for (final sig in [
      'Future<(bool, double?, double?)?> _verifyByGPS(',
      'Future<(bool, double?, double?)> _verifyByBeacon(',
    ]) {
      final b = fnBody(sig);
      expect(b.contains("bool checkOut = false,"), isTrue, reason: sig);
      expect(b.contains("final punch = checkOut ? '퇴근' : '출근';"), isTrue, reason: sig);
      expect(b.contains('출근 위치 오류'), isFalse, reason: sig);
      expect(b.contains('에서 출근해주세요'), isFalse, reason: sig);
      expect(b.contains('비콘 출근 시'), isFalse, reason: sig);
    }
    expect(s.contains(r"title: '$punch 위치 오류',"), isTrue);
  });

  test('LOC-02 퇴근 경로만 checkOut: true', () {
    final out = s.substring(s.indexOf('/// 퇴근 체크'));
    final inn = s.substring(0, s.indexOf('/// 퇴근 체크'));
    final outCalls = RegExp(r'_verifyBy(GPS|Beacon)\(business[^)]*\)').allMatches(out).map((m) => m[0]!).toList();
    expect(outCalls.length, 4);
    expect(outCalls.every((c) => c.contains('checkOut: true')), isTrue, reason: outCalls.join(' | '));
    final inCalls = RegExp(r'await _verifyBy(GPS|Beacon)\(business[^)]*\)').allMatches(inn).map((m) => m[0]!).toList();
    expect(inCalls.length, 4);
    expect(inCalls.any((c) => c.contains('checkOut')), isFalse);
  });

  test('LOC-03 퇴근 경로 수동 방식 제목', () {
    final out = s.substring(s.indexOf('/// 퇴근 체크'));
    expect(out.contains("title: '수동 출근 방식'"), isFalse);
    expect(out.contains("title: '수동 출퇴근 방식'"), isTrue);
  });
}
