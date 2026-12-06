import 'package:flutter/material.dart';
import 'package:cloud_functions/cloud_functions.dart';

// Models
import '../../../models/core/to_model.dart';
import '../../../models/core/slot_model.dart';
import '../../../models/core/work_detail_data.dart';
import '../../../models/core/business_work_type_model.dart';
import '../../../models/core/application_model.dart';

// Services
import '../../../services/firestore_service.dart';

// Utils
import '../../../utils/format_helper.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/navigation_helper.dart';
import '../../../utils/posting_readiness_reason.dart';
import 'package:provider/provider.dart';
import '../../../providers/user_provider.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/dialog_helper.dart';

// Widgets
import '../../../widgets/pickers/create_edit_work_detail_dialog.dart';
import '../../../widgets/dialogs/styled_dialog.dart';

// 공통 위젯
import 'widgets/to_widgets.dart';
import '../../../theme/app_colors.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../widgets/common/app_page_scaffold.dart'; // PATCH-1 (ADMIN-DESIGN-5)
import '../../common/notification_screen.dart';
import '../../../widgets/common/notification_badge.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../time/time.dart';
import '../../../api/alfit_api.dart';
import 'to_form_reads.dart';

part 'edit_to_work_change_guard.dart';

/// 편집 화면이 지원 관계를 읽는 두 가지 방식.
///
/// 둘은 목적이 다르고, 그래서 신선도 요구도 다르다. 한 캐시로 합치면
/// 더 약한 쪽(안내)의 신선도가 더 강한 쪽(방어)에 그대로 적용된다.
///
/// · [advisory] — 업무를 바꾸려 할 때 미리 알려 주기 위한 조회.
///   낡아도 된다. 저장 시 서버가 같은 것을 다시 검사해 최종 판정하므로,
///   여기서 놓친 지원자는 서버가 잡는다. 세션 동안 재사용한다.
///
/// · [fresh] — 임금 경고처럼 **클라이언트가 마지막 방어선**인 판단.
///   FLEX 슬롯 임금에는 서버 가드가 없어서, 몇 분 전 스냅샷으로 "확정자
///   없음"이라고 판단하면 그 사이 확정된 근무자의 급여 조건이 경고 없이
///   바뀐다. 캐시가 있어도 매번 다시 읽는다.
@visibleForTesting
class EditApplicationRelations {
  EditApplicationRelations(this._fetch);

  final Future<List<Map<String, dynamic>>> Function() _fetch;

  List<Map<String, dynamic>>? _cached;

  /// 안내용 조회가 실패했다. 필드를 만질 때마다 재시도하지 않는다.
  /// [fresh]에는 적용되지 않는다 — 저장은 다시 눌러 볼 수 있어야 한다.
  bool _advisoryFailed = false;

  /// 세션 캐시를 쓰는 안내용 조회. 실패하면 null(= 안내 생략).
  Future<List<Map<String, dynamic>>?> advisory() async {
    final cached = _cached;
    if (cached != null) return cached;
    if (_advisoryFailed) return null;
    try {
      final apps = await _fetch();
      _cached = apps;
      return apps;
    } catch (e) {
      debugPrint('⚠️ 지원 현황 조회 실패 (사전 안내 생략): $e');
      _advisoryFailed = true;
      return null;
    }
  }

  /// 캐시를 건너뛰는 조회. 실패해도 기억하지 않는다 —
  /// 일시적 실패 뒤 사용자가 다시 저장을 누르면 다시 시도해야 한다.
  Future<List<Map<String, dynamic>>?> fresh() async {
    // null = 확인하지 못함(빈 목록과 다르다) — 호출자가 저장을 막는다(FAIL CLOSE).
    final r = await ApiResult.guard(_fetch);
    return r.when(
      ok: (apps) {
        // 더 새 값이므로 안내용도 함께 갱신한다. 이전 실패도 해소된다.
        _cached = apps;
        _advisoryFailed = false;
        return apps;
      },
      failure: (e) {
        debugPrint('⚠️ 지원 현황 조회 실패: $e');
        return null;
      },
    );
  }
}

/// [CREATE-ROLLBACK] 근무 날짜 등록이 끝났다고 확인되지 않아 예약 공개가 막힌 경우.
///   준비 단계 문제가 아니다 — 기다려도 저절로 풀리지 않으므로 그 사실을 말한다.
String? publishSlotBlockNotice(String? code) => switch (code) {
      // 공개 이력이 있는 장기 공고의 게시 기간이 지나 예약 공개하지 않았다.
      ServerRejectCode.postingPeriodEnded =>
        '게시 기간이 끝나 예약 공개되지 않았어요\n'
            '새로 모집하려면 다시 모집하기를 이용해 주세요',
      ApiReason.slotsIncomplete =>
        '근무 날짜 등록이 끝나지 않아 예약 공개되지 않았어요\n'
            '공고를 삭제한 뒤 다시 등록해 주세요',
      ApiReason.slotsUnverified =>
        '근무 날짜가 모두 등록됐는지 확인할 수 없어 예약 공개되지 않았어요\n'
            '날짜를 확인하거나 공고를 다시 등록해 주세요',
      _ => null,
    };

class AdminEditTOScreen extends StatefulWidget {
  final TOModel to;
  final SlotModel? slot;             // 단일 슬롯 수정
  final List<SlotModel>? batchSlots; // 배치 슬롯 수정 (일괄수정)
  const AdminEditTOScreen({
    super.key,
    required this.to,
    this.slot,
    this.batchSlots,
  });

  bool get isBatchMode => batchSlots != null && batchSlots!.isNotEmpty;
  bool get isSlotMode => slot != null || isBatchMode;

  @override
  State<AdminEditTOScreen> createState() => _AdminEditTOScreenState();
}

class _AdminEditTOScreenState extends State<AdminEditTOScreen> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  final _formKey = GlobalKey<FormState>();
  final _firestoreService = FirestoreService();

  // 섹션 스크롤용 GlobalKey (scroll-to-error)
  final _workDetailSectionKey = GlobalKey();

  late TextEditingController _titleController;
  late TextEditingController _descriptionController;
  late TextEditingController _slotTitleController; // 슬롯 개별 공고 제목

  bool _isLoading = false; // initState → _loadData() 가드 통과를 위해 false 초기화
  bool _isSaving = false;
  bool _hasChanges = false;
  List<WorkDetailData> _workDetails = [];
  List<WorkDetailData> _originalWorkDetails = [];
  List<BusinessWorkTypeModel> _businessWorkTypes = [];
  DateTime? _firstSlotDate; // 단기 TO 예약 공개 기준일용

  int _hoursBeforeStart = 2;
  DateTime? _fixedDeadline;

  String _publishMode = 'immediate';
  int _publishDaysBefore = 1;
  String _publishTime = '14:00';
  int? _postingDurationDays;
  // 슬롯 모드에서 draft TO의 공개 설정을 실제로 변경했는지 추적
  bool _slotPublishChanged = false;

  // ── [POSTING-V2-03G.1] 업무 변경 사전 확인 ───────────────────────────
  //
  // 서버는 지원자가 걸린 업무의 구성 변경을 거부한다. 그런데 그 거부는
  // 관리자가 업무를 다 고치고 저장을 누른 뒤에야 나타났다.
  //
  // 화면에 들어왔다는 이유만으로 지원 현황을 조회하지는 않는다 — 제목만
  // 고치고 나가는 경우가 많고, 그 경우 조회는 순수한 낭비다. 업무를 실제로
  // 바꾸려는 첫 순간에 한 번만 읽고, 이 편집 세션 동안 재사용한다.
  late final EditApplicationRelations _applicationRelations =
      EditApplicationRelations(_fetchApplications);

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.to.title);
    _descriptionController =
        TextEditingController(text: widget.to.description ?? '');
    _slotTitleController = TextEditingController();
    _hoursBeforeStart = widget.to.hoursBeforeStart ?? 2;
    _fixedDeadline = widget.to.isContractType ? null : widget.to.applicationDeadline;
    // 공개 중(isPublished)인데 문서 publishMode 가 'draft' 로 어긋나 있으면 즉시 공개로 시작한다
    //   (슬롯 모드의 draft → immediate 보정과 같은 규칙). 예전에는 처음 선택이 '미공개 저장'이 되어
    //   설명만 고쳐 저장해도 공고가 비공개로 바뀌었다. 미공개 선택지 자체는 남긴다(판정302 — 명시 선택 + 확인창).
    _publishMode = (widget.to.isPublished && widget.to.publishMode == 'draft')
        ? 'immediate'
        : widget.to.publishMode;
    _publishDaysBefore = widget.to.publishDaysBefore ?? 1;
    _publishTime = widget.to.publishTime ?? '14:00';
    _postingDurationDays = widget.to.postingDurationDays;

    // 슬롯 모드: 슬롯의 visibleFrom 기반으로 공개 설정 초기화
    if (widget.isSlotMode) {
      final slot = widget.slot;
      if (slot?.visibleFrom != null) {
        _publishMode = 'scheduled';
        final vf = slot!.visibleFrom!;
        final diff = FormatHelper.toKstDate(slot.date).difference(FormatHelper.toKstDate(vf)).inDays;
        _publishDaysBefore = diff.clamp(1, 14);
        final vfKst = Kst.wall(vf);
        _publishTime = '${vfKst.hour.toString().padLeft(2, '0')}:${vfKst.minute.toString().padLeft(2, '0')}';
      } else {
        // draft면 즉시공개로, 아니면 TO 설정 유지
        if (widget.to.publishMode == 'draft') _publishMode = 'immediate';
      }
    }
    _titleController.addListener(_markChanged);
    _descriptionController.addListener(_markChanged);
    _loadData();
  }

  void _markChanged() {
    if (!_hasChanges) setState(() => _hasChanges = true);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _slotTitleController.dispose();
    super.dispose();
  }

  // ============================================================
  // 데이터 로딩 — workDetails는 TO 문서에 내장되어 있으므로 바로 사용
  // ============================================================

  Future<void> _loadData() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      // getSlots는 batchMode·slot 지정·contractType 케이스에서 불필요하므로
      // 해당 조건이 아닌 경우에만 선제 시작하여 getBusinessWorkTypes와 병렬화
      final slotsFuture = (!widget.isBatchMode && widget.slot == null && !widget.to.isContractType)
          ? _firestoreService.getSlots(widget.to.id)
          : null;
      // [ROOT-FUTURE] 업무유형을 먼저 기다리는 사이 이 조회가 먼저 실패해도 '처리되지 않은 오류'(Crashlytics fatal)로
      //   새지 않게 한다. 아래 await 는 그대로 같은 오류를 받는다(impl_6 §5-2 와 같은 규칙).
      slotsFuture?.ignore();

      final workTypes = await _firestoreService
          .getBusinessWorkTypes(widget.to.businessId);

      if (!mounted) return;

      if (widget.isBatchMode) {
        final batchSlots = widget.batchSlots;
        if (batchSlots == null || batchSlots.isEmpty) {
          setState(() => _isLoading = false);
          return;
        }
        final batchWork = List<WorkDetailData>.from(batchSlots.first.workDetails);
        setState(() {
          _workDetails = batchWork;
          _originalWorkDetails = List<WorkDetailData>.from(batchWork);
          _businessWorkTypes = workTypes;
          _isLoading = false;
        });
        return;
      }

      if (widget.slot != null) {
        _slotTitleController.text = widget.slot!.title ?? widget.to.title;
        final slotWork = List<WorkDetailData>.from(widget.slot!.workDetails);
        setState(() {
          _workDetails = slotWork;
          _originalWorkDetails = List<WorkDetailData>.from(slotWork);
          _businessWorkTypes = workTypes;
          _isLoading = false;
        });
        return;
      }

      DateTime? firstSlotDate;
      if (slotsFuture != null) {
        final slots = await slotsFuture; // 이미 병렬로 실행 중
        if (!mounted) return;
        if (slots.isNotEmpty) {
          slots.sort((a, b) => a.date.compareTo(b.date));
          firstSlotDate = slots.first.date;
        }
      }

      final masterWork = List<WorkDetailData>.from(widget.to.workDetails);
      setState(() {
        _workDetails = masterWork;
        _originalWorkDetails = List<WorkDetailData>.from(masterWork);
        _businessWorkTypes = workTypes;
        _firstSlotDate = firstSlotDate;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ 데이터 로드 실패: $e');
      if (mounted) ToastHelper.showError('데이터를 불러오는데 실패했습니다');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ============================================================
  // 저장 — TO 문서의 workDetails 배열을 통째로 업데이트
  // ============================================================

  Future<void> _saveChanges() async {
    if (_isSaving) return; // WAGE-GUARD 다이얼로그 대기 중 중복 저장 방지
    // 키보드 포커스 해제 — unfocus 없으면 Navigator.pop 후 _dependents.isEmpty crash
    FocusScope.of(context).unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) return;

    // 공통 업무상세 검증 (슬롯/TO 모두)
    if (_workDetails.isEmpty) {
      ToastHelper.showError('최소 1개의 업무를 추가해주세요');
      _scrollToSection(_workDetailSectionKey);
      return;
    }
    if (_workDetails.any((w) => w.wage <= 0)) {
      ToastHelper.showError('급여는 0원보다 커야 합니다');
      return;
    }
    // 최저임금(2026: 10,320원) 미달 여부를 앱에서 하드 차단하지 않는다.
    // 임금 결정은 사업주 권한이며, 수습·단순가산 등 예외 케이스가 다양하다.
    // 최저임금법 준수 책임은 사업주에게 있고, 앱은 경영 도구로서 개입하지 않는다.
    if (_workDetails.any((w) => w.requiredCount <= 0)) {
      ToastHelper.showError('필요 인원은 1명 이상이어야 합니다');
      return;
    }
    // 서버 경계(정수 1–999)와 같게.
    if (_workDetails.any((w) => w.requiredCount > kRequiredCountMax)) {
      ToastHelper.showError(requiredCountInvalidMessage);
      return;
    }

    // [WAGE-GUARD] 임금 관련 필드가 실제로 변경됐을 때만 경고 표시
    // draft 제외 의도: TO 최초 공개 전 draft 수정에는 확정 근무자가 없으므로 경고 불필요.
    // 단, slot != null이면 이미 공개된 슬롯을 수정하는 것이므로 확정 근무자가 존재할 수 있음.
    final isExistingSlotEdit = widget.slot != null || widget.isBatchMode;

    setState(() { _isSaving = true; _hasChanges = false; });
    // [POSTING-AUTH-43] 수정(updateTO)이 커밋된 뒤 공개만 실패하면 서버 editRevision 이 이미 올라 있다.
    var updateCommitted = false;
    // [POSTING-AUTH-44] 그 수정이 보낸 기준값 — 승인된 내 버전은 이 값 + 1 이다.
    var sentEditRevision = _expectedEditRevision;

    try {
      if ((_publishMode != 'draft' || isExistingSlotEdit || widget.to.isPublished) &&
          _hasWageFieldsChanged()) {
        final proceed = await _showWageGuardWarning();
        if (!mounted) return;
        if (!proceed) {
          // WAGE-GUARD 취소 시 _hasChanges 복원 — finally가 _isSaving만 복원하므로
          // _hasChanges = false가 유지되면 PopScope.canPop이 true가 되어 미저장 경고 없이 이탈.
          setState(() => _hasChanges = true);
          return;
        }
      }
      // ── 슬롯 수정 모드 ──────────────────────────────────────
      if (widget.isBatchMode) {
        await _saveBatchSlotChanges();
        return;
      }
      if (widget.slot != null) {
        await _saveSlotChanges();
        return;
      }

      // ── 미공개(draft) 처리 ───────────────────────────────────
      if (_publishMode == 'draft') {
        // 공개 중 공고를 비공개로 바꾸는 것은 허용하되, **명시 선택 + 영향 확인** 뒤에만 저장한다.
        //   비공개 = 새 노출·모집 정지. 기존 지원·확정·계약·출퇴근·급여는 자동으로 취소·변경하지 않는다.
        //   취소하면 쓰기 0 · 편집 화면과 공개 설정은 그대로 둔다.
        if (widget.to.isPublished) {
          final confirmed = await DialogHelper.showConfirm(
            context,
            title: '공고를 비공개로 바꿀까요?',
            message: '일자리 목록에서 숨겨집니다.\n기존 지원과 확정된 근무는 유지됩니다.',
            confirmText: '비공개로 저장',
          );
          if (!mounted) return;
          if (!confirmed) {
            setState(() => _hasChanges = true); // 저장 안 함 — 미저장 경고 상태 복원
            return;
          }
        }
        // [N5] 업무를 건드리지 않았으면 workDetails 를 싣지 않는다 — 서버 확정자 guard 는 키가 실렸는지를 본다
        //   (공개 분기 [POSTING-V2-03G.1] 과 같은 규칙). 예전에는 비공개 저장이 늘 실어서 확정자 있는 공고가 거부될 수 있었다.
        final draftWorkDetailsChanged = _hasWorkDetailsChanged();
        final draftUpdates = <String, dynamic>{
          'publishMode': 'draft',
          'isPublished': false,
          'status': TOStatus.draft,
          'publishAt': null,  // null → CF가 FieldValue.delete() 처리
          'title': _titleController.text.trim(),
          'description': _descriptionController.text.trim(),
          if (draftWorkDetailsChanged)
            'workDetails': WorkDetailData.listToFirestore(_workDetailsForSave),
          'postingDurationDays': _postingDurationDays,
          'hoursBeforeStart': _hoursBeforeStart,
        };
        await _firestoreService.updateTO(widget.to.id, draftUpdates,
            expectedEditRevision: _expectedEditRevision);
        if (mounted) {
          ToastHelper.showSuccess('미공개로 저장되었습니다');
          NavigationHelper.popWithChange(context);
        }
        return;
      }

      // ── 공개 시각 계산 ──────────────────────────────────────
      // 이미 공개된 TO는 수정해도 비공개로 되돌리지 않음
      DateTime? publishAt;
      bool shouldPublishImmediately =
          widget.to.isPublished || _publishMode == 'immediate';

      if (!widget.to.isPublished && _publishMode == 'scheduled') {
        // 장기: rangeStart 기준 / 단기: 첫 슬롯 날짜 기준
        // _firstSlotDate null(슬롯 없음)이면 오늘 기준으로 예약 설정
        final refDate = widget.to.isContractType
            ? (widget.to.rangeStart ?? widget.to.createdAt)
            : (_firstSlotDate ?? AppClock.now());
        // [R6 J27 D6] 기준일(저장 시각) → KST 근무일 − N일 + KST 벽시계 공개 시각 → 저장 epoch(기기 시간대 무관).
        final targetDay = Kst.dayOf(refDate).subtract(Duration(days: _publishDaysBefore));
        final at = Kst.at(targetDay, _publishTime);
        if (at == null) {
          ToastHelper.showError('공개 시간 형식이 올바르지 않습니다 (HH:mm)');
          return;
        }
        publishAt = at;
        if (publishAt.isBefore(AppClock.now())) {
          shouldPublishImmediately = true;
          publishAt = null;
          ToastHelper.showInfo('공개 예정 시간이 지나 즉시 공개로 전환됩니다');
        }
      }

      // flex TO는 슬롯 수 × 슬롯당 요구인원; contract TO는 슬롯 1개 구조이므로 합산만
      final perSlotRequired =
          _workDetails.fold<int>(0, (s, d) => s + d.requiredCount);
      // [M-15] totalSlots 스테일 방지 — 저장 직전 서버 최신값 조회 (flex TO만)
      int freshTotalSlots = widget.to.totalSlots;
      if (!widget.to.isContractType) {
        freshTotalSlots = (await readServerTotalSlots(widget.to.id)) ?? widget.to.totalSlots;
        if (!mounted) return;
      }
      final numSlots = widget.to.isContractType ? 1 : (freshTotalSlots > 0 ? freshTotalSlots : 1);
      final totalRequired = perSlotRequired * numSlots;

      // isManualClosed가 아닌 isClosed 기준 — CF 자동마감(isManualClosed=false) 포함
      final wasClosed = widget.to.isClosed;
      // 첫 공개 전환은 callablePublishTO CF로 처리 (maxActiveTOs 서버 강제)
      final shouldPublish = shouldPublishImmediately && !widget.to.isPublished;

      // workDetails(임금 포함)를 통째로 덮어씀 → 이미 확정된 지원자가 있어도
      // 슬롯의 wage 수정이 가능하다. CLAUDE.md "시급/일급 TO 레벨에서 고정" 원칙은
      // application 스냅샷(지원 시점 복사)으로 보호되나, 슬롯 기준 wage 재조회가 일어날 경우
      // 불일치 발생 가능. 확정 지원자가 있고 임금 필드가 실제 변경된 경우 WAGE-GUARD 경고 발동됨.
      // [POSTING-V2-03G.1] 업무를 건드리지 않았으면 payload에서 뺀다.
      //   서버의 확정자 guard는 값이 바뀌었는지가 아니라 `workDetails` 키가
      //   실렸는지를 본다. 늘 함께 보내던 탓에, 확정 근무자가 있는 공고는
      //   제목 한 글자만 고쳐도 '근무 조건은 수정할 수 없습니다'로 거부됐다.
      //   서버 정책은 그대로다 — 정책이 허용하는 수정을 실제로 가능하게 할 뿐이다.
      final workDetailsChanged = _hasWorkDetailsChanged();
      final updates = <String, dynamic>{
        'title': _titleController.text.trim(),
        'description': _descriptionController.text.trim(),
        if (workDetailsChanged) ...{
          'workDetails': WorkDetailData.listToFirestore(_workDetailsForSave),
          'totalRequired': totalRequired,
        },
        'hoursBeforeStart': _hoursBeforeStart,
        'publishMode': _publishMode,
        // [N6 · D296-PUB-02] 이미 공개 중이고 재개가 아닌 일반 편집에는 공개 일정 키를 **싣지 않는다**.
        //   예전에는 늘 'publishAt': null 을 보내 서버가 '예약 → 즉시 공개 전환'으로 읽고 게시 만료를
        //   '지금 + 게시기간'으로 다시 잡았다(설명만 고쳐도 만료가 밀림 · 매일 고치면 사실상 무기한).
        //   키가 없으면 서버는 기존 만료에서 원래 발행 시각을 역산한다(기간 같으면 만료 그대로 · 기간 변경이면 원래 기준 + 새 기간).
        //   공개 전(예약·즉시 전환)과 닫힌 공고 재개(wasClosed)는 예전처럼 보낸다.
        if (!widget.to.isPublished || wasClosed) ...{
          // null → CF가 FieldValue.delete() 처리; ms epoch → CF가 Timestamp 변환
          'publishAt': publishAt?.toUtc().millisecondsSinceEpoch,
          'publishDaysBefore':
              _publishMode == 'scheduled' ? _publishDaysBefore : null,
          'publishTime': _publishMode == 'scheduled' ? _publishTime : null,
        },
        // 첫 공개(shouldPublish=true)는 callablePublishTO CF가 처리 — 여기선 제외
        if (!shouldPublish) 'isPublished': shouldPublishImmediately,
        'postingDurationDays': _postingDurationDays,
        // 재개: isManualClosed=false 전달 → CF가 reopenedBy/reopenedAt/closedAt/closedBy 처리
        if (wasClosed) ...{
          'isManualClosed': false,
          'status': TOStatus.active,
        },
      };

      if (widget.to.isContractType) {
        // 고정근무는 지원마감 없음 — null → CF가 FieldValue.delete() 처리
        updates['applicationDeadline'] = null;
      }

      sentEditRevision = _expectedEditRevision;
      await _firestoreService.updateTO(widget.to.id, updates,
          expectedEditRevision: sentEditRevision);
      updateCommitted = true;

      // 첫 공개: CF callablePublishTO (maxActiveTOs 서버 강제)
      if (shouldPublish) {
        try {
          await _firestoreService.publishTO(widget.to.id);
        } on FirebaseFunctionsException catch (e) {
          // [12-06 감사3 #7] 수정(updateTO)은 이미 저장됐다 — 공개만 못 했다는 것을 함께 말한다.
          String saved(String reason) => '수정은 저장됐어요 · 공개는 못 했어요: $reason';
          // readiness 거부는 코드로 판별한다 — 서버 메시지를
          //   그대로 띄우면 `POSTING_NOT_READY:` 접두어가 샌다.
          if (PostingNotReady.parse(e) case final notReady?) {
            if (mounted) ToastHelper.showError(saved(notReady.message));
          } else if (postingPeriodEndedMessageOf(e) case final ended?) {
            // 게시 기간이 끝난 공고의 재공개 거절 — 공개 조건 일반 문구로 뭉개지 않는다.
            if (mounted) ToastHelper.showError(saved(ended));
          } else if (e.code == ApiCode.failedPrecondition) {
            // 최저임금 미달 등 서버가 보여도 되는 사유를 보냈으면 그 문장을 쓴다.
            if (mounted) ToastHelper.showError(saved(adminActionErrorMessage(e, fallback: '공개 조건을 확인해 주세요')));
          } else if (postingLimitMessageOf(e) case final limit?) {
            if (mounted) ToastHelper.showError(saved(limit));
          } else if (e.code == ApiCode.permissionDenied) {
            // [POSTING-QUOTA-42] 권한 거절은 '잠시 후 다시 시도'가 아니다.
            if (mounted) ToastHelper.showError('공고 관리 권한이 없습니다.\n공고 관리 권한이 있는 관리자에게 문의하세요.');
          } else {
            if (mounted) ToastHelper.showError('공개 전환에 실패했습니다. 잠시 후 다시 시도해주세요');
          }
          _adoptCommittedRevision(sentEditRevision);
          if (mounted) setState(() { _isSaving = false; _hasChanges = true; });
          return;
        }
        if (!mounted) return;
      }

      // ── 단기 TO: 슬롯 일괄 갱신 ──────────────────────────────
      // updateTO가 이미 커밋됐으므로 슬롯 동기화 실패는 별도 처리
      bool slotSyncFailed = false;
      if (!widget.to.isContractType) {
        try {
          // publish 설정 변경 → 슬롯별 visibleFrom 재계산
          final publishSettingsChanged =
              _publishMode != widget.to.publishMode ||
              _publishDaysBefore != (widget.to.publishDaysBefore ?? 1) ||
              _publishTime != (widget.to.publishTime ?? '14:00');

          // [PERF-L53] 두 슬롯 갱신이 각자 슬롯 전체(완전 읽기)를 다시 읽었다 — 한 번만 읽어 둘에 넘긴다.
          //   읽기 규칙(writer 쪽 완전 읽기 · 하나라도 못 읽으면 실패)과 두 쓰기의 내용·순서는 그대로다.
          //   이 화면의 표시용 슬롯 읽기(부분 파싱 허용 계약)와는 다른 읽기다 — writer 모듈이 소유한다.
          final slots = await _firestoreService.getSlotsForWrite(widget.to.id);
          if (publishSettingsChanged) {
            await _firestoreService.updateSlotsPublishSettings(
              toId: widget.to.id,
              publishMode: _publishMode,
              publishDaysBefore: _publishDaysBefore,
              publishTime: _publishTime,
              preloadedSlots: slots,
            );
          }

          // 슬롯 workDetails 항상 동기화
          // 외부(Firestore 콘솔 등)에서 hoursBeforeStart 변경 시 조건 감지 불가하므로
          // 저장 시 무조건 전체 동기화로 deadline 불일치 방지
          await _firestoreService.updateSlotsDeadlines(
            toId: widget.to.id,
            deadlineType: widget.to.deadlineType,
            hoursBeforeStart: _hoursBeforeStart,
            fixedDeadline: widget.to.deadlineType == 'FIXED_TIME' ? _fixedDeadline : null,
            newWorkDetails: _workDetails,
            preloadedSlots: slots,
          );
        } catch (e) {
          debugPrint('⚠️ 슬롯 동기화 실패 (TO는 저장됨): $e');
          slotSyncFailed = true;
        }
      }

      _firestoreService.clearCache(toId: widget.to.id);

      // 공고 수정은 이미 커밋됐다(서버 editRevision = 보낸 값 + 1). 슬롯 동기화만 실패한
      //   갈래가 이 번호를 채택하지 않아, 안내대로 '다시 저장' 하면 열 때 번호로 보내 STALE-EDIT 로 막혔다(다른 관리자 없이도).
      //   공개 실패·바깥 실패 갈래와 같은 규칙: **내가 보낸 값 + 1** 만 채택한다(서버 최신값을 읽지 않는다 — 그 사이
      //   다른 관리자가 고쳤으면 다음 저장은 여전히 충돌로 멈춘다). 입력은 화면에 그대로 남는다.
      if (slotSyncFailed) _adoptCommittedRevision(sentEditRevision);
      if (!mounted) return;
      if (slotSyncFailed) {
        ToastHelper.showWarning('공고가 수정되었으나 슬롯 동기화에 실패했습니다. 다시 저장해 주세요.');
        // 슬롯 동기화 실패 시 화면에 남아 재저장 가능하도록 팝하지 않음
        setState(() => _hasChanges = true);
      } else {
        ToastHelper.showSuccess('공고가 수정되었습니다');
        NavigationHelper.popWithChange(context);
      }
    } catch (e) {
      debugPrint('❌ TO 수정 실패: $e');
      if (mounted) {
        if (_isStaleEditConflict(e)) {
          setState(() => _isSaving = false);
          await _showStaleEditDialog();
          return;
        }
        final msg = _cfErrorMessage(e) ?? '수정에 실패했습니다';
        ToastHelper.showError(msg);
        // 수정은 커밋되고 공개만 실패했으면(한도 등) 내 수정이 승인된 버전을 기준으로 둔다.
        if (updateCommitted) _adoptCommittedRevision(sentEditRevision);
        if (mounted) setState(() => _hasChanges = true);
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  /// [POSTING-AUTH-43] 서버가 이미 받은 수정의 editRevision. null 이면 화면을 연 시점 값.
  int? _serverEditRevision;

  /// [POSTING-AUTH-43] 이 화면에서 서버 공고가 바뀌었는가(공개 실패라도 수정은 커밋됨) — 나갈 때 목록 새로고침.
  bool _serverChanged = false;

  int get _expectedEditRevision => _serverEditRevision ?? widget.to.editRevision;

  /// [impl_29 · J3 · 판정292 C292-04] 저장에 실을 공고 업무 — 같은 정체(업무·시작·끝)는 화면을 연 때의 상태를 잇고,
  ///   시간·업무를 바꾸거나 새로 넣은 업무(서버에서 새 정체)는 마감·긴급 상태를 비운다(옛 상태 이월 0).
  List<WorkDetailData> get _workDetailsForSave =>
      WorkDetailData.withStatusFrom(_workDetails, widget.to.workDetails);

  /// [POSTING-AUTH-44] 수정 커밋 뒤 공개가 실패한 경우: 다음 저장의 기준을 **내 수정이 승인된 버전**으로 둔다.
  ///   callableUpdateTO 는 editRevision 이 보낸 값과 같을 때만 저장하고 그 값 + 1 을 쓴다(STALE-EDIT 계약,
  ///   일반 편집·재개 모두). 공개(callablePublishTO)는 editRevision 을 바꾸지 않는다.
  ///   .43 은 여기서 서버의 **최신** 값을 읽었다 — 그 사이 다른 관리자가 고쳤으면 그 번호를 받아
  ///   이 화면의 오래된 입력이 그 변경을 조용히 덮었다(.44 재현). 이제 그런 경우 다음 저장이
  ///   '수정 내용 충돌'로 멈춘다. 쓰기는 다시 보내지 않는다.
  void _adoptCommittedRevision(int sentEditRevision) {
    _serverChanged = true;
    _serverEditRevision = sentEditRevision + 1;
  }

  // ============================================================
  // 슬롯 수정 저장
  // ============================================================

  Future<void> _saveSlotChanges() async {
    try {
      final slot = widget.slot!;

      // 업무별 applicationDeadline 재계산 (슬롯 수정으로 추가된 업무도 deadline 누락 방지)
      DateTime? slotDeadline;
      final updatedWorkDetails = _workDetails.map((work) {
        final parts = work.startTime.split(':');
        if (parts.length != 2) return work;
        // startTime은 항상 KST — DateTime.utc()로 생성 후 KST→UTC(-9h) 변환
        // [D296-DL-01] 근무일은 KST 달력일로 정한다 — slot.date 는 KST 자정 instant 를 기기 시간대로 읽은 값이라
        //   UTC·미국 기기에서 .day 가 하루 앞선다(마감이 하루 일찍). FormatHelper.toKstDate 는 기기 시간대와 무관하다.
        final kstDay = FormatHelper.toKstDate(slot.date);
        final deadline = Kst.midnightOf(kstDay.year, kstDay.month, kstDay.day)
            .add(Duration(hours: int.tryParse(parts[0]) ?? 0, minutes: int.tryParse(parts[1]) ?? 0))
            .subtract(Duration(hours: _hoursBeforeStart));
        return work.copyWith(applicationDeadline: deadline);
      }).toList();

      // 슬롯 레벨 마감 = 가장 이른 업무 마감
      final deadlines = updatedWorkDetails
          .map((d) => d.applicationDeadline)
          .whereType<DateTime>()
          .toList();
      if (deadlines.isNotEmpty) {
        slotDeadline = deadlines.reduce((a, b) => a.isBefore(b) ? a : b);
      }

      // 슬롯 visibleFrom 계산
      final (visibleFrom, clearVisibleFrom) = _calcSlotVisibleFrom(slot.date);

      // 공개 설정을 명시적으로 변경했을 때만 draft TO 자동 전환
      if (_slotPublishChanged && widget.to.publishMode == 'draft') {
        if (!await _applyTODraftTransition(visibleFrom)) return;
      }

      // [4H.0C-SINGLE-GUARD] updateSlotFull → callableUpdateSlotWorkDetails (서버 identity guard)
      // 옛 시간 제한 30초 유지(명세 60초).
      await AlfitApi.instance.posting.updateSlotWorkDetails({
        'toId': widget.to.id,
        'slotId': slot.id,
        // [impl_29 · J3] 같은 정체(업무·시작·끝)만 이 날짜의 현재 상태를 잇고, 시간·업무를 바꾼 새 정체는 마감·긴급을 비운다.
        'workDetails': WorkDetailData.listToCFPayload(
            WorkDetailData.withStatusFrom(updatedWorkDetails, slot.workDetails)),
        'applicationDeadlineMs': slotDeadline?.millisecondsSinceEpoch,
        'title': _slotTitleController.text.trim(),
        'visibleFromMs': visibleFrom?.millisecondsSinceEpoch,
        'clearVisibleFrom': clearVisibleFrom,
        'expectedEditRevision': slot.editRevision, // [STALE-EDIT]
      }, const ApiCallOptions(timeout: Duration(seconds: 30)));

      _firestoreService.clearCache(toId: widget.to.id);
      if (!mounted) return;
      ToastHelper.showSuccess('수정되었습니다');
      NavigationHelper.popWithChange(context);
    } catch (e) {
      debugPrint('❌ 슬롯 수정 실패: $e');
      if (mounted) {
        if (_isStaleEditConflict(e)) {
          setState(() => _isSaving = false);
          await _showStaleEditDialog();
          return;
        }
        ToastHelper.showError(_cfErrorMessage(e) ?? '수정에 실패했습니다');
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ============================================================
  // 업무 관리 — Firestore 서브컬렉션 없이 로컬 리스트만 수정 후 저장 시 반영
  // ============================================================

  /// [12-06] 이 공고의 근무 연도(KST) — 슬롯 날짜 키('YYYY-MM-DD') + 장기 시작·종료일.
  Iterable<int> get _workYears => {
        for (final k in widget.to.slotDateKeys) if (k.length >= 4) int.tryParse(k.substring(0, 4)),
        if (widget.to.startDate != null) FormatHelper.toKstDate(widget.to.startDate!).year,
        if (widget.to.endDate != null) FormatHelper.toKstDate(widget.to.endDate!).year,
      }.whereType<int>();

  Future<void> _showAddWorkDialog() async {
    final result = await WorkDetailDialog.showAddDialog(
      context: context,
      businessWorkTypes: _businessWorkTypes,
      workYears: _workYears, // [12-06] 최저시급 사전검사 = 근무 연도 기준
    );
    if (result != null && mounted) {
      // [4H.0C-DUP-01] 클라이언트 duplicate composite ID 검증
      final candidateId =
          '${result.workType!}_${result.startTime!}_${result.endTime!}';
      if (_workDetails.any((w) => w.id == candidateId)) {
        ToastHelper.showError('같은 업무와 근무 시간이 이미 있습니다.');
        return;
      }
      // [POSTING-V2-03G.1] 업무를 더하는 것만으로도 막히는 경우가 있다 —
      //   마스터 경로는 확정자가 있으면 근무 조건 변경 자체를 거부한다.
      final candidate = WorkDetailData(
        workTypeId: result.workTypeId,
        workType: result.workType!,
        workTypeIcon: result.workTypeIcon,
        workTypeColor: result.workTypeColor,
        workTypeBackgroundColor: result.workTypeBackgroundColor ?? '#E3F2FD',
        wage: result.wage!,
        wageType: result.wageType,
        requiredCount: result.requiredCount!,
        startTime: result.startTime!,
        endTime: result.endTime!,
        shiftType: result.shiftType,
        nightAllowanceApplied: result.nightAllowanceApplied,
        nightIncluded: result.nightIncluded,
        breakMinutes: result.breakMinutes,
        baseHourlyWage: result.baseHourlyWage,
        payScheduleType: result.payScheduleType,
        payScheduleDay: result.payScheduleDay,
        payScheduleTime: result.payScheduleTime,
        taxDeductionType: result.taxDeductionType,
        order: _workDetails.length,
      );
      if (!await _canApplyWorkChange([..._workDetails, candidate])) return;
      if (!mounted) return;
      setState(() {
        _hasChanges = true; // [B-4] workDetails 변경 감지
        _workDetails.add(candidate);
      });
      ToastHelper.showInfo('업무가 추가되었습니다 (저장 버튼을 눌러주세요)');
    }
  }

  Future<void> _showEditWorkDialog(WorkDetailData work) async {
    final result = await WorkDetailDialog.showEditDialog(
      context: context,
      work: work,
      businessWorkTypes: _businessWorkTypes,
      workYears: _workYears,
    );
    if (result != null && mounted) {
      // [4H.0C-DUP-02] 클라이언트 duplicate composite ID 검증 (자신 제외)
      final candidateWorkType = (result['workType'] as String?) ?? work.workType;
      final candidateStart = (result['startTime'] as String?) ?? work.startTime;
      final candidateEnd = (result['endTime'] as String?) ?? work.endTime;
      final candidateId = '${candidateWorkType}_${candidateStart}_$candidateEnd';
      if (_workDetails.where((w) => w != work).any((w) => w.id == candidateId)) {
        ToastHelper.showError('같은 업무와 근무 시간이 이미 있습니다.');
        return;
      }
      final index = _workDetails.indexOf(work);
      if (index != -1) {
        final updated = _workDetails[index].copyWith(
          workType: result['workType'],
          workTypeIcon: result['workTypeIcon'],
          workTypeColor: result['workTypeColor'],
          workTypeBackgroundColor: result['workTypeBackgroundColor'],
          wage: result['wage'],
          wageType: result['wageType'],
          requiredCount: result['requiredCount'],
          startTime: result['startTime'],
          endTime: result['endTime'],
          shiftType: result['shiftType'],
          nightAllowanceApplied: result['nightAllowanceApplied'] ?? true,
          nightIncluded: result['nightIncluded'],
          breakMinutes: result['breakMinutes'],
          baseHourlyWage: result['baseHourlyWage'],
          clearBaseHourlyWage: result['baseHourlyWage'] == null,
          payScheduleType: result['payScheduleType'],
          clearPayScheduleType: result['payScheduleType'] == null,
          payScheduleDay: result['payScheduleDay'],
          clearPayScheduleDay: result['payScheduleDay'] == null,
          payScheduleTime: result['payScheduleTime'],
          clearPayScheduleTime: result['payScheduleTime'] == null,
          taxDeductionType: result['taxDeductionType'],
          description: result['description'],
          clearDescription: result['description'] == null,
        );
        // [POSTING-V2-03G.1] 고쳐 놓고 저장에서 되돌려받지 않는다.
        final next = List<WorkDetailData>.from(_workDetails)..[index] = updated;
        if (!await _canApplyWorkChange(next)) return;
        if (!mounted) return;
        setState(() {
          _hasChanges = true; // [B-4] workDetails 변경 감지
          _workDetails[index] = updated;
        });
      }
      if (!mounted) return;
      ToastHelper.showInfo('업무가 수정되었습니다 (저장 버튼을 눌러주세요)');
    }
  }

  Future<void> _deleteWork(WorkDetailData work) async {
    final confirmed = await _showDeleteConfirmDialog(work);
    if (confirmed != true || !mounted) return;
    // [POSTING-V2-03G.1] 지원자가 걸린 업무는 삭제가 거부된다 — 목록에서 지웠다가
    //   저장에서 되살아나는 대신, 지우기 전에 알린다.
    final next = _workDetails.where((w) => w != work).toList();
    if (!await _canApplyWorkChange(next)) return;
    if (!mounted) return;
    setState(() { _hasChanges = true; _workDetails.remove(work); }); // [B-4] workDetails 변경 감지
    ToastHelper.showInfo('업무가 삭제되었습니다 (저장 버튼을 눌러주세요)');
  }

  // ============================================================
  // UI 빌드
  // ============================================================

  // PATCH-2 (ADMIN-DESIGN-5): 알림 버튼 헬퍼 — 로딩·저장 상태별 disabled 분리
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

  /// [P4.4C.1] 예약 공개 실패 안내.
  ///
  ///   §8 책임 owner: 고용주 날인·사업장 승인 같은 준비의 owner 는
  ///   `business.ownerId` 다. SubAdmin 은 그것을 스스로 해결할 수 없으므로
  ///   그 사람에게 "인감을 등록하세요" 라고 말하지 않는다 — 무엇이 모자란지만
  ///   알려 주고 해결은 사업장 관리자에게 넘긴다.

  List<Widget> _buildPublishBlockedNotice(BuildContext context) {
    final slotNotice = publishSlotBlockNotice(widget.to.publishBlockedReason);
    final blocked =
        PostingNotReady.fromCode(widget.to.publishBlockedReason);
    if (blocked == null && slotNotice == null) return const [];
    // setup owner 인가 — SubAdmin 은 아니다.
    final canSetUp = !context.read<UserProvider>().isSubAdmin;
    return [
      Container(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
        decoration: BoxDecoration(
          color: AppColors.warningBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.schedule_outlined,
                size: 18, color: AppColors.warningDark),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              child: Text(
                slotNotice ?? blocked!.blockedNotice(canSetUp: canSetUp),
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.warningDark),
              ),
            ),
          ],
        ),
      ),
      SizedBox(height: ResponsiveHelper.spacing(context, 12)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final appBarTitle = widget.isBatchMode
        ? '${widget.batchSlots!.length}개 날짜 일괄수정'
        : widget.slot != null
            ? '${widget.slot!.formattedDate} 수정'
            : '공고 수정';

    if (_isLoading) {
      // PATCH-3 (ADMIN-DESIGN-5): Scaffold → AppPageScaffold (로딩 상태)
      return AppPageScaffold(
        title: appBarTitle,
        actions: [_buildNotificationAction()],
        body: const LoadingWidget(),
      );
    }

    return PopScope(
      // 저장 진행 중에는 뒤로가기 차단
      // _saveChanges()에서 _hasChanges=false를 즉시 설정하므로 기존 canPop:!_hasChanges만으로는
      // _isSaving=true인 동안도 canPop=true가 되어 Firestore 작업 중 화면 이탈 허용됨
      canPop: !_hasChanges && !_isSaving,
      onPopInvokedWithResult: (didPop, _) async {
        // 저장 진행 중(_isSaving)에는 다이얼로그 없이 즉시 차단
        if (didPop || _isSaving) return;
        final nav = Navigator.of(context);
        final leave = await DialogHelper.showConfirm(
          context,
          title: '변경사항 취소',
          message: '저장하지 않은 변경사항이 있습니다.\n나가시겠습니까?',
          confirmText: '나가기',
          cancelText: '계속 수정',
          icon: Icons.exit_to_app_outlined,
        );
        // [POSTING-AUTH-43] 공개는 실패했어도 수정이 커밋됐으면 목록이 새 버전을 읽게 한다.
        if (leave && mounted) nav.pop(_serverChanged ? true : null);
      },
      // PATCH-4 (ADMIN-DESIGN-5): Scaffold → AppPageScaffold (메인 폼)
      child: AppPageScaffold(
        title: appBarTitle,
        actions: [
          // 저장 진행 중에는 알림 화면 이동 차단
          _buildNotificationAction(disabled: _isSaving),
        ],
        // Scaffold 는 키보드가 올라와도 bottomNavigationBar 를 올리지 않는다 — 제목 입력 중
        //   '저장하기' 가 키보드(300) 뒤에 가려졌다(320·2.0 / 360·1.0 실측). create(구현54)와 같은 방식으로 키보드 높이만큼 올린다.
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 8),
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 12),
              ),
              child: TOActionButton.save(
                onPressed: _isSaving ? null : _saveChanges,
                isLoading: _isSaving,
              ),
            ),
          ),
        ),
        body: Form(
          key: _formKey,
          child: ListView(
            // [BOTTOM-BAR-DOUBLE-COUNT] CTA 는 `bottomNavigationBar` 이고
            //   그 SafeArea 가 시스템 inset 을 처리한다. 거기까지는 맞는데,
            //   바 높이는 Scaffold 가 이미 본문에서 빼 준다 — 108dp 를 또
            //   확보하면 바를 두 번 피한다. CreateTO 와 함께 되돌린다.
            padding: ResponsiveHelper.listPadding(context),
            children: [
              // [P4.4C.1] 예약 공개가 막혔으면 그 사실을 여기서 말한다.
              //   서버가 `tos.publishBlockedReason` 에 적어 두고, 공개에
              //   성공하면 지운다. 이 자리가 관리자가 그 공고를 실제로
              //   고치러 오는 화면이다.
              ..._buildPublishBlockedNotice(context),
              if (widget.isBatchMode) ...[
                _buildBatchInfoBanner(context),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              ],
              // 슬롯 개별 공고 제목 (단일 슬롯 수정)
              if (widget.slot != null) ...[
                _buildSlotTitleField(context),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              ],
              if (!widget.isSlotMode) ...[
                TODateSelector(
                  isLongTerm: widget.to.isContractType,
                  isReadOnly: true,
                  rangeStart: widget.to.rangeStart,
                  rangeEnd: widget.to.rangeEnd,
                  displayWorkDays: widget.to.workDays,
                  contractPeriodType: widget.to.contractPeriodType,
                  workStartAvailableFrom: widget.to.workStartAvailableFrom,
                  workStartAvailableUntil: widget.to.workStartAvailableUntil,
                ),
                // 같은 뜻의 변경 불가 줄은 위 날짜 선택기 안내 한 곳으로 합쳤다(중복 제거 · 수정 가능 범위 그대로).
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                TOTitleSection(titleController: _titleController),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              ],

              TOWorkDetailsSection(
                key: _workDetailSectionKey,
                workDetailData: _workDetails,
                onAddWork: _showAddWorkDialog,
                onEditWorkData: _showEditWorkDialog,
                onDeleteWorkData: _deleteWork,
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),

              if (!widget.to.isContractType) ...[
                TODeadlineSection(
                  isLongTerm: false,
                  hoursBeforeStart: _hoursBeforeStart,
                  onHoursChanged: (h) => setState(() => _hoursBeforeStart = h),
                  fixedDeadline: _fixedDeadline,
                  onFixedDeadlineChanged: (dt) => setState(() => _fixedDeadline = dt),
                  rangeStartDate: null,
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              ],

              if (!widget.isSlotMode) ...[
                TOPublishSection(
                  publishMode: _publishMode,
                  onPublishModeChanged: (m) => setState(() => _publishMode = m),
                  publishDaysBefore: _publishDaysBefore,
                  onDaysBeforeChanged: (d) =>
                      setState(() => _publishDaysBefore = d),
                  publishTime: _publishTime,
                  onTimeChanged: (t) => setState(() => _publishTime = t),
                  previewDates: widget.to.isContractType
                      ? (widget.to.rangeStart != null ? [widget.to.rangeStart!] : [])
                      : (_firstSlotDate != null ? [_firstSlotDate!] : []),
                  isLongTerm: widget.to.isContractType,
                  postingDurationDays: _postingDurationDays,
                  onPostingDurationChanged: (d) =>
                      setState(() => _postingDurationDays = d),
                  rangeEnd: widget.to.isContractType ? widget.to.rangeEnd : null,
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),
                TODescriptionSection(controller: _descriptionController),
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
              ],

              // 슬롯 모드: 개별/일괄 슬롯 공개 설정
              if (widget.isSlotMode) ...[
                if (widget.to.publishMode == 'draft')
                  _buildDraftWarningBanner(context),
                if (widget.to.publishMode == 'draft')
                  SizedBox(height: ResponsiveHelper.spacing(context, 12)),
                TOPublishSection(
                  slotMode: true,
                  publishMode: _publishMode,
                  onPublishModeChanged: (m) => setState(() {
                    _publishMode = m;
                    _slotPublishChanged = true;
                  }),
                  publishDaysBefore: _publishDaysBefore,
                  onDaysBeforeChanged: (d) => setState(() {
                    _publishDaysBefore = d;
                    _slotPublishChanged = true;
                  }),
                  publishTime: _publishTime,
                  onTimeChanged: (t) => setState(() {
                    _publishTime = t;
                    _slotPublishChanged = true;
                  }),
                  previewDates: widget.isBatchMode
                      ? widget.batchSlots!.map((s) => s.date).toList()
                      : (widget.slot != null ? [widget.slot!.date] : []),
                  isLongTerm: false,
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
              ],

              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            ],
          ),
        ),
      ),
    );    // PopScope
  }

  Widget _buildSlotTitleField(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '이 날짜의 공고 제목',
            style: ResponsiveHelper.subtitleStyle(context)
                .copyWith(fontWeight: FontWeight.bold),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          TextFormField(
            controller: _slotTitleController,
            style: ResponsiveHelper.bodyStyle(context),
            decoration: InputDecoration(
              hintText: '이 날짜의 공고 제목을 입력하세요',
              hintStyle: ResponsiveHelper.smallStyle(
                  context, color: AppColors.grey400),
              prefixIcon: Icon(Icons.title,
                  color: theme.primaryColor,
                  size: ResponsiveHelper.iconSize(context, 22)),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.grey300)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.grey300)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide:
                      BorderSide(color: theme.primaryColor, width: 2)),
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 유틸리티 메서드
  // ============================================================

  /// GlobalKey로 등록된 섹션으로 자동 스크롤
  void _scrollToSection(GlobalKey key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = key.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(ctx,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeInOut,
          alignment: 0.1);
    });
  }

  /// FirebaseFunctionsException에서 사용자에게 표시할 메시지 추출.
  /// 안전한 코드('failed-precondition', 'invalid-argument', 'not-found')만 노출.
  String? _cfErrorMessage(Object e) {
    // [POSTING-QUOTA-42] 한도·권한 거절을 '수정에 실패했습니다'로 뭉개지 않는다(재개·편집·공개 모두 서버가 판정).
    //   한도는 CF 예외로도, 서비스가 바꾼 Exception('MAX_ACTIVE_TO_LIMIT:N')으로도 온다 — 같은 말을 한다.
    // 허용 밖 항목(TO_FIELD_NOT_ALLOWED) · 정원 · 날짜 거절 — 공고 수정 · 슬롯 단건/일괄 수정 공용.
    //   서버 문구(필드 이름이 섞인 개발 문장)를 그대로 띄우지 않고 code 로 고른 안내를 쓴다.
    if (postingInputRejectMessageOf(e) case final inputMsg?) return inputMsg;
    final raw = e.toString();
    if (raw.contains('MAX_ACTIVE_TO_LIMIT')) {
      final limitStr = raw.split(':').last.trim();
      return '진행 중인 공고가 $limitStr개를 초과할 수 없습니다';
    }
    if (e is FirebaseFunctionsException) {
      const safeCodes = ['failed-precondition', 'invalid-argument', 'not-found'];
      if (safeCodes.contains(e.code) && (e.message?.isNotEmpty ?? false)) {
        return e.message;
      }
      if (e.code == ApiCode.permissionDenied) {
        return '공고 관리 권한이 없습니다.\n공고 관리 권한이 있는 관리자에게 문의하세요.';
      }
    }
    return null;
  }

  /// [STALE-EDIT] failed-precondition + "다른 관리자" 메시지 → stale edit 충돌
  bool _isStaleEditConflict(Object e) {
    if (e is FirebaseFunctionsException && e.code == ApiCode.failedPrecondition) {
      final msg = e.message ?? '';
      return msg.contains('다른 관리자');
    }
    return false;
  }

  /// [STALE-EDIT] 충돌 다이얼로그 — 이전 화면으로 돌아가서 새로고침 유도
  Future<void> _showStaleEditDialog() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StyledDialog(
        title: '수정 내용 충돌',
        subtitle: '다른 관리자가 이미 저장했습니다',
        icon: Icons.sync_problem_rounded,
        headerColor: AppColors.warning,
        content: Text(
          '저장하는 동안 다른 관리자가 먼저 공고를 수정했습니다.\n'
          '화면을 다시 열어 최신 내용을 확인한 후 수정해 주세요.',
          style: ResponsiveHelper.bodyStyle(ctx, color: AppColors.grey700),
        ),
        actions: [
          StyledDialogButton.primary(
            text: '확인 (뒤로가기)',
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
    if (mounted) NavigationHelper.popWithChange(context);
  }

  Widget _buildBatchInfoBanner(BuildContext context) {
    final slots = widget.batchSlots!;
    final dateLabels = slots.map((s) => s.formattedDate).join(', ');
    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: AppColors.infoBg,
        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 10)),
        border: Border.all(color: AppColors.infoLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.edit_calendar_outlined,
                  size: ResponsiveHelper.iconSize(context, 16),
                  color: AppColors.infoDark),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Text(
                '${slots.length}개 날짜 일괄 수정',
                style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.infoDark)
                    .copyWith(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 6)),
          Text(
            '선택한 모든 날짜에 동일하게 적용됩니다.\n$dateLabels',
            style: ResponsiveHelper.smallStyle(context,
                color: AppColors.infoDark),
          ),
        ],
      ),
    );
  }

  /// 슬롯 날짜 기준으로 visibleFrom 계산. (visibleFrom, clearVisibleFrom) 반환
  (DateTime?, bool) _calcSlotVisibleFrom(DateTime slotDate) {
    if (_publishMode != 'scheduled') return (null, true);
    final parts = _publishTime.split(':');
    if (parts.length < 2) return (null, true);
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return (null, true);
    // DateTime.utc로 KST→UTC 명시 변환 — TZ-01(updateSlotsPublishSettings)과 동일 패턴
    // DateTime(y,m,d,h,m)은 기기 로컬 타임존 기준 → UTC 시뮬레이터에서 9시간 오차
    // DateTime.utc(y,m,d,h-9,m)은 "KST h시"를 UTC로 직접 표현 (Dart가 언더플로 자동 처리)
    // slotDate 는 KST 자정 instant 를 기기 시간대로 읽은 값 — KST 달력일로 바꿔 쓴다.
    final kstDay = FormatHelper.toKstDate(slotDate);
    var vf = DateTime.utc(
      kstDay.year, kstDay.month, kstDay.day, h - 9, m,
    ).subtract(Duration(days: _publishDaysBefore));
    // isBefore 체크: UX 안내 전용 (실제 공개는 CF 서버 시간 기준)
    if (vf.isBefore(AppClock.now().toUtc())) {
      ToastHelper.showInfo('공개 예정 시간이 지나 즉시 공개로 전환됩니다');
      return (null, true);
    }
    return (vf, false);
  }

  /// TO가 draft일 때 공개 설정에 따라 자동 전환.
  /// draft→active 한도 우회 차단 — _applyTODraftTransition 경로에서도 assertActiveTOLimit 체크
  /// 반환값: true = 전환 성공(또는 예약 설정), false = 한도 초과로 차단됨
  Future<bool> _applyTODraftTransition(DateTime? visibleFrom) async {
    if (visibleFrom == null) {
      // draft → 즉시공개(active) 전환: CF callablePublishTO (maxActiveTOs 서버 강제)
      try {
        await _firestoreService.publishTO(widget.to.id);
      } on FirebaseFunctionsException catch (fe) {
        if (mounted) {
          ToastHelper.showError(postingPeriodEndedMessageOf(fe) ?? adminActionErrorMessage(fe, fallback: '공고를 공개하지 못했어요 · 잠시 뒤 다시 시도해 주세요'));
        }
        return false;
      } on Exception catch (e) {
        if (e.toString().contains('MAX_ACTIVE_TO_LIMIT')) {
          final parts = e.toString().split(':');
          final limitStr = parts.length >= 2 ? parts.last : '4';
          if (mounted) ToastHelper.showError('진행 중인 공고가 $limitStr개를 초과할 수 없습니다');
        } else {
          if (mounted) ToastHelper.showError('공고를 공개할 수 없습니다');
        }
        return false;
      }
      if (!mounted) return false;
      if (mounted) ToastHelper.showInfo('미공개 공고가 즉시 공개로 전환되었습니다');
    } else {
      final vfK = Kst.wall(visibleFrom); // [12-06 감사3 #8] 안내 시각 = KST 벽시계(visibleFrom 은 UTC instant)
      final m = vfK.month;
      final d = vfK.day;
      final h = vfK.hour.toString().padLeft(2, '0');
      final min = vfK.minute.toString().padLeft(2, '0');
      await _firestoreService.updateTO(widget.to.id, {
        'publishMode': 'scheduled',
        'publishAt': visibleFrom.toUtc().millisecondsSinceEpoch,  // ms → CF가 Timestamp 변환
        'isPublished': false,
        'status': TOStatus.scheduled,
      }, expectedEditRevision: _expectedEditRevision);
      if (mounted) ToastHelper.showInfo('미공개 → 예약공개 전환 ($m/$d $h:$min 공개 예정)');
    }
    return true;
  }

  Widget _buildDraftWarningBanner(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 10)),
        border: Border.all(color: AppColors.warningLight),
      ),
      child: Row(
        children: [
          Icon(Icons.visibility_off_outlined,
              size: ResponsiveHelper.iconSize(context, 16),
              color: AppColors.warningDark),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              '현재 공고가 미공개 상태입니다. 공개 설정 시 자동으로 전환됩니다.',
              style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark),
            ),
          ),
        ],
      ),
    );
  }

  Future<bool?> _showDeleteConfirmDialog(WorkDetailData work) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StyledDialog(
        title: '업무 삭제',
        subtitle: '${work.workType} 업무를 삭제하시겠습니까?',
        icon: Icons.delete_outline,
        headerColor: AppColors.error,
        content: const SizedBox.shrink(),
        actions: [
          StyledDialogButton.cancel(
            onPressed: () => Navigator.pop(context, false),
          ),
          StyledDialogButton.danger(
            text: '삭제',
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
  }
}
