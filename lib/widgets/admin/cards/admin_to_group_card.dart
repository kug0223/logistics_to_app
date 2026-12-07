import 'dart:async';

import 'package:flutter/material.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../../../api/alfit_api.dart';
import '../../../business_scope/admin_scoped_dialogs.dart';
import '../../../permissions/admin_permissions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

// Models
import '../../../models/core/business_model.dart';
import '../../../models/core/slot_model.dart';
import '../../../models/core/to_model.dart';
import '../../../utils/action_guard.dart';
import '../../../utils/close_state_utils.dart';
import '../../../models/ui/admin_to_list_ui_models.dart';
import '../../../models/ui/group_header_totals.dart';
import '../../../models/ui/invite_refresh_outcome.dart';
import '../../../models/core/work_detail_data.dart';

// Helper
import '../../../utils/dialog_helper.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/slot_status_util.dart';

// Controllers
import '../../../controllers/workforce_controller.dart';

// Services
import '../../../services/firestore_service.dart';
import '../../../services/invite_save_verifier.dart';

// Utils
import '../../../utils/responsive_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/navigation_helper.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/posting_presentation_mode.dart';
import '../../../utils/posting_partial_revoke.dart';
// [ISG2] 초대 수락 마감 식은 모델 쪽 canonical 함수 하나를 쓴다.
import '../invite_state_label.dart' show sentInviteDocumentLine;
import '../../../models/core/application_model.dart'
    show effectiveInviteDeadlineOf;

// Widgets
import '../../../theme/app_colors.dart';
import '../../common/loading_widget.dart';
import '../../common/slot_status_badge.dart';
import '../../common/common_widgets.dart';

// Screens
import '../../../screens/business_admin/to_management/edit_to_screen.dart';
import '../../../screens/business_admin/to_management/create_to_screen.dart'; //

// Dialogs
import '../../../screens/business_admin/dialogs/work_applicants_dialog.dart';
import '../../../screens/business_admin/dialogs/to_list_dialogs.dart';
import '../../../screens/business_admin/dialogs/slot_batch_select_dialog.dart';
import '../../../screens/business_admin/dialogs/invite_worker_dialog.dart';
import '../../common/app_menu_sheet.dart';

// Providers
import 'package:provider/provider.dart';
import '../../../providers/user_provider.dart';
import '../../../widgets/dialogs/styled_dialog.dart';

// Local Widgets
import 'admin_work_detail.dart';
import '../../../screens/common/job_posting_screen.dart';
import '../../../screens/business_admin/dialogs/work_detail_management_dialog.dart';
import '../../../utils/staffing_clock.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../time/kst.dart';
import '../../../time/slot_deadline.dart';
import '../../../presentation/deadline_text.dart';

part 'admin_to_group_card_invites.dart';
part 'admin_to_group_card_menu.dart';
part 'admin_to_group_card_lines.dart';

enum TOCardDisplayMode { list, calendar }

/// 공고 그룹 카드 — 날짜 미선택 리스트 뷰에서 공고 전체를 표시하는 메인 카드.
///
/// ## TOItemCard와의 역할 분리
/// - TOGroupCard(이 클래스): 날짜 범위/N일 배지/등록시간/마감 카운트다운 등 풍부한 그룹 정보.
///   리스트 뷰에서 전체 공고를 훑어보는 용도. 다중 슬롯 서브네비게이션 포함.
/// - TOItemCard: 날짜가 이미 선택된 캘린더 뷰에서 특정 슬롯 하나를 compact하게 표시.
///
/// ## [TOCardDisplayMode.calendar] 존재 이유
/// 캘린더 뷰에서 TOGroupCard를 직접 사용하는 경우가 없어도, 추후 확장 또는
/// 업무상세 메뉴([manageWorkDetails]) 등 일부 액션 경로에서 calendar 분기가 사용될 수 있어 보존.
/// 단, 캘린더 뷰의 카드 자체는 TOItemCard를 사용해야 함 — TOItemCard 클래스 주석 참고.
class TOGroupCard extends StatefulWidget {
  final TOGroupItem groupItem;
  final FirestoreService firestoreService;
  final TOListDialogs dialogs;
  final VoidCallback onChanged;

  /// [R8-P4.1] 이 공고 **하나만** 바뀌었을 때 쓰는 갱신 콜백.
  ///
  /// 일괄수정은 편집한 공고의 슬롯과 totalRequired만 바꾼다. 그런데
  /// [onChanged]는 사업장의 모든 공고와 모든 슬롯을 다시 읽고(전체 재조회)
  /// 펼침 상태까지 초기화한다. 영향 범위가 공고 하나로 확정된 경로는
  /// 이 콜백으로 그 공고만 최신화한다.
  ///
  /// 제공되지 않으면 [onChanged]로 떨어진다 — 기존 호출부는 그대로 동작한다.
  final void Function(String toId)? onTOChanged;

  /// [R7-7] 슬롯 업무 통계 재조회 — **loader owner 는 controller 다.**
  ///   카드가 같은 로딩을 따로 구현하지 않는다. 부모가
  ///   `WorkforceController.loadWorkDetails` 로 연결한다.
  final Future<void> Function(TOItem item) onRetryWorkDetailStats;

  /// [R7-7] 단건/장기 공고의 업무 통계 재조회 — 같은 owner(controller).
  final Future<void> Function(TOGroupItem group) onRetryGroupWorkDetailStats;

  final bool isExpanded;
  final Set<String> expandedTOs;
  final VoidCallback onToggleExpand;
  final Function(String toId) onToggleTOExpand;
  final DateTime? selectedDate;
  
  // ✨ Lazy Loading 상태
  final bool isGroupLoading;      // 그룹 로딩 중
  /// [POSTING-V2-01B] 이 공고의 슬롯/상세 조회가 실패한 상태.
  /// true면 펼침 영역을 '슬롯 없음'이 아니라 error로 표시한다.
  final bool hasGroupDetailError;
  /// [POSTING-V2-01B] 슬롯/상세 재조회 — 부모가 canonical load 경로를 넘긴다.
  final VoidCallback? onRetryGroupDetail;
  final Set<String> loadingTOs;   // 로딩 중인 TO 목록
  final void Function(Set<String> affectedTOIds)? onAffectedTOsChanged;
  /// 리스트에서 다른 카드가 하나라도 펼쳐진 상태인지 (dimming용)
  final bool isAnyExpanded;
  final TOCardDisplayMode displayMode;
  /// 캘린더 단기 슬롯 모드: 해당 날짜 특정 슬롯
  final TOItem? calendarSlot;
  /// 아코디언 — 현재 활성화된 그룹 카드 ID. 다른 카드 ID이면 칩 선택 초기화
  final String? activeGroupKey;
  /// 다중 슬롯 카드에서 날짜 칩을 선택할 때 부모에 활성화 신호 전달
  final void Function(String groupId)? onGroupActivated;
  /// 다중 슬롯 카드에서 날짜 칩이 해제될 때 부모에 비활성화 신호 전달
  final VoidCallback? onGroupDeactivated;
  /// 리스트 맨 마지막 카드 여부 — 날짜 칩 펼침 시 자동 스크롤 적용
  final bool isLastCard;

  const TOGroupCard({
    super.key,
    required this.groupItem,
    required this.firestoreService,
    required this.onRetryWorkDetailStats,
    required this.onRetryGroupWorkDetailStats,
    required this.dialogs,
    required this.onChanged,
    this.onTOChanged,
    required this.isExpanded,
    required this.expandedTOs,
    required this.onToggleExpand,
    required this.onToggleTOExpand,
    this.selectedDate,
    this.isGroupLoading = false,
    this.hasGroupDetailError = false,
    this.onRetryGroupDetail,
    this.loadingTOs = const <String>{},
    this.onAffectedTOsChanged,
    this.isAnyExpanded = false,
    this.displayMode = TOCardDisplayMode.list,
    this.calendarSlot,
    this.activeGroupKey,
    this.onGroupActivated,
    this.onGroupDeactivated,
    this.isLastCard = false,
  });

  @override
  State<TOGroupCard> createState() => _TOGroupCardState();
}

class _TOGroupCardState extends State<TOGroupCard> {
  /// [4I.1] Close/Reopen/Delete 중복 실행 방어 — 연타 보호
  bool _isLifecycleActionRunning = false;

  /// [R8-P4.1] 영향 범위가 공고 하나로 확정된 변경을 알린다.
  ///
  /// 부모가 scoped 갱신을 지원하면 그 공고만 다시 읽고, 아니면 기존처럼
  /// 전체 갱신으로 떨어진다 — 동작은 어느 쪽이든 최신 canonical state다.
  /// 이 카드가 이미 받은 슬롯(공고 목록 FLEX preload) — 날짜 선택 창이 바로 그리고 서버로 다시 확인한다.
  List<SlotModel> _seedSlots() => [
        for (final t in widget.groupItem.groupTOs)
          if (t.slot != null) t.slot!,
      ];

  void _notifyTOChanged(String toId) {
    final scoped = widget.onTOChanged;
    if (scoped != null) {
      scoped(toId);
    } else {
      widget.onChanged();
    }
  }

  // build() 내 O(N) 집계 캐시 — didUpdateWidget에서 갱신
  late List<TOItem> _targetTOs;
  late int _totalConfirmed;
  late int _totalPending;
  late int _totalRequired;

  /// [R7-P1-PRODUCT §9] 업무별로 clamp해 더한 부족.
  ///
  /// 집계 뺄셈(`Σrequired − Σconfirmed`)이 아니다. 그렇게 세면 과충원된
  /// 업무가 다른 업무의 부족을 상쇄한다 — 필요 3에 5명, 필요 3에 0명이면
  /// 합산식은 `1 부족`이라 하지만 실제로는 3명이 모자란다.
  late int _totalShortage;

  /// [COLLAPSED-EXPANDED] 정원을 **말할 수 있는가**. false 면 `모름` 이다.
  late bool _requiredKnown;

  late bool _isFull;
  DateTime _buildNow = StaffingClock.now();
  // [PERF-2] _getEarliestDeadline() 결과 캐시 — build()마다 workDetails 순회 방지
  // _updateGroupCache() 호출 시 갱신 (groupItem/selectedDate/calendarSlot 변경 시)
  DateTime? _cachedEarliestDeadline;

  // 날짜 칩 선택 상태 (다중 슬롯 뷰)
  DateTime? _selectedChipDate;
  final GlobalKey _panelBottomKey = GlobalKey();
  final GlobalKey _expandedBottomKey = GlobalKey();
  Timer? _scrollTimer;

  void _updateGroupCache() {
    _buildNow = StaffingClock.now();
    final g = widget.groupItem;
    _targetTOs = (widget.selectedDate != null && !g.isLongTerm)
        ? g.groupTOs.where((t) =>
            // [DECIDE1 DR-4] 같은 날 = KST 날짜 키(기기 시간대 무관 · 슬롯 날짜와 같은 축).
            Kst.dayKey(t.slot?.date ?? t.to.date) == Kst.dayKey(widget.selectedDate!)).toList()
        : g.groupTOs;

    // [R7-P1-2 DEVICE.1D] 장기/단건 카드도 같은 resolver 를 거친다.
    //
    //   여기는 그룹 카운터(`TO.totalConfirmed`)를 곧바로 썼다. 같은
    //   카드의 업무 상세는 방금 불러온 집계를 쓴다 — 두 projection 은
    //   갱신 시점이 달라서, 카운터가 뒤처진 구간에 요약 `충원 1` 과
    //   상세 `충원 0` 이 한 화면에 동시에 떴다.
    //
    // 헤더와 날짜 칩이 같은 source를 쓴다.
    //   특히 `slot.pendingCount`는 초대 발송 시 +1 되었다가 syncTOStats가
    //   PENDING만 세어 다시 내리는 값이라, 관리자에게 보여 줄 `대기`의
    //   truth가 아니다. `resolveStats()`는 이미 통계 실패를 알고
    //   (`workDetailStatsFailed`) 그때만 슬롯 카운터로 폴백한다.
    //
    // [R7-5 §7] 계산은 `projectGroupHeaderTotals` 하나로 옮겼다 — 화면 없이
    //   실행해 확인할 수 있게. 여기 남는 것은 **언제 다시 계산하는가** 다.
    final totals = projectGroupHeaderTotals(
      targetTOs: _targetTOs,
      singleFallback: _getSingleTOItem,
      // [CLOSESTATE-BOUNDARY] 부족의 마감 판정은 저장 상태 — 날짜 창·서버 초대와
      //   같은 원천이다(배지의 `_computeAllClosed` 는 지원 접수 기준이라 다르다).
      openShortageOf: (t) => t.persistedOpenShortage(master: g.masterTO),
    );
    _totalConfirmed = totals.confirmed;
    _totalPending   = totals.pending;
    _totalRequired  = totals.required;
    _totalShortage  = totals.shortage;
    _isFull         = totals.isFull;
    _requiredKnown  = totals.requiredKnown;
    // [PERF-2] 마감시간 캐시 갱신
    _cachedEarliestDeadline = _computeEarliestDeadline();
  }

  /// [PERF-2] _getEarliestDeadline() 순수 계산 로직 — _updateGroupCache()에서만 호출
  DateTime? _computeEarliestDeadline() {
    final to = widget.groupItem.masterTO;
    if (to.isLongTerm) return null;
    if (widget.calendarSlot == null) {
      final effectiveCount = widget.groupItem.isGroupDetailLoaded &&
              widget.groupItem.groupTOs.isNotEmpty
          ? widget.groupItem.groupTOs.length
          : to.totalSlots;
      if (effectiveCount > 1) return null;
    }
    final workDetails = _getSingleTOWorkDetails();
    DateTime? earliest;
    for (final d in workDetails) {
      if (d.applicationDeadline == null) continue;
      if (earliest == null || d.applicationDeadline!.isBefore(earliest)) {
        earliest = d.applicationDeadline;
      }
    }
    return earliest;
  }

  @override
  void initState() {
    super.initState();
    _updateGroupCache();
  }

  @override
  void dispose() {
    _scrollTimer?.cancel();
    super.dispose();
  }

  // [4I.1] CF 에러 → 사용자 메시지 변환 헬퍼
  // FirebaseFunctionsException의 message(서버 반환 문자열)를 우선 사용.
  // 서버 메시지가 없으면 fallback 사용.
  // [12-06 감사3 #6] 공고 목록 창(to_list_dialogs)과 같은 규칙 — 한도 거절은 안내 문장 · 보여도 되는 서버 문장만 그대로.
  String _cfErrorMessage(Object error, {required String fallback}) =>
      postingLimitMessageOf(error) ?? adminActionErrorMessage(error, fallback: fallback);

  /// 날짜 종료가 (일부라도) 반영된 뒤 목록·Home 인력 현황을 새로 읽는다 — 성공 경로와 같은 신호.
  void _refreshAfterClose(String toId) {
    widget.firestoreService.clearCache(toId: toId);
    widget.onChanged();
    WorkforceController.notifyDataChanged(origin: AdminMutationOrigin.jobs);
  }

  /// [판정294 F294-CLOSE-01] 날짜 종료는 반영됐고 대기 정리·공고 상태 갱신 일부가 남았을 때(aborted ·
  ///   CLOSE_SLOTS_INCOMPLETE) 다시 시도를 제안한다. 종료한 날짜는 '종료할 날짜 선택'(openOnly)에 다시
  ///   나오지 않아 사용자가 같은 요청을 다시 보낼 길이 이 자리뿐이다. 서버는 같은 요청을 다시 받으면 남은
  ///   것만 처리한다(종료 재기록은 같은 값). '나중에'를 고르면 아무것도 하지 않는다.
  Future<void> _offerCloseRetry({
    required TOModel masterTO,
    required List<String> slotIds,
    required String closedBy,
    required Object error,
  }) async {
    final (outcome, lastError) = await runPostingCloseRetry(
      initialError: error,
      slotIds: slotIds,
      // [impl_41] resumable:true = '자동으로 이어서 정리' 안내 + 다시 정리 유지 · false/모름 = '같은 요청을 다시 보내 주세요'.
      ask: (err) => DialogHelper.showConfirm(
        context,
        title: postingCloseIncompleteTitle,
        message: postingCloseIncompleteMessageFor(err),
        confirmText: '다시 정리',
        cancelText: '나중에',
        icon: Icons.warning_amber_rounded,
        iconColor: AppColors.warning,
      ),
      // [F295-CLOSE-01 · impl_41] 다시 보낼 때는 cleanupOnly — 최초 closedAt/closedBy 를 덮지 않고 서버가 지금 권한을 본다.
      send: (ids) => widget.firestoreService.batchCloseSlots(
        toId: masterTO.id,
        businessId: masterTO.businessId,
        slotIds: ids,
        closedBy: closedBy,
        cleanupOnly: true,
      ),
      refresh: () => _refreshAfterClose(masterTO.id),
      isMounted: () => mounted,
    );
    if (!mounted) return;
    switch (outcome) {
      case PostingCloseRetryOutcome.declined:
        return;
      case PostingCloseRetryOutcome.completed:
        ToastHelper.showSuccess('남은 정리를 마쳤어요');
      case PostingCloseRetryOutcome.revoked:
        ToastHelper.showWarning(postingPartialRevokeMessage);
      case PostingCloseRetryOutcome.failed:
        ToastHelper.showError(_cfErrorMessage(lastError ?? error,
            fallback: '종료 처리에 실패했습니다'));
    }
  }

  @override
  void didUpdateWidget(TOGroupCard old) {
    super.didUpdateWidget(old);
    // [R7-5 §7] 부모가 다시 그릴 때마다 머리말 수치를 다시 계산한다.
    //
    //   예전에는 `!identical(groupItem)` 으로 걸렀다. 그런데 정원 집계는
    //   **같은 인스턴스 안에** 채워진다 — `setWorkDetails()` / `setGroupTOs()`
    //   가 제자리 수정이다. 그래서 집계를 불러온 뒤 부모가 setState 해도
    //   `identical` 이 참이라 이 캐시는 갱신되지 않았고, 같은 카드의 업무 행은
    //   `resolveStats()` 를 매 build 에 다시 읽었다. 한쪽만 움직인 것이다.
    //
    //   날짜를 고르면 `calendarSlot` 이 바뀌어 갱신되지만, 그 뒤에 도착한
    //   집계는 다시 갱신을 못 일으켰다. 머리말이 이전 값을 그대로 붙들고
    //   있던 자리다.
    //
    //   비용은 슬롯 수만큼의 덧셈이고 `didUpdateWidget` 은 프레임마다
    //   불리지 않는다. 틀린 값을 아껴 두는 것보다 싸다.
    _updateGroupCache();
    // 다른 카드가 활성화되면 날짜 칩 선택 초기화
    if (widget.activeGroupKey != old.activeGroupKey &&
        widget.activeGroupKey != widget.groupItem.id &&
        _selectedChipDate != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _selectedChipDate = null);
      });
    }
    // 카드 접힐 때 날짜 칩 선택 초기화 (multiSlot 접힘 지원)
    if (old.isExpanded && !widget.isExpanded && _selectedChipDate != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _selectedChipDate = null);
      });
    }
    // 마지막 카드 펼침 시 자동 스크롤 (모든 카드 타입)
    if (!old.isExpanded && widget.isExpanded && widget.isLastCard) {
      _scrollTimer?.cancel();
      _scrollTimer = Timer(const Duration(milliseconds: 350), () {
        if (!mounted) return;
        final ctx = _expandedBottomKey.currentContext;
        if (ctx == null) return;
        // ignore: use_build_context_synchronously
        Scrollable.ensureVisible(ctx,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut);
      });
    }
  }

  // part 파일(extension)에서 부를 수 있게 공개한다 — 동작은 State.setState 그대로.
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  /// [R7-P1-3] 전체 마감 여부 — build와 ⋮ 메뉴가 **같은 판정**을 쓴다.
  ///
  /// build 안의 지역 변수로 두었더니 메뉴 쪽에서는 이 사실에 닿을 수 없었고,
  /// 그래서 마감된 공고에서도 `인력 초대`가 그대로 떴다. 눌러 봐야 서버가
  /// 거절하는데, 그때까지는 아직 뽑을 수 있는 것처럼 보였다.
  bool _computeAllClosed(DateTime now) {
    final masterTO = widget.groupItem.masterTO;
    final targetTOs = _targetTOs;
    final isMultiSlotCollapsed = widget.groupItem.groupTOs.isEmpty &&
        !masterTO.isLongTerm && masterTO.totalSlots > 1;

    // 슬롯 미로드 상태에서 HOURS_BEFORE 타입 폴백 (마지막 슬롯 기준 마감 여부)
    bool multiSlotTimeExpired = false;
    if (isMultiSlotCollapsed &&
        masterTO.deadlineType == 'HOURS_BEFORE' &&
        (masterTO.hoursBeforeStart ?? 0) > 0) {
      final lastDate = masterTO.rangeEnd;
      if (lastDate != null && masterTO.workDetails.isNotEmpty) {
        multiSlotTimeExpired = masterTO.workDetails.every((d) {
          final parts = Kst.hmFields(d.startTime);
          if (parts.count != 2) return false;
          final h = parts.h;
          final m = parts.m;
          if (h == null || m == null) return false;
          // [R6-B J27 · D6] 마감 = 그 KST 근무일의 시작 시각(벽시계) − N 시간.
          final deadline = SlotDeadline.hoursBeforeStart(lastDate, h * 60 + m, masterTO.hoursBeforeStart!);
          return now.isAfter(deadline);
        });
      }
    }

    // TOModel.isClosed가 contract 게시만료 포함한 단일 판단
    return targetTOs.isEmpty
        ? (widget.groupItem.isClosed || multiSlotTimeExpired)
        : targetTOs.every(
            (toItem) => CloseStateUtils.isToItemClosed(toItem, masterTO, now),
          );
  }

  /// 지금 이 공고에 초대를 보낼 수 있는가.
  ///
  /// FULL·CLOSED에서는 초대 진입 자체를 내린다. 서버가 거절할 것을 아는데도
  /// 버튼을 남겨 두는 것은 실패에 UX를 의존하는 것이다 — 관리자는 눌러 보고서야
  /// 안 된다는 걸 알게 된다. `CLOSED != DONE` / `FULL != DONE`이므로, 내리는
  /// 것은 초대뿐이고 다른 후속 처리(계약·서류)는 그대로 둔다.
  ///
  /// capacity를 모르는 상태(UNKNOWN)에서는 **내리지 않는다** — 확인하지 못했다는
  /// 이유로 할 수 있는 일을 막으면 그것도 거짓 주장이다.
  bool _canInviteNow() {
    if (_computeAllClosed(StaffingClock.now())) return false;
    if (_isFull) return false;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final masterTO = widget.groupItem.masterTO;
    final theme = Theme.of(context);

    // 캐시된 집계값 사용 — didUpdateWidget에서 갱신됨
    final targetTOs      = _targetTOs;
    final totalConfirmed = _totalConfirmed;
    final totalPending   = _totalPending;
    final totalRequired  = _totalRequired;
    final isFull         = _isFull;
    final now            = _buildNow;

    // 다중 슬롯 새 레이아웃 여부 — 항상 표시 (접힘 없음)
    final isMultiSlot = widget.displayMode == TOCardDisplayMode.list &&
        !widget.groupItem.isLongTerm &&
        widget.groupItem.groupTOs.length > 1;

    // ✅ 전체 마감 여부 (WorkDetail 실제 상태 + isTimeExpired 포함)
    final allClosed = _computeAllClosed(now);

    // [POSTING-V2-03S.1] 좌측 컬러바 제거.
    //   한 요소가 타입(단기=info / 고정=teal)과 lifecycle(마감=grey)을 겸해,
    //   같은 자리에서 말하는 축이 상태 전이 중에 바뀌었다. 타입은 1행의
    //   `단기`/`고정` 텍스트 배지가, 상태는 SlotStatusBadge가 각각 맡는다.
    //
    //   shadow도 뺐다 — Home이 flat으로 간 이유(AH-V2-05C)와 같다.
    //   반복 목록 카드이므로 경계는 border 하나로 충분하고, chrome이 세 겹일
    //   이유가 없다. 카드 사이 간격은 목록이 소유한다(listPadding).
    final cardContent = Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.grey200,
          width: 1,
        ),
      ),
      child: Material(
          color: Colors.transparent,
          child: Column(
            children: [
              // ✨ 헤더 (클릭 가능)
              InkWell(
                // multiSlot: 비활성(isDimmed)→활성화, 활성→날짜패널 접기
                onTap: widget.onToggleExpand,
                // [POSTING-V2-03R.1] 아래에 액션 바가 항상 붙으므로 헤더의
                //   하단 모서리는 더 이상 카드의 모서리가 아니다.
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
                child: Padding(
                  padding: ResponsiveHelper.symmetricPadding(context, horizontal: 12, vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // [POSTING-V2-03R.1] 첫째 줄: 타입 + 사업장 + 메뉴
                      //   `N시간 전`(createdAt)을 뺐다 — 더 이상 정렬 기준도
                      //   운영 판단 정보도 아니고, 사업장명의 폭만 먹었다.
                      //   슬롯 수 배지도 뺐다 — 아래 `남은 N일`과 같은 말을
                      //   두 번 하는 데다, 그쪽은 끝난 날짜를 세지 않는다.
                      Row(
                        children: [
                          // 장기/단기 텍스트 배지 (맨 앞)
                          Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: ResponsiveHelper.spacing(context, 8),
                              vertical: ResponsiveHelper.spacing(context, 3),
                            ),
                            decoration: BoxDecoration(
                              color: widget.groupItem.isLongTerm 
                                  ? AppColors.longTermBg 
                                  : AppColors.shortTermBg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: widget.groupItem.isLongTerm 
                                    ? AppColors.longTermLight 
                                    : AppColors.shortTermLight,
                              ),
                            ),
                            child: Text(
                              widget.groupItem.isLongTerm ? '장기' : '단기',
                              style: ResponsiveHelper.smallStyle(
                                context,
                                color: widget.groupItem.isLongTerm 
                                    ? AppColors.longTermDark 
                                    : AppColors.shortTermDark,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          
                          SizedBox(width: ResponsiveHelper.spacing(context, 6)),

                          // [R7-P1-2] 모집 상태 배지 — 타입 옆으로 올렸다.
                          //   제목이 1순위가 된 이상, 상태는 제목 위 메타 행에서
                          //   말해야 제목보다 강해지지 않는다.
                          // [DU1 후속107 C106-2] Flexible + Spacer 는 남은 폭을 반씩 나눠, 큰 글자(320@2.0)에서
                          //   배지가 절반(76.7)만 받아 `모집중` 라벨이 말줄임으로 사라졌다(제약 49.5 < 한 줄 72.5).
                          //   Expanded 하나가 남은 폭 전체를 배지에 주고, Align 이 배지를 왼쪽에 두어 메뉴는 그대로 오른쪽 끝이다.
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _buildStatusBadge(
                                context,
                                allClosed: allClosed,
                                targetTOs: targetTOs,
                              ),
                            ),
                          ),

                          // 메뉴 버튼
                          _buildSingleTOMenu(context),
                        ],
                      ),

                      SizedBox(height: ResponsiveHelper.spacing(context, 5)),

                      // [R7-P1-2] 둘째 줄: **공고 제목** — 카드의 1순위.
                      //
                      //   이 카드의 entity는 posting group이다. 그런데 이전 구조는
                      //   날짜를 가장 크게 띄우고 제목을 13px 회색 보조행으로
                      //   내렸으며, 업무명과 같으면 그 행마저 통째로 생략했다.
                      //   업무명이 곧 제목인 공고는 카드에 identity가 한 줄도
                      //   없었다 — 목록에서 "무슨 공고인가"에 직답이 없었다.
                      _buildTitleLine(context, masterTO: masterTO),

                      SizedBox(height: ResponsiveHelper.spacing(context, 3)),

                      // [R7-P1-2] 셋째 줄: 언제 · 어디 — strong secondary.
                      //   날짜는 여전히 스캔의 축이지만 identity는 아니다.
                      _buildWhenLine(context, masterTO: masterTO),

                      SizedBox(height: ResponsiveHelper.spacing(context, 3)),

                      // [POSTING-V2-03R.1] 넷째 줄: 어떤 일 / 얼마나 남았나
                      _buildWorkLine(context, masterTO: masterTO, now: now),

                      // 식별 묶음(제목·언제·어떤 일, 사이 3)과 인원 구획(충원·부족·대기 + 마감)을
                      //   간격으로 나눈다 — 6 → 12. 같은 리듬이라 인원 줄이 넷째 메타 줄처럼 붙어 읽혔다. 정보·순서·색은 그대로다.
                      SizedBox(height: ResponsiveHelper.spacing(context, 12)),

                      // [POSTING-V2-03R.1] 다섯째 줄: 인원 — 세 variant 동일 언어.
                      //   `필요 R`을 항상 숫자로 말한다. 이전에는 FLEX 다중과
                      //   CONTRACT가 확정/대기/미충원 점 세 개만 보여줘서,
                      //   정작 "몇 명 필요한가"에 직답이 없었다.
                      // [R7-P1-2 DEVICE.1D] 운영이 끝난 공고는 현재 수치를
                      //   대표 정보로 말하지 않는다. `충원 0 / 부족 2` 는
                      //   산술은 맞지만 "결국 못 구했다"로 읽힌다.
                      if (_presentationMode.showsCurrentStaffing)
                        _buildStaffingLine(
                          context,
                          confirmed: totalConfirmed,
                          required: totalRequired,
                          pending: totalPending,
                          shortage: _totalShortage,
                          isFull: isFull,
                          requiredKnown: _requiredKnown,
                        )
                      else
                        _buildOperationEndedLine(
                          context,
                          confirmed: totalConfirmed,
                          required: totalRequired,
                          requiredKnown: _requiredKnown,
                        ),

                      // 고정 공고: 공고 마감일 (계약기간은 _buildWorkLine으로 이동)
                      if (masterTO.isLongTerm) ...[
                        _buildLongTermMeta(context, masterTO, allClosed),
                      ],

                      // 단기 단일슬롯 공고: 지원 마감시간
                      if (!masterTO.isLongTerm && !allClosed) ...[
                        _buildDeadlineMeta(context, now),
                      ],
                    ],
                  ),
                ),
              ),

              // [POSTING-V2-03R.1] 액션 바 — 헤더 InkWell **바깥**이다.
              //   안에 두면 CTA 탭이 카드 펼침과 함께 걸린다(double trigger).
              _buildActionBar(context),

              // 펼쳐진 영역 — 모든 카드 타입 통일 (multiSlot 포함)
              AnimatedSize(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeInOutCubic,
                  alignment: Alignment.topCenter,
                  clipBehavior: Clip.antiAlias,
                  child: widget.isExpanded
                      ? TweenAnimationBuilder<double>(
                          key: ValueKey(widget.isExpanded),
                          tween: Tween(begin: 0.0, end: 1.0),
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeIn,
                          builder: (context, opacity, child) =>
                              Opacity(opacity: opacity, child: child!),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Divider(height: 1, color: AppColors.grey200),
                              Container(
                                decoration: BoxDecoration(
                                  color: AppColors.grey50,
                                  borderRadius: const BorderRadius.only(
                                    bottomLeft: Radius.circular(16),
                                    bottomRight: Radius.circular(16),
                                  ),
                                ),
                                child: Padding(
                                  padding: ResponsiveHelper.symmetricPadding(
                                      context, horizontal: 12, vertical: 10),
                                  child: isMultiSlot
                                      ? (widget.isGroupLoading
                                          ? Padding(
                                              padding: EdgeInsets.all(
                                                  ResponsiveHelper.spacing(context, 24)),
                                              child: const LoadingWidget(message: '불러오는 중...'),
                                            )
                                          : _buildMultiSlotLayout(
                                              context, theme, _getFilteredGroupTOs()))
                                      : _buildExpandedBodyContent(context, theme),
                                ),
                              ),
                              SizedBox(key: _expandedBottomKey, height: 0),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
    );
    // [PERF-1] 항상 같은 위젯 타입 유지 — isAnyExpanded 전환 시 RenderObject 재생성 방지.
    // Dimming 제거: 모든 카드 정상 opacity 유지.
    // 이유: 관리자가 펼친 카드 외에도 다른 공고를 동시에 scan해야 함.
    // Accordion(한 번에 하나만 펼침)은 유지 — opacity 감소만 제거.
    return AnimatedOpacity(
      opacity: 1.0,
      duration: const Duration(milliseconds: 220),
      child: AnimatedScale(
        scale: 1.0,
        duration: const Duration(milliseconds: 220),
        alignment: Alignment.topCenter,
        child: cardContent,
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // 펼침 영역 콘텐츠 (통합)
  // ═══════════════════════════════════════════════════════════════

  Widget _buildExpandedBodyContent(BuildContext context, ThemeData theme) {
    // 로딩 중
    if (widget.isGroupLoading || _isSingleTOLoading()) {
      return Padding(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 24)),
        child: const LoadingWidget(message: '불러오는 중...'),
      );
    }

    // [POSTING-V2-01B] 슬롯 조회 실패 — TO 템플릿 workDetails를 실제 현황처럼
    // 보여주면 조회 장애가 정상 데이터로 둔갑한다. 이 카드 범위만 error로 표시.
    if (widget.hasGroupDetailError) {
      return _buildDetailErrorBox(
        context,
        message: '근무 일정을 불러오지 못했습니다',
        onRetry: widget.onRetryGroupDetail,
      );
    }

    // [R7-P1-2 DEVICE.1A] 이 경로의 업무별 통계는 **아무도 불러오지 않았다.**
    //
    //   장기/단건 카드는 `groupItem.workDetailStats` 를 lazy 로 두고 채우는
    //   쪽이 없었다. 그래서 `_getSingleTOStats` 가 null 을 돌려주고, 행은
    //   그것을 `?? 0` 으로 받아 `확정 0 · 미충원 2 · 0/2` 라고 단정했다.
    //   같은 카드의 요약은 같은 상황에서 TO 카운터로 폴백해 `확정 1` 이라고
    //   말했다 — 한 공고가 두 숫자를 말한 이유가 이것이다.
    //
    //   복구 버튼(`onRetryStats`)은 `statsFailed` 일 때만 뜬다. 여기서는
    //   실패한 적이 없으니 그 문도 열리지 않았다.
    _ensureSingleTOStats();

    // 단건 슬롯 / 장기 / 캘린더 — 업무 상세
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 단기 단일슬롯: 슬롯 개별 제목 (있는 경우)
        if (!widget.groupItem.isLongTerm &&
            widget.groupItem.groupTOs.isNotEmpty)
          _buildSingleSlotTitle(context, theme),
        // 업무 상세 헤더
        Row(
          children: [
            Icon(
              Icons.assignment,
              size: ResponsiveHelper.iconSize(context, 16),
              color: theme.primaryColor,
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Text(
              '업무 상세',
              style: ResponsiveHelper.subtitleStyle(context)
                  .copyWith(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        // 업무 목록
        ..._getSingleTOWorkDetails().map((work) {
          final stats = _getSingleTOStats(work);
          return WorkDetailRow(
            work: work,
            confirmedCount: stats?['confirmed'] ?? 0,
            pendingCount: stats?['pending'] ?? 0,
            toItem: _getSingleTOItem(),
            firestoreService: widget.firestoreService,
            onChanged: widget.onChanged,
            onLocalStatsChanged: () => setState(() {}),
            onAffectedTOsChanged: widget.onAffectedTOsChanged,
            // [POSTING-V2-01B] 통계 조회 실패 여부 — 0으로 표시하지 않기 위해
            // [R7-P1-2 DEVICE.1A] **아직 안 불러온 것**도 0이 아니다.
            //   집계는 업무마다 {confirmed:0, pending:0} 으로 미리 채워진다
            //   (`loadTOWorkDetails`). 그래서 진짜 0명은 null 이 아니라 0 이고,
            //   null 은 오직 "모른다" 뿐이다. 둘을 같은 숫자로 말하지 않는다.
            // [DATE-SCOPE] 요약과 같은 판정 — identity 가 어긋난 집계의
            //   거짓 0 을 행이 혼자 말하지 않는다.
            statsFailed: _singleTOStatsFailed() ||
                !_getSingleTOItem().hasLoadedStats ||
                stats == null,
            onRetryStats: () => _retrySingleTOStats(),
            mode: _presentationMode,
          );
        }),
      ],
    );
  }

  /// [R7-P1-2 DEVICE.1D] 이 카드가 어떤 질문의 화면인가 — 한 곳에서 정한다.
  ///
  ///   collapsed 요약과 expanded 업무 상세가 **같은 값**을 쓴다. 화면마다
  ///   날짜·상태 조건문을 따로 쓰면 둘이 어긋난다.
  ///
  ///   근로자 한 명의 계약 종료로 공고를 끝내지 않는다 — 공고 자신의
  ///   운영 기간(rangeEnd)만 본다.
  ///   운영 종료일은 `masterTO.rangeEnd` 가 아니라
  ///   `groupItem.operationEndDate` 다. FLEX 공고의 운영 truth 는 실제 슬롯
  ///   날짜이고, master 의 rangeEnd 는 그것과 어긋날 수 있다 — 그러면 같은
  ///   카드의 마감 판정(`isClosed`)과 운영 종료 판정이 다른 날짜를 본다.
  PostingPresentationMode get _presentationMode =>
      resolvePostingPresentationMode(
        operationEnd: widget.groupItem.operationEndDate,
        recruitmentClosed: widget.groupItem.isClosed,
        now: _buildNow,
      );

  /// 운영이 끝난 공고의 대표 줄.
  ///
  ///   [POSTING-ENDED-STAFFING.27] 운영 상태와 인원 기록을 **함께** 말한다. 예전에는 `운영 종료`
  ///   가 인원 줄을 통째로 대신해, 끝난 공고에서 몇 명이 일했는지 카드에서 사라졌다.
  ///   펼친 업무 행과 같은 출처·같은 단어(`충원 / 필요`)를 쓴다. 지금 할 일을 부르는
  ///   `부족`·`대기` 는 붙이지 않고, 색도 중립이다 — 끝난 공고에 충원 행동을 권하지 않는다.
  ///   숫자는 **지금 기록된 값**이다(종료 시점 스냅샷이 따로 없다).
  Widget _buildOperationEndedLine(
    BuildContext context, {
    required int confirmed,
    required int required,
    required bool requiredKnown,
  }) {
    final safeConfirmed = confirmed < 0 ? 0 : confirmed;
    final base = ResponsiveHelper.bodyStyle(context, color: AppColors.grey600);
    return Row(
      children: [
        Icon(Icons.event_available,
            size: ResponsiveHelper.iconSize(context, 14),
            color: AppColors.grey500),
        SizedBox(width: ResponsiveHelper.spacing(context, 5)),
        Flexible(
          child: Text.rich(
            TextSpan(style: base, children: [
              TextSpan(
                  text: '운영 종료',
                  style: base.copyWith(fontWeight: FontWeight.w600)),
              TextSpan(
                text: '  ·  충원 $safeConfirmed'
                    '${!requiredKnown ? ' / 필요 확인 불가' : (required == 0 ? ' / 필요 미설정' : ' / 필요 $required')}',
              ),
            ]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  /// [POSTING-V2-01B] 단건/장기 카드의 통계 조회 실패 여부.
  /// _getSingleTOStats와 같은 우선순위로 source를 고른다.
  bool _singleTOStatsFailed() {
    if (widget.calendarSlot != null) {
      return widget.calendarSlot!.workDetailStatsFailed;
    }
    if (widget.groupItem.groupTOs.isNotEmpty) {
      return widget.groupItem.groupTOs.first.workDetailStatsFailed;
    }
    return widget.groupItem.workDetailStatsFailed;
  }

  /// [R7-P1-2 DEVICE.1A] 업무 상세를 펼쳤는데 통계가 비어 있으면 한 번 채운다.
  ///
  ///   신규 API 를 만들지 않는다 — 이미 있는 `_retrySingleTOStats` 를 그대로
  ///   쓴다. 그쪽은 다시 `loadTOWorkDetails` 를 쓰므로, 요약·날짜 칩·업무 행이
  ///   결국 **같은 집계 하나**를 보게 된다.
  ///
  ///   한 번만 시도한다. 실패하면 `statsFailed` 가 서고 행이 재시도 버튼을
  ///   띄우므로, 여기서 자동 재시도 루프를 만들지 않는다.
  bool _singleStatsRequested = false;

  void _ensureSingleTOStats() {
    if (_singleStatsRequested) return;
    // 슬롯 단위 카드는 각자의 경로로 이미 채워진다 — 여기서 건드리지 않는다.
    if (widget.calendarSlot != null) return;
    if (widget.groupItem.groupTOs.isNotEmpty) {
      // [12-06 FSM 실기기 O2] 단건 슬롯 카드(groupTOs 1건)도 아무도 안 읽은 상태가 있다 — 공고 등록 직후.
      //   예전엔 여기서 돌아가, 행이 '아직 안 읽음'을 '지원 현황을 불러오지 못했습니다'로 계속 보였다(재시도 누르면 즉시 정상).
      //   읽은 적도 실패한 적도 없고 읽는 중도 아니면 한 번 읽는다(같은 재시도 경로 · 자동 반복 0).
      final first = widget.groupItem.groupTOs.first;
      if (first.hasLoadedStats || first.workDetailStatsFailed) return;
      if (widget.loadingTOs.contains(first.slot?.id ?? first.to.id)) return;
      _singleStatsRequested = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _retrySingleTOStats();
      });
      return;
    }
    final g = widget.groupItem;
    if (g.isWorkDetailLoaded || g.workDetailStatsFailed) return;
    _singleStatsRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _retrySingleTOStats();
    });
  }

  /// [POSTING-V2-01B] 단건/장기 카드 통계 재조회.
  /// 기존 loadTOWorkDetails를 그대로 재사용한다 — 신규 API 없음.
  ///
  /// [DU1 구현60 · 감사60 §5] 다시 읽는 동안은 **읽는 중**이다.
  ///   예전에는 요청이 진행 중인데 업무 행이 이전 실패('지원 현황을 불러오지
  ///   못했습니다 + 재시도')를 그대로 보였다. 그 사이 controller 는 실패 표시를
  ///   지워(`resetWorkDetailLoad`) 다른 rebuild 가 끼면 확인되지 않은 seed 0 을
  ///   숫자로 말할 수도 있었다. 펼침 경로(_loadingTOs)와 같은 '불러오는 중'을 보인다.
  bool _singleStatsRetrying = false;

  Future<void> _retrySingleTOStats() async {
    if (_singleStatsRetrying) return;
    if (mounted) setState(() => _singleStatsRetrying = true);
    try {
      final target = widget.calendarSlot ??
          (widget.groupItem.groupTOs.isNotEmpty
              ? widget.groupItem.groupTOs.first
              : null);
      if (target != null) {
        await _retryWorkDetailStats(target);
        return;
      }
      // groupTOs가 없는 단건/장기 TO — 통계는 TOGroupItem에 저장된다.
      // [R7-7] 이것도 controller 가 읽는다. 카드는 부르고 다시 그릴 뿐이다.
      await widget.onRetryGroupWorkDetailStats(widget.groupItem);
    } finally {
      if (mounted) setState(() => _singleStatsRetrying = false);
    }
  }

  /// [POSTING-V2-01B] 슬롯 단위 통계 재조회.
  ///
  /// [R7-7] 로딩 자체는 이 카드가 하지 않는다.
  ///
  ///   여기에는 `WorkforceController.loadWorkDetails` 와 **같은 본문**이
  ///   복사되어 있었다 — 같은 서비스 호출, 같은 `setWorkDetails`, 같은
  ///   실패 표시. 두 벌이라서 한쪽만 고쳐졌다: controller 쪽은 실패 뒤
  ///   재시도가 막혀 있었고(7차에 고침) 이쪽은 `resetWorkDetailLoad()` 를
  ///   먼저 불러 피하고 있었다.
  ///
  ///   이제 loader 는 controller 하나이고, 카드는 그것을 부르고 다시 그린다.
  ///   이 위젯에는 새 도메인 계산도 retry 정책도 두지 않는다.
  ///
  ///   [DU1 구현61 · 감사61 §5] 다시 읽는 동안은 그 슬롯 패널이 **읽는 중**이다.
  ///   다중 슬롯 날짜 패널은 `_loadingTOs`(칩 첫 로드)만 보고 있어, 업무 행 재시도
  ///   요청이 진행 중인데 이전 실패 문구 + 재시도를 그대로 보였다(구현60 단일 플래그와 같은 결함).
  ///   로딩 정책을 새로 두는 것이 아니라 표시만 한다 — loader 는 여전히 controller 다.
  final Set<String> _statsRetryingKeys = <String>{};

  Future<void> _retryWorkDetailStats(TOItem item) async {
    final key = item.slot?.id ?? item.to.id;
    if (_statsRetryingKeys.contains(key)) return;
    if (mounted) setState(() => _statsRetryingKeys.add(key));
    try {
      await widget.onRetryWorkDetailStats(item);
    } finally {
      if (mounted) setState(() => _statsRetryingKeys.remove(key));
    }
  }

  /// [POSTING-V2-01B] 카드 내부 조회 실패 표시 — 기존 톤/spacing 재사용.
  /// root 전체를 ERROR로 올리지 않고 실패한 범위만 표시한다.
  Widget _buildDetailErrorBox(
    BuildContext context, {
    required String message,
    VoidCallback? onRetry,
  }) {
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: ResponsiveHelper.spacing(context, 16),
        horizontal: ResponsiveHelper.spacing(context, 8),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded,
              size: ResponsiveHelper.iconSize(context, 16),
              color: AppColors.grey500),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              message,
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.grey600),
            ),
          ),
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 8)),
                // [DU1 구현62 · 감사62 §5] 일정 재시도 터치 최소 48×48 — 320@2.0 85.7×37.0,
                //   360@1.0 50.6×19.0 였다(Size.zero+shrinkWrap). 배율로 줄이지 않는 고정 하한.
                minimumSize: const Size(48, 48),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text('재시도',
                  style: ResponsiveHelper.smallStyle(context,
                          color: Theme.of(context).primaryColor)
                      .copyWith(fontWeight: FontWeight.w600)),
            ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // 다중 슬롯 레이아웃 — 날짜 칩 + 당일 패널
  // ═══════════════════════════════════════════════════════════════

  /// [R7-P1-2 DEVICE.1] 근무일의 요일은 **한국 사업장 달력** 기준이다.
  ///
  ///   `d.weekday` 는 기기 timezone 으로 성분을 읽는다. `slot.date` 는
  ///   KST 자정 instant(예: 2026-09-26 00:00 KST = 2026-09-25 15:00Z)이므로
  ///   UTC 기기에서 하루 앞 요일이 나왔다. 날짜와 요일이 서로 다른 변환을
  ///   쓰면 안 된다 — 둘 다 canonical helper 하나에서 나온다.
  String _weekdayLabel(DateTime d) => FormatHelper.weekday(d);

  /// 칩 상태 색상 — 마감(회색) / 예약(앰버) / 진행중(primary)
  Color _chipStatusColor(ThemeData theme, TOItem item) {
    if (CloseStateUtils.isToItemClosed(item, widget.groupItem.masterTO, _buildNow)) {
      return AppColors.grey400;
    }
    final slotDate = item.slot?.date;
    if (slotDate != null) {
      // KST calendar date 기준 비교 — device timezone 무관
      final today = FormatHelper.toKstDate(_buildNow);
      if (FormatHelper.toKstDate(slotDate).isAfter(today)) {
        return AppColors.warning;
      }
    }
    return theme.primaryColor;
  }

  /// [impl_59] 리스트 모드 '업무별 마감' 대상 — 단기(슬롯) 공고의 슬롯이 정확히 하나로 정해졌을 때만 그 슬롯.
  ///   고정(계약)·장기 공고 · 슬롯 미로드(groupTOs 빔) · 여러 날짜는 null(메뉴 숨김 — 미로드면 숨기는 기존 꼴과 같다).
  TOItem? _listModeWorkDetailTarget() {
    final g = widget.groupItem;
    if (g.masterTO.isContractType || g.isLongTerm) return null;
    if (g.groupTOs.length != 1) return null;
    final only = g.groupTOs.first;
    return only.slot != null ? only : null;
  }

  /// 단건 TO 로딩 중 여부
  bool _isSingleTOLoading() {
    if (widget.isGroupLoading) return true;
    // [DU1 구현60] 업무 행 재시도로 다시 읽는 중(캘린더 슬롯 포함 — 같은 단건 본문)
    if (_singleStatsRetrying) return true;
    // 캘린더 모드: isGroupLoading으로만 판단
    if (widget.calendarSlot != null) return false;
    if (widget.groupItem.groupTOs.isNotEmpty) {
      final firstTO = widget.groupItem.groupTOs.first;
      return widget.loadingTOs.contains(firstTO.slot?.id ?? firstTO.to.id);
    }
    return widget.loadingTOs.contains(widget.groupItem.id);
  }

  /// 단건 TO의 workDetails — 마감시간을 TO 설정으로 계산해 채워 반환
  List<WorkDetailData> _getSingleTOWorkDetails() {
    // 캘린더 슬롯 모드: 해당 슬롯의 workDetails 우선 사용
    if (widget.calendarSlot != null) {
      final calSlot = widget.calendarSlot!;
      final to = widget.groupItem.masterTO;
      final details = calSlot.slot?.workDetails.isNotEmpty == true
          ? calSlot.slot!.workDetails
          : calSlot.workDetails.isNotEmpty
              ? calSlot.workDetails
              : to.workDetails;
      final refDate = calSlot.slot?.date ?? to.rangeStart ?? StaffingClock.now();
      if (to.deadlineType != 'HOURS_BEFORE' || (to.hoursBeforeStart ?? 0) <= 0) {
        return details;
      }
      return details.map((d) {
        if (d.applicationDeadline != null) return d;
        final parts = Kst.hmFields(d.startTime);
        if (parts.count != 2) return d;
        final h = parts.h;
        final m = parts.m;
        if (h == null || m == null) return d;
        // [R6-B J27 · D6] 마감 = 그 KST 근무일의 시작 시각 − N 시간.
        final deadline = SlotDeadline.hoursBeforeStart(refDate, h * 60 + m, to.hoursBeforeStart!);
        return d.copyWith(applicationDeadline: deadline);
      }).toList();
    }

    final to = widget.groupItem.masterTO;
    List<WorkDetailData> details;
    DateTime refDate;

    if (widget.groupItem.groupTOs.isNotEmpty) {
      final firstSlot = widget.groupItem.groupTOs.first;
      // slot.workDetails(SlotModel — loadGroupTOsLight에서 로드됨) 우선,
      // 없으면 TOItem._workDetails(loadWorkDetails에서 로드됨),
      // 그것도 없으면 마스터 TO 템플릿
      final slotWorkDetails = firstSlot.slot?.workDetails ?? [];
      details = slotWorkDetails.isNotEmpty
          ? slotWorkDetails
          : firstSlot.workDetails.isNotEmpty
              ? firstSlot.workDetails
              : to.workDetails;
      // 슬롯의 실제 날짜 사용, 없으면 마스터 TO 기준
      refDate = firstSlot.slot?.date ?? to.rangeStart ?? StaffingClock.now();
    } else {
      details = to.workDetails;
      if (!to.isFlexType) return details;
      refDate = to.rangeStart ?? StaffingClock.now();
    }

    // applicationDeadline이 없으면 TO 설정으로 계산 (기존 데이터 호환)
    if (to.deadlineType != 'HOURS_BEFORE' || (to.hoursBeforeStart ?? 0) <= 0) {
      return details;
    }
    return details.map((d) {
      if (d.applicationDeadline != null) return d;
      final parts = Kst.hmFields(d.startTime);
      if (parts.count != 2) return d;
      final h = parts.h;
      final m = parts.m;
      if (h == null || m == null) return d;
      // [R6-B J27 · D6] 마감 = 그 KST 근무일의 시작 시각 − N 시간.
      final deadline = SlotDeadline.hoursBeforeStart(refDate, h * 60 + m, to.hoursBeforeStart!);
      return d.copyWith(applicationDeadline: deadline);
    }).toList();
  }

  /// 단기 단일슬롯 공고의 가장 이른 지원 마감시간 반환 (캐시 사용)
  /// 실제 계산은 _computeEarliestDeadline() — _updateGroupCache()에서 갱신됨
  DateTime? _getEarliestDeadline() => _cachedEarliestDeadline;

  // ─── [PERF-3] Builder → private helper 메서드 ────────────────────────────

  /// 플렉스 TO: 날짜 슬롯 수 뱃지 (리스트 모드만)
  /// 고정 공고: 공고 마감일 한 줄
  ///
  /// [POSTING-V2-03R.1] 계약기간(`계약 3개월`)은 업무 줄로 옮겼다 — 타입별
  ///   domain detail도 공통 축과 같은 위치에서 읽히는 편이 낫다.
  ///   Row의 Text에 flex 보호가 없어 좁은 폭에서 overflow할 수 있었다.
  Widget _buildLongTermMeta(BuildContext context, TOModel masterTO, bool allClosed) {
    final expiry = !allClosed ? masterTO.formattedPostingExpiry : null;
    if (expiry == null) return const SizedBox.shrink();
    final isPast = masterTO.isPostingExpired;
    // [R7-P1-PRODUCT §20] 미래 마감이면 무조건 orange였다.
    //
    //   한 달 가까이 남은 `지원 마감 10/22`가 지금 처리해야 하는 일처럼
    //   보였다. orange는 `지금 처리 가능한 미완료`에 쓰는 색인데
    //   (§14 color contract), 한 달 뒤의 게시 만료일은 그것이 아니다.
    //   관리자가 그 날짜를 보고 **지금** 할 일이 없다.
    //
    //   새 D-N 기준을 만들지 않았다. 이 줄이 보여 주는 것은 게시 만료일
    //   (`postingExpiryDate`)이고, 거기에는 canonical 임박 개념이 아예
    //   없다 — `isPostingExpired`(지났는가) 하나뿐이다. `isDeadlineUrgent`는
    //   **다른 마감**(applicationDeadline)의 기준이라 여기 쓰면 두 마감을
    //   섞게 된다.
    //
    //   그래서 없는 기준을 지어내는 대신 색만 내린다: 지나지 않은 게시
    //   만료일은 참고 정보(grey)다.
    final color = isPast ? AppColors.grey500 : AppColors.grey600;
    return Padding(
      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 4)),
      child: Row(
        children: [
          Icon(Icons.calendar_month_outlined,
              size: ResponsiveHelper.iconSize(context, 13), color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Flexible(
            child: Text('지원 마감 $expiry',
                style: ResponsiveHelper.smallStyle(context, color: color),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  /// 단기 단일슬롯 공고: 지원 마감시간 표시
  Widget _buildDeadlineMeta(BuildContext context, DateTime now) {
    // [B2 · 판정 §1 행1] 임박 = **열린** 업무 행의 실제 지원 마감까지 0 이상 · 24시간 이하(DeadlineText).
    //   예전 '2시간 미만'(절삭 inHours) 사본과 손 조립 'X시간 Y분'을 공용 판정·문구로 바꿨다. 닫힘은 CloseStateUtils 행 판정.
    //   표시 범위(단기 단일 슬롯 · 마감 기록 있음)는 기존 캐시 [_getEarliestDeadline] 그대로다.
    final earliest = _getEarliestDeadline();
    if (earliest == null) return const SizedBox.shrink();
    final toItem = _getSingleTOItem();
    final masterTO = widget.groupItem.masterTO;
    DateTime? openDeadline;
    for (final d in _getSingleTOWorkDetails()) {
      final dl = d.applicationDeadline;
      if (dl == null || CloseStateUtils.isWorkRowClosed(toItem, masterTO, d, now)) continue;
      if (openDeadline == null || dl.isBefore(openDeadline)) openDeadline = dl;
    }
    final deadline = openDeadline ?? earliest;
    final isPast = deadline.isBefore(now);
    final isSoon = DeadlineText.isImminent(openDeadline, now, closed: false);
    final rem = isSoon ? DeadlineText.remaining(deadline, now) : null;
    final label = rem == null
        ? '지원마감 ${FormatHelper.formatTime(deadline)}'
        : (rem == DeadlineText.atDeadlineLabel ? rem : '마감 $rem');
    // [POSTING-V2-03R.1] 마감 문구 + '마감임박' 배지가 좁은 폭에서 겹치지
    //   않도록 Flexible로 감싼다. 배지는 짧으므로 문구 쪽이 줄어든다.
    return Padding(
      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 6)),
      child: Row(
        children: [
          Icon(
            Icons.timer_off_outlined,
            size: ResponsiveHelper.iconSize(context, 14),
            // [R7-P1-PRODUCT §20] 임박했을 때만 orange.
            //   새 기준을 만들지 않고 바로 위에서 이미 쓰는 `isSoon`을
            //   그대로 쓴다 — `마감임박` 배지가 서는 조건과 같아진다.
            color: isPast
                ? AppColors.grey500
                : (isSoon ? AppColors.warningDark : AppColors.grey600),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          Flexible(
            child: Text(
              label,
              style: ResponsiveHelper.smallStyle(
                context,
                color: isPast
                    ? AppColors.grey500
                    : (isSoon ? AppColors.warningDark : AppColors.grey600),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (isSoon) ...[
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            _buildUrgentBadge(context),
          ],
        ],
      ),
    );
  }

  /// 단기 단일슬롯: 슬롯 개별 제목 (있는 경우)
  Widget _buildSingleSlotTitle(BuildContext context, ThemeData theme) {
    final toItem = widget.groupItem.groupTOs.first;
    final slotTitle = toItem.slot?.title;
    if (slotTitle == null || slotTitle.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 10),
          vertical: ResponsiveHelper.spacing(context, 8),
        ),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.grey200),
        ),
        child: Row(
          children: [
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 8),
                vertical: ResponsiveHelper.spacing(context, 4),
              ),
              decoration: BoxDecoration(
                color: theme.primaryColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                FormatHelper.formatDate(toItem.slot!.date),
                style: ResponsiveHelper.smallStyle(
                  context,
                  color: theme.primaryColor,
                ).copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 10)),
            Expanded(
              child: Text(
                slotTitle,
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────

  /// 단건 TO의 work별 통계
  /// [R7-PRE0] canonical(wdId) → composite 순으로 찾는다.
  ///   키 문자열 하나만 받던 것을 workDetail 자체로 바꿨다 — 호출부마다
  ///   키를 고르게 두면 생산 측과 어긋나는 자리가 또 생긴다.
  Map<String, int>? _getSingleTOStats(WorkDetailData work) {
    if (widget.calendarSlot != null) {
      return work.lookupByIdentity(widget.calendarSlot!.workDetailStats);
    }
    if (widget.groupItem.groupTOs.isNotEmpty) {
      return work
          .lookupByIdentity(widget.groupItem.groupTOs.first.workDetailStats);
    }
    return work.lookupByIdentity(widget.groupItem.workDetailStats);
  }

  /// WorkDetailRow에 전달할 TOItem 반환 (단건 TO는 합성 TOItem 생성)
  TOItem _getSingleTOItem() {
    if (widget.calendarSlot != null) return widget.calendarSlot!;
    if (widget.groupItem.groupTOs.isNotEmpty) {
      return widget.groupItem.groupTOs.first;
    }
    return TOItem(
      to: widget.groupItem.masterTO,
      confirmedCount: widget.groupItem.totalConfirmed,
      pendingCount: widget.groupItem.totalPending,
      totalRequired: widget.groupItem.totalRequired,
      workDetailStats: widget.groupItem.workDetailStats,
      isWorkDetailLoaded: widget.groupItem.isWorkDetailLoaded,
      // [R7-P1-2 DEVICE.1E] 실패 사실을 함께 넘긴다.
      //   이 합성 item 은 업무 상세 행뿐 아니라 **인력 현황 다이얼로그**로도
      //   간다. 카드가 행에만 OR 로 얹어 주던 flag 를 item 자체에 실어야
      //   다음 소비자가 같은 사실을 본다.
      workDetailStatsFailed: _singleTOStatsFailed(),
    );
  }

  /// 선택된 날짜에 해당하는 TO만 필터링
  List<TOItem> _getFilteredGroupTOs() {
    // selectedDate가 null이면 전체 표시 (리스트 뷰)
    if (widget.selectedDate == null) {
      return widget.groupItem.groupTOs;
    }
    
    // selectedDate가 있으면 해당 날짜 TO만 필터링 (캘린더 뷰)
    return widget.groupItem.groupTOs.where((toItem) {
      return Kst.dayKey(toItem.slot?.date ?? toItem.to.date) == Kst.dayKey(widget.selectedDate!); // [DECIDE1 DR-4]
    }).toList();
  }
}

// [DECOMMISSIONED] _ExtendDaysSheet 제거됨 — 게시기간 연장 기능 종료
// 다시 모집하기 → AdminCreateTOScreen(initialTO) → NEW TO ID

// ════════════════════════════════════════════════════════════════════════
// [POSTING-V2-03R.1] collapsed 요약 — 순수 함수
//
// 규칙 하나다: **하나로 확정되지 않으면 대표값을 고르지 않는다.** 첫
// workDetail을 대표로 쓰면 나머지 업무·시간대가 없는 것처럼 보이고, 관리자는
// 카드만 보고 운영을 판단한다. 잘못된 하나보다 "N개"가, 알 수 없으면 생략이 낫다.
// ════════════════════════════════════════════════════════════════════════

/// 업무 요약. 업무가 없으면 null.
@visibleForTesting
String? collapsedWorkSummary(List<WorkDetailData> details) {
  final types = <String>{};
  for (final detail in details) {
    if (detail.workType.isEmpty) continue;
    types.add(detail.workType);
  }
  if (types.isEmpty) return null;
  if (types.length == 1) return types.first;
  return '업무 ${types.length}개';
}

/// 시간 요약. 시간대를 알 수 없으면 null.
@visibleForTesting
String? collapsedTimeSummary(List<WorkDetailData> details) {
  final ranges = <String>{};
  for (final detail in details) {
    if (detail.startTime.isEmpty || detail.endTime.isEmpty) continue;
    ranges.add('${detail.startTime}–${detail.endTime}');
  }
  if (ranges.isEmpty) return null;
  if (ranges.length == 1) return ranges.first;
  return '시간대 ${ranges.length}개';
}

/// [POSTING-V2-03R.1] `지원 현황` CTA가 열 대상.
///
/// 두 경우뿐이다: 날짜가 정해진 슬롯(FLEX·캘린더) 또는 업무가 하나뿐인
/// 고정 공고. 어느 쪽으로도 확정되지 않으면 target 자체를 만들지 않는다 —
/// 임의의 첫 업무·첫 날짜를 고르면 카드에 보이는 것과 다른 곳이 열린다.
class _ApplicantTarget {
  final TOItem? slot;
  final TOItem? toItem;
  final WorkDetailData? work;

  const _ApplicantTarget.slot(TOItem this.slot)
      : toItem = null,
        work = null;

  const _ApplicantTarget.work(TOItem this.toItem, WorkDetailData this.work)
      : slot = null;
}
