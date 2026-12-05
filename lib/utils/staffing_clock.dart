import 'package:flutter/foundation.dart';

import '../time/time.dart';

/// 관리자 인력 화면(공고 카드·업무 상세·업무별 지원자 창)이 "지금"을 읽는 한 곳.
///
///   마감·정원·관계 판정은 모두 현재 시각을 본다. 고정 근무일 픽스처는 그 날이 지나면 같은 화면을
///   "마감"으로 그린다 — 제품이 아니라 시험을 돌린 날짜가 바뀐 것이라, 시험이 시각을 고정할 수 있게 연다.
///   운영에서는 [debugOverride] 가 null 이라 앱 시계([AppClock]) 그대로다.
abstract final class StaffingClock {
  @visibleForTesting
  static DateTime Function()? debugOverride;

  static DateTime now() => debugOverride?.call() ?? AppClock.now();
}
