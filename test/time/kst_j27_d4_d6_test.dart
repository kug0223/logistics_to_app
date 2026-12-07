// [R6 J27 D4·D6 · 2026-12-04] 급여 월 질의(D4)와 공고 공개/마감 입력→저장 epoch(D6)를 KST 로.
//   tools/time/run_tz_matrix.sh test/time/kst_j27_d4_d6_test.dart 로 KST/UTC0/UTC−8/UTC+13 네 시간대에서 같은 답을 본다.
//   입력 종류: 시각 → Kst.dayOf · 달력 선택(성분) → Kst.dayOfCivil · 저장 날짜 → Kst.startOf/at.
import 'dart:io';

import 'package:ALfit/time/time.dart';
import 'package:flutter_test/flutter_test.dart';

String _src(String p) => File(p).readAsStringSync();

void main() {
  group('[R6 J27 D4] 급여 월 범위 = Kst.monthRangeOf(반열린)', () {
    test('월 첫날·말일·연말 경계(기기 시간대 무관)', () {
      final jan = Kst.monthRangeOf(2026, 1);
      expect(jan.start, DateTime.utc(2025, 12, 31, 15));
      expect(jan.end, DateTime.utc(2026, 1, 31, 15));
      final dec = Kst.monthRangeOf(2026, 12);
      expect(dec.start, DateTime.utc(2026, 11, 30, 15));
      expect(dec.end, DateTime.utc(2026, 12, 31, 15), reason: '다음 해 1월 1일 KST 00:00');
      // KST 1/31 23:59 는 1월 · 2/1 00:00 은 2월(반열린).
      final lastMinute = DateTime.utc(2026, 1, 31, 14, 59);
      expect(!lastMinute.isBefore(jan.start) && lastMinute.isBefore(jan.end), isTrue);
      expect(jan.end.isBefore(jan.end), isFalse);
    });

    test('서비스는 local 생성자 대신 monthRangeOf · 시작점도 KST', () {
      final s = _src('lib/services/payroll_payment_service.dart');
      expect(s, contains('Kst.monthRangeOf(year, month)'));
      expect(s, isNot(contains('DateTime(year, month, 1)')));
      expect(s, isNot(contains('DateTime(year, month + 1, 1)')));
      expect(s, contains('Kst.midnightOf(2020, 1, 1)'));
      expect(s, isNot(contains('judgment-pending: J27')));
    });
  });

  group('[R6 J27 D6] 공개·마감 입력 → 저장 epoch', () {
    test('달력 선택(성분) + KST 벽시계 → 같은 epoch(기기 시간대 무관)', () {
      final picked = DateTime(2026, 9, 28); // 기기 local 자정 — 성분만 의미 있음
      expect(Kst.atMinutes(Kst.dayOfCivil(picked), 18 * 60), DateTime.utc(2026, 9, 28, 9));
      final pickedUtcKey = DateTime.utc(2026, 9, 28);
      expect(Kst.at(Kst.dayOfCivil(pickedUtcKey), '10:00')!.subtract(const Duration(hours: 2)),
          DateTime.utc(2026, 9, 27, 23), reason: 'KST 9/28 10:00 − 마감 2시간');
    });

    test('공개 시각 = 근무일(저장 시각/키) − N일의 KST 벽시계 · 자정·연초 경계', () {
      final storedWorkDay = Kst.startOf(DateTime.utc(2027, 1, 1)); // 저장 DATE_ONLY(KST 자정)
      final at = Kst.at(Kst.dayOf(storedWorkDay).subtract(const Duration(days: 1)), '00:00')!;
      expect(at, DateTime.utc(2026, 12, 30, 15), reason: 'KST 2026-12-31 00:00');
      final key = DateTime.utc(2027, 1, 1);
      expect(Kst.at(Kst.dayOf(key).subtract(const Duration(days: 1)), '14:00'), DateTime.utc(2026, 12, 31, 5));
      expect(Kst.at(key, '24:00'), isNull, reason: '형식 밖은 null(미리보기 생략 · 저장 거절)');
    });

    test('네 화면이 공통 장치를 쓰고 기기 local 생성자를 쓰지 않는다', () {
      const b = 'lib/screens/business_admin/to_management/';
      final edit = _src('${b}edit_to_screen.dart');
      expect(edit, contains('Kst.at(targetDay, _publishTime)'));
      expect(edit, contains('Kst.dayOf(refDate).subtract(Duration(days: _publishDaysBefore))'));
      final create = _src('${b}create_to_screen.dart');
      // [INV1 G10] 마감은 SlotDeadline 한 곳 — 달력 키 성분(Kst.dayOfCivil) + 엄격 파싱 분.
      expect(create, contains('SlotDeadline.hoursBeforeStart(Kst.dayOfCivil(date), startMin, _hoursBeforeStart)'));
      expect(create, contains('_selectedDates.map(Kst.dayOfCivil).toList()'));
      final pub = _src('${b}widgets/to_publish_section.dart');
      expect(pub, contains('Kst.at(Kst.dayOf(workDate).subtract(Duration(days: publishDaysBefore)), publishTime)'));
      expect(pub, contains("Kst.format(publishAt, _publishPattern, 'ko_KR')"));
      final dl = _src('${b}widgets/to_deadline_section.dart');
      expect(dl, contains('Kst.atMinutes(Kst.dayOfCivil(pickedDate), pickedTime.hour * 60 + pickedTime.minute)'));
      expect(dl, contains('TimeOfDay.fromDateTime(Kst.wall(fixedDeadline!))'));
      for (final s in [edit, create, pub, dl]) {
        expect(s, isNot(contains('judgment-pending: J27 공개')));
        expect(s, isNot(contains('judgment-pending: J27 선택 날짜 마감')));
        expect(s, isNot(contains('judgment-pending: J27 고정 마감')));
      }
    });
  });
}
