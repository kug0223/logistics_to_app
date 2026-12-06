// [12-06 C2] 홈 추천 날짜칩 겹침 — 서버 확정 판정과 같은 공용 식(전날 야간·다음 날 새벽 포함).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/screens/user/home_recommend_overlap.dart';
import 'package:ALfit/time/time.dart';

ApplicationModel _app(String status, DateTime day, String s, String e) => ApplicationModel(
      id: 'a_${day.day}_$s',
      toId: 't',
      uid: 'u',
      businessId: 'b',
      businessName: 'B',
      toTitle: 'T',
      selectedWorkType: 'W',
      wage: 10000,
      workDate: Kst.startOf(day),
      startTime: s,
      endTime: e,
      status: status,
      appliedAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  final d = Kst.startOf(DateTime.utc(2026, 12, 9, 3)); // 근무일 D

  test('HRO-1 같은 날 밤샘 확정(22~06) ↔ 후보 23~02 = 겹침(예전 식은 놓침)', () {
    final near = HomeRecommendOverlap.confirmedNear([_app('CONFIRMED', d, '22:00', '06:00')], d);
    expect(HomeRecommendOverlap.clashes(d, near, '23:00', '02:00'), isTrue);
  });

  test('HRO-2 전날 밤샘 확정(22~06) ↔ 당일 새벽 후보 05~09 = 겹침 · 06~09 = 안 겹침(반열림)', () {
    final near = HomeRecommendOverlap.confirmedNear(
        [_app('CONFIRMED', Kst.addDays(d, -1), '22:00', '06:00')], d);
    expect(near, hasLength(1));
    expect(HomeRecommendOverlap.clashes(d, near, '05:00', '09:00'), isTrue);
    expect(HomeRecommendOverlap.clashes(d, near, '06:00', '09:00'), isFalse);
  });

  test('HRO-3 다음 날 새벽 확정(01~05) ↔ 당일 밤샘 후보 22~03 = 겹침', () {
    final near = HomeRecommendOverlap.confirmedNear(
        [_app('CONFIRMED', Kst.addDays(d, 1), '01:00', '05:00')], d);
    expect(HomeRecommendOverlap.clashes(d, near, '22:00', '03:00'), isTrue);
  });

  test('HRO-4 대기·취소는 보지 않고 ±2일은 범위 밖 · 같은 날 낮 시간 비겹침', () {
    final apps = [
      _app('PENDING', d, '09:00', '18:00'),
      _app('CANCELED', d, '09:00', '18:00'),
      _app('CONFIRMED', Kst.addDays(d, 2), '00:00', '12:00'),
      _app('CONTRACT_PENDING', d, '09:00', '12:00'),
    ];
    final near = HomeRecommendOverlap.confirmedNear(apps, d);
    expect(near, hasLength(1));
    expect(HomeRecommendOverlap.clashes(d, near, '13:00', '18:00'), isFalse);
    expect(HomeRecommendOverlap.clashes(d, near, '11:00', '13:00'), isTrue);
  });

  test('HRO-5 구조: 추천 화면은 자체 HH:MM 분 변환·겹침 식을 두지 않는다', () {
    final src = File('lib/screens/user/user_home_recommend.dart').readAsStringSync();
    expect(src.contains('HomeRecommendOverlap.clashes'), isTrue);
    expect(RegExp(r"int toMins?\(String").hasMatch(src), isFalse);
  });
}
