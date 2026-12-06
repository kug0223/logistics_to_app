// [12-06 N3 · 실기기2] 근로자 홈 '내 지원 현황' 최근 행의 상태 이름 = 내 지원 목록과 같은 근로자 표.
//   예전 홈은 `isConfirmed ? '확정' : isPending ? '대기' : '기타'` 로 자체 3분기 — 취소된 지원이 '기타'로 보였다.
//   상태를 bool 변수에 담은 뒤 삼항으로 이름을 정하는 꼴은 표시 가드(presentation_scan)의 status_branch 가 못 잡으므로
//   이 화면은 여기서 고정한다.
//
//   HRS-1 홈 최근 행이 StatusPresentations.ofWorkerApplication 을 쓰고 자체 '기타'·3분기가 없다.
//   HRS-2 표 자체: 취소 = '취소' · 거절 = '지원 종료' · 계약 대기 = '계약 진행 중' — 내 지원 목록과 같은 함수의 결과.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/presentation/status_tables.dart';

ApplicationModel _app(String status) => ApplicationModel(
      id: 'a',
      uid: 'w',
      toId: 't',
      businessId: 'b',
      businessName: '사업장',
      toTitle: '공고',
      selectedWorkType: '피킹',
      startTime: '09:00',
      endTime: '18:00',
      wage: 12000,
      wageType: 'hourly',
      status: status,
      workDate: DateTime.utc(2026, 12, 20),
      appliedAt: DateTime.utc(2026, 12, 1),
    );

void main() {
  test('HRS-1 홈 최근 행은 근로자 표를 쓴다', () {
    final src = File('lib/screens/user/user_home_hero.dart').readAsStringSync();
    expect(src.contains('StatusPresentations.ofWorkerApplication(app,'), isTrue);
    expect(src.contains(": '기타'"), isFalse);
    expect(src.contains("isConfirmed ? '확정'"), isFalse);
  });

  test('HRS-2 근로자 표 — 취소·거절·계약 대기 이름', () {
    final now = DateTime.utc(2026, 12, 6);
    expect(StatusPresentations.ofWorkerApplication(_app(AppStatus.canceled), now).short, '취소');
    expect(StatusPresentations.ofWorkerApplication(_app(AppStatus.rejected), now).short, '지원 종료');
    expect(StatusPresentations.ofWorkerApplication(_app(AppStatus.contractPending), now).short, '계약 진행 중');
    expect(StatusPresentations.ofWorkerApplication(_app(AppStatus.pending), now).short, '대기');
    expect(StatusPresentations.ofWorkerApplication(_app(AppStatus.confirmed), now).short, '확정');
  });

  test('HRS-3 홈 지원 현황 세 칸은 서로 겹쳐 세지 않는다(확정 = CONFIRMED 만 · 계약 대기는 옆 칸)', () {
    // [12-06 실기기3] 예전 확정 칸이 confirmedStatuses(계약 대기 포함)를 세서 계약 대기가 두 칸에 들어갔다(확정 5 · 계약 대기 2).
    final src = File('lib/screens/user/user_home_screen.dart').readAsStringSync();
    expect(src.contains('_cachedConfirmedCount = _applications.where((a) => a.status == AppStatus.confirmed).length;'), isTrue);
    expect(src.contains('_cachedConfirmedCount = _applications.where((a) => AppStatus.confirmedStatuses'), isFalse);
    expect(src.contains('_cachedContractPendingCount = _applications.where((a) => a.status == AppStatus.contractPending).length;'), isTrue);
  });
}
