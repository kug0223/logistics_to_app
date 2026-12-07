// 지원명단 다이얼로그 — 선택 날짜의 지원자(PENDING) + 확정자(CONFIRMED)
// 공고(TO) → 업무상세별로 묶어서 표시, work_applicants_dialog 카드 스타일 준용

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../models/core/application_model.dart';
import '../../../models/core/attendance_model.dart';
import '../../../models/core/business_model.dart';
import '../../../models/core/employment_contract_model.dart';
import '../../../presentation/presentation.dart' show RelativeTimeText, StatusPresentations;
import '../../../models/core/user_model.dart';
import '../../../models/core/to_model.dart';
import '../../../models/core/work_detail_data.dart';
import '../../../providers/user_provider.dart';
import '../../../permissions/admin_permissions.dart';
import '../../../screens/common/settings_screen.dart';
import '../../../screens/contract/contract_sign_screen.dart' show ContractTemplateWidget;
import '../../../services/contract_service.dart';
import '../../../services/business_posting_readiness.dart';
import '../../../services/firestore_service.dart';
import '../../../services/invite_save_verifier.dart';
import '../../../services/read_bundle_hub.dart';
import 'day_applicants_reads.dart';
import '../../../utils/text_layout.dart';
import '../../../widgets/common/adaptive_action_row.dart';
import '../../../utils/person_label.dart';
import '../../../utils/id_card_helper.dart';
import '../../../utils/contract_attendance_gate.dart';
// trust_score_helper: 신뢰도 점수 시스템 제거 (5A.2A)
import '../../../theme/app_colors.dart';
import '../../../utils/action_guard.dart';
import '../../../utils/dialog_helper.dart';
import '../../../models/ui/day_staffing_row.dart';
import '../../../models/ui/invite_capacity_state.dart';
// [ISG2-REFRESH] 초대 결과 → 전파·재조회 판단 한 곳.
import '../../../models/ui/invite_refresh_outcome.dart';
import '../../../utils/dialog_snapshot_cache.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/perf_log.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/posting_readiness_reason.dart';
import '../../../widgets/admin/invite_state_label.dart';
import '../../../widgets/dialogs/application_policy_acknowledge_sheet.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/week_helper.dart';
import '../../../widgets/app_select_field.dart';
import '../../../widgets/common/app_checkbox.dart';
import '../../../widgets/admin/applicant_row_surface.dart';
import '../../../widgets/admin/contract_attendance_unknown_notice.dart';
import '../../../widgets/common/app_empty_state.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../models/core/contract_template_model.dart' show ContractArticle;
import '../../../widgets/dialogs/contract_template_selector_dialog.dart';
import '../../../widgets/dialogs/styled_dialog.dart';
import '../../../widgets/dialogs/worker_detail_dialog.dart';
import '../../../widgets/dialogs/alternative_work_offer_sheet.dart';
import 'available_workers_bottom_sheet.dart';
import 'invite_method_sheet.dart';
import 'invite_worker_dialog.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../services/contract_batch_dispatch.dart';
import '../../../time/time.dart';
import '../../../business_scope/admin_business_context.dart';
import '../../../presentation/admin_copy_text.dart';
import '../../../presentation/person_name.dart';

part 'day_applicants_dialog_view.dart';
part 'day_applicants_dialog_cards.dart';
part 'day_applicants_dialog_actions.dart';

// ─── 그룹 데이터 (업무 단위) ────────────────────────────────────────────────
/// [UI-SCREEN-CONSISTENCY.1] 행 버튼의 역할 — _actionButton 참고.
enum _ActionRole { primary, secondary, destructive, urgent }

class _GroupData {
  final String? toId;
  final String toTitle;
  final String workType;
  final String startTime;
  final String endTime;
  /// [R7-P1-PRODUCT] canonical row가 오면 덮어쓴다 — final이 아니다.
  ///   지원서에서 유도한 값보다 서버가 준 공고 type이 우선이다.
  bool isLongTerm;

  /// [R7-P1R §14] 장기 초대가 만들어야 하는 약속 범위 — canonical row에서 온다.
  DateTime? workEndDate;
  List<String> workDays = const [];
  /// [8.1E.4] canonical workDetail ID (wdId, new-schema 슬롯)
  final String? wdId;
  final String? workDetailId;   // composite WorkDetail ID (레거시/capacityKey 용)
  int requiredCount;             // 나중에 채움
  /// [R8-P7.3] 정원을 실제로 읽었는가.
  ///   슬롯 정원 조회가 실패하면 requiredCount 가 0 으로 남는데,
  ///   그건 "정원 0"이 아니라 "모른다"다. 둘을 갈라 놓지 않으면
  ///   화면이 "확정 N / 0"이라고 단정한다.
  bool requiredCountKnown;
  /// [R2] slot canonical id. 지원자가 0명인 모집 단위에서도 초대 CTA가 서려면
  /// slotId를 지원서에서 유도하면 안 된다 — slot 자신이 알려줘야 한다.
  String? slotId;
  final List<ApplicationModel> pendingApps = [];
  final List<ApplicationModel> confirmedApps = [];

  /// [R2.2] 아직 응답하지 않은 초대. pendingApps와 합치지 않는다 —
  /// 지원은 지원자가 표시한 관심이고 초대는 관리자가 먼저 보낸 제안이다.
  final List<ApplicationModel> invitedApps = [];

  /// [R2.2] 응답·종료된 초대 (거절·철회·만료·자동종료). 최근 것만 보여준다.
  final List<ApplicationModel> closedInvites = [];

  /// [R2.2.1] 수락되어 자리를 가져간 초대 (CONFIRMED/CONTRACT_PENDING + invitedAt).
  ///
  ///   확정자 명단에만 있으면 그 사람이 스스로 지원해 승인된 것인지 관리자가
  ///   초대해 수락한 것인지 구분할 수 없다. 초대를 보낸 쪽은 그 초대가 어떻게
  ///   끝났는지 알아야 한다. 새 status enum 없이 invitedAt으로 구분한다 —
  ///   invitedAt은 callableInviteWorker만 쓰고 수락 시에도 지워지지 않는다.
  final List<ApplicationModel> acceptedInvites = [];

  /// [R2.2.1] slot이 말하는 확정 수 — `workDetailCounts[wdId].confirmedCount`.
  ///
  ///   근로자 화면의 `workInstanceFull`이 쓰는 **바로 그 값**이다. 지원서에서
  ///   세지 않는다. null = 이 모집 단위의 canonical row가 없다(UNKNOWN).
  int? canonicalConfirmed;

  /// [R2 FINAL] slot이 말하는 **종료** 여부. 정원이 찬 것과 다른 사실이다.
  bool canonicalClosed = false;

  /// [INVITE-CLOSURE-PROJECTION] 이 단위에 이미 발송된 초대가 **끝났는가**.
  ///   [canonicalClosed](공개 모집 종료)와 다르다 — 공개 지원 접수만 자동
  ///   마감된 단위의 초대는 기한까지 수락될 수 있다. 서버 row 가 말한다.
  bool canonicalInviteEnded = false;

  /// 공개 모집은 끝났지만 이미 보낸 초대는 살아 있는 단위인가.
  bool get invitesOutliveIntake => canonicalClosed && !canonicalInviteEnded;

  /// [INVITE-TERMINAL] 서버가 읽은 시각 기준 **새 초대**를 보낼 수 있는가.
  bool canonicalInviteOpen = false;

  /// [INVITE-TERMINAL] 공개 지원은 자동 마감됐지만 인력 초대는 가능한 단위의 부족.
  ///   공개 부족([shortage])은 0 이다(채울 공개 모집이 없다). 이 값은 초대 CTA
  ///   한 곳만 쓴다 — 통계·헤더의 부족을 다시 열지 않는다.
  int get privateInviteShortage {
    if (!invitesOutliveIntake || !canonicalInviteOpen) return 0;
    return staffingShortageOf(
          capacity: inviteCapacityState,
          requiredCount: requiredCount,
          seatedConfirmed: seatedConfirmed,
        ) ??
        0;
  }

  /// [INVITE-CLOSURE-PROJECTION] **초대**의 지금 상태 — 서버 수락 tx 와 같은 판정.
  ///
  ///   [capacityState] 는 공개 모집(부족·초대 CTA)의 상태라 그대로 둔다 —
  ///   공개 지원이나 새 초대 버튼을 다시 열지 않는다. 초대 행만 이 값을 쓴다:
  ///   자동 접수 마감이면 종료가 아니라 단위 정원(찼는가)으로 본다.
  InviteCapacityState get inviteCapacityState {
    if (!invitesOutliveIntake) return capacityState;
    if (!requiredCountKnown) return InviteCapacityState.unknown;
    return inviteCapacityStateOf(
      canonicalConfirmed: canonicalConfirmed,
      requiredCount: requiredCount,
      isClosed: false,
    );
  }

  _GroupData({
    required this.toId,
    required this.toTitle,
    required this.workType,
    required this.startTime,
    required this.endTime,
    required this.isLongTerm,
    this.wdId,
    this.workDetailId,
    this.requiredCount = 0,
    this.requiredCountKnown = true,
    this.slotId,
  });

  // 공고 고유 키 (공고 헤더 그룹핑용)
  String get toKey => toId ?? 'noid_$toTitle';

  // [8.1E.4] 업무 고유 키 — wdId 우선, composite fallback, legacy fallback
  String get groupKey {
    final wKey = wdId?.isNotEmpty == true
        ? wdId!
        : (workDetailId?.isNotEmpty == true
            ? workDetailId!
            : '${workType}_${startTime}_$endTime');
    return '${toId ?? toTitle}_$wKey';
  }

  // capacity 맵에서 찾을 때 사용할 키 (composite 기반 _workDetailCapacityMap 과 일치)

  /// 이 모집 단위가 지금 초대를 받을 수 있는가 — 세 상태.
  ///
  ///   `bool?`로 두었더니 호출부가 `!= true`라고 쓸 수 있었고, Dart에서
  ///   `null != true`는 true라 UNKNOWN이 `자리 있음`으로 새어 들어갔다.
  ///   enum은 세 갈래를 각각 쓰지 않고는 분기할 수 없게 만든다.
  ///
  ///   근로자 화면의 `workInstanceFull`과 같은 식을 쓴다 — 관리자가 다른 식을
  ///   쓰면 한쪽은 `수락 불가`, 다른 쪽은 `초대 중`이 되는 모순이 생긴다.
  InviteCapacityState get capacityState => requiredCountKnown
      // [R8-P7.3] 정원을 못 읽었으면 자리가 남았는지도 찼는지도 말할 수 없다.
      //   기존 UNKNOWN 계약에 그대로 태운다 — 새 상태를 만들지 않는다.
      ? inviteCapacityStateOf(
          canonicalConfirmed: canonicalConfirmed,
          requiredCount: requiredCount,
          isClosed: canonicalClosed,
        )
      : InviteCapacityState.unknown;

  /// capacity를 알고 있고 자리가 남았다 — 이것만 `초대 중`이다.
  List<ApplicationModel> get activeInvites =>
      inviteCapacityState == InviteCapacityState.available ? invitedApps : const [];

  /// 자리가 **다 찼다**.
  ///
  ///   상태는 INVITED 그대로 둔다. 자리가 다시 열리면 다시 수락 가능해지는
  ///   현재 정책을 보존해야 하므로, 표시 때문에 CANCELED로 바꾸지 않는다.
  List<ApplicationModel> get staleInvites =>
      inviteCapacityState == InviteCapacityState.full ? invitedApps : const [];

  /// 모집이 **종료됐다**. 자리가 남아 있어도 더 이상 뽑지 않는다.
  ///
  ///   `closedInvites`(거절·철회·만료된 초대 기록)와 다른 개념이다.
  ///   여기 있는 초대는 아직 INVITED이고, 끝난 것은 초대가 아니라 모집이다.
  List<ApplicationModel> get unitClosedInvites =>
      inviteCapacityState == InviteCapacityState.closed ? invitedApps : const [];

  /// 이 모집 단위의 **자리를 차지한** 확정 수.
  ///
  ///   NO_SHOW 대체충원으로 좌석을 반납한 확정(`staffingReleasedAt`)은 status가
  ///   CONFIRMED로 남지만 정원을 소모하지 않는다. canonical
  ///   `workDetailCounts.confirmedCount`도 그때 함께 내려간다.
  int get seatedConfirmed =>
      confirmedApps.where((a) => !a.isStaffingReleased).length;

  /// 부족 — 이 화면의 **모든** 표면이 이것만 쓴다.
  ///
  ///   이전에는 통계 스트립·초대 CTA·초대 방법 시트가 각자 계산했다.
  ///   식이 조금씩 달라 같은 다이얼로그 안에서 `부족 2`라고 적힌 버튼을 눌렀는데
  ///   열린 시트는 `부족 1`이라고 말할 수 있었다.
  ///
  ///   · 초대(INVITED)는 빼지 않는다 — 초대는 자리를 확보하지 않는다.
  ///   · 대기(PENDING)도 빼지 않는다 — 같은 이유.
  ///   · 종료된 모집 단위는 채울 수 없으므로 부족이 아니다
  ///     (callableGetStaffingReadiness·DayStaffingRow.shortage와 같은 계약).
  ///   [R7-P1-3] 식 자체는 `staffingShortageOf`가 갖는다 — WorkApplicantsDialog가
  ///   같은 모집 단위를 열 때 여기 있는 식을 다시 쓰기 위해서다.
  ///   이 getter는 UNKNOWN을 0으로 내리지 않는다: 호출부가 이미
  ///   `isCapacityUnknown`을 따로 분기하고 있고, 그 경로에서 CTA는 서지 않는다.
  int get shortage =>
      staffingShortageOf(
        capacity: capacityState,
        requiredCount: requiredCount,
        seatedConfirmed: seatedConfirmed,
      ) ??
      0;

  /// capacity를 모른다 — 수락 가능한지도 찼는지도 말할 수 없다.
  List<ApplicationModel> get unknownInvites =>
      inviteCapacityState == InviteCapacityState.unknown ? invitedApps : const [];

  /// 인력 현황을 읽지 못해 충원 판단을 할 수 없는 상태.
  bool get isCapacityUnknown =>
      capacityState == InviteCapacityState.unknown;
}

// ─── 다이얼로그 ────────────────────────────────────────────────────────────────
class DayApplicantsDialog extends StatefulWidget {
  /// [bundle7 · 감사317 §5] 첫 열기 병렬군의 읽기 묶음 항목 — 각 인자는 원래 읽기 경계가 보내는 맵과 **같은 함수**로 만든다
  ///   (dayApplicantReviewParams · confirmedWorkersParams · adminDayParams · adminWeekParams · 회차 {businessId, dateMs}).
  ///   이름·인자가 원래 호출과 같아야 경계가 꺼내 쓴다 — 시험(B7-D)이 실제 읽기 경계로 확인한다.
  static List<ReadBundleItem> firstEntryBundleItems(String bizId, DateTime date) {
    final (dayStart, _) = FormatHelper.kstDayRange(date);
    return [
      ReadBundleItem('callableGetDayStaffingDetail',
          {'businessId': bizId, 'dateMs': dayStart.millisecondsSinceEpoch}),
      ReadBundleItem('callableGetApplicationsByBiz',
          ApplicationFirestore.dayApplicantReviewParams(date: date, businessId: bizId)),
      for (final p in ApplicationFirestore.confirmedWorkersParams(date: date, businessId: bizId))
        ReadBundleItem('callableGetApplicationsByBiz', p),
      ReadBundleItem('callableGetAdminAttendances',
          AttendanceFirestore.adminDayParams(businessId: bizId, date: date)),
      ReadBundleItem('callableGetAdminAttendances', AttendanceFirestore.adminWeekParams(
          businessId: bizId, weekStart: WeekHelper.weekStart(date), weekEnd: WeekHelper.weekEnd(date))),
    ];
  }

  final DateTime date;
  final List<String> businessIds;
  final List<BusinessModel> businesses;
  /// 특정 공고로 필터링 (TOGroupCard 명단 보기에서 사용). null이면 전체 표시.
  final String? filterToId;

  /// [R8 O03] 읽기 경계. 주지 않으면 실제 서비스로 간다.
  ///   화면의 계산(그룹 구성·머리말·scope label)은 그대로 이 위젯이 한다.
  final DayApplicantsReads? reads;

  const DayApplicantsDialog({
    super.key,
    required this.date,
    required this.businessIds,
    required this.businesses,
    this.filterToId,
    this.reads,
    this.businessesFuture,
    this.debugReloadHook,
    this.initialBusinessId,
  });

  /// [BUNDLE1 · 다중 사업장] 처음 보일 사업장. 주면 직전 사용 사업장(저장값)으로 바꾸지 않는다 —
  ///   홈 '업무별 현황' 범위 시트에서 고른 사업장 그대로 연다(카드와 다른 범위로 열리지 않게).
  final String? initialBusinessId;

  /// [impl_25 · L48] 시험 전용 — 처리 뒤 다시 읽기(명단 유지)를 시험이 직접 부를 수 있게 넘긴다.
  ///   운영 호출부는 주지 않는다(null).
  @visibleForTesting
  final void Function(Future<void> Function() reloadAfterMutation)? debugReloadHook;

  /// [PERF-P8] 사업장 문서를 아직 받는 중이면 여기로 넘긴다 — 다이얼로그는 **바로 열리고** 명단을 읽기 시작한다.
  ///   이 future 가 끝나기 전에는 사업장 문서가 필요한 행동(계약서 작성·신분증 요청·대체 근무 등)을
  ///   실행하지 않는다(확인 중 안내). 실패하면 빈 목록 — 예전 '사업장 정보를 불러올 수 없습니다' 경로 그대로.
  ///   null 이면 [businesses] 가 이미 확정된 목록이다(기존 호출부).
  final Future<List<BusinessModel>>? businessesFuture;

  @override
  State<DayApplicantsDialog> createState() => _DayApplicantsDialogState();
}

class _DayApplicantsDialogState extends State<DayApplicantsDialog> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  final FirestoreService _svc = FirestoreService();
  late final DayApplicantsReads _reads =
      widget.reads ??
      DayApplicantsReads.debugOverride ??
      DayApplicantsReads.of(_svc);

  bool _isLoading = true;
  bool _isProcessing = false;

  /// [PERF-P8] 이 다이얼로그가 쓰는 사업장 문서 — 처음엔 [DayApplicantsDialog.businesses], future 가 있으면 그 결과.
  late List<BusinessModel> _businesses = widget.businesses;

  /// [PERF-P8] 사업장 문서를 아직 받는 중(사업장 문서가 필요한 행동 잠금).
  late bool _businessesPending = widget.businessesFuture != null;

  /// 사업장 문서가 필요한 행동의 공통 문턱 — 받는 중이면 안내하고 false.
  bool _businessesReadyOrHint() {
    if (!_businessesPending) return true;
    ToastHelper.showInfo('사업장 정보를 확인하고 있어요. 잠시 후 다시 눌러 주세요');
    return false;
  }

  /// 일괄 처리 진행 상황 — null이면 진행 중 아님.
  /// 순차 처리라 인원에 비례해 걸리므로 몇 명째인지 보여 준다.
  ({int done, int total})? _batchProgress;
  bool _hasChanges = false;
  String? _selectedBusinessId;

  // [POSTING-V2-02G.1] 권한은 **이 다이얼로그가 보고 있는 사업장** 기준이다.
  //
  // UserProvider.can()은 Shell에서 선택한 사업장의 권한이라, 여기서 다른
  // 사업장의 지원자를 보고 있으면 실행 불가능한 액션이 활성화된다.
  // 서버는 confirm/reject/cancel 모두 대상 사업장의 canManageTo를 요구한다.
  // 사업장을 특정할 수 없을 때만 기존 판정으로 폴백한다.
  /// [R6 J20·J21] 이 창이 고른 사업장(실제 대상)에서 [perm] 이 **검증된 허용**인가 — 구독 오류·읽기 실패·
  ///   사장 목록 밖·대상 없음은 열지 않는다(선택/첫 사업장 대입 0). build 의 구독은 [build] 가 한다.
  bool _canForSelectedBiz(Perm perm) =>
      AdminPermissions.of(context, listen: false).check(perm, _selectedBusinessId) == PermissionCheck.allowed;

  List<ApplicationModel> _pendingApps = [];
  List<ApplicationModel> _confirmedApps = [];
  List<_GroupData> _cachedGroups = [];
  Map<String, UserModel> _userMap = {};
  // [REISSUE-RECOVERY] 조회 실패(unresolved)와 "계약 없음"을 구별해 담는다.
  ContractStatusBatch _contractStatusMap = const ContractStatusBatch();

  /// [REISSUE-RECOVERY] **지금 이 지원서에 계약서를 보내는 것이 행동인가.**
  ///
  ///   두 사실의 곱이다.
  ///     · 계약서가 **없다고 확인됐다** — 조회 실패는 아니다(ERROR ≠ ZERO)
  ///     · 보낼 수 있는 관계다 — 좌석 반납·해지 승인은 제외
  ///       (서버 `srvNeedsContractIssue` 와 같은 한 벌: `isContractIssuable`)
  ///
  ///   미발송 탭·홈 할 일은 그 서버 판정을 쓴다. 이 다이얼로그가 다른 조건을
  ///   쓰면 같은 사실을 두 화면이 다르게 말한다.
  ///   [NOSHOW-CONTRACT-GUARD] 세 번째 사실 — 그 근무일 근태가 노쇼·결근이 아니다
  ///   (서버 `srvContractBlockedByAttendance` 와 같은 규칙, 근태를 모르면 단기는 아니다).
  /// [CONTRACT-BEFORE-CHECKIN] 다시 읽은 목록에서 그 확정자 — 확정 직후 계약 작성으로 넘길 최신 지원서.
  ApplicationModel? _confirmedAppById(String id) {
    for (final g in _buildGroups()) {
      for (final a in g.confirmedApps) {
        if (a.id == id) return a;
      }
    }
    return null;
  }

  bool _needsContractIssue(ApplicationModel app) =>
      _contractStatusMap.isMissingContract(app.id) &&
      app.isContractIssuable &&
      ContractAttendanceGate.clearForIssue(app, _contractBlockedAppIds);

  /// [DIALOG-VISUAL-CLOSE] 계약서가 없는 확정 행의 배지 — `계약서 작성` 버튼과 같은 판정.
  ///   · 발행할 수 있다 → `계약서 작성 필요`(지금 할 수 있는 다음 일, orange)
  ///   · 단기인데 근태를 못 읽었다 → `근태 확인 필요`(위 안내의 `다시 시도`가 할 일)
  ///   · 노쇼·결근 근무일·좌석 반납·해지 → `계약 대상 아님`(기록, gray)
  ({IconData icon, String label, Color color}) _missingContractChip(
      ApplicationModel app) {
    if (_needsContractIssue(app)) {
      return (
        icon: Icons.assignment_late_outlined,
        label: '계약서 작성 필요',
        color: AppColors.warningDark,
      );
    }
    if (app.isContractIssuable &&
        _contractBlockedAppIds == null &&
        ContractAttendanceGate.attendanceDocId(app) != null) {
      return (
        icon: Icons.help_outline,
        label: '근태 확인 필요',
        color: AppColors.grey600,
      );
    }
    return (
      icon: Icons.do_not_disturb_alt_outlined,
      label: '계약 대상 아님',
      color: AppColors.grey600,
    );
  }

  /// [NOSHOW-CONTRACT-GUARD] 노쇼·결근으로 기록된 지원서 id. null = 근태를 읽지 못했다.
  Set<String>? _contractBlockedAppIds;
  bool _contractAttRetrying = false;

  /// 근태를 몰라서 `계약서 작성` 을 **내지 않은** 행이 있는가 — 그때만 안내한다.
  bool get _contractAttendanceSuppressed =>
      _contractBlockedAppIds == null &&
      _canForSelectedBiz(Perm.manageContract) &&
      _confirmedApps.any((a) =>
          _contractStatusMap.isMissingContract(a.id) &&
          a.isContractIssuable &&
          ContractAttendanceGate.attendanceDocId(a) != null);

  /// 근태만 다시 읽는다(명단 전체를 다시 부르지 않는다).
  Future<void> _retryContractAttendance() async {
    final bizId = _selectedBusinessId;
    final read = _reads.contractAttendances;
    if (bizId == null || read == null || _contractAttRetrying) return;
    setState(() => _contractAttRetrying = true);
    Set<String>? blocked;
    try {
      blocked = ContractAttendanceGate.blockedIds(
          _confirmedApps, await read(businessId: bizId, date: widget.date));
    } catch (e) {
      debugPrint('⚠️ [NOSHOW-CONTRACT-GUARD] 근태 재조회 실패: $e');
      blocked = null;
    }
    if (!mounted || _selectedBusinessId != bizId) return;
    setState(() {
      _contractBlockedAppIds = blocked;
      _contractAttRetrying = false;
    });
  }
  /// 이번 주 근무 횟수. null = 읽지 못함([R6 J14] '주0회'로 접지 않는다 — 배지만 '확인 불가').
  Map<String, int>? _weeklyWorkCountMap = {};
  Map<String, int> _workDetailCapacityMap = {};
  /// [R8-P7.3] 정원을 읽지 못했다 — "정원 0"과 다른 상태다.
  bool _capacityUnknown = false;

  /// 슬롯별 업무 id — 정원 표시를 위해 **이미** 읽는 응답에서 함께 기억한다.
  ///   키 '${toId}|${slotId}'. 없으면 모른다(읽기 실패·다른 슬롯) — 그때는 제안 버튼을 지금처럼 둔다.
  Map<String, Set<String>> _slotWorkDetailIds = {};

  /// 이 지원서의 슬롯에 **다른 업무가 없다고 확실할 때만** true. 이름이 같아도 시간대·id 가 다르면 다른 업무다
  ///   (id 로만 센다). 표시 편의일 뿐이다 — 제안하면 서버가 다시 판정한다.
  bool _surelyNoOtherWork(ApplicationModel app) {
    final ids = _slotWorkDetailIds['${app.toId}|${app.slotId}'];
    if (ids == null || ids.isEmpty) return false;
    final own = app.wdId?.isNotEmpty == true ? app.wdId : app.workDetailId;
    return ids.length == 1 && own != null && ids.contains(own);
  }

  // [SYSTEM-INTEGRATION-R2] 이 날짜의 FLEX 모집 단위 전체 (slot canonical).
  //
  //   그룹을 지원서에서만 만들면 지원자가 0명인 모집 단위는 그룹 자체가 생기지
  //   않는다. Home이 `3명 부족 ›`이라고 보내 놓고 다이얼로그는 비어 있고,
  //   부족을 해결할 `인력 초대` 버튼도 함께 사라진다 — 부족이 가장 심한 상태에서
  //   해결 수단이 없어진다. 부족은 지원서가 아니라 slot capacity에 속한다.
  //
  //   null = 조회 실패(UNKNOWN). 빈 목록(성공)과 구분한다 —
  //   실패를 빈 목록으로 바꾸면 `충원할 것이 없다`는 거짓 주장이 된다.
  List<DayStaffingRow>? _dayStaffingRows = const [];

  /// [SYSTEM-INTEGRATION-R2.2] 이 날짜의 초대 현황.
  ///
  ///   초대를 보낸 뒤 관리자가 그 결과를 볼 곳이 없었다. INVITED Application은
  ///   만들어지고 자리의 pendingCount도 올라가는데, 관리자 화면 어디에도
  ///   `INVITED`를 읽는 곳이 없었다 — 누구에게 보냈는지, 몇 건이 응답을
  ///   기다리는지, 누가 거절했는지를 알 수 없었다.
  ///
  ///   null = 조회 실패(UNKNOWN). `초대 중 0명`으로 바꾸지 않는다.
  List<ApplicationModel>? _dayInvitations = const [];

  final Set<String> _selectedIds = {};
  final Set<String> _starredIds = {};
  Map<String, String> _idCardStatusMap = {};
  // 근무 이력 있는 확정자에게 확정취소 버튼 노출 방지용 맵
  // key = userId, value = 오늘 날짜에 checkIn 기록 존재 여부
  Map<String, bool> _hasWorkedMap = {};
  // 당일 NO_SHOW 상태인 출근 기록의 applicationId 집합
  // "대체 인력 충원" 버튼 표시 조건에 사용
  Set<String> _noShowApplicationIds = {};
  // 파트변경 다이얼로그용 TO 캐시 — 같은 TO 재탭 시 서버 읽기 생략
  final Map<String, TOModel> _toCache = {};
  bool _isBatchMode = false;
  // BUG-1 수정: 전역 bool → 그룹 key로 스코프화.
  // 전역이면 다중 그룹 시 그룹A 선택 모드가 그룹B UI에도 반영됨.
  String? _idCardSelectGroupKey;       // null = 선택 모드 없음
  final Set<String> _selectedIdCardUserIds = {};
  // BUG-3 수정: 동일 이유로 전역 bool → 그룹 key 스코프화.
  String? _contractBatchGroupKey;      // null = 처리 중 없음

  /// [impl_25 · L48] 지원명단 읽기 차례 — **마지막에 시작한** 읽기만 화면에 앉는다.
  ///   예전에는 사업장이 같으면 겹친 두 읽기가 둘 다 앉아, 늦게 끝난 옛 읽기가 새 결과를 덮었다.
  int _loadGen = 0;

  /// [impl_25 · L48] 마지막으로 **성공해 앉은** 명단의 사업장 — 처리 뒤 다시 읽을 때 명단을 유지해도 되는가의 기준.
  String? _loadedOkBizId;

  /// [impl_25 · L48] 처리 뒤 다시 읽는 중 — 명단을 지우지 않고(전체 스피너 0) 누르기만 잠근다.
  ///   보이는 명단은 처리 **전** 읽기라 방금 처리한 행이 아직 버튼을 달고 있다 — 새 명단이 앉을 때까지 쓰기 0.
  ///   숫자·확정 표시를 미리 바꾸지 않는다(서버에서 다시 읽은 결과만 앉힌다).
  bool _refreshingAfterMutation = false;

  // ── [U304b perf1] 첫 로딩 계측 · 직전 결과(L2) ──
  /// 다이얼로그 열림부터의 시계(ALFIT_PERF 빌드에서만).
  final Stopwatch? _perfSw = PerfLog.span();
  bool _perfFirstLoad = true;

  /// 직전 결과를 보여 주는 중이면 그 결과의 확인 시각 — 새 결과가 앉거나 실패하면 null.
  ///   보여 주는 동안은 처리 뒤 다시 읽기와 같은 상태다(`_refreshingAfterMutation` · 본문 누르기 잠금).
  DateTime? _snapshotShownAt;

  // ── Lifecycle ──────────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    // [특이사항] businessIds는 반드시 _getAdminBusinesses()가 반환한 서버 검증 목록만 전달해야 한다.
    // 다이얼로그 내부에서 businessId 소속 재검증을 하지 않으므로,
    // 호출부가 신뢰할 수 없는 출처의 ID를 전달하면 크로스-사업장 쿼리가 실행된다.
    _selectedBusinessId = (widget.initialBusinessId != null &&
            widget.businessIds.contains(widget.initialBusinessId))
        ? widget.initialBusinessId
        : (widget.businessIds.isNotEmpty ? widget.businessIds.first : null);
    PerfLog.mark('PERF_DLG.day.open', () => {'nBiz': widget.businessIds.length});
    final bizFuture = widget.businessesFuture;
    if (bizFuture != null) {
      bizFuture.then((list) {
        if (!mounted) return;
        setState(() {
          _businesses = list;
          _businessesPending = false;
        });
      }, onError: (Object e) {
        debugPrint('⚠️ DayApplicantsDialog 사업장 정보 로드 실패: $e');
        if (!mounted) return;
        setState(() => _businessesPending = false);
      });
    }
    _applySavedBusinessThenLoad();
  }

  Future<void> _applySavedBusinessThenLoad() async {
    if (widget.businessIds.length > 1 && widget.initialBusinessId == null) {
      // [R6 J11] 기기 단위 옛 키 대신 계정별 공용 focus(A1) — 읽기가 끝난 뒤 지금 계정·범위로 확인한 값만.
      final saved = await AdminBusinessContext.maybeOf(context)?.settledFocusIn(widget.businessIds);
      if (saved != null && mounted) {
        setState(() => _selectedBusinessId = saved);
      }
    }
    if (!mounted) return;
    widget.debugReloadHook?.call(() => _load());
    // 같은 계정·사업장·날짜의 직전 결과가 있으면 먼저 보이고(누르기 잠금 · 확인 시각 표시)
    //   처리 뒤 다시 읽기와 같은 길로 새로 읽는다. 없으면 예전처럼 비우고 로딩.
    final seeded = _applySnapshotIfAny();
    // [bundle7] 첫 병렬군을 읽기 묶음 1왕복으로 미리 받는다 — 각 읽기 경계는 같은 이름·인자의 결과를 한 번 꺼낸다.
    //   손잡이는 이 첫 읽기가 끝난 뒤 놓는다(도착 전에 놓으면 꺼낸 쪽이 원래 호출을 한 번 더 한다).
    final firstEntry = _prefetchFirstEntry(_selectedBusinessId);
    _load(keepVisible: seeded).whenComplete(() => firstEntry?.release());
  }

  /// 첫 병렬군(회차 현황 · 지원 검토 · 확정 명단 2 · 같은 날 근태 · 주간 근태)을
  ///   읽기 묶음 1왕복으로 미리 받는다([DayApplicantsDialog.firstEntryBundleItems]).
  ///   의존 순서는 그대로다 — 신분증 상태(확정자 목록에 기대는 것)는 1단계 뒤에 묶음 인스턴스로 따로 받는다.
  ///   운영 읽기(주입 대역 없음)에서만 · 사업장이 정해졌을 때만. 구서버면 허브가 같은 호출들을 동시에 개별로 보낸다.
  ReadBundleHandle? _prefetchFirstEntry(String? bizId) {
    if (bizId == null || bizId.isEmpty) return null;
    if (widget.reads != null || DayApplicantsReads.debugOverride != null) return null;
    return ReadBundleHub.instance.prefetch(
        DayApplicantsDialog.firstEntryBundleItems(bizId, widget.date),
        perfCall: 'day/readBundle');
  }

  // ── 직전 결과 먼저 보이기 ─────────────────────────────

  bool get _snapshotEnabled =>
      (widget.reads == null && DayApplicantsReads.debugOverride == null) ||
      DialogSnapshotCache.debugForceEnabled;

  String? _snapshotKeyFor(String? bizId) {
    if (!_snapshotEnabled || bizId == null || bizId.isEmpty) return null;
    String? uid;
    try {
      uid = context.read<UserProvider>().currentUser?.uid;
    } catch (_) {
      uid = null;
    }
    if (uid == null || uid.isEmpty) return null;
    final d = widget.date;
    return DialogSnapshotCache.key(
        'day', uid, bizId, DateTime.utc(d.year, d.month, d.day), widget.filterToId ?? '');
  }

  bool _applySnapshotIfAny() {
    final bizId = _selectedBusinessId;
    final key = _snapshotKeyFor(bizId);
    if (key == null) return false;
    final snap = DialogSnapshotCache.read<_DaySnapshot>(key);
    if (snap == null) return false;
    final v = snap.value;
    setState(() {
      _pendingApps = v.pending;
      _confirmedApps = v.confirmed;
      _userMap = v.userMap;
      _contractStatusMap = v.contractMap;
      _weeklyWorkCountMap = v.weeklyMap;
      _workDetailCapacityMap = v.capacityMap;
      _dayStaffingRows = v.staffingRows;
      _dayInvitations = v.invitations;
      _idCardStatusMap = v.idCardMap;
      _starredIds
        ..clear()
        ..addAll(v.starredIds);
      _hasWorkedMap = v.hasWorkedMap;
      _noShowApplicationIds = v.noShowIds;
      _contractBlockedAppIds = v.contractBlocked;
      _capacityUnknown = v.capacityUnknown;
      _slotWorkDetailIds = v.slotWorkDetailIds;
      _toCache
        ..clear()
        ..addAll(v.toCache);
      _loadedOkBizId = bizId;
      _snapshotShownAt = snap.savedAt;
      _isLoading = false;
      _rebuildGroups();
    });
    PerfLog.mark('PERF_DLG.day.first_content', () => {
          'src': 'snapshot',
          'sinceMs': _perfSw?.elapsedMilliseconds ?? -1,
          'n': v.pending.length + v.confirmed.length,
        });
    return true;
  }

  void _saveSnapshot(String bizId) {
    final key = _snapshotKeyFor(bizId);
    if (key == null) return;
    DialogSnapshotCache.write(key, _DaySnapshot(
      pending: _pendingApps,
      confirmed: _confirmedApps,
      userMap: _userMap,
      contractMap: _contractStatusMap,
      weeklyMap: _weeklyWorkCountMap,
      capacityMap: _workDetailCapacityMap,
      staffingRows: _dayStaffingRows,
      invitations: _dayInvitations,
      idCardMap: _idCardStatusMap,
      starredIds: Set<String>.of(_starredIds),
      hasWorkedMap: _hasWorkedMap,
      noShowIds: _noShowApplicationIds,
      contractBlocked: _contractBlockedAppIds,
      capacityUnknown: _capacityUnknown,
      slotWorkDetailIds: _slotWorkDetailIds,
      toCache: Map<String, TOModel>.of(_toCache),
    ));
  }

  /// 로드 완료(성공·실패) 계측 — 첫 로드와 이후 로드를 구별한다.
  void _perfLoaded({required bool ok, int n = 0}) {
    if (!PerfLog.enabled) return;
    final first = _perfFirstLoad;
    _perfFirstLoad = false;
    PerfLog.mark('PERF_DLG.day.loaded', () => {
          'sinceMs': _perfSw?.elapsedMilliseconds ?? -1,
          'ok': ok,
          'first': first,
          'n': n,
        });
  }

  // [CROSS-DOMAIN-R5.1F.2] 이 다이얼로그가 보고 있는 사업장은 selected와 다를
  //   수 있고, 사업장 선택기로 바뀌기도 한다. 보고 있는 **하나만** 구독하고,
  //   바뀌면 구독을 옮겨 단다. 닫히면 끊는다 — 상시 구독이 아니다.
  String? _watchedBizId;
  VoidCallback? _releasePermsWatch;

  void _watchPermsFor(String? bizId) {
    if (_watchedBizId == bizId) return;
    _releasePermsWatch?.call();
    _releasePermsWatch = null;
    _watchedBizId = bizId;
    if (bizId == null || !mounted) return;
    _releasePermsWatch =
        context.read<UserProvider>().watchBusinessPermissions(bizId);
  }

  @override
  void dispose() {
    _releasePermsWatch?.call();
    super.dispose();
  }

  String _bizName(String? bizId) {
    if (bizId == null) return '';
    for (final b in _businesses) {
      if (b.id == bizId) return b.name;
    }
    return bizId;
  }

  /// [impl_25 · L48] [keepVisible] 기본 true = 처리(확정·거절·취소·계약 발송 등) 뒤 다시 읽기 — 지금 같은 사업장의 정상
  ///   명단을 보이는 중이면 그 명단을 유지한 채 잠그고, 새 결과가 앉을 때 한 번에 바꾼다. 첫 읽기·사업장 바꿈은 false
  ///   (예전처럼 비우고 로딩). 어느 쪽이든 **이번 읽기의 결과는 지역 값([_DayLoadAcc] 포함)으로 모아 차례 확인 뒤 한 번에**
  ///   앉힌다 — 예전에는 하위 읽기가 `_capacityUnknown`·`_slotWorkDetailIds`·`_toCache` 를 읽는 도중에 직접 고쳐,
  ///   겹친 읽기가 서로의 값을 섞었다.
  Future<void> _load({bool keepVisible = true}) async {
    final bizId = _selectedBusinessId;
    // 사업장이 정해지는 유일한 길목이다 — 여기서 구독 대상을 맞춘다.
    _watchPermsFor(bizId);
    final gen = ++_loadGen;
    if (bizId == null) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _refreshingAfterMutation = false;
        });
      }
      return;
    }
    final keep = keepVisible && !_isLoading && _loadedOkBizId == bizId;
    setState(() {
      // 선택·일괄 모드는 언제나 끈다 — 처리 대상이 바뀌었다(예전과 같다).
      _selectedIds.clear();
      _contractAttRetrying = false;
      _isBatchMode = false;
      _idCardSelectGroupKey = null;
      _selectedIdCardUserIds.clear();
      _contractBatchGroupKey = null;
      if (keep) {
        _refreshingAfterMutation = true;
      } else {
        _isLoading = true;
        _loadedOkBizId = null;
        _starredIds.clear();
        _idCardStatusMap = {};
        _hasWorkedMap = {}; // 로드 시작 시 초기화 — 이전 날짜 잔류 방지
        _capacityUnknown = false; // [R8-P7.3] 이번 로드의 판정으로 다시 정한다
        _slotWorkDetailIds = {}; // 이번 로드의 응답으로만
        _noShowApplicationIds = {}; // [R5.1] 초기화
        _contractBlockedAppIds = null; // [NOSHOW-CONTRACT-GUARD] 이번 로드가 다시 읽는다
        _toCache.clear();   // 파트변경 후 재로드 시 TO 캐시 무효화
      }
    });
    // 이번 읽기의 부수 결과 — 화면 상태가 아니라 여기 모았다가 커밋 때 한 번에 옮긴다.
    final acc = _DayLoadAcc();

    try {
      // Phase 1: 지원자 + 확정자 병렬 조회
      // [R8-P7.2] 확정자는 OrThrow 변형을 쓴다. 이 목록이 그날 누가 일하는지를
      //   말하는 자리라, 조회 실패를 "확정자 없음"으로 보여 주면 안 된다.
      //   _load() 의 catch 가 오류 토스트를 띄운다.
      // [R2] 이 날짜의 FLEX 모집 단위 — 지원서와 별개로 slot에서 읽는다.
      //   실패해도 지원자 명단은 유효하므로 전체를 ERROR로 만들지 않고,
      //   충원 영역만 UNKNOWN으로 내린다 (ERROR != ZERO).
      List<DayStaffingRow>? staffingRows;

      // [R2.2] 초대 현황 — 지원자 목록과 별개로 읽는다.
      //   실패해도 지원자 명단은 유효하므로 초대 영역만 UNKNOWN으로 내린다.
      //
      //   canManageTo가 없으면 아예 조회하지 않는다. 그 권한이 없는 관리자는
      //   초대를 보낼 수도 없고(CTA도 같은 권한으로 막혀 있다), 서버도 거부한다.
      //   권한 없음을 `확인하지 못했어요`(ERROR)로 표시하지 않기 위해
      //   빈 목록으로 둔다 — NO_PERMISSION != ERROR.
      List<ApplicationModel>? invitations = const [];
      final canSeeInvites = _canForSelectedBiz(Perm.manageTo);

      // [R8-PERFORMANCE.1] 충원·초대는 **이전 결과를 쓰지 않는다** —
      //   필요한 입력은 사업장과 날짜뿐이다. 그런데 각자 자기 라운드를
      //   차지하고 있어서, 지원자 목록이 돌아온 뒤에야 출발했다.
      //   DEV 실측에서 dayStaffing 혼자 웜 920ms(이번 감사 최장)였고,
      //   콜드에서는 함수별 콜드스타트가 라운드마다 더해졌다.
      //
      //   그래서 같은 라운드로 옮긴다. 다만 **실패는 합치지 않는다.**
      //   `Future.wait` 는 하나가 던지면 나머지 성공분까지 버리므로,
      //   둘을 각자 try/catch 를 가진 클로저로 감싸 자기 칸만 UNKNOWN 으로
      //   내린다(급여 화면이 쓰는 것과 같은 형태).
      //   지원자·확정자는 감싸지 않는다 — 그 둘의 실패는 지금처럼
      //   바깥 catch 가 받아 화면 전체 ERROR 가 맞다.
      final (dayStart, _) = FormatHelper.kstDayRange(widget.date);
      // [U304b perf1] 인력 현황은 지원자·확정자 다음 단계(사용자·계약·정원)를 늦추지 않는다 — 따로 출발해
      //   커밋 직전에만 기다린다(예전: 1라운드 전체가 인력 현황을 기다린 뒤 2라운드 출발).
      final staffingFuture = () async {
        try {
          var rows = await _reads.dayStaffing(
            businessId: bizId,
            dayStartMs: dayStart.millisecondsSinceEpoch,
          );
          if (widget.filterToId != null) {
            rows = rows.where((r) => r.toId == widget.filterToId).toList();
          }
          staffingRows = rows;
        } catch (e) {
          debugPrint('⚠️ [DayApplicants] 인력 현황 조회 실패: $e');
          staffingRows = null;
        }
      }();
      // [U304b perf1 · L1] 같은 날 근태(근무 이력·노쇼·계약 판정 — 진행 중 요청 1회 공유)와 주간 근태는
      //   **사업장·날짜만** 필요하다 — 1라운드에서 출발한다(예전: 지원자 응답 뒤 2라운드).
      //   쓰는 조건·실패 의미는 그대로다(아래에서 예전과 같은 조건으로만 기다린다). 지원·확정이 0이면
      //   결과를 쓰지 않는다(읽기 1회가 낭비될 수 있다).
      final hasWorkedEarly = _reads.hasWorkedMap(businessId: bizId, date: widget.date);
      final noShowEarly = _reads.noShowApplicationIds(businessId: bizId, date: widget.date);
      final Future<List<AttendanceModel>?>? contractAttEarly = _reads
          .contractAttendances
          ?.call(businessId: bizId, date: widget.date)
          .then<List<AttendanceModel>?>((v) => v, onError: (Object e) { // err-ok: J14 실패 = null(근태 모름) 보존 — ContractAttendanceGate 가 단기 계약 발행을 보류(빈 근태로 접지 않음)
        debugPrint('⚠️ [NOSHOW-CONTRACT-GUARD] 근태 조회 실패 — 계약 발행 판정 보류: $e');
        return null;
      });
      final weeklyEarly = _loadWeeklyCount(bizId);
      // [ROOT-FUTURE] 쓰지 않게 될 수도 있는 future — 실패가 '처리되지 않은 오류'로 새지 않게.
      hasWorkedEarly.ignore();
      noShowEarly.ignore();
      final phase1 = await Future.wait<Object?>([
        // [R7-P1-2.2] 대기 지원자는 **검토 대상**이다 — 서버가 canManageTo 를
        //   보도록 purpose 를 넘긴다. 이 화면의 확정·거절 CTA 가 쓰는 권한과 같다.
        _reads.pendingApplications(
            date: widget.date,
            businessId: bizId,
            purpose: FirestoreService.purposeApplicantReview),
        // 확정 근무자 명단은 purpose 를 넘기지 않는다. Home·근무 운영 화면이
        //   같은 reader 를 쓰고, 그쪽은 canManageWorkers 로 보는 것이 정상이다.
        //   여기서 canManageTo 를 요구하면 그 화면들이 함께 깨진다.
        _reads.confirmedWorkers(
            date: widget.date, businessId: bizId),
        () async {
          if (!canSeeInvites) return null;
          try {
            var list = await _reads.dayInvitations(
                date: widget.date, businessId: bizId);
            if (widget.filterToId != null) {
              list = list.where((a) => a.toId == widget.filterToId).toList();
            }
            invitations = list;
          } catch (e) {
            debugPrint('⚠️ [DayApplicants] 초대 현황 조회 실패: $e');
            invitations = null;
          }
          return null;
        }(),
      ]);
      var pending = phase1[0] as List<ApplicationModel>;
      var confirmed = phase1[1] as List<ApplicationModel>;

      // 특정 공고 필터 (TOGroupCard 명단 보기)
      if (widget.filterToId != null) {
        pending = pending.where((a) => a.toId == widget.filterToId).toList();
        confirmed = confirmed.where((a) => a.toId == widget.filterToId).toList();
      }

      if (!mounted || _selectedBusinessId != bizId || gen != _loadGen) return;

      // Phase 2: 유저 프로필 + 계약서 상태 + 주간 근무횟수 병렬 조회
      final allApps = [...pending, ...confirmed];
      Map<String, UserModel> userMap = {};
      ContractStatusBatch contractMap = const ContractStatusBatch();
      Map<String, int>? weeklyMap = {};

      if (allApps.isNotEmpty) {
        // [R2.2] 초대받은 사람의 이름도 필요하다 — 초대 현황이 uid만 보여주면
        //   `누구에게 보냈는가`를 답하지 못한다. 계약서·주간 횟수는 지원/확정자
        //   대상이므로 그쪽 목록은 늘리지 않는다.
        final allUids = {
          ...allApps.map((a) => a.uid),
          ...(invitations ?? const <ApplicationModel>[]).map((a) => a.uid),
        }.toList();
        final allAppIds = allApps.map((a) => a.id).toList();

        // Phase 3 입력값은 Phase 1 결과만 필요 → Phase 2와 병렬로 선제 시작
        final confirmedUserIds = confirmed.map((a) => a.uid).toSet().toList();
        final currentUserId = FirebaseAuth.instance.currentUser?.uid ?? '';

        // [bundle7] 신분증 상태는 1단계(확정자) 뒤 그대로 출발하되, 데워진 읽기 묶음 인스턴스의 판정 전용 항목으로 받는다
        //   (별도 함수 콜드 대신 · 응답·상태 문자열 같음 · 만료 승인 문서 정리는 기존 개별 함수가 비동기 1회). 운영 읽기에서만.
        final idCardFuture = (confirmedUserIds.isNotEmpty && currentUserId.isNotEmpty)
            ? PerfLog.timed('PERF_DLG.day.call', 'idCardStatus',
                () => IdCardHelper.loadStatusBatch(
                      firestoreService: _svc,
                      requesterId: currentUserId,
                      targetUserIds: confirmedUserIds,
                      viaBundle: widget.reads == null && DayApplicantsReads.debugOverride == null,
                    ),
                count: (r) => r.length)
            : Future.value(<String, String>{});

        // [R7-P1-4 §11] 리뷰 작성 여부 조회 제거 — 확정자 1명당 1 read였고,
        //   그 결과로 만든 배지가 근무 전 확정자에게 없는 업무를 만들었다.

        final hasWorkedFuture = confirmedUserIds.isNotEmpty
            ? hasWorkedEarly
            : Future.value(<String, bool>{});

        // [R5.1] NO_SHOW applicationId 집합 — 1라운드에서 이미 출발(L1)
        final noShowFuture = noShowEarly;
        // [ROOT-FUTURE] 나중에 await 하는(또는 앞에서 return 하면 아예 await 하지 않는) future — 먼저 실패해도 '처리되지 않은 오류'(Crashlytics fatal)로 새지 않게. await 하는 곳은 그대로 같은 오류를 받는다.
        idCardFuture.ignore();
        hasWorkedFuture.ignore();
        noShowFuture.ignore();

        // [NOSHOW-CONTRACT-GUARD] 계약 발행 판정용 근태(실패·상한 도달은 던지는 읽기).
        //   실패해도 화면 전체를 실패로 만들지 않는다. 대신 근태를 모른다고 두고 안내한다.
        final Future<List<AttendanceModel>?>? contractAttFuture = contractAttEarly;

        // Phase 2: Phase 3 futures가 이미 실행 중인 상태에서 병렬로 처리됨
        Map<String, int> workDetailCapacityMap = {};
        final results = await Future.wait([
          // 날짜별 지원자·확정자 목록 — 계좌 불필요.
          _reads.usersBatch(allUids, businessId: bizId,
              purpose: FirestoreService.purposeWorkerDirectory),
          _reads.contractStatusBatch(allAppIds, businessId: bizId),
          weeklyEarly,
          _loadWorkDetailCapacities(allApps, acc),
          // [4J.0C] 대기 중 TO 모델 선제 로드 — canApprovePending UI gate용
          _fetchToCacheForPending(pending, acc),
        ]);
        userMap = results[0] as Map<String, UserModel>;
        contractMap = results[1] as ContractStatusBatch;
        weeklyMap = results[2] as Map<String, int>?;
        workDetailCapacityMap = results[3] as Map<String, int>;

        // Phase 3 결과 수집 (Phase 2와 병렬로 이미 실행 완료됐을 가능성 높음)
        final idCardMap = await idCardFuture;

        // 당일 근무 여부 맵 — 확정취소 버튼 가드용
        final hasWorkedMap = await hasWorkedFuture;

        // [R5.1] NO_SHOW applicationId 집합 수집
        final noShowApplicationIds = await noShowFuture;

        // null = 근태를 모른다(주지 않았거나 실패) — 단기 근무에 계약서를 권하지 않는다.
        final contractBlocked = ContractAttendanceGate.blockedIds(
            confirmed, contractAttFuture == null ? null : await contractAttFuture);

        final starredFromFirestore =
            allApps.where((app) => app.isStarred).map((app) => app.id).toSet();

        // [U304b perf1] 인력 현황(따로 출발)을 여기서만 기다린다 — 실패는 그 칸만 모름(위 클로저).
        await staffingFuture;

        if (!mounted || _selectedBusinessId != bizId || gen != _loadGen) return;
        setState(() {
          _pendingApps = pending;
          _confirmedApps = confirmed;
          _userMap = userMap;
          _contractStatusMap = contractMap;
          _weeklyWorkCountMap = weeklyMap;
          _workDetailCapacityMap = workDetailCapacityMap;
          // 성공 경로에서만 UNKNOWN 을 내린다.
          _dayStaffingRows = staffingRows;
          _dayInvitations = invitations;
          _idCardStatusMap = idCardMap;
          _starredIds
            ..clear()
            ..addAll(starredFromFirestore);
          _hasWorkedMap = hasWorkedMap; //
          _noShowApplicationIds = noShowApplicationIds; // [R5.1]
          _contractBlockedAppIds = contractBlocked; // [NOSHOW-CONTRACT-GUARD]
          // [impl_25] 하위 읽기가 모은 부수 결과를 이 차례에만 옮긴다.
          _capacityUnknown = acc.capacityUnknown;
          _slotWorkDetailIds = acc.slotWorkDetailIds;
          _toCache
            ..clear()
            ..addAll(acc.toCache);
          _loadedOkBizId = bizId;
          _refreshingAfterMutation = false;
          _snapshotShownAt = null;
          _isLoading = false;
          _rebuildGroups();
        });
        _perfLoaded(ok: true, n: allApps.length);
        _saveSnapshot(bizId);
        return;
      }

      // [INVITE-PREACCEPT] 지원·확정이 없고 **초대만 있는 날**에도 초대받은
      //   사람이 누구인지 읽는다. 예전에는 위 분기에서만 읽어서, 초대만 있는
      //   날의 초대 행이 이름 없이 `근무자`로 보였고 상세(서류 확인)로 갈 수도
      //   없었다(DEV 실측 공고가 정확히 이 경우였다). 실패는 이름만 비게 둔다 —
      //   초대 현황 자체를 실패로 만들지 않는다.
      final inviteOnlyUids = {
        ...(invitations ?? const <ApplicationModel>[]).map((a) => a.uid),
      }.toList();
      if (inviteOnlyUids.isNotEmpty) {
        try {
          userMap = await _reads.usersBatch(inviteOnlyUids, businessId: bizId,
              purpose: FirestoreService.purposeWorkerDirectory);
        } catch (e) {
          debugPrint('⚠️ [초대만 있는 날] 초대받은 사람 조회 실패: $e');
        }
      }

      await staffingFuture;
      if (!mounted || _selectedBusinessId != bizId || gen != _loadGen) return;
      setState(() {
        _pendingApps = pending;
        _confirmedApps = confirmed;
        _userMap = userMap;
        _contractStatusMap = contractMap;
        _weeklyWorkCountMap = weeklyMap;
        _dayStaffingRows = staffingRows;
        _dayInvitations = invitations;
        _hasWorkedMap = {}; // 확정자 없으면 초기화
        _noShowApplicationIds = {}; // [R5.1]
        // [impl_25] 예전에는 시작 때 비운 값이 그대로 남았다 — 명단을 유지한 채 읽었어도 같은 최종 상태가 되게 여기서 비운다.
        _idCardStatusMap = {};
        _starredIds.clear();
        _capacityUnknown = false;
        _slotWorkDetailIds = {};
        _contractBlockedAppIds = null;
        _toCache.clear();
        _loadedOkBizId = bizId;
        _refreshingAfterMutation = false;
        _snapshotShownAt = null;
        _isLoading = false;
        _rebuildGroups();
      });
      _perfLoaded(ok: true);
      _saveSnapshot(bizId);
    } catch (e) {
      debugPrint('❌ 지원명단 로드 실패: $e');
      if (!mounted || gen != _loadGen) return; // 더 늦게 시작한 읽기가 있다 — 옛 실패가 새 결과를 지우지 않는다
      _perfLoaded(ok: false);
      setState(() {
        _isLoading = false;
        _refreshingAfterMutation = false;
        // 직전 결과는 버린다 — 실패를 이전 값으로 덮지 않는다(기존 실패 화면).
        _snapshotShownAt = null;
        _loadedOkBizId = null;
        // [impl_25] 예전에 시작 때 비우던 값 — 명단을 유지한 채 읽다 실패해도 같은 최종 상태(실패 화면)가 되게.
        _starredIds.clear();
        _slotWorkDetailIds = {};
        _contractBlockedAppIds = null;
        _toCache.clear();
        _pendingApps = [];
        _confirmedApps = [];
        _cachedGroups = [];
        _userMap = {};
        _contractStatusMap = const ContractStatusBatch();
        _idCardStatusMap = {};
        _workDetailCapacityMap = {};
        _capacityUnknown = true; // [R8-P7.3] 전체 로드 실패도 정원을 모르는 상태다
        _dayStaffingRows = null; // 전체 로드 실패 — 충원 영역도 UNKNOWN
        _dayInvitations = null;
        _weeklyWorkCountMap = {};
        _hasWorkedMap = {}; // 로드 실패 시도 초기화
        _noShowApplicationIds = {}; // [R5.1]
      });
      ToastHelper.showError('데이터를 불러오지 못했습니다. 다시 시도해주세요.');
    }
  }

  /// [R6 J14] 실패 = null(확인 불가) — 빈 맵(모두 '주0회')으로 돌려주지 않는다. 배지만 '확인 불가'로 내리고 명단은 그대로.
  Future<Map<String, int>?> _loadWeeklyCount(String bizId) async {
    try {
      // [R7-P1-2 DEVICE.1G] 주간 창과 세는 규칙을 canonical 한 곳에서 가져온다.
      //
      //   여기는 `date.subtract(Duration(days: date.weekday - 1))` 로 직접
      //   계산했다. `date.weekday` 는 기기 달력 성분이고 KST 정규화가 없다.
      //   공고탭 인력 현황은 `WeekHelper` 를 쓰므로, 같은 사람·같은 날짜에
      //   대해 두 화면이 다른 주를 봤다(DEV 실측: 주1회 vs 주0회).
      //
      //   세는 것도 문서 수가 아니라 **근무한 날** 수다 — 같은 사람의 9/20
      //   에 출근 문서가 4건 있었다.
      final result = await _reads.weeklyAttendance(
        businessId: bizId,
        weekStart: WeekHelper.weekStart(widget.date),
        weekEnd: WeekHelper.weekEnd(widget.date),
      );
      return WeekHelper.workedDayCounts(result);
    } catch (e) { // err-ok: J14 실패 = null(확인 불가) 보존 — 소비부 배지가 '주 확인 불가'(명단·다른 칸 유지)
      debugPrint('⚠️ _loadWeeklyCount 조회 실패 (확인 불가): $e');
      return null;
    }
  }

  /// 슬롯 문서의 workDetails별 requiredCount 맵 반환 (업무 단위 정원 표시용)
  ///
  ///   [R8-P7.3] 실패하면 빈 맵을 돌려주되 [_capacityUnknown] 을 세운다.
  ///   지원자 명단은 유효하므로 다이얼로그 전체를 오류로 만들지 않는다 —
  ///   대신 충원/정원 영역만 UNKNOWN 으로 내린다. 예전에는 실패가 빈 맵이 되고
  ///   소비부가 `?? 0` 으로 읽어 "정원 0"이라고 단정했다.
  Future<Map<String, int>> _loadWorkDetailCapacities(
      List<ApplicationModel> allApps, _DayLoadAcc acc) async {
    try {
      return await _loadWorkDetailCapacitiesOrThrow(allApps, acc);
    } catch (e) {
      debugPrint('⚠️ 업무별 정원 조회 실패 (충원 영역 UNKNOWN): $e');
      // [impl_25] 화면 상태는 커밋 때 이 값으로 정한다.
      acc.capacityUnknown = true;
      return {};
    }
  }

  Future<Map<String, int>> _loadWorkDetailCapacitiesOrThrow(
      List<ApplicationModel> allApps, _DayLoadAcc acc) async {
    final toSlotMap = <String, String>{};
    for (final app in allApps) {
      if (app.toId != null && app.slotId != null && !toSlotMap.containsKey(app.toId!)) {
        toSlotMap[app.toId!] = app.slotId!;
      }
    }

    if (toSlotMap.isEmpty) {
      // 장기TO 폴백: TO 문서의 workDetails에서 개별 requiredCount
      final toIds = allApps.where((a) => a.toId != null).map((a) => a.toId!).toSet().toList();
      if (toIds.isEmpty) return {};
      final tos = await Future.wait(toIds.map((id) => _reads.to(id)));
      final res = <String, int>{};
      for (var i = 0; i < toIds.length; i++) {
        final to = tos[i];
        if (to == null) continue;
        for (final wd in to.workDetails) {
          final key = wd.id.isNotEmpty ? wd.id : '${wd.workType}_${wd.startTime}_${wd.endTime}';
          res[key] = wd.requiredCount;
        }
      }
      return res;
    }

    final result = <String, int>{};
    await Future.wait(toSlotMap.entries.map((e) async {
      final caps = await _reads.slotWorkDetailCapacities(e.key, e.value);
      acc.slotWorkDetailIds['${e.key}|${e.value}'] = caps.keys.toSet();
      result.addAll(caps);
    }));
    return result;
  }

  /// [4J.0C] 대기 중 지원서의 TO 모델을 _toCache에 선제 로드
  /// 목적: canApprovePending UI gate (승인 버튼 show/hide, _batchApprove guard)
  /// - 캐시 미적중 시 낙관적 허용 처리 (CF가 최종 차단)
  Future<void> _fetchToCacheForPending(
      List<ApplicationModel> pending, _DayLoadAcc acc) async {
    final toIds = pending
        .map((a) => a.toId)
        .whereType<String>()
        .toSet()
        .toList();
    if (toIds.isEmpty) return;
    await Future.wait(toIds.map((id) async {
      final to = await _reads.to(id);
      if (to != null) acc.toCache[id] = to;
    }));
  }

  // ── Grouping ───────────────────────────────────────────────────────────────

  void _rebuildGroups() => _cachedGroups = _buildGroups();

  List<_GroupData> _buildGroups() {
    final Map<String, _GroupData> groups = {};

    void addApp(ApplicationModel app, bool isPending) {
      // [8.1E.4] wdId 우선 그룹키 — 동일 wdId 앱은 같은 그룹으로 집계
      final wKey = app.wdId?.isNotEmpty == true
          ? app.wdId!
          : (app.workDetailId?.isNotEmpty == true
              ? app.workDetailId!
              : '${app.selectedWorkType}_${app.startTime}_${app.endTime}');
      final key = '${app.toId ?? app.toTitle}_$wKey';
      // [R7-PRE0] capacity 맵과 같은 canonical key 순서로 찾는다.
      //
      //   맵은 wdId 로 만들어진다(to_firestore.getSlotWorkDetailCapacities).
      //   여기서 workDetailId 를 먼저 보면 둘이 다른 값을 가리켜 조회가
      //   빗나가고, `?? 0` 때문에 "정원 0 = 더 뽑을 필요 없음"이 되어
      //   충원 버튼이 사라진다. 위 그룹키(wKey)도 이미 wdId 를 먼저 본다.
      //
      //   workDetailId·composite 폴백은 남긴다 — legacy 지원서 호환.
      final compositeKey = app.wdId?.isNotEmpty == true
          ? app.wdId!
          : (app.workDetailId?.isNotEmpty == true
              ? app.workDetailId!
              : '${app.selectedWorkType}_${app.startTime}_${app.endTime}');
      groups.putIfAbsent(
        key,
        () => _GroupData(
          toId: app.toId,
          toTitle: app.toTitle,
          workType: app.selectedWorkType,
          startTime: app.startTime,
          endTime: app.endTime,
          isLongTerm: app.isLongTermApplication,
          wdId: app.wdId,
          workDetailId: app.workDetailId,
          requiredCount: _workDetailCapacityMap[compositeKey] ?? 0,
          // [R8-P7.3] 정원을 못 읽었으면 0 이 아니라 "모른다"로 전달한다.
          requiredCountKnown: !_capacityUnknown,
        ),
      );
      groups[key]!.slotId ??= app.slotId;
      if (isPending) {
        groups[key]!.pendingApps.add(app);
      } else {
        groups[key]!.confirmedApps.add(app);
        // [R2.2.1] 이 확정이 초대에서 왔다면 초대 현황에도 결과로 남는다.
        //   추가 조회 없음 — 확정 명단이 이미 invitedAt을 싣고 온다.
        if (app.invitedAt != null) groups[key]!.acceptedInvites.add(app);
      }
    }

    for (final app in _pendingApps) {
      addApp(app, true);
    }
    for (final app in _confirmedApps) {
      addApp(app, false);
    }

    // [SYSTEM-INTEGRATION-R2.2] 초대를 같은 모집 단위(work instance)에 붙인다.
    //
    //   사람 단위로 합치지 않는다. 같은 근로자가 9/21과 9/22에 각각 초대받을 수
    //   있고, 한쪽을 거절했다고 다른 쪽까지 거절로 보이면 안 된다.
    //   묶는 단위는 지원서와 같은 `toId + wdId`다.
    void addInvite(ApplicationModel app) {
      final wKey = app.wdId?.isNotEmpty == true
          ? app.wdId!
          : (app.workDetailId?.isNotEmpty == true
              ? app.workDetailId!
              : '${app.selectedWorkType}_${app.startTime}_${app.endTime}');
      final key = '${app.toId ?? app.toTitle}_$wKey';
      final g = groups.putIfAbsent(
        key,
        () => _GroupData(
          toId: app.toId,
          toTitle: app.toTitle,
          workType: app.selectedWorkType,
          startTime: app.startTime,
          endTime: app.endTime,
          isLongTerm: app.isLongTermApplication,
          wdId: app.wdId,
          workDetailId: app.workDetailId,
          slotId: app.slotId,
        ),
      );
      g.slotId ??= app.slotId;
      if (app.status == AppStatus.invited) {
        g.invitedApps.add(app);
      } else {
        g.closedInvites.add(app);
      }
    }

    for (final app in _dayInvitations ?? const <ApplicationModel>[]) {
      addInvite(app);
    }

    // [SYSTEM-INTEGRATION-R2] slot canonical 모집 단위로 그룹을 보강한다.
    //
    //   위 루프는 지원서만 본다. 그래서 `필요 3 · 지원 0 · 확정 0`인 모집 단위는
    //   그룹이 생기지 않고, Home이 `3명 부족 ›`으로 보낸 화면이 비어 버린다.
    //   부족은 slot capacity에 속한 사실이므로 여기서 slot row를 그대로 세운다.
    //
    //   이미 지원서로 만들어진 그룹에는 requiredCount·slotId만 canonical 값으로
    //   덮는다 — 사람 목록은 지원서가 진실이고 정원은 slot이 진실이다.
    for (final row in _dayStaffingRows ?? const <DayStaffingRow>[]) {
      final key = '${row.toId}_${row.wdId}';
      final existing = groups[key];
      if (existing != null) {
        existing.requiredCount = row.requiredCount;
        // [R7-P1-PRODUCT] 지원서로 먼저 만들어진 그룹은 장기 여부를
        //   지원서에서 유도했다. canonical row가 왔으면 그쪽이 진실이다.
        existing.isLongTerm = row.isLongTerm;
        existing.workEndDate = row.workEndDate;
        existing.workDays = row.workDays;
        // [R8-P7.3] 정원은 slot 이 진실이다. 앞선 capacity 조회가 실패했더라도
        //   여기서 canonical 값을 받았으면 다시 "안다"가 된다.
        existing.requiredCountKnown = true;
        existing.slotId ??= row.slotId;
        // [R2.2.1] 확정 수도 slot이 진실이다 — 초대가 지금 수락될 수 있는지는
        //   근로자 화면과 같은 canonical 값으로 판정해야 한다.
        existing.canonicalConfirmed = row.confirmedCount;
        existing.canonicalClosed = row.isClosed;
        existing.canonicalInviteEnded = row.inviteEnded;
        existing.canonicalInviteOpen = row.inviteOpen;
        continue;
      }
      // [R2 FINAL] 종료된 모집 단위로는 **새 그룹을 세우지 않는다.**
      //   이 루프의 목적은 `지원자 0명이어도 채울 수 있는 자리`를 보여주는
      //   것이다. 종료된 단위는 채울 수 없으므로 보여 줄 이유가 없다.
      //   이미 지원·초대가 있어 그룹이 선 경우에는 위에서 종료 사실을 실어
      //   주므로, 그 초대가 왜 수락되지 않는지 관리자가 알 수 있다.
      //   [R7-P1-2 DEVICE.1I] 술어를 이름으로 둔다 — 머리말 count 가 같은
      //   규칙을 쓸 수 있어야 한다(`DayStaffingRow.seedsGroup`).
      if (!row.seedsGroup) continue;
      groups[key] = _GroupData(
        toId: row.toId,
        toTitle: row.toTitle,
        workType: row.workType,
        startTime: row.startTime,
        endTime: row.endTime,
        // [R7-P1-PRODUCT] `false` 고정이었다. 서버가 장기 row를 보내기
        //   시작하면 그 그룹이 단기로 표시되고, 초대 경로도 단기의 것을
        //   쓰게 된다 — 장기에는 슬롯이 없으므로 그 초대는 서지 못한다.
        isLongTerm: row.isLongTerm,
        wdId: row.wdId,
        requiredCount: row.requiredCount,
        slotId: row.slotId.isEmpty ? null : row.slotId,
      )
        ..canonicalConfirmed = row.confirmedCount
        ..canonicalClosed = row.isClosed
        ..canonicalInviteEnded = row.inviteEnded
        ..canonicalInviteOpen = row.inviteOpen
        ..workEndDate = row.workEndDate
        ..workDays = row.workDays;
    }

    int timeToMinutes(String t) {
      final parts = Kst.hmFields(t);
      if (parts.count != 2) return 0;
      return (parts.h ?? 0) * 60 + (parts.m ?? 0);
    }

    return groups.values.toList()
      ..sort((a, b) {
        final t = a.toTitle.compareTo(b.toTitle);
        if (t != 0) return t;
        final s = timeToMinutes(a.startTime).compareTo(timeToMinutes(b.startTime));
        if (s != 0) return s;
        return timeToMinutes(a.endTime).compareTo(timeToMinutes(b.endTime));
      });
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // [POSTING-V2-03B.1] 대상 사업장 권한 변경에 반응한다.
    //   _canForSelectedBiz는 listen:false로 평가되므로(이벤트 핸들러 겸용)
    //   rebuild 구독은 여기 한 줄로만 건다.
    context.watch<UserProvider>();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _hasChanges);
      },
      child: AppModalShell(
        children: [
          _buildHeader(context),
          // [R7-P1-2 DEVICE.1I] `Expanded` → `Flexible`.
          //
          //   DEVICE.1H 가 업무 명단에서 고친 것과 **같은 결함**이고, 이 진입에는
          //   적용되지 않아 있었다. `AppModalShell` 은
          //   `Column(mainAxisSize: min)` 이고 그 문서도 `Flexible(child: body)`
          //   를 규정한다. `Expanded` 는 남은 공간을 강제로 채우므로 높이가 항상
          //   화면의 95% 가 된다 — 9/30 처럼 그룹이 둘뿐인 날 아래쪽이 크게
          //   비어 있었다(실기기 캡처).
          //
          //   많은 행에서는 그대로 상한까지 자라고 내부 스크롤로 닿는다.
          // [impl_25 · L48] 처리 뒤 다시 읽는 중 — 명단은 그대로, 얇은 진행 표시 + 누르기 잠금(닫기·사업장 선택은 그대로).
          if (!_isLoading && _refreshingAfterMutation)
            const LinearProgressIndicator(
                key: ValueKey('day-applicants-refresh-after-mutation'), minHeight: 2),
          // 직전 결과를 보이는 중 — 그 결과의 확인 시각을 말한다(새 결과가 앉으면 사라짐).
          if (!_isLoading && _refreshingAfterMutation && _snapshotShownAt != null)
            Padding(
              key: const ValueKey('day-applicants-snapshot-basis'),
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${_snapshotShownAt!.hour.toString().padLeft(2, '0')}:'
                  '${_snapshotShownAt!.minute.toString().padLeft(2, '0')} 확인 기준 · 새로 불러오는 중',
                  style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500),
                ),
              ),
            ),
          Flexible(
            child: _isLoading
                ? const Padding(
                    padding: EdgeInsets.all(40),
                    child: LoadingWidget(message: '지원·근무 현황 불러오는 중...'),
                  )
                : AbsorbPointer(
                    absorbing: _refreshingAfterMutation,
                    child: _buildStatsAndBody(context),
                  ),
          ),
          if (!_isLoading && _selectedIds.isNotEmpty)
            _buildBatchActionBar(context),
          _buildBottomBar(context),
        ],
      ),
    );
  }

  // ── Header ─────────────────────────────────────────────────────────────────

}

/// [impl_25 · L48] 한 번의 지원명단 읽기가 하위 읽기에서 모으는 부수 결과 — 커밋 때만 화면 상태로 옮긴다.
class _DayLoadAcc {
  bool capacityUnknown = false;
  final Map<String, Set<String>> slotWorkDetailIds = {};
  final Map<String, TOModel> toCache = {};
}

/// 업무별 현황 직전 결과 — 메모리 보관용 값 묶음(로그아웃 때 지움).
class _DaySnapshot {
  const _DaySnapshot({
    required this.pending,
    required this.confirmed,
    required this.userMap,
    required this.contractMap,
    required this.weeklyMap,
    required this.capacityMap,
    required this.staffingRows,
    required this.invitations,
    required this.idCardMap,
    required this.starredIds,
    required this.hasWorkedMap,
    required this.noShowIds,
    required this.contractBlocked,
    required this.capacityUnknown,
    required this.slotWorkDetailIds,
    required this.toCache,
  });
  final List<ApplicationModel> pending;
  final List<ApplicationModel> confirmed;
  final Map<String, UserModel> userMap;
  final ContractStatusBatch contractMap;
  final Map<String, int>? weeklyMap;
  final Map<String, int> capacityMap;
  final List<DayStaffingRow>? staffingRows;
  final List<ApplicationModel>? invitations;
  final Map<String, String> idCardMap;
  final Set<String> starredIds;
  final Map<String, bool> hasWorkedMap;
  final Set<String> noShowIds;
  final Set<String>? contractBlocked;
  final bool capacityUnknown;
  final Map<String, Set<String>> slotWorkDetailIds;
  final Map<String, TOModel> toCache;
}
