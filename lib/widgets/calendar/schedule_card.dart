import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/core/application_model.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/employment_contract_model.dart';
import '../../providers/user_provider.dart';
import '../../screens/contract/contract_sign_screen.dart';
import '../../utils/dialog_helper.dart';
import '../../services/firestore_service.dart';
import '../../utils/toast_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/expected_daily_wage.dart';
import '../../utils/worker_earnings.dart';
import '../dialogs/schedule_detail_dialog.dart';
import '../dialogs/wage/wage_detail_dialog.dart';
import '../../theme/app_colors.dart';
import '../../presentation/presentation.dart';
import '../../time/app_clock.dart';
import '../../models/core/insurance_rate_model.dart';
import '../common/tax_deduction_badge.dart';
import '../work_type_icon.dart';

/// ✨ 개별 일정 카드 (세련된 디자인)
///
/// 탭 동작:
///   카드 전체 탭 → ScheduleDetailDialog (공고/일정 상세정보)
///   급여명세서 아이콘 탭 → WageDetailDialog (급여 확정 시만 표시)
class ScheduleCard extends StatelessWidget {
  final ApplicationModel application;
  final AttendanceModel? attendance;
  final VoidCallback? onChanged;
  final DateTime? selectedDay;

  const ScheduleCard({
    super.key,
    required this.application,
    this.attendance,
    this.onChanged,
    this.selectedDay,
  });

  /// 이 근무의 계약서가 근로자 서명을 기다리고 있으면 안내 + CTA를 낸다.
  ///
  /// 기다리는 계약이 없으면 아무것도 그리지 않는다 — 카드마다 계약 배지를
  /// 달지 않는다는 뜻이다. 완료된 계약에는 별도 표시를 하지 않는다.
  Widget _buildContractActionRow(BuildContext context) {
    final toId = application.toId ?? '';
    if (toId.isEmpty) return const SizedBox.shrink();
    final pending =
        context.select<UserProvider, EmploymentContractModel?>(
      (p) => p.pendingContractForTo(toId),
    );
    if (pending == null) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 8)),
      child: Material(
        // [DU581b] 근로자 서명 필요 줄 = warningBg 면 · warningDark 아이콘/글(판정139 §4 545-R6 · 이 줄은 서명 대기 계약이 있을 때만 그린다).
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            final provider = context.read<UserProvider>();
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    ContractSignScreen(contract: pending, role: 'worker'),
              ),
            ).then((_) => provider.refreshPendingContracts());
          },
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 10),
              vertical: ResponsiveHelper.spacing(context, 7),
            ),
            child: Row(children: [
              Icon(Icons.draw_outlined,
                  size: ResponsiveHelper.iconSize(context, 14),
                  color: AppColors.warningDark),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              Expanded(
                child: Text(
                  '계약서 서명이 필요해요',
                  style: ResponsiveHelper.smallStyle(context).copyWith(
                    color: AppColors.warningDark,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '계약서 확인',
                style: ResponsiveHelper.smallStyle(context).copyWith(
                  // [DU581b] 조작(계약서 확인 글 · 화살표) = brand(판정139 §4 545-R6).
                  color: AppColors.brand,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Icon(Icons.chevron_right,
                  size: ResponsiveHelper.iconSize(context, 14),
                  color: AppColors.brand),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final statusInfo = _getDisplayStatus();
    final theme = Theme.of(context);

    return Container(
      margin: EdgeInsets.only(
        bottom: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow04,
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _showDetailDialog(context),
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ═══════════════════════════════════════════════════
                // 첫 번째 줄: 사업장명 + 상태배지 + 급여명세서 아이콘
                // ═══════════════════════════════════════════════════
                Row(
                  children: [
                    // 사업장 아이콘
                    Icon(
                      Icons.business,
                      size: ResponsiveHelper.iconSize(context, 16),
                      color: AppColors.grey600,
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                    // 사업장명
                    // [DU1 후속68 · 감사68 F67-2] 1줄 말줄임을 풀었다 — 긴 사업장명(320@2.0·360@1.0)이
                    //   `QA 송파 …` 로 잘려 근무지를 식별할 수 없었다. 글자를 줄이지 않고 줄바꿈한다.
                    Expanded(
                      child: Text(
                        application.businessName,
                        style: ResponsiveHelper.bodyStyle(context).copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    // 상태 배지
                    _buildStatusBadgeCompact(context, statusInfo),
                    // 급여명세서 아이콘 버튼 (급여 확정 시만 표시)
                    _buildPayslipIconButton(context),
                  ],
                ),

                SizedBox(height: ResponsiveHelper.spacing(context, 8)),

                // ═══════════════════════════════════════════════════
                // 두 번째 줄: 업무명
                // ═══════════════════════════════════════════════════
                Row(
                  children: [
                    // 업무유형 아이콘 (WorkTypeIcon 사용)
                    if (application.workTypeIcon != null)
                      WorkTypeIcon.buildWithBackground(
                        iconString: application.workTypeIcon!,
                        iconColor: application.workTypeColor,
                        backgroundColor: application.workTypeBackgroundColor,
                        size: 10,
                        containerSize: 18,
                      )
                    else
                      Container(
                        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 3)),
                        decoration: BoxDecoration(
                          color: AppColors.grey100,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Icon(
                          Icons.work,
                          size: ResponsiveHelper.iconSize(context, 12),
                          color: AppColors.grey600,
                        ),
                      ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                    Expanded(
                      child: Text(
                        application.selectedWorkType,
                        style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),

                SizedBox(height: ResponsiveHelper.spacing(context, 6)),

                // ═══════════════════════════════════════════════════
                // 세 번째 줄: 근무시간 · 급여
                // ═══════════════════════════════════════════════════
                // [DU1 후속68 · 감사68 F67-2] 시간과 급여를 한 Row 에 두면 320@2.0 에서 급여가 폭을 먼저
                //   가져가 예정시간 `09:00~13:00` 이 `0…` 로 잘렸다. Wrap 으로 바꿔 둘 다 전문을 보이고,
                //   자리가 모자라면 급여가 다음 줄로 내려간다(글자 축소 없음·원문 그대로).
                Wrap(
                  spacing: ResponsiveHelper.spacing(context, 8),
                  runSpacing: ResponsiveHelper.spacing(context, 4),
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.access_time,
                          size: ResponsiveHelper.iconSize(context, 14),
                          color: AppColors.grey500,
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                        // [DU1 구현72 S073] 예정시간이 작은 회색(small·grey700)이라 굵은 급여보다 약하게 읽혔다 —
                        //   대표 패턴(구현69 홈·S041 업무 카드)처럼 시간과 급여는 같은 주 정보. 본문 크기·w600·본문색.
                        Text(
                          '${application.startTime}~${application.endTime}',
                          style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    // 급여 (금액 + 타입)
                    // [DU1 구현72 S073] 녹색은 확정 상태 배지가 맡는다(달성 의미, R7-P1-2) — 급여는 S041 업무 카드와 같은 브랜드색.
                    Text(
                      _getWageDisplay(),
                      style: ResponsiveHelper.bodyStyle(context, color: AppColors.brand).copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),

                // ═══════════════════════════════════════════════════
                // 계약서 서명 필요 (근로자가 할 일이 있을 때만)
                // ═══════════════════════════════════════════════════
                // [PREDEVICE-SCHEDULE-CONTRACT] 근무는 절대 숨기지 않는다.
                //   약속(확정된 근무)과 남은 행동(서명)을 같은 카드에서 함께
                //   보여준다. 근무 전에 발견할 수 있는 자리가 알림 말고도
                //   필요하기 때문이다.
                //
                //   서명 대기(pending_worker)일 때만 띄운다. 계약이 아직
                //   없거나 사업주 처리 중인 상태는 근로자가 할 수 있는 일이
                //   없으므로 "서명 필요"라고 말하면 거짓이 된다 — 근로자가
                //   가진 데이터로는 그 두 경우를 구분할 수도 없으므로
                //   아무 말도 하지 않는 쪽이 정확하다.
                _buildContractActionRow(context),

                // ═══════════════════════════════════════════════════
                // 세금 공제 배지 (급여 계산 후에만 표시)
                // ═══════════════════════════════════════════════════
                if (attendance?.wageDetail?.taxDeductionType case final taxType?
                    when taxType != InsuranceRateModel.typeNone) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                  TaxDeductionBadge.row(taxDeductionType: taxType),
                ],

                // ═══════════════════════════════════════════════════
                // 장기 근무 정보 (있을 때만)
                // ═══════════════════════════════════════════════════
                if (application.isLongTermApplication) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 10),
                      vertical: ResponsiveHelper.spacing(context, 6),
                    ),
                    // [DU545] 고정근무 띠 = 근무 유형 안내 — 중립 면 · 회색 별 · 본문/보조 글(문구 · 기하 그대로)
                    decoration: BoxDecoration(
                      color: AppColors.grey100,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.star,
                          size: ResponsiveHelper.iconSize(context, 12),
                          color: AppColors.grey600,
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                        Text(
                          '고정근무',
                          style: ResponsiveHelper.tinyStyle(context, color: AppColors.textPrimary).copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                        Flexible(
                          child: Text(
                            '${application.workDaysDisplay ?? ""} · ${application.workPeriodDisplay}',
                            style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// ✅ 상태 배지 (컴팩트)
  Widget _buildStatusBadgeCompact(BuildContext context, _StatusInfo info) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 10),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      // [DU545] 상태 칩 = StatusBadge 짝(옅은 면 + 진한 글) — 원색 15% 면 · 원색 글(1.92–3.07)을 대신한다.
      decoration: BoxDecoration(
        color: info.bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            info.icon,
            size: ResponsiveHelper.iconSize(context, 14),
            color: info.color,
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Text(
            info.text,
            style: ResponsiveHelper.tinyStyle(context, color: info.color).copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  /// ✅ 급여명세서 아이콘 버튼
  ///
  /// 노출 조건:
  ///   attendance.isWageConfirmed == true OR attendance.isWageTransferred == true
  ///   AND attendance.wageDetail != null
  ///
  /// 조건 미충족 시 SizedBox.shrink() 반환 — disabled 아이콘 표시하지 않음.
  ///
  /// 이벤트 격리:
  ///   IconButton은 내부적으로 InkWell을 사용하므로 제스처 아레나에서
  ///   부모 InkWell(카드 탭)보다 우선하여 onPressed만 실행된다.
  Widget _buildPayslipIconButton(BuildContext context) {
    final isWageConfirmed =
        attendance?.isWageConfirmed == true || attendance?.isWageTransferred == true;
    if (!isWageConfirmed || attendance?.wageDetail == null) {
      return const SizedBox.shrink();
    }
    return IconButton(
      icon: const Icon(Icons.receipt_long_outlined),
      iconSize: 20,
      color: AppColors.brand,
      tooltip: '급여 명세서',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      onPressed: () => _showWageDetailDialog(context),
    );
  }

  /// ✅ 급여 명세서 다이얼로그 (중간 BottomSheet 없이 직접 진입)
  Future<void> _showWageDetailDialog(BuildContext context) async {
    if (attendance == null || attendance!.wageDetail == null) {
      ToastHelper.showWarning('급여 정보가 없습니다');
      return;
    }

    // [L35 · 탭 분석 §3-5] 이름 두 개(근로자·사업장) 때문에 탭 뒤 화면이 반응 없이 기다렸다(직렬 2회).
    //   이제 바로 열고, 두 읽기는 함께 출발해 다이얼로그 안에서 채운다. 금액은 이미 가진 근태로 그린다.
    final firestoreService = FirestoreService();
    await WageDetailDialog.show(
      context: context,
      app: application,
      user: null,
      // 실패는 바로 잡아 둔다 — 다이얼로그가 붙기 전에 실패해도 처리되지 않은 오류가 되지 않게.
      //   실패면 예전 기본 표기(이름 없음 · 사업장 생략)로 그린다.
      userLoader: firestoreService.getUser(application.uid).catchError((Object e) {  // err-ok: J14 선택 필드(근로자 이름)만 생략 표기 — 급여 명세 금액·항목은 그대로(판정 A 선택 이름 필드)
        debugPrint('⚠️ 급여 명세 근로자 조회 실패: $e');
        return null;
      }),
      businessNameLoader: firestoreService
          .getBusinessByIdOrThrow(application.businessId)
          .then<String?>((b) => b?.name)
          .catchError((Object e) {  // err-ok: J14 선택 필드(사업장 이름)만 생략 — 급여 명세 금액·항목은 그대로(판정 A 선택 이름 필드)
        debugPrint('⚠️ 급여 명세 사업장 조회 실패: $e');
        return null;
      }),
      attendance: attendance!,
      wage: attendance!.wageDetail!,
      mode: WageDialogMode.confirmed,
      scheduledBreakMinutes: attendance!.wageDetail!.scheduledBreakMinutes,
      workerView: true,
    );
  }

  /// 상세 정보 다이얼로그 (카드 탭 진입점)
  void _showDetailDialog(BuildContext context) {
    DialogHelper.showSheet(
      context,
      isScrollControlled: true,
      useRootNavigator: true,  // BottomNav까지 dim — modal 계층 명확화
      // [C294-WAGE-D] 상세의 급여 행도 이 카드와 같은 단계 판정(예상 단계일 때만 하루 예상) — 새 조회 0.
      builder: (context) => ScheduleDetailDialog(
        application: application,
        showExpectedWage: ExpectedDailyWage.isExpectedStage(attendance),
      ),
    );
  }

  /// 이 카드가 상태 표(근로자 쪽 짧은 이름)로 그리는 지원 상태 — 표에 있어도 여기 없던 값(초대·만료)은 예전처럼 '알 수 없음'.
  static const _tableStatuses = {
    AppStatus.confirmed,
    AppStatus.pending,
    AppStatus.contractPending,
    AppStatus.rejected,
    AppStatus.canceled,
    AppStatus.autoCanceled,
  };

  /// [J32] 근태 결말 배지의 아이콘(카드 전용) — 근태 상태 표는 아이콘을 두지 않는다(표에 넣으면 다른 화면 표시가 바뀐다).
  static IconData? _attendanceOutcomeIcon(String status) => switch (status) {
        // presentation-ok: J32 승인 예외 — 카드 전용 아이콘만 · 문구·색은 StatusPresentations.ofAttendance
        AttendanceModel.statusNoShow => Icons.cancel,
        // presentation-ok: J32 승인 예외 — 카드 전용 아이콘만 · 문구·색은 StatusPresentations.ofAttendance
        AttendanceModel.statusAbsent => Icons.event_busy,
        // presentation-ok: [P2-귀책] 카드 전용 아이콘만 · 문구·색은 근태 표('출근 확인 필요')
        AttendanceModel.statusNoShowReview => Icons.help_outline,
        _ => null,
      };

  /// 상태 정보 가져오기 — 문구·색·아이콘은 [StatusPresentations](근로자 · 짧은 이름).
  _StatusInfo _getStatusInfo(String status) {
    if (!_tableStatuses.contains(status)) {
      // 표의 모르는 값은 '확인 필요'(J31) — 이 카드는 판정 전까지 예전 '알 수 없음'을 유지한다.
      return _StatusInfo(
        color: AppColors.textSecondary, bg: AppColors.grey100,
        text: '알 수 없음',
        icon: Icons.help_outline,
      );
    }
    final p = StatusPresentations.ofApplication(status, audience: StatusAudience.worker);
    final c = p.tone.colors;
    return _StatusInfo(color: c.fg, bg: c.bg, text: p.short, icon: p.icon!);
  }

  /// ✅ 출근 기록 기반 표시 상태 결정
  _StatusInfo _getDisplayStatus() {
    // [DEVICE-MISMATCH-FIX] 근태 결말(노쇼·결근)은 지원서 상태보다 먼저다.
    //   CONTRACT_PENDING 으로 남은 노쇼 근무가 `계약 진행 중`으로 보였다(DEV 실측).
    if (AppStatus.confirmedStatuses.contains(application.status) &&
        attendance != null) {
      // [J32] 문구·색은 근태 상태 표(노쇼·결근 = error 짝 · DU576/판정139 §3 와 같은 값) · 아이콘만 이 카드 것.
      final outcomeIcon = _attendanceOutcomeIcon(attendance!.status);
      if (outcomeIcon != null) {
        final p = StatusPresentations.ofAttendance(attendance!.status);
        final c = p.tone.colors;
        return _StatusInfo(text: p.label, color: c.fg, bg: c.bg, icon: outcomeIcon);
      }
    }

    // [B2 · 2026-12-02] 근무일이 지났는데 계약이 끝나지 않았으면 `계약 진행 중` 이 아니다(내 지원 배지와 같은 이름 · 서버 상태 그대로).
    if (application.isContractPendingPastWorkAt(AppClock.now())) {
      return _StatusInfo(
        text: '계약 미완료',
        color: AppColors.warningDark, bg: AppColors.warningBg,
        icon: Icons.assignment_late_outlined,
      );
    }

    // 1. CONFIRMED가 아니면 기존 로직
    if (application.status != AppStatus.confirmed) {
      return _getStatusInfo(application.status);
    }

    // 2. attendance 없으면 "확정" — 단, 출근 기록 없이 예정 시간이 끝났으면
    //    더 이상 앞으로의 약속이 아니다(DEV 실측 Zdn7).
    if (attendance == null || attendance!.checkIn == null) {
      if (application.hasShiftEndedAt(AppClock.now())) {
        return _StatusInfo(
          text: '출근 기록 없음',
          color: AppColors.warningDark, bg: AppColors.warningBg,
          icon: Icons.event_busy,
        );
      }
    }
    if (attendance == null) {
      return _StatusInfo(
        text: '확정',
        color: AppColors.successDark, bg: AppColors.successBg,
        icon: Icons.check_circle,
      );
    }

    // 4-0. [12-06] 확정됐지만 계좌 재확인이 필요해 이체가 막힌 건 — '정산 완료'로 말하지 않는다
    //   (월 근무 내역·급여 상세와 같은 판정 · WorkerWageStatus 문구 그대로).
    if (attendance!.isWageConfirmed && attendance!.wageAccountReviewRequired == true) {
      return _StatusInfo(
        text: '지급정보 확인 필요',
        color: AppColors.warningDark, bg: AppColors.warningBg,
        icon: Icons.account_balance_outlined,
      );
    }

    // 4. 급여 최종 확정 (confirmed = 정산완료, transferred = 송금완료)
    if (attendance!.isWageConfirmed || attendance!.isWageTransferred) {
      return _StatusInfo(
        text: attendance!.isWageTransferred ? '송금 완료' : '정산 완료',
        // [DU576] 정산 완료 · 송금 완료 = successBg/successDark(판정139 §3 · 상태명 · 지급 판단 그대로).
        color: AppColors.successDark, bg: AppColors.successBg,
        icon: Icons.verified,
      );
    }

    // 5. 급여 계산 완료 — 관리자 마감 대기
    // presentation-ok: PP-STATUS-PAIR 정산대기 고유 분기 유지(A7_design §5-12)
    if (attendance!.wageStatus == 'calculated') {
      return _StatusInfo(
        text: '정산 대기',
        color: AppColors.warningDark, bg: AppColors.warningBg,
        icon: Icons.hourglass_bottom,
      );
    }

    // 6. 퇴근 완료 — 급여는 아직 확정 전이다.
    //    [DEVICE-MISMATCH-FIX] 홈·수입의 `정산 중`과 같은 이름으로 부른다.
    if (attendance!.checkOut != null) {
      return _StatusInfo(
        text: '정산 중',
        // [DU576] 정산 중 작은 칩 = 중립 grey100/textSecondary(판정139 §3 · checkedOut/purple 전역 토큰 그대로).
        color: AppColors.textSecondary, bg: AppColors.grey100,
        icon: Icons.task_alt,
      );
    }

    // 7. 출근만 완료
    if (attendance!.checkIn != null) {
      // [B2 · 2026-12-02] 그 날 예정 종료가 지났는데 퇴근이 없으면 `근무 중` 이 아니다(내 지원·홈과 같은 사실).
      if (application.hasShiftEndedOn(attendance!.workDate, AppClock.now())) {
        return _StatusInfo(
          text: '퇴근 기록 없음',
          color: AppColors.warningDark, bg: AppColors.warningBg,
          icon: Icons.logout,
        );
      }
      return _StatusInfo(
        text: '근무 중',
        // [DU576] 근무 중 = successBg/successDark(판정139 §3 · 확정과는 이름 · 아이콘으로 구별).
        color: AppColors.successDark, bg: AppColors.successBg,
        icon: Icons.work,
      );
    }

    // 8. 기본 - 확정
    return _StatusInfo(
      text: '확정',
      color: AppColors.successDark, bg: AppColors.successBg,
      icon: Icons.check_circle,
    );
  }

  /// ✅ 급여 표시 (wageType 포함) - 모든 상태 통일
  String _getWageDisplay() {
    // 1. 확정·이체 완료면 공개 실수령 — [P3 · 판정 §1 Q8] 예전 '18,000원 (시급)' 은 실수령 금액 뒤에 급여 유형 꼬리가 붙어
    //   시급처럼 읽혔다. 금액의 단위(실수령)를 말한다: 공개 급여 내역의 effectiveNetWage, 내역이 없으면 displayWage(= 저장 finalWage).
    //   [HB3-VISIBILITY] displayWage·displayWageDetail 은 확정·이체 완료에만 값이 있다.
    final att = attendance;
    final net = att?.displayWageDetail?.effectiveNetWage ?? att?.displayWage;
    if (net != null) return EarningsText.net(net);

    // [F293-WAGE-01] 예상 단계(근태 급여가 아직 산정 전 · 노쇼/결근 아님)에서 시급 약속이면 하루 예상 + 시급.
    //   시각은 이 카드가 보여 주는 application.startTime/endTime(표시 시각 = 계산 입력) · 휴게는 약속 그대로(null = 모름).
    //   산정·확정 단계는 예전 표시 그대로(HB3 미공개 금액을 예상액으로 대신하지 않는다).
    if (ExpectedDailyWage.isExpectedStage(attendance)) {
      final line = ExpectedWageText.combined(ExpectedDailyWage.forPromise(
          wageType: application.wageType,
          rate: application.wage,
          startTime: application.startTime,
          endTime: application.endTime,
          breakMinutes: application.breakMinutes));
      if (line != null) return line;
    }

    // 2. 기본 - application의 wageType 우선 사용
    final wageTypeLabel = application.wageTypeLabel.isNotEmpty
        ? application.wageTypeLabel
        : (attendance?.wageDetail?.wageTypeLabel ?? '');
    // [C294-WAGE-C] 누락 단가(모델 0)를 '0원' 으로 말하지 않는다.
    final formattedWage = ExpectedWageText.rawWage(application.wage);

    return wageTypeLabel.isNotEmpty ? '$formattedWage ($wageTypeLabel)' : formattedWage;
  }
}

/// 상태 정보 클래스
class _StatusInfo {
  final Color color;
  final Color bg; // [DU545] 칩 옅은 면(StatusBadge 짝) — color 는 진한 글 · 아이콘
  final String text;
  final IconData icon;

  _StatusInfo({
    required this.color,
    required this.bg,
    required this.text,
    required this.icon,
  });
}
