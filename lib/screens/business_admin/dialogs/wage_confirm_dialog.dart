// lib/screens/business_admin/dialogs/wage_confirm_dialog.dart
// 급여 확정 다이얼로그 - 탭 구조
//
// 탭 1: 미확정 (pending) → 급여 계산·확정 → calculated
// 탭 2: 확정내역 (calculated + confirmed) → 수정·취소 가능 / 최종확정은 당일명단 마감 버튼에서 일괄 처리
// 탭 3: 마감내역 (transferred) → 읽기전용

import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:provider/provider.dart';

// Models
import '../../../models/core/application_model.dart';
import '../../../models/core/attendance_model.dart';
import '../../../models/core/user_model.dart';
import '../../../models/core/wage_detail_model.dart';

// Utils
import '../../../utils/attendance_badge_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/dialog_helper.dart';
import '../../../utils/wage_calculator.dart';
import '../../../utils/work_detail_helper.dart';
import '../../../services/tax_deduction_service.dart';
import '../../../services/insurance_rate_service.dart';
import '../../../models/core/insurance_rate_model.dart';
import '../../../models/core/deduction_policy.dart';
import '../../../theme/app_colors.dart';
import '../../../widgets/common/app_checkbox.dart';
import '../../../widgets/common/app_tab_label.dart';
import '../../../widgets/common/app_empty_state.dart';
import '../../../widgets/common/common_widgets.dart';

import '../../../widgets/dialogs/wage/wage_detail_dialog.dart';
import '../../../widgets/dialogs/styled_dialog.dart';

// Providers
import '../../../providers/user_provider.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../utils/batch_outcome.dart';
import '../../../widgets/dialogs/batch_failure_list.dart';
import '../../../time/time.dart';
import '../../../api/alfit_api.dart';
import 'wage_confirm_reads.dart';
import '../../../presentation/overtime_breakdown_text.dart';
import '../../../presentation/status_tables.dart';
import '../../../presentation/wage_stage_text.dart';
import '../../../presentation/attendance_punch_text.dart';
import '../../../presentation/person_name.dart';

part 'wage_confirm_dialog_actions.dart';
part 'wage_confirm_dialog_tabs.dart';
part 'wage_confirm_dialog_sections.dart';

/// 급여 확정 다이얼로그
/// [R6 J19] 급여 정정(callableUpdateWageDetail) 거절 중 이 창이 따로 다루는 두 갈래 — 서버 사유 이름 그대로.
///   storedChanged = WAGE_CHANGED(그 사이 저장본이 바뀜 · 서버가 current 를 같이 보냄)
///   formulaMismatch = WAGE_TOTAL_MISMATCH·WAGE_NET_MISMATCH(세전/공제/실수령 산식 불일치 · expected/received)
enum WageUpdateConflict { storedChanged, formulaMismatch }

WageUpdateConflict? wageUpdateConflictOf(Object e) {
  final d = e is FirebaseFunctionsException ? e.details : null;
  final code = d is Map ? d['code'] : null;
  if (code == ApiReason.wageChanged) return WageUpdateConflict.storedChanged;
  if (code == ApiReason.wageTotalMismatch || code == ApiReason.wageNetMismatch) {
    return WageUpdateConflict.formulaMismatch;
  }
  return null;
}

const String wageStoredChangedText = '저장하지 않았습니다. 그 사이 이 급여가 바뀌었을 수 있어요. 명세를 다시 열어 최신 내용을 확인해 주세요';
const String wageFormulaMismatchText = '저장하지 않았습니다. 세전·공제·실수령 계산이 맞지 않아요. 다시 계산하거나 입력한 금액을 확인해 주세요';

class WageConfirmDialog extends StatefulWidget {
  final DateTime date;
  final String businessId;
  final String businessName;
  final List<ApplicationModel> workers;
  final Map<String, AttendanceModel> attendanceMap;
  final Map<String, UserModel> userMap;
  final Map<String, dynamic> workDetailTimeMap;
  final VoidCallback? onConfirmed;
  final VoidCallback? onClose;

  const WageConfirmDialog({
    super.key,
    required this.date,
    required this.businessId,
    required this.businessName,
    required this.workers,
    required this.attendanceMap,
    required this.userMap,
    required this.workDetailTimeMap,
    this.onConfirmed,
    this.onClose,
  });

  @override
  State<WageConfirmDialog> createState() => _WageConfirmDialogState();
}

/// [DU630b] 탭 본문 — 탭 칸이 420 × 글자 배율(TextLayout.fits · 표시 휴리스틱)보다 낮으면 같은 자식을 한 스크롤에 차례로 둔다
///   (320×640 · 2.0 에서 목록 미노출 · 하단 행동이 창 밖). 그 밖은 이전 배치(Column). 글 · 색 · 순서 · 위젯 그대로 — 배치만.
class _WageTabColumn extends StatelessWidget {
  const _WageTabColumn({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      if (TextLayout.fits(context, c.maxHeight, 420)) return Column(children: children);
      return CustomScrollView(slivers: [
        for (final w in children)
          switch (w) {
            Expanded(child: final ListView list) =>
              SliverPadding(padding: list.padding ?? EdgeInsets.zero, sliver: SliverList(delegate: list.childrenDelegate)),
            _ => SliverToBoxAdapter(child: w),
          },
      ]);
    });
  }
}

/// 표시 글은 낱말 안 WORD JOINER(TextLayout.keepWords) · 읽는 이름(semanticsLabel)과 찾는 글(toPlainText)은 원문.
TextSpan _keepSpan(String s) => TextSpan(text: TextLayout.keepWords(s), semanticsLabel: s);

/// [TEXT-LAYOUT-CONSUMER.29] 그룹 머리 한 줄(체크박스·업무·시계·'00:00 ~ 00:00'·인원)이 드는 폭(글자 배율 1.0).
const double _groupHeaderMinWidth = 260;

class _WageConfirmDialogState extends State<WageConfirmDialog> with SingleTickerProviderStateMixin {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  // ═══════════════════════════════════════════════════════════
  // 상태 변수
  // ═══════════════════════════════════════════════════════════
  
  // [R8-P3B.2] 이 화면이 FirestoreService 를 쓰던 유일한 이유가 알림 발송이었다.
  //   알림이 CF 로 가면서 더 필요하지 않다.

  late TabController _tabController;
  bool _isProcessing = false;
  bool _isInitializing = true;
  bool _hasChanges = false;
  
  // 선택 상태 (탭별로 분리)
  final Set<String> _pendingSelectedIds = {};
  final Set<String> _calculatedSelectedIds = {};
  final Set<String> _transferredSelectedIds = {};

  // [12-07 대표] 펼친 근무자 카드 — 기본은 접힘(한 줄). 선택과 무관하다.
  final Set<String> _expandedWorkerIds = {};

  // 계산된 급여 정보 캐시
  final Map<String, WageDetailModel> _calculatedWages = {};
  /// [.59→.60] 이 창에서 확정했는데 **서버가 저장한 항목을 받지 못한** 근무자(구 서버 — 응답에 breakdown 없음).
  ///   들고 있는 항목별 공제는 미리보기 값이다 — 순액이 같아도 항목이 다를 수 있어, 이 창에서는 열지 않는다.
  ///   ('수정' 이 그 낡은 항목을 저장하면 서버 확정 공제를 덮는다 — .60 C4 재현.)
  final Map<String, ({int preview, int server})> _serverDiffers = {};

  /// [.60] 보험료율 확인 상태 — null 확인 중 · true 확인됨 · false 확인 실패. 확인 전 금액을 확정 금액처럼 보이지 않는다.
  bool? _ratesFresh;
  // [Phase 2] CF callableCalculateAndConfirmWage 호출용 파라미터 캐시
  final Map<String, Map<String, dynamic>> _wageParams = {};

  // 파트+시간대 그룹별 추가 무급휴게 칩 선택 — key: workType_startTime_endTime
  final Map<String, int> _groupExtraBreakMinutes = {};

  // ── Phase 3.1 break state ──────────────────────────────────
  // 근무자별 추가 무급휴게 (석식·야식 등) — 그룹 기본값 또는 개별 override
  final Map<String, int> _workerExtraBreakMinutes = {};

  // 근무자별 적용 계약휴게 override (null = TO 기본값 사용)
  final Map<String, int> _workerAppliedScheduledBreakOverride = {};

  // 계약보다 짧게 근무하여 휴게 확인이 필요한 근무자
  final Map<String, bool> _workerBreakReviewRequired = {};

  // 관리자가 휴게를 확인/선택한 근무자
  final Map<String, bool> _workerBreakReviewed = {};

  // [Phase 3.1] 추가 무급휴게를 개별 명시한 근무자 — 그룹 변경 시 이 Set에 속한 근무자는 보호
  final Set<String> _workerAdditionalBreakOverridden = {};
  
  // 근무자 목록 (상태별 분리)
  List<ApplicationModel> _pendingWorkers = [];      // 미계산 (퇴근완료, pending)
  List<ApplicationModel> _calculatedWorkers = [];   // 계산 완료 (calculated · 근로자 비공개)
  List<ApplicationModel> _transferredWorkers = [];  // 마감 (confirmed · transferred)

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _initData();  // async지만 initState에서 호출 가능 (await 없이)
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  /// 초기 데이터 설정 (async로 변경)
  Future<void> _initData() async {
    _pendingWorkers = [];
    _calculatedWorkers = [];
    _transferredWorkers = [];

    final seenIds = <String>{};
    for (var app in widget.workers) {
      if (!seenIds.add(app.id)) continue; // 중복 entry 방어
      final attendance = widget.attendanceMap[app.id];
      if (attendance == null) continue;

      // 퇴근 완료된 근무자만
      if (attendance.checkOut == null) continue;

      // 마감내역(wageConfirmed, wageTransferred): adminConfirmed 관계없이 항상 표시
      if (attendance.wageStatus == AttendanceModel.wageConfirmed ||
          attendance.wageStatus == AttendanceModel.wageTransferred) {
        _transferredWorkers.add(app);
        continue;
      }

      // 미확정·확정내역: adminConfirmed 된 인원만
      if (attendance.adminConfirmed != true) continue;

      // 확정내역: wageCalculated(급여확정)
      if (attendance.wageStatus == AttendanceModel.wageCalculated) {
        _calculatedWorkers.add(app);
      // 미확정: wagePending만
      } else if (attendance.wageStatus == AttendanceModel.wagePending) {
        _pendingWorkers.add(app);
      }
    }

    // 미확정 탭: 이름순
    String nameOf(ApplicationModel app) => widget.userMap[app.uid]?.name ?? '';
    _pendingWorkers.sort((a, b) => nameOf(a).compareTo(nameOf(b)));

    // [.59] 보험료율을 다시 읽는다 — 앱 시작 때 한 번 읽은 값(로그인 전이면 내장값)으로 계산하면
    //   SA 가 저장한 요율과 달라 '확정할 금액' 이 서버 확정액과 갈렸다(기기: 미리보기 9,317 / 확정 9,226).
    //   기다리지 않는다(응답이 늦으면 미리보기 전체가 멈춘다) — 다 읽은 뒤 요율이 바뀌었으면 미리보기를 다시 계산한다.
    //   읽기에 실패하면 기존 캐시 그대로 — 서버가 확정 때 다시 계산하고, 확정 결과 대조가 차이를 알린다.
    final rateYear = widget.date.year;
    final ratesBefore = InsuranceRateService.ratesOrNull(rateYear)?.toMap();
    // 시간 제한을 두지 않는다 — 읽기는 성공하거나 오류로 끝나고, 그때까지는 '확인 중' 이다.
    unawaited(InsuranceRateService.loadRates().then((ok) async {
      if (!mounted) return;
      setState(() => _ratesFresh = ok);
      if (!ok || _isProcessing) return;
      if (mapEquals(ratesBefore, InsuranceRateService.ratesOrNull(rateYear)?.toMap())) return;
      await _calculateAllWages();
      if (mounted) setState(() {});
    }));
    // 급여 미리 계산 전 cache miss prefetch (중복 Firestore reads 방지)
    await _prefetchMissingWorkDetails();
    // 급여 미리 계산 (async)
    await _calculateAllWages();
    // [Phase 3.1] 휴게 확인 필요 근무자 감지 (WorkDetail 조회 후 실행)
    _detectAllBreakReviews();

    // 확정내역 탭: 금액 높은순 (계산 완료 후 정렬 — 이상값 빠른 탐지)
    _calculatedWorkers.sort((a, b) {
      final wA = _calculatedWages[a.id]?.effectiveNetWage ?? 0;
      final wB = _calculatedWages[b.id]?.effectiveNetWage ?? 0;
      return wB.compareTo(wA);
    });

    // 계산 완료 후 UI 갱신 + 초기화 플래그 해제
    if (mounted) {
      setState(() { _isInitializing = false; });
      // 미확정이 비어있으면 데이터 있는 탭으로 자동 이동 (첫 방문자 혼란 방지)
      if (_pendingWorkers.isEmpty && _calculatedWorkers.isNotEmpty) {
        _tabController.animateTo(1);
      } else if (_pendingWorkers.isEmpty && _calculatedWorkers.isEmpty && _transferredWorkers.isNotEmpty) {
        _tabController.animateTo(2);
      }
    }
  }

  /// 파트+시간대 그룹 키 생성
  String _getGroupKey(ApplicationModel app) =>
      '${app.selectedWorkType}_${app.startTime}_${app.endTime}';

  /// initState 시점 cache miss workDetail 일괄 prefetch
  /// 동일 (toId, slotId)를 공유하는 N명이 있어도 Firestore 쿼리 1회로 제한
  Future<void> _prefetchMissingWorkDetails() async {
    final allWorkers = [..._pendingWorkers, ..._calculatedWorkers, ..._transferredWorkers];
    final toPrefetch = <({String toId, String slotId})>{};
    for (final app in allWorkers) {
      if (WorkDetailHelper.resolve(app, widget.workDetailTimeMap) == null &&
          app.toId != null && app.toId!.isNotEmpty) {
        toPrefetch.add((toId: app.toId!, slotId: app.slotId ?? ''));
      }
    }
    if (toPrefetch.isEmpty) return;
    await Future.wait(toPrefetch.map((pair) async {
      try {
        final rawWorkDetails = (await readWageWorkDetails(toId: pair.toId, slotId: pair.slotId)).raw;
        String n(String? t) => (t ?? '').length >= 5 ? t!.substring(0, 5) : (t ?? '');
        for (final wd in rawWorkDetails) {
          final wdMap = Map<String, dynamic>.from(wd as Map);
          final wdType = wdMap['workType'] as String? ?? '';
          final key = '${wdType}_${n(wdMap['startTime'] as String?)}_${n(wdMap['endTime'] as String?)}';
          widget.workDetailTimeMap.putIfAbsent(key, () => wdMap);
        }
      } catch (e) {
        debugPrint('⚠️ WorkDetail prefetch 실패 (toId=${pair.toId}): $e');
      }
    }));
  }

  /// [.60] 앱이 확인한 금액·공제 — 서버(후보 CWX)는 지금 계산한 값과 다르면 **저장 전에** 거절한다(구 서버는 이 값을 무시).
  static Map<String, int> _expectedOf(WageDetailModel w) => {
        'netWage': w.effectiveNetWage,
        'totalAmount': w.totalAmount,
        'nationalPensionDeduction': w.nationalPensionDeduction,
        'healthInsuranceDeduction': w.healthInsuranceDeduction,
        'ltcInsuranceDeduction': w.ltcInsuranceDeduction,
        'employmentInsuranceDeduction': w.employmentInsuranceDeduction,
        'incomeTaxDeduction': w.incomeTaxDeduction,
        'retroactiveDeduction': w.retroactiveDeduction,
      };

  /// [.60] 서버가 준 항목(저장한 그 버전 또는 거절하며 알려 준 최신 계산)으로 표시 모델을 맞춘다 — 항목을 섞지 않는다.
  static WageDetailModel _withBreakdown(WageDetailModel w, Map b) {
    int v(String k) => (b[k] as num?)?.toInt() ?? 0;
    return w.copyWith(
      netWage: v('netWage'),
      totalAmount: v('totalAmount'),
      nationalPensionDeduction: v('nationalPensionDeduction'),
      healthInsuranceDeduction: v('healthInsuranceDeduction'),
      ltcInsuranceDeduction: v('ltcInsuranceDeduction'),
      employmentInsuranceDeduction: v('employmentInsuranceDeduction'),
      incomeTaxDeduction: v('incomeTaxDeduction'),
      retroactiveDeduction: v('retroactiveDeduction'),
    );
  }

  /// [.60] 보험료율 확인 상태 띠 — 확인 전·실패 때 표시 금액이 확정 금액이 아님을 말한다.
  Widget _buildRatesBanner(BuildContext context) {
    // [12-05 연도별 기준값] 그 근무 연도의 요율이 없으면 다른 해 값으로 대신 계산하지 않는다 — 공제 있는 급여는
    //   미리보기가 비고 서버도 확정을 거절한다(INSURANCE_RATES_UNAVAILABLE). 이유를 여기서 먼저 말한다.
    final missingYear = _ratesFresh == true && InsuranceRateService.ratesOrNull(widget.date.year) == null;
    if (_ratesFresh == true && !missingYear) return const SizedBox.shrink();
    if (missingYear) {
      return Container(
        width: double.infinity,
        color: AppColors.warning.withValues(alpha: 0.12),
        padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 16), vertical: ResponsiveHelper.spacing(context, 8)),
        child: Text(
          TextLayout.keepWords('${widget.date.year}년 보험료·세율 기준 미등록 · 공제가 있는 급여는 등록 뒤 계산'),
          style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark),
        ),
      );
    }
    final checking = _ratesFresh == null;
    return Container(
      width: double.infinity,
      color: AppColors.warning.withValues(alpha: 0.12),
      padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16), vertical: ResponsiveHelper.spacing(context, 8)),
      child: Text(
        TextLayout.keepWords(checking
            ? '보험료율 확인 중 · 금액은 아직 확정 전'
            : '보험료율 확인 실패 · 금액은 참고용'),
        style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark),
      ),
    );
  }

  /// 전체 급여 계산 — Future.wait으로 병렬 처리
  Future<void> _calculateAllWages() async {
    final allWorkers = [..._pendingWorkers, ..._calculatedWorkers, ..._transferredWorkers];
    final results = await Future.wait(
      allWorkers.map((app) async {
        final extra = _workerExtraBreakMinutes[app.id] ?? 0;
        final wage = await _calculateWageForWorker(app, extraBreakMinutes: extra);
        return (id: app.id, wage: wage);
      }),
    );
    for (final r in results) {
      if (r.wage != null) _calculatedWages[r.id] = r.wage!;
    }
  }

  /// workDetailTimeMap에서 예정 휴게시간 조회
  int _getScheduledBreakMinutes(ApplicationModel app) =>
      WorkDetailHelper.breakMinutes(WorkDetailHelper.resolve(app, widget.workDetailTimeMap));

  // ── Phase 3.1: Break Review ──────────────────────────────────

  /// 계약보다 짧게 근무하여 휴게 확인이 필요한지 판단
  ///
  /// 조건: scheduledBreakMinutes > 0 AND actualPresence < scheduledPresence
  ///
  /// "휴게를 안 썼다"는 의미가 아님.
  /// "계약 기간 전체를 근무하지 않았으므로 계약 휴게 전체 공제 여부 확인 필요"
  bool _isBreakReviewRequired(ApplicationModel app) {
    final scheduledBreak = _getScheduledBreakMinutes(app);
    if (scheduledBreak == 0) return false;
    final attendance = widget.attendanceMap[app.id];
    if (attendance?.checkIn == null || attendance?.checkOut == null) return false;
    final effStart = WorkDetailHelper.effectiveStart(app, widget.workDetailTimeMap);
    final effEnd = WorkDetailHelper.effectiveEnd(app, widget.workDetailTimeMap);
    final scheduledPresence = WageCalculator.elapsedMinutes(effStart, effEnd);
    final actualPresence = WageCalculator.elapsedMinutes(attendance!.checkIn!, attendance.checkOut!);
    return actualPresence < scheduledPresence;
  }

  /// 미확정 근무자 전체 break review 상태 감지 (initData 후 호출)
  void _detectAllBreakReviews() {
    for (final app in _pendingWorkers) {
      final required = _isBreakReviewRequired(app);
      _workerBreakReviewRequired[app.id] = required;
      // 이미 override를 설정한 근무자는 reviewed로 간주
      if (required && _workerAppliedScheduledBreakOverride.containsKey(app.id)) {
        _workerBreakReviewed[app.id] = true;
      }
    }
  }

  /// 근무자가 실제로 누른 시각이 급여 적용 시각과 다를 때만 함께 보여준다.
  ///
  /// 이 화면은 지금까지 급여에 적용되는 시각만
  /// 보여줬다. 그런데 사업장 근태 기준이 적용되면 09:06에 누른 출근이 09:30으로,
  /// 18:30에 누른 퇴근이 18:00으로 계산된다. 금액을 확정하는 자리에서 그 차이를
  /// 볼 수 없으면, 관리자는 실제 근무를 확인할 근거도 보정할 이유도 알 수 없다.
  /// 규칙을 바꾸지 않고 판단할 정보만 되돌려 놓는다.
  ///
  /// 같으면 아무것도 그리지 않는다 — 같은 값을 두 줄로 반복하지 않는다.
  /// 적용 시각이 기준이라는 사실이 흐려지지 않도록 보조 정보로만 둔다.
  Widget _buildPunchDivergenceRow(
    BuildContext context,
    AttendanceModel? attendance,
  ) {
    if (attendance == null) return const SizedBox.shrink();
    // [12-07 대표] 설명 어구 대신 실제 시각만 짧게 — 위 줄(적용 시각 · 실근무)이 계산 기준이고, 이 줄은 '실제'라는 이름으로 구분된다.
    // [B9] 비교·문구는 공용 AttendancePunchText.actualLine 하나(관리자 근태 창과 같다).
    final actualText = AttendancePunchText.actualLine(
      checkIn: attendance.checkIn,
      checkOut: attendance.checkOut,
      originalCheckIn: attendance.originalCheckIn,
      originalCheckOut: attendance.originalCheckOut,
    );
    if (actualText == null) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 3)),
      child: Row(
        children: [
          Icon(Icons.history, size: 12, color: AppColors.grey400),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Expanded(
            child: Text(
              actualText,
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// 근무자별 실제 적용 계약휴게 (override 없으면 TO 기본값)
  int _getAppliedScheduledBreak(ApplicationModel app) =>
      _workerAppliedScheduledBreakOverride[app.id] ?? _getScheduledBreakMinutes(app);

  /// 근무자별 추가 무급휴게
  int _getAdditionalBreak(ApplicationModel app) =>
      _workerExtraBreakMinutes[app.id] ?? 0;

  /// 근무자별 총 effective break
  int _getEffectiveBreak(ApplicationModel app) =>
      _getAppliedScheduledBreak(app) + _getAdditionalBreak(app);

  // ── [Phase 3.1] break review gate (공통 헬퍼) ──────────────

  /// batch/individual/all confirm 공통 게이트: reviewRequired && 미검토 → false
  bool _breakReviewGatePassed(String appId) =>
      !(_workerBreakReviewRequired[appId] == true && _workerBreakReviewed[appId] != true);

  /// 적용 계약휴게 + 추가 무급휴게 동시 설정 (review 완료 처리 포함)
  Future<void> _setWorkerBreakComponents(ApplicationModel app, int appliedScheduledBreak, int additionalBreak) async {
    setState(() {
      _workerAppliedScheduledBreakOverride[app.id] = appliedScheduledBreak;
      _workerBreakReviewed[app.id] = true;
      _workerAdditionalBreakOverridden.add(app.id);
      _workerExtraBreakMinutes[app.id] = additionalBreak;
    });
    final wage = await _calculateWageForWorker(app, extraBreakMinutes: additionalBreak, forceRecalculate: true);
    if (!mounted) return;
    setState(() {
      if (wage != null) _calculatedWages[app.id] = wage;
    });
  }

  /// 그룹 추가 공제 시간 변경 — explicit override 근무자는 보호됨
  Future<void> _setGroupBreak(List<ApplicationModel> groupWorkers, int extraMinutes) async {
    // groupWorkers는 putIfAbsent().add() 로 생성 — 최소 1개 보장, .first 안전
    final key = _getGroupKey(groupWorkers.first);
    // [Phase 3.1] override marker 있는 근무자 제외 — 개별 설정 보호
    final toUpdate = groupWorkers
        .where((a) =>
            _pendingSelectedIds.contains(a.id) &&
            !_workerAdditionalBreakOverridden.contains(a.id))
        .toList();

    setState(() {
      _groupExtraBreakMinutes[key] = extraMinutes;
      for (final app in toUpdate) {
        _workerExtraBreakMinutes[app.id] = extraMinutes;
      }
    });

    // 급여 병렬 계산 후 한 번에 반영
    final results = await Future.wait(
      toUpdate.map((app) async {
        final wage = await _calculateWageForWorker(app, extraBreakMinutes: extraMinutes, forceRecalculate: true);
        return (id: app.id, wage: wage);
      }),
    );
    if (!mounted) return;
    setState(() {
      for (final r in results) {
        if (r.wage != null) _calculatedWages[r.id] = r.wage!;
      }
    });
  }

  /// 근무자 체크박스 토글 — 신규 선택 시 그룹 칩 값 동기화 및 급여 재계산
  Future<void> _handleWorkerCheckboxTap(ApplicationModel app, Set<String> selectedIds) async {
    final wasSelected = selectedIds.contains(app.id);
    setState(() {
      if (wasSelected) {
        selectedIds.remove(app.id);
      } else {
        selectedIds.add(app.id);
      }
    });
    if (!wasSelected) {
      final groupKey = _getGroupKey(app);
      final groupExtra = _groupExtraBreakMinutes[groupKey] ?? 0;
      if (groupExtra > 0) {
        final wage = await _calculateWageForWorker(app, extraBreakMinutes: groupExtra, forceRecalculate: true);
        if (!mounted) return;
        setState(() {
          _workerExtraBreakMinutes[app.id] = groupExtra;
          if (wage != null) _calculatedWages[app.id] = wage;
        });
      }
    }
  }

  /// 개별 급여 계산 (async로 변경)
  Future<WageDetailModel?> _calculateWageForWorker(
    ApplicationModel app, {
    int extraBreakMinutes = 0,
    bool forceRecalculate = false,
  }) async {
    final attendance = widget.attendanceMap[app.id];
    if (attendance == null || attendance.checkIn == null || attendance.checkOut == null) {
      return null;
    }

    // 이미 계산된 급여가 있으면 그것 사용 (calculated 상태), 강제 재계산 시 제외
    // 단, 미확정 급여는 TO 수정으로 effective 스케줄 시간이 달라진 경우 캐시 무효화 → 재계산
    if (!forceRecalculate && attendance.wageDetail != null) {
      // 1차 확정된 급여는 TO 수정과 무관하게 보존
      if (attendance.wageDetail!.isCalculated) return attendance.wageDetail;
      // 미확정: TO 수정으로 스케줄 시간이 변경된 경우 캐시 무효화
      final effStart = WorkDetailHelper.effectiveStart(app, widget.workDetailTimeMap);
      final effEnd = WorkDetailHelper.effectiveEnd(app, widget.workDetailTimeMap);
      if (effStart == app.startTime && effEnd == app.endTime) {
        return attendance.wageDetail;
      }
      debugPrint('⚠️ TO 수정 감지(미확정): ${app.startTime}→$effStart, ${app.endTime}→$effEnd → 재계산');
    }
    
    // 스케줄 시간: workDetailTimeMap 우선 (TO 수정 반영) → app 필드 폴백
    final scheduledStart = WorkDetailHelper.effectiveStart(app, widget.workDetailTimeMap);
    final scheduledEnd = WorkDetailHelper.effectiveEnd(app, widget.workDetailTimeMap);
    // 파트전환 대비: 체크인 시점 스냅샷 우선 → 전환 전 날짜는 구 임금으로 정확히 계산
    final baseWage = attendance.snapshotWage ?? app.wage;

    // ✅ wageType, breakMinutes, nightAllowanceApplied, nightIncluded는 workDetailTimeMap에서 먼저 확인
    // [W-5] 초기값: app.wageType 우선 — TO 없이 직접 채용된 경우에도 application에 저장된 wageType 사용
    // 'hourly' 하드코딩 폴백이면 daily 근무자 급여 계산 오류 발생
    String wageType = app.wageType ?? 'hourly';
    int breakMinutes = 0;
    bool nightAllowanceApplied = true;
    bool nightIncluded = false;
    int? baseHourlyWage;
    String taxDeductionType = InsuranceRateModel.typeNone;

    // 1순위: 이미 로드된 workDetailTimeMap에서 가져오기
    // composite key(workDetailId) 우선, 없으면 workType(selectedWorkType) 폴백
    final detail = WorkDetailHelper.resolve(app, widget.workDetailTimeMap);

    if (detail != null) {
      wageType = WorkDetailHelper.wageType(detail);
      breakMinutes = WorkDetailHelper.breakMinutes(detail);
      nightAllowanceApplied = WorkDetailHelper.nightAllowanceApplied(detail);
      nightIncluded = WorkDetailHelper.nightIncluded(detail);
      baseHourlyWage = WorkDetailHelper.baseHourlyWage(detail);
      taxDeductionType = WorkDetailHelper.taxDeductionType(detail);
      debugPrint('✅ WorkDetail 캐시 사용: wageType=$wageType, taxDeductionType=$taxDeductionType');
    }
    // 2순위: Firestore 문서에서 직접 조회 (슬롯 우선 → TO 폴백)
    else if (app.toId != null && app.toId!.isNotEmpty) {
      try {
        // 슬롯 수정이 TO 템플릿과 다를 수 있으므로 슬롯 문서를 우선 조회(없으면 TO 문서)
        final (raw: rawWorkDetails, :source) = await readWageWorkDetails(toId: app.toId!, slotId: app.slotId);

        for (var wd in rawWorkDetails) {
          final wdMap = Map<String, dynamic>.from(wd as Map);
          final wdType = wdMap['workType'] as String? ?? '';
          final wdComposite = '${wdType}_${wdMap['startTime'] ?? ''}_${wdMap['endTime'] ?? ''}';
          if (wdType == app.selectedWorkType || wdComposite == app.workDetailId) {
            wageType = wdMap['wageType'] ?? 'hourly';
            breakMinutes = wdMap['breakMinutes'] ?? 0;
            nightAllowanceApplied = wdMap['nightAllowanceApplied'] ?? true;
            nightIncluded = wdMap['nightIncluded'] as bool? ?? false;
            baseHourlyWage = (wdMap['baseHourlyWage'] as num?)?.toInt();
            taxDeductionType = wdMap['taxDeductionType'] as String? ?? InsuranceRateModel.typeNone;
            debugPrint('✅ WorkDetail Firestore 조회($source): wageType=$wageType, taxDeductionType=$taxDeductionType');
            break;
          }
        }
      } catch (e) {
        debugPrint('⚠️ WorkDetail 조회 실패: $e');
        // 폴백: 이미 저장된 wageDetail의 scheduledBreakMinutes 사용 (0보다 큰 경우)
        // WorkDetail 조회 실패 시 0이 전달되면 CF에서 실제 breakMinutes로 대체하지만
        // Flutter 미리보기 계산은 오차가 생기므로 이전 값을 재사용한다.
        final prevSchedBreak = attendance.wageDetail?.scheduledBreakMinutes ?? 0;
        if (prevSchedBreak > 0) {
          breakMinutes = prevSchedBreak;
          debugPrint('ℹ️ scheduledBreakMinutes 폴백: wageDetail에서 $prevSchedBreak분 사용');
        }
      }
    } else {
      // toId=null인 지원서(TO 없이 직접 채용된 경우)는 WorkDetail 조회를 건너뛰고,
      // wageType은 app.wageType 초기값(위에서 설정), breakMinutes=0 기본값으로 계산된다.
      debugPrint('⚠️ WorkDetail 조회 불가: toId=${app.toId}, workDetailId=${app.workDetailId}');
    }

    // 파트전환 대비: 체크인 시점 snapshotWageType이 있으면 WorkDetail 해상도 결과보다 우선 적용
    // 전환 전 날짜 출근 기록은 당시 wageType(예: daily)으로 계산해야 함
    if (attendance.snapshotWageType != null) {
      wageType = attendance.snapshotWageType!;
    }

    try {
      // [Phase 3.1] break 구조: appliedScheduledBreak + additionalBreak = effectiveBreak
      // appliedScheduledBreak: 계약 휴게 중 실제 적용 (관리자 확정값, override 없으면 TO 기본값)
      // additionalBreak: 추가 무급휴게 (석식·야식 등, extraBreakMinutes 파라미터)
      final appliedSchedBreak = _workerAppliedScheduledBreakOverride[app.id] ?? breakMinutes;
      final additionalBreak = extraBreakMinutes; // 그룹칩 또는 개별 override
      final effectiveBreak = appliedSchedBreak + additionalBreak;

      // [Phase 3.1] CF callableCalculateAndConfirmWage 호출용 파라미터 캐싱 (break 상세 포함)
      _wageParams[app.id] = {
        'wageType': wageType,
        'baseWage': baseWage,
        'workDate': FormatHelper.formatDateISO(widget.date),
        'scheduledStart': scheduledStart,
        'scheduledEnd': scheduledEnd,
        'actualStart': Kst.trimToHm(attendance.checkIn!),
        'actualEnd': Kst.trimToHm(attendance.checkOut!),
        'breakMinutes': effectiveBreak,
        'scheduledBreakMinutes': breakMinutes,          // TO 기준값 (OT 계산 기준)
        'appliedScheduledBreakMinutes': appliedSchedBreak, // 실제 적용 계약휴게
        'additionalBreakMinutes': additionalBreak,          // 추가 무급휴게
        'nightAllowanceApplied': nightAllowanceApplied,
        'nightIncluded': nightIncluded,
        'additionalAmount': 0,
        if (baseHourlyWage != null) 'baseHourlyWage': baseHourlyWage,
        'taxDeductionType': taxDeductionType,
      };

      final base = WageCalculator.calculate(
        wageType: wageType,
        baseWage: baseWage,
        workDate: widget.date,
        scheduledStart: scheduledStart,
        scheduledEnd: scheduledEnd,
        actualStart: attendance.checkIn!,
        actualEnd: attendance.checkOut!,
        breakMinutes: effectiveBreak,
        scheduledBreakMinutes: breakMinutes, // TO 기준값 (OT threshold 계산용)
        nightAllowanceApplied: nightAllowanceApplied,
        nightIncluded: nightIncluded,
        baseHourlyWage: baseHourlyWage,
      );

      return TaxDeductionService.applyDeduction(
        base: base,
        taxDeductionType: taxDeductionType,
        workYear: widget.date.year,
      );
    } catch (e) {
      debugPrint('❌ 급여 계산 실패 (${app.id}): $e');
      _wageParams.remove(app.id); // 계산 실패 시 불완전한 파라미터 제거
      return null;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 급여 확정 처리 (pending → calculated)
  // ═══════════════════════════════════════════════════════════

  /// 전체 미확정 인원 일괄 확정
  Future<void> _confirmAllPending() async {
    if (_isProcessing || _isInitializing || _pendingWorkers.isEmpty) return;
    setState(() {
      _pendingSelectedIds
        ..clear()
        ..addAll(_pendingWorkers.map((app) => app.id));
    });
    await _confirmWages();
  }

  Future<void> _confirmWages() async {
    if (_isProcessing) return;
    if (_pendingSelectedIds.isEmpty) {
      ToastHelper.showWarning('급여 계산할 인원을 선택해 주세요');
      return;
    }
    setState(() => _isProcessing = true);
    try {
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: WageStageText.calculate,
      message: '선택한 ${_pendingSelectedIds.length}명의 급여를 계산할까요?\n${WageStageText.closeDisclosure}',
      confirmText: '계산',
    );
    if (confirmed != true || !mounted) return;

    // ── [Phase 3.1] 휴게 미확인 근무자 게이트 (_breakReviewGatePassed 공통 헬퍼) ──
    final unreviewedWorkers = _pendingSelectedIds.where((id) => !_breakReviewGatePassed(id)).toList();
    if (unreviewedWorkers.isNotEmpty && mounted) {
      final names = unreviewedWorkers
          .map((id) => widget.workers.where((w) => w.id == id).firstOrNull)
          .where((app) => app != null)
          .map((app) => PersonName.worker(widget.userMap[app!.uid]?.name))
          .join(', ');
      await DialogHelper.showAlert(
        context,
        title: '휴게시간 확인 필요',
        message: '$names\n\n카드의 휴게 확인을 마친 뒤 다시 계산해 주세요.',
      );
      setState(() => _isProcessing = false);
      return;
    }
    // ────────────────────────────────────────────────────────────

    final adminUid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;

    // ── payScheduleType 일괄 프리패치 (병렬) ──────────────────
      //   8일차 확인과 서로 독립이다 — 예전에는 8일차 확인·경고 뒤에 차례로 읽었다.
      //   서버는 이 값을 지원서·계약서 다음의 보조값으로만 쓴다. 각 조회는 실패를 스스로 삼킨다(null).
      final payScheduleCache = <String, (String?, int?)>{};
      final payScheduleFetch = Future.wait(_pendingSelectedIds.map((appId) async {
        final app = widget.workers.where((w) => w.id == appId).firstOrNull;
        if (app == null || app.toId == null) return;
        final detail = WorkDetailHelper.resolve(app, widget.workDetailTimeMap);
        if (detail != null && detail['payScheduleType'] != null) return;
        payScheduleCache[appId] = await _fetchPayScheduleType(app);
      }));

    // ── 8일 소급 사전 체크 (병렬) ──────────────────────────────
      final day8AppIds = _pendingSelectedIds.where((id) {
        final w = _calculatedWages[id];
        final att = widget.attendanceMap[id];
        return w != null && att != null &&
            w.taxDeductionType == InsuranceRateModel.typeDailyAuto8;
      }).toList();
      final day8AllResults = <String, WageDetailModel>{};
      final day8Previews = <String, WageDetailModel>{};
      if (day8AppIds.isNotEmpty) {
        final results = await Future.wait(
          day8AppIds.map((id) => _checkAndApplyRetroactive(
              widget.attendanceMap[id]!, _calculatedWages[id]!)),
        );
        for (int i = 0; i < day8AppIds.length; i++) {
          day8AllResults[day8AppIds[i]] = results[i];
          if (results[i].retroactiveDeduction > 0) {
            day8Previews[day8AppIds[i]] = results[i];
          }
        }
      }

      if (day8Previews.isNotEmpty && mounted) {
        // _isProcessing을 false로 내리지 않음 — 다이얼로그 중 버튼 재진입 방지
        final day8Confirmed = await _showDay8RetroactiveWarning(
          day8Previews.entries.map((e) {
            final app = widget.workers.where((w) => w.id == e.key).firstOrNull;
            final user = app != null ? widget.userMap[app.uid] : null;
            return (
              name: PersonName.worker(user?.name),
              retroactive: e.value.retroactiveDeduction,
              gross: e.value.totalAmount,
              net: e.value.effectiveNetWage,
            );
          }).toList(),
        );
        // 경고 다이얼로그 취소 시 _isProcessing 고착 방지 — finally에 도달하지 않으므로 직접 복원
        if (!day8Confirmed || !mounted) {
          setState(() => _isProcessing = false);
          return;
        }
      }
      // ────────────────────────────────────────────────────────────

      // ── payScheduleType 일괄 프리패치 (병렬) ──────────────────
      //   위 8일차 확인이 시작될 때 함께 출발했다 — 여기서는 끝나기만 기다린다.
      await payScheduleFetch;

      // ── CF 확정 병렬 실행 ─────────────────────────────────────
      // [12-07 D4-1] 근무자별 실패는 서버 사유를 이름 옆에 남긴다(마감 경로와 같은 '이름 · 사유' 꼴).
      //   예전엔 예외를 버리고 이름만 남겨 '휴게시간이 실제 근무 시간보다 길어요' 같은 사유가 화면에서 사라졌다.
      var anyMayHaveApplied = false;
      final cfResults = await Future.wait(_pendingSelectedIds.map((appId) async {
        final attendance = widget.attendanceMap[appId];
        final app = widget.workers.where((w) => w.id == appId).firstOrNull;
        final wage = day8AllResults[appId] ?? _calculatedWages[appId];

        if (wage == null || attendance == null) {
          return (
            success: false,
            appId: appId,
            wage: null as WageDetailModel?,
            failedName: '${PersonName.worker(widget.userMap[app?.uid]?.name)} · 급여 계산이 끝나지 않았어요',
          );
        }

        try {
          final detail = app != null
              ? WorkDetailHelper.resolve(app, widget.workDetailTimeMap)
              : null;
          String? payScheduleType = detail?['payScheduleType'] as String?;
          int? payScheduleDay = (detail?['payScheduleDay'] as num?)?.toInt();

          if (payScheduleType == null) {
            final cached = payScheduleCache[appId];
            if (cached != null) {
              payScheduleType = cached.$1;
              payScheduleDay = cached.$2;
            }
          }

          final yearMonth = _toYearMonth(attendance.workDate);
          final calculatedWage = wage.copyWith(
            calculatedBy: adminUid,
            calculatedAt: AppClock.now(),
            payScheduleType: payScheduleType ?? wage.payScheduleType,
            payScheduleDay: payScheduleDay ?? wage.payScheduleDay,
          );

          var params = _wageParams[appId];
          if (params == null && app != null) {
            // early return(isCalculated)으로 _wageParams 미설정된 경우 — 재계산으로 복원
            await _calculateWageForWorker(app, extraBreakMinutes: _workerExtraBreakMinutes[app.id] ?? 0, forceRecalculate: true);
            params = _wageParams[appId];
          }
          if (params == null) {
            return (success: false, appId: appId, wage: null as WageDetailModel?, failedName: '${PersonName.worker(widget.userMap[app?.uid]?.name)} · 급여 계산이 끝나지 않았어요');
          }
          final result = await AlfitApi.instance.wage.calculateAndConfirmWage({
            ...params,
            'attendanceId': attendance.id,
            'yearMonth': yearMonth,
            if (payScheduleType != null) 'payScheduleType': payScheduleType,
            if (payScheduleDay != null) 'payScheduleDay': payScheduleDay,
            'expectedBreakdown': _expectedOf(calculatedWage),
          });
          final serverNetWage = (result['effectiveNetWage'] as num?)?.toInt()
              ?? calculatedWage.effectiveNetWage;
          final breakdown = result['breakdown'];
          if (breakdown is! Map) {
            // 구 서버 — 저장한 항목을 받지 못했다(순액만).
            _serverDiffers[appId] = (preview: calculatedWage.effectiveNetWage, server: serverNetWage);
          }
          // 서버 재계산 결과로 UI 상태 보정 — SERVER RESULT IS AUTHORITATIVE
          final reconciledWage = (breakdown is Map ? _withBreakdown(calculatedWage, breakdown) : calculatedWage.copyWith(
            netWage: serverNetWage,
            totalAmount: (result['totalAmount'] as num?)?.toInt(),
          )).copyWith(
            nightMinutes: (result['nightMinutes'] as num?)?.toInt(),
            nightAmount: (result['nightAmount'] as num?)?.toInt(),
          );

          // [R8-P3B.2] 소급공제 안내는 callableCalculateAndConfirmWage 가 보낸다.
          //   금액을 계산한 쪽이 알리는 쪽이기도 해야 한다 — 응답을 받아
          //   조건을 보고 알림 callable 을 다시 부르면 그 사이 앱이 죽었을 때
          //   공제 사실이 전달되지 않는다.

          return (
            success: true,
            appId: appId,
            wage: reconciledWage,
            failedName: null as String?,
          );
        } catch (e) {
          debugPrint('❌ 급여 확정 실패 ($appId): $e');
          if (wageActionMayHaveApplied(e)) anyMayHaveApplied = true;
          return (
            success: false,
            appId: appId,
            wage: null as WageDetailModel?,
            failedName: '${PersonName.worker(widget.userMap[app?.uid]?.name)} · ${wageActionErrorMessage(e, action: WageStageText.calculate)}',
          );
        }
      }));

      // 결과 집계
      int successCount = 0;
      int failCount = 0;
      final confirmedIds = <String>{};
      final failedNames = <String>[];
      for (final r in cfResults) {
        if (r.success) {
          successCount++;
          confirmedIds.add(r.appId);
          if (r.wage != null) _calculatedWages[r.appId] = r.wage!;
        } else {
          failCount++;
          if (r.failedName != null) failedNames.add(r.failedName!);
        }
      }

      if (successCount == 0 && anyMayHaveApplied) {
        // 이미 처리됨 · 결과 모름 — 저장본이 바뀌었을 수 있으니 부모 목록을 다시 읽게 한다.
        _hasChanges = true;
        widget.onConfirmed?.call();
      }
      if (successCount > 0) {
        _hasChanges = true;
        widget.onConfirmed?.call();
        if (!mounted) return;
        final differed = confirmedIds.where((id) {
          final d = _serverDiffers[id];
          return d != null && d.preview != d.server;
        }).length;
        if (differed > 0) {
          ToastHelper.showWarning(TextLayout.keepWords('$successCount명 급여 계산 · $differed명은 서버 금액으로 계산됨(미리보기와 다름)'));
        } else {
          ToastHelper.showSuccess('$successCount명 급여 계산 완료');
        }

        setState(() {
          // 확정된 근무자를 calculated 탭으로 이동
          final pendingMap = {for (final w in _pendingWorkers) w.id: w};
          for (var id in confirmedIds) {
            final worker = pendingMap[id];
            if (worker != null) _calculatedWorkers.add(worker);
            // attendanceMap wageStatus 갱신 — 마감 버튼 활성화 필터(wageCalculated 체크)에 반영
            final att = widget.attendanceMap[id];
            if (att != null) {
              widget.attendanceMap[id] = att.copyWith(wageStatus: AttendanceModel.wageCalculated);
            }
          }
          _pendingWorkers.removeWhere((app) => confirmedIds.contains(app.id));
          _pendingSelectedIds.clear();
        });
      }

      if (failCount > 0 && mounted) {
        await DialogHelper.showCustom<void>(
          context,
          title: '일부 계산 실패',
          icon: Icons.warning_amber_rounded,
          iconColor: AppColors.warning,
          content: _buildFailureContent(
            failCount: failCount,
            failedNames: failedNames,
            message: '사유를 확인한 뒤 필요한 근무자만 다시 시도해 주세요.',
          ),
          actions: [_buildConfirmButton(context, '확인', AppColors.brand)],
        );
      }
    } catch (e) {
      debugPrint('❌ 일괄 급여 확정 실패: $e');
      if (wageActionMayHaveApplied(e)) {
        _hasChanges = true;
        widget.onConfirmed?.call();
      }
      if (mounted) ToastHelper.showError(TextLayout.keepWords(wageActionErrorMessage(e, action: WageStageText.calculate)));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 8일 소급 헬퍼
  // ═══════════════════════════════════════════════════════════

  String _toYearMonth(DateTime date) => FormatHelper.formatYearMonthISO(date);

  Widget _buildConfirmButton(BuildContext ctx, String label, Color color) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: () => Navigator.pop(ctx),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(ctx, 13)),
          child: Center(
            child: Text(
              label,
              style: ResponsiveHelper.bodyStyle(ctx).copyWith(
                color: AppColors.textOnDark,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ),
    );
  }

  int _getSelectedTotal(Set<String> selectedIds) {
    int total = 0;
    for (var appId in selectedIds) {
      total += _calculatedWages[appId]?.effectiveNetWage ?? 0;
    }
    return total;
  }

  // ═══════════════════════════════════════════════════════════
  // UI 빌드
  // ═══════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dateStr = FormatHelper.formatDateKorean(widget.date);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          Navigator.pop(context, _hasChanges);
        }
      },
      child: AppModalShell(
        children: [
          _buildHeader(context, theme, dateStr),
          _buildTabBar(context, theme),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildPendingTab(context, theme),
                _buildCalculatedTab(context, theme),
                _buildTransferredTab(context, theme),
              ],
            ),
          ),
        ],
      ),
    );
  }

}