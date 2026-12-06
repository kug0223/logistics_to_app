// lib/utils/transfer_export_plan.dart
//
// [PII-DOC-R0.1] 은행 이체 목록을 만들기 전에 **무엇이 나가고 무엇이 왜 빠지는지**
// 먼저 정한다.
//
// 이전 구조는 이랬다:
//
//   계좌 정보 없음  → continue
//   금액 0 이하     → continue
//   조회 실패       → 토스트 한 번, 파일에는 흔적 없음
//
// 세 개의 서로 다른 사실이 전부 "행 없음"으로 붕괴했다. 그래서 103명을
// 이체하려고 눌렀는데 100행짜리 파일이 나오고, 그 차이를 파일만 보고는
// 알 수 없었다. PARTIAL을 SUCCESS처럼 보여준 것이다.
//
// 그리고 더 나쁜 것: 계좌 출처가 `users/{uid}`의 **현재 프로필**이었다.
// 급여 확정은 그 시점 계좌를 attendance에 스냅샷하고, 이체 CF는 그 스냅샷의
// 4필드 완전성을 검사한다. 그런데 관리자가 실제로 은행에 올리는 파일만
// 그 경로를 지나지 않았다. 검증이 우회된 게 아니라 애초에 그 자리에 없었다.
//
//   [INV-2] 급여 확정 시 확정된 계좌
//           = 이체 완료 CF가 쓰는 계좌
//           = 은행 업로드용 Excel이 쓰는 계좌
//
// 여기서 그 세 번째를 첫 번째에 맞춘다.

import 'package:flutter/foundation.dart';

import '../models/core/attendance_model.dart';

/// 이 급여 건이 이체 목록에 들어가지 못하는 이유.
///
/// 이유마다 운영자가 해야 할 일이 다르다 — 그래서 하나로 합치지 않는다.
enum TransferBlockReason {
  /// 사업장의 계좌 검토가 낡아 서버가 스냅샷을 만들지 않았다.
  /// (`wageAccountReviewRequired == true`)
  reviewRequired,

  /// V3 경로로 마감됐는데 스냅샷 4필드가 완전하지 않다.
  /// 확정 시점에 계좌가 등록돼 있지 않았던 경우가 대부분이다.
  noAccountSnapshot,

  /// 스냅샷 개념 이전(legacy)의 급여 건.
  ///
  /// 현재 프로필 계좌로 메우지 않는다 — 그건 "확정 시점 계좌"가 아니라
  /// "지금 계좌"이고, 둘을 같게 취급하는 순간 INV-2가 무너진다.
  legacyNoSnapshot,

  /// 지급액이 0원인데 그 이유가 설명되지 않는다.
  /// 결근·무단결근 0원과 달리 여기서는 무엇이 맞는지 알 수 없다 — UNKNOWN ≠ EMPTY.
  zeroAmountUnexplained,

  /// 금액을 읽을 수 없다 (wageDetail 없음 / 음수).
  dataError,

  /// [12-06 감사8 F1] 승인된 중간정산이 잡은 근무일 — 그 정산으로 지급한다(일반 이체 = 이중 지급).
  ///   서버 callableMarkTransferredBatch 의 settlementLocked 와 같은 판정.
  settlementLocked,

  /// [12-06 감사8 F1] 확정 시점 계좌의 근거(계좌·통장사본 버전)가 기록되지 않은 스냅샷 — 서버 snapshotProvenanceUnknown.
  snapshotProvenanceUnknown,

  /// [12-06 감사8 F1] 확정 뒤 근로자가 계좌·통장사본을 바꿨다 — 스냅샷 계좌로 보내면 더는 쓰지 않는 계좌로 간다.
  ///   서버 stalePaymentSnapshot 과 같은 판정(현재 버전 ≠ 확정 시점 버전).
  staleSnapshot,

  /// [12-06 감사8 F1] 근로자의 현재 계좌 버전을 읽지 못했다 — 낡았는지 모르므로 파일에 넣지 않는다(새로 고친 뒤 다시).
  currentAccountUnknown,
}

/// [12-06 감사8 F1] 근로자의 **현재** 계좌·통장사본 버전(지급 준비 조회 결과).
typedef CurrentAccountVersions = ({int account, int bankbook});

/// 지급 대상 자체가 아닌 건 — 결근·무단결근 0원.
/// 오류가 아니므로 "확인 필요"와 섞지 않는다.
const String kNotApplicableLabel = '지급 대상 아님';

/// [PII-DOC-R0.2] 서버가 이체를 거절할 때 쓰는 사유 토큰.
///
///   `callableMarkTransferredBatch`의 `blocked` 맵이 돌려주는 값이고,
///   계좌 관련 세 개는 [TransferBlockReason]의 이름과 **글자 그대로 같다**.
///   같은 사실을 두 언어가 다른 단어로 부르면 화면이 서버의 거절을
///   "알 수 없는 오류"로 번역하게 된다.
class TransferBlockCode {
  TransferBlockCode._();

  // 계좌 스냅샷 — 클라이언트 enum과 공유하는 어휘
  static const String reviewRequired = 'reviewRequired';
  static const String legacyNoSnapshot = 'legacyNoSnapshot';
  static const String noAccountSnapshot = 'noAccountSnapshot';
  // 계좌와 무관한 제외 — 사유를 하나로 뭉뚱그리지 않기 위해 함께 둔다.
  static const String notFound = 'notFound';
  static const String otherBusiness = 'otherBusiness';
  static const String notPayable = 'notPayable';
  static const String notConfirmed = 'notConfirmed';
  static const String settlementLocked = 'settlementLocked';
  // [PII-DOC-R1.6] 확정 이후 계좌가 바뀐 건. 스냅샷은 완전하지만 그 계좌는
  //   근로자가 더는 쓰지 않는 계좌일 수 있다.
  static const String stalePaymentSnapshot = 'stalePaymentSnapshot';
  // 스냅샷은 있으나 어느 계좌를 근거로 만들었는지 기록이 없는 건(R1.6 이전).
  static const String snapshotProvenanceUnknown = 'snapshotProvenanceUnknown';

  /// 서버 사유 토큰 → 화면 문구. 모르는 토큰은 **추측하지 않는다**.
  static String labelOf(String code) => switch (code) {
        reviewRequired => TransferBlockReason.reviewRequired.label,
        legacyNoSnapshot => TransferBlockReason.legacyNoSnapshot.label,
        noAccountSnapshot => TransferBlockReason.noAccountSnapshot.label,
        notFound => '급여 기록을 찾을 수 없음',
        otherBusiness => '다른 사업장의 기록',
        notPayable => kNotApplicableLabel,
        notConfirmed => '급여가 확정되지 않음',
        settlementLocked => '승인된 중간정산에 포함됨',
        stalePaymentSnapshot => '확정 이후 계좌가 변경됨',
        snapshotProvenanceUnknown => '계좌 기록 근거 확인 불가',
        _ => '확인 필요',
      };

  /// 운영자가 다음에 할 일.
  static String actionOf(String code) => switch (code) {
        reviewRequired => TransferBlockReason.reviewRequired.action,
        legacyNoSnapshot => TransferBlockReason.legacyNoSnapshot.action,
        noAccountSnapshot => TransferBlockReason.noAccountSnapshot.action,
        notPayable => '지급 대상이 아니어서 이체하지 않습니다.',
        notConfirmed => '급여를 먼저 확정해주세요.',
        settlementLocked => '중간정산을 처리하거나 승인을 취소한 뒤 다시 시도해주세요.',
        stalePaymentSnapshot =>
          '근로자가 급여계좌를 변경했습니다. 지급 계좌를 최신으로 갱신한 뒤 이체해주세요. '
              '급여 금액은 그대로 유지됩니다.',
        snapshotProvenanceUnknown =>
          '지급 계좌를 최신으로 갱신한 뒤 이체해주세요. 급여 금액은 그대로 유지됩니다.',
        _ => '급여 내역을 확인해주세요.',
      };
}

/// [PII-DOC-R1.6] 지급 준비 판정 사유 — 서버 `wageAccountReadinessReason`.
///
///   `wageAccountReviewRequired`는 bool 하나라서 "무엇을 해야 하는가"를
///   말하지 못한다. 계좌가 없는 것과 통장사본이 안 맞는 것은 다른 일이다.
class PayrollReadinessReason {
  PayrollReadinessReason._();

  static const String missingBankAccount = 'MISSING_BANK_ACCOUNT';
  static const String missingBankbook = 'MISSING_BANKBOOK';
  static const String bankMismatch = 'BANK_MISMATCH';
  static const String bankOcrUncertain = 'BANK_OCR_UNCERTAIN';
  static const String bankUnassessed = 'BANK_UNASSESSED';
  static const String staleAutoMatch = 'STALE_AUTO_MATCH';
  static const String staleManualReview = 'STALE_MANUAL_REVIEW';

  /// 관리자에게 보여줄 문구.
  static String labelOf(String? code) => switch (code) {
        missingBankAccount => '급여계좌 미등록',
        missingBankbook => '통장사본 미등록',
        bankMismatch => '계좌와 통장사본 불일치',
        bankOcrUncertain => '통장사본 확인 필요',
        bankUnassessed => '통장사본 확인 필요',
        staleAutoMatch => '급여계좌 변경 — 재확인 필요',
        staleManualReview => '급여계좌 변경 — 재확인 필요',
        _ => '급여계좌 확인 필요',
      };

  /// [12-06 감사8 F6] 지급정보 갱신(callableRefreshWagePaymentSnapshot)이 건너뛴 사유 — 지급 준비 사유 말고도
  ///   근태 상태·소속 사유가 섞여 온다. 예전에는 전부 [labelOf] 기본값('급여계좌 확인 필요')으로 접혀
  ///   이미 이체한 건·중간정산 잠금 건에 계좌 확인을 시켰다.
  static String refreshSkipLabelOf(String? code) => switch (code) {
        'notFound' => '근태 기록 없음',
        'otherBusiness' => '다른 사업장 근무',
        'alreadyTransferred' => '이미 이체 완료',
        'notConfirmed' => '마감 전 급여',
        'settlementLocked' => '중간정산으로 지급하는 근무',
        'unknownWorker' => '근로자 정보 확인 불가',
        _ => labelOf(code),
      };

  /// **근로자**가 할 일. 이 사유들의 행동 주체는 대부분 근로자다.
  static String workerActionOf(String? code) => switch (code) {
        missingBankAccount => '급여계좌를 등록해주세요.',
        missingBankbook => '통장사본을 등록해주세요.',
        bankMismatch => '등록한 계좌와 통장사본이 다릅니다. 다시 등록해주세요.',
        // [.82 F3] 이 두 사유는 서버가 WORKER_OR_REVIEW 로 분류한다(index.ts srvPayActorOf) —
        //   관리자 확인만으로 끝날 수 있다. 근로자에게 재등록을 단정하지 않는다(관리자 쪽 문구는 labelOf).
        bankOcrUncertain => '사업장의 통장사본 확인이 필요해요. 사업장이 요청하면 다시 등록해주세요.',
        bankUnassessed => '사업장의 통장사본 확인이 필요해요. 사업장이 요청하면 다시 등록해주세요.',
        staleAutoMatch => '변경한 계좌의 통장사본을 등록해주세요.',
        staleManualReview => '변경한 계좌의 통장사본을 등록해주세요.',
        _ => '서류 관리에서 급여정보를 확인해주세요.',
      };
}

extension TransferBlockReasonLabel on TransferBlockReason {
  String get label => switch (this) {
        TransferBlockReason.reviewRequired => '급여계좌 확인 필요',
        TransferBlockReason.noAccountSnapshot => '확정 시점 계좌 기록 없음',
        TransferBlockReason.legacyNoSnapshot => '이전 방식 급여 — 계좌 기록 없음',
        TransferBlockReason.zeroAmountUnexplained => '지급액 0원 — 확인 필요',
        TransferBlockReason.dataError => '급여 데이터 오류',
        TransferBlockReason.settlementLocked => '중간정산으로 지급하는 근무',
        TransferBlockReason.snapshotProvenanceUnknown => '확정 시점 계좌 근거 없음',
        TransferBlockReason.staleSnapshot => '확정 뒤 계좌가 바뀜',
        TransferBlockReason.currentAccountUnknown => '현재 계좌 확인 불가',
      };

  /// 운영자가 다음에 할 일.
  String get action => switch (this) {
        TransferBlockReason.reviewRequired =>
          '지원자 상세에서 급여계좌를 다시 확인한 뒤 급여를 재확정해주세요.',
        TransferBlockReason.noAccountSnapshot =>
          '근로자의 급여계좌 등록 여부를 확인한 뒤 급여를 재확정해주세요.',
        TransferBlockReason.legacyNoSnapshot =>
          '급여 마감을 취소한 뒤 다시 확정하면 확정 시점 계좌가 기록됩니다.',
        TransferBlockReason.zeroAmountUnexplained =>
          '근태·급여 내역을 확인해주세요.',
        TransferBlockReason.dataError => '근태·급여 내역을 확인해주세요.',
        TransferBlockReason.settlementLocked => '중간정산 카드에서 지급·완료 처리해주세요.',
        TransferBlockReason.snapshotProvenanceUnknown => '지급정보 갱신을 실행한 뒤 다시 내보내주세요.',
        TransferBlockReason.staleSnapshot => '지급정보 갱신으로 새 계좌를 반영한 뒤 다시 내보내주세요.',
        TransferBlockReason.currentAccountUnknown => '화면을 새로 고친 뒤 다시 내보내주세요.',
      };
}

/// Excel 한 행 — 한 근로자의 **한 계좌**에 대한 합산.
///
/// 근로자 단위가 아니라 (근로자 × 계좌) 단위다. 9월 1일 급여가 계좌 A로,
/// 9월 10일 급여가 계좌 B로 스냅샷됐다면 두 번 이체해야 한다. 한 행으로
/// 합치면 둘 중 하나는 틀린 계좌로 나간다.
@immutable
class TransferExportRow {
  final String uid;
  final String workerName;

  /// [R7-PRE1A.1] 이 사업장에서의 사람 번호(`W-014`). 모르면 null.
  ///
  ///   은행에 올라가는 파일이다. 같은 이름 두 사람이 있으면 담당자가 계좌번호로
  ///   사람을 구분하게 되는데, 계좌는 사람을 가리키는 값이 아니다.
  final String? personNo;
  final String bankName;
  final String accountNumber;
  final String accountHolder;
  final int netAmount;
  final String memo;
  final int recordCount;

  const TransferExportRow({
    required this.uid,
    required this.workerName,
    this.personNo,
    required this.bankName,
    required this.accountNumber,
    required this.accountHolder,
    required this.netAmount,
    required this.memo,
    required this.recordCount,
  });
}

/// Excel에 들어가지 못한 근로자 한 명 × 한 사유.
@immutable
class TransferBlockedEntry {
  final String uid;
  final String workerName;
  final TransferBlockReason reason;
  final int recordCount;

  /// 이 사유로 빠진 금액. 모르는 경우(dataError) null.
  final int? netAmount;

  const TransferBlockedEntry({
    required this.uid,
    required this.workerName,
    required this.reason,
    required this.recordCount,
    this.netAmount,
  });
}

/// 지급 대상이 아닌 근로자 한 명 — 결근·무단결근 0원.
@immutable
class TransferNotApplicableEntry {
  final String uid;
  final String workerName;
  final int recordCount;

  const TransferNotApplicableEntry({
    required this.uid,
    required this.workerName,
    required this.recordCount,
  });
}

/// 이체 목록 생성 계획 — 파일을 만들기 전에 이미 전부 결정돼 있다.
///
/// 불변식: `totalRecords == exportedRecords + blockedRecords + notApplicableRecords`
/// 이 셋의 합이 전체와 같지 않으면 어딘가에서 건이 조용히 사라진 것이다.
@immutable
class TransferExportPlan {
  final List<TransferExportRow> rows;
  final List<TransferBlockedEntry> blocked;
  final List<TransferNotApplicableEntry> notApplicable;

  final int totalRecords;
  final int exportedRecords;
  final int blockedRecords;
  final int notApplicableRecords;

  /// 전체 대상 근로자 수 (중복 제거).
  final int totalWorkers;

  const TransferExportPlan({
    required this.rows,
    required this.blocked,
    required this.notApplicable,
    required this.totalRecords,
    required this.exportedRecords,
    required this.blockedRecords,
    required this.notApplicableRecords,
    required this.totalWorkers,
  });

  int get exportedWorkers => rows.map((r) => r.uid).toSet().length;
  int get blockedWorkers => blocked.map((e) => e.uid).toSet().length;
  int get notApplicableWorkers => notApplicable.map((e) => e.uid).toSet().length;

  /// Excel에 실제로 찍히는 행 수. 화면이 말하는 숫자와 같아야 한다.
  int get rowCount => rows.length;

  int get exportedTotal =>
      rows.fold<int>(0, (a, r) => a + r.netAmount);

  /// 일부 건만 포함된 근로자 — 같은 사람이 '포함'과 '확인 필요' 양쪽에 있다.
  /// 이 값이 0이 아니면 근로자 수 합계가 전체와 다르게 보이는데, 버그가 아니다.
  int get partialWorkers {
    final exported = rows.map((r) => r.uid).toSet();
    final blockedSet = blocked.map((e) => e.uid).toSet();
    return exported.intersection(blockedSet).length;
  }

  bool get hasAnything => rows.isNotEmpty;

  /// 모든 건이 어느 한 갈래에 정확히 한 번씩 담겼는가.
  bool get isComplete =>
      totalRecords ==
          exportedRecords + blockedRecords + notApplicableRecords;
}

/// 한 급여 건의 판정 결과.
///
/// 테스트가 건별 판정을 직접 확인할 수 있도록 공개 타입으로 둔다.
@immutable
class TransferRecordVerdict {
  final TransferBlockReason? blocked;
  final bool notApplicable;
  final String? accountKey;
  final String? bankName;
  final String? accountNumber;
  final String? accountHolder;
  final int net;

  const TransferRecordVerdict({
    this.blocked,
    this.notApplicable = false,
    this.accountKey,
    this.bankName,
    this.accountNumber,
    this.accountHolder,
    this.net = 0,
  });
}

/// 급여 건 하나를 판정한다.
///
/// [decrypt]는 계좌번호 복호화 함수. 테스트에서 주입할 수 있도록 분리했다 —
/// `EncryptionHelper`는 `--dart-define` 키에 의존하므로 단위 테스트에서 쓸 수 없다.
///
/// [currentVersions] 를 주면(관리자 화면 · 지급 준비 조회 결과) 서버 이체와 같은 낡음 판정까지 한다.
///   [checkCurrent] 가 true 인데 [currentVersions] 가 null 이면 '현재 계좌 확인 불가'로 막는다(모르는 것을 통과로 두지 않음).
TransferRecordVerdict classifyRecord(
  AttendanceModel r,
  String? Function(String) decrypt, {
  CurrentAccountVersions? currentVersions,
  bool checkCurrent = false,
}) {
  // 1. 지급 대상 자체가 아닌 건 — 서버 이체 CF와 같은 식.
  //    (callableMarkTransferredBatch: status NO_SHOW/absent && finalWage == 0)
  final status = r.status;
  final isNonWork = status == AttendanceModel.statusNoShow ||
      status == AttendanceModel.statusAbsent;
  if (isNonWork && (r.finalWage ?? 0) == 0) {
    return const TransferRecordVerdict(notApplicable: true);
  }

  // 1-b. [12-06 감사8 F1] 승인된 중간정산이 잡은 근무일 — 서버도 일반 이체를 막는다(settlementLocked).
  final lockedBy = r.activeInterimSettlementId;
  if (lockedBy != null && lockedBy.isNotEmpty) {
    return TransferRecordVerdict(
        blocked: TransferBlockReason.settlementLocked, net: r.wageDetail?.effectiveNetWage ?? 0);
  }

  // 2. 금액 — 모르는 것과 0원을 구분한다.
  final wd = r.wageDetail;
  if (wd == null) {
    return const TransferRecordVerdict(blocked: TransferBlockReason.dataError);
  }
  final net = wd.effectiveNetWage;
  if (net < 0) {
    return const TransferRecordVerdict(blocked: TransferBlockReason.dataError);
  }
  if (net == 0) {
    return const TransferRecordVerdict(
        blocked: TransferBlockReason.zeroAmountUnexplained);
  }

  // 3. 계좌 — 출처는 **오직** 확정 시점 스냅샷이다.
  //    현재 프로필로 메우지 않는다. [INV-2]
  if (r.wageAccountReviewRequired == true) {
    return TransferRecordVerdict(
        blocked: TransferBlockReason.reviewRequired, net: net);
  }
  if (r.wageAccountSnapshotVersion != 1) {
    return TransferRecordVerdict(
        blocked: TransferBlockReason.legacyNoSnapshot, net: net);
  }

  final bank = r.wageAccountBankName;
  final encrypted = r.wageAccountNumberEncrypted;
  final holder = r.wageAccountHolder;
  final snapshotAt = r.wageAccountSnapshotAt;
  // 서버 이체 invariant와 같은 4필드 — 한 곳이라도 비면 이체 불가다.
  if (bank == null || bank.isEmpty ||
      encrypted == null || encrypted.isEmpty ||
      holder == null || holder.isEmpty ||
      snapshotAt == null) {
    return TransferRecordVerdict(
        blocked: TransferBlockReason.noAccountSnapshot, net: net);
  }

  // 3-b. [12-06 감사8 F1] 서버 srvWageSnapshotStaleReason 과 같은 순서 — 근거 없음 → 낡음.
  final srcAcc = r.wageAccountSourceBankAccountVersion;
  final srcBb = r.wageAccountSourceBankbookDocumentVersion;
  if (srcAcc == null || srcBb == null) {
    return TransferRecordVerdict(blocked: TransferBlockReason.snapshotProvenanceUnknown, net: net);
  }
  if (checkCurrent) {
    final cur = currentVersions;
    if (cur == null) {
      return TransferRecordVerdict(blocked: TransferBlockReason.currentAccountUnknown, net: net);
    }
    if (cur.account != srcAcc || cur.bankbook != srcBb) {
      return TransferRecordVerdict(blocked: TransferBlockReason.staleSnapshot, net: net);
    }
  }

  final plain = decrypt(encrypted);
  if (plain == null || plain.isEmpty) {
    return TransferRecordVerdict(blocked: TransferBlockReason.dataError, net: net);
  }

  return TransferRecordVerdict(
    accountKey: '$bank|$plain|$holder',
    bankName: bank,
    accountNumber: plain,
    accountHolder: holder,
    net: net,
  );
}

/// 이체 대상 급여 건들로부터 export 계획을 만든다.
///
/// [names]는 uid → 표시 이름. 없으면 `'이름 확인 불가'`로 남긴다 —
/// uid를 이름 칸에 넣으면 운영자가 그걸 사람 이름으로 읽는다.
///
/// [formatDate]는 memo의 근무일 표기.
TransferExportPlan buildTransferExportPlan({
  required List<AttendanceModel> records,
  required Map<String, String> names,
  /// uid → 사업장 내 사람 번호. 없는 사람은 키가 없다.
  Map<String, String> personNos = const {},
  required String? Function(String) decrypt,
  required String Function(DateTime) formatDate,
  /// [12-06 감사8 F1] uid → 현재 계좌 버전. null 이면 낡음 판정을 하지 않는다(근로자 본인 화면 등).
  ///   주면 그 맵에 없는 근로자는 '현재 계좌 확인 불가'로 막는다.
  Map<String, CurrentAccountVersions>? currentVersions,
}) {
  String nameOf(String uid) {
    final n = names[uid];
    return (n != null && n.isNotEmpty) ? n : '이름 확인 불가';
  }

  // (uid, accountKey) → 포함 대상
  final readyGroups = <String, List<AttendanceModel>>{};
  final readyMeta = <String, TransferRecordVerdict>{};
  // (uid, reason) → 제외 대상
  final blockedGroups = <String, List<AttendanceModel>>{};
  final blockedNet = <String, int?>{};
  final naGroups = <String, List<AttendanceModel>>{};

  var exportedRecords = 0;
  var blockedRecords = 0;
  var naRecords = 0;

  for (final r in records) {
    final v = classifyRecord(r, decrypt,
        currentVersions: currentVersions?[r.userId], checkCurrent: currentVersions != null);

    if (v.notApplicable) {
      (naGroups[r.userId] ??= []).add(r);
      naRecords++;
      continue;
    }
    if (v.blocked != null) {
      final key = '${r.userId}|${v.blocked!.name}';
      (blockedGroups[key] ??= []).add(r);
      // dataError는 금액을 모른다 — 0으로 적지 않는다.
      if (v.blocked == TransferBlockReason.dataError) {
        blockedNet[key] = null;
      } else {
        blockedNet[key] = (blockedNet[key] ?? 0) + v.net;
      }
      blockedRecords++;
      continue;
    }

    final key = '${r.userId}|${v.accountKey}';
    (readyGroups[key] ??= []).add(r);
    readyMeta[key] = v;
    exportedRecords++;
  }

  // ── 포함 행 ──────────────────────────────────────────────
  final rows = <TransferExportRow>[];
  for (final entry in readyGroups.entries) {
    final recs = entry.value;
    final v = readyMeta[entry.key]!;
    final uid = recs.first.userId;

    recs.sort((a, b) => a.workDate.compareTo(b.workDate));
    final range = recs.length == 1
        ? formatDate(recs.first.workDate)
        : '${formatDate(recs.first.workDate)}~${formatDate(recs.last.workDate)}';

    rows.add(TransferExportRow(
      uid: uid,
      workerName: nameOf(uid),
      personNo: personNos[uid],
      bankName: v.bankName!,
      accountNumber: v.accountNumber!,
      accountHolder: v.accountHolder!,
      netAmount: recs.fold<int>(
          0, (a, r) => a + (r.wageDetail?.effectiveNetWage ?? 0)),
      memo: '${recs.first.businessName} 급여 $range',
      recordCount: recs.length,
    ));
  }
  rows.sort((a, b) {
    final c = a.workerName.compareTo(b.workerName);
    return c != 0 ? c : a.bankName.compareTo(b.bankName);
  });

  // ── 확인 필요 ────────────────────────────────────────────
  final blocked = <TransferBlockedEntry>[];
  for (final entry in blockedGroups.entries) {
    final recs = entry.value;
    final uid = recs.first.userId;
    final reasonName = entry.key.split('|').last;
    final reason = TransferBlockReason.values
        .firstWhere((e) => e.name == reasonName);
    blocked.add(TransferBlockedEntry(
      uid: uid,
      workerName: nameOf(uid),
      reason: reason,
      recordCount: recs.length,
      netAmount: blockedNet[entry.key],
    ));
  }
  blocked.sort((a, b) {
    final c = a.reason.index.compareTo(b.reason.index);
    return c != 0 ? c : a.workerName.compareTo(b.workerName);
  });

  // ── 지급 대상 아님 ───────────────────────────────────────
  final notApplicable = naGroups.entries
      .map((e) => TransferNotApplicableEntry(
            uid: e.key,
            workerName: nameOf(e.key),
            recordCount: e.value.length,
          ))
      .toList()
    ..sort((a, b) => a.workerName.compareTo(b.workerName));

  return TransferExportPlan(
    rows: rows,
    blocked: blocked,
    notApplicable: notApplicable,
    totalRecords: records.length,
    exportedRecords: exportedRecords,
    blockedRecords: blockedRecords,
    notApplicableRecords: naRecords,
    totalWorkers: records.map((r) => r.userId).toSet().length,
  );
}
