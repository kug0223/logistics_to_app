// lib/screens/business_admin/dialogs/work_applicants_dialog.dart
// 업무별 지원자 관리 다이얼로그 - 개선된 버전

import 'dart:async' show unawaited;
import 'dart:math' show min;

import 'package:cloud_firestore/cloud_firestore.dart';
// [BULK-DISPATCH] 서버가 중복 발송을 막은 `already-exists` 를 실패와 구별하려면
//   CF 예외 타입이 필요하다.
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../business_scope/business_scope.dart';
import '../../../permissions/admin_permissions.dart';
import '../../../models/core/application_model.dart';
import '../../../models/core/business_model.dart';
import '../../../models/core/employment_contract_model.dart';
import '../../../presentation/presentation.dart' show RelativeTimeText, StatusPresentations;
import '../../../models/core/work_detail_model.dart';
import '../../../models/core/user_model.dart';
import '../../../services/contract_service.dart';
import '../../../services/business_posting_readiness.dart';
import '../../../services/firestore_service.dart';
import '../../../services/invite_save_verifier.dart';
import '../../../providers/user_provider.dart';
import '../../../utils/person_label.dart';
import '../../../utils/contract_attendance_gate.dart';
import '../../../utils/loading_state_mixin.dart';
import '../../../utils/posting_readiness_reason.dart';
import '../../../widgets/dialogs/application_policy_acknowledge_sheet.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/dialog_helper.dart';
import '../../../widgets/work_type_icon.dart';
import '../../../widgets/dialogs/worker_detail_dialog.dart';
import '../../../widgets/dialogs/alternative_work_offer_sheet.dart';
import '../../../widgets/dialogs/confirmed_reassignment_sheet.dart';
import '../../../models/core/confirmed_reassignment_proposal.dart';
import '../../../services/confirmed_reassignment_service.dart';
import '../../../widgets/dialogs/contract_template_selector_dialog.dart';
import '../../common/settings_screen.dart';
import '../../../models/ui/admin_to_list_ui_models.dart';
import '../../../models/ui/invite_capacity_state.dart';
// [ISG2-REFRESH] 초대 결과 → 전파·재조회 판단 한 곳.
import '../../../models/ui/invite_refresh_outcome.dart';
import '../../../utils/action_guard.dart';
import '../../../utils/close_state_utils.dart';
import 'invite_method_sheet.dart';
import 'available_workers_bottom_sheet.dart';
import 'invite_worker_dialog.dart';
import 'work_applicants_reads.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_text_styles.dart';
import '../../../widgets/common/adaptive_action_row.dart';
import '../../../widgets/common/app_checkbox.dart';
import '../../../widgets/common/keep_words_text.dart';
import '../../../widgets/dialogs/styled_dialog.dart';
import '../../../utils/id_card_helper.dart';
import '../../../utils/format_helper.dart';
// trust_score_helper: 신뢰도 점수 시스템 제거 (5A.2A)
import '../../../utils/week_helper.dart';
import '../../../models/core/attendance_model.dart';
import '../../../screens/contract/contract_sign_screen.dart' show ContractTemplateWidget;
import '../../../widgets/common/app_empty_state.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../models/core/business_member_model.dart';
// [R7-P1-2 DEVICE.1E.1] 화면에서 분리한 판정들 — 실행으로 증명하기 위해서다.
import '../../../models/ui/capacity_load_state.dart';
import '../../../models/ui/work_capacity_reading.dart';
import '../../../utils/applicant_load_outcome.dart';
import '../../../utils/staffing_relation.dart';
import '../../../widgets/admin/applicant_row_surface.dart';
import '../../../widgets/admin/capacity_summary_text.dart';
import '../../../widgets/admin/contract_attendance_unknown_notice.dart';
import '../../../widgets/admin/invite_roster_row.dart';
import '../../../models/ui/work_applicant_split.dart';
import '../../../utils/staffing_clock.dart';
import '../../../time/kst.dart' show Kst; // [R6 J27]
import '../../../utils/expected_daily_wage.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../services/contract_batch_dispatch.dart';
import '../../../utils/batch_outcome.dart';
import '../../../api/api_code.dart';
import '../../../presentation/admin_copy_text.dart';
import '../../../presentation/worker_copy_text.dart';
import '../../../presentation/person_name.dart';

part 'work_applicants_dialog_header.dart';
part 'work_applicants_dialog_list.dart';
part 'work_applicants_dialog_cards.dart';
part 'work_applicants_dialog_actions.dart';
part 'work_applicants_dialog_batch.dart';

/// [BULK-DISPATCH] 서버가 끝까지 처리했는지 **알 수 없는** CF 오류 코드.
///
///   이 코드들에서는 계약서가 커밋됐을 수도, 안 됐을 수도 있다. 지원서 상태를
///   되돌리면 커밋된 쪽에서 계약서와 지원서가 어긋난다 — 확정을 유지하고
///   관리자에게 "확인 필요"로 말한 뒤 목록을 다시 읽는다.
///   [R6-C2 · J16] 화면별 집합 0 — 표준 결과 모름 집합(serverOutcomeUnknownCodes · unknown 포함) 하나로 본다.
const Set<String> _indeterminateCfCodes = serverOutcomeUnknownCodes;

/// 다이얼로그 결과
class WorkApplicantsDialogResult {
  final bool hasChanges;

  /// [ISG2-REFRESH] 이 변경이 **Home 의 진실**까지 바꾸는가.
  ///
  ///   Home 의 인력 현황은 `confirmed` 기준이다. 초대는 `대기` 만 올리므로
  ///   Home 숫자를 바꾸지 않는다 — 그런데 Home full refresh 는
  ///   2 callable + 약 4N query 다(`WorkforceController.notifyDataChanged`
  ///   주석의 기록된 결정). 그래서 "카드를 다시 그려야 한다"와
  ///   "Home 에 알려야 한다"를 한 깃발로 묶지 않는다.
  ///
  ///   초대만 있었다면 `hasChanges = true`, `homeRelevant = false`.
  final bool homeRelevant;
  final Set<String> affectedTOIds;  // 충돌로 영향받은 다른 TO ID

  const WorkApplicantsDialogResult({
    this.hasChanges = false,
    this.homeRelevant = false,
    this.affectedTOIds = const <String>{},
  });
}

/// 업무별 지원자 관리 다이얼로그 - 개선된 버전
class WorkApplicantsDialog extends StatefulWidget {
  final WorkDetailModel? work;  // null = 전체 업무 그룹 모드
  final TOItem toItem;
  final VoidCallback onChanged;
  /// 알림 딥링크에서 특정 지원자를 바로 강조 표시할 때 전달. null이면 일반 목록 표시.
  final String? initialApplicationId;
  /// 알림 딥링크에서 slot이 없을 때 헤더에 표시할 날짜. slot?.date가 우선한다.
  final DateTime? initialDate;
  /// 알림 딥링크 경로에서 target business B의 실제 권한 주입.
  /// null → 기존 UserProvider.can() 동작 유지 (non-notification 경로 / BUSINESS_ADMIN).
  /// non-null → canManageTo UI guard를 이 객체 기준으로 평가한다 (SUB_ADMIN cross-biz 대응).
  final MemberPermissions? targetPermissions;

  const WorkApplicantsDialog({
    super.key,
    this.work,
    required this.toItem,
    required this.onChanged,
    this.initialApplicationId,
    this.initialDate,
    this.targetPermissions,
    this.debugReloadHook,
  });

  /// [impl_25 r2 · L48] 시험 전용 — 처리 뒤 다시 읽기(명단 유지)를 시험이 직접 부를 수 있게 넘긴다. 운영은 null.
  @visibleForTesting
  final void Function(Future<void> Function() reloadApplicants)? debugReloadHook;

  @override
  State<WorkApplicantsDialog> createState() => _WorkApplicantsDialogState();
}

/// [E1-FIXTURE-CLOCK] 이 창의 "지금" — 판정마다 같은 시계(`StaffingClock`)를 쓴다.
DateTime _workApplicantsNow() => StaffingClock.now();

class _WorkApplicantsDialogState extends State<WorkApplicantsDialog>
    with LoadingStateMixin {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  final FirestoreService _firestoreService = FirestoreService();

  /// [E2-INVITED-SEAT] 이 창의 읽기 — 운영은 production, 테스트만 debugOverride.
  late final WorkApplicantsReads _reads = WorkApplicantsReads.debugOverride ??
      WorkApplicantsReads.production(_firestoreService);

  List<Map<String, dynamic>> _applicants = [];
  List<Map<String, dynamic>> _pending = [];
  List<Map<String, dynamic>> _confirmed = [];
  /// [R7-P1-2 DEVICE.1E] 결정까지 끝난 근무 관계 — 이력으로 남는다.
  List<Map<String, dynamic>> _ended = [];
  /// [R7-P1-2 DEVICE.1E.1] 기간은 지났는데 연장/종료 결정이 남았다 — 할 일이 있다.
  List<Map<String, dynamic>> _decisionPending = [];
  /// [R7-P1-2 DEVICE.1E.1] 자리를 반납했다(대체충원). 관계가 끝난 것은 아니다.
  List<Map<String, dynamic>> _released = [];
  // 통계 계산용 전체 앱 목록 (_loadApplicants에서 캐시, _updateLocalStats에서 재사용)
  List<ApplicationModel> _allApplications = [];

  /// [E2-INVITED-SEAT] 아직 응답하지 않은 초대(INVITED) — `{application, user}`.
  ///
  ///   지원(`_pending`)과 합치지 않는다. 지원은 근로자가 표시한 관심이고 초대는
  ///   관리자가 먼저 보낸 제안이라 다음 행동이 다르다(초대에는 승인 버튼이 없다).
  ///   예전에는 이 화면이 INVITED 를 버려 초대만 있는 업무를 열면
  ///   `지원자가 없습니다` 였다 — 날짜별 명단은 같은 초대를 `초대 중` 으로 보였다.
  ///   행은 명단 조회가 **이미 받은** 지원서에서 고른다(추가 조회 없음).
  List<Map<String, dynamic>> _invites = [];

  final Set<String> _selectedIds = {};
  final Set<String> _starredIds = <String>{};
  bool _selectAll = false;
  bool _isBatchMode = false;
  
  // 신분증 상태 맵
  Map<String, String> _idCardStatusMap = {};
  // ⭐ 변경 여부 추적
  bool _hasChanges = false;

  /// [ISG2-REFRESH] **초대만** 바꾼 변경.
  ///
  ///   초대는 `대기` 를 올리므로 이 카드는 다시 그려야 한다. 그러나 Home 의
  ///   인력 현황은 `confirmed` 기준이라 바뀌지 않는다 — 기록된 결정대로
  ///   Home full refresh 를 깨우지 않는다. 그래서 `_hasChanges` 와 나눠 센다.
  bool _inviteChanged = false;

  /// 닫을 때 돌려줄 결과 — 다섯 군데가 같은 식을 쓴다.
  WorkApplicantsDialogResult get _dialogResult => WorkApplicantsDialogResult(
        hasChanges: _hasChanges || _inviteChanged,
        homeRelevant: _hasChanges,
        affectedTOIds: _affectedOtherTOIds,
      );
  // ✅ 로딩 상태
  bool _isProcessing = false;
  // 신분증 일괄 요청 모드
  bool _isIdCardSelectMode = false;
  final Set<String> _selectedIdCardUserIds = {};
  // 🔥 충돌로 취소된 다른 TO ID 목록
  final Set<String> _affectedOtherTOIds = {};
  // 이번 주 근무 횟수 (uid → 근무 횟수)
  final Map<String, int> _weeklyWorkCountMap = {};
  /// [R6 J14] 이번 주 근무 횟수를 읽지 못했다 — 모두 '주0회'로 접지 않고 배지만 '주 확인 불가'.
  bool _weeklyCountUnknown = false;
  // 계약서 상태 (applicationId → status string, null=미작성)
  // [REISSUE-RECOVERY] 조회 실패(unresolved)와 "계약 없음"을 구별해 담는다.
  ContractStatusBatch _contractStatusMap = const ContractStatusBatch();

  /// [REISSUE-RECOVERY] **지금 이 지원서에 계약서를 보내는 것이 행동인가.**
  ///
  ///   두 사실의 곱이다.
  ///     · 계약서가 **없다고 확인됐다** — 조회 실패는 아니다(ERROR ≠ ZERO)
  ///     · 보낼 수 있는 관계다 — 좌석 반납(`staffingReleasedAt`)·해지 승인 제외
  ///       (서버 `srvNeedsContractIssue` 와 같은 한 벌: `isContractIssuable`)
  ///
  ///   미발송 탭·홈 할 일은 그 서버 판정을 쓴다. 여기가 다른 조건을 쓰면
  ///   같은 사실을 두 화면이 다르게 말한다.
  ///   [NOSHOW-CONTRACT-GUARD] 세 번째 사실 — 그 근무일 근태가 노쇼·결근이 아니다
  ///   (서버 `srvContractBlockedByAttendance` 와 같은 규칙, 근태를 모르면 단기는 아니다).
  bool _needsContractIssue(ApplicationModel app) =>
      _contractStatusMap.isMissingContract(app.id) &&
      app.isContractIssuable &&
      ContractAttendanceGate.clearForIssue(app, _contractBlockedAppIds);

  /// [NOSHOW-CONTRACT-GUARD] 노쇼·결근으로 기록된 지원서 id. null = 근태를 읽지 못했다.
  Set<String>? _contractBlockedAppIds;
  bool _contractAttRetrying = false;

  /// 근태 판정이 필요한 확정 단기 근무들 — 로드와 재시도가 같은 목록을 쓴다.
  static List<ApplicationModel> _contractAttCandidatesOf(
          Iterable<ApplicationModel> apps) =>
      apps
          .where((a) =>
              AppStatus.confirmedStatuses.contains(a.status) &&
              ContractAttendanceGate.attendanceDocId(a) != null)
          .toList();

  /// 근태를 몰라서 `계약서 작성` 을 **내지 않은** 행이 있는가 — 행 버튼과 같은 조건.
  bool get _contractAttendanceSuppressed =>
      _contractBlockedAppIds == null &&
      _canManageContract() &&
      _contractAttCandidatesOf(
              _applicants.map((i) => i['application'] as ApplicationModel))
          .any((a) =>
              _contractStatusMap.isMissingContract(a.id) &&
              a.isContractIssuable &&
              !_isEndedRelation(a));

  /// 근태만 다시 읽는다(명단 전체를 다시 부르지 않는다).
  Future<void> _retryContractAttendance() async {
    final read = _reads.contractAttendances;
    if (read == null || _contractAttRetrying) return;
    final candidates = _contractAttCandidatesOf(
        _applicants.map((i) => i['application'] as ApplicationModel));
    if (candidates.isEmpty) return;
    setState(() => _contractAttRetrying = true);
    final days = candidates.map((a) => a.workDate).toList()..sort();
    Set<String>? blocked;
    try {
      blocked = ContractAttendanceGate.blockedIds(
          candidates,
          await read(
              businessId: widget.toItem.to.businessId,
              first: days.first,
              last: days.last));
    } catch (e) {
      debugPrint('⚠️ [NOSHOW-CONTRACT-GUARD] 근태 재조회 실패: $e');
      blocked = null;
    }
    if (!mounted) return;
    setState(() {
      _contractBlockedAppIds = blocked;
      _contractAttRetrying = false;
    });
  }
  // 계약서 일괄작성 처리 중 플래그
  bool _isContractBatchProcessing = false;
  // 확정취소 버튼 가드 — 근무 이력 있는 확정자 노출 방지
  // key = userId, value = 슬롯 날짜(or 주간)에 checkIn/급여확정 기록 존재 여부
  Map<String, bool> _hasWorkedMap = {};
  /// [R5.3E.2] 이 사업장의 진행 중인 근무 변경 제안.
  List<ConfirmedReassignmentProposal> _reassignProposals = const [];

  // target business 기준 권한 판정.
  // [POSTING-V2-03B.1] 생성자 snapshot(targetPermissions)을 canonical로 쓰지 않는다.
  //   다이얼로그가 열려 있는 동안 권한이 회수돼도 처음 받은 값을 계속 써서
  //   확정·거절·초대 CTA가 남아 있었다. provider가 그 사업장 권한을 **LOADED**로
  //   갖고 있으면 그쪽이 canonical이고, 아직 UNKNOWN일 때만 snapshot으로 폴백한다.
  //   (UNKNOWN ≠ DENIED — 02G tri-state 유지)
  //   [R6 J20·J25] 판정은 AdminPermissions.check(대상 공고 사업장) — 구독 오류 = error · 사장 목록 밖 = 모름.
  //   서브관리자 하이드레이션 전(모름)일 때만 알림 경로가 방금 읽어 넘긴 값으로 임시 판정한다.
  PermissionCheck _permCheck(Perm perm) {
    final perms = AdminPermissions.of(context, listen: false);
    final r = perms.check(perm, widget.toItem.to.businessId);
    if (r != PermissionCheck.unknown || !perms.isSubAdmin) return r;
    final target = widget.targetPermissions;
    if (target == null) return r;
    return perm.allowedBy(target) ? PermissionCheck.allowed : PermissionCheck.denied;
  }

  bool _permissionFor(Perm perm) => _permCheck(perm) == PermissionCheck.allowed;

  bool _canManageTo() => _permissionFor(Perm.manageTo);

  // ── [R7-P1-2.1] NO_PERMISSION != ERROR ────────────────────────────────
  //
  //   이 화면의 canonical capability 는 `canManageTo` 다 — 액션 게이트가 이미
  //   그것을 쓰고, 서버도 applicantReview 경로에서 같은 값을 strict 로 본다.
  //   `checkForBusiness` 는 **확인된 거부**와 **확인 실패**를 이미 구분한다.
  //   여기서 새 권한 상태 기계를 만들지 않고 그 판정을 그대로 쓴다.
  //
  //   unknown 일 때만 알림 경로가 넘긴 snapshot 으로 임시 판정한다 —
  //   `_permissionFor` 와 같은 순서다. snapshot 이 없으면 unknown 그대로 둔다.
  //   unknown 을 denied 로 추정하지 않는다(확인 실패로 남의 권한을 지우지 않는다).
  PermissionCheck _staffingPermission() => _permCheck(Perm.manageTo);

  /// 조회 실패가 **권한 거부**였는가 — code 로만 판정한다.
  ///
  ///   [R7-P1-2 DEVICE.1E.1] 판정식은 `applicant_load_outcome.dart` 하나다.
  ///   private State 안에 있으면 실행으로 증명할 수 없어서 떼어 냈다.
  static bool isPermissionDenial(Object error) =>
      isPermissionDenialError(error);

  // canManageContract: canManageTo와 대칭 구조.
  bool _canManageContract() => _permissionFor(Perm.manageContract);

  // Employer seal canonical resolver.
  // BUSINESS_ADMIN: 현재 사용자(사업주 본인) seal 사용.
  // SUB_ADMIN: business.ownerId 문서에서 사업주 seal 조회 — DayApplicants와 동일 semantics.
  // CF는 seal bytes 출처를 검증하지 않으므로 클라이언트가 올바른 owner seal을 사용해야 한다.
  // [CONTRACT-DISPATCH-B1] owner 날인은 **서버가** 찍는다. 앱은 owner 문서를 읽을 수 없다
  //   (사업장 목록은 ownerId 를 지우고 users 문서는 본인만 읽는다) — 그래서 예전 읽기는 늘 비어
  //   날인을 등록한 사업주도 '미등록' 이었다. 여기서는 있는지만 묻는다: true/false/null(모름).
  Future<bool?> _employerSealReady(BusinessModel business) =>
      BusinessPostingReadiness.employerSealReady(business.id);

  // Seal 미등록 시 안내 메시지 — SubAdmin과 사업주 구분.
  Future<void> _showSealMissingDialog({required bool isBatchApprove}) async {
    final up = context.read<UserProvider>();
    final String message;
    final String confirmText;
    if (up.isSubAdmin) {
      message = AdminCopyText.sealRequiredStaff;
      confirmText = '확인';
    } else {
      message = AdminCopyText.sealRequiredOwner;
      confirmText = '설정으로 이동';
    }
    if (!mounted) return;
    final go = await DialogHelper.showConfirm(
      context,
      title: '사업주 날인 미등록',
      message: message,
      confirmText: confirmText,
      cancelText: '취소',
    );
    if (!mounted) return;
    if (go && !up.isSubAdmin) {
      Navigator.of(context, rootNavigator: true)
          .push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
    }
  }

  // ── [R7-P1-2 DEVICE.1E] 정원은 이 화면이 **직접** 읽는다 ────────────────
  //
  //   여기는 `widget.toItem.workDetailStats` 하나만 봤다. 그 map 은 부모
  //   카드가 만들어 넘긴 **생성 시점의 snapshot** 이다. 다이얼로그는 그것을
  //   갱신할 수단이 없었다 — `정원 확인 불가` 옆의 `다시 시도` 는
  //   `_loadApplicants` 를 불렀고, 그 함수는 지원서만 다시 읽는다.
  //
  //   그래서 카드가 통계를 아직 못 받은 순간에 행을 누르면, 다이얼로그는
  //   그 빈 snapshot 을 붙든 채 열리고 **닫을 때까지 영원히** `정원 확인
  //   불가` 였다. 뒤에서 카드가 채워져도 따라오지 못한다. DEV 에서 확인한
  //   대로 서버 정원 조회 자체는 성공한다 — 읽을 기회가 없었을 뿐이다.
  //
  //   새 API·새 purpose 를 만들지 않는다. 카드가 쓰는 `loadTOWorkDetails`
  //   그대로다(내부는 이미 `purposeCapacity` 축소 projection).
  //
  //   사람 목록과 **독립된** 로드 상태를 갖는다 — 한쪽 실패가 다른 쪽을
  //   지우지 않는다(§5).
  //   [R7-P1-2 DEVICE.1E.1] 그 상태기계를 화면에서 분리했다 —
  //   실패→재시도·순서 역전·dispose·권한 회수를 실행으로 증명하기 위해서다.
  //   화면은 그 객체를 그대로 쓴다(테스트 전용 분기 없음).
  late final CapacityLoadState _capacity = CapacityLoadState(
    loader: () => _reads.capacity(
      widget.toItem.to,
      slotId: widget.toItem.slot?.id,
      slotWorkDetails: widget.toItem.slot?.workDetails,
    ),
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  /// [DU532] 전체형 머리(보조 줄 포함) 아래 남는 칸의 최대 높이 — _headAndBody 의 재기 전용 사본이 배치 때마다 적는다.
  double _fullHeadBox = double.infinity;

  /// [impl_25 r2] 변경 제안 목록 읽기 차례 — 늦게 끝난 옛 읽기가 새 목록을 덮지 않게.
  int _proposalsGen = 0;

  @override
  void initState() {
    super.initState();
    // 열자마자 실제 지원서로 인원 수치를 세운다.
    //
    //   알림에서 진입하면 이 다이얼로그는 `WorkDetailData.currentCount`로 만든
    //   TOItem을 받는다. 그 getter는 구 아키텍처 잔재라 **항상 0을 반환**한다.
    //   그래서 확정자가 3명인 업무를 알림으로 열면 `확정 0`이라고 적혀 있었고,
    //   확정 가능 인원 가드도 `required - 0`으로 계산돼 아무것도 막지 못했다.
    //   (서버 정원 가드는 그대로 동작하므로 초과 확정은 일어나지 않지만,
    //    화면이 현재 상태가 아닌 값을 말하고 있었다.)
    //
    //   지원서는 어차피 지금 불러온다 — 그 결과로 수치를 만든다.
    //   다른 표면과 같은 source이므로 숫자가 갈라지지 않는다.
    // [CROSS-DOMAIN-R5.1F.2] 이 다이얼로그의 사업장은 selected와 다를 수 있다
    //   (알림·deep-link 진입). 열려 있는 동안 그 사업장 권한만 구독한다.
    // [R7-P1-2 DEVICE.1E] 정원은 부모 snapshot 에 기대지 않고 직접 읽는다.
    //   첫 프레임은 부모가 준 값으로 그리고(깜빡임 방지), 곧바로 canonical
    //   조회로 덮는다. 사람 목록과 **독립**이다.
    _capacity.seed(widget.toItem.workDetailStats,
        parentFailed: widget.toItem.workDetailStatsFailed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _releasePermsWatch = context
          .read<UserProvider>()
          .watchBusinessPermissions(widget.toItem.to.businessId);
      _loadCapacity();
    });
    // 처리 뒤 호출부와 같은 짝(명단 → 정원·통계)으로 넘긴다.
    widget.debugReloadHook?.call(() async {
      await _loadApplicants();
      if (mounted) await _updateLocalStats();
    });
    _loadApplicants().then((_) {
      if (mounted) _updateLocalStats(markChanged: false);
    });
    // [R5.3E.2] 진행 중인 변경 제안 — 확정 행의 CTA가 '변경 확인 대기'로
    //   바뀌려면 이 목록이 필요하다. 지원자 로드와 독립이므로 따로 시작한다.
    _loadReassignProposals();
  }

  VoidCallback? _releasePermsWatch;

  @override
  void dispose() {
    _releasePermsWatch?.call();
    // 진행 중인 정원 응답이 dispose 이후 상태를 건드리지 않게 한다.
    _capacity.dispose();
    super.dispose();
  }

  // ── [R7-P1-2] 로드 결과를 사실대로 말한다 ─────────────────────────────
  //
  //   여기서 쓰는 `runWithLoading`은 예외를 삼킨다. errorMessage 도 넘기지
  //   않았으므로 토스트조차 뜨지 않았다. 그래서 조회가 실패하면 `_applicants`
  //   가 빈 채로 남고 화면은 `지원자가 없습니다`라고 말했다 — 확정자가 있는
  //   업무에서도 그랬다. **읽지 못한 것과 없는 것은 다르다.**
  //
  //   그리고 실패에도 두 종류가 있다.
  //     최초 로드 실패   → 보여줄 것이 없다. ERROR 화면 + 다시 시도.
  //     새로고침 실패    → 이미 보여주던 명단은 여전히 쓸 만하다. 지우지 않는다.
  //   후자를 전자처럼 다루면, 확정 처리 직후 새로고침이 한 번 실패했다는
  //   이유로 방금까지 보던 명단이 통째로 사라진다.
  bool _loadOk = false;
  bool _hasLoadedOnce = false;
  bool _loadFailed = false;
  bool _refreshFailed = false;

  /// [R7-P1-2.1] 이번 조회가 **권한 거부**로 끝났는가.
  ///
  ///   일반 실패와 다른 축이다. 일반 실패는 기존 명단을 살려 두지만,
  ///   권한이 사라진 것이 확인되면 살려 두는 것 자체가 사고다 —
  ///   볼 자격을 잃은 사람이 이름·연락처를 계속 보게 된다.
  bool _loadDenied = false;

  /// [impl_25 r2 · L48] 지원자 읽기 차례 — **마지막에 시작한** 읽기만 화면과 성공/거부 표식에 앉는다.
  ///   예전에는 겹친 두 읽기가 둘 다 앉아(늦게 끝난 옛 읽기가 새 명단을 덮음) 같은 필드 `_loadOk`/`_loadDenied` 를
  ///   서로 고쳐, 뒤 읽기의 결과 판정(실패 배너·토스트·권한 지우기)이 앞 읽기의 표식으로 내려질 수 있었다.
  int _applicantsGen = 0;

  /// [impl_25 r2 · L48] 이번 읽기는 보이는 명단을 유지한다 — 이미 정상 명단을 한 번 앉힌 뒤의 다시 읽기(처리 뒤·새로고침 배너).
  ///   첫 읽기·읽기 실패 화면에서의 다시 시도는 예전처럼 로딩 화면이다. [setLoading] 이 이 값을 본다.
  bool _keepRowsVisible = false;

  /// [impl_25 r2 · L48] 명단 유지 다시 읽기 중 — 전체 스피너 없이 얇은 진행 표시 + 누르기 잠금(닫기는 그대로).
  ///   숫자·확정 표시는 서버에서 다시 읽은 결과만 앉힌다.
  bool _refreshingAfterMutation = false;

  @override
  void setLoading(bool val) {
    if (_keepRowsVisible) {
      // 로딩 화면으로 바꾸지 않는다 — 시작 때 잠그고, 끝은 [_loadApplicants] 가 결과와 함께 푼다.
      if (val && mounted && !_refreshingAfterMutation) {
        setState(() => _refreshingAfterMutation = true);
      }
      return;
    }
    super.setLoading(val);
  }

  /// 지원자 + 사용자 정보 + 신분증 상태 로드
  Future<void> _loadApplicants() async {
    final gen = ++_applicantsGen;
    _keepRowsVisible = _hasLoadedOnce && !_loadFailed;
    _loadOk = false;
    _loadDenied = false;
    await _runLoadApplicants();
    if (!mounted || gen != _applicantsGen) return; // 더 늦게 시작한 읽기가 있다 — 그 읽기가 결과를 말한다
    final ok = _loadOk;
    final denied = _loadDenied;
    final hadRows = _hasLoadedOnce;
    // [R7-P1-2 DEVICE.1E.1] 무엇으로 말할지는 `applicantLoadOutcome` 하나가 정한다.
    final outcome =
        applicantLoadOutcome(ok: ok, denied: denied, hadRows: hadRows);
    setState(() {
      _refreshingAfterMutation = false; // [impl_25 r2] 이 읽기의 결과가 앉는다 — 잠금 해제
      _keepRowsVisible = false;
      _loadFailed = outcome.loadFailed;
      _refreshFailed = outcome.refreshFailed;
      if (ok) {
        _hasLoadedOnce = true;
      } else if (outcome.clearRows) {
        // [R7-P1-2.1] 확인된 권한 거부 — 낡은 명단을 남기지 않고 지운다.
        //   stale rows + 새로고침 배너 조합은 여기서 쓰지 않는다.
        // [R7-P1-2 DEVICE.1E.1] 읽어 둔 정원도 함께 지운다 — 권한을 잃은
        //   사람에게 자리 수치를 계속 보여 줄 이유가 없고, 진행 중이던
        //   정원 응답이 늦게 도착해 다시 노출되어서도 안 된다.
        _capacity.clearOnRevocation();
        _applicants = [];
        _allApplications = [];
        _invites = [];
        _groupApplicants();
        _idCardStatusMap = {};
        _contractStatusMap = const ContractStatusBatch();
        _hasWorkedMap = {};
        _weeklyWorkCountMap.clear();
        _starredIds.clear();
        _selectedIds.clear();
        _selectedIdCardUserIds.clear();
        _isBatchMode = false;
        _isIdCardSelectMode = false;
        _selectAll = false;
      }
      // refreshFailed → 기존 행은 그대로 둔다(PARTIAL 이지 EMPTY 가 아니다).
      // loadFailed    → 보여 줄 것이 없다(ERROR — `지원자 없음` 이 아니다).
    });
    if (denied) {
      ToastHelper.showWarning('지원자 정보를 볼 권한이 없습니다.');
      return;
    }
    if (!ok && hadRows) {
      ToastHelper.showError(WorkerCopyText.staleShown);
    }
    // [E1-W3] 성공한 재조회에서만 미확인 초대를 판정한다.
    if (ok) _reconcileUnconfirmedInvites();
  }

  /// [E1-W3] 저장 여부를 확인하지 못한 채 닫힌 초대의 대상.
  ///
  ///   직접 초대 창이 `unconfirmed` 로 닫히고 저장 확인 읽기도 saved 를
  ///   주지 못하면(unknown·notSaved) 상위 전파를 하지 않는다 — 모름을 성공으로
  ///   추정하지 않는다. 그런데 이 창은 바로 이어서 자기 목록을 다시 읽고,
  ///   그 읽기가 성공해 **그 대상의 이 업무 INVITED 초대**를 보여 줄 수 있다.
  ///   예전에는 그래도 `hasChanges=false` 라 공고 카드가 다시 읽지 않았다
  ///   (창은 `초대 1`, 카드는 옛 `대기 0`).
  ///   여기 남겨 두었다가, 성공한 재조회에서 그 초대를 **읽었을 때만** 전파한다.
  final List<InviteVerifyTarget> _unconfirmedInviteTargets = [];

  /// [E1-W3] 방금 성공한 목록 읽기(`_invites` = 이 업무의 INVITED)에서
  ///   미확인 대상의 초대를 찾는다. 찾으면 전파하고 목록에서 뺀다.
  ///   조회 실패·다른 대상·다른 슬롯의 초대는 증거가 아니다.
  void _reconcileUnconfirmedInvites() {
    if (_unconfirmedInviteTargets.isEmpty) return;
    final found = <InviteVerifyTarget>[];
    for (final t in _unconfirmedInviteTargets) {
      final hit = _invites.any((item) {
        final a = item['application'] as ApplicationModel;
        return a.status == AppStatus.invited &&
            a.invitedAt != null &&
            a.uid == t.targetUid &&
            a.toId == t.toId &&
            (t.slotId == null || a.slotId == t.slotId);
      });
      if (hit) found.add(t);
    }
    if (found.isEmpty) return;
    _unconfirmedInviteTargets.removeWhere(found.contains);
    _inviteChanged = true;
    InviteSaveVerifier.announceClose(InviteSaveCheck.saved);
  }

  Future<void> _runLoadApplicants() => runWithLoading(() async {
      final gen = _applicantsGen; // [impl_25 r2] 이 읽기의 차례(호출 직전에 올렸다)
      final userProvider = context.read<UserProvider>();
      final currentUserId = userProvider.currentUser?.uid ?? '';

      // 슬롯 기반 TO는 해당 슬롯 지원자만, 아니면 전체 TO 지원자 조회 (대기+확정만)
      // [BUGFIX] whereIn + equality 복합쿼리 시 Firestore 보안 규칙
      //   request.query.filters.businessId가 null 반환 → PERMISSION_DENIED.
      //   statuses 파라미터 제거 후 클라이언트 필터링으로 전환.
      // [R7-P1-2.1] 명단 조회가 canonical denial 신호다 — 여기서 code 를 잡는다.
      //   `runWithLoading` 이 바깥에서 예외를 삼키므로, 삼켜지기 전에 기록한다.
      final List<ApplicationModel> apps;
      try {
        // [R7-P1-2.2] purpose 를 반드시 넘긴다.
        //
        //   생략하면 서버는 membership-only 분기로 간다 — canManageTo 가 없는
        //   멤버에게도 지원서 payload 가 그대로 나간다. DEV 에서 실제로 그랬다
        //   (canManageTo=false 인데 count=50). UI 가 감추는 것은 authorization 이
        //   아니다. 이 화면의 UI 계약(canManageTo)과 서버 계약을 같게 만든다.
        apps = await _reads.applications(
          widget.toItem.to,
          slotId: widget.toItem.slot?.id,
          purpose: FirestoreService.purposeApplicantReview,
        );
      } catch (e) {
        if (gen == _applicantsGen) _loadDenied = isPermissionDenial(e);
        rethrow;
      }

      // [E2-INVITED-SEAT] 업무 소속 판정을 지원·초대가 같이 쓰도록 떼어 냈다.
      //   상태 판정(PENDING/CONTRACT_PENDING/CONFIRMED · INVITED)은
      //   splitWorkApplications 가 한다.
      bool belongsToThisWork(ApplicationModel app) {
        if (widget.work != null) {
          // [R7-PRE0] canonical identity 로 먼저 맞춘다.
          //
          //   예전에는 app.workDetailId 를 work.id(= workType_start_end
          //   계산값)와 비교했다. 지원서의 workDetailId 는 문서형 ID 라
          //   둘이 같을 수 없었고, 확정자가 있는 근무를 열면
          //   `지원자가 없습니다`가 떴다 — 그 화면의 신분증 요청·계약서
          //   일괄작성 CTA 도 함께 사라졌다.
          final appWdId = app.wdId;
          final workWdId = widget.work!.wdId;
          if (appWdId != null && appWdId.isNotEmpty &&
              workWdId != null && workWdId.isNotEmpty) {
            return appWdId == workWdId;
          }

          // 아래는 wdId 가 없던 시절 데이터 — 기존 규칙 그대로 둔다.
          final wdId = app.workDetailId;
          if (wdId != null && wdId.isNotEmpty) {
            // 신규 compositeId 매칭
            if (wdId == widget.work!.id) return true;
            // 레거시: workDetailId = workType만 저장된 경우 → 시간으로 추가 확인
            if (wdId == widget.work!.workType) {
              return app.startTime == widget.work!.startTime &&
                     app.endTime == widget.work!.endTime;
            }
            return false;
          }
          // workDetailId 없는 구 데이터 호환
          return app.selectedWorkType == widget.work!.workType &&
                 app.startTime == widget.work!.startTime &&
                 app.endTime == widget.work!.endTime;
        }
        return true; // 그룹 모드: 업무 필터 없음 (상태 판정은 split 이 한다)
      }

      // [E2-INVITED-SEAT] 같은 응답을 지원·초대로 나눈다 — 초대는 지원 목록·일괄
      //   처리·계약 조회 대상에 넣지 않는다(초대는 관리자가 확정하지 않는다).
      final split = splitWorkApplications(apps, belongsToThisWork);
      final filtered = split.active;
      final invitedApps = split.invites;

      // ✅ 1. 중복 제거된 UID/ID 목록 추출
      //   초대받은 사람의 이름도 같은 batch 로 받는다(추가 왕복 없음).
      final uniqueUids = {
        ...filtered.map((app) => app.uid),
        ...invitedApps.map((app) => app.uid),
      }.toList();
      final allAppIds = filtered.map((app) => app.id).toList();

      // 날짜 범위 (weeklyMap Future 생성에 필요)
      final slotDate = widget.toItem.slot?.date;
      // [R7-P1-2 DEVICE.1G] 기준일은 **이 화면이 말하는 날짜**다.
      //
      //   여기는 `slotDate ?? DateTime.now()` 였다. 슬롯이 없는 진입에서는
      //   머리말이 2026-09-28 을 말하면서 주간 배지는 **오늘**이 속한 주를
      //   셌다. 같은 사람·같은 날짜를 두고 홈 일자별 화면과 다른 수가 나온
      //   경로다(DEV 실측: 주1회 vs 주0회).
      //
      //   `_headerScope` 가 쓰는 것과 같은 순서로 대상 날짜를 고른다.
      final refDate = slotDate ?? widget.initialDate ?? widget.toItem.to.date;
      final ws = WeekHelper.weekStart(refDate);
      final we = WeekHelper.weekEnd(refDate);

      // ✅ 2. 독립 조회 4개 동시 시작 (서로 의존성 없음)
      // hasWorkedMap은 슬롯 날짜 있을 때만 의미 있지만, 미리 시작해두면 크리티컬 패스에서 제외됨
      // 지원자 목록 — 이름·나이·성별·연락처·평점·이력까지.
      //   이 화면은 계좌를 그리지 않는다. 그러니 받지도 않는다.
      final userMapFuture = _reads.usersBatch(
        uniqueUids,
        businessId: widget.toItem.to.businessId,
        purpose: FirestoreService.purposeWorkerDirectory,
      );
      final weeklyMapFuture = _reads.weeklyAttendance(
        businessId: widget.toItem.to.businessId, weekStart: ws, weekEnd: we);
      final contractMapFuture = _reads.contractStatusBatch(
        allAppIds, businessId: widget.toItem.to.businessId);
      // 슬롯 날짜(KST 하루)는 위 주간 창 안에 있다 — 같은 근태 CF 를 하루치로 한 번 더 부르지 않고
      //   주간 결과에서 그 하루(서버와 같은 workDate ∈ [하루 시작, 다음날 시작))만 골라 같은 판정식으로 낸다.
      //   주간 조회가 실패하면(배지는 숨김으로 삼킨다) 예전처럼 하루치를 따로 읽는다 — 확정취소 가드의
      //   실패 의미(throw)는 그대로다. 창 밖이면(방어) 따로 읽는다.
      final Future<Map<String, bool>> hasWorkedFuture;
      if (slotDate == null) {
        hasWorkedFuture = Future.value(<String, bool>{});
      } else {
        final (dayStart, dayEnd) = FormatHelper.kstDayRange(slotDate);
        final (weekStartAt, _) = FormatHelper.kstDayRange(ws);
        final (_, weekEndAt) = FormatHelper.kstDayRange(we);
        final inWeek = !dayStart.isBefore(weekStartAt) && !dayEnd.isAfter(weekEndAt);
        Future<Map<String, bool>> separate() => _reads.hasWorkedMap(
            businessId: widget.toItem.to.businessId, date: slotDate);
        hasWorkedFuture = !inWeek
            ? separate()
            : weeklyMapFuture.then(
                (m) => attendanceHasWorkedMap(m.values.expand((l) => l).where((a) =>
                    !a.workDate.isBefore(dayStart) && a.workDate.isBefore(dayEnd))),
                onError: (Object _) => separate(),
              );
      }

      // 신분증 상태 일괄 조회를 지원서(①) 직후에 함께 출발시킨다 — 예전에는 사용자 문서를 다 받은
      //   뒤에야 출발해 왕복 하나가 직렬로 더 붙었다. 대상(확정·계약대기)은 지원서만으로 정해진다.
      //   결과는 아래에서 예전과 같은 대상(사용자 문서가 있는 확정자)으로만 남긴다.
      final idCardFuture = _reads.idCardStatusBatch(
        requesterId: currentUserId,
        targetUserIds: filtered
            .where((app) =>
                app.status == AppStatus.confirmed || app.status == AppStatus.contractPending)
            .map((app) => app.uid)
            .toSet()
            .toList(),
      );
      // 아래에서 await 하기 전에 실패해도 '처리되지 않은 오류' 로 새지 않게 한다(await 하면 그대로 throw).
      idCardFuture.ignore();

      // [NOSHOW-CONTRACT-GUARD] 확정 단기 근무들의 근무일 범위를 한 번에 읽는다.
      //   주간 근무횟수 조회(weeklyAttendance)는 실패를 빈 값으로 삼키고 범위도
      //   이번 주뿐이라 쓰지 않는다. 실패는 null(모름)로 남긴다.
      final contractCandidates = _contractAttCandidatesOf(filtered);
      final Future<Set<String>?> contractBlockedFuture;
      if (contractCandidates.isEmpty) {
        contractBlockedFuture = Future.value(<String>{});
      } else if (_reads.contractAttendances == null) {
        contractBlockedFuture = Future.value(null);
      } else {
        final days = contractCandidates.map((a) => a.workDate).toList()..sort();
        contractBlockedFuture = _reads.contractAttendances!(
          businessId: widget.toItem.to.businessId,
          first: days.first,
          last: days.last,
        ).then<Set<String>?>(
          (atts) => ContractAttendanceGate.blockedIds(contractCandidates, atts),
          onError: (Object e) { // err-ok: J14 실패 = null(근태 모름) 보존 — ContractAttendanceGate 가 단기 계약 발행을 보류(빈 근태로 접지 않음)
            debugPrint('⚠️ [NOSHOW-CONTRACT-GUARD] 근태 조회 실패 — 계약 발행 판정 보류: $e');
            return null;
          },
        );
      }

      // [ROOT-FUTURE] 위에서 함께 출발시킨 future 들은 아래에서 하나씩 await 한다. 앞의 await 를 기다리는
      //   사이 뒤의 것이 먼저 실패하면, 그 순간 받을 곳이 없어 '처리되지 않은 오류' 로 보고된다(main 은 이를
      //   Crashlytics fatal 로 기록한다). ignore() 는 그 보고만 막는다 — await 하는 곳은 그대로 같은 오류를 받는다.
      userMapFuture.ignore();
      weeklyMapFuture.ignore();
      contractMapFuture.ignore();
      hasWorkedFuture.ignore();
      final userMap = await userMapFuture;
      
      // ✅ 3. 결과 매핑 (추가 조회 없음)
      final applicantsWithUserInfo = filtered.map((app) {
        return {
          'application': app,
          'user': userMap[app.uid],
        };
      }).toList();
      
      // 성명순 정렬
      applicantsWithUserInfo.sort((a, b) {
        final userA = a['user'] as UserModel?;
        final userB = b['user'] as UserModel?;
        if (userA == null || userB == null) return 0;
        return userA.name.compareTo(userB.name);
      });

      // 신분증 상태 일괄 조회 (확정자만)
      final confirmedUserIds = applicantsWithUserInfo
          .where((item) {
            final app = item['application'] as ApplicationModel;
            return item['user'] != null &&
                (app.status == AppStatus.confirmed || app.status == AppStatus.contractPending);
          })
          .map((item) => (item['user'] as UserModel).uid)
          .toList();
      
      final idCardAll = await idCardFuture;
      final confirmedUserIdSet = confirmedUserIds.toSet();
      final idCardStatusMap = <String, String>{
        for (final e in idCardAll.entries)
          if (confirmedUserIdSet.contains(e.key)) e.key: e.value,
      };

      // [R7-P1-4 §11] 리뷰 작성 여부 조회 제거 — 이 화면은 리뷰를 말하지 않는다.
      //   확정자 1명당 문서 1개를 읽던 N-read 루프이기도 했다.

      // 이번 주 근무 횟수 — 위에서 동시에 시작한 weeklyMapFuture 결과 수집
      Map<String, List<dynamic>> weeklyMap;
      var weeklyFailed = false;
      try {
        weeklyMap = await weeklyMapFuture;
      } catch (e) { // err-ok: J14 실패 = 확인 불가(_weeklyCountUnknown) — '주0회'로 접지 않고 배지만 '주 확인 불가'(명단 그대로)
        debugPrint('⚠️ 주간 근무 횟수 조회 실패 (배지 확인 불가): $e');
        weeklyMap = {};
        weeklyFailed = true;
      }
      // 읽기 성공이면 모든 지원자 uid를 0으로 초기화 → 기록 없는 지원자도 "주0회" 배지 표시.
      //   실패면 0을 채우지 않는다(모르는 것을 0회로 단정하지 않는다 · R6 J14).
      final weeklyCountMap = <String, int>{
        if (!weeklyFailed)
          for (final uid in uniqueUids) uid: 0,
      };
      // [R7-P1-2 DEVICE.1G] 세는 규칙은 `WeekHelper.workedDayCount` 하나다.
      //
      //   여기는 `.length` 로 **문서 수**를 셌다. DEV 실측에서 한 사람의
      //   9/20 에 출근 문서가 4건 있어 하루가 `주4회` 가 될 수 있었다.
      //   바로 위 주석이 처음부터 "근무한 날 기준"이라고 적고 있었다.
      for (final entry in weeklyMap.entries) {
        weeklyCountMap[entry.key] =
            WeekHelper.workedDayCount(entry.value.whereType<AttendanceModel>());
      }

      // isStarred 필드에서 관심표시 복원
      final starredFromFirestore = filtered
          .where((app) => app.isStarred)
          .map((app) => app.id)
          .toSet();

      // 계약서 상태 — 위에서 동시에 시작한 contractMapFuture 결과 수집
      final contractMap = await contractMapFuture;
      final contractBlocked = await contractBlockedFuture;

      // 확정취소 버튼 가드 — 근무 이력 맵 구성
      // 슬롯 기반: hasWorkedFuture (위에서 동시 시작) 결과 수집
      // 비슬롯: 이미 로드된 weeklyMap 에서 app.workDate 매칭으로 근무 여부 파악
      final Map<String, bool> hasWorkedMap;
      if (slotDate != null && confirmedUserIds.isNotEmpty) {
        hasWorkedMap = await hasWorkedFuture;
      } else {
        hasWorkedMap = {};
        final confirmedShortTermApps = filtered.where((app) =>
            (app.status == AppStatus.confirmed ||
                app.status == AppStatus.contractPending) &&
            !app.isLongTermApplication);
        for (final app in confirmedShortTermApps) {
          // [R6 J27 D14] 지원 workDate · 근태 workDate = 저장 DATE_ONLY 시각 → KST 근무일 키(UTC 키 == 비교).
          final appDay = Kst.dayOf(app.workDate);
          final userAtts = (weeklyMap[app.uid] ?? []).whereType<AttendanceModel>().toList();
          for (final att in userAtts) {
            final attDay = Kst.dayOf(att.workDate);
            if (attDay == appDay) {
              if ((att.checkIn != null &&
                      att.status != AttendanceModel.statusAbsent &&
                      att.status != AttendanceModel.statusNoShow) ||
                  att.isWageConfirmed ||
                  att.isWageTransferred) {
                hasWorkedMap[app.uid] = true;
              }
              break;
            }
          }
        }
      }

      // 알림 딥링크로 진입 시 해당 지원자를 목록 맨 앞으로 이동
      if (widget.initialApplicationId != null) {
        final idx = applicantsWithUserInfo.indexWhere(
          (item) => (item['application'] as ApplicationModel).id == widget.initialApplicationId,
        );
        if (idx > 0) {
          final highlighted = applicantsWithUserInfo.removeAt(idx);
          applicantsWithUserInfo.insert(0, highlighted);
        }
      }

      // 여기까지 왔으면 조회는 끝났다 — unmount 여부와 무관하게 성공이다.
      //   [impl_25 r2] 단, 더 늦게 시작한 읽기가 있으면 이 결과는 버린다(표식도 명단도 건드리지 않는다).
      if (gen != _applicantsGen) return;
      _loadOk = true;
      if (!mounted) return;
      setState(() {
        _applicants = applicantsWithUserInfo;
        _invites = [
          for (final app in invitedApps)
            {'application': app, 'user': userMap[app.uid]},
        ];
        _groupApplicants();
        _idCardStatusMap = idCardStatusMap;
        _allApplications = apps; // 통계 계산용 캐시
        _starredIds
          ..clear()
          ..addAll(starredFromFirestore);
        _weeklyWorkCountMap
          ..clear()
          ..addAll(weeklyCountMap);
        _weeklyCountUnknown = weeklyFailed;
        _contractStatusMap = contractMap;
        _contractBlockedAppIds = contractBlocked; // [NOSHOW-CONTRACT-GUARD]
        _contractAttRetrying = false;
        _hasWorkedMap = hasWorkedMap; //
      });
  }, errorTag: '지원자 목록 로드');

  void _groupApplicants() {
    _pending = _applicants.where((item) =>
        (item['application'] as ApplicationModel).status == AppStatus.pending).toList();
    final all = _applicants.where((item) {
      final s = (item['application'] as ApplicationModel).status;
      return AppStatus.confirmedStatuses.contains(s);
    }).toList();
    // [R7-P1-2 DEVICE.1E] 확정 이력과 **현재 근무 관계**를 나눈다.
    //
    //   status 만 보면 9/22 에 끝난 장기 약속이 9/27 에도 `확정 1명` 으로
    //   서 있고, `계약서 작성 필요` 배지와 `계약서 작성` 버튼까지 달고
    //   나온다 — 끝난 관계에 새 근로계약을 맺으라는 **없는 할 일**이다.
    //
    // [R7-P1-2 DEVICE.1E.1] 그런데 `occupiesSeatOn` 하나로 가른 것이 틀렸다.
    //
    //   그것은 **좌석** 판정이지 **관계 종료** 판정이 아니다. 만료됐지만
    //   연장/종료를 아직 결정하지 않은 사람까지 `계약 종료` 로 적어
    //   관리자의 할 일을 지웠고, 좌석을 반납한(대체충원) 사람은 반대로
    //   현재 인력으로 세어 정원 집계와 갈렸다.
    //
    //   판정은 `staffingRelationOf` 한 곳이 한다 — 기존 canonical 사실
    //   셋을 조합할 뿐, 새 정책을 만들지 않는다.
    //
    //   어느 경우에도 사람을 목록에서 지우지 않는다. 자리를 옮길 뿐이다.
    final now = _workApplicantsNow();
    _confirmed = <Map<String, dynamic>>[];
    _released = <Map<String, dynamic>>[];
    _decisionPending = <Map<String, dynamic>>[];
    _ended = <Map<String, dynamic>>[];
    for (final item in all) {
      final r = staffingRelationOf(item['application'] as ApplicationModel, now);
      if (r.decisionPending) {
        _decisionPending.add(item);
      } else if (r.resolvedEnded) {
        _ended.add(item);
      } else if (r.seatReleased) {
        _released.add(item);
      } else {
        _confirmed.add(item);
      }
    }
  }

  /// 이 행이 **결정까지 끝난 이력**인가.
  ///
  ///   만료+미결정(`decisionPending`)은 여기 들어오지 않는다 — 그 사람에게는
  ///   아직 할 일이 남아 있고, 액션을 내리면 그 일이 사라진다.
  bool _isEndedRelation(ApplicationModel app) =>
      staffingRelationOf(app, _workApplicantsNow()).resolvedEnded;

  /// 전체 선택/해제
  void _toggleSelectAll(bool? value) {
    final pendingApps = _applicants
        .where((item) => (item['application'] as ApplicationModel).status == AppStatus.pending)
        .map((item) => (item['application'] as ApplicationModel).id)
        .toList();

    setState(() {
      _selectAll = value ?? false;
      if (_selectAll) {
        _selectedIds.addAll(pendingApps);
      } else {
        _selectedIds.clear();
      }
    });
  }

  /// 개별 선택
  void _toggleSelection(String appId) {
    setState(() {
      if (_selectedIds.contains(appId)) {
        _selectedIds.remove(appId);
      } else {
        _selectedIds.add(appId);
      }
      
      final pendingCount = _applicants
          .where((item) => (item['application'] as ApplicationModel).status == AppStatus.pending)
          .length;
      _selectAll = _selectedIds.length == pendingCount && pendingCount > 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // [POSTING-V2-03B.1] 대상 사업장 권한이 바뀌면 이 다이얼로그도 다시 그린다.
    //   _permissionFor는 read로 평가되므로(이벤트 핸들러에서도 호출된다)
    //   구독은 여기 한 줄로만 건다.
    context.watch<UserProvider>();

    final pending = _pending;
    final confirmed = _confirmed;

    // [R7-P1-2.1] 권한이 사라진 것이 **확인되면** 이 화면은 아무것도 말하지 않는다.
    //
    //   두 경로가 같은 결론으로 모인다.
    //     · 구독이 회수를 밀어 준 경우 → checkForBusiness == denied
    //     · 새로고침이 거부로 끝난 경우 → _loadDenied (error code)
    //   어느 쪽이든 이름·연락처·행 액션·일괄 액션·초대 진입이 전부 사라진다.
    //   unknown / error 는 여기 오지 않는다 — 확인 실패로 권한을 지우지 않는다.
    final noPermission =
        _staffingPermission() == PermissionCheck.denied || _loadDenied;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          Navigator.pop(context, _dialogResult);
        }
      },
      child: AppModalShell(
        children: [
          // [DU532] 머리 모양과 본문 배치를 한 값(narrow)으로 함께 고른다 — _headAndBody 가 '전체형 머리 아래 남는 칸'을 먼저 잰다.
          // [DU528] 통계 · 초대 · 전체 선택 줄과 본문을 한 칸으로 묶어 그 칸의 실제 높이를 잰다(_measuredBody = 남은 칸 + LayoutBuilder).
          ..._headAndBody(context, theme, widget.work != null && !noPermission, (context, box, narrow) {
          final strips = <Widget>[
          // [impl_25 r2 · L48] 명단 유지 다시 읽기 중 — 얇은 진행 표시.
          if (!isLoading && _refreshingAfterMutation)
            const LinearProgressIndicator(
                key: ValueKey('work-applicants-refresh-after-mutation'), minHeight: 2),
          if (!noPermission) ...[
          if (narrow) _buildHeadInfoRow(context),
          _buildStatsBar(context, pending.length, confirmed.length, compact: narrow),
          // [R7-P1-3] 부족 해소 진입 — Day와 같은 자리, 같은 조건.
          if (!isLoading) _buildStaffingActionRow(context),
          // 게이트가 `pending.isNotEmpty`였다 — 1명이어도
          //   일괄선택이 떴다. 이 행의 bulk 대상은 PENDING 지원자(확정·거절
          //   일괄)이고, 1명은 개인 카드의 action이 이미 처리한다. 같은 일이
          //   두 군데서 강하게 보이는 것이 R7-P1-5에서 정한 계약 위반이다.
          //
          //   이미 bulk mode에 들어가 있는데 대상이 1명으로 줄면 계속 보여
          //   준다 — 그러지 않으면 `취소` 버튼까지 사라져 빠져나갈 수 없다.
          if (widget.work != null && (pending.length >= 2 || _isBatchMode))
            _buildSelectAllRow(context, pending.length),
          // [R7-P1-2] 새로고침만 실패했다 — 명단은 그대로 두고 그 사실만 알린다.
          if (!isLoading && _refreshFailed && !_loadFailed)
            _buildRefreshFailedBanner(context),
          ],
          ];
          // [DU528] 좁은 창 — 이 칸(창 최대 높이 − 머리 − 하단)이 화면 높이의 60% 에 못 미치면 통계 · 초대 · 전체 선택 줄을
          //   목록과 같은 스크롤 안 첫 항목으로 보낸다. 320×640 · 글자 2.0 에서 이 칸은 약 304(47%)인데 세 줄이 약 372 라
          //   목록 칸 높이가 0 이었다(DU527a r3 B: 창 Column 아래 넘침 69). 390×844 · 1.0 은 약 77% — 이전 배치 그대로.
          //   글자 배율 상수는 쓰지 않는다(실측 높이만). 업무별 창(work != null)만 — 묶음 창 · 권한 없음은 이전과 같다.
          // [DU532] narrow 면 머리가 짧아져 이 칸이 60% 를 넘을 수 있다 — 그래도 세 줄은 스크롤 안에 둔다(narrow 는 머리 모양과 무관한 값이라 뒤집히지 않는다).
          final tight = narrow ||
              (widget.work != null &&
              !noPermission &&
              box.maxHeight < MediaQuery.sizeOf(context).height * 0.6);
          final lead = tight ? strips : const <Widget>[];
          // [R7-P1-2 DEVICE.1G] `Expanded` → `Flexible`.
          //
          //   `AppModalShell` 은 `Column(mainAxisSize: min)` 이라 내용만큼
          //   줄어들도록 설계돼 있고, 그 문서도 `Flexible(child: body)` 를
          //   규정한다. `Expanded` 는 남은 공간을 **강제로 채우므로**
          //   높이가 항상 화면의 95% 가 됐다 — 확정 1명인 화면에서 아래쪽
          //   절반이 빈 채로 남았다.
          //
          //   고정 높이를 없애거나 전체화면으로 바꾸는 것이 아니다.
          //   본문이 스크롤 가능한 것은 그대로다(내부 SingleChildScrollView).
          //   많은 행에서는 여전히 maxHeight 까지 자라고 그 안에서 스크롤한다.
          final Widget body = noPermission
                // [R7-P1-2.1] 권한 없음 — 실패도 아니고 0명도 아니다.
                ? _buildNoPermissionState()
                : isLoading
                    ? const LoadingWidget()
                    // [R7-P1-2] ERROR != ZERO — 읽지 못한 것을 `없다`로 말하지 않는다.
                    : _loadFailed
                        ? _buildLoadErrorState()
                        // [E2-INVITED-SEAT] 초대만 있는 업무는 빈 화면이 아니다.
                        : (pending.isEmpty &&
                                confirmed.isEmpty &&
                                _invites.isEmpty &&
                                _ended.isEmpty &&
                                _decisionPending.isEmpty &&
                                _released.isEmpty)
                            ? _buildEmptyState()
                            : widget.work == null
                                ? _buildGroupedApplicantList(context)
                                : _buildApplicantList(
                                    context, pending, confirmed, leading: lead);
          // 좁은 창 + 명단: 세 줄은 이미 명단 스크롤 안에 있다(_buildApplicantList 의 leading).
          if (tight && body is SingleChildScrollView) return _lockWhileRefreshing(body);
          // 좁은 창 + 불러오는 중 · 실패 · 빈 상태: 세 줄과 본문을 한 스크롤에 둔다(넘침 대신 스크롤).
          // [DU530] 빈 상태 · 조회 실패 본문(AppEmptyState)은 받은 최대 높이를 최소 높이로 쓴다 — 스크롤 안(높이 제한 없음)에
          //   그대로 두면 무한 높이를 강제한다(감사129 F129-EMPTY-UNBOUNDED). 이 칸의 실측 최대 높이(box.maxHeight · 유한)를 준다.
          //   불러오는 중은 내용만큼(이전과 같다 — 통계 줄 바로 아래).
          if (tight) {
            return _lockWhileRefreshing(SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              ...strips,
              if (isLoading) body else SizedBox(height: box.maxHeight, child: body),
            ])));
          }
          // 그 밖(이전 배치 그대로): 세 줄 고정 + 본문.
          return _lockWhileRefreshing(Column(
              mainAxisSize: MainAxisSize.min,
              children: [...strips, Flexible(child: body)]));
          }),
          // 권한이 없으면 일괄 확정·거절이 있는 하단 바를 세우지 않는다.
          if (noPermission) _buildCloseOnlyBar(context) else _buildBottomBar(context),
        ],
      ),
    );
  }

  /// [impl_25 r2 · L48] 본문을 늘 같은 모양으로 감싼다 — 명단 유지 다시 읽기 중에만 누르기를 막는다.
  Widget _lockWhileRefreshing(Widget child) =>
      AbsorbPointer(absorbing: _refreshingAfterMutation, child: child);

}
