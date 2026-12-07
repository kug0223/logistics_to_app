import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../providers/user_provider.dart';

// Models
import '../../../models/core/work_detail_model.dart';
import '../../../models/core/to_model.dart';
import '../../../models/ui/admin_to_list_ui_models.dart';
import '../../../models/ui/invite_capacity_state.dart';

// Controllers
import '../../../controllers/workforce_controller.dart';

// Services
import '../../../services/firestore_service.dart';

// Providers

// Utils
import '../../../utils/format_helper.dart';
import '../../../utils/close_state_utils.dart';
import '../../../presentation/status_tables.dart';
import '../../../utils/responsive_helper.dart';

// Theme
import '../../../theme/app_colors.dart';

// Widgets
import '../../work_type_icon.dart';

// Dialogs
import '../../../screens/business_admin/dialogs/work_applicants_dialog.dart';
import '../../../utils/posting_presentation_mode.dart';
import '../../../utils/staffing_clock.dart';
import '../../../utils/expected_daily_wage.dart';

/// ✨ 업무 상세 행 위젯 (간소화된 디자인)
/// 
/// 개선 사항:
/// - 좌측 컬러 인디케이터
/// - 정보 간소화 (업무명 + 시간 + 인원)
/// - 상태별 색상 적용
class WorkDetailRow extends StatefulWidget {
  final WorkDetailModel work;
  final int confirmedCount;
  final int pendingCount;
  final TOItem toItem;
  final FirestoreService firestoreService;
  final VoidCallback onChanged;
  final VoidCallback? onLocalStatsChanged;
  final void Function(Set<String> affectedTOIds)? onAffectedTOsChanged;  // 🔥 추가

  /// [POSTING-V2-01B] 지원 통계 조회가 실패한 상태.
  /// true면 확정/대기/미충원 수치를 표시하지 않는다 — 조회 실패는 0이 아니다.
  /// 업무명·시간·급여는 TO/슬롯 문서에서 오므로 그대로 유효하다.
  final bool statsFailed;

  /// [R7-P1-2 DEVICE.1D] 카드와 **같은** 판정. 여기서 다시 계산하지 않는다.
  final PostingPresentationMode mode;

  /// [POSTING-V2-01B] 통계 재조회. null이면 재시도 버튼을 숨긴다.
  final VoidCallback? onRetryStats;

  const WorkDetailRow({
    super.key,
    required this.work,
    required this.confirmedCount,
    required this.pendingCount,
    required this.toItem,
    required this.firestoreService,
    required this.onChanged,
    this.onLocalStatsChanged,
    this.onAffectedTOsChanged,  // 🔥 추가
    this.statsFailed = false,
    this.mode = PostingPresentationMode.active,
    this.onRetryStats,
  });

  @override
  State<WorkDetailRow> createState() => _WorkDetailRowState();
}

class _WorkDetailRowState extends State<WorkDetailRow> {
  DateTime _buildNow = StaffingClock.now();

  @override
  void didUpdateWidget(WorkDetailRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.work != widget.work) _buildNow = StaffingClock.now();
  }

  // 실근무 표시 = 하루 예상과 같은 분 계산(종료 = 시작 → 24시간으로 말하지 않음 · 서식 그대로).
  String get _netWorkTimeStr {
    final net = ExpectedDailyWage.netMinutesOf(
        widget.work.startTime, widget.work.endTime, widget.work.breakMinutes);
    return net == null ? '' : FormatHelper.formatCompactHours(net);
  }

  /// [F293-WAGE-01] 하루 예상 금액 — 공용 helper(원문 시각 · 유형 여부를 아는 forWorkDetail).
  ExpectedDailyWage get _expected => ExpectedDailyWage.forWorkDetail(widget.work);

  /// 급여 한 줄 — 시급이면 공용 문구(`ExpectedWageText.combined`), 아니면 예전 '일급 N원'(붙임 공백 그대로).
  String _wageLine() {
    final c = ExpectedWageText.combined(_expected);
    // 알려진 비시급 단가 누락(0 이하)은 '0원' 대신 '급여 확인 필요'.
    if (c == null) return '${widget.work.wageTypeLabel} ${ExpectedWageText.rawWage(widget.work.wage)}';
    // 조각 안의 띄어쓰기만 붙임 공백(U+00A0)으로 — 예전 '시급 N원' 과 같은 방식(낱말 묶음 표지는 넣지 않는다:
    //   보이는 글자 그대로 찾을 수 있어야 한다 · e2_invited_reader IR-7).
    return c.split(' · ').map((piece) => piece.replaceAll(' ', ' ')).join(' · ');
  }

  /// 저장된 마감 시각 — 데이터 초기화 후 항상 존재
  DateTime? get _effectiveDeadline => widget.work.applicationDeadline;

  // 급여 색상
  // 시급=초록·일급=주황이라 녹색(확정·충원)·주황(부족·마감) 의미색과 겹쳤다 —
  //   시급/일급은 앞의 라벨이 말한다. 대표 패턴(S041 업무 카드·S073 일정 카드)처럼 임금은 브랜드색 하나. 마감은 회색 그대로.
  Color _wageColor(bool isClosed) {
    if (isClosed) return AppColors.grey600;
    return AppColors.brand;
  }

  // ✅ workDetailId로 조회
  int get _confirmedCount {
    final stats = widget.work.lookupByIdentity(widget.toItem.workDetailStats);
    return stats?['confirmed'] ?? widget.confirmedCount;
  }
  
  int get _pendingCount {
    final stats = widget.work.lookupByIdentity(widget.toItem.workDetailStats);
    return stats?['pending'] ?? widget.pendingCount;
  }
  
  @override
  Widget build(BuildContext context) {
    // [POSTING-V2-01B] 통계 실패 시 isFull을 판정하지 않는다.
    // 0/N을 근거로 '모집중'이나 '모집 완료'를 주장할 수 없다.
    final isFull =
        !widget.statsFailed && _confirmedCount >= widget.work.requiredCount;
    // work.isFull은 항상 false(모델에 통계 없음) → 로컬 isFull 사용
    // [U1 · A-1] 행 마감은 공통 업무 행 판정 하나 — 공고 머리(그 날짜 행들의 합성)와 같은 답.
    //   슬롯 저장 상태 closed · 공고 수동 마감 · 날짜 경과 · 업무 마감/지원 마감 · 정원 충족(통계 실패면 모름).
    final isClosed = CloseStateUtils.isWorkRowClosed(
        widget.toItem, widget.toItem.to, widget.work, StaffingClock.now(),
        workFull: isFull);
    final isEmergency = widget.work.isEmergencyOpen;

    Color statusColor;
    if (isFull) {
      statusColor = AppColors.success;
    } else if (isClosed) {
      statusColor = AppColors.grey400;
    } else if (isEmergency) {
      statusColor = AppColors.error;
    } else {
      statusColor = widget.toItem.to.isLongTerm ? AppColors.longTerm : AppColors.shortTerm;
    }

    final wageColor = _wageColor(isClosed);
    // [B8 · 개념 지도 C8] 미충원 = 공용 부족 식(staffingShortageOf) 하나 — 통계를 모르면 null(정원을 미충원으로 말하지 않는다 ·
    //   UNKNOWN != ZERO) · 종료된 행은 0 · 음수 없음.
    final missing = staffingShortageOf(
      capacity: inviteCapacityStateOf(
        canonicalConfirmed: widget.statsFailed ? null : _confirmedCount,
        requiredCount: widget.work.requiredCount,
        isClosed: isClosed,
      ),
      requiredCount: widget.work.requiredCount,
      seatedConfirmed: _confirmedCount,
    );

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _showApplicantsDialog(context),
          borderRadius: BorderRadius.circular(10),
          child: Stack(
            children: [
              Container(
                padding: EdgeInsets.fromLTRB(
                  3 + ResponsiveHelper.spacing(context, 12),
                  ResponsiveHelper.spacing(context, 12),
                  ResponsiveHelper.spacing(context, 12),
                  ResponsiveHelper.spacing(context, 12),
                ),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.grey200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                // ① 업무명(소형아이콘 포함)
                //
                // [R7-P1-PRODUCT §10] `지원자 N` 칩을 제거했다.
                //
                //   그 N은 `_confirmedCount + _pendingCount`였다. 확정된 사람을
                //   지원자라고 부른 것이다. ALfit에서 지원은 관심이고 확정은
                //   약속이라 둘은 다른 상태이며, 이 카드에서 이미 선언한
                //   불변식이기도 하다 — admin_to_group_card의 staffing line:
                //   "확정과 대기를 합치지 않는다. 둘을 더한 숫자는 채워지지
                //   않은 자리를 채워진 것처럼 보이게 한다."
                //
                //   실기기에서 `확정 1 / 필요 2 · 대기 0`인 업무가 `지원자 1`로
                //   보였다. 그 1은 지원자가 아니라 확정자였다.
                //
                //   라벨만 고쳐 PENDING을 세게 하면 아래 ⑤의 `대기 N`과 완전히
                //   같은 말이 된다. 같은 사실을 한 줄 위에서 반복할 이유가 없어
                //   칩을 없앤다 — 세던 값은 ⑤가 합치지 않고 그대로 말한다.
                Row(
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: FormatHelper.parseColor(widget.work.workTypeBackgroundColor),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Center(
                        child: WorkTypeIcon.buildFromString(
                          widget.work.workTypeIcon,
                          color: FormatHelper.parseColor(widget.work.workTypeColor),
                          size: 11,
                        ),
                      ),
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                    Expanded(
                      child: Text(
                        widget.work.workType,
                        style: ResponsiveHelper.bodyStyle(context).copyWith(
                          fontWeight: FontWeight.w600,
                          color: isClosed ? AppColors.grey500 : AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                // ② 데이터 바 — 통계 실패 시 진행률을 그리지 않는다
                if (!widget.statsFailed) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                  _buildProgressBar(isClosed),
                ],
                SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                // ③ 시간 + 임금 (한 줄)
                Row(
                  children: [
                    Icon(Icons.access_time,
                        size: ResponsiveHelper.iconSize(context, 12),
                        color: AppColors.grey400),
                    SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                    // [E2-NARROW] 시급은 사실이라 자르지 않는다 — 320dp × 1.3 에서
                    //   `시급 1…` 로 금액이 사라졌다. 좁으면 다음 줄로 흐르고,
                    //   시각·금액 덩어리 안에서는 붙임 공백(U+00A0)으로 끊기지 않게 한다.
                    Flexible(
                      child: Text.rich(
                        TextSpan(children: [
                          TextSpan(
                            text: '${widget.work.startTime} ~ ${widget.work.endTime}',
                            style: ResponsiveHelper.smallStyle(context,
                                color: AppColors.grey600),
                          ),
                          if (_netWorkTimeStr.isNotEmpty)
                            TextSpan(
                              text: ' ($_netWorkTimeStr)',
                              style: ResponsiveHelper.tinyStyle(context)
                                  .copyWith(color: AppColors.grey500),
                            ),
                          // [F293-WAGE-01] 시급 업무 = '하루 예상 N원 · 시급 N원'(주금액 먼저) + 짧은 말 '예상·세전'.
                          //   계산할 수 없으면 '시급 N원 · 예상 금액 확인 필요'(0원 금지). 일급 · 월급은 예전 그대로.
                          //   계산 입력 = 이 줄이 보여 주는 같은 시각 · 휴게(위 실근무와 같은 원천).
                          //   [E2-NARROW] 조각 안은 붙임 공백으로 붙이고 줄은 구분점(·) 옆에서만 바뀐다(금액이 끊기지 않게).
                          TextSpan(
                            text: '  ·  ${_wageLine()}',
                            style: ResponsiveHelper.smallStyle(context,
                                    color: wageColor)
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                          if (_expected.isEstimate)
                            TextSpan(
                              text: ' ${ExpectedWageText.shortNote}',
                              style: ResponsiveHelper.tinyStyle(context)
                                  .copyWith(color: AppColors.grey500),
                            ),
                        ]),
                      ),
                    ),
                  ],
                ),
                // ④ 상태배지 + 마감시간 (단기만)
                if (!widget.toItem.to.isLongTerm) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 5)),
                  // [E2-NARROW] 배지 + 마감 시각이 320/360dp × 2.0 에서 넘쳤다
                  //   (통합 렌더 실측). 마감 묶음(아이콘+시각)은 쪼개지 않고
                  //   다음 줄로 흐르게 한다 — 시각은 사실이라 자르지 않는다.
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: ResponsiveHelper.spacing(context, 6),
                    runSpacing: ResponsiveHelper.spacing(context, 3),
                    children: [
                      _buildWorkStatusBadge(context, isClosed: isClosed),
                      if (_effectiveDeadline != null)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.timer_off_outlined,
                                size: ResponsiveHelper.iconSize(context, 12),
                                color: isClosed ? AppColors.grey400 : AppColors.warningDark),
                            SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                            Text(
                              '마감 ${FormatHelper.formatTime(_effectiveDeadline!)}',
                              style: ResponsiveHelper.smallStyle(context,
                                  color: isClosed ? AppColors.grey400 : AppColors.warningDark),
                            ),
                          ],
                        ),
                    ],
                  ),
                ],
                SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                // ⑤ 확정/대기/미충원 도트 + N/total
                // [POSTING-V2-01B] 조회 실패를 '확정 0 · 미충원 N'으로 표시하지 않는다
                // [R7-P1-2 DEVICE.1D] 운영이 끝난 공고에서는 `미충원 2 · 0/2`
                //   를 그대로 두지 않는다 — 과거의 실패처럼 읽힌다.
                //   lifecycle(mode)과 data state(statsFailed)는 다른 축이므로
                //   순서대로 본다: 끝났는가 → 아는가.
                if (!widget.mode.showsCurrentStaffing)
                  _buildOperationEndedRow(context, known: !widget.statsFailed)
                else if (widget.statsFailed)
                  _buildStatsErrorRow(context)
                else
                  _buildPersonnelStatus(context, isFull, isClosed, missing),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 3,
                  decoration: BoxDecoration(
                    color: statusColor,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(10),
                      bottomLeft: Radius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 확정(녹색) + 대기(앰버) + 잔여(회색) 수평 데이터 바
  Widget _buildProgressBar(bool isClosed) {
    final total = widget.work.requiredCount;
    if (total <= 0) return const SizedBox.shrink();
    final confirmedRatio = (_confirmedCount / total).clamp(0.0, 1.0);
    final pendingRatio = ((_confirmedCount + _pendingCount) / total).clamp(0.0, 1.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        return ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox(
            height: 5,
            child: Stack(
              children: [
                Container(width: w, color: AppColors.grey100),
                if (pendingRatio > 0)
                  Container(
                    width: w * pendingRatio,
                    color: isClosed
                        ? AppColors.grey300
                        : AppColors.warning.withValues(alpha: 0.55),
                  ),
                if (confirmedRatio > 0)
                  Container(
                    width: w * confirmedRatio,
                    color: isClosed ? AppColors.grey400 : AppColors.success,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

/// 인원 현황 — 확정/대기/미충원 컬러 도트 + N/total 우측 정렬
  Widget _buildPersonnelStatus(
    BuildContext context,
    bool isFull,
    bool isClosed,
    int? missing,
  ) {
    final confirmedColor = isClosed ? AppColors.grey400 : AppColors.success;
    final pendingColor = isClosed ? AppColors.grey400 : AppColors.warning;
    final missingColor = AppColors.grey400;
    final textColor = isClosed ? AppColors.grey500 : AppColors.grey700;

    // [E2-NARROW] 점+숫자 세 묶음을 한 Row 에 고정 폭으로 늘어놓아 320dp × 1.3,
    //   411dp × 2.0 에서 RenderFlex 가 넘쳤다(통합 렌더 실측). 묶음은 쪼개지 않고
    //   (`대기` 와 `1` 이 갈라지지 않게) 남은 폭 안에서 다음 줄로 흐르게 한다.
    //   N/total 은 오른쪽에 그대로 둔다.
    Widget group(Color dot, String text) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildDot(dot),
            SizedBox(width: ResponsiveHelper.spacing(context, 3)),
            Text(text,
                style: ResponsiveHelper.tinyStyle(context, color: textColor)),
          ],
        );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Wrap(
            spacing: ResponsiveHelper.spacing(context, 8),
            runSpacing: ResponsiveHelper.spacing(context, 2),
            children: [
              // [R7-P1-2 DEVICE.1C] 업무 상세도 공고 요약과 같은 말을 쓴다 — 운영 집계는 `충원`.
              group(confirmedColor, '충원 $_confirmedCount'),
              group(pendingColor, '대기 $_pendingCount'),
              group(missingColor, missing == null ? '미충원 확인 불가' : '미충원 $missing'),
            ],
          ),
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 8)),
        Text(
          '$_confirmedCount/${widget.work.requiredCount}',
          style: ResponsiveHelper.smallStyle(context,
                  color: isFull
                      ? AppColors.successDark
                      : AppColors.grey600)
              .copyWith(fontWeight: FontWeight.w700),
        ),
      ],
    );
  }

  /// [POSTING-V2-01B] 지원 통계 조회 실패 행 — 숫자 자리에 실패 사실을 둔다.
  /// [R7-P1-2 DEVICE.1D] 운영이 끝난 업무 — 현재 수치를 말하지 않는다.
  ///
  ///   원래 필요 인원과 사람 이력은 그대로 남는다. 여기서 내리는 것은
  ///   `지금 몇 자리가 비었는가` 라는 **질문**이다.
  ///
  ///   [POSTING-ENDED-STAFFING.27] `운영 종료` 가 인원 정보를 **대신하지** 않는다 — 상태와
  ///   기록된 인원(`충원 c / 필요 r`, 접힌 카드와 같은 단어)을 함께 둔다. `미충원`·진행 막대색
  ///   같은 지금 할 일 표현은 쓰지 않는다. 통계를 모르면 숫자 대신 `인원 확인 불가`.
  Widget _buildOperationEndedRow(BuildContext context, {required bool known}) {
    return Row(
      children: [
        Icon(Icons.event_available,
            size: ResponsiveHelper.iconSize(context, 13),
            color: AppColors.grey500),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        Flexible(
          child: Text(
            known
                ? '운영 종료  ·  충원 $_confirmedCount / 필요 ${widget.work.requiredCount}'
                : '운영 종료  ·  인원 확인 불가',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
          ),
        ),
        if (!known && widget.onRetryStats != null)
          TextButton(
            onPressed: widget.onRetryStats,
            style: TextButton.styleFrom(
              padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 6)),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text('재시도',
                style: ResponsiveHelper.tinyStyle(context,
                        color: Theme.of(context).primaryColor)
                    .copyWith(fontWeight: FontWeight.w700)),
          ),
      ],
    );
  }

  Widget _buildStatsErrorRow(BuildContext context) {
    return Row(
      children: [
        Icon(Icons.cloud_off_rounded,
            size: ResponsiveHelper.iconSize(context, 12),
            color: AppColors.grey500),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        Expanded(
          child: Text(
            '지원 현황을 불러오지 못했습니다',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
            // [DU1 구현60 · 감사60 §5] 1줄 말줄임을 풀었다 — 320@2.0 에서 `지원 현황을 …` 으로
            //   잘려 무엇이 실패했는지 읽을 수 없었다. 줄바꿈으로 전문을 보인다.
          ),
        ),
        if (widget.onRetryStats != null)
          TextButton(
            onPressed: widget.onRetryStats,
            style: TextButton.styleFrom(
              padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 6)),
              // [DU1 구현60 · 감사60 §5] 실패 복구 행동의 터치 최소 48×48 — 320@2.0 76.7×34.0,
              //   360@1.0 44.2×17.0 였다(Size.zero+shrinkWrap). 배율로 줄이지 않는 고정 하한.
              minimumSize: const Size(48, 48),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text('재시도',
                style: ResponsiveHelper.tinyStyle(context,
                        color: Theme.of(context).primaryColor)
                    .copyWith(fontWeight: FontWeight.w700)),
          ),
      ],
    );
  }

  Widget _buildDot(Color color) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
  /// ✨ 업무 상태 배지 (마감/예약/모집중)
  Widget _buildWorkStatusBadge(BuildContext context, {required bool isClosed}) {
    final to = widget.toItem.to;
    final slot = widget.toItem.slot;

    // 1. 마감됨 — [U1] 이름·아이콘·색은 공용 상태 표(공고 '마감')에서 받는다.
    if (isClosed) {
      final p = StatusPresentations.ofPosting(TOStatus.closed);
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 6),
          vertical: ResponsiveHelper.spacing(context, 2),
        ),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              p.icon ?? Icons.lock,
              size: ResponsiveHelper.iconSize(context, 9),
              color: p.fg,
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 3)),
            Text(
              p.short,
              style: ResponsiveHelper.tinyStyle(
                context,
                color: p.fg,
              ),
            ),
          ],
        ),
      );
    }
    
    // 2. 예약 — slot.visibleFrom(슬롯 레벨) 또는 TO 레벨 스케줄
    // slot.visibleFrom은 슬롯 레벨 예약공개 — SlotStatusUtil과 동일 우선순위로 체크 필수
    // status='SCHEDULED'는 isPendingPublish와 별개 경로 — 둘 다 체크해야 예약 배지가 표시됨
    final slotScheduled = slot?.visibleFrom != null && slot!.visibleFrom!.isAfter(_buildNow);
    if (slotScheduled || to.status == TOStatus.scheduled || to.isPendingPublish) {
      // [4I.1A] "예약" → "예약 공개" / publishAt 경과 시 "공개 대기"
      final publishAt = slot?.visibleFrom ?? to.publishAt;
      final isOverdue = publishAt != null && publishAt.isBefore(_buildNow);
      final scheduledLabel = isOverdue ? '공개 대기' : '예약 공개';
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 6),
          vertical: ResponsiveHelper.spacing(context, 2),
        ),
        decoration: BoxDecoration(
          color: AppColors.scheduledBg,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          scheduledLabel,
          style: ResponsiveHelper.tinyStyle(
            context,
            color: AppColors.scheduledDark,
          ),
        ),
      );
    }
    
    // 3. 모집중 — [R7-P1-2] green 은 달성(모집 완료)에 남기고 진행 중은 파랑.
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: AppColors.brandSurface, // [R6 J36] 모집중 = 진행 → brand(대표 12-04 · 공고 표와 같은 토큰)
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '모집중',
        style: ResponsiveHelper.tinyStyle(
          context,
          color: AppColors.brand,
        ),
      ),
    );
  }

  /// 지원자 다이얼로그 표시
  Future<void> _showApplicantsDialog(BuildContext context) async {
    final result = await showDialog<WorkApplicantsDialogResult>(
      context: context,
      builder: (context) => WorkApplicantsDialog(
        toItem: widget.toItem,
        work: widget.work,
        onChanged: widget.onChanged,
        // [POSTING-V2-02G.1] 공고 카드 진입도 알림 진입과 같은 계약을 쓴다 —
        //   권한은 이 공고가 속한 사업장 기준이다. SubAdmin이 다른 배정 사업장을
        //   선택 중이어도 판정이 달라지지 않는다.
        targetPermissions: context
            .read<UserProvider>()
            .permissionsForBusiness(widget.toItem.to.businessId),
      ),
    );
    
    // ⭐ 다이얼로그 닫힌 후 로컬 업데이트 반영
    if (result != null && result.hasChanges && mounted) {
      setState(() {});  // 자기 자신 rebuild
      widget.onLocalStatsChanged?.call();  // 부모 TOGroupCard rebuild
      widget.onChanged();  // 그룹 카드 헤더 통계 갱신 (전체 reload)
      // [POSTING-V2-02B.2] 확정·거절은 Home의 인력 부족·지원 검토 건수를 바꾼다.
      //   공고 탭 자신은 위 onChanged로 이미 갱신됐다.
      // [ISG2-REFRESH] 초대만 바뀐 경우는 Home 숫자가 그대로다 — 깨우지 않는다.
      if (result.homeRelevant) {
        WorkforceController.notifyDataChanged(
          origin: AdminMutationOrigin.jobs,
        );
      }

      // 🔥 충돌로 영향받은 다른 TO가 있으면 상위에 알림
      if (result.affectedTOIds.isNotEmpty) {
        widget.onAffectedTOsChanged?.call(result.affectedTOIds);
      }
    }
  }
}