// [12-06 감사6 N-04] 알림을 '내 근무(근로자)' 맥락으로 열지 '관리' 맥락으로 열지 — 계정 역할이 아니라 알림 기준.
//   서브관리자는 role==USER 이고, 자기가 관리하지 않는 다른 사업장에서는 근로자로 일할 수 있다(서버 apply_to 는
//   관리하는 사업장만 막는다). 예전엔 서브관리자면 모든 알림을 관리자 분기로 보내 — 다른 사업장의 확정 취소·
//   계약해지 등 '내' 알림을 누르면 그 사업장 관리 권한을 검사하다 '접근 권한 없음'으로 끝났다.
import '../models/core/notification_model.dart';

bool notificationOpensAsWorker({
  required bool isUser,
  required bool isSubAdmin,
  required List<String> managedBusinessIds,
  required NotificationModel notification,
}) {
  if (!isUser) return false; // 사업장 관리자·슈퍼관리자
  if (!isSubAdmin) return true; // 일반 근로자
  final category = notification.category;
  if (category == NotificationCategory.admin) return false;
  if (category == NotificationCategory.personal) return true;
  // 분류가 없으면 종류로 본다 — 관리자 전용 종류(kAdminNotifTypes)는 언제나 관리 쪽(소속 아님은 관리 분기가 사유와 함께 막는다).
  if (notification.resolvedCategory == NotificationCategory.admin) return false;
  // 그 밖(양방향 종류): 관리하지 않는 사업장의 알림이면 내 근무 쪽이다.
  final bizId = notification.data?['businessId']?.toString() ?? '';
  return bizId.isNotEmpty && !managedBusinessIds.contains(bizId);
}
