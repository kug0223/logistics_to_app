// lib/services/auth/restriction_policy.dart
//
// [P-제한A · 판정302 §2-1 · 대표 결정 12-01] 이용 제한 정책의 **한 곳**.
//
//   유한 제한(노쇼 자동 · 관리자 수동 · 출처 불명): 로그인 허용. 막는 것은 **새 근무 약속**뿐이다 —
//     새 지원 · 근무 초대 수락 · 새 확정 · 근무 변경 수락 · 연장 수락(서버 gate 가 거절한다).
//     이미 확정된 근무의 출근·퇴근 · 계약 서명 · 기존 취소 · 본인 기록 보기는 그대로다.
//   기한 없는 제한(서버 경계 KST 9999-01-01 00:00 이후 또는 source=permanent): 계정 정지 — 로그인 거절 유지.
//
//   판정 시각 비교는 서버와 같다: `until > now` 일 때만 제한 중(정각 = 해제).
//   표기는 KST(기기 시간대 무관 · FormatHelper.formatKstDateTimeKorean).

import '../../time/time.dart';
import '../../utils/format_helper.dart';

class RestrictionPolicy {
  RestrictionPolicy._();

  /// 서버 SRV_PERMANENT_RESTRICTION_MS(KST 9999-01-01 00:00)와 같은 절대 시각.
  ///   `year >= 9999` 만 보면 GMT 기기에서 영구 값(9998-12-31T15:00Z)을 놓친다.
  static final int permanentBoundaryMs = DateTime.utc(9998, 12, 31, 15).millisecondsSinceEpoch;

  /// 기한 없는 제한인가(계정 정지 · 로그인 거절 대상).
  static bool isPermanent(DateTime until, [String? source]) =>
      source == 'permanent' || until.millisecondsSinceEpoch >= permanentBoundaryMs;

  /// 지금 제한 중인가(서버와 같은 `until > now`).
  static bool isActive(DateTime? until, {DateTime? now}) =>
      until != null && until.isAfter(now ?? AppClock.now());

  /// 로그인을 막는 제한인가 — 기한 없는 제한만(유한 제한은 로그인 허용).
  static bool blocksLogin(DateTime? until, String? source, {DateTime? now}) =>
      isActive(until, now: now) && isPermanent(until!, source);

  /// 끝나는 시각 표기(KST) — 기한 없는 제한이면 null(날짜로 말하지 않는다).
  static String? endLabel(DateTime until, [String? source]) =>
      isPermanent(until, source) ? null : FormatHelper.formatKstDateTimeKorean(until);

  /// 유한 제한 중에도 되는 일 — 홈 카드 · 지원 준비 · 공고 상세 · FAQ 가 같은 문장을 쓴다.
  static const String stillAllowedLine = '이미 확정된 근무의 출근·퇴근은 그대로 할 수 있어요.';

  /// 유한 제한 중 막히는 일(새 근무 약속).
  static const String blockedLine = '새 지원 · 초대 수락 · 근무 변경 · 연장 수락은 제한이 끝난 뒤에 할 수 있어요.';

  /// 기한 없는 제한 안내(이 계정은 로그인도 거절된다 — 세션이 남아 있을 때만 보인다).
  static const String permanentLine = '이미 확정된 근무도 해제 전까지 출근 체크를 할 수 없어요.';
}
