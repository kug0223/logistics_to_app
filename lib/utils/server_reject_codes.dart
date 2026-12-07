import 'package:cloud_functions/cloud_functions.dart';

import '../api/api_code.dart';
import '../api/api_reason.dart' show ApiReason;
import 'network_checker.dart'; // [impl_59] 오프라인 예외 안내

/// [impl_58 · server_296–298] 관리자 화면이 받는 서버 거절 코드 → 짧은 안내.
///
///   판정은 **`FirebaseFunctionsException.details['code']` 만** 본다(서버 문구 판별 0).
///   모르는 코드는 null — 호출부가 서버 문구(있으면) 또는 자기 기본 문구로 돌아간다.
///   거절 자체(저장 안 함 · 처리 안 함)는 그대로다 — 이 파일은 안내 문구만 고른다.
class ServerRejectCode {
  ServerRejectCode._();

  /// callableUpdateTO · callableCreateTO — 허용 목록 밖 항목(점/슬래시 키 · 서버 소유 필드)
  static const String toFieldNotAllowed = 'TO_FIELD_NOT_ALLOWED';

  /// 정원(requiredCount) 1–999 정수 — CreateTO · CreateFlexSlots · UpdateSlotWorkDetails · UpdateTO workDetails
  static const String requiredCountInvalid = 'REQUIRED_COUNT_INVALID';

  /// CreateFlexSlots — 달력에 없는 날짜(2월 30일 등)
  static const String invalidCalendarDate = 'INVALID_CALENDAR_DATE';

  /// CreateFlexSlots — 한 번에 366일 초과
  static const String tooManyDates = 'TOO_MANY_DATES';

  /// callableBatchCheckIn — 같은 근태에 내용이 다른 두 항목
  static const String checkInEntryConflict = 'CHECKIN_ENTRY_CONFLICT';

  /// callableCreateIdCardAccessRequest — 보낸 applicationId 가 이 근로자·사업장·확정 계열이 아님
  static const String applicationMismatch = 'APPLICATION_MISMATCH';

  /// callableUpdateWageDetail — 저장 맵에 있던 wageType/baseWage/baseAmount 누락·null
  static const String wageFieldMissing = 'WAGE_FIELD_MISSING';

  /// callableUpdateWageDetail — 시급/일급 유형 변경
  static const String wageTypeChanged = 'WAGE_TYPE_CHANGED';

  /// 중간정산(승인·처리·직접) — 근태 금액 형식 오류(급여 정정 필요)
  static const String wageValueInvalid = 'WAGE_VALUE_INVALID';

  /// 확정·초대 수락 — 확정 이력이 많아 겹침 확인을 끝내지 못함(확정 0)
  static const String overlapCheckIncomplete = 'OVERLAP_CHECK_INCOMPLETE';

  /// 계약해지 요청·취소·거절 — 연결 계약을 끝까지 읽지 못함(처리 0)
  static const String contractScanTruncated = 'CONTRACT_SCAN_TRUNCATED';

  /// [N5R · 판정303r E1] callablePublishTO — 공개 이력이 있는 장기 공고의 보존 게시 만료가 지나 다시 공개하지 않음(쓰기 0).
  ///   예약 공개 스케줄러도 같은 값을 `tos.publishBlockedReason` 에 남긴다.
  static const String postingPeriodEnded = 'POSTING_PERIOD_ENDED';

  /// [12-06] callableCalculateAndConfirmWage — 이미 확정(처리)된 급여(대기 아님). 응답을 못 받고 다시 누른 경우가 대표적.
  static const String wageAlreadyProcessed = ApiReason.wageAlreadyProcessed;

  /// [12-06 감사2] callableRequestInterimSettlement — 고른 근무일 중 승인된 다른 중간정산이 잡고 있는 것이 있음(요청 0).
  static const String interimAlreadyLocked = ApiReason.interimAlreadyLocked;
}

/// [N7C · 판정303r] 일괄 출근·퇴근 결과의 행별 사유(`failures[].reason`) 중 앱이 **설명하는 것만**.
///   분리된 시간 정책 코드(afterShiftEnd · checkOutOutsideShift)는 승인된 정책이 아니므로 여기 두지 않는다(판정 F2).
class BatchRowReason {
  BatchRowReason._();

  /// 근태 문서의 근무일(또는 실제 출퇴근 시각의 날짜)이 이 행의 근무일과 맞지 않아 처리하지 않음.
  static const String attendanceDayMismatch = 'attendanceDayMismatch';

  /// 퇴근 — 출근 기록이 없어 건너뜀.
  static const String notCheckedIn = 'notCheckedIn';
}

const String postingPeriodEndedMessage =
    '게시 기간이 끝난 공고라 다시 공개할 수 없어요 · 새로 모집하려면 다시 모집하기를 이용해 주세요';

/// 재공개 거절(게시 기간 종료).
String? postingPeriodEndedMessageOf(Object error) =>
    serverRejectCodeOf(error) == ServerRejectCode.postingPeriodEnded ? postingPeriodEndedMessage : null;

/// 일괄 처리 결과 `failures` 의 [reason] 건수(모양이 다르면 0 — 지어내지 않는다).
int batchReasonCount(Object? data, String reason) {
  final failures = data is Map ? data['failures'] : null;
  if (failures is! List) return 0;
  return failures.where((f) => f is Map && f['reason'] == reason).length;
}

/// 근무일 불일치 건수 안내(없으면 '').
String attendanceDayMismatchNote(Object? data) {
  final n = batchReasonCount(data, BatchRowReason.attendanceDayMismatch);
  return n > 0 ? '\n근무일이 맞지 않는 근태라 처리하지 않은 근무 $n건 · 목록을 새로 고친 뒤 확인해 주세요' : '';
}

/// 서버 details.code. FirebaseFunctionsException 이 아니거나 code 가 없으면 null.
///   [PostingInputInvalid](앱의 같은 경계 사전 검사)도 같은 code 를 싣는다.
String? serverRejectCodeOf(Object error) {
  if (error is PostingInputInvalid) return error.code;
  if (error is! FirebaseFunctionsException) return null;
  final d = error.details;
  return (d is Map && d['code'] is String) ? d['code'] as String : null;
}

// ── 공고 입력 경계(서버와 같은 값) ────────────────────────────────────

/// 정원 하한·상한 — 서버 `srvAssertValidRequiredCount`(정수 1–999)와 같다.
const int kRequiredCountMin = 1;
const int kRequiredCountMax = 999;

/// 한 번에 등록하는 날짜 상한 — 서버 `SRV_FLEX_DATES_MAX`(366)와 같다.
const int kPostingDatesMaxPerRequest = 366;

bool isValidRequiredCount(Object? v) =>
    v is int && v >= kRequiredCountMin && v <= kRequiredCountMax;

final RegExp _ymd = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

/// 'YYYY-MM-DD' 가 실제 달력 날짜인가 — 서버 `srvIsRealCalendarDate`(UTC 왕복)와 같은 판정.
bool isRealCalendarDateString(String s) {
  final m = _ymd.firstMatch(s);
  if (m == null) return false;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  final dt = DateTime.utc(y, mo, d);
  return dt.year == y && dt.month == mo && dt.day == d;
}

/// 앱이 서버에 보내기 **전에** 같은 경계로 막은 입력. 서버 거절과 같은 code·같은 안내를 쓴다.
class PostingInputInvalid implements Exception {
  const PostingInputInvalid(this.code);
  final String code;
  @override
  String toString() => 'PostingInputInvalid($code)';
}

/// 공고 생성·수정 입력을 서버 경계로 미리 본다. 어긋나면 [PostingInputInvalid] 를 던진다.
///   [requiredCounts] 는 업무별 정원 · [dateStrings] 는 보낼 'YYYY-MM-DD' 목록(없으면 null).
void assertPostingInputWithinServerBounds({
  required Iterable<Object?> requiredCounts,
  List<String>? dateStrings,
}) {
  for (final c in requiredCounts) {
    if (!isValidRequiredCount(c)) {
      throw const PostingInputInvalid(ServerRejectCode.requiredCountInvalid);
    }
  }
  if (dateStrings != null) {
    if (dateStrings.length > kPostingDatesMaxPerRequest) {
      throw const PostingInputInvalid(ServerRejectCode.tooManyDates);
    }
    for (final s in dateStrings) {
      if (!isRealCalendarDateString(s)) {
        throw const PostingInputInvalid(ServerRejectCode.invalidCalendarDate);
      }
    }
  }
}

// ── 안내 문구 ─────────────────────────────────────────────────────────

const String toFieldNotAllowedMessage =
    '바꿀 수 없는 항목이 들어 있어 저장하지 않았어요 · 화면을 다시 열어 수정해 주세요';
const String requiredCountInvalidMessage =
    '필요 인원은 $kRequiredCountMin~$kRequiredCountMax명으로 입력해 주세요';
const String invalidCalendarDateMessage =
    '달력에 없는 날짜가 있어 저장하지 않았어요 · 날짜를 다시 골라 주세요';
const String tooManyDatesMessage =
    '날짜는 한 번에 $kPostingDatesMaxPerRequest일까지 등록할 수 있어요';
const String checkInEntryConflictMessage =
    '같은 출근 기록에 서로 다른 처리가 함께 들어와 처리하지 않았어요 · 최신 기록을 확인한 뒤 다시 시도해 주세요';
const String applicationMismatchMessage =
    '근무 정보가 이 근무자와 맞지 않아 요청하지 않았어요 · 목록을 새로 고친 뒤 다시 시도해 주세요';
const String wageFieldMissingMessage =
    '급여 정보 일부가 빠져 저장하지 않았어요 · 명세를 다시 열어 수정해 주세요';
const String wageTypeChangedMessage =
    '급여 유형(시급·일급)은 바꿀 수 없어 저장하지 않았어요';
const String wageValueInvalidMessage =
    '금액 형식이 잘못된 근무가 있어 처리하지 않았어요 · 급여 정정 뒤 다시 시도해 주세요';
const String overlapCheckIncompleteMessage =
    '근무 겹침 확인을 끝내지 못해 확정하지 않았어요 · 다시 시도해 주세요';
const String contractScanTruncatedMessage =
    '관련 계약을 모두 확인하지 못해 처리하지 않았어요 · 다시 시도해 주세요';

/// 공고 생성·수정(·슬롯 수정) 거절 4종.
String? postingInputRejectMessageOf(Object error) => switch (serverRejectCodeOf(error)) {
      ServerRejectCode.toFieldNotAllowed => toFieldNotAllowedMessage,
      ServerRejectCode.requiredCountInvalid => requiredCountInvalidMessage,
      ServerRejectCode.invalidCalendarDate => invalidCalendarDateMessage,
      ServerRejectCode.tooManyDates => tooManyDatesMessage,
      _ => null,
    };

/// 일괄 출근 거절.
String? batchCheckInRejectMessageOf(Object error) =>
    serverRejectCodeOf(error) == ServerRejectCode.checkInEntryConflict
        ? checkInEntryConflictMessage
        : null;

/// 신분증 열람 요청 거절.
String? idCardRequestRejectMessageOf(Object error) =>
    serverRejectCodeOf(error) == ServerRejectCode.applicationMismatch
        ? applicationMismatchMessage
        : null;

/// 급여 정정(callableUpdateWageDetail) 거절 3종.
String? wageUpdateRejectMessageOf(Object error) => switch (serverRejectCodeOf(error)) {
      ServerRejectCode.wageFieldMissing => wageFieldMissingMessage,
      ServerRejectCode.wageTypeChanged => wageTypeChangedMessage,
      ServerRejectCode.wageValueInvalid => wageValueInvalidMessage,
      _ => null,
    };

/// 중간정산 승인·처리·직접 정산의 금액 형식 거절.
String? wageValueInvalidMessageOf(Object error) =>
    serverRejectCodeOf(error) == ServerRejectCode.wageValueInvalid
        ? wageValueInvalidMessage
        : null;

/// 확정 거절(겹침 확인 미완료).
String? overlapCheckIncompleteMessageOf(Object error) =>
    serverRejectCodeOf(error) == ServerRejectCode.overlapCheckIncomplete
        ? overlapCheckIncompleteMessage
        : null;

/// 계약해지 처리 거절(연결 계약 확인 미완료).
String? contractScanTruncatedMessageOf(Object error) =>
    serverRejectCodeOf(error) == ServerRejectCode.contractScanTruncated
        ? contractScanTruncatedMessage
        : null;

// ── 지급정보 갱신(callableRefreshWagePaymentSnapshot) skipped 사유 ──────

/// [server_297 §3] 건별 거래에서 급여 권한이 회수되면 남은 건은 `permissionRevoked` 로 건너뛴다.
const String refreshSkippedPermissionRevoked = 'permissionRevoked';

String permissionRevokedSkippedLine(int n) => '권한이 바뀌어 처리하지 않은 $n건';

/// 건너뛴 건 안내 줄. 권한 회수는 건수와 함께 한 줄로 따로 말하고(급여계좌 문제로 뭉개지 않는다),
///   나머지는 [labelOf] 로 사유 이름을 붙여 중복 없이 나열한다.
List<String> refreshSkippedLines(
  Map<String, String> skipped,
  String Function(String code) labelOf,
) {
  final revoked = skipped.values.where((v) => v == refreshSkippedPermissionRevoked).length;
  final others = <String>{
    for (final v in skipped.values)
      if (v != refreshSkippedPermissionRevoked) labelOf(v),
  };
  return [
    if (revoked > 0) '• ${permissionRevokedSkippedLine(revoked)}',
    for (final l in others) '• $l',
  ];
}

// ── 신분증 열람 권한 회수 사유(callableCheckIdCardAccess · Batch) ─────────

/// [server_296 §2] approved 였지만 지금 쓸 수 없어 'revoked' 로 내려온 이유(unusableReason) 중 관리자가 다시 요청해
///   풀 수 있는 두 가지. 그 밖의 사유(소속 아님·지원서 비확정)는 기존 표시 그대로다.
const String idCardUnusableLegacyAutoGrant = 'LEGACY_AUTO_GRANT';
const String idCardUnusableManualGrantExpired = 'MANUAL_GRANT_EXPIRED';

/// [impl_59 · server_296 §2] 나머지 두 사유 — 요청한 사업장이 지금 소속(관리) 사업장이 아님 · 열람권의 지원서가 확정 계열이 아님.
///   예전에는 'none'(신분증미요청)으로 접혀 요청한 적 없는 사람처럼 읽혔다.
const String idCardUnusableNotCurrentMember = 'NOT_CURRENT_MEMBER';
const String idCardUnusableApplicationInactive = 'GRANT_APPLICATION_INACTIVE';

// ── 일괄 확정 · 확정 취소 결과 안내 ──────────────────────────────────

/// 일괄 확정 중 겹침 확인을 끝내지 못해 확정하지 않은 건수 한 줄.
String overlapIncompleteBatchNote(int n) => '근무 겹침 확인을 끝내지 못해 확정하지 않은 $n명 · 다시 시도해 주세요';

// ── [impl_59] 확정 취소 결과 · 관리자 처리 실패 공용 안내 ─────────────────

/// 결과를 알 수 없는 HttpsError code — 서버가 처리했는지 모른다(실패라고 단정하지 않는다).
const Set<String> serverOutcomeUnknownCodes = {'deadline-exceeded', 'unavailable', 'internal', 'unknown', 'cancelled', 'aborted'};

/// 서버 문구를 화면에 그대로 보여도 되는가 — 비어 있지 않고, 내부 꼬리표('[…]')나 영문 식별자(4자 이상 · 밑줄)가 섞이지 않은 문장.
///   **판정(어떤 거절인가)에는 쓰지 않는다** — 판정은 details.code · HttpsError code 로만 한다. 이것은 표시 안전 거르기다
///   (예: '[Fix-A] new-schema slot에서 wdId…' · 'attendanceIds가 필요합니다' 같은 개발 문장을 걸러 낸다).
bool isUserFacingServerMessage(String? message) {
  final m = message?.trim() ?? '';
  if (m.isEmpty || m.startsWith('[')) return false;
  return !RegExp(r'[A-Za-z_]{4,}').hasMatch(m);
}

/// [12-06] 서버 문구 → 화면에 보일 문장(보이면 안 되면 null). 앞에 붙은 사유 코드 꼬리표(`NATIONALITY_UNCONFIRMED 신분증…`)는
///   떼고 본다 — 꼬리표 때문에 쓸모 있는 안내까지 버리지 않게. 판정에는 쓰지 않는다(판정 = details.code).
///   [등록된 사유 코드]만 뗀다 — 문장 안 상태 이름('NO_SHOW 출근 기록이…')은 떼면 뜻이 바뀌므로 그대로 두고(→ 기본 안내).
String? userFacingServerMessage(String? message) {
  var m = message?.trim() ?? '';
  final tag = RegExp(r'^([A-Z][A-Z0-9_]{3,})\s+').firstMatch(m);
  if (tag != null && ApiReason.all.contains(tag.group(1))) m = m.substring(tag.end);
  return isUserFacingServerMessage(m) ? m.trim() : null;
}

/// 관리자 처리 실패 안내 한 줄 — 예외 문자열(`$e`)을 붙이지 않는다.
///   ① details.code 가 [byCode] 에 있으면 그 안내 ② 오프라인이면 연결 안내
///   ③ 결과를 아는 서버 거절이고 문구가 보여도 되는 문장이면 서버 문구 ④ 나머지(시간 초과·연결 끊김·내부 오류·모르는 예외)는 [fallback].
String adminActionErrorMessage(Object error, {required String fallback, Map<String, String> byCode = const {}}) {
  final code = serverRejectCodeOf(error);
  if (code != null && byCode[code] != null) return byCode[code]!;
  if (error is NetworkOfflineException) return error.message;
  if (error is FirebaseFunctionsException && !serverOutcomeUnknownCodes.contains(error.code)) {
    final shown = userFacingServerMessage(error.message);
    if (shown != null) return shown;
  }
  return fallback;
}

/// [12-06 같은 유형 점검] 사용자 처리 실패 한 줄 — 서버 예외(FirebaseFunctionsException)든, 서비스가 감싼
///   `Exception('한국어 문장')` 이든 같은 거르기를 지난다. 예전 화면들은 `e.toString().replaceFirst('Exception: ', '')` 로
///   '[firebase_functions/…] …' 접두어·문서 ID·영문 코드('DEADLINE_EXCEEDED')까지 그대로 보였다.
String actionErrorMessage(Object error, {required String fallback}) {
  if (error is FirebaseFunctionsException || error is NetworkOfflineException) {
    return adminActionErrorMessage(error, fallback: fallback);
  }
  if (error is Exception) {
    final s = error.toString();
    if (s.startsWith('Exception: ')) return userFacingServerMessage(s.substring('Exception: '.length)) ?? fallback;
  }
  return fallback;
}

/// [12-06 핵심 흐름 점검] 급여 확정·수정·취소 실패 한 줄 — 서버 문구(영문 필드·상태 이름 섞임)를 그대로 붙이지 않는다.
///   이미 처리됨(재시도) · 결과 모름(시간 초과)은 '실패'라고 단정하지 않고 다시 열어 상태를 보게 한다.
///   [action] = '급여 확정' · '급여 수정' · '급여 취소'.
String wageActionErrorMessage(Object error, {required String action}) {
  if (serverRejectCodeOf(error) == ServerRejectCode.wageAlreadyProcessed) {
    return '이미 처리된 급여예요 · 창을 닫았다 다시 열어 상태를 확인해 주세요';
  }
  if (wageActionOutcomeUnknown(error)) return '$action 결과를 확인하지 못했어요 · 창을 닫았다 다시 열어 상태를 확인해 주세요';
  return adminActionErrorMessage(error, fallback: '$action하지 못했어요 · 잠시 뒤 다시 시도해 주세요');
}

/// 서버가 처리했는지 모른다(시간 초과·연결 끊김·내부 오류·모르는 예외) — 화면은 목록을 다시 읽어야 한다.
///   [12-06 감사10] 급여 밖 화면도 같은 판정을 쓴다(화면별 집합 0). 보내기 전 오프라인 확인 실패만 '안 보냄'으로 확실하다.
bool actionOutcomeUnknown(Object error) => error is FirebaseFunctionsException
    ? serverOutcomeUnknownCodes.contains(error.code)
    : error is! NetworkOfflineException;

bool wageActionOutcomeUnknown(Object error) => actionOutcomeUnknown(error);

/// [12-06 감사10] 처리 결과를 모를 때의 한 줄 — 호출부는 이 문구를 보인 뒤 **반드시 목록을 다시 읽는다**.
//   [P567-COPY] 다시 읽기의 성공을 단정하지 않는다(읽기도 실패할 수 있다).
const String actionOutcomeUnknownReloadedMessage = '처리 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요';

/// [12-06 감사10] 관리 동작 실패 한 줄 — 결과 모름은 '실패'로 단정하지 않는다([actionOutcomeUnknown] 이면 다시 읽기).
///   예전: 시간 초과(FirebaseFunctionsException)가 '처리하지 못했어요'로 보였고 목록도 다시 읽지 않았다(서버는 반영했을 수 있음).
String adminActionFailureMessage(Object error, {required String fallback, Map<String, String> byCode = const {}}) =>
    actionOutcomeUnknown(error) ? actionOutcomeUnknownReloadedMessage
        : adminActionErrorMessage(error, fallback: fallback, byCode: byCode);

/// [12-07 B4] 일괄 처리 한 건의 실패 사유 — 서버 응답을 못 받은 건(시간 초과 등)은 '못 했다'고 단정하지 않고
///   (화면이 목록을 다시 읽는다), 그 밖은 [actionErrorMessage](서버 한국어 문장 · 앱 `Exception('한국어')` · fallback).
String batchItemErrorMessage(Object error, {required String fallback}) =>
    error is FirebaseFunctionsException && actionOutcomeUnknown(error)
        ? actionOutcomeUnknownReloadedMessage
        : actionErrorMessage(error, fallback: fallback);

/// 이 실패 뒤 저장본이 바뀌었을 수 있다(이미 처리됨 · 결과 모름) — 부모 목록 새로 고침 신호를 보낸다.
bool wageActionMayHaveApplied(Object error) =>
    serverRejectCodeOf(error) == ServerRejectCode.wageAlreadyProcessed || wageActionOutcomeUnknown(error);

// 관리자 처리 실패 기본 안내([adminActionErrorMessage] 의 fallback) — [P567-COPY] 다시 읽기 성공을 단정하지 않는다.
const String transferMarkFailedMessage = '이체 완료 처리를 하지 못했어요 · 목록에서 상태를 확인해 주세요';
const String transferBatchFailedMessage = '일괄 이체 처리를 하지 못했어요 · 목록에서 상태를 확인해 주세요';
// [P567-COPY] 서버 결과 모름(시간 초과·연결 끊김) — '하지 못했어요'로 단정하지 않는다.
const String transferMarkOutcomeUnknownMessage = '이체 완료 처리 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요';
const String transferBatchOutcomeUnknownMessage = '일괄 이체 처리 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요';
const String interimRejectFailedMessage = '중간정산을 거절하지 못했어요 · 잠시 뒤 다시 시도해 주세요';
const String interimApprovalCancelFailedMessage = '중간정산 승인을 취소하지 못했어요 · 잠시 뒤 다시 시도해 주세요';
const String transferCancelFailedMessage = '이체 완료 처리를 취소하지 못했어요 · 잠시 뒤 다시 시도해 주세요';
const String noshowReleaseFailedMessage = '빈자리 다시 모집을 하지 못했어요 · 목록을 새로 고친 뒤 다시 시도해 주세요';
const String contractSendFailedMessage = '계약서를 보내지 못했어요 · 계약서 목록에서 상태를 확인해 주세요';
const String applicantRejectFailedMessage = '지원을 거절하지 못했어요 · 목록을 새로 고친 뒤 다시 시도해 주세요';

const String confirmCancelUnknownMessage ='확정 취소 결과를 확인하지 못했어요 · 목록에서 상태를 확인해 주세요';
// [12-07 P7-2] 다시 읽기는 진행 중이면 건너뛰거나 실패할 수 있다 — '목록을 다시 불러왔으니'(읽기 성공 단정)를 뺐다.
//   결과 모름 한 줄은 하나로 둔다(호출부·이름은 그대로 · 관리자 확정취소 대화상자도 같은 문구).
const String confirmCancelUnknownReloadedMessage = confirmCancelUnknownMessage;
const String confirmCancelNotFoundMessage = '지원서를 찾을 수 없어 취소하지 않았어요 · 목록을 새로 고쳐 주세요';
const String confirmCancelPermissionMessage = '확정을 취소할 권한이 없어요';
const String confirmCancelRejectedFallback = '확정을 취소하지 못했어요 · 목록을 새로 고친 뒤 다시 시도해 주세요';

/// [impl_59] 확정 취소 한 건의 결과.
///   예전에는 bool 이었다. 서비스가 구체 사유 토스트를 띄운 뒤 false 를 돌려주면, 화면이 일반 실패 안내로 그 사유를 덮었다.
///   이제 서비스는 토스트를 띄우지 않고 사유를 돌려준다 — 안내는 화면이 한 번만 띄운다.
class ConfirmCancelResult {
  final bool success;

  /// 취소됐는지 알 수 없다(시간 초과·연결 끊김·응답 이상). 화면은 실패라고 단정하지 않고 다시 읽은 상태를 보게 한다.
  final bool outcomeUnknown;

  /// details.code 가 있으면 그것, 없으면 HttpsError code(오프라인 = 'offline'). 기록·시험용 — 화면 문구 판별에 쓰지 않는다.
  final String? code;

  /// 사용자에게 보일 한 줄(성공이면 빈 문자열).
  final String message;

  /// [12-06 감사9 A9-02] 서버 권위 판정 — 이 취소가 노쇼 상당(당일·시작 5분 전 이후)으로 기록됐는가(`shouldApplyNoShowPenalty`).
  ///   성공 응답에만 있다. 화면은 자기 추정값 대신 이 값으로 '노쇼 기록' 을 말한다(없으면 추정값).
  final bool? noShowApplied;

  const ConfirmCancelResult._({required this.success, required this.outcomeUnknown, this.code, required this.message, this.noShowApplied});

  const ConfirmCancelResult.succeeded({bool? noShowApplied})
      : this._(success: true, outcomeUnknown: false, message: '', noShowApplied: noShowApplied);

  /// CF 는 성공으로 답했지만 응답이 이상하다(근무자 uid 없음 등) — 결과 모름.
  const ConfirmCancelResult.unknown([String? code])
      : this._(success: false, outcomeUnknown: true, code: code, message: confirmCancelUnknownMessage);

  /// 예외 → 결과. 서버 거절(결과 앎)은 이유를, 시간 초과·모르는 예외는 '결과 모름'을 돌려준다.
  factory ConfirmCancelResult.fromError(Object error) {
    if (error is NetworkOfflineException) {
      return ConfirmCancelResult._(success: false, outcomeUnknown: false, code: 'offline', message: error.message);
    }
    if (error is! FirebaseFunctionsException) return const ConfirmCancelResult.unknown();
    final code = serverRejectCodeOf(error) ?? error.code;
    if (serverOutcomeUnknownCodes.contains(error.code)) return ConfirmCancelResult.unknown(code);
    final message = switch (error.code) {
      ApiCode.notFound => confirmCancelNotFoundMessage,
      ApiCode.permissionDenied => confirmCancelPermissionMessage,
      _ => adminActionErrorMessage(error, fallback: confirmCancelRejectedFallback),
    };
    return ConfirmCancelResult._(success: false, outcomeUnknown: false, code: code, message: message);
  }

  /// 다시 읽기를 시도한 뒤 띄우는 실패 안내 — 결과 모름이면 목록에서 상태를 확인하라고 말한다(다시 읽기 성공은 단정하지 않음 · P7-2).
  String get adminToast => outcomeUnknown ? confirmCancelUnknownReloadedMessage : message;
}

/// [12-06 감사2 F4] 퇴사·계약해지·근무 변경 요청(요청·승인·거절·취소) 실패 한 줄 — 서비스가 false 로 접지 않고 올린 예외를 받는다.
///   연결 계약 확인 미완료 → 다시 시도 · 결과 모름(시간 초과·연결 끊김) → 실패라고 단정하지 않음 · 그 밖 = 보여도 되는 서버 문구 또는 기본 안내.
///   [action] = '퇴사 승인' · '계약해지 요청' 등.
String requestActionErrorMessage(Object error, {required String action}) {
  final truncated = contractScanTruncatedMessageOf(error);
  if (truncated != null) return truncated;
  if (wageActionOutcomeUnknown(error)) return '$action 결과를 확인하지 못했어요 · 목록을 다시 열어 상태를 확인해 주세요';
  return adminActionErrorMessage(error, fallback: '$action하지 못했어요 · 잠시 뒤 다시 시도해 주세요');
}

/// [12-06 감사5 D5-02] 내 서류(신분증 등록·삭제 · 급여 계좌 저장) 실패 한 줄.
///   결과 모름(시간 초과·연결 끊김 · 서버가 실제로는 반영했을 수 있음) → 실패로 단정하지 않는다(호출 화면은 사용자 정보를 다시 읽는다).
///   그 밖 = 보여도 되는 서버 문구(앞 사유 꼬리표 제거 — 국적 미확정·서류 종류 등) 또는 기본 안내.
String documentActionErrorMessage(Object error, {required String action}) {
  if (error is FirebaseFunctionsException && serverOutcomeUnknownCodes.contains(error.code)) return '$action 결과를 확인하지 못했어요 · 화면에서 상태를 확인해 주세요';
  return adminActionErrorMessage(error, fallback: '$action하지 못했어요 · 잠시 뒤 다시 시도해 주세요');
}

/// [12-06 감사5 D5-01] 서류 등록 callable 이 예외 없이 "받지 않음"을 돌려준 경우의 안내(받았으면 null).
///   서버(callableMarkIdCardVerified)는 늦게 도착한 제출·정리 중 경로·탈퇴 진행·동시 서류 분류 변경이면
///   아무것도 쓰지 않고 올린 사진을 치운 뒤 `{success:false, stale:true, reason}` 을 돌려준다 — 성공 안내를 띄우면 안 된다.
String? documentSubmitNotAcceptedMessage(Object? result) {
  if (result is! Map || result['success'] != false) return null;
  return switch (result['reason']) {
    'stale-seq' || 'missing-seq' => '더 나중에 올린 사진이 있어 이 사진은 등록하지 않았어요 · 화면에서 등록 상태를 확인해 주세요',
    'retiring-path' => '정리 중인 사진이라 등록하지 않았어요 · 다시 찍거나 골라 주세요',
    'account-deleting' => '탈퇴가 진행 중인 계정이라 서류를 등록할 수 없어요',
    'nationality-changed' => '방금 다른 서류가 등록돼 이 사진은 등록하지 않았어요 · 화면을 확인한 뒤 다시 올려 주세요',
    _ => '이 사진은 등록하지 않았어요 · 화면을 확인한 뒤 다시 올려 주세요',
  };
}

/// 실패 뒤 목록을 다시 읽어야 하는가 — 결과 모름, 또는 상태가 이미 바뀌어 거절된 경우(이미 처리·해지 진행 중 등).
bool requestActionNeedsReload(Object error) =>
    wageActionOutcomeUnknown(error) ||
    (error is FirebaseFunctionsException &&
        const {ApiCode.failedPrecondition, ApiCode.alreadyExists, ApiCode.notFound}.contains(error.code));

/// [12-06 감사3 #6] 진행 중 공고 한도 거절(`resource-exhausted` · 'MAX_ACTIVE_TO_LIMIT:N') 한 줄 — 생성·공개·재오픈 공용.
///   원문('MAX_ACTIVE_TO_LIMIT:5')을 그대로 띄우지 않는다. 한도 거절이 아니면 null.
String? postingLimitMessageOf(Object error) {
  final raw = error is FirebaseFunctionsException ? (error.message ?? '') : error.toString();
  final m = RegExp(r'MAX_ACTIVE_TO_LIMIT:\s*(\d+)').firstMatch(raw);
  if (m == null) return null;
  return '진행 중인 공고는 최대 ${m.group(1)}개예요 · 다른 공고를 마감한 뒤 다시 시도해 주세요';
}

/// [12-06 감사8 F2·F3] 급여 마감·마감 취소 일괄 결과 한 장 — 서버 `processed`·`alreadyClosed`/`alreadyReopened`(멱등 성공)·
///   `skipped`+`skippedReasons`(건별 사유)를 화면이 같은 방식으로 읽는다. 예전 화면은 건너뛴 건을 모두 '실패 · 다시 시도'로 뭉갰다
///   (이미 마감됨·다른 사업장·정산 잠금·이체 완료는 다시 시도해도 같다).
class WageBatchOutcome {
  final Set<String> doneIds; // 처리됨 + 이미 그 상태(멱등)
  final Map<String, String> skippedReasons; // attendanceId → 사유 코드
  const WageBatchOutcome(this.doneIds, this.skippedReasons);

  /// [requested] 보낸 attendanceId 목록. 서버의 `alreadyClosed`/`alreadyReopened`(멱등 성공)는 skipped 에 없으므로 done 에 든다.
  factory WageBatchOutcome.fromResult(Map<String, dynamic> result, List<String> requested) {
    final skipped = ((result['skipped'] as List?) ?? const []).map((e) => '$e').toSet();
    final rawReasons = result['skippedReasons'];
    final reasons = <String, String>{
      for (final id in skipped)
        id: rawReasons is Map && rawReasons[id] != null ? '${rawReasons[id]}' : 'error',
    };
    final done = requested.where((id) => !skipped.contains(id)).toSet();
    return WageBatchOutcome(done, reasons);
  }
}

/// 건너뛴 사유 코드 → 짧은 안내. 다시 시도해도 같은 사유는 '다시 시도'를 말하지 않는다.
String wageBatchSkipReasonLabel(String reason) {
  // presentation-ok: 서버 일괄 처리의 건너뜀 사유 코드 → 안내 문장(업무 상태 이름·색이 아님)
  switch (reason) {
    case 'notFound':
      return '근태 기록을 찾지 못했어요';
    case 'otherBusiness':
      return '다른 사업장의 근무예요';
    case 'notCalculated':
      return '급여 확정 전이라 마감할 수 없어요';
    case 'no_due_date':
      return '지급 예정일을 정하지 못했어요';
    case 'settlementLocked':
      return '중간정산이 진행 중이라 취소할 수 없어요';
    // presentation-ok: 서버 건너뜀 사유 코드 'transferred'(근태 wageStatus 표시가 아니라 거절 이유 문장)
    case 'transferred':
      return '이미 이체가 끝나 취소할 수 없어요';
    case 'notConfirmed':
      return '마감된 상태가 아니에요';
    default:
      return '처리하지 못했어요 · 잠시 뒤 다시 시도해 주세요';
  }
}

/// [12-06 감사7 F7-04] 탈퇴 시작(PreData) 차단 사유 — 서버가 details.code(새 서버) 또는 문구 머리 `[CODE]`(옛 서버)로
///   알리는 거절이면 그 서버 문장(머리 제거)을 돌려준다. 예전 화면은 모두 '탈퇴 처리를 시작할 수 없습니다'로 뭉개
///   미지급 급여·서명 대기 계약·대표 사업장 같은 **사용자가 풀어야 할 일**을 숨겼다. 그 밖이면 null.
String? deletionBlockMessageOf(Object e) {
  if (e is! FirebaseFunctionsException || e.code != ApiCode.failedPrecondition) return null;
  final m = (e.message ?? '').trim();
  final d = e.details;
  final hasCode = d is Map && d['code'] is String;
  final head = RegExp(r'^\[([A-Z][A-Z0-9_]+)\]\s*').firstMatch(m);
  if (!hasCode && head == null) return null;
  final body = head == null ? m : m.substring(head.end).trim();
  return isUserFacingServerMessage(body) ? body : null;
}
