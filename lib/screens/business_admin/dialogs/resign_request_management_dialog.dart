import 'package:flutter/material.dart';
import '../../../theme/app_colors.dart';
import '../../../models/core/application_model.dart';
import '../../../services/firestore_service.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/dialog_helper.dart';
import '../../../utils/loading_state_mixin.dart';
import '../../../utils/resign_auto_approval.dart';
import '../../../utils/server_reject_codes.dart' show requestActionErrorMessage, requestActionNeedsReload;
import '../../../widgets/common/loading_button.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../widgets/dialogs/styled_dialog.dart';
import '../../../widgets/common/app_empty_state.dart';
import '../../../time/time.dart';
import '../../../presentation/person_name.dart';

/// 퇴사 요청 관리 다이얼로그 (관리자용)
class ResignRequestManagementDialog extends StatefulWidget {
  final String businessId;
  final VoidCallback onChanged;

  const ResignRequestManagementDialog({
    super.key,
    required this.businessId,
    required this.onChanged,
  });

  @override
  State<ResignRequestManagementDialog> createState() =>
      _ResignRequestManagementDialogState();
}

class _ResignRequestManagementDialogState
    extends State<ResignRequestManagementDialog>
    with LoadingStateMixin {
  final FirestoreService _firestoreService = FirestoreService();
  List<_ResignRequestWithUser> _requests = [];

  /// [impl_27a · L48 같은 꼴] 읽기 차례 — 마지막에 시작한 읽기만 목록에 앉는다(늦게 끝난 옛 읽기가 처리 뒤 새 목록을 덮지 않게).
  int _loadGen = 0;

  /// [impl_27a] 한 번이라도 목록을 앉혔는가 — 그 뒤의 다시 읽기(처리 뒤·당겨서 새로고침)는 목록을 지우지 않고
  ///   얇은 진행 표시 + 누르기 잠금으로 보인다. 첫 읽기는 예전처럼 로딩 화면이다.
  bool _hasLoadedOnce = false;

  /// [impl_27a] 진행 중인 읽기 수 — 겹친 읽기에서 먼저 끝난 옛 읽기가 로딩(잠금)을 내리지 않게.
  int _loadsInFlight = 0;

  @override
  void setLoading(bool val) {
    if (val) {
      _loadsInFlight++;
    } else {
      if (_loadsInFlight > 0) _loadsInFlight--;
      if (_loadsInFlight > 0) return;
    }
    super.setLoading(val);
  }

  bool get _reloadingKeepRows => isLoading && _hasLoadedOnce;

  /// 첫 읽기가 실패했다 — 빈 목록('퇴사 요청이 없습니다')이 아니라 실패 화면 + 다시 시도.
  ///   이미 보이던 목록이 있으면 그대로 두고 토스트만(기존 errorMessage).
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _loadResignRequests();
  }

  /// 퇴사 요청 목록 로드
  Future<void> _loadResignRequests() {
    final gen = ++_loadGen;
    return runWithLoading(() async {
    final List<ApplicationModel> applications;
    try {
      applications = await _firestoreService.getResignRequests(
        widget.businessId,
      );
    } catch (_) {
      if (mounted && gen == _loadGen) setState(() => _loadFailed = true);
      rethrow;
    }

    final uniqueUids = applications.map((app) => app.uid).toSet().toList();
    // 퇴사 요청 목록 — 이름·연락처만 쓴다.
    final userMap = await _firestoreService.getUsersBatch(
      uniqueUids, businessId: widget.businessId,
      purpose: FirestoreService.purposeWorkerDirectory);

    final results = applications.map((app) {
      final user = userMap[app.uid];
      return _ResignRequestWithUser(
        application: app,
        userName: PersonName.worker(user?.name),
        userPhone: user?.effectivePhone ?? '전화번호 없음',
      );
    }).toList();

    results.sort((a, b) {
      final aDate = a.application.resignRequestedAt;
      final bDate = b.application.resignRequestedAt;
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });

    if (!mounted || gen != _loadGen) return; // 더 늦게 시작한 읽기가 있다
    setState(() {
      _requests = results;
      _hasLoadedOnce = true;
      _loadFailed = false;
    });
    debugPrint('✅ 퇴사 요청 ${results.length}건 로드 완료');
  }, errorTag: '퇴사 요청 로드', errorMessage: '요청 목록을 불러올 수 없습니다');
  }

  @override
  Widget build(BuildContext context) {
    return AppModalShell(
      children: [
        AppModalHeader(
          title: '퇴사 요청 관리',
          onClose: () => Navigator.pop(context),
        ),
        // [impl_27a] 처리 뒤 다시 읽는 중 — 목록은 그대로, 얇은 진행 표시 + 누르기 잠금.
        if (_reloadingKeepRows)
          const LinearProgressIndicator(key: ValueKey('resign-refresh-after-mutation'), minHeight: 2),
        Expanded(
          child: AbsorbPointer(
            absorbing: _reloadingKeepRows,
            child: isLoading && !_hasLoadedOnce
              ? const LoadingWidget()
              : (_loadFailed && !_hasLoadedOnce)
                  ? AppEmptyState(
                      key: const ValueKey('resign-load-failed'),
                      icon: Icons.error_outline,
                      title: '퇴사 요청을 불러오지 못했어요',
                      subtitle: '잠시 뒤 다시 시도해 주세요.',
                      action: TextButton(onPressed: _loadResignRequests, child: const Text('다시 시도')),
                    )
              : _requests.isEmpty
                  ? _buildEmptyState()
                  : Builder(builder: (context) {
                      final now = AppClock.now();
                      return ListView.builder(
                        padding: ResponsiveHelper.cardPadding(context),
                        itemCount: _requests.length,
                        itemBuilder: (context, index) =>
                            RepaintBoundary(child: _buildRequestCard(_requests[index], now)),
                      );
                    }),
          ),
        ),
      ],
    );
  }

  /// 빈 상태
  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.inbox, 
            size: ResponsiveHelper.iconSize(context, 64),  // ⭐ 변경
            color: Theme.of(context).disabledColor,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),  // ⭐ 변경
          Text(
            '퇴사 요청이 없습니다',
            style: ResponsiveHelper.subtitleStyle(  // ⭐ 변경
              context,
              color: Theme.of(context).textTheme.bodySmall?.color,
            ),
          ),
        ],
      ),
    );
  }

  /// 요청 카드
  Widget _buildRequestCard(_ResignRequestWithUser item, DateTime now) {
    final app = item.application;
    // [D3-RETRO-EXCLUDE] 소급 요청은 자동 승인되지 않는다 — 일정은 서버와 같은 식으로 정한다.
    final plan = ResignAutoApproval.of(
      requestedAt: app.resignRequestedAt,
      requestDate: app.resignRequestDate,
      now: now,
    );
    final isUrgent = plan.isUrgent;
    final planText = plan.adminCardText;

    return Container(
      margin: EdgeInsets.only(
        bottom: ResponsiveHelper.spacing(context, 12),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isUrgent
              ? AppColors.error.withValues(alpha: 0.4)
              : AppColors.grey200,
          width: isUrgent ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: ResponsiveHelper.cardPadding(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 근무자 정보
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: Theme.of(context).primaryColor.withValues(alpha: 0.2),
                  child: Text(
                    item.userName.isNotEmpty ? item.userName[0] : '?',
                    style: ResponsiveHelper.bodyStyle(context).copyWith(  // ⭐ 변경
                      color: Theme.of(context).primaryColor,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),  // ⭐ 변경
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.userName,
                        style: ResponsiveHelper.subtitleStyle(context).copyWith(  // ⭐ 변경
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        item.userPhone,
                        style: ResponsiveHelper.smallStyle(  // ⭐ 변경
                          context,
                          color: Theme.of(context).textTheme.bodySmall?.color,
                        ),
                      ),
                    ],
                  ),
                ),
                // 긴급 배지
                if (isUrgent)
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 8),  // ⭐ 변경
                      vertical: ResponsiveHelper.spacing(context, 4),  // ⭐ 변경
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: AppColors.error.withValues(alpha: 0.5)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.warning, 
                          size: ResponsiveHelper.iconSize(context, 14),  // ⭐ 변경
                          color: AppColors.error,
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 4)),  // ⭐ 변경
                        Text(
                          '긴급',
                          style: ResponsiveHelper.tinyStyle(  // ⭐ 변경
                            context,
                            color: AppColors.error,
                          ).copyWith(fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),  // ⭐ 변경

            // 근무 정보
            Container(
              padding: ResponsiveHelper.cardPadding(context),  // ⭐ 변경
              decoration: BoxDecoration(
                color: AppColors.grey50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildInfoRow(Icons.business, '사업장', app.businessName),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                  _buildInfoRow(
                    Icons.calendar_today,
                    '근무 기간',
                    app.workPeriodDisplay,
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                  if (app.workDaysDisplay != null)
                    _buildInfoRow(
                      Icons.event_repeat,
                      '근무 요일',
                      app.workDaysDisplay!,
                    ),
                ],
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),  // ⭐ 변경

            // 퇴사 요청 정보
            Container(
              padding: ResponsiveHelper.cardPadding(context),  // ⭐ 변경
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.warning.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.exit_to_app,
                        size: ResponsiveHelper.iconSize(context, 16),  // ⭐ 변경
                        color: AppColors.warning,
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                      Text(
                        '퇴사 희망일: ${app.resignRequestDate != null ? Kst.format(app.resignRequestDate!, 'yyyy년 M월 d일') : '날짜 미지정'}',
                        style: ResponsiveHelper.bodyStyle(  // ⭐ 변경
                          context,
                          color: AppColors.warning,
                        ).copyWith(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                  Row(
                    children: [
                      Icon(
                        Icons.schedule, 
                        size: ResponsiveHelper.iconSize(context, 16),  // ⭐ 변경
                        color: AppColors.warning,
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                      Text(
                        '요청일: ${app.resignRequestedAt != null ? Kst.format(app.resignRequestedAt!, 'M월 d일 HH:mm') : '-'}',
                        style: ResponsiveHelper.smallStyle(  // ⭐ 변경
                          context,
                          color: AppColors.warning,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                  Row(
                    children: [
                      Icon(
                        isUrgent ? Icons.warning : Icons.info_outline,
                        size: ResponsiveHelper.iconSize(context, 16),  // ⭐ 변경
                        color: isUrgent ? AppColors.error : AppColors.warning,
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                      Expanded(
                        child: Text(
                          planText,
                          style: ResponsiveHelper.smallStyle(  // ⭐ 변경
                            context,
                            color: isUrgent ? AppColors.error : AppColors.warning,
                          ).copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),  // ⭐ 변경

            // 승인/거절 버튼
            Row(
              children: [
                Expanded(
                  child: LoadingButton.outlined(
                    text: '거절',
                    icon: Icons.cancel,
                    borderColor: AppColors.error,
                    foregroundColor: AppColors.error,
                    onPressed: () async => _handleReject(item),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                Expanded(
                  child: LoadingButton.success(
                    text: '승인',
                    icon: Icons.check_circle,
                    onPressed: () async => _handleApprove(item),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 정보 행
  Widget _buildInfoRow(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(
          icon, 
          size: ResponsiveHelper.iconSize(context, 14),  // ⭐ 변경
          color: Theme.of(context).textTheme.bodySmall?.color,
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
        Text(
          '$label: ',
          style: ResponsiveHelper.smallStyle(  // ⭐ 변경
            context,
            color: Theme.of(context).textTheme.bodySmall?.color,
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: ResponsiveHelper.smallStyle(context).copyWith(  // ⭐ 변경
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  /// 승인 처리
  // LoadingButton이 onPressed Future를 await해 _internalLoading=true 유지 — 이중 탭 자동 방지됨
  Future<void> _handleApprove(_ResignRequestWithUser item) async {
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '퇴사 승인',
      message:
          '${item.userName}님의 퇴사를 승인하시겠습니까?\n\n'
          '퇴사일: ${item.application.resignRequestDate != null ? Kst.format(item.application.resignRequestDate!, 'yyyy년 M월 d일') : '미지정'}\n\n'
          '승인 후에는 취소할 수 없습니다.',
      confirmText: '승인',
      // [DU309] 취소할 수 없는 퇴사 확정: 책임 실행의 errorDark.
      confirmColor: AppColors.errorDark,
    );

    if (!confirmed || !mounted) return;

    try {
      final success = await _firestoreService.approveResignation(
        applicationId: item.application.id,
      );

      if (success && mounted) {
        ToastHelper.showSuccess('퇴사가 승인되었습니다.');
        widget.onChanged();
        await _loadResignRequests();
      }
    } catch (e) {
      debugPrint('❌ 퇴사 승인 실패: $e');
      if (mounted) {
        // [12-06 감사2 F4] 이미 처리됨·자동 승인됨·결과 모름은 목록을 다시 읽어 보여 준다.
        ToastHelper.showError(requestActionErrorMessage(e, action: '퇴사 승인'));
        if (requestActionNeedsReload(e)) await _loadResignRequests();
      }
    }
  }

  /// 거절 처리
  // LoadingButton이 onPressed Future를 await해 _internalLoading=true 유지 — 이중 탭 자동 방지됨
  Future<void> _handleReject(_ResignRequestWithUser item) async {
    final reason = await DialogHelper.showTextInput(
      context,
      title: '퇴사 거절 사유',
      message: '${item.userName}님의 퇴사 요청을 거절하는 이유를 입력해주세요.',
      hintText: '거절 사유를 입력하세요',
      maxLines: 3,
      maxLength: 200,
      confirmText: '거절',
      confirmColor: AppColors.error,
      icon: Icons.cancel,
      iconColor: AppColors.error,
      validator: (value) {
        if (value == null || value.isEmpty) {
          ToastHelper.showWarning('거절 사유를 입력해주세요.');
          return false;
        }
        return true;
      },
    );

    if (reason == null || reason.isEmpty || !mounted) return;

    try {
      final success = await _firestoreService.rejectResignation(
        applicationId: item.application.id,
        rejectReason: reason,
      );

      if (success && mounted) {
        ToastHelper.showSuccess('퇴사 요청이 거절되었습니다.');
        widget.onChanged();
        await _loadResignRequests();
      }
    } catch (e) {
      debugPrint('❌ 퇴사 거절 실패: $e');
      if (mounted) {
        ToastHelper.showError(requestActionErrorMessage(e, action: '퇴사 거절'));
        if (requestActionNeedsReload(e)) await _loadResignRequests();
      }
    }
  }
}

/// 퇴사 요청 + 사용자 정보
class _ResignRequestWithUser {
  final ApplicationModel application;
  final String userName;
  final String userPhone;

  _ResignRequestWithUser({
    required this.application,
    required this.userName,
    required this.userPhone,
  });
}