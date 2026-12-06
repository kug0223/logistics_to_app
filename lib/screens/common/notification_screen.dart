import 'dart:async';
import '../../utils/notification_audience.dart';
import '../../utils/server_reject_codes.dart' show actionErrorMessage, actionOutcomeUnknown;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/notification_provider.dart';
import '../../models/core/notification_model.dart';
import 'document_management_screen.dart';
import '../../widgets/common/notification_card.dart';
import '../../utils/notification_retention.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/format_helper.dart';
import '../../utils/toast_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../providers/user_provider.dart';
// 네비게이션 대상 화면들
import '../user/my_applications_screen.dart';
import '../user/interim_settlement_result_destination.dart';
import '../user/worker_notification_destination.dart'; // [12-06 FSM P7] 근로자 알림 목적지(푸시와 한 벌)
import '../user/my_schedule_screen.dart';
import '../user/user_contracts_screen.dart';
import '../user/dialogs/my_requests_dialog.dart';
import '../business_admin/jobs_root_screen.dart';
import '../business_admin/member_management_screen.dart';
import '../contract/contract_sign_screen.dart';
import '../../api/alfit_api.dart';
import '../../permissions/admin_permissions.dart';
import '../../time/time.dart';
import 'notification_screen_reads.dart';
import '../../models/core/to_model.dart';
import '../../models/core/work_detail_model.dart';
import '../../models/ui/admin_to_list_ui_models.dart';
import '../business_admin/dialogs/work_applicants_dialog.dart';
import '../../business_scope/admin_scoped_dialogs.dart'; // [R6-T2 · J11 D13] 알림 대상 사업장으로 대화상자 열기
import '../business_admin/dialogs/schedule_request_management_dialog.dart'; // [PATCH-NOTIF-B1]
import '../business_admin/dialogs/resign_request_management_dialog.dart';    // [PATCH-NOTIF-B1]
import '../../models/core/employment_contract_model.dart';
import '../../services/contract_service.dart';
import '../../services/member_service.dart';
import '../../theme/app_colors.dart';
import '../../widgets/common/app_empty_state.dart';
import '../../widgets/common/loading_widget.dart';
import '../business_admin/admin_review_list_screen.dart';
import '../user/my_reviews_screen.dart';
import '../business_admin/admin_contract_management_screen.dart';
import '../../services/monthly_review_service.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/review_request_model.dart';
import '../../models/core/user_model.dart';
import '../../widgets/dialogs/monthly_review_dialog.dart';
import '../../widgets/dialogs/business_review_dialog.dart';
import '../../models/core/business_model.dart';
import '../../services/firestore_service.dart';
import '../../services/auth_service.dart';
import '../../widgets/dialogs/worker_detail_dialog.dart';
import '../../widgets/dialogs/styled_dialog.dart';
import '../../models/core/business_member_model.dart';
import '../user/user_tab_scope.dart';                   // [Phase 8.1C] toMatch fallback → tab 1
import 'job_posting_screen.dart';                       // [Phase 8.1C] toMatch 공고 상세
import '../business_admin/payroll/payroll_payment_dashboard_screen.dart'; // [FCM-ROUTE-01]
import '../../utils/admin_tab_switcher.dart';           // [FCM-ROUTE-01] Settlement tab canonical routing
import '../super_admin/noshow_pending_review_screen.dart'; // [NS-PENDING-DEST]
// [ISG2-REFRESH] 알림에서 연 명단에서의 변경도 다른 화면에 알린다.
import '../../controllers/workforce_controller.dart';

part 'notification_screen_tap.dart';
part 'notification_screen_destinations.dart';

// ════════════════════════════════════════════════════════════════════════
// 관리자 알림 접근 검증 결과 — 클릭 시점에 멤버십·권한을 재확인한다.
//
// [설계] 알림은 최대 30일 보존되므로 "알림 발송 시 권한" ≠ "클릭 시 권한".
// 4-layer defense:
//   1. 알림 category 분류 (Phase 2 explicit field)
//   2. 알림함 탭별 필터 (개인/관리 탭)
//   3. 클릭 시점 멤버십 + Permission 재검증 (이 enum·헬퍼가 담당)
//   4. 각 화면 내부 Firestore rules (최종 방어)
// ════════════════════════════════════════════════════════════════════════
enum _AdminAccessResult {
  allowed,           // 접근 허용
  noBusinessAccess,  // businessId가 현재 subAdminBusinessIds에 없음
  noPermission,      // 멤버십 있으나 현재 MemberPermissions 없음
  noBusinessId,      // businessId 필수이나 알림 data에 누락
  invalidContext,    // 순수 USER가 관리자 전용 알림을 탭

  /// [CROSS-DOMAIN-R5.1A] 권한을 **확인하지 못했다** — 없는 것과 다르다.
  ///
  /// 조회 실패를 noPermission으로 합치면, 권한이 멀쩡한 관리자에게
  /// "권한이 없습니다"라고 말하게 된다. 진입은 여전히 막되(fail-closed)
  /// 이유는 사실대로 말하고 다시 시도할 수 있게 한다.
  permissionUnknown,
}

/// 알림 목록 화면 (전체 / 미읽음 탭)
class NotificationScreen extends StatefulWidget {
  /// [POSTING-V2-03A.1] FCM tap payload — 열리자마자 canonical dispatcher로 보낸다.
  ///
  /// _navigateToNotificationScreen()은 알림 목록만 열 뿐 payload를 dispatch하지
  /// 않는다. 그래서 FCM이 여기로 위임하면 사용자가 같은 알림을 한 번 더 눌러야
  /// 정확한 대상에 도달했다. 이 필드가 있으면 기존 _handleNotificationTap을
  /// 그대로 태워 destination·권한 검증을 한 경로로 수렴시킨다.
  /// 새 라우팅 로직을 복제하지 않는다.
  final Map<String, dynamic>? autoDispatchPayload;

  const NotificationScreen({super.key, this.autoDispatchPayload});

  @override
  State<NotificationScreen> createState() => _NotificationScreenState();
}

class _NotificationScreenState extends State<NotificationScreen> {
  bool _isHandlingTap = false;
  bool _isMarkingAllRead = false;
  /// 미읽음만 보기 토글 — 탭이 아닌 필터 칩으로 전역 적용
  bool _showUnreadOnly = false;

  /// 현재 열려 있는 카드의 ID를 공유하는 노티파이어.
  /// 값이 바뀌면 해당 ID가 아닌 모든 카드가 listener를 통해 자동으로 닫힌다.
  final ValueNotifier<String?> _openCardId = ValueNotifier<String?>(null);

  /// 다른 화면에서 돌아올 때 열린 카드를 닫기 위한 secondary animation 참조.
  Animation<double>? _secondaryAnimation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _secondaryAnimation = ModalRoute.of(context)?.secondaryAnimation;
      _secondaryAnimation?.addStatusListener(_onSecondaryAnimationStatus);
      _dispatchInitialPayload();
    });
  }

  /// [POSTING-V2-03A.1] FCM payload를 기존 tap handler로 그대로 흘린다.
  ///
  /// id는 payload의 `notificationId` — onNotificationCreated(CF)가 Firestore
  /// 문서를 만들면서 fcmData 첫 필드로 싣는 **그 문서의 id**다. 덕분에 FCM으로
  /// 열어도 알림함에서 누른 것과 같은 문서가 읽음 처리된다.
  /// 없으면 빈 문자열로 두어 읽음 처리를 건너뛴다 — 어느 문서인지 추측해서
  /// 엉뚱한 알림을 읽음 처리하지 않는다.
  Future<void> _dispatchInitialPayload() async {
    final payload = widget.autoDispatchPayload;
    if (payload == null || payload.isEmpty) return;
    final rawType = (payload['type'] ?? payload['screen'])?.toString();
    if (rawType == null || rawType.isEmpty) return;
    if (!mounted) return;
    final provider = context.read<NotificationProvider>();
    final synthetic = NotificationModel.fromMap({
      'userId': context.read<UserProvider>().currentUser?.uid ?? '',
      'type': rawType,
      'title': '',
      'body': '',
      'data': payload,
      // [12-06 FSM P7 N09] 서버가 푸시에 싣는 분류(category)를 보존 — 맥락 판정 순서 category > type > 사업장 관계.
      if (payload['category'] != null) 'category': payload['category'],
    }, payload['notificationId']?.toString() ?? '');
    await _handleNotificationTap(context, synthetic, provider);
  }

  /// 위에 올린 화면(detail, dialog 등)이 pop될 때 열린 카드를 닫는다.
  void _onSecondaryAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      _openCardId.value = null;
    }
  }

  @override
  void dispose() {
    _secondaryAnimation?.removeStatusListener(_onSecondaryAnimationStatus);
    _openCardId.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<NotificationProvider>(
      builder: (context, provider, _) {
        final isSubAdmin = context.select<UserProvider, bool>((p) => p.isSubAdmin);
        if (provider.loadMoreFailed) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && provider.loadMoreFailed) {
              ToastHelper.showError('알림을 더 불러오지 못했습니다');
              provider.clearLoadMoreError();
            }
          });
        }

        // 모두 읽음 액션 버튼 — 흰색 배경이므로 Primary 색상으로
        // [.66] 목록을 못 불러왔으면 남은 미읽음은 이전 값이다 — 오류 화면 위에 '모두 읽음'을 두지 않는다.
        final markAllReadAction = provider.hasUnread && !provider.hasError
            ? TextButton(
                onPressed: _isMarkingAllRead
                    ? null
                    : () async {
                        setState(() => _isMarkingAllRead = true);
                        try {
                          final ok = await provider.markAllAsRead();
                          if (!mounted) return;
                          if (ok) {
                            ToastHelper.showSuccess('모든 알림을 읽음 처리했습니다');
                          } else {
                            ToastHelper.showError('읽음 처리에 실패했습니다');
                          }
                        } catch (e) {
                          debugPrint('❌ 전체 읽음 처리 오류: $e');
                          if (mounted) ToastHelper.showError('읽음 처리에 실패했습니다');
                        } finally {
                          if (mounted) setState(() => _isMarkingAllRead = false);
                        }
                      },
                child: Text(
                  '모두 읽음',
                  style: ResponsiveHelper.smallStyle(
                    context,
                    color: Theme.of(context).primaryColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            : null;

        // 공통 AppBar 빌더
        AppBar buildAppBar({Widget? bottom}) => AppBar(
          backgroundColor: AppColors.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 1,
          shadowColor: AppColors.grey200,
          iconTheme: const IconThemeData(color: AppColors.textPrimary),
          title: Text(
            '알림',
            style: ResponsiveHelper.titleStyle(context, color: AppColors.textPrimary),
          ),
          titleSpacing: 4,
          actions: [
            if (markAllReadAction != null) markAllReadAction,
            const SizedBox(width: 4),
          ],
          bottom: bottom as PreferredSizeWidget?,
        );

        // ── SubAdmin: 3탭 (전체 / 내 알림 / 관리 알림) ───────────────────
        if (isSubAdmin) {
          final unreadPersonal = provider.unreadNotifications
              .where((n) => n.resolvedCategory != NotificationCategory.admin)
              .length;
          final unreadAdmin = provider.unreadNotifications
              .where((n) => n.resolvedCategory == NotificationCategory.admin)
              .length;

          return DefaultTabController(
            length: 3,
            child: Scaffold(
              backgroundColor: AppColors.background, // [DU242] 앱 공통 화면 바탕
              appBar: buildAppBar(
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(48),
                  child: ColoredBox(
                    color: AppColors.surface,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TabBar(
                          labelColor: Theme.of(context).primaryColor,
                          unselectedLabelColor: AppColors.textSecondary, // [DU242]
                          indicatorColor: Theme.of(context).primaryColor,
                          indicatorWeight: 2.0,
                          indicatorSize: TabBarIndicatorSize.tab,
                          dividerColor: Colors.transparent,
                          labelStyle: ResponsiveHelper.smallStyle(
                            context,
                            fontWeight: FontWeight.w600,
                          ),
                          unselectedLabelStyle: ResponsiveHelper.smallStyle(context),
                          tabs: [
                            _buildTab('전체', provider.unreadCount),
                            _buildTab('내 알림', unreadPersonal),
                            _buildTab('관리 알림', unreadAdmin),
                          ],
                        ),
                        Divider(height: 1, color: AppColors.grey200),
                      ],
                    ),
                  ),
                ),
              ),
              body: _buildBody(context, provider, isSubAdmin: true),
            ),
          );
        }

        // ── Pure USER / BUSINESS_ADMIN: 단일 목록, 탭 없음 ───────────────
        return Scaffold(
          backgroundColor: AppColors.background, // [DU242] 앱 공통 화면 바탕
          appBar: buildAppBar(),
          body: _buildBody(context, provider, isSubAdmin: false),
        );
      },
    );
  }

  /// 미읽음 수 배지가 붙은 탭 위젯 — count 0이면 배지 표시 안 함
  Widget _buildTab(String label, int unreadCount) {
    return Tab(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // [R8-HYGIENE §4] 제약 없는 `Text` 였다. SubAdmin 3탭에 미읽음 배지가
          //   함께 붙으면 360dp 에서 3px 넘쳤다(실측). 넘친 쪽은 배지이고,
          //   배지는 숫자라 줄일 수 없다 — 줄여야 하는 쪽은 라벨이다.
          //   배지가 없을 때의 모양은 그대로다(Flexible 은 내용 크기로 접힌다).
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (unreadCount > 0) ...[
            const SizedBox(width: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.errorDark, // [DU242] 흰 숫자 6.57(이전 error 위 3.68)
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '$unreadCount',
                style: const TextStyle(
                  color: AppColors.textOnDark,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    NotificationProvider provider, {
    required bool isSubAdmin,
  }) {
    if (provider.isLoading) {
      return const LoadingWidget(message: '알림 불러오는 중...');
    }
    if (provider.hasError) {
      return _buildErrorState(context, provider);
    }

    // rebuild당 AppClock.now() 한 번만 계산
    final now = AppClock.now();

    // 미읽음 필터 토글 칩
    final toggleChip = _buildUnreadToggle(context, provider.unreadCount);

    if (isSubAdmin) {
      // ── SubAdmin: 3탭 (전체 / 내 알림 / 관리 알림) + 미읽음 토글 ───────
      // 전체 풀에 미읽음 필터 먼저 적용 후 탭별 분기
      final base = _showUnreadOnly ? provider.unreadNotifications : provider.notifications;
      final personalNotifs = base
          .where((n) => n.resolvedCategory != NotificationCategory.admin)
          .toList();
      final adminNotifs = base
          .where((n) => n.resolvedCategory == NotificationCategory.admin)
          .toList();

      return Column(
        children: [
          toggleChip,
          Expanded(
            child: TabBarView(
              children: [
                _buildList(
                  context, provider, base,
                  grouped: _buildGroupedItems(base, now),
                  emptyMessage: _showUnreadOnly ? '새로운 알림이 없습니다' : '알림이 없습니다',
                  emptySubtitle: _showUnreadOnly
                      ? '모든 알림을 확인했어요.'
                      : '새로운 알림이 오면 여기에서 확인할 수 있어요.',
                  hasMore: _showUnreadOnly ? false : provider.hasMore,
                  isLoadingMore: _showUnreadOnly ? false : provider.isLoadingMore,
                  onLoadMore: _showUnreadOnly ? null : provider.loadMore,
                  showLoadMoreHint: _showUnreadOnly && provider.hasMore,
                ),
                _buildList(
                  context, provider, personalNotifs,
                  grouped: _buildGroupedItems(personalNotifs, now),
                  emptyMessage: _showUnreadOnly ? '새로운 알림이 없습니다' : '개인 알림이 없습니다',
                  emptySubtitle: _showUnreadOnly ? '모든 알림을 확인했어요.' : null,
                  hasMore: false,
                  showLoadMoreHint: provider.hasMore,
                ),
                _buildList(
                  context, provider, adminNotifs,
                  grouped: _buildGroupedItems(adminNotifs, now),
                  emptyMessage: _showUnreadOnly ? '새로운 알림이 없습니다' : '관리 알림이 없습니다',
                  emptySubtitle: _showUnreadOnly ? '모든 알림을 확인했어요.' : null,
                  hasMore: false,
                  showLoadMoreHint: provider.hasMore,
                ),
              ],
            ),
          ),
        ],
      );
    }

    // ── Pure USER / BUSINESS_ADMIN: 단일 목록 + 미읽음 토글 ─────────────
    final notifs = _showUnreadOnly ? provider.unreadNotifications : provider.notifications;

    return Column(
      children: [
        toggleChip,
        Expanded(
          child: _buildList(
            context, provider, notifs,
            grouped: _buildGroupedItems(notifs, now),
            emptyMessage: _showUnreadOnly ? '새로운 알림이 없습니다' : '알림이 없습니다',
            emptySubtitle: _showUnreadOnly
                ? '모든 알림을 확인했어요.'
                : '새로운 알림이 오면 여기에서 확인할 수 있어요.',
            hasMore: _showUnreadOnly ? false : provider.hasMore,
            isLoadingMore: _showUnreadOnly ? false : provider.isLoadingMore,
            onLoadMore: _showUnreadOnly ? null : provider.loadMore,
            showLoadMoreHint: _showUnreadOnly && provider.hasMore,
          ),
        ),
      ],
    );
  }

  /// 미읽음만 보기 필터 칩 — 모든 역할에서 탭 대신 사용
  Widget _buildUnreadToggle(BuildContext context, int unreadCount) {
    return Padding(
      padding: EdgeInsets.only(
        left: ResponsiveHelper.spacing(context, 12),
        right: ResponsiveHelper.spacing(context, 12),
        top: ResponsiveHelper.spacing(context, 6),
        bottom: ResponsiveHelper.spacing(context, 2),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FilterChip(
          label: const Text('미읽음만'),
          selected: _showUnreadOnly,
          onSelected: (val) => setState(() => _showUnreadOnly = val),
          // 활성 시 Blue 체크 + 연한 Blue 배경 — 빨간색(삭제/오류 의미)은 사용하지 않음
          // [DU242] 하드코딩 색 → 토큰. 선택은 대표색(brand), 기본은 흰 바탕·얇은 테두리·보조 글자.
          showCheckmark: true,
          checkmarkColor: AppColors.brand,
          backgroundColor: AppColors.surface,
          selectedColor: AppColors.brandSurface,
          side: BorderSide(
            color: _showUnreadOnly ? AppColors.brand : AppColors.grey200,
          ),
          labelStyle: ResponsiveHelper.smallStyle(
            context,
            color: _showUnreadOnly ? AppColors.brand : AppColors.textSecondary,
            fontWeight: _showUnreadOnly ? FontWeight.w600 : FontWeight.w400,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 4),
          ),
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }

  /// 날짜 기준으로 섹션 헤더(String) + 알림(NotificationModel) 혼합 리스트 생성
  /// [R7-P1-8 §18] 알림을 치우고, 되돌릴 기회를 준다.
  ///
  /// SnackBar를 쓴다 — 토스트에는 누를 곳이 없다. 되돌릴 수 있다고 말하면서
  /// 되돌릴 수단을 주지 않으면 말만 남는다.
  ///
  /// 이 흐름은 domain state를 전혀 건드리지 않는다. 지워지는 것은 알림
  /// 문서 하나이고, 그것이 가리키던 계약·지원서·근무는 그대로 있다
  /// (Notification != Task). 그래서 Undo도 알림만 되돌린다.
  void _deleteWithUndo(
    BuildContext context,
    NotificationModel notification,
    NotificationProvider provider,
  ) {
    provider.deleteNotificationDeferred(notification.id);
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: const Text('알림이 삭제되었습니다'),
        // [R7-P1-PRODUCT] 유예 창보다 **조금 짧게** 둔다.
        //
        //   같은 5초로 두었더니, 커밋 타이머가 SnackBar보다 먼저 시작하는
        //   만큼 마지막 몇 백 밀리초 동안 `실행 취소`가 화면에 보이는데
        //   눌러도 `이미 삭제되어 되돌릴 수 없습니다`가 뜨는 구간이 생겼다.
        //   사실을 말하고는 있지만, 누를 수 없는 버튼을 보여 주는 것은
        //   되돌릴 수 있다고 말해 놓고 지키지 않는 것과 같다.
        //
        //   버튼이 사라진 뒤에 커밋되도록 순서를 고정한다.
        duration: NotificationProvider.undoWindow -
            const Duration(milliseconds: 600),
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: '실행 취소',
          onPressed: () {
            final ok = provider.undoDeleteNotification(notification.id);
            if (!mounted) return;
            // 창이 지났으면 정말 지워졌다 — 취소했다고 말하지 않는다.
            if (!ok) ToastHelper.showWarning('이미 삭제되어 되돌릴 수 없습니다');
          },
        ),
      ),
    );
  }

  List<Object> _buildGroupedItems(
          List<NotificationModel> notifications, DateTime now) =>
      buildNotificationGroups(notifications, now);

  Widget _buildSectionHeader(BuildContext context, String label) {
    // [R7-P1.1] `날짜 확인 불가`는 시간 그룹이 아니다 — 더 약하게 그린다.
    //   시간 그룹들과 같은 무게로 보이면 그것도 하나의 시간대처럼 읽힌다.
    final isUnknownTime = label == kUnknownTimeGroup;
    // [DU242] 날짜 묶음 제목 — 관리자 홈(S010)·관리 탭과 같은 16 bold 본문색, 카드 왼쪽 선에서 4 들여쓴다.
    //   '날짜 확인 불가'는 시간 그룹보다 약하게(13 보조색)는 그대로 두되 읽히는 색으로 올린다.
    return Padding(
      padding: EdgeInsets.only(
        left: ResponsiveHelper.spacing(context, 4),
        right: ResponsiveHelper.spacing(context, 4),
        top: ResponsiveHelper.spacing(context, 12),
        bottom: ResponsiveHelper.spacing(context, 8),
      ),
      child: isUnknownTime
          ? Row(
              children: [
                Icon(Icons.help_outline,
                    size: ResponsiveHelper.iconSize(context, 13),
                    color: AppColors.textSecondary),
                SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                Flexible(
                  child: Text(
                    label,
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.textSecondary),
                  ),
                ),
              ],
            )
          : Text(
              label,
              style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.textPrimary),
            ),
    );
  }

  Widget _buildList(
    BuildContext context,
    NotificationProvider provider,
    List<NotificationModel> notifications, {
    required List<Object> grouped,
    String emptyMessage = '알림이 없습니다',
    String? emptySubtitle,
    bool hasMore = false,
    bool isLoadingMore = false,
    VoidCallback? onLoadMore,
    bool showLoadMoreHint = false,
  }) {
    if (notifications.isEmpty) {
      return AppEmptyState(
        icon: Icons.notifications_none,
        title: emptyMessage,
        subtitle: emptySubtitle,
        subtitleColor: AppColors.textSecondary, // [DU242] 공용 기본 grey400 1.88 → 호출부 opt-in
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        provider.reload();
        await Future.delayed(const Duration(milliseconds: 400));
      },
      child: NotificationListener<ScrollStartNotification>(
        // 스크롤 시작 시 열린 카드를 닫아 UX 정돈
        onNotification: (notification) {
          _openCardId.value = null;
          return false;
        },
        child: ListView.builder(
          // [R7-P1-9 §22] 마지막에 창 안내 한 줄이 항상 붙는다.
          //   더 볼 것이 없을 때 목록이 그냥 끝나면, 사용자는 그것이
          //   `알림이 이것뿐`인지 `더 있는데 안 보여 주는 것`인지 알 수 없다.
          itemCount: grouped.length + 1,
          // top은 FilterChip이 바로 위에 있어 4px만으로 충분
          padding: EdgeInsets.fromLTRB(
            ResponsiveHelper.spacing(context, 16),
            ResponsiveHelper.spacing(context, 4),
            ResponsiveHelper.spacing(context, 16),
            ResponsiveHelper.spacing(context, 16) + MediaQuery.paddingOf(context).bottom,
          ),
          itemBuilder: (context, index) {
            if (index == grouped.length) {
              if (hasMore) {
                return Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: ResponsiveHelper.spacing(context, 12),
                  ),
                  child: Center(
                    child: isLoadingMore
                        ? const CircularProgressIndicator()
                        : TextButton.icon(
                            onPressed: onLoadMore,
                            icon: const Icon(Icons.expand_more),
                            label: const Text('이전 알림 더 보기'),
                          ),
                  ),
                );
              }
              // [R7-P1-9 §22] 목록 끝 low-emphasis 안내.
              //   `알림 age-out != 그 일이 끝났다`이므로, 지난 기록은
              //   각자의 canonical 화면에 있다는 것까지 말해 준다.
              return Padding(
                padding: EdgeInsets.symmetric(
                  vertical: ResponsiveHelper.spacing(context, 12),
                  horizontal: ResponsiveHelper.spacing(context, 16),
                ),
                child: Text(
                  showLoadMoreHint
                      ? '이전 알림은 전체 탭에서 더 불러올 수 있습니다'
                      : '최근 ${NotificationRetention.visibleDays}일의 알림만 표시됩니다.\n'
                          '지난 기록은 지원·계약·일정·근태·급여 화면에서 확인할 수 있어요.',
                  textAlign: TextAlign.center,
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.textSecondary), // [DU242] 이전 grey400 1.88
                ),
              );
            }
            final item = grouped[index];
            if (item is String) {
              return _buildSectionHeader(context, item);
            }
            final notification = item as NotificationModel;
            // RepaintBoundary: 카드 스와이프 애니메이션이 인접 카드의 repaint를 유발하지 않도록 격리
            return RepaintBoundary(
              child: NotificationCard(
                key: Key(notification.id),
                notification: notification,
                openCardIdNotifier: _openCardId,
                onTap: () => _handleNotificationTap(context, notification, provider),
                // [R7-P1-8 §17] 스와이프 패널의 `읽음` — 미읽음일 때만 뜬다.
                //   domain state를 건드리지 않으므로 확인 없이 즉시 실행한다.
                onMarkRead: notification.isRead
                    ? null
                    : () => provider.markAsRead(notification.id),
                // [R7-P1-8 §18] 삭제 + 실행 취소.
                //   지금 지우고 나중에 되살리는 것이 아니라, 화면에서만 치우고
                //   유예 시간 뒤에 커밋한다. 취소하면 커밋이 없던 일이 되므로
                //   복원할 것 자체가 없다 — 애초에 잃지 않는다.
                onDismiss: () => _deleteWithUndo(context, notification, provider),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildErrorState(BuildContext context, NotificationProvider provider) {
    return AppEmptyState(
      icon: Icons.cloud_off_outlined,
      iconColor: AppColors.warning,
      title: '알림을 불러오지 못했습니다',
      subtitle: '네트워크 상태를 확인하고 다시 시도해주세요',
      subtitleColor: AppColors.textSecondary, // [DU242]
      action: TextButton.icon(
        onPressed: provider.retry,
        icon: const Icon(Icons.refresh),
        label: const Text('다시 시도'),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════
// [R7-P1.1] 알림 목록 그룹핑 — 순수 함수
//
// State 안의 private 메서드였을 때는 이 분류를 테스트하려면 소스 문자열을
// 뒤지는 수밖에 없었다. 그건 "코드에 이런 글자가 있다"를 확인하는 것이지
// "이 입력에서 이 그룹이 나온다"를 확인하는 것이 아니다. 밖으로 꺼낸다.
// ════════════════════════════════════════════════════════════════════════

/// 시각을 모르는 알림이 들어가는 그룹의 라벨.
///
/// **시간 그룹이 아니다.** `오늘`·`어제`·`이번 주`·`이전`은 전부 언제인지
/// 안다는 전제 위에 있는 이름이고, 모르는 것을 그중 아무 데나 넣으면 화면이
/// 모르는 것을 아는 척하게 된다.
const String kUnknownTimeGroup = '날짜 확인 불가';

/// 알림을 시간 그룹으로 나눈다. 결과는 `String`(헤더)과 [NotificationModel]이
/// 섞인 평탄한 목록이다.
///
/// [R7-P1.1] `createdAtKnown == false`는 **어느 시간 그룹에도 넣지 않는다.**
///
///   R7-P1에서는 이것을 `이전`에 넣었다. `오늘`로 올라오는 것보다는 나았지만,
///   여전히 모르는 것을 아는 척하는 분류다. `이전`은 "7일보다 오래됐다"는
///   주장이고, 시각이 없는 알림에 대해 그 주장을 할 근거가 없다 — 어제 온
///   것일 수도 있다.
///
///   숨기지도 않는다. UNKNOWN != EMPTY.
@visibleForTesting
List<Object> buildNotificationGroups(
    List<NotificationModel> notifications, DateTime now) {
  final today = FormatHelper.toKstDate(now);
  final yesterday = today.subtract(const Duration(days: 1));
  final weekAgo = today.subtract(const Duration(days: 7));

  final todayItems = <NotificationModel>[];
  final yesterdayItems = <NotificationModel>[];
  final thisWeekItems = <NotificationModel>[];
  final olderItems = <NotificationModel>[];
  final unknownTimeItems = <NotificationModel>[];

  for (final n in notifications) {
    if (!n.createdAtKnown) {
      unknownTimeItems.add(n);
      continue;
    }
    // [R7-P1.1] 두 값을 **같은 기준**으로 만든다.
    //
    //   여기에는 이런 버그가 있었다. `today`는 `FormatHelper.toKstDate`가
    //   만든 UTC 플래그 비교 키(`DateTime.utc(y,m,d)`)인데, 이 줄은
    //   `DateTime(...)`으로 **로컬** DateTime을 만들어 비교했다. 둘은
    //   절대 시각이 다르다 — KST(+9) 기기에서 로컬 자정은 UTC 자정보다
    //   9시간 이르다. 그래서 `date.isBefore(today)`가 늘 true가 되고,
    //   `오늘`과 `어제` 그룹에는 **아무것도 들어가지 못했다**.
    //   방금 온 알림도 `이번 주`로 떨어졌다.
    //
    //   날짜 축을 하나로 통일한다. toKstDate는 기기 timezone과 무관하게
    //   KST 달력 날짜를 돌려주므로, 양쪽이 같은 종류의 키가 된다.
    final date = FormatHelper.toKstDate(n.createdAt);
    if (!date.isBefore(today)) {
      todayItems.add(n);
    } else if (date == yesterday) {
      yesterdayItems.add(n);
    } else if (date.isAfter(weekAgo)) {
      thisWeekItems.add(n);
    } else {
      olderItems.add(n);
    }
  }

  final result = <Object>[];
  if (todayItems.isNotEmpty) {
    result.add('오늘');
    result.addAll(todayItems);
  }
  if (yesterdayItems.isNotEmpty) {
    result.add('어제');
    result.addAll(yesterdayItems);
  }
  if (thisWeekItems.isNotEmpty) {
    result.add('이번 주');
    result.addAll(thisWeekItems);
  }
  if (olderItems.isNotEmpty) {
    result.add('이전');
    result.addAll(olderItems);
  }
  // 맨 아래에 둔다. 오래돼서가 아니라, 지금 처리해야 하는 최근 알림과
  // 자리를 다투지 않게 하기 위해서다 — 위치는 시간 주장이 아니고,
  // 라벨이 그 사실을 말한다.
  if (unknownTimeItems.isNotEmpty) {
    result.add(kUnknownTimeGroup);
    result.addAll(unknownTimeItems);
  }
  return result;
}
