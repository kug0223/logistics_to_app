// [Q27 · 판정302 §3 · 12-05] 관리자 — 보낸 계약의 근로자 서명 대기를 찾을 곳.
//   홈 할 일은 '계약 미발송'만 있고 미발송 탭이 비면 '모두 발송' 으로 끝났다 → 서명 대기 위치가 보이지 않았다.
//   CPW-01 미발송 빈 상태(검색 아님)가 '근무자 대기' 를 말하고 그 탭(2 = pendingWorker)으로 잇는다 · 검색 결과 없음에는 버튼 0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CPW-01 미발송 빈 상태 → 근무자 대기 탭', () {
    final s = File('lib/screens/business_admin/admin_contract_management_screen.dart').readAsStringSync();
    expect(s.contains("static const _tabLabels = ['전체', '미발송', '근무자 대기', '완료', '무효'];"), isTrue);
    expect(s.contains('ContractStatus.pendingWorker, // 2: 근무자 대기'), isTrue);
    expect(s.contains('static const _kWorkerPendingTab = 2;'), isTrue);
    final i = s.lastIndexOf("'미발송 계약서 없음',"); // 주석 속 같은 말이 앞에 있다 — 빈 상태 제목 줄
    expect(i, greaterThan(-1));
    final seg = s.substring(i, s.indexOf('      );', i));
    expect(seg.contains(r"근로자 서명 진행은 \'근무자 대기\'에서 확인해요"), isTrue);
    expect(seg.contains('onPressed: () => _tabCtrl.animateTo(_kWorkerPendingTab)'), isTrue);
    expect(seg.contains('action: isSearching\n            ? null'), isTrue);
  });
}
