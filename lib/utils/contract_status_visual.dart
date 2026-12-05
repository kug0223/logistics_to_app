// 계약 상태 배지 색 — 계약 관리 화면과 지난 계약 화면군이 같은 색 한 벌을 쓰게 하는 입구.
//
//   색은 표시 공통 표(lib/presentation/status_tables.dart `StatusPresentations.contract`)에서 온다.
//   두 대기 상태는 행동 주체가 달라 색이 다르다 — 사업주 차례는 warning(관리자 할 일),
//   근무자 차례는 brand(진행 · 대표 12-04 J36). 관리자가 목록을 훑으며 '누가 움직여야 하는가'를 먼저 가리기 때문이다.
import 'package:flutter/material.dart';

import '../models/core/employment_contract_model.dart';
import '../presentation/presentation.dart';

/// 계약 상태 배지의 전경·배경 한 벌.
typedef ContractStatusColors = ({Color fg, Color bg});

extension ContractStatusVisual on ContractStatus {
  /// 이 상태를 표현하는 색. **모든 화면이 이 값을 쓴다.**
  ContractStatusColors get badgeColors {
    final c = StatusPresentations.ofContract(this).colors;
    return (fg: c.fg, bg: c.bg);
  }
}

/// 문자열 상태값(`'pending_worker'` 등)에서 같은 색을 얻는다 — 지난 계약 화면군은 요약 문서의 문자열을 들고 있다.
ContractStatusColors contractStatusColorsOf(String? rawStatus) {
  final p = StatusPresentations.ofContractRaw(rawStatus);
  // 판정 대기 J32(구조 시험 규칙 밖 · 표식 아님) — 모르는 값은 무효와 같은 중립색 유지(표는 '확인 필요' check · A7_design §5-27)
  final c = p.known ? p.colors : StatusTone.neutral.colors;
  return (fg: c.fg, bg: c.bg);
}
