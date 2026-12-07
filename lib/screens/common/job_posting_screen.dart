import '../../utils/server_reject_codes.dart' show actionErrorMessage, adminActionErrorMessage;
import 'dart:math' show max;
import 'job_posting_reads.dart';
import '../../services/to_lookup.dart'; // [bundle7] 공고 단건 — 권한 거절 / 일시 실패 구분

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../api/alfit_api.dart';
import '../../providers/user_provider.dart';

// Models
import '../../models/core/business_model.dart';
import '../../models/core/to_model.dart';
import '../../models/core/work_detail_model.dart';
import '../../models/core/business_work_type_model.dart';
import '../../models/core/insurance_rate_model.dart';
import '../../models/core/deduction_policy.dart';
// TaxDeductionBadge 임포트 제거 — 업무카드에서 인라인 텍스트로 대체;

// Services
import '../../services/firestore_service.dart';
import '../../services/auth/restriction_policy.dart';
import '../../services/tax_identity_service.dart';
import '../../services/work_type_guide_resolver.dart';

// Models (slot, application)
import '../../models/core/slot_model.dart';
import '../../models/core/application_model.dart';
import '../../presentation/presentation.dart' show DeadlineText, StatusPresentation, StatusPresentations, StatusAudience;

// Utils
import '../../utils/attendance_policy_disclosure.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/perf_log.dart';
import '../../utils/format_helper.dart';
import '../../utils/toast_helper.dart';
import '../../utils/image_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/action_guard.dart';

// Widgets
import '../../widgets/common/attendance_rule_guide_view.dart';
import '../../widgets/common/common_widgets.dart';
import '../../utils/text_layout.dart';
import '../../utils/worker_reject_messages.dart';
import '../../utils/expected_daily_wage.dart';
import '../../widgets/common/loading_widget.dart';
import '../../widgets/common/keep_words_text.dart';
// WorkTypeIcon import removed — 업무카드 placeholder 아이콘 제거 (spec 요구)
import '../../widgets/maps/kakao_map_widget.dart';
import '../../widgets/common/defer_until_on_screen.dart';
import '../../widgets/maps/full_map_dialog.dart';
import '../../widgets/dialogs/apply/application_relation.dart';
import '../../widgets/dialogs/apply/commitment_conflict.dart';
import '../../widgets/dialogs/apply/multi_apply_confirm_sheet.dart';
import '../../widgets/dialogs/apply/longterm_apply_sheet.dart';
import '../../widgets/dialogs/apply/apply_summary_section.dart';
import '../../widgets/dialogs/apply/document_access_consent.dart';
import '../../theme/app_colors.dart';
import '../../theme/concept_tokens.dart';
import '../user/apply_prerequisites_screen.dart';
import 'document_management_screen.dart';
// ── 내 지원 진입 전용 ─────────────────────────────────────────────────────────
import 'package:cloud_functions/cloud_functions.dart';
import '../../models/core/employment_contract_model.dart';
import '../contract/contract_sign_screen.dart';
// [CROSS-DOMAIN-R5.3D] 통합 초대 상세 — promise / context / acceptability 분리
import '../../models/ui/invitation_projection.dart';
import '../../models/ui/work_capacity_reading.dart';
import '../../widgets/user/invitation_promise_card.dart';
import '../../time/time.dart';

part 'job_posting_header.dart';
part 'job_posting_work.dart';
part 'job_posting_info.dart';
part 'job_posting_apply.dart';
part 'job_posting_my_application.dart';

enum TODetailMode {
  applicant,
  adminPreview,
}

class JobPostingScreen extends StatefulWidget {
  final String? toId;
  final TOModel? to;
  final List<WorkDetailModel>? workDetails;
  final BusinessModel? business;
  final TODetailMode mode;
  final DateTime? slotDate;
  final int? slotTotalRequired;
  final int? slotConfirmedCount;
  final int? slotPendingCount;
  final Map<String, Map<String, int>>? workDetailStats;

  /// 내 지원 화면에서 진입할 때 전달. null이면 일자리 찾기 진입(기존 동작).
  final ApplicationModel? myApplication;

  /// [R7-P2-2 후속 P22-D] 재조회 경계. production 은 null.
  final JobPostingReads? reads;

  /// CONTRACT_PENDING 상태의 계약서 정보. myApplication과 함께 사용.
  final EmploymentContractModel? myContract;

  const JobPostingScreen({
    super.key,
    this.toId,
    this.to,
    this.workDetails,
    this.business,
    this.mode = TODetailMode.applicant,
    this.slotDate,
    this.slotTotalRequired,
    this.slotConfirmedCount,
    this.slotPendingCount,
    this.workDetailStats,
    this.myApplication,
    this.reads,
    this.myContract,
  }) : assert(toId != null || to != null || myApplication != null,
            // [R5.3D] 공고를 특정할 수 없어도 초대 자체는 열 수 있어야 한다 —
            //   약속은 Application에 있고, 공고는 설명일 뿐이다.
            'toId / to / myApplication 중 하나는 필수입니다');

  @override
  State<JobPostingScreen> createState() => _JobPostingScreenState();
}

class _JobPostingScreenState extends State<JobPostingScreen> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  final FirestoreService _firestoreService = FirestoreService();
  late final JobPostingReads _reads =
      widget.reads ?? JobPostingReads.of(_firestoreService);
  UserProvider? _userProvider;

  bool _isLoading = true;

  /// seed(목록이 넘긴 공고)로 화면을 먼저 그렸고, 슬롯·내 지원·업무 안내가 아직 확정되지 않았다.
  ///   이 동안 날짜·업무·내 지원 일정 영역은 자리표시이고 지원 버튼은 비활성이다(판정 근거는 여전히 재조회 값).
  bool _detailsPending = false;
  TOModel? _to;
  BusinessModel? _business;
  /// [R6 J14] 사업장 문서를 못 읽은 이유 — null 이면 실패 아님. 실패를 '사업장 정보 없음'과 같은 null 로 두지 않고
  ///   사업장 칸(위치·편의·근태 기준) 자리에 '확인 불가 · 다시 시도'를 보인다(공고 본문·지원 버튼은 그대로).
  ApiError? _businessError;
  List<WorkDetailModel> _workDetails = [];
  /// [WORKTYPE-IDENTITY] 업무 안내 원천(비활성 포함). 근무와의 연결은 WorkTypeGuideResolver 만 정한다.
  WorkTypeCatalog _workTypeCatalog = WorkTypeCatalog.empty;

  SlotModel? _slot;
  List<SlotModel> _allSlots = [];

  /// [POSTING-V2-03C.1] 근무일 목록을 **완전하게** 확보하지 못했다.
  ///
  /// 501+ 근무일이라 잘린 목록만 받은 경우다. `_allSlots`를 비우는 것만으로는
  /// "근무일이 실제로 0개"인 상태와 구분되지 않아 '선택 가능한 근무 날짜가
  /// 없습니다'로 보인다 — ERROR != ZERO 위반이다. 별도 상태로 갈라 놓는다.
  bool _slotLoadError = false;

  /// 공고를 못 읽었다(≠ 없다).
  /// 이 구분이 없으면 네트워크 실패가 '공고를 찾을 수 없습니다'로 보인다.
  bool _loadFailed = false;

  /// 못 읽은 이유가 **권한 거절**이다([_loadFailed] 도 true).
  ///   '네트워크 확인 · 다시 시도' 를 약속하지 않고 사실만 말한다(영구 숨김·삭제라고 단정하지 않는다).
  bool _loadDenied = false;

  /// 공고 한 건 — 못 읽은 이유까지. 예전 모양만 준 읽기 경계는 '못 읽음 = 일시 실패'.
  Future<TOLookup> _lookupTO(String toId) {
    final f = _reads.toLookup;
    if (f != null) return f(toId);
    return _reads.toOrFailure(toId).then(TOLookup.fromLegacy);
  }
  List<ApplicationModel> _myApplications = [];
  String? _applicantUid;

  String? _applyBlockReason;
  // 이용 제한일 때 읽는 안내 — 지원 준비 화면 배너(DU582c)와 같은 문장 · 버튼에는 행동 이름만 · [DU591c] 그리는 자리 = 본문 머리(판정175 §3-3 대안②).
  String? _applyBlockNotice;
  bool get _isApplyable => _applyBlockReason == null;
  bool _isApplying = false;
  int _memCacheWidth = 800;

  // ── 내 지원 진입 시 액션 상태 ──────────────────────────────────────────────
  bool _isCancellingApplication = false;
  bool _isContractSignOpening   = false;
  bool _isAcceptingInvite       = false;
  bool _isDecliningInvite       = false;

  // 갤러리
  int _galleryPage = 0;
  final PageController _galleryController = PageController();

  // 날짜 선택
  DateTime? _selectedSlotDate;

  // 업무 선택 상태
  // flex TO: 'yyyy-MM-dd' → workDetailId (날짜당 1개)
  final Map<String, String> _flexSelected = {};
  // contract TO: workDetailId Set (여러 개 선택 가능)
  final Set<String> _contractSelected = {};

  // ── Computed ──────────────────────────────────

  // 사업장 갤러리 이미지 — 대표이미지 + 추가 사업장 이미지 (업무/교통 이미지 제외)
  // 대표이미지(mainImageUrl) → 추가이미지(imageUrls) 순서로 구성
  List<String> get _galleryImages {
    final images = <String>[];
    if (_business?.mainImageUrl != null) images.add(_business!.mainImageUrl!);
    if (_business?.imageUrls != null) images.addAll(_business!.imageUrls!);
    return images;
  }

  List<WorkDetailModel> get _currentWorkDetails {
    if (!(_to?.isFlexType ?? false)) return _workDetails;
    return _currentSlot?.workDetails ?? _workDetails;
  }

  SlotModel? get _currentSlot {
    if (_selectedSlotDate == null) return _slot;
    return _allSlots.where((s) =>
      s.date.year == _selectedSlotDate!.year &&
      s.date.month == _selectedSlotDate!.month &&
      s.date.day == _selectedSlotDate!.day
    ).firstOrNull;
  }

  // ── [R7-P4.4E.7A] 지원 관계 — 판정은 공용 resolver 하나로 ────────────
  //
  //   이 화면은 `_myApplications` 를 이미 들고 있으면서도 선택 가능 여부를
  //   그것과 무관하게 정했다. 그래서 이미 지원한 업무에도 `선택` 이 보이고,
  //   누르면 선택 집합에 들어가 CTA 의 N 을 부풀렸다. 사용자는 확인 시트에
  //   들어간 뒤에야 이미 지원한 건임을 알았다.
  //
  //   확인 시트·서버와 **같은** 판정을 쓴다. 새 reader 도 새 identity 도
  //   만들지 않는다 — `_myApplications` + `ApplicationRelationResolver`.

  /// [R7-APPLICATION-LIFECYCLE.1C] 내 지원 목록을 **읽지 못했다.**
  ///
  ///   예전에는 이 읽기가 실패하면 `Future.wait` 전체가 깨져 공고 자체를
  ///   못 보여줬다. 이제 공고는 보여주고, 겹침 판정만 `unknown` 으로 둔다 —
  ///   못 읽은 것을 "겹치는 약속이 없다" 로 바꾸지 않고, 화면이 그 사실을
  ///   말한다(제출 직전 확인 시트가 서버 경유로 한 번 더 본다).
  bool _myApplicationsFailed = false;

  // ignore: prefer_void_to_null — Future<Null>.catchError 의 handler 계약이다.
  Null _onMyApplicationsFailed(Object e) {
    debugPrint('⚠️ 내 지원 목록 로드 실패: $e');
    _myApplicationsFailed = true;
    return null;
  }

  /// 이 근무에 지금 어떤 관계가 있는가. `none` 이면 신규 지원 후보다.
  WorkApplyRelation _relationFor(WorkDetailModel work, SlotModel? slot) {
    final toId = _to?.id;
    if (toId == null) return WorkApplyRelation.none;
    return ApplicationRelationResolver.resolve(
      myApplications: _myApplications,
      toId: toId,
      slotId: slot?.id,
      work: work,
    );
  }

  // ── [R7-APPLICATION-LIFECYCLE.1C] 확정 일정 겹침 — 같은 공용 owner ──────
  //
  //   `_relationFor` 는 "이 근무에 이미 내 지원이 있는가" 를 본다. 그것과
  //   **다른 사실**이 하나 더 있다: 이 근무 시간에 내가 이미 **다른** 약속을
  //   갖고 있으면 서버가 지원을 거부한다. 이 화면은 그 사실을 보지 않아서
  //   겹치는 업무에도 `선택` 을 그리고 CTA 의 N 에 셌다.
  //
  //   두 사실을 한 enum 으로 합치지 않는다 — 이유가 다르면 문구도 다르다.
  //   판정은 `CommitmentConflictResolver` 한 곳이고 입력은 이미 읽은
  //   `_myApplications` 다(새 쿼리 0).
  //
  //   flex 만 이 자리에서 막는다. 장기·계약형은 **희망 시작일을 아직 고르지
  //   않았다** — 시작일마다 겹침이 달라지므로 여기서 막으면 더 늦은 시작일로
  //   지원할 수 있는 사람을 막는다. 그 판정은 날짜를 고르는 자리
  //   (`LongtermApplySheet._isSelectable`)가 이미 한다.
  CommitmentConflictDecision _commitmentConflictFor(
      WorkDetailModel work, SlotModel? slot) {
    if (!(_to?.isFlexType ?? false)) return CommitmentConflictDecision.none;
    final date = slot?.date;
    if (date == null) return CommitmentConflictDecision.none;
    return CommitmentConflictResolver.forShortTerm(
      commitments: CommitmentConflictResolver.commitmentsOf(_myApplications),
      commitmentsKnown: !_myApplicationsFailed,
      workDate: date,
      startTime: work.startTime,
      endTime: work.endTime,
    );
  }

  /// 선택된 것 중 **신규 지원 가능한** 것만. 카운트와 제출이 같은 목록을 본다.
  ///
  ///   선택 시점에 막아도 그 뒤 데이터가 갱신되면 선택 집합이 낡을 수 있다.
  ///   그래서 세는 자리에서도 다시 걸러낸다.
  List<({SlotModel? slot, WorkDetailModel work})> get _newApplyTargets {
    final out = <({SlotModel? slot, WorkDetailModel work})>[];
    if (_to?.isFlexType ?? false) {
      for (final slot in _allSlots) {
        final wid = _flexSelected[_dateKey(slot.date)];
        if (wid == null) continue;
        final work = slot.workDetails.where((w) => w.id == wid).firstOrNull;
        if (work == null) continue;
        if (_relationFor(work, slot).blocksNewApplication) continue;
        // 확정 일정과 겹치는 근무는 제출 대상이 아니다 — 서버가 거부한다.
        if (_commitmentConflictFor(work, slot).blocksNewApplication) continue;
        out.add((slot: slot, work: work));
      }
    } else {
      for (final work
          in _workDetails.where((w) => _contractSelected.contains(w.id))) {
        if (_relationFor(work, null).blocksNewApplication) continue;
        out.add((slot: null, work: work));
      }
    }
    return out;
  }

  int get _totalSelectedCount => _newApplyTargets.length;

  /// [ISG2-CTA] 이 공고에 **지금 새로 지원할 수 있는** 업무가 하나라도 있는가.
  ///
  ///   하단 CTA 는 선택 개수만 보고 `지원할 업무를 선택해주세요` 라고 했다.
  ///   그런데 유일한 업무가 이미 `지원완료` 면 고를 것이 없다 — 화면이
  ///   할 수 없는 일을 시킨다(실측: QA 공고 10/16, 업무 1개 `지원완료`
  ///   상태에서 CTA 가 그대로였다).
  ///
  ///   판정은 새로 만들지 않는다. `_toggleWork` 가 선택을 거부하는 바로 그
  ///   두 조건(기존 관계·확정 일정 겹침)을 쓴다 — 고를 수 없는 것과
  ///   "고르라"는 문구가 같은 근거를 보게 한다.
  bool get _hasSelectableWork {
    if (_to?.isFlexType ?? false) {
      for (final slot in _allSlots) {
        for (final work in slot.workDetails) {
          if (_relationFor(work, slot).blocksNewApplication) continue;
          if (_commitmentConflictFor(work, slot).blocksNewApplication) continue;
          return true;
        }
      }
      return false;
    }
    for (final work in _workDetails) {
      if (_relationFor(work, null).blocksNewApplication) continue;
      return true;
    }
    return false;
  }

  bool _isWorkSelected(WorkDetailModel work) {
    if (_to?.isFlexType ?? false) {
      if (_selectedSlotDate == null) return false;
      return _flexSelected[_dateKey(_selectedSlotDate!)] == work.id;
    }
    return _contractSelected.contains(work.id);
  }

  String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void _toggleWork(WorkDetailModel work, SlotModel? slot) {
    // [R7-P4.4E.7A] 이미 관계가 있는 근무는 선택 집합에 들어갈 수 없다.
    //   렌더에서 affordance 를 지우는 것만으로는 부족하다 — 낡은 화면에서
    //   눌리는 경로가 남으면 같은 거짓이 되돌아온다.
    if (_relationFor(work, slot).blocksNewApplication) return;
    // [R7-APPLICATION-LIFECYCLE.1C] 확정 일정과 겹치는 근무도 들어갈 수 없다.
    if (_commitmentConflictFor(work, slot).blocksNewApplication) return;
    if (_to?.isFlexType ?? false) {
      if (_selectedSlotDate == null) return;
      final key = _dateKey(_selectedSlotDate!);
      setState(() {
        if (_flexSelected[key] == work.id) {
          _flexSelected.remove(key);
        } else {
          _flexSelected[key] = work.id;
        }
      });
    } else {
      setState(() {
        if (_contractSelected.contains(work.id)) {
          _contractSelected.remove(work.id);
        } else {
          _contractSelected.add(work.id);
        }
      });
    }
  }

  // ── 지원 자격 ──────────────────────────────────

  void _checkApplyEligibility() {
    if (!mounted) return;
    if (widget.mode != TODetailMode.applicant) return;
    final user = context.read<UserProvider>().currentUser;
    String? newReason;
    String? newNotice;
    if (user == null) {
      newReason = '로그인이 필요합니다';
    } else if (user.isBlacklisted) {
      // isBlacklisted = '계정 이용 차단'(기간 제한 '이용 제한'과 구분 · 지원 준비 화면 · 운영자 S052 와 같은 말).
      newReason = '계정 이용 차단 상태예요';
    } else if (user.isRestricted) {
      // [DU571] 남은 일수(올림) 대신 실제로 끝나는 시각 — 기한 없는 제한은 날짜로 말하지 않는다(지원 준비 화면과 같은 표기).
      final until = restrictionEndLabel(user.restrictedUntil!);
      newReason = until != null ? '$until까지 이용이 제한돼요' : '이용 제한(기한 없음) 상태예요';
      // [DU591b] 끝 시각 · 효과(이미 확정된 근무도 출근 체크 불가 = callableCheckIn 의 restrictedUntil 거절)를 지원 준비 화면 배너와 같은 문장으로(판정173 §3 J-c 채택 어휘).
      // [P-제한A · 판정302 §2-1] 유한 제한 중 확정 근무 출근 허용(서버와 같은 문장 · RestrictionPolicy).
      newNotice = until != null
          ? '$until까지 이용이 제한돼 지원할 수 없어요.\n${RestrictionPolicy.stillAllowedLine}'
          : '이용 제한(기한 없음) 상태라 지원할 수 없어요.\n${RestrictionPolicy.permanentLine}';
    } else if (!user.isForeign && !user.isPassVerified) {
      // [PII-DOC-R1.5.3] 내국인만 PASS 필수 — 서버(srvIsForeignIdentity)와
      //   meetsApplyPrerequisites가 쓰는 조건과 같다. 예전에는 국적 구분 없이
      //   막아서, 외국인은 서버가 허용하는 공고에서 버튼이 꺼져 있었다.
      newReason = '본인인증이 필요합니다';
    } else if (!user.hasIdDocument) {
      newReason = '신분증 등록이 필요합니다';
    } else if (user.isNationalityUnconfirmed) {
      // [W301-03 · 12-05] canonical 게이트·서버 NATIONALITY_UNCONFIRMED 와 같은 자리.
      newReason = '신분증을 다시 등록해 주세요';
    } else if (_to?.jobType == TOType.flex && !user.isIdVerified) {
      newReason = '신분증 인증이 필요합니다';
    } else if (!user.hasBankAccount) {
      // [PII-DOC-R1.5.4] 지원자 기본자료 차단 사유 복구.
      //   서버 srvMissingApplicantPayoutRegistration과 같은 순서·같은 문구.
      //   예전에는 accountHolder를 빼고 봐서 예금주명만 비었을 때 버튼이
      //   정상으로 보였다 — 이제 hasBankAccount(3필드)로 통일한다.
      newReason = '통장 정보 등록이 필요합니다';
    } else if (!user.hasBankbookDocument) {
      newReason = '통장사본 등록이 필요합니다';
    }
    if (newReason != _applyBlockReason) {
      // [DU591b] 안내는 사유와 같은 갈래 · 같은 끝 시각에서 정해진다 — 사유가 바뀔 때 함께 바꾼다(판정식 · 사유 문장 그대로).
      setState(() {
        _applyBlockReason = newReason;
        _applyBlockNotice = newNotice;
      });
    }
  }

  /// 서류 미완료로 인한 차단 여부 — 신분증·통장 관련 사유만 해당
  /// 블랙리스트·페널티·본인인증 차단과 구분하여 바텀시트로 안내
  // [PII-DOC-R1.5.4] '통장' 매칭 복구 — 다시 차단 사유이고, 이 사유들은
  //   사용자가 등록으로 해결할 수 있으므로 버튼을 끄지 않고 시트로 안내한다.
  bool get _isDocumentBlocked {
    final r = _applyBlockReason;
    if (r == null) return false;
    return r.contains('신분증') || r.contains('통장');
  }

  /// [INVITE-CAPACITY] 공고·날짜가 **끝난** 것이 아니라 자리만 찬 상태인가.
  ///   수동 마감·CLOSED/EXPIRED·게시 만료 등이면 false(그건 모집 종료다).
  bool get _closedByCapacityOnly {
    final to = _to;
    if (to == null) return false;
    if (to.isManualClosed ||
        to.status == TOStatus.closed ||
        to.status == TOStatus.expired ||
        (to.isContractType && (to.isPostingExpired || to.isDeadlinePassed || to.isStartWindowExhausted))) {
      return false;
    }
    if (_slot?.isEffectivelyClosed == true && _slot?.isFull != true) return false;
    final req = _slot?.workDetails.fold<int>(0, (s, wd) => s + wd.requiredCount)
        ?? widget.slotTotalRequired
        ?? (to.isFlexType ? 0 : to.totalRequired);
    final conf = _slot?.confirmedCount ?? widget.slotConfirmedCount
        ?? (to.isFlexType ? 0 : to.totalConfirmed);
    return to.isFull || (req > 0 && conf >= req);
  }

  bool get _isEffectivelyClosed {
    if (_to == null) return false;
    if (_to!.isClosed) return true;
    // [INVITE-CAPACITY] 슬롯 공고는 공고 합계로 폴백하지 않는다 — 열린 날 필요와
    //   전체 날짜 확정을 비교하게 된다. 슬롯을 모르면 정원으로 마감이라 말하지 않는다
    //   (지원 관문은 서버가 슬롯 단위로 본다).
    final req = _slot?.workDetails.fold<int>(0, (s, wd) => s + wd.requiredCount)
        ?? widget.slotTotalRequired
        ?? (_to!.isFlexType ? 0 : _to!.totalRequired);
    final conf = _slot?.confirmedCount ?? widget.slotConfirmedCount
        ?? (_to!.isFlexType ? 0 : _to!.totalConfirmed);
    if (req > 0 && conf >= req) return true;
    if (widget.slotDate != null) {
      final today = AppClock.now();
      final d = widget.slotDate!;
      if (FormatHelper.toKstDate(d)
          .isBefore(FormatHelper.toKstDate(today))) { return true; }
    }
    // [12-06 FSM 소급 D1] 시작 가능 기간이 끝나 고를 시작일 0일 = 모집 종료(목록·카드·시트와 같은 판정).
    if (_to!.isContractType && (_to!.isDeadlinePassed || _to!.isPostingExpired || _to!.isStartWindowExhausted)) return true;
    return false;
  }

  /// [B2 · 판정 §1 행1] 상세 머리 임박 — 목록 카드와 같은 24시간 계약(DeadlineText · 예전 30분 사본 제거).
  ///   공고 단위(장기)는 TOModel 공용 판정, 선택한 슬롯은 그 슬롯, 날짜 미선택이면 **열린** 슬롯들만 본다.
  bool _isAnySoonDeadline() {
    if (_to == null) return false;
    final now = AppClock.now();
    if (!_to!.isFlexType) return _to!.isApplyDeadlineImminent(now);
    if (_slot != null) {
      return DeadlineText.isImminent(_slot!.applicationDeadline, now, closed: _slot!.isEffectivelyClosed);
    }
    return DeadlineText.anyImminent(
        _allSlots.where((s) => !s.isEffectivelyClosed).map((s) => s.applicationDeadline), now);
  }

  // ── Lifecycle ─────────────────────────────────

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _memCacheWidth = (MediaQuery.sizeOf(context).width *
            MediaQuery.devicePixelRatioOf(context))
        .toInt()
        .clamp(600, 1200);
  }

  @override
  void initState() {
    super.initState();
    _selectedSlotDate = widget.slotDate;
    // 공고 상세 첫 진입 — seed 가 있으면 첫 내용은 즉시 · 완료 = 상세 읽기 끝.
    final perf = PerfScreen.begin('PERF_SCREEN', 'jobPosting');
    if (widget.to != null && widget.myApplication == null) perf?.first();
    final f = _loadData();
    if (perf != null) f.whenComplete(perf.done).ignore();
    // [R5.3D] 공고 로딩과 독립적으로 원 지원을 읽는다 — 공고가 없어도
    //   제안 비교 맥락은 보여줄 수 있어야 한다.
    _loadOfferSource();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _userProvider = context.read<UserProvider>();
        _userProvider!.addListener(_checkApplyEligibility);
        _checkApplyEligibility();
      }
    });
  }

  @override
  void dispose() {
    _galleryController.dispose();
    _userProvider?.removeListener(_checkApplyEligibility);
    super.dispose();
  }

  // ── Data ─────────────────────────────────────

  /// 기준이 바뀌어 지원이 막힌 뒤 **최신 기준을
  /// 다시 보여준다.**
  ///
  ///   별도 policy reader 를 만들지 않는다 — 이 화면의 기존 `_loadData` 가
  ///   사업장을 다시 읽고 `[상세 기준]` 이 그 값을 쓴다. 서버 응답에 정책을
  ///   실어 보내 두 번째 truth source 를 만들지도 않는다.
  ///
  ///   다시 읽기가 실패하면 `_loadData` 의 기존 오류 처리가 ERROR 로 말한다 —
  ///   "기준 없음" 으로 바꾸지 않는다(ERROR ≠ EMPTY). 그 상태에서 자동으로
  ///   다시 지원하지 않는다.
  Future<void> _refreshAfterPolicyChange() async {
    await _loadData();
    if (!mounted) return;
    ToastHelper.showWarning(kAttendancePolicyChangedNote);
  }

  // [R8-PERCEIVED.1] 지원 버튼을 누르면 맨 먼저 세무 축 조회를 기다린다. 그 함수는
  //   지원할 때만 불려 거의 언제나 콜드라(DEV 14일: 11건 중 콜드 분 9건, 시작 p50
  //   1.17초) 탭 뒤 화면이 수 초간 아무 반응이 없었다. 상세를 여는 동안(스피너가 이미
  //   떠 있다) 같은 조회를 먼저 출발시키고 탭에서 **한 번만** 쓴다.
  //   판정은 그대로다 — 60초가 지났거나 실패했으면 탭에서 다시 읽고(기존과 같음),
  //   최종 판단은 여전히 callableApplyToTO 다. 첫 렌더는 이 조회를 기다리지 않는다.
  static const Duration _taxPrefetchMaxAge = Duration(seconds: 60);
  Future<TaxIdentityStatus>? _taxPrefetch;
  DateTime? _taxPrefetchAt;

  void _startTaxPrefetch() {
    _taxPrefetchAt = _reads.now();
    _taxPrefetch = _reads
        .taxStatus()
        .catchError((Object _) => const TaxIdentityStatus.unknown());
  }

  Future<TaxIdentityStatus> _takeTaxStatus() async {
    final pending = _taxPrefetch;
    final at = _taxPrefetchAt;
    _taxPrefetch = null;
    _taxPrefetchAt = null;
    if (pending != null &&
        at != null &&
        _reads.now().difference(at) < _taxPrefetchMaxAge) {
      final status = await pending;
      if (!status.loadFailed) return status;
    }
    return _reads.taxStatus();
  }

  Future<void> _loadData() async {
    _applicantUid = widget.mode == TODetailMode.applicant
        ? context.read<UserProvider>().currentUser?.uid
        : null;
    if (_applicantUid != null) _startTaxPrefetch();
    // [L33] seed 가 있으면(내 지원·초대 진입 제외) 전체 스피너 대신 바로 그린다.
    //   초대·내 지원 상세는 약속 판정이 재조회 값에 묶여 있어 예전처럼 다 읽은 뒤 그린다.
    final progressive = widget.to != null && widget.myApplication == null;
    setState(() {
      if (progressive) {
        _to = widget.to;
        _workDetails = widget.workDetails ?? [];
        _business = widget.business;
        _isLoading = false;
        _detailsPending = true;
      } else {
        _isLoading = true;
      }
    });
    try {
      _loadDenied = false;
      if (widget.to != null) {
        _to = widget.to;
        _workDetails = widget.workDetails ?? [];
        _business = widget.business;
      } else if ((widget.toId ?? '').isEmpty) {
        // [R5.3D] 공고를 특정할 식별자가 없다 — 초대 조건만 보여준다.
        //   '없는 초대'로 만들지 않는다.
        _to = null;
        _loadFailed = true;
      } else {
        // 못 읽은 것과 없는 것을 구분해서 받는다.
        // [bundle7] 이유(권한 거절 / 일시 실패)를 보존한다 — 판정·행동은 예전과 같다(failed = 둘 다).
        final loaded = await _lookupTO(widget.toId!);
        _to = loaded.to;
        _loadFailed = loaded.failed;
        _loadDenied = loaded.kind == TOLookupKind.denied;
        if (_to != null) {
          final results = await Future.wait([
            _reads.workDetails(_to!.id),
            _readBusiness(_to!.businessId),
          ]);
          _workDetails = results[0] as List<WorkDetailModel>;
          _business = results[1] as BusinessModel?;
        }
      }
      if (_business == null && _to != null) {
        // [L33] 업무 안내(catalog)는 사업장 id 만 있으면 된다 — 사업장 문서를 기다리지 않고 함께 출발한다.
        //   쓰는 조건(사업장이 있을 때만)·실패 처리(안내만 없음)는 그대로다.
        final catalogBizId = _to!.businessId;
        final catalogF = _reads.workTypeCatalog(catalogBizId)
            .then<WorkTypeCatalog?>((c) => c)
            .catchError((Object e) { // err-ok: J14 선택 정보(업무 안내 catalog · 원 지원 비교)만 생략 — 공고 본문·지원 버튼·서버 판정은 그대로(정상 본문을 지우지 않음 · 판정 A)
          debugPrint('⚠️ 업무유형 로드 실패: $e');
          return null;
        });
        await Future.wait([
          _readBusiness(_to!.businessId)
              .then((biz) { _business = biz; }),
          if (_to!.isFlexType) _loadSlots(),
          if (widget.mode == TODetailMode.applicant && _applicantUid != null)
            _reads.myApplications(_applicantUid!)
                .then((apps) { _myApplications = apps; })
                .catchError(_onMyApplicationsFailed),
          catalogF,
        ]);
        if (_business != null) {
          if (_business!.id == catalogBizId) {
            final c = await catalogF;
            if (c != null) _workTypeCatalog = c;
          } else {
            await _loadWorkTypes();
          }
        }
      } else {
        await Future.wait([
          if (_to != null && _to!.isFlexType) _loadSlots(),
          if (_business != null) _loadWorkTypes(),
          if (widget.mode == TODetailMode.applicant && _applicantUid != null)
            _reads.myApplications(_applicantUid!)
                .then((apps) { _myApplications = apps; })
                .catchError(_onMyApplicationsFailed),
        ]);
      }
    } catch (e) {
      debugPrint('❌ 데이터 로드 실패: $e');
      if (mounted) ToastHelper.showError('데이터를 불러오는데 실패했습니다');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _detailsPending = false;
        });
      }
    }
  }

  Future<void> _loadSlots() async {
    try {
      _slotLoadError = false;
      final slots = await _reads.slots(_to!.id, visibleOnly: false);
      final now = AppClock.now();
      _allSlots = slots
          .where((s) => !s.isEffectivelyClosed)
          .where((s) => s.visibleFrom == null || !s.visibleFrom!.isAfter(now))
          .toList();

      // 진단 로그: 슬롯 필터 결과 (날짜 미표시 원인 파악용)
      if (slots.isEmpty) {
        debugPrint('📅 [SLOT] TO(${_to!.id}): 슬롯 없음 (Firestore subcollection 비어있음)');
      } else if (_allSlots.isEmpty) {
        final closedCount = slots.where((s) => s.isEffectivelyClosed).length;
        final hiddenCount = slots.where((s) =>
            s.visibleFrom != null && s.visibleFrom!.isAfter(now)).length;
        debugPrint(
          '📅 [SLOT] TO(${_to!.id}): 전체 ${slots.length}개 중 유효 0개 '
          '(isEffectivelyClosed: $closedCount, visibleFrom 미도달: $hiddenCount)',
        );
      } else {
        debugPrint('📅 [SLOT] TO(${_to!.id}): 유효 슬롯 ${_allSlots.length}개');
      }

      if (widget.slotDate != null) {
        // [R7-P2-2 후속 P22-D] 밖에서 들어온 날짜는 **이 목록과 표현이 다르다.**
        //
        //   슬롯의 `date` 는 Firestore 가 내려준 값(`toDate().toLocal()`)이고,
        //   목록이 넘겨 주는 선택 날짜는 KST 정규화 키다. 비-KST 기기에서는
        //   두 값의 `.year/.month/.day` 가 하루 어긋나 **고른 날의 슬롯을
        //   못 찾는다** — 방금 고른 날짜가 상세에서 사라진다.
        //   날짜 owner(P1-3)의 KST 달력일로 맞춘다.
        final sd = FormatHelper.toKstDate(widget.slotDate!);
        _slot = slots
            .where((s) => FormatHelper.toKstDate(s.date) == sd)
            .firstOrNull;
        if (_slot != null) {
          // 찾았으면 **목록의 표현**으로 되돌린다 — 이 화면의 나머지 비교는
          //   전부 슬롯의 `date` 를 기준으로 돌아간다.
          _selectedSlotDate = _slot!.date;
          if (_workDetails.isEmpty) _workDetails = _slot!.workDetails;
        }
      }
      _selectedSlotDate ??= _allSlots.firstOrNull?.date;
    } on FlexSlotOverflowException catch (e) {
      // [POSTING-V2-03C.1] 잘린 목록을 정상처럼 두지 않는다.
      //   toast만으로는 신호가 사라지므로 화면에 남는 실패 상태로 기록한다 —
      //   '근무 날짜 없음'과 같은 화면이 되면 안 된다.
      debugPrint('⚠️ 슬롯 로드 실패(상한 초과): $e');
      _allSlots = [];
      _slotLoadError = true;
      if (mounted) {
        ToastHelper.showError('근무 일정을 불러오지 못했습니다');
      }
    } catch (e) {
      // [POSTING-V2-03D.1] 상한 초과만 실패로 다루지 않는다.
      //   네트워크·권한 등 일반 조회 실패도 근무 날짜를 모르는 상태이므로
      //   '근무 날짜 없음' 화면으로 내려앉으면 안 된다. ERROR != EMPTY.
      debugPrint('⚠️ 슬롯 로드 실패: $e');
      _allSlots = [];
      _slotLoadError = true;
      if (mounted) {
        ToastHelper.showError('근무 일정을 불러오지 못했습니다');
      }
    }
  }

  /// [R6 J14] 사업장 문서 — 실패는 [_businessError] 로 남기고 null(그 칸만 확인 불가 · 다른 읽기는 계속).
  Future<BusinessModel?> _readBusiness(String businessId) =>
      _reads.businessById(businessId).then<BusinessModel?>((b) {
        _businessError = null;
        return b;
      }, onError: (Object e) { // err-ok: J14 선택 섹션(사업장 위치·편의·근태 기준)만 '확인 불가 · 다시 시도' — 공고 본문·지원 버튼·서버 판정은 그대로
        debugPrint('⚠️ 공고 상세 사업장 조회 실패: $e');
        _businessError = ApiError.from(e);
        return null;
      });

  /// 사업장 칸 한 줄 — 실패 종류 문장(ApiErrorCopy) + 일시 실패면 다시 시도. 스크롤 본문 안이라 높이를 채우는
  ///   ApiErrorView 대신 한 줄 행으로 둔다.
  Widget _buildBusinessReadFailed(BuildContext context, ApiError error) {
    return Row(
      children: [
        Icon(ApiErrorCopy.icon(error),
            color: AppColors.grey500, size: ResponsiveHelper.iconSize(context, 18)),
        SizedBox(width: ResponsiveHelper.spacing(context, 8)),
        Expanded(
          child: Text(ApiErrorCopy.title(error, subject: '사업장 정보'),
              style: ResponsiveHelper.bodyStyle(context).copyWith(color: AppColors.textSecondary)),
        ),
        if (ApiErrorCopy.showsRetry(error))
          TextButton(
            onPressed: _retryBusiness,
            child: Text(ApiErrorCopy.retryLabel, style: ResponsiveHelper.bodyStyle(context)),
          ),
      ],
    );
  }

  Future<void> _retryBusiness() async {
    final to = _to;
    if (to == null) return;
    final b = await _readBusiness(to.businessId);
    if (!mounted) return;
    setState(() => _business = b);
    if (b != null) {
      await _loadWorkTypes();
      if (mounted) setState(() {});
    }
  }

  Future<void> _loadWorkTypes() async {
    try {
      _workTypeCatalog = await _reads.workTypeCatalog(_business!.id);
    } catch (e) { // err-ok: J14 선택 정보(업무 안내 catalog · 원 지원 비교)만 생략 — 공고 본문·지원 버튼·서버 판정은 그대로(정상 본문을 지우지 않음 · 판정 A)
      debugPrint('⚠️ 업무유형 로드 실패: $e');
    }
  }

  // ── [CROSS-DOMAIN-R5.3D] 통합 초대 projection ──────────────────────────

  /// 원 지원(A) — '다른 업무 제안'일 때만 비교 맥락으로 쓴다.
  /// 읽지 못하면 null이고, 그때는 비교만 생략한다(없다고 말하지 않는다).
  ApplicationModel? _offerSourceApplication;

  /// [R5.3D.1] 이 화면이 초대 상세로 동작하는가.
  ///
  /// 이 값이 true면 공고의 현재 모집 정보는 **결정 흐름에서 빠진다**.
  /// 초대는 이미 정해진 조건에 답하는 일이고, 공고를 탐색하는 일이 아니다.
  bool get _isInvitationDetail {
    final app = widget.myApplication;
    return app != null && app.status == AppStatus.invited;
  }

  /// [R5.3D.1] 현재 모집 정보 — **보조 공개**.
  ///
  /// 지우지 않는다. 근로자가 이 사업장이 지금 무엇을 모집하는지 궁금할 수
  /// 있고, 그건 정당한 질문이다. 다만 그 숫자가 "내가 수락할 조건"과
  /// 같은 자리에 있으면 안 된다 — 기본은 접혀 있고 이름이 다르다.
  Widget _buildCurrentRecruitingDisclosure(BuildContext context) {
    final s = ResponsiveHelper.spacing(context, 16);
    return Container(
      margin: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 8)),
      color: AppColors.surface,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: false,
          tilePadding: EdgeInsets.symmetric(horizontal: s),
          childrenPadding: EdgeInsets.zero,
          leading: Icon(Icons.storefront_outlined,
              size: ResponsiveHelper.iconSize(context, 18),
              color: AppColors.grey500),
          title: Text(
            '이 사업장 현재 모집',
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey700)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            '초대 조건과는 별개입니다.',
            style:
                ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
          ),
          children: [
            if (_to!.isFlexType && _slotLoadError)
              _buildSlotLoadErrorMessage(context)
            else if (_to!.isFlexType && _allSlots.isNotEmpty)
              _buildDatePicker(context)
            else if (_to!.isFlexType && _allSlots.isEmpty)
              _buildNoSlotsMessage(context),
            _buildWorkSection(context),
          ],
        ),
      ),
    );
  }

  /// 이 화면이 **초대 상세**로 동작해야 하는가, 그렇다면 무엇을 보여주는가.
  ///
  /// INVITED가 아니면 null — 일반 공고 상세는 지금 동작 그대로다.
  /// 두 개의 동등한 상세 화면을 만들지 않기 위해 같은 화면에 층을 얹는다.
  InvitationProjection? _invitationProjection({required bool postingLoaded}) {
    final app = widget.myApplication;
    if (app == null || app.status != AppStatus.invited) return null;
    return InvitationProjection.of(
      application: app,
      postingLoaded: postingLoaded,
      // 공고를 읽었을 때만 차이를 계산한다 — 못 읽은 것을 '달라졌다'고 하지 않는다.
      liveWorkDetail: postingLoaded ? _liveWorkDetailForApplication(app) : null,
    );
  }

  /// 약속과 비교할 **현재** workDetail. wdId가 canonical이고, 없으면 비교하지 않는다.
  WorkDetailModel? _liveWorkDetailForApplication(ApplicationModel app) {
    for (final w in _workDetails) {
      if (app.wdId != null && app.wdId!.isNotEmpty && w.wdId == app.wdId) {
        return w;
      }
    }
    return null;
  }

  /// 제안이면 원 지원을 한 건만 읽어 둔다 — 비교 맥락용.
  Future<void> _loadOfferSource() async {
    final app = widget.myApplication;
    final srcId = app?.sourceApplicationId;
    if (app == null || !app.isAlternativeWorkOffer || srcId == null) return;
    try {
      final one = await _reads.applicationOnce(srcId);
      if (!mounted) return;
      // 본인 소유일 때만 쓴다 — 남의 지원서가 화면에 오지 않게.
      if (one != null && one.uid == app.uid) {
        setState(() => _offerSourceApplication = one);
      }
    } catch (e) { // err-ok: J14 선택 정보(업무 안내 catalog · 원 지원 비교)만 생략 — 공고 본문·지원 버튼·서버 판정은 그대로(정상 본문을 지우지 않음 · 판정 A)
      debugPrint('⚠️ [R5.3D] 원 지원서 조회 실패: $e');
    }
  }

  // ── Build ─────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // 흰 섹션 사이로 회색 바탕(8px 띠)이 비쳐 머리말·날짜·업무·내 지원 일정·근태·길안내가
      //   띠로 토막났고 '내 지원 일정'은 회색 덩어리로 보였다(시안: 한 흰 면 + 제목·간격으로 구분, 구현69 홈과 같은 결정).
      //   바탕을 흰 면으로 맞춘다. 섹션 순서·내용·여백 값은 그대로.
      backgroundColor: AppColors.surface,
      body: _isLoading
          ? const LoadingWidget(message: '공고 정보를 불러오는 중...')
          : _to == null
              // [CROSS-DOMAIN-R5.3D] 공고를 못 읽었다고 초대가 없어지지 않는다.
              //   약속은 Application에 남아 있고, 근로자는 그 조건을 보고
              //   답할 수 있어야 한다. context만 없는 것이다 — UNKNOWN ≠ EMPTY.
              ? (_invitationProjection(postingLoaded: false) != null
                  ? InvitationFallbackDetail(
                      projection: _invitationProjection(postingLoaded: false)!,
                      sourceApplication: _offerSourceApplication,
                      actions: _buildBottomBar(context),
                      // [bundle7] 권한 거절이면 다시 시도를 약속하지 않는다(초대 응답 행동은 그대로).
                      onRetryPosting: _loadDenied ? null : _loadData,
                      postingDenied: _loadDenied,
                    )
                  : _buildErrorState(context))
              : CustomScrollView(
                  slivers: [
                    _buildGalleryAppBar(context),
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 이용 제한 안내는 본문 머리(앱 바 바로 아래 첫 블록)에서 읽는다 — 하단 고정 바는 주 CTA 만.
                          if (_showApplyBlockNotice) _buildApplyBlockNotice(context),
                          _buildPostingHeader(context),
                          // [CROSS-DOMAIN-R5.3D] 초대라면 **수락하면 적용될
                          //   조건**이 결정의 유일한 근거다.
                          if (_invitationProjection(postingLoaded: true) != null)
                            InvitationPromiseCard(
                              projection:
                                  _invitationProjection(postingLoaded: true)!,
                              sourceApplication: _offerSourceApplication,
                            ),
                          // 내 지원에서 진입 시: Application 상태 카드
                          if (widget.myApplication != null)
                            _buildMyApplicationSection(context),
                          // 초대 상세에서는 공고의
                          //   **현재 모집 정보**를 promise와 나란히 놓지 않는다.
                          //
                          //   promise 카드에서 120,000원을 본 사람이 바로 아래
                          //   같은 업무의 공고 현재 금액을 동등한 카드로 다시
                          //   보면, 어느 쪽이 적용되는지 알 수 없다. 초대 대상이
                          //   아닌 다른 모집 업무도 이 결정과 관계가 없다.
                          //   날짜 선택기도 마찬가지다 — 초대는 특정 날짜 건이다.
                          //
                          //   지우지는 않는다. 접힌 보조 영역으로 내리고
                          //   "현재 모집 정보"라고 이름 붙여 decision truth가
                          //   아님을 분명히 한다.
                          // [L33] 슬롯·내 지원을 아직 모르면 날짜·업무 영역은 자리표시(‘날짜 없음’으로 말하지 않는다).
                          if (_detailsPending)
                            _buildDetailsPendingPlaceholder(context)
                          else if (!_isInvitationDetail) ...[
                            // [POSTING-V2-03C.1] 불러오기 실패가 '날짜 없음'과
                            //   같은 화면이 되지 않도록 먼저 가른다.
                            if (_to!.isFlexType && _slotLoadError)
                              _buildSlotLoadErrorMessage(context)
                            else if (_to!.isFlexType && _allSlots.isNotEmpty)
                              _buildDatePicker(context)
                            else if (_to!.isFlexType && _allSlots.isEmpty)
                              _buildNoSlotsMessage(context),
                            _buildWorkSection(context),
                          ] else
                            _buildCurrentRecruitingDisclosure(context),
                          // 내 지원 일정 — 단기/장기 공통, 업무 목록 바로 아래
                          // [CP05] 화면 좌우 gutter 로 맞춘다(위젯 내용·조건 그대로).
                          if (!_detailsPending)
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                                _gutter(context), ConceptSpace.infoGroupGap, _gutter(context), 0),
                            child: ApplySummarySection(
                              myApplications: _myApplications,
                              currentToId: _to?.id,
                            ),
                          ),
                          // 근태 기준은 급여 금액을
                          //   바꾼다 — 지원 전에 확인할 수 있어야 한다.
                          //   [.29-A1] 핵심 기준을 처음부터 보인다(사례만 접힘). 내 지원에서 오면 그 지원서 snapshot.
                          if (_business != null)
                            _buildAttendancePolicyDisclosure(context),
                          if (_business?.precautions != null &&
                              _business!.precautions!.isNotEmpty)
                            _buildPrecautionsSection(context),
                          if (_business != null) _buildFacilitiesSection(context),
                          if (_business != null) _buildTransportSection(context),
                          if (_business == null && _businessError != null)
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                  _gutter(context), ConceptSpace.infoGroupGap, _gutter(context), 0),
                              child: _buildBusinessReadFailed(context, _businessError!),
                            ),
                          // [BOTTOM-BAR-DOUBLE-COUNT] 하단 CTA 는
                          //   `bottomNavigationBar` 라 Scaffold 가 이미 그
                          //   높이를 본문에서 빼 준다. 여기서 100dp 를 또
                          //   비우면 바를 두 번 피하는 셈이라, 끝까지 내렸을
                          //   때 마지막 카드와 CTA 사이에 90px(360dp 실측)가
                          //   남았다. 섹션 사이 간격(8dp) 리듬에 맞춘다.
                          // [CP05] 정밀 §8 정보→CTA 16(배율 곱 없음).
                          const SizedBox(height: ConceptSpace.infoToCta),
                        ],
                      ),
                    ),
                  ],
                ),
      // 공고를 못 읽은 초대는 위 fallback이 자체 CTA를 갖는다.
      bottomNavigationBar:
          _isLoading || _to == null ? null : _buildBottomBar(context),
    );
  }

  /// [L33] seed 로 먼저 그린 동안의 날짜·업무 자리표시.
  Widget _buildDetailsPendingPlaceholder(BuildContext context) {
    return const SizedBox(
      height: 160,
      child: LoadingWidget(message: '근무 일정을 불러오는 중...'),
    );
  }

  Widget _buildErrorState(BuildContext context) {
    // 못 읽은 것을 없어진 것으로 말하지 않는다.
    //   딥링크로 들어온 사람에게 둘은 완전히 다른 얘기다 — 하나는 기다렸다
    //   다시 열면 되고, 하나는 끝난 공고다.
    // 권한 거절은 '지금 볼 수 없다'는 사실만 — 네트워크 확인·다시 시도 약속 0 ·
    //   영구 숨김·삭제 단정 0. 나가는 행동은 '공고 없음'과 같은 돌아가기.
    if (_loadDenied) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.lock_outline, size: 64, color: AppColors.grey400),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            Text('현재 이 공고를 볼 수 없어요',
                textAlign: TextAlign.center,
                style: ResponsiveHelper.subtitleStyle(context)
                    .copyWith(color: AppColors.grey600)),
            SizedBox(height: ResponsiveHelper.spacing(context, 24)),
            CommonWidgets.outlineButton(
              context: context,
              text: '돌아가기',
              onPressed: () => Navigator.pop(context),
              icon: Icons.arrow_back,
            ),
          ],
        ),
      );
    }
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(_loadFailed ? Icons.wifi_off : Icons.error_outline,
              size: 64, color: AppColors.grey400),
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          Text(_loadFailed ? '공고를 불러오지 못했습니다' : '공고를 찾을 수 없습니다',
              style: ResponsiveHelper.subtitleStyle(context)
                  .copyWith(color: AppColors.grey600)),
          if (_loadFailed) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text('네트워크 상태를 확인한 뒤 다시 시도해주세요',
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.grey500)),
          ],
          SizedBox(height: ResponsiveHelper.spacing(context, 24)),
          if (_loadFailed)
            CommonWidgets.outlineButton(
              context: context,
              text: '다시 시도',
              onPressed: _loadData,
              icon: Icons.refresh,
            )
          else
            CommonWidgets.outlineButton(
              context: context,
              text: '돌아가기',
              onPressed: () => Navigator.pop(context),
              icon: Icons.arrow_back,
            ),
        ],
      ),
    );
  }

}

/// 사업장 사진 갤러리(SliverAppBar flexibleSpace 배경)가 **완전히 접혀 보이지 않을 때만**
///   사진이 포인터를 받지 않게 한다. SliverAppBar 가 이미 내려주는 [FlexibleSpaceBarSettings](current/minExtent)를 읽을 뿐이며
///   새 listener·스크롤 owner 를 두지 않는다. child 는 부모가 만든 그대로 넘겨 스크롤 프레임마다 갤러리를 다시 만들지 않는다.
///   이유: SDK FlexibleSpaceBar(pin)는 접힌 뒤에도 배경을 툴바 아래(390×844 실측 top −184)에 남기고, 불투명도 0 에서도 hit 를 자식에게
///   넘긴다 — 보이지 않는 사진이 툴바 탭을 받아 미리보기를 열었다(구현113·114 실측). 중간 접힘에서는 배경이 보이므로(불투명도 > 0) 기존과 같다.
class _GalleryHiddenInputGate extends StatelessWidget {
  const _GalleryHiddenInputGate({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bar = context.dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
    final hidden = bar != null && bar.currentExtent <= bar.minExtent;
    // [DU1 구현118] 보이지 않는 사진은 의미 노드로도 내놓지 않는다 — 이름을 단 사진 노드가 완전 접힘에서 동작 없이 읽히지 않게(구현118 후보A 실측).
    return IgnorePointer(ignoring: hidden, child: ExcludeSemantics(excluding: hidden, child: child));
  }
}
