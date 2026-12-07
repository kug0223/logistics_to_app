import '../../models/core/application_model.dart' show AppStatus, ApplicationModel;
import '../../models/core/employment_contract_model.dart';

/// [12-07 P6 · DEVICE5 판정 §3] 서명 완료 계약의 **연결 근무가 취소됐는가** — 근로자 계약 목록의 보조 표시.
///
///   계약 status·'계약 완료' 배지는 그대로 둔다(서버가 completed 계약을 법적 이력으로 보존한다).
///   이 값은 법적 효력 판정이 아니라 "이 계약의 근무가 지금 어떻게 됐는가" 맥락 표시다.
///   연결 지원서를 하나라도 확인하지 못했으면 [unknown] — 정상/취소로 합성하지 않는다(표시 생략).
enum ContractWorkCancelSummary {
  /// 취소된 연결 근무 없음(또는 표시 대상 아님).
  none,

  /// 연결 근무 일부만 취소.
  partial,

  /// 연결 근무 전부 취소.
  all,

  /// 확인하지 못함 — 아무것도 표시하지 않는다.
  unknown,
}

/// 연결 지원서 한 건의 조회 결과. [failed] = 읽지 못함 · [app] null 이고 실패가 아니면 문서 없음(이것도 모름으로 본다).
typedef LinkedApplicationRead = ({ApplicationModel? app, bool failed});

/// 이 계약이 가리키는 지원서 id 전부(중복 제거 · 빈 값 제외). 순서는 처음 나온 순서.
List<String> contractLinkedApplicationIds(EmploymentContractModel c) {
  final ids = <String>{};
  void add(String id) {
    final t = id.trim();
    if (t.isNotEmpty) ids.add(t);
  }

  add(c.applicationId);
  c.applicationIds.forEach(add);
  for (final s in c.slots) {
    add(s.applicationId);
  }
  return ids.toList();
}

/// 이 지원서의 근무가 **취소**로 끝났는가.
///   퇴사·계약 해지·다른 업무로의 변경은 취소가 아니다(같은 CANCELED/AUTO_CANCELED 값을 써도 사건이 다르다).
bool isLinkedWorkCanceled(ApplicationModel a) {
  if (a.status != AppStatus.canceled && a.status != AppStatus.autoCanceled) return false;
  if (a.isExitDecided) return false;
  if (a.isReassignedAway || a.isConfirmedReassignedAway) return false;
  switch (a.cancelReason) {
    case 'RESIGNATION_EFFECTIVE':
    case 'TERMINATION_EFFECTIVE':
      return false;
  }
  return true;
}

/// 순수 계산 — 서명 완료 계약만 대상. [reads] 는 [contractLinkedApplicationIds] 의 id → 조회 결과.
///   [workerUid] 와 다른 사람의 지원서가 오면(있어서는 안 됨) 모름으로 본다.
ContractWorkCancelSummary summarizeContractWorkCancel(
  EmploymentContractModel contract,
  Map<String, LinkedApplicationRead> reads, {
  required String workerUid,
}) {
  if (contract.status != ContractStatus.completed) return ContractWorkCancelSummary.none;
  final ids = contractLinkedApplicationIds(contract);
  if (ids.isEmpty) return ContractWorkCancelSummary.unknown;
  var canceled = 0;
  for (final id in ids) {
    final r = reads[id];
    if (r == null || r.failed || r.app == null) return ContractWorkCancelSummary.unknown;
    if (r.app!.uid != workerUid) return ContractWorkCancelSummary.unknown;
    if (isLinkedWorkCanceled(r.app!)) canceled++;
  }
  if (canceled == 0) return ContractWorkCancelSummary.none;
  return canceled == ids.length ? ContractWorkCancelSummary.all : ContractWorkCancelSummary.partial;
}

/// 보조 표시 문구 — 없으면 null(표시 생략).
String? contractWorkCancelLabel(ContractWorkCancelSummary s) => switch (s) {
      ContractWorkCancelSummary.all => '근무 취소',
      ContractWorkCancelSummary.partial => '일부 근무 취소',
      ContractWorkCancelSummary.none || ContractWorkCancelSummary.unknown => null,
    };
