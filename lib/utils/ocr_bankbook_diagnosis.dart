part of 'ocr_verification_helper.dart';

// [R5-T2] ocr_verification_helper.dart 에서 옮김(본문 글자 그대로 · 1,500줄 기준) — 통장 OCR 진단 결과 형.

/// [E9B-DIAG] 통장 OCR 숫자 후보 하나의 분류 근거 — 진단 전용.
///
///   `digits` 는 원문 숫자다. 진단 화면은 이것을 **그대로 보여 주지 않는다**
///   (입력값과의 동일 여부만 쓴다).
@visibleForTesting
class AccountCandidateDiagnosis {
  static const String rejectLength = 'LENGTH';
  static const String rejectDate = 'DATE';
  static const String rejectPhone = 'PHONE';

  const AccountCandidateDiagnosis({
    required this.digits,
    required this.shape,
    required this.positiveLabel,
    required this.negativeLabel,
    required this.rejectReason,
  });

  final String digits;

  /// 구분자 기준 구간 길이 — 예: `3-6-2-3`.
  final String shape;

  /// 같은 줄에 계좌 라벨(`계좌번호`·`평생계좌`…)이 있었다.
  final bool positiveLabel;

  /// 같은 줄에 비계좌 라벨(`고객센터`·`전화`…)이 있었다.
  final bool negativeLabel;

  /// null 이면 계좌 후보로 쓰였다.
  final String? rejectReason;

  bool get usable => rejectReason == null;
}

/// [E9B-DIAG] [OcrVerificationHelper.diagnoseBankbookText] 결과.
@visibleForTesting
class BankbookDiagnosis {
  const BankbookDiagnosis({
    required this.production,
    required this.withBank,
    required this.holderLabeled,
    required this.candidates,
    required this.canonicalBank,
  });

  /// 서류 등록 화면과 같은 인자로 낸 판정(은행명 미전달).
  final Map<String, dynamic> production;

  /// 은행명까지 넘긴 보조 판정. 은행명을 안 넣었으면 null.
  final Map<String, dynamic>? withBank;

  /// 예금주를 라벨('예금주'·'계좌주') 옆에서 읽었다.
  final bool holderLabeled;

  final List<AccountCandidateDiagnosis> candidates;

  /// 문서에서 읽은 은행의 canonical 이름(제품 금융기관 목록 기준). 없으면 null.
  final String? canonicalBank;
}
