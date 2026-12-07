import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:cloud_functions/cloud_functions.dart';

// Models
import '../../../models/core/business_model.dart';
import '../../../models/core/to_model.dart';
import '../../../models/core/business_work_type_model.dart';
import '../../../models/core/contract_template_model.dart';
import '../../../models/core/work_detail_data.dart';
import '../../../models/work_detail_input.dart';

// Services & Providers
import '../../../services/firestore_service.dart';
import '../../../services/analytics_service.dart';
import '../../../services/contract_template_service.dart';
import '../../../services/business_posting_readiness.dart';
import '../../../providers/user_provider.dart';
import '../../../permissions/admin_permissions.dart';

// Utils
import '../../../utils/format_helper.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/admin_tab_switcher.dart';
import '../../../utils/navigation_helper.dart';
import '../../../utils/posting_readiness_reason.dart';
import '../../../utils/dialog_helper.dart';

// Theme
import '../../../theme/app_colors.dart';

// Widgets
import '../../../widgets/pickers/create_edit_work_detail_dialog.dart';
import '../../../widgets/common/app_page_scaffold.dart';
// 공통 위젯
import 'widgets/to_widgets.dart';
import '../../../widgets/app_select_field.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../common/settings_screen.dart';
import '../../common/notification_screen.dart';
import '../../../widgets/common/notification_badge.dart';
import '../../../widgets/common/app_empty_state.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../time/time.dart';
import '../../../api/api_result.dart';
import 'to_form_reads.dart';
import '../../../api/api_code.dart';

part 'create_to_load_existing.dart';
part 'create_to_sections.dart';

class AdminCreateTOScreen extends StatefulWidget {
  /// caller context 상속용 optional 파라미터.
  /// SUB_ADMIN Home 공고등록 진입 시 effectiveBusinessId를 전달해
  /// CreateTO 최초 사업장이 Home context와 일치하도록 한다.
  /// - 유효하면(approved 목록에 존재) → 반드시 해당 사업장 초기 선택
  /// - 유효하지 않으면 → 기존 fallback(workTypes-ready 첫 번째 / first) 사용
  /// - null → 기존 동작 유지 (OWNER, businessList, Jobs 진입 등)
  const AdminCreateTOScreen({super.key, this.initialBusinessId, this.initialTO});

  final String? initialBusinessId;
  /// CLOSED TO에서 다시 모집하기 진입 시 설정.
  /// 사업장 확정 후 _loadDataFromTO()로 1회 자동 불러오기.
  /// sourceToId 없음 — 새 독립 공고 생성.
  final TOModel? initialTO;

  @override
  State<AdminCreateTOScreen> createState() => _AdminCreateTOScreenState();
}

class _AdminCreateTOScreenState extends State<AdminCreateTOScreen> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  final _formKey = GlobalKey<FormState>();
  final _firestoreService = FirestoreService();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _groupTitleController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();

  // Scroll-to-error 지원
  final _businessSectionKey = GlobalKey();
  final _titleSectionKey = GlobalKey();
  final _dateSectionKey = GlobalKey();
  final _workDetailSectionKey = GlobalKey();

  void _scrollToSection(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      alignment: 0.0,
    );
  }

  // 로딩 상태
  bool _isLoading = false; // initState에서 _loadMyBusinesses() 호출 시 가드 통과를 위해 false 초기화
  bool _isCreating = false;
  bool _hasChanges = false; // 미저장 변경 감지용

  // 사업장 관련
  List<BusinessModel> _myBusinesses = [];
  BusinessModel? _selectedBusiness;
  List<BusinessWorkTypeModel> _businessWorkTypes = [];
  final _contractTemplateService = ContractTemplateService();

  // 사전조건 상태 — 3가지 모두 충족돼야 공고 등록 가능
  bool _businessApproved = false;

  /// [impl_55 · AUD-4 H4] 사업장 조회 자체가 실패했다 — '사업장 없음/승인 필요'가 아니다.
  bool _businessLoadFailed = false;
  bool _workTypesReady = false;
  bool _contractTemplatesReady = false;
  bool _formUnlocked = false;        // 한번 true가 되면 항상 폼 표시 (일방향 래치)
  bool _hasLicense = false;           // 사업자등록증 등록 여부
  bool _hasSeal = false;              // 인감/서명 등록 여부 (SubAdmin 면제)

  /// [APPROVAL-RECOVERY] 미승인 상태인 내 사업장.
  /// 자동 승인은 생성 시 1회만 실행되므로, 그때 Storage 확인이 실패하면
  /// 등록증이 정상인데도 미승인이 고착된다. "다시 확인"에서 서버에
  /// 재판정을 요청하기 위해 대상 사업장을 들고 있는다.
  List<BusinessModel> _unapprovedBusinesses = [];
  bool _isRecheckingApproval = false;

  /// [FP-03] 계약서 템플릿을 저장할 사업장.
  // [#1 / Q26 · 12-05] 서버 공고 gate(srvAttendancePolicyBlock)가 요구하는 근태·급여 기준 확인도 본다 — 선택 사업장 문서 값(추가 조회 0).
  //   예전엔 이 다섯 축만 보고 폼을 열어, 다 입력한 뒤 제출에서 막혔다. 확인을 대신 기록하지 않는다 — 사업장 설정이 owner 다.
  bool get _policyConfirmed => _selectedBusiness?.isAttendancePolicyConfirmed ?? false;

  bool get _allPrerequisitesMet =>
      _businessApproved && _workTypesReady && _contractTemplatesReady &&
      _hasLicense && _hasSeal && _policyConfirmed;

  // TO 설정 — 'flex' 단기 / 'contract' 장기
  String _selectedJobType = TOType.flex;

  // 날짜 선택 (flex용)
  final List<DateTime> _selectedDates = [];

  // 계약 기간 (contract용)
  final List<String> _selectedWeekdays = [];
  DateTime? _rangeStart;
  DateTime? _rangeEnd;
  String? _contractPeriodType; // '15days' | '1month' | '3months' | '6months' | '1year' | 'custom'
  // 근무 시작 가능기간 (preset 전용)
  DateTime? _workStartAvailableFrom;
  DateTime? _workStartAvailableUntil;
  int? _postingDurationDays = 7; // 기본 7일

  // 지원 마감
  int _hoursBeforeStart = 2;

  // 예약 공개
  String _publishMode = 'immediate';
  int _publishDaysBefore = 1;
  String _publishTime = '14:00';

  // 업무 상세
  final List<WorkDetailInput> _workDetails = [];

  // 기존 공고 불러오기용
  List<TOModel> _recentTOsForLoad = [];

  // ============================================================
  // 라이프사이클
  // ============================================================

  @override
  void initState() {
    super.initState();
    // 열린 뒤의 접근 변화를 반영한다.
    //   watch를 쓰지 않는 화면이라 명시적으로 구독한다.
    _accessProvider = Provider.of<UserProvider>(context, listen: false)
      ..addListener(_onAccessStateChanged);
    _loadMyBusinesses();
    // 제목 입력 시 _hasChanges 활성화
    for (final ctrl in [_titleController, _groupTitleController, _descriptionController]) {
      ctrl.addListener(() {
        if (ctrl.text.isNotEmpty && !_hasChanges) {
          setState(() => _hasChanges = true);
        }
      });
    }
  }

  @override
  void dispose() {
    _accessProvider?.removeListener(_onAccessStateChanged);
    _titleController.dispose();
    _groupTitleController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  // ============================================================
  // 데이터 로딩
  // ============================================================

  // ── 열린 상태에서의 접근 변화 ──────────────
  //
  // _myBusinesses / _selectedBusiness는 진입 시 1회 계산되는 local state이고
  // 이 화면은 UserProvider를 watch하지 않는다. 그래서 provider가 이미 최신
  // 상태를 알고 있어도 picker와 선택이 그대로 남아 있었다.
  UserProvider? _accessProvider;
  Set<String> _eligibleBusinessIds = const {};

  Set<String> _computeEligible(UserProvider up) {
    final assigned = up.currentUser?.subAdminBusinessIds ?? const <String>[];
    return assigned
        .where((id) => (AdminPermissions.fromUserProvider(up).check(Perm.manageTo, id) == PermissionCheck.allowed))
        .toSet();
  }

  void _onAccessStateChanged() {
    if (!mounted) return;
    final up = _accessProvider;
    if (up == null || !up.isSubAdmin) return;
    final eligible = _computeEligible(up);
    if (setEquals(eligible, _eligibleBusinessIds)) return; // 실제 변화만 반영
    _eligibleBusinessIds = eligible;

    final selected = _selectedBusiness;
    final lostSelection =
        selected != null && !eligible.contains(selected.id);
    if (lostSelection) {
      // 폼을 열어둔 채로 권한이 사라졌다 — 입력을 계속하게 두지 않는다.
      // _formUnlocked 일방향 래치를 이 경우에만 되돌린다.
      setState(() {
        _formUnlocked = false;
        _selectedBusiness = null;
      });
      ToastHelper.showError('선택한 사업장의 공고 관리 권한이 변경되었습니다');
    }
    // 이미 provider가 아는 변화다 — 여기서 다시 access refresh를 돌리지 않는다.
    _loadMyBusinesses(refreshAccess: false);
  }

  Future<void> _loadMyBusinesses({bool refreshAccess = true}) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final userProvider = Provider.of<UserProvider>(context, listen: false);
      final uid = userProvider.currentUser?.uid;
      if (uid == null) {
        ToastHelper.showError('로그인 정보를 찾을 수 없습니다');
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      // [POSTING-V2-03B.1] picker는 membership ∩ canManageTo다 — 둘 다 realtime이
      //   아니므로 진입 시 한 번 맞춘다. 공고를 만들 수 없는 사업장을 고르게 한 뒤
      //   제출에서 거부하는 것보다, 여기서 정확한 목록을 보여주는 편이 옳다.
      //   동시 호출은 provider가 합치므로 새로고침과 겹쳐도 read가 두 배가 되지 않는다.
      if (refreshAccess && userProvider.isSubAdmin) {
        await userProvider.refreshSubAdminAccessState();
        if (!mounted) {
          return;
        }
      }
      if (userProvider.isSubAdmin) {
        _eligibleBusinessIds = _computeEligible(userProvider);
      }

      final List<BusinessModel> membershipBusinesses;
      if (userProvider.isSubAdmin) {
        final bizIds = userProvider.currentUser?.subAdminBusinessIds ?? [];
        membershipBusinesses = bizIds.isNotEmpty
            ? await _firestoreService.getBusinessesByIdsOrThrow(bizIds)
            : [];
      } else {
        final managedIds = AdminPermissions.fromUserProvider(userProvider).facts.ownedIds; // [R6 J24] 사장 관리 목록(앱 힌트 · 서버가 다시 인가)
        membershipBusinesses =
            await _firestoreService.getBusinessesByIdsOrThrow(managedIds);
      }

      // [POSTING-V2-02G.1] 공고를 만들 수 있는 사업장만 선택 대상이다.
      //
      // membership(조회 범위)과 canManageTo(생성 권한)는 서버에서 분리돼 있다.
      // 이전에는 membership 전체를 picker에 올려, 권한 없는 사업장을 고르고
      // 폼까지 진행한 뒤 제출 시점에야 서버가 거부했다.
      // BUSINESS_ADMIN/SUPER_ADMIN은 canForBusiness가 항상 true라 영향이 없다.
      final allBusinesses = membershipBusinesses
          .where((b) =>
              (AdminPermissions.fromUserProvider(userProvider).check(Perm.manageTo, b.id) == PermissionCheck.allowed))
          .toList();

      final approvedBusinesses = allBusinesses.where((b) => b.isApproved).toList();
      // 날인은 **선택 사업장 owner** 것을 본다 — 아래 checks 에서
      //   사업장별로 읽는다. 예전에는 SubAdmin 이면 무조건 true 였고, 그 밖에는
      //   호출자 자신의 날인을 봤다. 둘 다 계약 writer 가 쓰는 값과 다르다.
      //
      //   아래 두 분기(사업장 없음 · 전부 미승인)에는 읽을 owner 가 없다.
      //   그때는 호출자를 **예비 owner** 로 보고 자기 날인으로 진행도만
      //   표시한다 — Home 과 같은 규칙이다.
      final bool prospectiveOwnerSeal =
          userProvider.currentUser?.sealBase64?.isNotEmpty ?? false;

      if (!mounted) return;

      // initialBusinessId가 미승인 사업장을 가리킬 때:
      // approved 목록 fallback(B auto-jump) 금지 — 현재 effectiveBusinessId context 상속.
      // Policy (§ HOME.POSTING.ENTRY.1-R1): 미승인이어도 membership 유효 → A 선택 + 승인 필요 안내.
      // checks는 approvedBusinesses만 포함하므로, 미승인 A의 initCheck는 null → B fallback이 발생함.
      // 이 분기가 그 auto-jump를 차단한다.
      final initBizIdForApprovalCheck = widget.initialBusinessId;
      if (initBizIdForApprovalCheck != null) {
        final initBizFromAll = allBusinesses
            .where((b) => b.id == initBizIdForApprovalCheck)
            .firstOrNull;
        if (initBizFromAll != null && !initBizFromAll.isApproved) {
          setState(() {
            _businessApproved = false;
            _workTypesReady = false;
            _contractTemplatesReady = false;
            _hasLicense = false;
            _hasSeal = prospectiveOwnerSeal;
            _selectedBusiness = initBizFromAll;
            _myBusinesses = [];
            // [APPROVAL-RECOVERY] 이 사업장만 재확인 대상
            _unapprovedBusinesses = [initBizFromAll];
            _isLoading = false;
          });
          return;
        }
      }

      if (approvedBusinesses.isEmpty) {
        setState(() {
          _businessApproved = false;
          _workTypesReady = false;
          _contractTemplatesReady = false;
          _hasLicense = false;
          _hasSeal = prospectiveOwnerSeal;
          // [APPROVAL-RECOVERY] 승인 상태를 다시 확인할 대상 보관
          _unapprovedBusinesses =
              allBusinesses.where((b) => !b.isApproved).toList();
          _isLoading = false;
        });
        return;
      }

      // [5D.2A] 사업장별 readiness 병렬 로드:
      //   - 라이선스: canonical(business 문서) OR owner legacy(business.ownerId user 문서)
      //     SubAdmin/co-admin 호출자의 businessLicenseImageUrl은 사용하지 않음
      //   - workTypes: isActive==true >= 1
      //   - 계약서 템플릿: 전역 합산
      final checks = await Future.wait(
        approvedBusinesses.map((biz) async {
          // 여기서 license 를 **다시 판정하고 있었다.**
          //
          //   이 인라인 술어는 owner 문서에서 `businessLicenseImageUrl`(레거시
          //   URL)만 봤다. 그런데 서버가 기록하는 canonical 은
          //   `businessLicenseImagePath` 이고, `callableRegisterBusinessLicense`
          //   는 등록 시 레거시 URL 을 **지운다**. 그래서 신규 등록 사업장은
          //   Home 과 서버가 모두 READY 라고 하는데 이 화면만 "사업자등록증
          //   미등록" 이라고 말했다 — 같은 사업장, 같은 등록증, 다른 진실.
          //
          //   같은 파일 안에서도 다른 자리(`hasLicenseForBusiness`)는 이미
          //   공용 resolver 를 쓰고 있었다. 술어를 한 벌로 합친다.
          // [PERF-L53] 네 사전 읽기(등록증 · 날인 · 업무 · 템플릿)는 서로의 결과를 쓰지 않는다 — **함께** 보낸다
          //   (예전엔 등록증 → 날인 → 업무∥템플릿 3 왕복). 실패 의미는 그대로: 등록증·업무·템플릿 실패는
          //   예전처럼 바깥으로 던지고, 날인 실패는 예전처럼 '준비 안 됨'(false)이다.
          final res = await Future.wait([
            BusinessPostingReadiness.hasLicenseForBusiness(biz),
            _employerSealOf(biz.ownerId),
            _firestoreService.getBusinessWorkTypes(biz.id),
            _contractTemplateService.getTemplates(biz.id),
          ]);
          final bool licenseReady = res[0] as bool;
          final bool employerSeal = res[1] as bool;
          return (
            business: biz,
            workTypes: res[2] as List<BusinessWorkTypeModel>,
            templates: res[3] as List<ContractTemplateModel>,
            licenseReady: licenseReady,
            employerSeal: employerSeal,
          );
        }),
      );

      if (!mounted) return;

      // 템플릿은 **사업장별**이다 — 합산하지 않는다.
      //   `checks` 가 이미 사업장별 목록을 들고 있으므로, 아래에서 선택된
      //   사업장(`sel`)의 것만 본다.

      // 사업장 선택 우선순위:
      //   1. widget.initialBusinessId가 approved 목록에 존재 → 반드시 해당 사업장 선택
      //      (Home effectiveBusiness context 상속 — A incomplete여도 B로 자동 전환 금지)
      //   2. workTypes-ready 첫 번째 사업장
      //   3. checks.first (기존 fallback)
      // [5D.2A] _hasLicense는 선택된 사업장 기준 — 다른 사업장의 license가 대신하면 안 됨
      final ready = checks.where((c) => c.workTypes.isNotEmpty);

      final initBizId = widget.initialBusinessId;
      final initCheck = initBizId != null
          ? checks.where((c) => c.business.id == initBizId).firstOrNull
          : null;

      // sel: initialBusinessId 우선 → ready.first → checks.first
      final sel = initCheck ?? (ready.isNotEmpty ? ready.first : checks.first);
      final selWorkTypesReady = sel.workTypes.isNotEmpty;

      setState(() {
        _myBusinesses = approvedBusinesses;
        _selectedBusiness = sel.business;
        _businessWorkTypes = sel.workTypes;
        _businessApproved = true;
        _workTypesReady = selWorkTypesReady;
        // [5.11] 신규 계약에 실제로 쓸 수 있는 템플릿 기준으로 판정한다.
        //   legacy outsource만 가진 사업장을 "준비 완료"로 보면 공고는 열리는데
        //   계약 단계에서 고를 템플릿이 0개인 dead-end가 생긴다.
        //   SelectorDialog 후보와 동일 기준(selectableForNewContract)을 쓴다.
        _contractTemplatesReady = ContractTemplateModel
            .selectableForNewContract(sel.templates).isNotEmpty;
        _hasLicense = sel.licenseReady;
        _hasSeal = sel.employerSeal;
        // workTypes 미충족 시 결핍 정보 보존 (readiness 안내용)
        if (_allPrerequisitesMet) _formUnlocked = true;
        _isLoading = false;
      });
      // 사업장 확정 후 initialTO 자동 불러오기 (1회).
      // 성공 경로에서만 실행 — 미승인/빈 사업장 early-return은 여기 도달하지 않음.
      if (mounted &&
          widget.initialTO != null &&
          _selectedBusiness?.id == widget.initialTO!.businessId) {
        _loadDataFromTO(widget.initialTO!);
      }
    } catch (e) {
      debugPrint('❌ 사업장 로드 실패: $e');
      if (mounted) setState(() { _isLoading = false; _businessLoadFailed = true; });
      if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
    }
  }

  /// [APPROVAL-RECOVERY] 사전조건 화면의 "다시 확인" 버튼.
  ///
  /// 미승인 사업장이 있으면 값을 다시 읽기 전에 **서버에 승인 재판정을 요청**한다.
  /// 자동 승인은 사업장 생성 시 1회만 실행되고 재평가 트리거가 없어서,
  /// 그 순간 Storage 확인이 실패하면 등록증이 정상인데도 미승인이 고착된다.
  /// 그 상태에서는 Firestore를 아무리 다시 읽어도 영원히 바뀌지 않는다.
  ///
  /// 승인 여부는 전적으로 서버가 정한다 — 클라이언트는 businessId만 보낸다.
  /// 수동 승인 정책이면 서버가 AWAITING_MANUAL_REVIEW를 돌려주고 승인하지 않는다.
  Future<void> _onRecheckPressed() async {
    if (_isLoading || _isRecheckingApproval) return;

    if (!_businessApproved && _unapprovedBusinesses.isNotEmpty) {
      setState(() => _isRecheckingApproval = true);
      var approvedAny = false;
      var retryable = false;
      try {
        for (final biz in _unapprovedBusinesses) {
          final r = await BusinessPostingReadiness.recheckApproval(biz.id);
          if (r.isApproved) approvedAny = true;
          if (r.isRetryable) retryable = true;
        }
      } finally {
        if (mounted) setState(() => _isRecheckingApproval = false);
      }
      if (!mounted) return;
      // 상태를 확인하지 못한 것을 "승인 대기 중"으로 조용히 삼키지 않는다.
      if (!approvedAny && retryable) {
        ToastHelper.showWarning('현재 상태를 확인하지 못했어요.\n잠시 후 다시 확인해 주세요.');
      }
    }

    await _reCheckPrerequisites();
  }

  /// 사업장 owner 의 고용주 날인이 있는가. 못 읽었으면 false — 준비됨으로 올리지 않는다(서버가 최종 gate).
  ///   [PERF-L53] 두 사전 점검 경로가 같은 규칙을 쓰도록 하나로 뺐다(예전 두 곳의 인라인 그대로).
  Future<bool> _employerSealOf(String ownerId) async {
    if (ownerId.isEmpty) return false;
    final r = await ApiResult.guard(() => readUserSealBase64(ownerId));
    return r.when(ok: (seal) => seal?.isNotEmpty == true, failure: (_) => false);
  }

  /// 사전조건 화면에서 "다시 확인" 또는 준비 화면 복귀 시 재체크
  Future<void> _reCheckPrerequisites() async {
    if (_isLoading) return;
    if (_selectedBusiness == null) {
      await _loadMyBusinesses();
      return;
    }
    setState(() => _isLoading = true);
    try {
      // 업무유형·계약서 **둘 다 선택된 사업장 기준**이다.
      //
      //   예전에는 계약서만 전 사업장 합산이었다. 그런데 템플릿은
      //   `businesses/{id}/contract_templates` **서브컬렉션**이고, 계약 발송
      //   다이얼로그도 `businessId` 로 그 사업장 것만 고른다. 그래서 A 에만
      //   템플릿이 있고 B 로 공고를 내면, 준비 완료로 열린 공고에 지원자가
      //   확정된 **뒤에** 고를 템플릿이 0개인 dead-end 를 만난다.
      //   바로 위 주석이 경고하던 상황인데, legacy 분류 축만 막혀 있고
      //   사업장 축은 열려 있었다.
      // [PERF-L53] 업무 · 템플릿 · 등록증 · 날인을 **함께** 읽는다(예전 3 왕복 → 1). 실패 의미는 그대로다.
      // [5D.2A] license: 선택된 사업장의 canonical OR ownerId legacy — 호출자 uid 아님
      // 고용주 날인 — 선택 사업장 owner 의 것.
      final results = await Future.wait([
        _firestoreService.getBusinessWorkTypes(_selectedBusiness!.id),
        _contractTemplateService.getTemplates(_selectedBusiness!.id),
        BusinessPostingReadiness.hasLicenseForBusiness(_selectedBusiness!),
        _employerSealOf(_selectedBusiness!.ownerId),
      ]);
      if (!mounted) return;
      final workTypes = results[0] as List<BusinessWorkTypeModel>;
      final selectedTemplates = results[1] as List<ContractTemplateModel>;
      final bool hasLicense = results[2] as bool;
      final bool employerSeal = results[3] as bool;
      setState(() {
        _businessWorkTypes = workTypes;
        _workTypesReady = workTypes.isNotEmpty;
        // [5.11] 신규 계약에 실제로 쓸 수 있는 템플릿 기준으로 판정한다.
        //   legacy outsource만 가진 사업장을 "준비 완료"로 보면 공고는 열리는데
        //   계약 단계에서 고를 템플릿이 0개인 dead-end가 생긴다.
        //   SelectorDialog 후보와 동일 기준(selectableForNewContract)을 쓴다.
        _contractTemplatesReady = ContractTemplateModel
            .selectableForNewContract(selectedTemplates).isNotEmpty;
        _hasLicense = hasLicense;
        // 사업장 전환 경로도 **그 사업장 owner** 날인을 본다.
        _hasSeal = employerSeal;
        if (_allPrerequisitesMet) {
          _formUnlocked = true;
        }
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ 사전조건 재체크 실패: $e');
      if (mounted) {
        setState(() => _isLoading = false);
        ToastHelper.showError('사전 조건 확인에 실패했습니다.');
      }
    }
  }

  // 드롭다운으로 사업장 변경 시 업무목록 + 계약서 템플릿 재로드
  // 사업장 전환 시 업무목록만 재로드 (계약서 템플릿은 전역 — _reCheckPrerequisites에서 관리)
  Future<void> _loadWorkTypes() async {
    final biz = _selectedBusiness;
    if (biz == null) return;
    try {
      final workTypes = await _firestoreService
          .getBusinessWorkTypes(biz.id);
      if (!mounted || _selectedBusiness?.id != biz.id) return;
      setState(() {
        _businessWorkTypes = workTypes;
        _workTypesReady = workTypes.isNotEmpty;
        if (workTypes.isEmpty) _workDetails.clear();
      });
      if (workTypes.isEmpty) {
        ToastHelper.showWarning(
            '이 사업장에 등록된 업무가 없습니다.\n업무를 먼저 추가해주세요.');
      }
    } catch (e) {
      debugPrint('❌ 사업장 정보 로드 실패: $e');
      if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
    }
  }

  // ============================================================
  // 날짜 / 요일 선택
  // ============================================================

  void _onDateToggle(DateTime date) {
    setState(() {
      final normalized = DateTime.utc(date.year, date.month, date.day);
      if (_selectedDates.any((d) => _isSameDay(d, normalized))) {
        _selectedDates.removeWhere((d) => _isSameDay(d, normalized));
      } else {
        _selectedDates.add(normalized);
        _selectedDates.sort();
      }
      _hasChanges = true;
    });
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  void _clearAllDates() {
    setState(() => _selectedDates.clear());
  }

  void _onWeekdayToggle(String day) {
    setState(() {
      if (_selectedWeekdays.contains(day)) {
        _selectedWeekdays.remove(day);
      } else {
        _selectedWeekdays.add(day);
      }
      _hasChanges = true;
    });
  }

  Future<void> _onJobTypeChanged(String newType) async {
    if (newType == _selectedJobType) return;

    // 날짜/기간 데이터가 입력된 상태에서 유형 변경 시 초기화 경고
    final hasScheduleData = _selectedDates.isNotEmpty ||
        _selectedWeekdays.isNotEmpty ||
        _rangeStart != null;
    if (hasScheduleData) {
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: '근무 유형 변경',
        message: '유형을 변경하면 입력한 날짜/기간 정보가 초기화됩니다.\n계속하시겠습니까?',
        confirmText: '변경',
        cancelText: '취소',
      );
      if (!confirmed || !context.mounted) return;
    }

    setState(() {
      _hasChanges = true;
      _selectedJobType = newType;
      _selectedDates.clear();
      _selectedWeekdays.clear();
      _rangeStart = null;
      _rangeEnd = null;
      _contractPeriodType = null;
      _workStartAvailableFrom = null;
      _workStartAvailableUntil = null;
      _postingDurationDays = 7;
      _publishMode = 'immediate';
      _publishDaysBefore = 1;
      _publishTime = '14:00';
    });
  }

  // ============================================================
  // TO 생성
  // ============================================================

  /// 날짜 하나가 이미 마감시간 지났는지 확인
  bool _isSlotExpired(DateTime date) {
    final now = AppClock.now();
    final today = FormatHelper.toKstDate(now);
    final dateOnly = FormatHelper.toKstDate(date);

    // 어제 이전 날짜는 무조건 만료
    if (dateOnly.isBefore(today)) return true;

    // 오늘 날짜: 업무별 마감시각 확인
    if (dateOnly != today) return false;
    if (_workDetails.isEmpty) return false;
    return _workDetails.every((w) {
      final start = w.startTime;
      if (start == null) return false;
      // [R6 J27 D6] 선택 날짜(달력 키 성분) + KST 벽시계 시작 − 마감 시간 → 시각(기기 시간대 무관).
      final startMin = Kst.parseMinutes(start);
      if (startMin == null) return false;
      final deadline = SlotDeadline.hoursBeforeStart(Kst.dayOfCivil(date), startMin, _hoursBeforeStart);
      return now.isAfter(deadline);
    });
  }

  /// 모든 선택 날짜가 마감 경과 → 등록 즉시 전체 마감됨
  bool get _allSlotsExpired => _selectedDates.isNotEmpty && _selectedDates.every(_isSlotExpired);

  /// 일부 날짜만 마감 경과 (오늘 포함 2일 이상 공고에서 오늘만 만료)
  bool get _someSlotExpired => !_allSlotsExpired && _selectedDates.any(_isSlotExpired);

  Future<void> _createTO() async {
    if (_isCreating) return;
    // 키보드 닫기 — IME animation과 setState rebuild 타이밍 충돌 방지
    FocusScope.of(context).unfocus();
    setState(() => _isCreating = true);
    try {
    await Future.microtask(() {});
    if (!mounted) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_titleController.text.trim().isEmpty) {
      _scrollToSection(_titleSectionKey);
      ToastHelper.showError('제목을 입력해주세요');
      return;
    }

    if (_selectedBusiness == null) {
      _scrollToSection(_businessSectionKey);
      ToastHelper.showError('사업장을 선택해주세요');
      return;
    }

    if (_businessWorkTypes.isEmpty) {
      _scrollToSection(_businessSectionKey);
      ToastHelper.showError('업무를 먼저 등록해주세요.\n사업장 설정에서 업무를 추가할 수 있습니다.');
      return;
    }

    // 제출 직전 접근 상태 재검증.
    //   선택하지 않은 사업장에는 realtime listener가 없다 — 폼을 채우는 동안
    //   외부에서 권한이 회수돼도 provider가 모를 수 있다. 서버가 마지막에
    //   거부하게 두는 대신 여기서 확인한다. 새 권한 query를 만들지 않고
    //   기존 access refresh를 재사용한다(동시 호출은 provider가 합친다).
    final submitUp = Provider.of<UserProvider>(context, listen: false);
    if (submitUp.isSubAdmin) {
      await submitUp.refreshSubAdminAccessState();
      if (!mounted) return;
      final targetBizId = _selectedBusiness?.id;
      // check() 가 서브관리자 배정 목록(subAdminBusinessIds) 밖 사업장을 거부한다 — 따로 contains 를 보지 않는다.
      // [DECIDE1 SAME(a) · SAME_date_perm_cleanup_audit_1 §2] 그 동치는 **refresh 뒤에도 서브관리자일 때만** 성립한다.
      //   refresh 중 역할이 바뀌었으면(예: 대상 사업장 소유자로 전환) 옛 contains 는 거부였다 — 같은 제출을 새 역할로
      //   이어가지 않고 막은 뒤 사업장 선택을 다시 세운다(서버 caller/대상 검사는 그대로).
      final refreshed = AdminPermissions.fromUserProvider(submitUp);
      final stillAllowed = targetBizId != null &&
          refreshed.isSubAdmin &&
          refreshed.check(Perm.manageTo, targetBizId) == PermissionCheck.allowed;
      if (!stillAllowed) {
        _scrollToSection(_businessSectionKey);
        ToastHelper.showError('선택한 사업장의 공고 관리 권한이 변경되었습니다');
        // picker/eligibility를 최신 상태로 다시 세운다(access는 방금 갱신됐다).
        await _loadMyBusinesses(refreshAccess: false);
        return;
      }
    }

    // LOW-2: DateTime.now()를 메서드 진입 시점에 한 번만 캡처
    final now = AppClock.now();
    final todayOnly = FormatHelper.toKstDate(now);

    if (_selectedJobType == TOType.flex) {
      if (_selectedDates.isEmpty) {
        _scrollToSection(_dateSectionKey);
        ToastHelper.showError('날짜를 선택해주세요');
        return;
      }
      // 서버 상한(한 번에 366일)과 같은 경계.
      if (_selectedDates.length > kPostingDatesMaxPerRequest) {
        _scrollToSection(_dateSectionKey);
        ToastHelper.showError(tooManyDatesMessage);
        return;
      }
      // 과거 날짜 포함 여부 경고 — _someSlotExpired 조건과 독립적으로 항상 표시
      final hasPastDate = _selectedDates.any((d) => d.isBefore(todayOnly));
      if (hasPastDate && !_allSlotsExpired) {
        ToastHelper.showWarning('과거 날짜가 포함되어 있습니다. 해당 날짜는 즉시 마감됩니다');
      }
    } else {
      if (_contractPeriodType == null) {
        _scrollToSection(_dateSectionKey);
        ToastHelper.showError('계약 기간을 선택해주세요');
        return;
      }
      if (_contractPeriodType == 'custom' && (_rangeStart == null || _rangeEnd == null)) {
        _scrollToSection(_dateSectionKey);
        ToastHelper.showError('계약 시작일과 종료일을 설정해주세요');
        return;
      }
      if (_contractPeriodType == 'custom' &&
          _rangeStart != null && _rangeEnd != null &&
          _rangeStart!.isAfter(_rangeEnd!)) {
        _scrollToSection(_dateSectionKey);
        ToastHelper.showError('계약 시작일이 종료일보다 이후일 수 없습니다');
        return;
      }
      if (_contractPeriodType == 'custom' && _rangeEnd != null) {
        if (_rangeEnd!.isBefore(todayOnly)) {
          ToastHelper.showWarning('계약 종료일이 과거 날짜입니다. 즉시 마감 처리됩니다');
        }
      }
      // custom 기간에서 rangeStart가 과거 날짜인 경우 경고
      // 저장 자체는 허용하나 관리자에게 의도 재확인 유도
      if (_contractPeriodType == 'custom' && _rangeStart != null) {
        if (_rangeStart!.isBefore(todayOnly)) {
          ToastHelper.showWarning('계약 시작일이 과거 날짜입니다. 게시 즉시 활성 상태로 시작됩니다');
        }
      }
      // preset 장기공고: 근무 시작 가능기간 필수
      if (_contractPeriodType != null && _contractPeriodType != 'custom') {
        if (_workStartAvailableFrom == null || _workStartAvailableUntil == null) {
          _scrollToSection(_dateSectionKey);
          ToastHelper.showError('근무 시작 가능기간을 설정해주세요');
          return;
        }
        if (_workStartAvailableFrom!.isAfter(_workStartAvailableUntil!)) {
          _scrollToSection(_dateSectionKey);
          ToastHelper.showError('시작 가능기간의 시작일이 종료일보다 이후일 수 없습니다');
          return;
        }
        // 전체 기간이 과거인 경우 차단
        if (_workStartAvailableUntil!.isBefore(todayOnly)) {
          _scrollToSection(_dateSectionKey);
          ToastHelper.showError('근무 시작 가능기간이 모두 과거입니다. 종료일을 오늘 이후로 설정해주세요');
          return;
        }
      }
      if (_selectedWeekdays.isEmpty) {
        _scrollToSection(_dateSectionKey);
        ToastHelper.showError('근무 요일을 선택해주세요');
        return;
      }
    }

    if (_workDetails.isEmpty) {
      _scrollToSection(_workDetailSectionKey);
      ToastHelper.showError('최소 1개의 업무를 추가해주세요');
      return;
    }

    if (_workDetails.any((w) => !w.isValid)) {
      _scrollToSection(_workDetailSectionKey);
      ToastHelper.showError('모든 업무 정보를 입력해주세요');
      return;
    }

    if (_workDetails.any((w) => (w.wage ?? 0) <= 0)) {
      _scrollToSection(_workDetailSectionKey);
      ToastHelper.showError('급여는 0원보다 커야 합니다');
      return;
    }
    // 최저임금(2026: 10,320원) 미달 여부를 앱에서 하드 차단하지 않는다.
    // 임금 결정은 사업주 권한이며, 수습·단순가산 등 예외 케이스가 다양하다.
    // 최저임금법 준수 책임은 사업주에게 있고, 앱은 경영 도구로서 개입하지 않는다.

    if (_workDetails.any((w) => (w.wage ?? 0) > 50000000)) {
      _scrollToSection(_workDetailSectionKey);
      ToastHelper.showError('급여는 5,000만원 이하여야 합니다');
      return;
    }

    if (_workDetails.any((w) => (w.requiredCount ?? 0) <= 0)) {
      ToastHelper.showError('필요 인원은 1명 이상이어야 합니다');
      return;
    }

    // 서버 경계(정수 1–999)와 같게 — 예전 10,000 상한은 서버가 거절하는 값을 통과시켰다.
    if (_workDetails.any((w) => (w.requiredCount ?? 0) > kRequiredCountMax)) {
      ToastHelper.showError(requiredCountInvalidMessage);
      return;
    }

    // 사업주 날인 미등록 차단 — 근로계약서 서명에 필요 (BUSINESS_ADMIN 전용)
    // SubAdmin은 날인이 없음: 계약서 서명 날인은 사업주(BUSINESS_ADMIN) 계정 기준으로 CF에서 처리
    final userProvider = Provider.of<UserProvider>(context, listen: false);
    final uid = userProvider.currentUser?.uid;
    if (!userProvider.isSubAdmin) {
      if (uid != null) {
        // sealBase64는 users/{uid} 문서에만 저장 — businesses 문서 폴백 불필요
        final String? sealBase64 = await readUserSealBase64(uid);
        if (!mounted) return;

        if (sealBase64 == null || sealBase64.isEmpty) {
          final goToSettings = await DialogHelper.showConfirm(
            context,
            title: '사업주 날인 미등록',
            message: '근로계약서 서명을 위해 사업주 날인이 필요합니다.\n설정 > 사업주 날인에서 도장 이미지 또는 서명을 먼저 등록해주세요.',
            confirmText: '설정으로 이동',
            cancelText: '취소',
          );
          if (!mounted) return;
          if (goToSettings) {
            await NavigationHelper.push<void>(context, destination: const SettingsScreen());
          }
          return;
        }
      }
    }

      // flex 당일 슬롯 마감 경과 처리
      if (_selectedJobType == TOType.flex) {
        if (_allSlotsExpired) {
          // 전체 날짜 만료 → 강한 경고 (팝업)
          final proceed = await DialogHelper.showConfirm(
            context,
            title: '지원 마감 경과',
            message: '선택한 모든 날짜의 지원 마감이 이미 지났습니다.\n등록 즉시 마감 상태가 됩니다.\n그래도 등록하시겠습니까?',
            confirmText: '등록',
            cancelText: '취소',
          );
          if (!proceed || !mounted) return;
        } else if (_someSlotExpired) {
          // 일부 날짜만 만료 → 토스트 안내 후 그대로 진행
          ToastHelper.showInfo('오늘 날짜 슬롯은 마감시간이 지나 등록 즉시 마감됩니다');
        }
      }

      if (uid == null) {
        ToastHelper.showError('로그인 정보를 찾을 수 없습니다');
        return;
      }

      final workDetailList = _workDetails
          .asMap()
          .entries
          .map((e) => WorkDetailData(
                workType: e.value.workType!,
                workTypeIcon: e.value.workTypeIcon,
                workTypeColor: e.value.workTypeColor,
                workTypeBackgroundColor:
                    e.value.workTypeBackgroundColor ?? '#E3F2FD',
                wage: e.value.wage!,
                wageType: e.value.wageType,
                requiredCount: e.value.requiredCount!,
                startTime: e.value.startTime!,
                endTime: e.value.endTime!,
                shiftType: e.value.shiftType,
                nightAllowanceApplied: e.value.nightAllowanceApplied,
                nightIncluded: e.value.nightIncluded,
                breakMinutes: e.value.breakMinutes,
                baseHourlyWage: e.value.baseHourlyWage,
                payScheduleType: e.value.payScheduleType,
                payScheduleDay: e.value.payScheduleDay,
                payScheduleTime: e.value.payScheduleTime,
                taxDeductionType: e.value.taxDeductionType,
                description: e.value.description,
                order: e.key,
              ))
          .toList();

      final toId = await _firestoreService.createTO(
        businessId: _selectedBusiness!.id,
        businessName: _selectedBusiness!.name,
        title: _titleController.text.trim(),
        groupTitle: _groupTitleController.text.trim().isNotEmpty
            ? _groupTitleController.text.trim()
            : null,
        description: _descriptionController.text.trim(),
        type: _selectedJobType,
        workDetails: workDetailList,
        creatorUID: uid,
        // flex 전용
        dates: _selectedJobType == TOType.flex ? _selectedDates : null,
        deadlineType: 'HOURS_BEFORE',
        hoursBeforeStart: _hoursBeforeStart,
        // contract 전용
        // 비-custom 계약기간은 rangeStart가 null일 수 있음 → 오늘로 기본값 (시간 제거)
        rangeStart: _selectedJobType == TOType.contract
            ? () {
                final d = _rangeStart ?? AppClock.now();
                // DateTime(y,m,d)는 기기 로컬 자정 → UTC+12에서 epoch = 하루 이전 21:00 KST
                // DateTime.utc(y,m,d,-9,0) = KST 00:00 UTC epoch (Dart가 -9h → 전날 15:00 UTC로 정규화)
                return DateTime.utc(d.year, d.month, d.day, -9, 0);
              }()
            : null,
        // rangeEnd/workStartAvailable* 동일 패턴 — KST 자정 UTC 기준으로 저장
        rangeEnd: _selectedJobType == TOType.contract && _contractPeriodType == 'custom' && _rangeEnd != null
            ? DateTime.utc(_rangeEnd!.year, _rangeEnd!.month, _rangeEnd!.day, -9, 0)
            : null,
        workDays: _selectedJobType == TOType.contract ? _selectedWeekdays : null,
        contractDeadline: null,
        contractPeriodType: _selectedJobType == TOType.contract ? _contractPeriodType : null,
        postingDurationDays: _postingDurationDays, // flex·contract 모두 저장
        workStartAvailableFrom: _selectedJobType == TOType.contract && _workStartAvailableFrom != null
            ? DateTime.utc(_workStartAvailableFrom!.year, _workStartAvailableFrom!.month, _workStartAvailableFrom!.day, -9, 0)
            : null,
        workStartAvailableUntil: _selectedJobType == TOType.contract && _workStartAvailableUntil != null
            ? DateTime.utc(_workStartAvailableUntil!.year, _workStartAvailableUntil!.month, _workStartAvailableUntil!.day, -9, 0)
            : null,
        // 공개 설정 (draft = 미공개 저장, scheduled = 예약공개, immediate = 즉시공개)
        publishMode: _publishMode,
        publishDaysBefore: _publishMode == 'scheduled' ? _publishDaysBefore : null,
        publishTime: _publishMode == 'scheduled' ? _publishTime : null,
      );

      if (toId != null && mounted) {
        final isDraft = _publishMode == 'draft';
        final label = isDraft
            ? '미공개로 저장되었습니다 (나중에 직접 공개하세요)'
            : _selectedJobType == TOType.contract
                ? '장기 근무 공고가 등록되었습니다'
                : _selectedDates.length > 1
                    ? '${_selectedDates.length}일 공고가 등록되었습니다'
                    : '공고가 등록되었습니다';
        ToastHelper.showSuccess(label);
        AnalyticsService.logTOCreate(toType: _selectedJobType);
        // 방금 만든 공고를 바로 찾을 수 있게 한다.
        //   등록 후 돌아가면 목록은 새로고침되지만 어느 것이 방금 만든
        //   공고인지 알 수 없었다 — 필터에 가려 안 보이는 경우도 있다.
        //   알림 deep link가 이미 쓰는 reveal 경로를 그대로 쓴다(새 경로 없음).
        //   Shell/목록이 없으면 false를 돌려주고 아무 일도 하지 않는다.
        AdminTabSwitcher.instance.switchToJobsWithTarget(toId);
        NavigationHelper.popWithChange(context);
      } else if (mounted) {
        ToastHelper.showError('공고 등록에 실패했습니다');
      }
    } catch (e) {
      debugPrint('❌ TO 생성 실패: $e');
      if (mounted) {
        final msg = e.toString();
        if (msg.contains('MAX_ACTIVE_TO_LIMIT')) {
          // 서버가 'MAX_ACTIVE_TO_LIMIT:N' 형태로 반환
          final parts = msg.split(':');
          final limitStr = parts.length >= 2 ? parts.last.trim() : '4';
          ToastHelper.showError('진행중인 공고가 최대 $limitStr개입니다.\n기존 공고를 마감 후 새 공고를 등록해주세요.');
        } else if (postingInputRejectMessageOf(e) case final inputMsg?) {
          // 허용 밖 항목 · 정원 · 날짜 거절은 무엇을 고칠지 말한다(서버 code 로만 판정).
          ToastHelper.showError(inputMsg);
        } else if (PostingNotReady.parse(e) case final notReady?) {
          // 서버가 어느 축에서 막았는지 코드로 내려준다.
          //   예전에는 `e.message` 를 그대로 띄웠다 — 이제 접두어가 붙어
          //   있으므로 그대로 쓰면 `POSTING_NOT_READY:...` 가 샌다.
          //   문구 소유를 클라이언트가 갖고, 해당 준비 단계를 알 수 있게 한다.
          ToastHelper.showError(notReady.message);
        } else if (e is FirebaseFunctionsException &&
            e.code == ApiCode.permissionDenied) {
          // [POSTING-QUOTA-42] 권한 거절은 등록 실패 일반 문구와 다른 사실이다.
          ToastHelper.showError('공고 관리 권한이 없습니다.\n공고 관리 권한이 있는 관리자에게 문의하세요.');
        } else if (e is FirebaseFunctionsException &&
            e.code == ApiCode.failedPrecondition) {
          // 우리가 아는 코드가 아니다 — 준비 단계를 단정하지 않는다.
          // [12-06 감사3 #7] 서버가 보여도 되는 사유(최저임금 미달 등)를 보냈으면 그 문장을 쓴다.
          ToastHelper.showError(adminActionErrorMessage(e, fallback: '공고 등록 조건을 확인해 주세요'));
        } else if (e is FirebaseFunctionsException && serverOutcomeUnknownCodes.contains(e.code)) {
          // [12-06 감사3 #4] 시간 초과·연결 끊김 — 서버가 이미 만들었을 수 있다. 실패라고 단정하면 다시 눌러 같은 공고가 둘 생긴다.
          ToastHelper.showWarning('등록 결과를 확인하지 못했어요 · 공고 목록에서 등록됐는지 먼저 확인해 주세요');
        } else {
          ToastHelper.showError(adminActionErrorMessage(e, fallback: '공고 등록에 실패했습니다'));
        }
      }
    } finally {
      if (mounted) setState(() => _isCreating = false);
    }
  }

  // ============================================================
  // UI 빌드
  // ============================================================

  /// 알림 action 위젯 — 3가지 상태(loading·prerequisite·form) 공통.
  /// disabled=true 시 탭 차단 (form에서 _isCreating 중 이동 금지).
  Widget _buildNotificationAction({bool disabled = false}) {
    return NotificationBadge(
      child: IconButton(
        icon: const Icon(Icons.notifications_outlined),
        color: AppColors.textSecondary,
        onPressed: disabled
            ? null
            : () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const NotificationScreen()),
                ),
        tooltip: '알림',
      ),
    );
  }

  /// 앱 바 '불러오기' 글 단추 — 툴바 오른쪽 또는 툴바 바로 아래 줄, 한 곳에만 놓인다(같은 위젯 · 같은 동작).
  Widget _buildLoadAction() {
    return Padding(
      padding: EdgeInsets.only(
          right: ResponsiveHelper.spacing(context, 8)),
      child: TextButton.icon(
        onPressed: _selectedBusiness != null
            ? _showLoadFromExistingDialog
            : null,
        icon: const Icon(Icons.file_copy_outlined),
        label: const Text('불러오기'),
      ),
    );
  }

  /// [DU606b] 머리 제목 글 스타일 — AppPageScaffold `_titleStyle`(app_page_scaffold.dart :51)과 같은 값. 툴바 자리 재기에만 쓴다.
  static const _kHeadTitleStyle = TextStyle(
    fontSize: 20,
    fontWeight: FontWeight.w800,
    color: AppColors.textPrimary,
    letterSpacing: -0.5,
  );

  /// 좁은 폭(320 · 글자 1.0)에서 '불러오기' 글 단추 + 알림이 툴바 오른쪽을 차지해 머리 제목이 '공고 …' 로 잘렸다.
  ///   AppPageScaffold 는 액션을 48 씩으로 어림해 제목이 들어간다고 보고 툴바에 둔다. 실제 글 단추 폭(글 폭 + 아이콘 18 + 간격 8 +
  ///   안쪽 여백 12 · 16 — 글자 1.0 의 최댓값이라 경계 폭에서는 아래 줄 쪽으로 기운다)으로 다시 재서 제목 자리에 안 들어가면 참.
  ///   AppPageScaffold 가 이미 제목을 툴바 아래 줄로 내리는 폭 · 배율(B 320 · 2.0)에서는 거짓 — 이전과 같다. 글자는 줄이지 않는다.
  bool _loadActionBelow(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final scaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.of(context);
    final canPop = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    final lead = canPop ? kToolbarHeight : NavigationToolbar.kMiddleSpacing;
    const middle = NavigationToolbar.kMiddleSpacing * 2;
    double textW(String s, TextStyle style) {
      final p = TextPainter(
          text: TextSpan(text: s, style: style), textDirection: dir, textScaler: scaler, maxLines: 1)
        ..layout();
      final x = p.width;
      p.dispose();
      return x;
    }

    // 제목 = AppPageScaffold 가 재는 것과 같은 글 · 스타일(DefaultTextStyle 위 _titleStyle) · 배율.
    final title = textW('공고 등록', DefaultTextStyle.of(context).style.merge(_kHeadTitleStyle));
    if (title > width - lead - 2 * 48.0 - 4 - middle) return false;
    final label = textW('불러오기', Theme.of(context).textTheme.labelLarge ?? const TextStyle(fontSize: 14));
    final load = ResponsiveHelper.spacing(context, 8) + 12 + 18 + 8 + label + 16;
    return title > width - lead - load - 48.0 - 4 - middle;
  }

  /// [DU606b] 툴바 아래 줄 높이 — 글 단추 한 줄(배율 반영) + 위아래 8, 최소 터치 48.
  double _loadRowHeight(BuildContext context) {
    final p = TextPainter(
        text: TextSpan(text: '불러오기', style: Theme.of(context).textTheme.labelLarge ?? const TextStyle(fontSize: 14)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1)
      ..layout();
    final h = p.height + 16;
    p.dispose();
    return h < 48 ? 48.0 : h;
  }

  @override
  Widget build(BuildContext context) {
    // [SCAFFOLD_MIGRATION] Scaffold → AppPageScaffold (loading state)
    if (_isLoading) {
      return AppPageScaffold(
        title: '공고 등록',
        actions: [_buildNotificationAction()],
        body: const LoadingWidget(),
      );
    }

    if (!_formUnlocked) {
      return _buildPrerequisiteScreen();
    }

    // 제목 자리가 모자라면 '불러오기' 는 같은 앱 바의 툴바 아래 줄로(뒤로가기 · 알림 · 제목은 툴바 그대로).
    final loadBelow = _loadActionBelow(context);

    return PopScope(
      canPop: !_isCreating && !_hasChanges,
      onPopInvokedWithResult: (didPop, _) async {
        // 등록 진행 중(_isCreating)에는 다이얼로그 없이 즉시 차단
        if (didPop || _isCreating || !_hasChanges) return;
        final leave = await DialogHelper.showConfirm(
          context,
          title: '입력 중인 내용이 있습니다',
          message: '공고 등록을 취소하시겠습니까?\n입력한 내용이 모두 사라집니다.',
          confirmText: '나가기',
          cancelText: '계속 작성',
        );
        if (leave && context.mounted) Navigator.pop(context);
      },
      // [SCAFFOLD_MIGRATION] Scaffold → AppPageScaffold (main form state)
      child: AppPageScaffold(
        title: '공고 등록',
        // B: 아이콘 전용 → TextButton.icon "불러오기" + 알림
        actions: [
          if (!loadBelow) _buildLoadAction(),
          // 등록 진행 중에는 다른 화면 이동 차단
          _buildNotificationAction(disabled: _isCreating),
        ],
        // [DU606b] 툴바 아래 줄 — 오른쪽 끝에 같은 글 단추(AppPageScaffold 가 아래 1px 구분선을 붙인다).
        bottom: loadBelow
            ? PreferredSize(
                preferredSize: Size.fromHeight(_loadRowHeight(context)),
                child: Align(alignment: AlignmentDirectional.centerEnd, child: _buildLoadAction()),
              )
            : null,
        body: Form(
          key: _formKey,
          child: ListView(
            // [BOTTOM-BAR-DOUBLE-COUNT] CTA 가 `bottomNavigationBar` 로
            //   옮겨졌기 때문에 Scaffold 가 이미 그 높이를 본문에서 빼 준다.
            //   여기서 108dp 를 또 확보하면 바를 두 번 피하는 셈이라, 끝까지
            //   내렸을 때 마지막 입력 칸과 CTA 사이가 비어 보인다.
            //   listPadding 의 기본 꼬리(16 * scale)로 되돌린다.
            padding: ResponsiveHelper.listPadding(context),
            children: [
              // 사업장 + 근무 유형 통합 카드 (카드 2개 → 1개)
              KeyedSubtree(
                key: _businessSectionKey,
                child: _buildBusinessAndTypeSection(),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),

              // 공고 제목 + 카드 제목 통합 카드 (카드 2개 → 1개)
              KeyedSubtree(
                key: _titleSectionKey,
                child: _buildTitleAndGroupSection(),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),

              KeyedSubtree(
                key: _dateSectionKey,
                child: _buildDateSelector(),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),

              KeyedSubtree(
                key: _workDetailSectionKey,
                child: TOWorkDetailsSection(
                  workDetailInputs: _workDetails,
                  onAddWork: _showAddWorkDetailDialog,
                  onEditWorkByIndex: _editWorkDetail,
                  onRemoveWorkByIndex: _removeWorkDetail,
                  showNoWorkTypeWarning: _businessWorkTypes.isEmpty,
                ),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),

              // 단기(flex)만 지원마감 설정 — 고정근무(contract)는 게시기간이 곧 지원기간
              if (_selectedJobType != TOType.contract) ...[
                TODeadlineSection(
                  isLongTerm: false,
                  hoursBeforeStart: _hoursBeforeStart,
                  onHoursChanged: (h) => setState(() { _hoursBeforeStart = h; _hasChanges = true; }),
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              ],

              TOPublishSection(
                publishMode: _publishMode,
                onPublishModeChanged: (m) => setState(() { _publishMode = m; _hasChanges = true; }),
                publishDaysBefore: _publishDaysBefore,
                onDaysBeforeChanged: (d) => setState(() { _publishDaysBefore = d; _hasChanges = true; }),
                publishTime: _publishTime,
                onTimeChanged: (t) => setState(() { _publishTime = t; _hasChanges = true; }),
                // [R6 J27 D6] 미리보기에는 근무일 키를 넘긴다(달력 선택값 = 성분 → dayOfCivil).
                previewDates: _selectedJobType == TOType.contract
                    ? (_rangeStart != null ? [Kst.dayOfCivil(_rangeStart!)] : [])
                    : _selectedDates.map(Kst.dayOfCivil).toList(),
                isLongTerm: _selectedJobType == TOType.contract,
                postingDurationDays: _postingDurationDays,
                onPostingDurationChanged: (d) => setState(() { _postingDurationDays = d; _hasChanges = true; }),
                rangeEnd: _selectedJobType == TOType.contract ? _rangeEnd : null,
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),

              TODescriptionSection(controller: _descriptionController),
              SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            ],
          ),
        ),
        // G: CTA → bottomNavigationBar (SafeArea(top: false) 필수)
        // Scaffold 는 키보드가 올라와도 bottomNavigationBar 를 올리지 않는다 — 공통 안내 입력 중
        //   '공고 등록' 이 키보드(300) 뒤에 가려졌다(320·2.0 / 360·1.0 실측). 키보드 높이만큼 위로 올려 입력 중에도 닿게 한다.
        //   Scaffold 본문은 (하단 바 높이) 기준으로 줄어들어 이중 여백이 생기지 않는다.
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          // 실패 토스트가 이 하단 행동 위로 뜨게 영역을 등록한다(재시도 버튼 라벨 동시 노출)
          child: ToastAvoidArea(child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 8),
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 16),
              ),
              child: TOActionButton.create(
                onPressed: _isCreating ? null : _createTO,
                isLoading: _isCreating,
              ),
            ),
          )),
        ),
      ),
    );     // PopScope
  }

}
