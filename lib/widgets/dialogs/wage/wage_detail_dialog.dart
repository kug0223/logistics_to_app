// lib/widgets/dialogs/wage/wage_detail_dialog.dart

import 'package:flutter/material.dart';

import '../../../models/core/application_model.dart';
import '../../../screens/payroll/payslip_view_screen.dart';
import '../../../models/core/attendance_model.dart';
import '../../../models/core/insurance_rate_model.dart';
import '../../../models/core/user_model.dart';
import '../../../models/core/wage_detail_model.dart';
import '../../../services/tax_deduction_service.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/dialog_helper.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/wage_calculation_lines.dart';
import '../../../time/time.dart';
import '../../../utils/wage_calculator.dart';
import '../../../utils/worker_wage_status.dart';
import '../../../theme/app_colors.dart';
import '../styled_dialog.dart';
import '../../../presentation/attendance_punch_text.dart';
import '../../../presentation/overtime_breakdown_text.dart';
import '../../../presentation/person_name.dart';
import '../../../presentation/status_presentation.dart';
import '../../../presentation/status_tables.dart';
import '../../../presentation/wage_stage_text.dart';

part 'wage_detail_dialog_sections.dart';

enum WageDialogMode {
  pending,
  calculated,
  confirmed,
  editOnly,
}

class WageDialogResult {
  final String action;
  final WageDetailModel wage;
  const WageDialogResult({required this.action, required this.wage});
}

class WageDetailDialog extends StatefulWidget {
  final ApplicationModel app;
  final UserModel? user;
  final AttendanceModel attendance;
  final WageDetailModel wage;
  final WageDialogMode mode;
  final String? businessName;
  final String? shiftType;
  final bool nightIncluded;
  final int scheduledBreakMinutes;
  final int? baseHourlyWage; // 사업주가 업무상세에 입력한 통상시급
  // TO 수정 후 최신 스케줄 시간 (미전달 시 app.startTime/endTime 폴백)
  final String? effStart;
  final String? effEnd;
  /// [PAYROLL-DETAIL.32] user 를 읽지 못했을 때(관리자는 users GET 권한이 없다) 머리말에 쓸 이름.
  ///   호출부가 이미 아는 이름을 넘긴다 — 없으면 예전처럼 '이름 없음'.
  final String? fallbackName;

  /// 근로자·사업장 이름을 **열고 나서** 채운다(선택).
  ///   주면 다이얼로그를 바로 띄우고 이름 자리는 읽는 동안 '…' · 명세서 보기 버튼은 읽은 뒤 활성.
  ///   금액·근무 정보는 이미 가진 근태(wageDetail)로 그리므로 기다리지 않는다. 안 주면 예전과 같다.
  final Future<UserModel?>? userLoader;
  final Future<String?>? businessNameLoader;

  /// [J4] 머리 단계 이름의 독자 — 관리자(기본)는 급여 표 이름('마감'), 근로자 일정 카드는 기존 문구 유지.
  final bool workerView;

  const WageDetailDialog({
    super.key,
    required this.app,
    required this.user,
    required this.attendance,
    required this.wage,
    required this.mode,
    this.businessName,
    this.shiftType,
    this.nightIncluded = false,
    this.scheduledBreakMinutes = 0,
    this.baseHourlyWage,
    this.effStart,
    this.effEnd,
    this.fallbackName,
    this.userLoader,
    this.businessNameLoader,
    this.workerView = false,
  });

  static Future<WageDialogResult?> show({
    required BuildContext context,
    required ApplicationModel app,
    required UserModel? user,
    required AttendanceModel attendance,
    required WageDetailModel wage,
    required WageDialogMode mode,
    String? businessName,
    String? shiftType,
    bool nightIncluded = false,
    int scheduledBreakMinutes = 0,
    int? baseHourlyWage,
    String? effStart,
    String? effEnd,
    String? fallbackName,
    Future<UserModel?>? userLoader,
    Future<String?>? businessNameLoader,
    bool workerView = false,
  }) {
    return showDialog<WageDialogResult>(
      context: context,
      barrierDismissible: false,
      builder: (context) => WageDetailDialog(
        app: app,
        user: user,
        attendance: attendance,
        wage: wage,
        mode: mode,
        businessName: businessName,
        shiftType: shiftType,
        nightIncluded: nightIncluded,
        scheduledBreakMinutes: scheduledBreakMinutes,
        baseHourlyWage: baseHourlyWage,
        effStart: effStart,
        effEnd: effEnd,
        fallbackName: fallbackName,
        userLoader: userLoader,
        businessNameLoader: businessNameLoader,
        workerView: workerView,
      ),
    );
  }

  @override
  State<WageDetailDialog> createState() => _WageDetailDialogState();
}

class _WageDetailDialogState extends State<WageDetailDialog> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  late WageDetailModel _wage;
  bool _isActing = false;
  bool _isDeductionExpanded = false;
  bool _isGuideExpanded = false;
  final _additionalController = TextEditingController();
  final _deductionController = TextEditingController();
  final _memoController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _wage = widget.wage;
    _additionalController.text =
        widget.wage.additionalAmount > 0 ? widget.wage.additionalAmount.toString() : '';
    _deductionController.text =
        widget.wage.deductionAmount > 0 ? widget.wage.deductionAmount.toString() : '';
    _memoController.text = widget.wage.memo ?? '';
    _user = widget.user;
    _businessName = widget.businessName;
    if (widget.userLoader != null || widget.businessNameLoader != null) {
      _contextPending = true;
      _loadContext();
    }
  }

  // [L35] 열고 나서 채우는 이름 — 실패하면 예전과 같은 기본 표기(이름 없음 · 사업장 생략).
  UserModel? _user;
  String? _businessName;
  bool _contextPending = false;

  Future<void> _loadContext() async {
    try {
      final results = await Future.wait<Object?>([
        widget.userLoader ?? Future<UserModel?>.value(widget.user),
        widget.businessNameLoader ?? Future<String?>.value(widget.businessName),
      ]);
      if (!mounted) return;
      setState(() {
        _user = results[0] as UserModel?;
        _businessName = results[1] as String?;
        _contextPending = false;
      });
    } catch (e) { // err-ok: J14 선택 필드(이름)만 생략 — 급여 금액·항목은 그대로(판정 A 선택 이름 필드)
      debugPrint('⚠️ 급여 명세 이름 조회 실패(금액은 그대로): $e');
      if (!mounted) return;
      setState(() => _contextPending = false);
    }
  }

  @override
  void dispose() {
    _additionalController.dispose();
    _deductionController.dispose();
    _memoController.dispose();
    super.dispose();
  }

  /// [.82-4] daily_auto_8(8일 이상 근무 시 4대보험 소급) 계산 확정분은 금액을 정정하지 않는다 — 메모만.
  ///   순번·소급분이 그 달 다른 근무와 묶인 계산이라 하루 정정으로 맞출 수 없다(82_audit_04). 서버도 같은 규칙으로 거절한다.
  ///   미확정(pending)은 계산 확정 경로라 해당하지 않는다.
  bool get _amountLocked =>
      (widget.mode == WageDialogMode.calculated || widget.mode == WageDialogMode.editOnly) &&
      widget.wage.taxDeductionType == InsuranceRateModel.typeDailyAuto8;

  void _updateWage() {
    if (_amountLocked) {
      setState(() => _wage = widget.wage.copyWith(memo: _memoController.text.trim()));
      return;
    }
    final additional =
        (int.tryParse(_additionalController.text.replaceAll(',', '')) ?? 0).abs();
    final deduction =
        (int.tryParse(_deductionController.text.replaceAll(',', '')) ?? 0).abs();
    final newTotal = _wage.baseAmount + _wage.overtimeAmount + _wage.nightAmount +
        additional - deduction + _wage.weeklyHolidayAmount;
    setState(() {
      // [.82 F1] 추가수당·추가공제는 세전(사용자 결정 11-04) — 새 총액으로 세금·보험을 다시 계산한다.
      //   예전에는 "보험 공제는 기본급 기준 확정"이라며 공제를 유지해 추가수당만큼 원천징수가 빠졌다.
      //   규칙은 서버 callableUpdateWageDetail 과 같고(TaxDeductionService.recomputeForAdjustment),
      //   저장 뒤에는 서버가 돌려준 값으로 바뀐다.
      _wage = TaxDeductionService.recomputeForAdjustment(
        stored: widget.wage,
        edited: _wage.copyWith(
          additionalAmount: additional,
          deductionAmount: deduction,
          totalAmount: newTotal,
          memo: _memoController.text.trim().isNotEmpty
              ? _memoController.text.trim()
              : null,
        ),
        workYear: TaxDeductionService.kstWorkYear(widget.attendance.workDate),
        calculatedAdjustment: widget.mode != WageDialogMode.pending,
      );
    });
  }

  /// 무급 휴게시간 수정 bottom sheet — [Phase 3.1] applied + additional 분리 편집
  ///
  /// 기본 무급휴게(계약 내 실제 적용)와 추가 무급휴게(석식·야식 등)를 별도 선택.
  /// legacy 레코드도 effectiveAppliedScheduledBreak / effectiveAdditionalBreak getter로 초기화.
  /// 저장 시 breakdown이 보존되어 auditability 유지.
  void _showEditBreakSheet(BuildContext context) {
    final legalMax = WageCalculator.legalMaxBreakMinutes(_wage.actualMinutes);
    final scheduledBreak = _effectiveScheduledBreak; // TO 계약 기준값

    // 초기값: 현재 effective 값 (legacy도 getter로 추론)
    int selApplied = _wage.effectiveAppliedScheduledBreak;
    int selAdditional = _wage.effectiveAdditionalBreak;

    // 기본 휴게 프리셋: 0 ~ scheduledBreak 범위
    final appliedPresets = <int>[0];
    if (scheduledBreak >= 30 && !appliedPresets.contains(30)) appliedPresets.add(30);
    if (scheduledBreak >= 60 && !appliedPresets.contains(60)) appliedPresets.add(60);
    if (scheduledBreak > 0 && !appliedPresets.contains(scheduledBreak)) appliedPresets.add(scheduledBreak);
    appliedPresets.sort();

    const additionalPresets = [0, 30, 60, 90];

    DialogHelper.showSheet<void>(
      context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx2, setS) {
          final totalBreak = selApplied + selAdditional;
          final isOver = legalMax > 0 && totalBreak > legalMax;
          return SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20, 20, 20,
                MediaQuery.of(ctx2).viewInsets.bottom + 32,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('무급 휴게시간 수정',
                      style: ResponsiveHelper.subtitleStyle(ctx2)
                          .copyWith(fontWeight: FontWeight.bold)),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 6)),
                  // 법정 기준 안내
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: isOver ? AppColors.errorBg : AppColors.grey100,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          isOver ? Icons.warning_amber_outlined : Icons.info_outline,
                          size: ResponsiveHelper.iconSize(ctx2, 13),
                          color: isOver ? AppColors.errorDark : AppColors.grey600,
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(ctx2, 6)),
                        Expanded(
                          child: Text(
                            legalMax == 0
                                ? '4시간 미만 근무 — 법정 휴게 없음'
                                : '체류 ${FormatHelper.formatCompactHours(_wage.actualMinutes)} 기준  법정 최대: $legalMax분',
                            style: ResponsiveHelper.tinyStyle(ctx2,
                                color: isOver ? AppColors.errorDark : AppColors.grey700),
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 16)),
                  // ── 기본 무급휴게 (계약 범위 내) ──
                  if (scheduledBreak > 0) ...[
                    Text(
                      '기본 무급휴게  (계약 $scheduledBreak분 기준)',
                      style: ResponsiveHelper.smallStyle(ctx2, color: AppColors.textSecondary),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(ctx2, 8)),
                    Wrap(
                      spacing: ResponsiveHelper.spacing(ctx2, 8),
                      runSpacing: ResponsiveHelper.spacing(ctx2, 8),
                      children: appliedPresets.map((min) {
                        final isSelected = selApplied == min;
                        return GestureDetector(
                          onTap: () => setS(() => selApplied = min),
                          child: _buildBreakChip(ctx2, min, isSelected, isNone: min == 0),
                        );
                      }).toList(),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(ctx2, 14)),
                  ],
                  // ── 추가 무급휴게 (석식·야식 등) ──
                  Text('추가 무급휴게  (석식·야식 등)',
                      style: ResponsiveHelper.smallStyle(ctx2, color: AppColors.textSecondary)),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 8)),
                  Wrap(
                    spacing: ResponsiveHelper.spacing(ctx2, 8),
                    runSpacing: ResponsiveHelper.spacing(ctx2, 8),
                    children: additionalPresets.map((min) {
                      final isSelected = selAdditional == min;
                      return GestureDetector(
                        onTap: () => setS(() => selAdditional = min),
                        child: _buildBreakChip(ctx2, min, isSelected, isNone: min == 0),
                      );
                    }).toList(),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 14)),
                  // ── 합계 ──
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppColors.grey50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.grey200),
                    ),
                    child: Row(
                      children: [
                        Text('총 무급휴게',
                            style: ResponsiveHelper.smallStyle(ctx2, color: AppColors.grey600)
                                .copyWith(fontWeight: FontWeight.w600)),
                        const Spacer(),
                        Text(
                          totalBreak == 0 ? '없음' : '$totalBreak분',
                          style: ResponsiveHelper.bodyStyle(ctx2).copyWith(
                            color: isOver ? AppColors.errorDark : AppColors.grey900,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 16)),
                  // ── 적용 버튼 ──
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _applyBreakComponents(selApplied, selAdditional);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.brand,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        padding: EdgeInsets.symmetric(
                            vertical: ResponsiveHelper.spacing(ctx2, 12)),
                      ),
                      child: Text('적용',
                          style: ResponsiveHelper.bodyStyle(ctx2)
                              .copyWith(color: AppColors.textOnDark, fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 휴게 칩 빌더
  Widget _buildBreakChip(BuildContext ctx, int minutes, bool isSelected, {bool isNone = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: isSelected ? AppColors.brand : AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isSelected ? AppColors.brand : AppColors.grey200),
      ),
      child: Text(
        isNone ? '없음' : '$minutes분',
        style: ResponsiveHelper.smallStyle(ctx,
                color: isSelected ? AppColors.textOnDark : AppColors.grey700)
            .copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }

  /// [Phase 3.1] breakdown 컴포넌트로 급여 재계산 — applied + additional 각각 보존
  ///
  /// 기존 _applyNewBreak(total) + clearBreakBreakdown() 패턴을 대체.
  /// applied와 additional을 명시적으로 copyWith에 전달하므로 breakdown auditability 유지.
  void _applyBreakComponents(int appliedScheduledBreak, int additionalBreak) {
    final checkIn = widget.attendance.checkIn;
    final checkOut = widget.attendance.checkOut;
    if (checkIn == null || checkOut == null) return;

    final currentDeduction = (int.tryParse(_deductionController.text.replaceAll(',', '')) ?? 0).abs();
    final newBreakMinutes = appliedScheduledBreak + additionalBreak;

    final recalculated = WageCalculator.calculate(
      wageType: _wage.wageType,
      baseWage: _wage.baseWage,
      workDate: widget.attendance.workDate,
      scheduledStart: widget.effStart ?? widget.app.startTime,
      scheduledEnd: widget.effEnd ?? widget.app.endTime,
      actualStart: checkIn,
      actualEnd: checkOut,
      breakMinutes: newBreakMinutes,
      scheduledBreakMinutes: _effectiveScheduledBreak,
      nightAllowanceApplied: _wage.nightAllowanceApplied,
      nightIncluded: widget.nightIncluded,
      additionalAmount: _wage.additionalAmount,
      memo: _wage.memo,
      baseHourlyWage: widget.baseHourlyWage,
    );

    setState(() {
      // [Phase 3.1] breakdown 보존: applied + additional 각각 명시적으로 저장
      // legacy record도 이 편집을 거치면 신규 breakdown 형식으로 upgrade됨
      // [.82 F1] 휴게 변경도 총액이 바뀌면 세금·보험을 다시 계산한다(서버와 같은 규칙).
      //   주휴수당은 WageCalculator 가 계산하지 않아(수동 입력 정책) 새 모델에서 0 이 됐다 — 저장값을 이어 붙인다.
      _wage = TaxDeductionService.recomputeForAdjustment(
        stored: widget.wage,
        edited: recalculated.copyWith(
          appliedScheduledBreakMinutes: appliedScheduledBreak,
          additionalBreakMinutes: additionalBreak,
          // 수동 공제 유지
          deductionAmount: currentDeduction,
          weeklyHolidayAmount: _wage.weeklyHolidayAmount,
          totalAmount: recalculated.totalAmount - currentDeduction + _wage.weeklyHolidayAmount,
          // 계산 타임스탬프 유지
          calculatedBy: _wage.calculatedBy,
          calculatedAt: _wage.calculatedAt,
        ),
        workYear: TaxDeductionService.kstWorkYear(widget.attendance.workDate),
        calculatedAdjustment: widget.mode != WageDialogMode.pending,
      );
    });
  }

  Future<void> _onAction(String action) async {
    if (_isActing) return; // 중복 탭 방지
    _updateWage();
    final userName = PersonName.worker(_user?.name);
    final hasDeductions = _wage.taxDeductionType != InsuranceRateModel.typeNone &&
        _wage.totalInsuranceDeduction > 0;
    final grossText = FormatHelper.formatWage(_wage.totalAmount);
    final netText = FormatHelper.formatWage(_wage.effectiveNetWage);

    String confirmTitle, confirmMessage, confirmText;
    bool isDanger = false;

    switch (action) {
      case 'confirm':
        confirmTitle = WageStageText.calculate;
        confirmMessage = hasDeductions
            ? '$userName의 급여를 계산할까요?\n\n세전: $grossText\n실수령액: $netText\n\n${WageStageText.closeDisclosure}'
            : '$userName의 급여를 계산할까요?\n\n총 급여: $grossText\n\n${WageStageText.closeDisclosure}';
        confirmText = '계산';
        break;
      case 'update':
        // 수정 즉시 pop — pop 전 unfocus
        FocusManager.instance.primaryFocus?.unfocus();
        Navigator.pop(context, WageDialogResult(action: action, wage: _wage));
        return;
      case 'final_confirm':
        confirmTitle = '최종 확정';
        confirmMessage = hasDeductions
            ? '$userName의 급여를 최종 확정하시겠습니까?\n\n세전: $grossText\n실수령액: $netText\n\n최종 확정 후에는 수정이 불가합니다.'
            : '$userName의 급여를 최종 확정하시겠습니까?\n\n총 급여: $grossText\n\n최종 확정 후에는 수정이 불가합니다.';
        confirmText = '최종 확정';
        break;
      case 'cancel':
        confirmTitle = '급여 확정 되돌리기';
        confirmMessage = '$userName의 급여 확정을 되돌리시겠습니까?\n\n입력 오류 수정이 필요한 경우에 사용하세요.\n미확정 상태로 돌아가며, 수정 후 재확정이 필요합니다.';
        confirmText = '되돌리기';
        isDanger = true;
        break;
      default:
        return;
    }

    if (!mounted) return;
    setState(() => _isActing = true);
    try {
      bool confirmed = false;
      if (isDanger) {
        confirmed = await DialogHelper.showDangerConfirm(
          context,
          title: confirmTitle,
          message: confirmMessage,
          confirmText: confirmText,
        );
      } else {
        confirmed = await DialogHelper.showConfirm(
          context,
          title: confirmTitle,
          message: confirmMessage,
          confirmText: confirmText,
        );
      }
      if (confirmed && mounted) {
        // confirm/cancel/final_confirm 성공 pop — pop 전 unfocus
        FocusManager.instance.primaryFocus?.unfocus();
        Navigator.pop(context, WageDialogResult(action: action, wage: _wage));
      }
    } finally {
      if (mounted) setState(() => _isActing = false);
    }
  }

  // ── UI 속성 ──────────────────────────────────────────────────

  /// 임금명세서 화면 진입
  void _openPayslip(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PayslipViewScreen(
          attendance: widget.attendance,
          worker: _user,
          workerNameOverride: PersonName.worker(_user?.name),
        ),
      ),
    );
  }

  bool get _isTransferred => widget.attendance.isWageTransferred;

  Color get _headerColor {
    switch (widget.mode) {
      case WageDialogMode.pending:    return AppColors.warning;
      case WageDialogMode.calculated:
      case WageDialogMode.editOnly:   return AppColors.info;
      case WageDialogMode.confirmed:
        final worker = _workerStatus;
        if (worker != null) return worker.color;
        return _isTransferred ? AppColors.info : AppColors.success;
    }
  }

  /// [WORD2 · G3B_JUDG1 §4 근로자 명세 머리] 근로자 명세 머리 = 근로자 지급 상태 한 벌(WorkerWageStatus) —
  ///   정상 마감 = 지급 예정 · 이체 = 이체 완료 · 지급정보 확인/중간정산/노쇼·결근 예외를 그대로 따른다.
  ({String label, Color color})? get _workerStatus =>
      widget.workerView ? WorkerWageStatus.of(widget.attendance) : null;

  String get _headerSubtitle {
    switch (widget.mode) {
      // [J4] 관리자 단계 이름 = 급여 표(미계산 · 계산 완료 · 마감 · 이체 완료).
      case WageDialogMode.pending:    return '${StatusPresentations.ofWage(AttendanceModel.wagePending).label} · ${WageStageText.calculate} 필요';
      case WageDialogMode.calculated: return '${StatusPresentations.ofWage(AttendanceModel.wageCalculated).label} · 수정 가능';
      case WageDialogMode.editOnly:   return '급여 수정';
      case WageDialogMode.confirmed:
        final worker = _workerStatus;
        if (worker != null) return worker.label;
        if (_isTransferred) return StatusPresentations.ofWage(AttendanceModel.wageTransferred).label;
        return StatusPresentations.ofWage(AttendanceModel.wageConfirmed,
                audience: widget.workerView ? StatusAudience.worker : StatusAudience.admin)
            .label;
    }
  }

  bool get _isEditable => widget.mode != WageDialogMode.confirmed;

  // _effectiveEarlyArrivalAmount 제거 — wage_calculation_lines.dart로 이전

  /// scheduledBreakMinutes=0으로 저장된 레코드(WorkDetail 조회 실패·구형 레코드) 대비 폴백.
  ///
  /// 정상 레코드: _wage.scheduledBreakMinutes = TO 정의 휴게시간 (예: 60)
  /// 구형/버그 레코드: scheduledBreakMinutes 미저장 → 0 → breakMinutes(실제 휴게)로 대체
  ///
  /// ⚠️ 급여 재계산(_applyNewBreak) 시에도 동일 값을 사용해 scheduledBreakMinutes를
  ///    올바르게 복원한다 — 이후 재계산부터는 _wage.scheduledBreakMinutes가 정상 저장됨.
  int get _effectiveScheduledBreak =>
      _wage.scheduledBreakMinutes > 0
          ? _wage.scheduledBreakMinutes
          : _wage.breakMinutes;

  /// 연장·야간수당 기초 시급 — 사업주 설정값 우선
  int get _supplementWage {
    // 1순위: 최근 계산 레코드에 저장된 값
    if (_wage.appliedSupplementWage > 0) return _wage.appliedSupplementWage;
    // 2순위: 호출자가 넘긴 업무상세의 baseHourlyWage
    if (widget.baseHourlyWage != null && widget.baseHourlyWage! > 0) {
      return widget.baseHourlyWage!;
    }
    // 3순위: 시급제는 시급 자체
    if (_wage.wageType == 'hourly') return _wage.baseWage;
    // 4순위: 일급÷예정순근무 역산 (구형 레코드 + baseHourlyWage 미입력)
    final schedNetMins =
        (_wage.scheduledMinutes - _effectiveScheduledBreak).clamp(1, 9999);
    return (_wage.baseWage / schedNetMins * 60).round();
  }

  // ── BUILD ────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = _user?.name ??
        (_contextPending
            ? '…'
            : PersonName.worker(widget.fallbackName));

    // DialogFocusSafeArea — deactivate에서 unfocus하여
    // _dependents.isEmpty assertion 크래시 방지
    return DialogFocusSafeArea(
      child: Dialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
        insetPadding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: AppDialogSize.insetV,
        ),
        child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * AppDialogSize.maxHeightRatio),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(context, name),
            Flexible(
              child: SingleChildScrollView(
                padding: ResponsiveHelper.cardPadding(context),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildMetaRow(context),             // 메타 (사업장·업무유형·이체일)
                    SizedBox(height: ResponsiveHelper.spacing(context, 10)),
                    _buildWorkTimeCard(context),        // C. 근무정보 (행 구조)
                    SizedBox(height: ResponsiveHelper.spacing(context, 14)),
                    _buildPaySection(context),          // D+E. 급여명세+실수령액 통합
                    SizedBox(height: ResponsiveHelper.spacing(context, 10)),
                    _buildCalculationGuide(context),   // F.계산기준
                    if (_isEditable) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                      _buildEditSection(context, theme), // G.관리자편집
                    ],
                  ],
                ),
              ),
            ),
            _buildBottomButtons(context, theme),
          ],
        ),
      ),
    ),   // Dialog
    );   // DialogFocusSafeArea
  }

  // ── 헤더 ─────────────────────────────────────────────────────

}
