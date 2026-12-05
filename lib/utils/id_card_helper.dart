// lib/utils/id_card_helper.dart
// 신분증 관련 공통 헬퍼

import 'package:flutter/material.dart';
import '../models/core/id_card_access_request_model.dart';
import '../presentation/presentation.dart';
import '../services/firestore_service.dart';
import '../theme/app_colors.dart';
import 'responsive_helper.dart';
import '../utils/toast_helper.dart';
import '../widgets/dialogs/styled_dialog.dart';
import 'server_reject_codes.dart';

/// 신분증 관련 공통 헬퍼
class IdCardHelper {
  
  /// 신분증 상태 일괄 조회
  /// 
  /// [firestoreService] - Firestore 서비스
  /// [requesterId] - 요청자 UID (관리자)
  /// [targetUserIds] - 대상 사용자 UID 목록
  /// 
  /// 반환: {userId: 'approved' | 'pending' | 'none'}
  /// [bundle7] [viaBundle] = 데워진 읽기 묶음으로 판정만 받는다(응답·상태 문자열 같음 · 만료 정리는 비동기 1회).
  static Future<Map<String, String>> loadStatusBatch({
    required FirestoreService firestoreService,
    required String requesterId,
    required List<String> targetUserIds,
    bool viaBundle = false,
  }) async {
    if (targetUserIds.isEmpty) return {};

    try {
      // [PERF-2026-07-21] N × callableCheckIdCardAccess → 단일 callableCheckIdCardAccessBatch
      final accessMap = await firestoreService.checkIdCardAccessBatch(
        requesterId: requesterId,
        targetUserIds: targetUserIds,
        viaBundle: viaBundle,
      );
      return {
        for (final uid in targetUserIds)
          uid: _toStatusString(accessMap[uid]),
      };
    } catch (e) { // err-ok: J14 선택 필드(신분증 배지)만 '확인 불가'(unknown) — 명단·확정 본문은 그대로 · 요청 가능으로 세지 않음
      // 예전에는 {} 라 모든 사람이 '신분증미요청'(요청 가능)으로 보였다. 못 읽은 칸만 모름으로 말한다.
      debugPrint('⚠️ 신분증 상태 조회 실패: $e');
      return {for (final uid in targetUserIds) uid: IdCardBadgeStatus.unknown};
    }
  }

  static String _toStatusString(dynamic access) => statusStringOf(access as IdCardAccessRequestModel?);

  /// 배지·요청 가능 판정용 상태 문자열.
  ///   [impl_58 · server_296 §2] 서버가 approved 를 지금 쓸 수 없어 'revoked' 로 내린 두 이유는 따로 말한다 —
  ///   예전에는 'none'(신분증미요청)으로 보여 요청한 적 없는 사람처럼 읽혔다. 둘 다 다시 요청하면 풀린다(요청 가능).
  ///   [impl_59] 나머지 두 이유(소속 사업장 아님 · 지원서 비확정)도 따로 말한다 — 'revokedNotMember' · 'revokedInactive'.
  ///   요청 가능 여부는 예전('none' = 요청 가능)과 같다: 지금 사업장의 확정 지원서로 새로 요청하면 풀릴 수 있다.
  ///   사유가 없는 revoked 는 예전 그대로 'none'.
  @visibleForTesting
  static String statusStringOf(IdCardAccessRequestModel? access) {
    if (access == null) return 'none';
    if (access.status == IdCardAccessStatus.pending) return 'pending';
    if (access.isValidAccess) return 'approved';
    if (access.status == IdCardAccessStatus.expired) return 'expired';
    if (access.status == IdCardAccessStatus.rejected) return 'rejected';
    if (access.status == IdCardAccessStatus.revoked) {
      if (access.unusableReason == idCardUnusableLegacyAutoGrant) return 'revokedLegacy';
      if (access.unusableReason == idCardUnusableManualGrantExpired) return 'revokedExpired';
      if (access.unusableReason == idCardUnusableNotCurrentMember) return 'revokedNotMember';
      if (access.unusableReason == idCardUnusableApplicationInactive) return 'revokedInactive';
    }
    return 'none';
  }

  /// 신분증 상태 정보 가져오기
  ///   [R5-T2] 상태 → 아이콘·문구·색은 표시 표 `IdCardBadgePresentations`(lib/presentation/id_card_badge_table.dart) 한 곳 —
  ///   예전 switch 9 갈래 + default(→ 'none' 값)와 같은 답(test/presentation/id_card_badge_table_test.dart).
  ///   색을 고른 '왜'(R7-P1-6 §14 · impl_58/59)는 표 파일 머리에 있다.
  static IdCardStatusInfo getStatusInfo(String status) {
    final l = IdCardBadgePresentations.of(status);
    return IdCardStatusInfo(icon: l.icon, label: l.label, color: l.color);
  }
  // ═══════════════════════════════════════════════════════════
  // 일괄 신분증 요청 기능
  // ═══════════════════════════════════════════════════════════

  /// 신분증 열람 요청 가능한 상태인지 확인 (미요청·만료·거절)
  static bool isRequestable(String status) =>
      status == 'none' || status == 'expired' || status == 'rejected' ||
      status == 'revokedLegacy' || status == 'revokedExpired' || // [impl_58] 예전엔 'none' 으로 접혀 요청 가능했다 — 그대로
      status == 'revokedNotMember' || status == 'revokedInactive'; // [impl_59] 같은 이유로 그대로

  /// 신분증 요청 가능한 사용자 필터링
  ///
  /// [statusMap] - {userId: 'approved' | 'pending' | 'none'}
  /// [userIds] - 필터링할 사용자 ID 목록
  ///
  /// 반환: 요청 가능 상태(none/expired/rejected)인 사용자 ID 목록
  // 판정 대기 J42: 시험 전용(앱 호출 0)
  static List<String> filterRequestableUsers({
    required Map<String, String> statusMap,
    required List<String> userIds,
  }) {
    return userIds.where((uid) => isRequestable(statusMap[uid] ?? 'none')).toList();
  }

  /// 일괄 신분증 요청
  /// 
  /// [context] - BuildContext (다이얼로그용)
  /// [firestoreService] - Firestore 서비스
  /// [requester] - 요청자 정보 (현재 로그인한 관리자)
  /// [business] - 사업장 정보
  /// [targets] - 요청 대상 목록 [{uid, name, applicationId?}]
  /// [reason] - 요청 사유
  /// [customReason] - 기타 사유 (reason이 other인 경우)
  /// 
  /// 반환: 성공한 요청 수
  static Future<int> batchRequestIdCard({
    required BuildContext context,
    required FirestoreService firestoreService,
    required Map<String, String> requester,  // {uid, name}
    required Map<String, String> business,   // {id, name}
    required List<Map<String, String>> targets,  // [{uid, name, applicationId?}]
    required IdCardAccessReason reason,
    String? customReason,
  }) async {
    if (targets.isEmpty) return 0;

    int successCount = 0;

    // 루프 중 mounted 체크 없음 — 루프 완료 후 호출부(showBatchRequestDialog)에서 context.mounted 체크로 보호
    for (final target in targets) {
      try {
        final result = await firestoreService.createIdCardAccessRequest(
          requesterId: requester['uid']!,
          requesterName: requester['name']!,
          requesterBusinessId: business['id']!,
          requesterBusinessName: business['name']!,
          targetUserId: target['uid']!,
          targetUserName: target['name']!,
          reason: reason,
          customReason: customReason,
          applicationId: target['applicationId'],
        );

        if (result != null) {
          successCount++;
        }
      } catch (e) {
        debugPrint('⚠️ 신분증 요청 실패: $e');
      }
    }

    return successCount;
  }

  /// 일괄 요청 다이얼로그 표시 (사유 선택 포함)
  /// 
  /// 사용 예:
  /// ```dart
  /// final result = await IdCardHelper.showBatchRequestDialog(
  ///   context: context,
  ///   firestoreService: firestoreService,
  ///   requester: {'uid': user.uid, 'name': user.name},
  ///   business: {'id': businessId, 'name': businessName},
  ///   targets: selectedUsers,
  /// );
  /// if (result > 0) { /* 성공 처리 */ }
  /// ```
  static Future<int> showBatchRequestDialog({
    required BuildContext context,
    required FirestoreService firestoreService,
    required Map<String, String> requester,
    required Map<String, String> business,
    required List<Map<String, String>> targets,
  }) async {
    if (targets.isEmpty) {
      ToastHelper.showWarning('선택된 대상이 없습니다');
      return 0;
    }

    // 1명 vs 여러명 subtitle 분기
    final subtitle = targets.length == 1
        ? '${targets.first['name']}님에게 요청'
        : '${targets.length}명에게 일괄 요청';

    IdCardAccessReason? selectedReason;
    final customReasonController = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          return StyledDialog(
            title: '신분증 열람 요청',
            subtitle: subtitle,
            icon: Icons.badge,
            headerColor: AppColors.brand,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '신분증 열람 사유를 선택해주세요.',
                  style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey600),
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                
                // 사유 선택 목록
                ...IdCardAccessRequestModel.reasonOptions.map((option) {
                  final reason = option['value'] as IdCardAccessReason;
                  final label = option['label'] as String;
                  final isSelected = selectedReason == reason;

                  return Container(
                    margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => setDialogState(() => selectedReason = reason),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: ResponsiveHelper.spacing(context, 16),
                            vertical: ResponsiveHelper.spacing(context, 12),
                          ),
                          decoration: BoxDecoration(
                            color: isSelected ? AppColors.brandSurface : AppColors.surface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected ? AppColors.brand : AppColors.grey300,
                              width: isSelected ? 2 : 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                isSelected ? Icons.radio_button_checked : Icons.radio_button_off,
                                color: isSelected ? AppColors.brand : AppColors.grey400,
                                size: ResponsiveHelper.iconSize(context, 20),
                              ),
                              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                              // [F275-OVF-IDCARD] 큰 글자에서 사유 글이 0.78px 넘침 → 남은 폭 안에서 줄바꿈
                              Flexible(child: Text(
                                label,
                                style: ResponsiveHelper.bodyStyle(context).copyWith(
                                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                                  color: isSelected ? AppColors.brand : AppColors.grey700,
                                ),
                              )),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }),
                
                // 기타 사유 입력
                if (selectedReason == IdCardAccessReason.other) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  TextField(
                    controller: customReasonController,
                    decoration: InputDecoration(
                      hintText: '사유를 입력해주세요',
                      hintStyle: ResponsiveHelper.bodyStyle(context, color: AppColors.grey400),
                      filled: true,
                      fillColor: AppColors.surface,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppColors.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppColors.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppColors.brand, width: 2),
                      ),
                      contentPadding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
                    ),
                    maxLines: 2,
                  ),
                ],
                
                SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                
                // 안내 카드
                Container(
                  padding: ResponsiveHelper.cardPadding(context),
                  decoration: BoxDecoration(
                    color: AppColors.grey100,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.borderLight),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, size: ResponsiveHelper.iconSize(context, 20), color: AppColors.textSecondary),
                      SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                      Expanded(
                        child: Text(
                          '승인 시 7일간 신분증을 열람할 수 있습니다.',
                          style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              StyledDialogButton.cancel(onPressed: () { FocusManager.instance.primaryFocus?.unfocus(); Navigator.pop(dialogContext, false); }),
              StyledDialogButton.primary(
                text: '요청 보내기',
                backgroundColor: AppColors.brand,
                onPressed: selectedReason != null
                    ? () { FocusManager.instance.primaryFocus?.unfocus(); Navigator.pop(dialogContext, true); }
                    : () {},
              ),
            ],
          );
        },
      ),
    );

    if (confirmed != true || selectedReason == null) {
      customReasonController.dispose();
      return 0;
    }

    if (!context.mounted) {
      customReasonController.dispose();
      return 0;
    }

    // 일괄 요청 실행
    final successCount = await batchRequestIdCard(
      context: context,
      firestoreService: firestoreService,
      requester: requester,
      business: business,
      targets: targets,
      reason: selectedReason!,
      customReason: selectedReason == IdCardAccessReason.other 
          ? customReasonController.text 
          : null,
    );

    customReasonController.dispose();

    if (!context.mounted) return successCount;
    if (successCount > 0) {
      ToastHelper.showSuccess('$successCount명에게 신분증 요청을 보냈습니다');
    }

    return successCount;
  }

  /// 신분증 상태 배지 위젯
  /// 
  /// 사용 예:
  /// ```dart
  /// IdCardHelper.buildStatusBadge(context, 'approved')
  /// IdCardHelper.buildStatusBadge(context, idCardStatusMap[user.uid] ?? 'none')
  /// ```
  static Widget buildStatusBadge(BuildContext context, String status) {
    final info = getStatusInfo(status);
    
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: info.color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            info.icon, 
            size: ResponsiveHelper.iconSize(context, 10), 
            color: info.color,
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          // [impl_59] 긴 사유('확정된 근무가 아니라 열람할 수 없어요')가 좁은 폭·큰 글자에서 넘치지 않게 — 남은 폭 안에서 줄을 넘긴다.
          //   배지는 Wrap(지원자 행) 안에 놓이므로 폭이 정해져 있다. 짧은 글은 예전과 같게 한 줄이다.
          Flexible(
            child: Text(
              info.label,
              style: ResponsiveHelper.tinyStyle(context, color: info.color).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

}

/// 신분증 상태 정보 클래스
class IdCardStatusInfo {
  final IconData icon;
  final String label;
  final Color color;

  const IdCardStatusInfo({
    required this.icon,
    required this.label,
    required this.color,
  });
}