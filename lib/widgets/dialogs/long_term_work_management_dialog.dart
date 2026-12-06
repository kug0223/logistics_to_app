import 'package:flutter/material.dart';
import '../../theme/app_colors.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:intl/intl.dart';
import '../../models/core/application_model.dart';
import '../../services/firestore_service.dart';
import '../../utils/toast_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/format_helper.dart';
import '../../utils/resign_auto_approval.dart';
import '../../utils/responsive_helper.dart';  // ⭐ 추가
import '../pickers/date_picker_bottom_sheet.dart';
import 'styled_dialog.dart';
import '../common/app_empty_state.dart';
import '../../utils/text_layout.dart';
import '../../api/api_code.dart';
import '../../utils/server_reject_codes.dart' show serverOutcomeUnknownCodes, serverRejectCodeOf, adminActionErrorMessage, requestActionErrorMessage, requestActionNeedsReload;
import '../../time/time.dart';
import '../../presentation/presentation.dart' show StatusPresentations;

/// 고정근무 관리 다이얼로그
class LongTermWorkManagementDialog extends StatefulWidget {
  final List<ApplicationModel> applications;
  final VoidCallback onChanged;

  const LongTermWorkManagementDialog({
    super.key,
    required this.applications,
    required this.onChanged,
  });

  @override
  State<LongTermWorkManagementDialog> createState() =>
      _LongTermWorkManagementDialogState();
}

class _LongTermWorkManagementDialogState
    extends State<LongTermWorkManagementDialog> {
  final FirestoreService _firestoreService = FirestoreService();
  bool _isProcessing = false;

  @override
  Widget build(BuildContext context) {
    // 확정된 장기 근무만 필터링 (퇴사/해지 완료 제외)
    final longTermWorks = widget.applications
        .where((app) =>
            app.isLongTermApplication &&
            AppStatus.confirmedStatuses.contains(app.status) &&
            !app.isTerminationApproved)
        .toList();

    return AppModalShell(
      children: [
        AppModalHeader(
          title: '고정근무 관리',
          onClose: () => Navigator.pop(context),
        ),
        // 본문
        Expanded(
          child: longTermWorks.isEmpty
              ? _buildEmptyState()
              : Builder(builder: (context) {
                  final now = AppClock.now();
                  return ListView.builder(
                    padding: ResponsiveHelper.cardPadding(context),
                    itemCount: longTermWorks.length,
                    itemBuilder: (context, index) =>
                        _buildWorkCard(longTermWorks[index], now),
                  );
                }),
        ),
      ],
    );
  }

  /// 빈 상태
  /// [DU271] 직접 그린 빈 상태(disabledColor 아이콘·bodySmall 글자) → 공용 AppEmptyState(DU248 값, 문구 같음)
  Widget _buildEmptyState() {
    return const AppEmptyState(
      icon: Icons.work_off,
      title: '확정된 고정근무가 없습니다',
    );
  }

  /// 근무 카드
  Widget _buildWorkCard(ApplicationModel app, DateTime now) {
    final hasResignRequest = app.resignStatus != null;
    final isPending = app.resignStatus == AppStatus.pending;
    final isRejected = app.resignStatus == AppStatus.rejected;
    // [12-06 같은 유형 점검] 서버(callableRequestResignation)와 같은 조건 — 승인된 퇴사(D-기간 동안 CONFIRMED 유지) ·
    //   진행 중인 계약해지(EXIT-MUTEX)에는 퇴사 요청 버튼을 두지 않는다(예전: 버튼이 보이고 서버가 거절).
    final resignDecided = app.resignStatus == AppStatus.approved || app.resignStatus == AppStatus.autoApproved;
    final terminationOpen = app.terminationStatus == AppStatus.pending;

    // [DU271] 그림자 Card → 흰 면·radius 16·grey200 선(시안 카드)
    return Container(
      margin: EdgeInsets.only(
        bottom: ResponsiveHelper.spacing(context, 12),
      ),
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.grey200),
      ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 사업장명
            Row(
              children: [
                Icon(
                  Icons.business, 
                  size: ResponsiveHelper.iconSize(context, 18),  // ⭐ 변경
                  color: AppColors.textSecondary, // [DU271] 대표색 → 중립 아이콘
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경
                Expanded(
                  child: Text(
                    TextLayout.identity(app.businessName),
                    semanticsLabel: app.businessName,
                    style: ResponsiveHelper.subtitleStyle(context),  // ⭐ 변경
                  ),
                ),
              ],
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),  // ⭐ 변경

            // 근무 기간
            _buildInfoRow(
              Icons.calendar_today,
              '근무 기간',
              app.workPeriodDisplay,
              shown: TextLayout.keepWords(app.workPeriodDisplay),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경

            // 근무 요일
            if (app.workDaysDisplay != null)
              _buildInfoRow(
                Icons.event_repeat,
                '근무 요일',
                app.workDaysDisplay!,
                shown: TextLayout.keepWords(app.workDaysDisplay!),
              ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경

            // 근무 시간
            _buildInfoRow(
              Icons.access_time,
              '근무 시간',
              '${app.startTime} ~ ${app.endTime}',
              shown: TextLayout.range(app.startTime, app.endTime),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),  // ⭐ 변경

            // 업무 유형 & 급여
            // [DU271] 큰 글자(DU256 규칙)에서는 반 폭 두 칸 대신 위·아래 두 줄(B320 '상/하/차'·'12/,0/00/원')
            if (MediaQuery.textScalerOf(context).scale(10) >= 13) ...[
              _buildInfoRow(Icons.work, '업무', app.selectedWorkType,
                  shown: TextLayout.identity(app.selectedWorkType)),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              _buildInfoRow(Icons.attach_money, '급여', FormatHelper.formatWage(app.wage),
                  shown: TextLayout.keepWords(FormatHelper.formatWage(app.wage))),
            ] else
              Row(
                children: [
                  Expanded(
                    child: _buildInfoRow(
                      Icons.work,
                      '업무',
                      app.selectedWorkType,
                      shown: TextLayout.identity(app.selectedWorkType),
                    ),
                  ),
                  Expanded(
                    child: _buildInfoRow(
                      Icons.attach_money,
                      '급여',
                      FormatHelper.formatWage(app.wage),
                      shown: TextLayout.keepWords(FormatHelper.formatWage(app.wage)),
                    ),
                  ),
                ],
              ),

            // 퇴사 요청 상태 표시
            if (hasResignRequest) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 16)),  // ⭐ 변경
              _buildResignStatusBanner(app, now),
            ],

            SizedBox(height: ResponsiveHelper.spacing(context, 16)),  // ⭐ 변경

            // 버튼
            // [DU271] 퇴사 진입은 중립 테두리 버튼(DU245 — 위험색은 확인 순간에만). 이전 빨강 테두리 3.68·빨강 채움 3.68·주황 2.16.
            if (isPending)
              // 퇴사 요청 대기 중 - 취소 버튼만
              _entryButton(Icons.cancel_outlined, '퇴사 요청 취소', () => _handleCancelResignRequest(app))
            else if (resignDecided || terminationOpen)
              const SizedBox.shrink()
            else if (isRejected)
              // 퇴사 거절됨 - 재요청 버튼
              _entryButton(Icons.refresh, '퇴사 재요청', () => _handleResignRequest(app))
            else
              // 정상 상태 - 퇴사 요청 버튼
              _entryButton(Icons.exit_to_app, '퇴사 요청', () => _handleResignRequest(app)),
          ],
        ),
    );
  }

  /// [DU271] 퇴사 진입 버튼 — 공용 Outlined 테마(grey300 선·48) + 보조색 글자, 낱말 단위 줄바꿈. 아이콘·문구·동작은 같다.
  Widget _entryButton(IconData icon, String label, VoidCallback onPressed) => SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: onPressed,
          icon: Icon(icon),
          label: Text(TextLayout.keepWords(label), semanticsLabel: label),
          style: OutlinedButton.styleFrom(foregroundColor: AppColors.textSecondary),
        ),
      );

  /// 퇴사 상태 배너
  Widget _buildResignStatusBanner(ApplicationModel app, DateTime now) {
    Color bgColor;
    Color textColor;
    IconData icon;
    String statusText;
    String? detailText;

    // [R6-B J31/J32] 이름·아이콘·색 = 퇴사 표(StatusPresentations.resign) 한 곳 — '퇴사 승인 대기중' → '퇴사 승인 대기 중'(A7 §5-3)
    //   · 거절 error → neutral(A7 §5-19 · 지난 사건) · 승인 아이콘 check_circle → 표 check_circle_outline.
    final rs = StatusPresentations.ofResign(app.resignStatus);
    switch (app.resignStatus) {
      case AppStatus.pending: // presentation-ok: J31 이름·아이콘·색 = 퇴사 표 · 이 분기는 날짜·사유 안내 문장만
        bgColor = rs.bg;
        textColor = rs.fg;
        icon = rs.icon!;
        statusText = rs.label;
        final requestDate = Kst.format(app.resignRequestDate ?? AppClock.now(), 'M월 d일');
        // [D3-RETRO-EXCLUDE] 소급 요청은 자동 승인되지 않는다 — 일정은 서버와 같은 식(KST 날짜)으로 정한다.
        //   이전 식(경과 시간 floor)은 D+3 이 지나면 음수 일수를 보였다.
        final plan = ResignAutoApproval.of(
          requestedAt: app.resignRequestedAt,
          requestDate: app.resignRequestDate,
          now: now,
        );
        detailText = '$requestDate 퇴사 요청 (${plan.workerDetailText})';
        break;
      case AppStatus.rejected: // presentation-ok: J31 이름·아이콘·색 = 퇴사 표 · 이 분기는 날짜·사유 안내 문장만
        bgColor = rs.bg;
        textColor = rs.fg;
        icon = rs.icon!;
        statusText = rs.label;
        detailText = app.resignRejectReason ?? '사유 없음';
        break;
      case AppStatus.approved:
      case AppStatus.autoApproved: // presentation-ok: J31 이름·아이콘·색 = 퇴사 표 · 이 분기는 날짜·사유 안내 문장만
        bgColor = rs.bg;
        textColor = rs.fg;
        icon = rs.icon!;
        statusText = rs.label;
        final resignDate = Kst.format(app.actualResignDate ?? AppClock.now(), 'M월 d일');
        detailText = '$resignDate자로 퇴사 처리';
        break;
      default:
        return const SizedBox.shrink();
    }

    return Container(
      padding: ResponsiveHelper.cardPadding(context),  // ⭐ 변경
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12), // [DU271] 선 제거(다른 안내 면과 같음)
      ),
      child: Row(
        children: [
          Icon(
            icon, 
            color: textColor, 
            size: ResponsiveHelper.iconSize(context, 20),  // ⭐ 변경
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 12)),  // ⭐ 변경
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  TextLayout.keepWords(statusText),
                  semanticsLabel: statusText,
                  style: ResponsiveHelper.bodyStyle(  // ⭐ 변경
                    context,
                    color: textColor,
                  ).copyWith(fontWeight: FontWeight.bold),
                ),
                ...[
                SizedBox(height: ResponsiveHelper.spacing(context, 4)),  // ⭐ 변경
                // [DU271] tiny·알파 0.8 → smallStyle 같은 진한 색, 낱말 단위(화면 읽기는 원문)
                Text(
                  TextLayout.keepWords(detailText),
                  semanticsLabel: detailText,
                  style: ResponsiveHelper.smallStyle(context, color: textColor),
                ),
              ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 정보 행
  /// [DU271] 아이콘·이름 textSecondary, 값 본문색 w600(이전 grey600 4.61). 값 표시만 줄바꿈 단위([shown], 화면 읽기는 원문).
  ///   큰 글자(DU256 규칙)에서는 이름 줄 위·값 아래(아이콘 폭만큼 들여쓰기) — 좁은 값 칸에서 음절이 끊겼다.
  Widget _buildInfoRow(IconData icon, String label, String value, {String? shown}) {
    final iconW = Icon(
      icon,
      size: ResponsiveHelper.iconSize(context, 16),
      color: AppColors.textSecondary,
    );
    final gap = ResponsiveHelper.spacing(context, 8);
    final labelW = Text(
      '$label: ',
      style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
    );
    final valueW = Text(
      shown ?? value,
      semanticsLabel: value,
      style: ResponsiveHelper.smallStyle(context,
          color: AppColors.textPrimary, fontWeight: FontWeight.w600),
    );
    if (MediaQuery.textScalerOf(context).scale(10) >= 13) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [iconW, SizedBox(width: gap), Flexible(child: labelW)]),
          Padding(
            padding: EdgeInsets.only(left: ResponsiveHelper.iconSize(context, 16) + gap),
            child: valueW,
          ),
        ],
      );
    }
    return Row(
      children: [
        iconW,
        SizedBox(width: gap),
        labelW,
        Expanded(child: valueW),
      ],
    );
  }

  /// 퇴사 요청
  Future<void> _handleResignRequest(ApplicationModel app) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      // [12-06 FSM P4 · 판정 FSM_policy_bundle_decision_1 P4] 계약 기간이 이미 끝난 관계는 달력 범위가 비었다
      //   (오늘 ≤ 날짜 ≤ 지난 종료일 → 고를 날 0). 날짜 범위를 넓혀 소급 정책을 바꾸지 않고, 서버의 기존 계약 그대로
      //   계약 종료일로 요청한다(지난 날짜 = 자동 승인 없이 관리자 검토).
      final end = app.workEndDate;
      final endedAlready = end != null &&
          FormatHelper.toKstDate(end).isBefore(FormatHelper.toKstDate(AppClock.now()));
      final resignDate = endedAlready
          ? end
          : await DatePickerBottomSheet.show(
              context: context,
              title: '퇴사 희망일 선택',
              minDate: AppClock.now(),
              maxDate: end ?? AppClock.now().add(const Duration(days: 365)),
            );

      if (resignDate == null || !mounted) return;

      // [D3-RETRO-EXCLUDE] 희망일이 오늘(KST)보다 이르면 소급 요청 — 서버가 자동 승인하지 않는다.
      final isRetro = ResignAutoApproval.isRetro(
          requestedAt: AppClock.now(), requestDate: resignDate);
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: '퇴사 요청',
        message:
            '${endedAlready ? '계약 기간이 끝난 근무예요. 계약 종료일인 ' : ''}'
            '${DateFormat('yyyy년 M월 d일').format(resignDate)}자로 퇴사 요청합니다.\n\n'
            '${isRetro
                ? '✓ 지난 날짜로 요청하면 자동 승인되지 않고 관리자가 직접 검토합니다\n'
                : '✓ 관리자가 3일 이내에 승인/거절합니다\n'
                  '✓ 3일 후에도 처리가 없으면 자동 승인됩니다\n'}'
            '✓ 승인 전까지 요청을 취소할 수 있습니다\n\n'
            '요청하시겠습니까?',
        confirmText: '퇴사 요청',
        confirmColor: AppColors.errorDark, // [DU271] 확정 순간의 위험색은 유지하고 읽히게(3.68 → errorDark)
      );

      if (!confirmed || !mounted) return;

      // [12-06 FSM 소급 C2] 끝난 관계는 날짜를 보내지 않는다 — 서버가 저장된 계약 종료일을 효력일로 쓴다(기존 fallback).
      //   명시 날짜는 30일 이전 소급 금지에 걸려, 종료 후 30일이 지난 미결정 관계는 요청 자체가 막혔다.
      //   확인창의 날짜(app.workEndDate)와 서버 효력일(저장된 workEndDate)은 같은 값이다.
      final success = await _firestoreService.requestResignation(
        applicationId: app.id,
        resignDate: endedAlready ? null : resignDate,
      );

      if (!mounted) return;
      if (success) {
        ToastHelper.showSuccess('퇴사 요청이 완료되었습니다.');
        widget.onChanged();
        // 이 창은 열 때 받은 목록을 그린다 — 남겨 두면 방금 한 요청이 반영되지 않은 버튼이 그대로 보였다.
        //   닫고, 뒤 화면이 새로 읽은 상태로 보여 준다.
        Navigator.pop(context);
      } else {
        ToastHelper.showError('퇴사 요청 중 오류가 발생했습니다.');
      }
    } on FirebaseFunctionsException catch (e) {
      // 예전에는 모든 실패가 '퇴사 요청 중 오류' 하나였다 — 응답만 끊기고 서버는 PENDING 을 기록한 경우에도
      //   실패라고 말했고(3일 뒤 자동 승인), 재시도는 '이미 진행 중' 거절을 같은 오류로 보여 창이 그대로 남았다.
      if (!mounted) return;
      final msg = e.message ?? '';
      final reason = serverRejectCodeOf(e);
      if (reason == 'RESIGN_ALREADY_DECIDED') {
        ToastHelper.showInfo('이미 퇴사가 승인됐어요.');
        _reloadParentAndClose();
      } else if (reason == 'RESIGN_ALREADY_REQUESTED' ||
          (reason == null && e.code == ApiCode.failedPrecondition && msg.contains('이미 진행 중인 퇴사 요청'))) { // 옛 서버 호환
        // 이미 접수돼 있다(앞선 시도가 실제로 기록됐을 수 있다) — 실패가 아니라 현재 상태로 맞춘다.
        ToastHelper.showSuccess('이미 퇴사 요청이 접수돼 있어요.');
        _reloadParentAndClose();
      } else if (serverOutcomeUnknownCodes.contains(e.code)) { // [R6-C2 · J16] 표준 결과 모름 집합(aborted 포함) — 화면별 집합 0
        // 결과를 모른다 — 요청이 접수됐을 수 있으니 실패로 단정하지 않고, 뒤 화면이 서버 상태를 다시 읽게 한다.
        ToastHelper.showWarning('응답을 받지 못했어요. 퇴사 요청이 접수됐는지 목록에서 확인해 주세요.');
        _reloadParentAndClose();
      } else {
        // 서버의 거절 사유(해지 진행 중 · 탈퇴 중 · 제재 등)를 그대로 보인다.
        ToastHelper.showError(adminActionErrorMessage(e, fallback: '퇴사 요청 중 오류가 발생했습니다.'));
      }
    } catch (e) {
      if (mounted) ToastHelper.showError('퇴사 요청 중 오류가 발생했습니다.');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 서버 상태가 이 창이 그린 목록과 달라졌을 수 있다 — 뒤 화면이 다시 읽게 하고 닫는다.
  void _reloadParentAndClose() {
    widget.onChanged();
    if (mounted) Navigator.pop(context);
  }

  /// 퇴사 요청 취소
  Future<void> _handleCancelResignRequest(ApplicationModel app) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: '퇴사 요청 취소',
        message: '퇴사 요청을 취소하시겠습니까?',
        confirmText: '취소하기',
        confirmColor: AppColors.brand, // [DU271] 요청 취소는 위험 행동이 아니다(warning 위 흰 2.16 → 대표색)
      );

      if (!confirmed || !mounted) return;

      final success = await _firestoreService.cancelResignRequest(app.id);

      if (!mounted) return;
      if (success) {
        ToastHelper.showSuccess('퇴사 요청이 취소되었습니다.');
        widget.onChanged();
        Navigator.pop(context); // 위와 같다 — 낡은 목록을 남기지 않는다
      }
    } catch (e) {
      // [12-06 감사2 F4] 이미 승인·처리된 요청 등 서버 사유와 결과 모름을 구분해 말한다. 상태가 바뀌었으면 낡은 창을 닫는다.
      if (mounted) ToastHelper.showError(requestActionErrorMessage(e, action: '퇴사 요청 취소'));
      if (mounted && requestActionNeedsReload(e)) {
        widget.onChanged();
        Navigator.pop(context);
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }
}