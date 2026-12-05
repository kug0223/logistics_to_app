part of 'fixed_worker_management_dialog.dart';

// 날짜 모드(캘린더에서 고른 날) — 머리 띠 · 근무자별 그날 상태 · 대기 요청 승인/거절 줄.
extension _FwDateMode on _FixedWorkerManagementDialogState {
  /// 날짜 모드 서브헤더 (날짜 + 통계 통합)
  Widget _buildDateModeSubHeader(BuildContext context) {
    final date = widget.focusDate!;
    // 날짜와 요일이 같은 달력에서 나온다.
    final title = '${FormatHelper.formatDate(date)} 근무 현황';
    // 날짜 머리 띠는 구역 띠다 — 중립 면 · 선 · 글(일반 모드 통계 줄과 같은 짝). 주말 여부로 제목 색을 바꾸지 않는다(요일은 글에 그대로 있다).

    // 통계 계산
    int normalCount = 0, leaveCount = 0, extraCount = 0, pendingCount = 0;
    for (final w in _fixedWorkers) {
      switch (_getWorkerDayStatus(w.application)) {
        case _WorkerDayStatus.normalWork:        normalCount++;
        case _WorkerDayStatus.leaveApproved:     leaveCount++;
        case _WorkerDayStatus.leavePending:      pendingCount++;
        case _WorkerDayStatus.extraWorkApproved: extraCount++;
        case _WorkerDayStatus.extraWorkPending:  pendingCount++;
        case _WorkerDayStatus.notWorkingDay:
        case _WorkerDayStatus.notInPeriod:       break;
      }
    }

    final hasStats = (normalCount + leaveCount + extraCount + pendingCount) > 0;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 날짜 행
          // 날짜 · 요청 표시를 Wrap 으로 — 넉넉하면 이전처럼 표시가 오른쪽 끝, 좁거나 글자가 크면 날짜 아래 줄로(이전 Row 는 넘쳤다). 날짜 글은 낱말 사이에서만 줄바꿈.
          SizedBox(width: double.infinity, child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: ResponsiveHelper.spacing(context, 8),
            runSpacing: ResponsiveHelper.spacing(context, 4),
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.event, size: ResponsiveHelper.iconSize(context, 15), color: AppColors.grey600),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              Flexible(child: Text(
                TextLayout.keepWords(title),
                semanticsLabel: title,
                style: ResponsiveHelper.smallStyle(context).copyWith(
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              )),
              ]),
              // 불러오지 못한 것을 `요청 없음`으로 말하지 않는다.
              if (_scheduleReqState == _ScheduleReqState.error)
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 8),
                    vertical: ResponsiveHelper.spacing(context, 3),
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.grey200,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '변경 요청 확인 불가',
                    style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey700)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                )
              else if (_scheduleReqState == _ScheduleReqState.loaded &&
                  _pendingRequestsForDate.isNotEmpty)
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 8),
                    vertical: ResponsiveHelper.spacing(context, 3),
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '대기 ${_pendingRequestsForDate.length}건',
                    style: ResponsiveHelper.tinyStyle(context, color: AppColors.warningDark)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
            ],
          )),
          // 통계 행 (근무자 로드 완료 후만 표시)
          if ((!isLoading || _keepRowsWhileLoading) && hasStats) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            Wrap(
              spacing: ResponsiveHelper.spacing(context, 6),
              runSpacing: 4,
              children: [
                if (normalCount > 0) _buildInlineStatChip(context, '출근예정', normalCount, AppColors.textPrimary),
                if (leaveCount > 0)  _buildInlineStatChip(context, '휴무', leaveCount, AppColors.textPrimary),
                if (extraCount > 0)  _buildInlineStatChip(context, '추가근무', extraCount, AppColors.textPrimary),
                if (pendingCount > 0) _buildInlineStatChip(context, '대기', pendingCount, AppColors.textPrimary),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 서브헤더 내 소형 통계 칩
  Widget _buildInlineStatChip(BuildContext context, String label, int count, Color color) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 3),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: AppColors.grey100,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$count',
              style: ResponsiveHelper.tinyStyle(context, color: color)
                  .copyWith(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  /// 특정 근무자의 해당 날짜 상태 계산
  _WorkerDayStatus _getWorkerDayStatus(ApplicationModel app) {
    final date = widget.focusDate!;
    final today = DateTime.utc(date.year, date.month, date.day);

    // 계약 기간 확인
    final startDate = app.desiredStartDate ?? app.workDate;
    final endDate = app.actualResignDate ?? app.workEndDate;
    final start = FormatHelper.toKstDate(startDate);
    if (today.isBefore(start)) return _WorkerDayStatus.notInPeriod;
    if (endDate != null) {
      final end = FormatHelper.toKstDate(endDate);
      if (today.isAfter(end)) return _WorkerDayStatus.notInPeriod;
    }

    // 정규 요일 확인
    final isRegularDay = app.workDays?.contains(FormatHelper.weekday(date)) ?? false;

    // 승인된 휴무 확인
    final isOnLeave = app.isLeaveDateOn(date);
    // 승인된 추가근무 확인
    final hasExtraWork = app.isExtraWorkDateOn(date);

    // 해당 날짜 대기 요청
    final pending = _pendingRequestsForDate
        .where((r) => r.applicationId == app.id)
        .firstOrNull;

    if (isRegularDay) {
      if (isOnLeave) return _WorkerDayStatus.leaveApproved;
      if (pending != null && (pending.isLeaveRequest || pending.isNoWorkRequest)) {
        return _WorkerDayStatus.leavePending;
      }
      return _WorkerDayStatus.normalWork;
    } else {
      if (hasExtraWork) return _WorkerDayStatus.extraWorkApproved;
      if (pending != null && pending.isExtraWorkRequest) {
        return _WorkerDayStatus.extraWorkPending;
      }
      return _WorkerDayStatus.notWorkingDay;
    }
  }

  /// 날짜 모드 상태 배지
  Widget _buildDayStatusBadge(BuildContext context, _WorkerDayStatus status) {
    late Color bg;
    late Color fg;
    late IconData icon;
    late String label;

    switch (status) {
      case _WorkerDayStatus.normalWork:
        bg = AppColors.grey100; fg = AppColors.textSecondary;
        icon = Icons.check_circle_outline; label = '근무일';
      case _WorkerDayStatus.leaveApproved:
        bg = AppColors.grey100; fg = AppColors.textSecondary;
        icon = Icons.beach_access_outlined; label = '휴무';
      case _WorkerDayStatus.leavePending:
        bg = AppColors.warningBg; fg = AppColors.warningDark;
        icon = Icons.hourglass_top_outlined; label = '휴무 요청 중';
      case _WorkerDayStatus.extraWorkApproved:
        bg = AppColors.grey100; fg = AppColors.textSecondary;
        icon = Icons.add_circle_outline; label = '추가근무';
      case _WorkerDayStatus.extraWorkPending:
        bg = AppColors.warningBg; fg = AppColors.warningDark;
        icon = Icons.hourglass_top_outlined; label = '추가근무 요청 중';
      // 비근무일 · 계약기간 외도 읽어야 할 날짜 배지다 — 다른 중립 배지와 같은 짝(grey100 면 · textSecondary 글).
      case _WorkerDayStatus.notWorkingDay:
        bg = AppColors.grey100; fg = AppColors.textSecondary;
        icon = Icons.remove_circle_outline; label = '비근무일';
      case _WorkerDayStatus.notInPeriod:
        bg = AppColors.grey100; fg = AppColors.textSecondary;
        icon = Icons.event_busy_outlined; label = '계약기간 외';
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: fg.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: fg),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Text(label,
              style: ResponsiveHelper.tinyStyle(context, color: fg)
                  .copyWith(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  /// 대기 요청 인라인 승인/거절 버튼
  Widget _buildPendingActions(BuildContext context, ApplicationModel app) {
    final userProvider = Provider.of<UserProvider>(context, listen: false);
    final uid = userProvider.currentUser?.uid;
    if (uid == null) return const SizedBox.shrink();
    final pending = _pendingRequestsForDate
        .where((r) => r.applicationId == app.id)
        .firstOrNull;
    if (pending == null) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 8)),
      child: Row(
        children: [
          if (pending.reason != null && pending.reason!.isNotEmpty) ...[
            Icon(Icons.chat_bubble_outline,
                size: 12, color: AppColors.grey500),
            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
            Expanded(
              child: Text(
                pending.reason!,
                style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ] else
            const Spacer(),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          _buildMiniButton(
            context,
            label: '거절',
            color: AppColors.errorDark,
            onTap: isLoading || _isProcessing || _showingStale ? null : () => _rejectPendingRequest(pending),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          _buildMiniButton(
            context,
            label: '승인',
            color: AppColors.brand,
            filled: true,
            onTap: isLoading || _isProcessing || _showingStale ? null : () => _approvePendingRequest(pending),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniButton(
    BuildContext context, {
    required String label,
    required Color color,
    bool filled = false,
    required VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 12),
          vertical: ResponsiveHelper.spacing(context, 5),
        ),
        decoration: BoxDecoration(
          color: filled ? (_showingStale ? AppColors.disabledBackground : color) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: filled ? (_showingStale ? AppColors.disabledBackground : color) : Colors.transparent),
        ),
        child: Text(
          label,
          style: ResponsiveHelper.tinyStyle(
            context,
            color: _showingStale ? AppColors.textDisabled : (filled ? AppColors.textOnDark : color),
          ).copyWith(fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}
