// lib/widgets/dialogs/worker_detail_dialog.dart
// 공통 근무자/지원자 상세 다이얼로그
import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/core/application_model.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/user_model.dart';
import '../../models/core/user_region.dart';
import '../../models/core/id_card_access_request_model.dart';
import '../../models/ui/admin_to_list_ui_models.dart';
import '../../models/core/employment_contract_model.dart';
import '../../models/core/work_detail_data.dart';
import '../../screens/contract/contract_sign_screen.dart';
import '../../services/contract_service.dart';
import 'contract_template_selector_dialog.dart';
import '../../services/firestore_service.dart';
import '../../providers/user_provider.dart';
import '../../permissions/admin_permissions.dart';
import '../../utils/toast_helper.dart';
import '../../utils/work_detail_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../../utils/format_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../theme/app_colors.dart';
import '../../presentation/presentation.dart' show StatusPresentations;
import '../../business_scope/admin_scoped_dialogs.dart';
import '../../api/alfit_api.dart';
import 'worker_detail_reads.dart';
import '../../utils/image_helper.dart';
import 'monthly_review_dialog.dart';
import 'styled_dialog.dart';
import '../../models/core/monthly_review_model.dart';
import '../../models/core/review_request_model.dart';
import '../../services/monthly_review_service.dart';
import '../../widgets/common/loading_widget.dart';
import '../../services/applicant_document_review_service.dart';
import '../../services/tax_identity_review_service.dart';
import '../../services/worker_payroll_account_service.dart';
import 'package:cloud_functions/cloud_functions.dart';
import '../../utils/server_reject_codes.dart';
import '../../time/time.dart';
import '../../presentation/admin_copy_text.dart';

part 'worker_detail_dialog_info.dart';
part 'worker_detail_dialog_sections.dart';
part 'worker_detail_dialog_actions.dart';

/// [UI-3] 상세 머리줄의 성별·나이 조각. 저장 계약('남성'·'여성')이 아닌 성별 값은
///   추정하지 않고 뺀다. 나이는 생년월일로 계산된 1세 이상만 쓴다(판정 정책은 그대로).
@visibleForTesting
List<String> workerProfileFacts(UserModel user) {
  final g = user.gender;
  final age = user.age;
  return [
    if (g == '남성' || g == '여성') g!,
    if (age != null && age > 0) '$age세',
  ];
}

/// 공통 근무자/지원자 상세 다이얼로그
/// 
/// [isConfirmed] - 확정자 여부 (true: 확정명단에서 호출, false: 지원자 관리에서 호출)
/// [application] - 지원서 정보 (대기중일 때 승인/거절용)
/// [showApprovalButtons] - 승인/거절 버튼 표시 여부
class WorkerDetailDialog extends StatefulWidget {
  final UserModel user;
  final ApplicationModel? application;
  final TOItem? toItem;
  final String? businessId;
  final bool isConfirmed;
  final bool showApprovalButtons;
  final VoidCallback? onStatusChanged;
  final String? attendanceStatus;  // ✅ 추가: 출퇴근/급여 상태

  const WorkerDetailDialog({
    super.key,
    required this.user,
    this.application,
    this.toItem,
    this.businessId,
    this.isConfirmed = false,
    this.showApprovalButtons = false,
    this.onStatusChanged,
    this.attendanceStatus,  // ✅ 추가
  });

  /// 다이얼로그 표시 헬퍼
  static Future<bool?> show({
    required BuildContext context,
    required UserModel user,
    ApplicationModel? application,
    TOItem? toItem,
    String? businessId,
    bool isConfirmed = false,
    bool showApprovalButtons = false,
    VoidCallback? onStatusChanged,
    String? attendanceStatus,  // ✅ 추가
  }) {
    return showDialog<bool>(
      context: context,
      builder: (context) => WorkerDetailDialog(
        user: user,
        application: application,
        toItem: toItem,
        businessId: businessId,
        isConfirmed: isConfirmed,
        showApprovalButtons: showApprovalButtons,
        onStatusChanged: onStatusChanged,
        attendanceStatus: attendanceStatus,  // ✅ 추가
      ),
    );
  }

  @override
  State<WorkerDetailDialog> createState() => _WorkerDetailDialogState();
}

class _WorkerDetailDialogState extends State<WorkerDetailDialog> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  final FirestoreService _firestoreService = FirestoreService();
  // 두 뜻을 나눈다.
  //   _auxLoading — 근무 이력·리뷰·계약 등 **부가 조회** 중(확정 조건이 아니다)
  //   _isLoading  — 승인·거절·계약·취소 **처리 중**(이중 탭 방지)
  //   예전에는 하나였다 — 그래서 부가 조회가 느리면 승인이 조용히 막혔다.
  bool _auxLoading = true;
  bool _isLoading = false;
  bool _hasChanges = false;  // ⭐ 변경사항 추적 플래그 추가
  // [PII-B4-R1] 주민번호 표시 토글 제거 — generic 화면에서 전체값을
  //   보여주지 않는다. 세무 대조는 전용 확인 시트에서 한다.
  
  // 추가 데이터
  Map<String, dynamic>? _businessHistory;
  // [R1.2] 추가 데이터 로드 실패 — '이력 없음'과 구분한다.
  //   Future.wait가 하나라도 throw하면 _businessHistory/_recentReviews가 초기값으로
  //   남는데, 그걸 그대로 그리면 조회 실패가 '근무한 적 없음'으로 둔갑한다.
  bool _loadFailed = false;
  String? _workTime;  // 🔥 근무 시간 (장기용)
  List<MonthlyReviewModel> _recentReviews = [];
  IdCardAccessRequestModel? _idCardAccess;
  // 다이얼로그가 열린 상태에서 신분증 열람 권한이 만료/철회되어도 UI에 반영되지 않는 문제.
  // 60초마다 Firestore 재조회로 만료(시간 경과)·철회(상태 변경) 모두 감지한다.
  Timer? _accessRefreshTimer;
  // [PII-B4-R1] 신분증 Signed URL 캐시 제거 — 다이얼로그가 원본을 들고
  //   있지 않는다. 확인 시트가 열릴 때만 발급받아 그 안에서만 쓴다.
  // 세무 identity 확인 상태 (사업장 × 근로자 × 현재 값)
  TaxIdentityReview? _taxReview;
  bool _taxReviewLoading = false;
  /// [R6 J14] 확인 상태를 못 읽은 이유(종류) — null 이면 실패 아님. 실패를 '확인 전'과 같은 null 로 두지 않는다.
  ApiError? _taxReviewError;
  // [V3 BANKBOOK-SECURE-ACCESS] 통장사본 Signed URL 상태 (1시간 만료, 매 열람 시 재발급)
  bool _bankbookLoading = false;
  // '급여 정보' 현재 계좌 — 목적별 reader 결과(null = 아직 안 읽음).
  //   목적 미지정 batch 의 widget.user 계좌 필드는 더 이상 쓰지 않는다(H11 뒤 비어 있다).
  WorkerPayrollAccountResult? _payrollAccount;
  bool _payrollAccountLoading = false;
  // [R1.2] 지원자 서류 검토 상태 — 서버가 계산한 값을 그대로 담는다.
  ApplicantDocumentReview? _docReview;
  bool _docReviewLoading = false;
  // [ADMIN-DOC-REVIEW-UX] 조회 실패(모름) — 아직 안 읽은 것과 구분한다.
  bool _docReviewFailed = false;

  /// [impl_27b · L48 같은 꼴] 서류 검토 상태 읽기 차례 — 늦게 끝난 옛 판정이 새 판정을 덮지 않게(승인 열림의 근거다).
  int _docReviewGen = 0;

  // 입력은 확정 권한·서류 조회·신분 확인뿐이다.
  //   부가 조회(_auxLoading)는 확정 조건이 아니라 넣지 않는다.
  ApprovalGate _approvalGateWith(PermissionCheck permission) => approvalGateOf(
      loading: _docReviewLoading,
      failed: _docReviewFailed,
      review: _docReview,
      permission: permission);

  /// 확정 권한(서버 callableConfirmApplication 과 같은 규칙: 소유자·관리자 허용,
  ///   서브관리자는 canManageTo). 네 상태 — 모름·오류를 허용으로 접지 않는다.
  PermissionCheck _confirmPermission({bool listen = false}) => _targetPerm(Perm.manageTo, listen: listen);

  /// [R6 J21·J25·J23] 이 창의 실제 대상 사업장(지원서 → 넘겨받은 사업장) — 선택 사업장 대입 0.
  String? get _targetBizId => widget.application?.businessId ?? widget.businessId;

  /// 대상 사업장에서 [perm] — 네 상태(사장 목록 밖 = 모름 · 읽기 실패 = 확인 실패 · 대상 없음 = 모름).
  PermissionCheck _targetPerm(Perm perm, {bool listen = false, String? businessId}) =>
      AdminPermissions.of(context, listen: listen).check(perm, businessId ?? _targetBizId);

  ApprovalGate get _approvalGate => _approvalGateWith(_confirmPermission());

  /// [impl_58] 리뷰 작성·확인 권한 — rules monthly_reviews(ADMIN_TO_USER create · get)와 같은 축:
  ///   소유자·관리자 허용, 서브관리자는 canManageWorkers. 네 상태 — 모름·오류를 허용으로 접지 않는다.
  PermissionCheck _reviewPermission({bool listen = false}) =>
      _targetPerm(Perm.manageWorkers, listen: listen, businessId: widget.businessId ?? '');

  static const String _noReviewPermissionText = '리뷰: 근무자 관리 권한 필요';
  bool? _hasAttendance;  // 출퇴근 기록 여부 (null=로딩중·확인 실패, true=있음, false=없음)
  /// [R6 J15] 출근 기록 확인 실패 — 확정취소를 보류하고 그 자리에서 다시 확인한다(실패를 '기록 없음'으로 접지 않는다).
  bool _attendanceCheckFailed = false;
  bool _attendanceRechecking = false;

  void _applyAttendanceCheck(ApiResult<bool> r) {
    switch (r) {
      case ApiOk<bool>(:final value):
        _hasAttendance = value;
        _attendanceCheckFailed = false;
      case ApiFailure<bool>():
        _hasAttendance = null;
        _attendanceCheckFailed = true;
    }
  }

  /// [R6 J15] 확인 실패 뒤 국소 재조회 — 성공 false 가 오면 그때 확정취소가 열린다.
  Future<void> _recheckAttendance() async {
    final app = widget.application;
    if (app == null || _attendanceRechecking) return;
    setState(() => _attendanceRechecking = true);
    final r = await _firestoreService.hasAttendanceRecord(app.id, businessId: app.businessId);
    if (!mounted) return;
    setState(() {
      _attendanceRechecking = false;
      _applyAttendanceCheck(r);
    });
    if (_attendanceCheckFailed) ToastHelper.showWarning(_attendanceCheckFailedText);
  }

  static const String _attendanceCheckFailedText = '출근 기록을 확인하지 못했어요. 잠시 뒤 다시 확인해 주세요';
  bool? _hasWrittenReview;     // 리뷰 작성 여부 (null=미확인)
  EmploymentContractModel? _contract;
  /// [R6 J14] 계약서 조회 실패 — '계약서가 없습니다'(작성하기 CTA)와 구분한다. 실패면 그 칸만 확인 불가 · 다시 시도.
  bool _contractReadFailed = false;

  @override
  void initState() {
    super.initState();
    // addPostFrameCallback으로 첫 프레임 이후 로드
    // Firestore 캐시 히트 시 _loadAdditionalData()가 첫 프레임 전에 완료되어
    // _isLoading=false 상태로 빈 프로필이 1~2프레임 노출되는 플래시 방지
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadAdditionalData();
    });
  }

  Future<void> _loadAdditionalData() async {
    // [INVITE-PREACCEPT] 서류 검토 상태는 **다른 부가 정보와 무관하게** 먼저
    //   시작한다. 예전에는 아래 Future.wait 가 끝난 뒤에만 불렀다 — 근무 이력
    //   같은 무관한 조회 하나가 실패하면 서류 검토 영역이 아예 로드되지 않아,
    //   관리자가 초대받은 사람의 서류에 닿을 수 없었다. 판정은 서버가 한다.
    if (!widget.isConfirmed) {
      unawaited(_loadApplicantDocumentReview());
    }
    // [r4c · PP-R4B-ACCOUNT-READ] 상세를 여는 것과 현재 계좌를 요청하는 것을 나눈다 —
    //   계좌는 '급여계좌 보기'를 눌렀을 때만 목적별 reader 로 요청한다(자동 조회 0).

    try {
      final userProvider = context.read<UserProvider>();
      final currentUserId = userProvider.currentUser?.uid ?? '';
      final businessId = widget.businessId ?? widget.toItem?.to.businessId;
      final app = widget.application;

      final results = await Future.wait([
        // 0: 우리 사업장 이력
        businessId != null
            ? _firestoreService.getBusinessWorkHistory(
                businessId: businessId,
                userId: widget.user.uid,
                // [R1.2.1] 검토 단계 조회는 purpose-scoped — 서버가 canManageTo를 재검증한다.
                // [HISTORY-CLOSEOUT.30] 확정자 화면은 purpose 없이 불러 서버(R7-P1-2.3 목적 필수)가
                //   invalid-argument 로 거절했다 → '이력 없음'으로 보였다. 확정자를 다루는 일은 서버 허용
                //   목록의 workerOperation(canManageWorkers)이다. 권한은 서버가 그대로 판정한다.
                purpose: widget.isConfirmed
                    ? FirestoreService.purposeWorkerOperation
                    : FirestoreService.purposeApplicantReview)
            : Future.value(null),

        // 1: 최근 리뷰 (monthly_reviews 컬렉션) — CF 경유 (callableGetReviewsForUser)
        MonthlyReviewService().getPublishedReviewsForUser(targetUserId: widget.user.uid, limit: 5),

        // 2: 신분증 열람 권한 (확정자만)
        widget.isConfirmed
            ? _firestoreService
                .checkIdCardAccess(requesterId: currentUserId, targetUserId: widget.user.uid)
                .then<IdCardAccessRequestModel?>((v) => v, onError: (Object e) { // err-ok: J14 화면에 그리지 않는 값(열람 갱신 타이머 시작 여부)만 모름 — 원본 열람은 누를 때 서버가 판정 · 다른 섹션 보존
                debugPrint('⚠️ 신분증 열람 상태 확인 실패: $e');
                return null;
              })
            : Future.value(null),

        // 3: 출퇴근 기록 여부 (확정자 전체 — 장기/단기 공통)
        //    장기: 고정근무 관리 버튼 전환 조건에 사용
        //    단기: 확정취소 버튼 비활성화 조건에 사용
        (app != null && widget.isConfirmed)
            ? _firestoreService.hasAttendanceRecord(app.id, businessId: app.businessId)
            : Future<ApiResult<bool>>.value(const ApiResult.ok(false)),

        // 4: 근무 시간 (toItem 없을 때)
        (app != null && widget.toItem == null)
            ? _fetchWorkTime(app)
            : Future.value(null),

        // 5: 리뷰 작성 여부 (확정자 + businessId 있을 때)
        //    [impl_58] 권한 없는 서브관리자는 rules 가 읽기를 막아 '미작성'으로 보였다 — 확인된 거부면 읽지 않는다.
        (widget.isConfirmed && app != null && widget.businessId != null &&
                _reviewPermission() != PermissionCheck.denied)
            ? _checkReviewWritten(app)
            : Future.value(null),

        // 6: 계약서 (확정자 + application 있을 때) — 관리자 컨텍스트이므로 businessId 전달
        (widget.isConfirmed && app != null)
            ? _readContract(app)
            : Future.value(null),

        // 7: [PII-B4-R1] 신분증 Signed URL 선제 발급 제거.
        //    다이얼로그를 여는 것은 원본을 볼 이유가 아니다.
        Future<String?>.value(null),
      ]);

      // [R1.2] 확정 전 지원자의 서류 검토 로드는 위(함수 첫머리)로 옮겼다.

      _businessHistory = results[0] as Map<String, dynamic>?;
      _recentReviews = (results[1] as List).whereType<MonthlyReviewModel>().toList();
      _idCardAccess = results[2] as IdCardAccessRequestModel?;
      _applyAttendanceCheck(results[3] as ApiResult<bool>);
      _workTime = results[4] as String?;
      _hasWrittenReview = results[5] as bool?;
      _contract = results[6] as EmploymentContractModel?;

      // Future.wait 완료 후 mounted 체크
      //   dispose 중 Future.wait가 완료되면 타이머가 생성되어 _WorkerDetailDialogState GC 불가 → 메모리 누수
      if (!mounted) return;
      if (_idCardAccess?.isValidAccess == true) _startAccessRefreshTimer();
      // 다이얼로그를 여는 것만으로 원본을 요청하지 않는다.
      //   확인 상태만 읽는다 — 이미지는 관리자가 누를 때 발급된다.
      if (widget.isConfirmed) unawaited(_loadTaxIdentityReview());

      if (mounted) setState(() => _auxLoading = false);
    } catch (e) {
      debugPrint('❌ 추가 데이터 로드 실패: $e');
      if (mounted) {
        setState(() {
          _auxLoading = false;
          _loadFailed = true;
        });
        ToastHelper.showError('데이터를 불러오는데 실패했습니다.');
      }
    }
  }

  // ── [R1.2] 지원자 서류 검토 핸들러 ──────────────────────────────────────

  Future<void> _loadApplicantDocumentReview() async {
    final app = widget.application;
    final bizId = app?.businessId ?? widget.businessId;
    if (app == null || bizId == null || bizId.isEmpty) {
      // 읽을 수 없다 — 승인 가능 여부를 모른다.
      if (mounted) setState(() => _docReviewFailed = true);
      return;
    }
    final gen = ++_docReviewGen;
    if (mounted) {
      setState(() {
        _docReviewLoading = true;
        _docReviewFailed = false;
      });
    }
    try {
      final r = await ApplicantDocumentReviewService.instance
          .load(applicationId: app.id, businessId: bizId);
      if (!mounted || gen != _docReviewGen) return;
      setState(() {
        _docReview = r;
        _docReviewLoading = false;
      });
    } catch (e) {
      debugPrint('[R1.2] 서류 검토 상태 로드 실패: $e');
      if (!mounted || gen != _docReviewGen) return;
      // 실패를 '서류 없음'으로 바꾸지 않는다 — null로 두고 화면이 그렇게 말한다.
      // [ADMIN-DOC-REVIEW-UX] 이전 성공값도 버린다 — 낡은 판정으로 승인을 열지 않는다.
      setState(() {
        _docReview = null;
        _docReviewLoading = false;
        _docReviewFailed = true;
      });
    }
  }

  Future<void> _viewApplicantDocument({required bool isId}) async {
    final app = widget.application;
    final bizId = app?.businessId ?? widget.businessId;
    final r = _docReview;
    if (app == null || bizId == null || r == null) return;
    final url = await ApplicantDocumentReviewService.instance.documentUrl(
      applicationId: app.id,
      businessId: bizId,
      targetUid: r.workerUid,
      documentType: isId ? 'ID' : 'BANKBOOK',
    );
    if (url == null || !mounted) return;
    await ImageHelper.showFullScreenViewer(
      context,
      imageUrl: url,
      title: isId ? '신분증' : '통장사본',
      // [DOC-S1A] 신분증·통장사본 원본은 관리자 기기 disk 에 남기지 않는다.
      //   Signed URL 은 1시간이면 만료되는데 CachedNetworkImage 가 이미지를
      //   영구 캐시에 써 두면 만료 뒤에도 파일이 남는다. _viewBankbook 과
      //   세무 대조 시트는 이미 같은 계약을 지키고 있었다.
      noCache: true,
    );
  }

  Future<void> _reviewApplicantDocument(
      {required bool isId, required bool ok}) async {
    final app = widget.application;
    final bizId = app?.businessId ?? widget.businessId;
    final r = _docReview;
    if (app == null || bizId == null || r == null) return;
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: isId ? '신분증 확인 완료' : '계좌·통장 확인 완료',
      message: isId
          ? '등록된 신분증을 확인했습니다.\n'
              '이것은 서류 확인 기록이며 정부기관 진위 확인이 아닙니다.'
          : '등록된 급여계좌와 통장사본을 확인했습니다.\n'
              '확인한 계좌가 급여 지급에 그대로 사용됩니다.',
      confirmText: '확인 완료',
      cancelText: '취소',
    );
    if (confirmed != true || !mounted) return;
    final done = await ApplicantDocumentReviewService.instance.review(
      applicationId: app.id,
      businessId: bizId,
      targetUid: r.workerUid,
      documentType: isId ? 'ID' : 'BANKBOOK',
      decision: 'REVIEWED_OK',
      expectedVersion: isId ? r.idVersion : r.bankbookVersion,
      expectedAccountVersion: isId ? null : r.accountVersion,
    );
    if (!mounted) return;
    if (done) ToastHelper.showSuccess('확인 완료로 기록했습니다.');
    await _loadApplicantDocumentReview();
  }

  Future<void> _requestApplicantCorrection({required bool isId}) async {
    final app = widget.application;
    final bizId = app?.businessId ?? widget.businessId;
    final r = _docReview;
    if (app == null || bizId == null || r == null) return;
    const reasons = <String, String>{
      'BLURRY': '이미지가 흐려요',
      'UNREADABLE': '정보를 확인할 수 없어요',
      'MISMATCH': '등록정보와 달라요',
      'WRONG_DOCUMENT': '다른 서류가 등록되어 있어요',
      'OTHER': '기타',
    };
    // [UI-3] 320dp·글자 1.3 에서 시트가 81px 넘쳐 마지막 사유(`다른 서류…`·`기타`)가
    //   잘렸다(기기 실측). 높이를 내용에 맞춰 키우고 넘치면 스크롤한다. 사유를 누르면
    //   바로 요청이 가므로 맨 아래에 `취소` 를 둔다.
    final picked = await DialogHelper.showSheet<String>(
      context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
         child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                isId ? '신분증 재등록 요청' : '통장사본 재등록 요청',
                style: ResponsiveHelper.subtitleStyle(ctx)
                    .copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                '지원은 그대로 유지됩니다. 근로자에게 다시 등록해달라고 알립니다.',
                style: ResponsiveHelper.smallStyle(ctx, color: AppColors.grey600),
              ),
            ),
            ...reasons.entries.map((e) => ListTile(
                  title: Text(e.value, style: ResponsiveHelper.bodyStyle(ctx)),
                  onTap: () => Navigator.pop(ctx, e.key),
                )),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text('취소',
                      style: ResponsiveHelper.bodyStyle(ctx,
                          color: AppColors.textSecondary)),
                ),
              ),
            ),
          ],
         ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final done = await ApplicantDocumentReviewService.instance.requestCorrection(
      applicationId: app.id,
      businessId: bizId,
      targetUid: r.workerUid,
      documentType: isId ? 'ID' : 'BANKBOOK',
      reasonCode: picked,
    );
    if (!mounted) return;
    if (done) ToastHelper.showSuccess('재등록을 요청했습니다.');
    await _loadApplicantDocumentReview();
  }

  // [PII-B4-R1] _loadIdCardSignedUrl 제거 — 다이얼로그가 원본을 들고
  //   있지 않는다. 확인 시트가 열릴 때만 발급받는다.

  /// '급여계좌 보기'(또는 다시 불러오기)를 눌렀을 때만 확정 관계의
  ///   현재 급여계좌를 목적별 reader 로 읽는다. 급여 권한이 없으면 부르지 않는다(섹션 자체가 숨는다).
  ///   지원서가 없는 호출처는 관계를 특정할 수 없으므로 서버를 부르지 않고 그 사실을 보인다.
  ///   이미 받은 계좌를 화면에서 회수하거나 자동으로 닫지는 않는다(약속 0).
  Future<void> _loadPayrollAccount() async {
    if (_payrollAccountLoading) return;
    if (_targetPerm(Perm.manageWage) != PermissionCheck.allowed) return; // [R6 J21] 대상 사업장 급여 권한
    final app = widget.application;
    final bizId = app?.businessId;
    if (app == null || app.id.isEmpty || bizId == null || bizId.isEmpty) {
      setState(() => _payrollAccount = WorkerPayrollAccountResult.noRelation);
      return;
    }
    setState(() => _payrollAccountLoading = true);
    final r = await WorkerPayrollAccountService()
        .fetch(businessId: bizId, applicationId: app.id);
    if (!mounted) return;
    setState(() {
      _payrollAccount = r;
      _payrollAccountLoading = false;
    });
  }

  /// [V3 BANKBOOK-SECURE-ACCESS] 통장사본 열람
  /// - 매 호출 시 CF callableGetBankbookSignedUrl로 1시간 Signed URL 발급
  /// - 캐싱 없음 (보안 목적) — 신분증과 달리 URL을 상태 변수에 저장하지 않는다
  Future<void> _viewBankbook() async {
    final appId = widget.application?.id;
    if (appId == null || appId.isEmpty) {
      ToastHelper.showError('지원서 정보가 없습니다.');
      return;
    }
    // [CROSS-DOMAIN-R5.2A] 대상 사업장을 명시한다 — 서버가 그 사업장 기준으로
    //   먼저 인가하고, 지원서는 그 뒤에 읽는다.
    final bizId = widget.application?.businessId;
    if (bizId == null || bizId.isEmpty) {
      ToastHelper.showError('사업장 정보가 없습니다.');
      return;
    }
    if (!mounted) return;
    setState(() => _bankbookLoading = true);
    try {
      final result = await AlfitApi.instance.wage
          .getBankbookSignedUrl({'applicationId': appId, 'businessId': bizId});
      if (!mounted) return;
      final signedUrl = result['signedUrl'] as String?;
      if (signedUrl == null || signedUrl.isEmpty) {
        ToastHelper.showError('통장사본 URL을 가져오지 못했습니다.');
        return;
      }
      await ImageHelper.showFullScreenViewer(
        context,
        imageUrl: signedUrl,
        title: '통장사본',
        noCache: true, // [BANKBOOK-SEC] Signed URL — disk cache 금지
      );
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      // [CONSENT-R4b] 열람 기간으로 닫힌 경우는 권한 없음과 다른 문장(계좌 칸과 같은 문장).
      final details = e.details;
      final windowClosed = details is Map && details['code'] == ApiReason.bankWindowClosed;
      final closedKind = windowClosed ? details['closedKind'] as String? : null;
      final msg = windowClosed ? '통장사본: ${bankWindowClosedText(closedKind)}' : switch (e.code) {
        ApiCode.permissionDenied => '열람 권한이 없습니다.',
        ApiCode.notFound => '통장사본 파일을 찾을 수 없습니다.',
        ApiCode.failedPrecondition => e.message ?? '열람 조건을 충족하지 않습니다.',
        _ => '통장사본 열람에 실패했습니다: ${e.message}',
      };
      ToastHelper.showError(msg);
    } catch (e) {
      if (!mounted) return;
      ToastHelper.showError('통장사본 열람에 실패했습니다.');
      debugPrint('⚠️ [BANKBOOK] _viewBankbook error: $e');
    } finally {
      if (mounted) setState(() => _bankbookLoading = false);
    }
  }

  void _startAccessRefreshTimer() {
    _accessRefreshTimer?.cancel();
    _accessRefreshTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      if (!mounted) return;
      final currentUserId = context.read<UserProvider>().currentUser?.uid ?? '';
      final IdCardAccessRequestModel? updated;
      try {
        updated = await _firestoreService.checkIdCardAccess(
          requesterId: currentUserId,
          targetUserId: widget.user.uid,
        );
      } catch (e) { // err-ok: J14 주기 확인 한 번 실패 — 직전 값 유지 · 다음 주기에 다시 확인(만료·철회를 '요청 없음'으로 접지 않음)
        debugPrint('⚠️ 신분증 열람 상태 주기 확인 실패: $e');
        return;
      }
      if (!mounted) return;
      setState(() => _idCardAccess = updated);
      if (updated?.isValidAccess != true) _accessRefreshTimer?.cancel();
    });
  }

  @override
  void dispose() {
    _accessRefreshTimer?.cancel();
    super.dispose();
  }

  Future<String?> _fetchWorkTime(ApplicationModel app) async {
    if (app.startTime.isNotEmpty && app.endTime.isNotEmpty) {
      return '${app.startTime} ~ ${app.endTime}';
    }
    final to = await _firestoreService.getTOByApplication(app);
    if (to == null) return null;
    final workDetails = await _firestoreService.getWorkDetails(to.id);
    final matched = workDetails
        .where((w) => w.workType == app.selectedWorkType)
        .firstOrNull;
    if (matched == null) return null;
    return '${matched.startTime} ~ ${matched.endTime}';
  }

  /// [R6 J14] null = 미확인(못 읽음) — 예전엔 읽기 실패도 false('미작성')였다.
  Future<bool?> _checkReviewWritten(ApplicationModel app) async {
    final now = AppClock.now();
    int reviewYear;
    int reviewMonth;
    if (app.isLongTermApplication) {
      if (now.month == 1) {
        reviewYear = now.year - 1;
        reviewMonth = 12;
      } else {
        reviewYear = now.year;
        reviewMonth = now.day < 5 ? now.month - 1 : now.month;
      }
    } else {
      reviewYear = app.workDate.year;
      reviewMonth = app.workDate.month;
    }
    final reviewKey = MonthlyReviewModel.generateKeyForUser(
      businessId: widget.businessId!,
      targetUserId: widget.user.uid,
      year: reviewYear,
      month: reviewMonth,
    );
    final existing = await MonthlyReviewService().loadReviewById(reviewKey);
    return existing.when(ok: (r) => r != null, failure: (e) {
      debugPrint('⚠️ 리뷰 작성 여부 확인 실패: $e');
      return null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isPending = widget.application?.status == AppStatus.pending;

   return Dialog(
      backgroundColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
      ),
      insetPadding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: AppDialogSize.insetV,
      ),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * AppDialogSize.maxHeightRatio,
        ),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: AppColors.shadow15, // [R6-B J38] 그림자 검정 0.15 = 토큰
              blurRadius: 20,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 헤더
            _buildHeader(context, theme),
            
            // 내용
            Flexible(
              child: (_auxLoading || _isLoading)
                  // [INVITE-PREACCEPT] 확정 전 지원자는 **서류 확인을 먼저** 보여준다.
                  //   서류 검토 상태는 부가 정보와 따로 로드되는데, 로딩 화면이
                  //   그것까지 가리면 근무 이력 같은 느린 조회 하나 때문에
                  //   관리자가 서류에 닿지 못한다. 로딩이 끝난 뒤 배치는 그대로다.
                  ? (widget.isConfirmed
                      ? const LoadingWidget()
                      : SingleChildScrollView(
                          padding: ResponsiveHelper.cardPadding(context),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildApplicantDocumentReviewSection(context),
                              const SizedBox(
                                  height: 80, child: LoadingWidget()),
                            ],
                          ),
                        ))
                  : SingleChildScrollView(
                      padding: ResponsiveHelper.cardPadding(context),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildBasicInfo(context),
                          SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                          if (widget.isConfirmed) ...[
                            _buildPaymentInfo(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildContractStatusSection(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildIdCardSection(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildWorkStats(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildBusinessHistory(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildRecentReviews(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildSelfIntro(context),
                          ] else ...[
                            // [DOCUMENT-VERIFICATION-INTEGRITY-R1.2]
                            //   확정 전에 서류를 한 화면에서 확인한다.
                            //   확정 뒤에 처음 보면 "확정 → 서류 불량 →
                            //   확정취소"가 정상 경로가 되어 버린다.
                            _buildApplicantDocumentReviewSection(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildWorkStats(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildBusinessHistory(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildSelfIntro(context),
                            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                            _buildRecentReviews(context),
                          ],
                        ],
                      ),
                    ),
            ),
            
            // 하단 버튼
            _buildBottomButtons(context, isPending),
          ],
        ),
      ),
    );
  }

}
/// 세무 identity 대조 시트.
///
///   여기서 하는 판단은 하나다 — 소득신고에 쓸 등록 정보가 지금 제출된
///   신분증과 맞는가. 확정·공고·급여는 이 자리에 오지 않는다.
///
///   사람이 두 값을 비교했다는 기록이지 정부기관의 진위 인증이 아니다.
class _TaxIdentityReviewSheet extends StatelessWidget {
  const _TaxIdentityReviewSheet({
    required this.review,
    required this.imageUrl,
    required this.businessId,
    required this.targetUid,
  });

  final String businessId;
  final String targetUid;

  final TaxIdentityReview review;
  final String imageUrl;

  @override
  Widget build(BuildContext context) {
    final rows = <({String label, String value})>[
      (label: '등록 성명', value: review.officialName ?? '-'),
      if ((review.koreanName ?? '').isNotEmpty)
        (label: '한국 이름', value: review.koreanName!),
      (
        label: '생년월일',
        value: review.birthDate != null
            ? FormatHelper.formatDateDot(review.birthDate!)
            : '-'
      ),
    ];

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('신분증 정보 확인',
                style: ResponsiveHelper.subtitleStyle(context)
                    .copyWith(fontWeight: FontWeight.bold)),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Text('등록 정보가 신분증과 같은지 확인해 주세요.',
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.grey500)),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
              decoration: BoxDecoration(
                color: AppColors.grey50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.grey200),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final r in rows) ...[
                    Row(
                      children: [
                        SizedBox(
                          width: ResponsiveHelper.spacing(context, 72),
                          child: Text(r.label,
                              style: ResponsiveHelper.tinyStyle(context,
                                  color: AppColors.grey500)),
                        ),
                        Expanded(
                          child: Text(r.value,
                              style: ResponsiveHelper.smallStyle(context,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                    if (r != rows.last)
                      SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                  ],
                ],
              ),
            ),
            // 신고용 번호는 여기서만, 누를 때만 열린다.
            if (review.hasTaxIdentity) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 10)),
              _TaxIdentifierReveal(
                businessId: businessId,
                targetUid: targetUid,
                idDocumentVersion: review.idDocumentVersion,
                fingerprint: review.taxIdentityFingerprint,
                isForeign:
                    review.taxIdentifierType == 'FOREIGN_REGISTRATION_NUMBER',
              ),
            ],
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.38),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: InteractiveViewer(
                  // 신분증은 disk cache 금지 — memory-only 렌더링.
                  child: Image.network(imageUrl, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                            height: 160,
                            alignment: Alignment.center,
                            color: AppColors.grey100,
                            child: Text('이미지를 불러오지 못했습니다',
                                style: ResponsiveHelper.smallStyle(context,
                                    color: AppColors.grey500)),
                          )),
                ),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () =>
                        Navigator.pop(context, 'REUPLOAD_REQUIRED'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      side: const BorderSide(color: AppColors.border),
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 13)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('정보 수정 요청'),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                Expanded(
                  flex: 2,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(context, 'REVIEWED_OK'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brand,
                      foregroundColor: AppColors.textOnDark,
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 13)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('확인 완료'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════
// 신고용 식별번호 — 누를 때만 열린다
//
//   조회 응답에는 번호가 실리지 않는다. 관리자가 신분증과 대조하겠다고
//   누른 그 순간에만 서버가 복호화해서 내려주고, 화면은 메모리로만
//   들고 있는다. 저장·복사·로그를 남기지 않는다.
// ══════════════════════════════════════════════════════════════
class _TaxIdentifierReveal extends StatefulWidget {
  const _TaxIdentifierReveal({
    required this.businessId,
    required this.targetUid,
    required this.idDocumentVersion,
    required this.fingerprint,
    required this.isForeign,
  });

  final String businessId;
  final String targetUid;
  final int idDocumentVersion;
  final String fingerprint;
  final bool isForeign;

  @override
  State<_TaxIdentifierReveal> createState() => _TaxIdentifierRevealState();
}

class _TaxIdentifierRevealState extends State<_TaxIdentifierReveal> {
  String? _value;
  bool _loading = false;

  String get _label => widget.isForeign ? '외국인등록번호' : '주민등록번호';

  Future<void> _reveal() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final v = await TaxIdentityReviewService.fullIdentifier(
        businessId: widget.businessId,
        targetUid: widget.targetUid,
        expectedIdDocumentVersion: widget.idDocumentVersion,
        expectedTaxIdentityFingerprint: widget.fingerprint,
      );
      if (!mounted) return;
      setState(() => _value = v);
    } catch (e) {
      // 번호는 로그에 남기지 않는다 — 실패 종류만 남긴다.
      debugPrint('❌ 세무 식별번호 열람 실패: ${e.runtimeType}');
      if (!mounted) return;
      ToastHelper.showError(
          e is FirebaseFunctionsException && e.code == ApiCode.aborted
              ? (e.message ?? '등록 정보가 변경되었습니다. 다시 확인해주세요.')
              : '세무정보를 열지 못했습니다');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_value != null) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
        decoration: BoxDecoration(
          color: AppColors.grey50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.grey200),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_label,
                style: ResponsiveHelper.tinyStyle(context,
                    color: AppColors.grey500)),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            // 선택·복사를 열지 않는다 — 대조에 필요한 것은 보는 것뿐이다.
            Text(_value!,
                style: ResponsiveHelper.bodyStyle(context)
                    .copyWith(fontWeight: FontWeight.w700, letterSpacing: 1)),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Text('이 값은 저장되지 않으며 화면을 닫으면 사라집니다.',
                style: ResponsiveHelper.tinyStyle(context,
                    color: AppColors.grey400)),
          ],
        ),
      );
    }
    return OutlinedButton.icon(
      onPressed: _loading ? null : _reveal,
      icon: _loading
          ? const SizedBox(
              width: 14, height: 14,
              child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.visibility_outlined, size: 16),
      label: Text(_loading ? '여는 중…' : '$_label 확인'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(double.infinity, 40),
        foregroundColor: AppColors.brand,
      ),
    );
  }
}
