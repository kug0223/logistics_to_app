part of 'wage_confirm_dialog.dart';

// 급여 관리 대화상자(미계산 · 계산 완료 · 마감) — 머리 · 탭 · 탭별 목록 · 선택 막대 · 근무자 카드.
extension _WageConfirmTabs on _WageConfirmDialogState {
  /// [J4] 카드 상태 칩 — 이름·색은 급여 표(관리자) 정본.
  ({String label, Color color}) _wageStageChip(String wageStatus) {
    final p = StatusPresentations.ofWage(wageStatus);
    return (label: p.label, color: p.solid);
  }

  /// 헤더
  Widget _buildHeader(BuildContext context, ThemeData theme, String dateStr) {
    return AppModalHeader(
      title: '급여 관리',
      subtitle: TextLayout.joinParts('$dateStr · ${widget.businessName}'),
      onClose: () => Navigator.pop(context, _hasChanges),
    );
  }

  /// 탭바

  Widget _buildTabBar(BuildContext context, ThemeData theme) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      // [TEXT-LAYOUT-CONSUMER.29] 320dp·1.3 에서 '미확 / 정', 2.0 에서 '확정'(내역 잘림)으로 보였다.
      //   근태 화면(.28)과 같은 기준 — 세 탭이 한 줄에 안 들어가면 가로 스크롤, 탭 이름은 한 줄.
      child: LayoutBuilder(builder: (context, c) {
      final tabsFit = TextLayout.tabsFit(context, c.maxWidth, 3);
      return TabBar(
        controller: _tabController,
        isScrollable: !tabsFit,
        tabAlignment: tabsFit ? null : TabAlignment.start,
        labelPadding: tabsFit
            ? null
            : EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 12)),
        labelColor: theme.primaryColor,
        unselectedLabelColor: AppColors.grey500,
        indicatorColor: theme.primaryColor,
        indicatorWeight: 3,
        labelStyle: ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.bold),
        unselectedLabelStyle: ResponsiveHelper.bodyStyle(context),
        tabs: [
          Tab(
            child: AppTabLabel(
              label: StatusPresentations.ofWage(AttendanceModel.wagePending).label,
              count: _pendingWorkers.length,
              badgeColor: AppColors.warning,
              urgent: _pendingWorkers.isNotEmpty,
            ),
          ),
          Tab(
            child: AppTabLabel(
              label: StatusPresentations.ofWage(AttendanceModel.wageCalculated).label,
              count: _calculatedWorkers.length,
              badgeColor: theme.primaryColor,
            ),
          ),
          Tab(
            child: AppTabLabel(
              label: StatusPresentations.ofWage(AttendanceModel.wageConfirmed).label,
              count: _transferredWorkers.length,
              badgeColor: AppColors.grey500,
            ),
          ),
        ],
      );
      }),
    );
  }

  /// 미계산 탭 — 파트+시간대별 그룹 레이아웃
  Widget _buildPendingTab(BuildContext context, ThemeData theme) {
    if (_pendingWorkers.isEmpty) {
      return const AppEmptyState(
        icon: Icons.check_circle_outline,
        title: '미계산 급여 없음',
        subtitle: '퇴근한 근무자가 여기에 보여요',
      );
    }

    // 파트+시간대별 그룹화 (입력 순서 유지)
    final groups = <String, List<ApplicationModel>>{};
    for (final app in _pendingWorkers) {
      groups.putIfAbsent(_getGroupKey(app), () => []).add(app);
    }

    final groupEntries = groups.entries.toList();
    return _WageTabColumn(
      children: [
        _buildRatesBanner(context),
        _buildSelectionBar(context, theme, _pendingWorkers, _pendingSelectedIds, true),
        Expanded(
          child: ListView.builder(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
              itemCount: groupEntries.length,
              itemBuilder: (_, i) => _buildGroupSection(
                  context, theme, groupEntries[i].value, _pendingSelectedIds),
            ),
        ),
        _buildBottomSection(context, theme, _pendingSelectedIds, true),
      ],
    );
  }

  /// 계산 완료 탭 (calculated · 근로자 비공개)
  Widget _buildCalculatedTab(BuildContext context, ThemeData theme) {
    if (_calculatedWorkers.isEmpty) {
      return const AppEmptyState(
        icon: Icons.receipt_long_outlined,
        title: '계산 완료된 급여 없음',
        subtitle: '미계산 탭에서 급여를 계산하면 여기에 보여요',
      );
    }

    final mixedTypes = _calculatedWorkers.map((a) => a.selectedWorkType).toSet().length > 1;
    return _WageTabColumn(
      children: [
        _buildSelectionBar(context, theme, _calculatedWorkers, _calculatedSelectedIds, false),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
            itemCount: _calculatedWorkers.length,
            itemBuilder: (context, index) {
              final app = _calculatedWorkers[index];
              final attendance = widget.attendanceMap[app.id];
              final isConfirmed = attendance?.wageStatus == AttendanceModel.wageConfirmed;
              // [12-07] 상태 칩은 카드 위에 겹쳐 띄우지 않고 접힌 줄 안에 둔다(금액과 겹치지 않게).
              return RepaintBoundary(
                child: _buildWorkerCard(context, theme, app, _calculatedSelectedIds, false,
                    isSelectable: !isConfirmed,
                    showWorkType: mixedTypes,
                    status: isConfirmed ? _wageStageChip(AttendanceModel.wageConfirmed) : null),
              );
            },
          ),
        ),
        _buildBottomSection(context, theme, _calculatedSelectedIds, false),
      ],
    );
  }

  /// 마감내역 탭 (wageConfirmed = 마감, wageTransferred = 이체 완료 · 이름은 급여 표)
  Widget _buildTransferredTab(BuildContext context, ThemeData theme) {
    if (_transferredWorkers.isEmpty) {
      return const AppEmptyState(
        icon: Icons.done_all,
        title: '마감 내역 없음',
        subtitle: '계산 완료 탭에서 마감하면 여기에 보여요',
      );
    }

    final confirmedIds = _transferredWorkers
        .where((a) => widget.attendanceMap[a.id]?.wageStatus == AttendanceModel.wageConfirmed)
        .map((a) => a.id)
        .toSet();
    final confirmedCount = confirmedIds.length;
    final transferredCount = _transferredWorkers.length - confirmedCount;
    final isAllSelected = confirmedIds.isNotEmpty &&
        _transferredSelectedIds.containsAll(confirmedIds);
    final mixedTypes = _transferredWorkers.map((a) => a.selectedWorkType).toSet().length > 1;

    return _WageTabColumn(
      children: [
        // 안내 바: 마감 N명 / 이체 완료 N명 + 전체선택
        Container(
          padding: ResponsiveHelper.symmetricPadding(context, horizontal: 16, vertical: 10),
          color: AppColors.grey50,
          child: Row(
            children: [
              if (confirmedCount > 0) ...[
                AppCheckbox(
                  value: isAllSelected,
                  activeColor: AppColors.brand,
                  onTap: () {
                    setState(() {
                      if (isAllSelected) {
                        _transferredSelectedIds.removeAll(confirmedIds);
                      } else {
                        _transferredSelectedIds.addAll(confirmedIds);
                      }
                    });
                  },
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              ],
              Expanded(
                child: Text(
                  [
                    if (confirmedCount > 0) '${StatusPresentations.ofWage(AttendanceModel.wageConfirmed).label} $confirmedCount명',
                    if (transferredCount > 0) '${StatusPresentations.ofWage(AttendanceModel.wageTransferred).label} $transferredCount명',
                  ].join(' · '),
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
            itemCount: _transferredWorkers.length,
            itemBuilder: (context, index) {
              final app = _transferredWorkers[index];
              final isConfirmed = confirmedIds.contains(app.id);
              // [12-07] 다른 두 탭과 같은 접힘 카드 — 체크박스는 마감만(마감 취소 대상).
              // [J5 · DEVICE6 감사 §4] 휴게 칩은 마감 탭에도 0분 포함 같은 방식으로 보인다 — 직접 편집은 미계산만
              //   (isPending=false → 칩 탭은 명세 열기 · 편집 표시 없음 · 마감 명세는 읽기 전용).
              return RepaintBoundary(
                child: _buildWorkerCard(context, theme, app, _transferredSelectedIds, false,
                    isSelectable: isConfirmed,
                    showWorkType: mixedTypes,
                    status: _wageStageChip(isConfirmed ? AttendanceModel.wageConfirmed : AttendanceModel.wageTransferred),
                    onSelect: () => setState(() {
                          if (!_transferredSelectedIds.remove(app.id)) _transferredSelectedIds.add(app.id);
                        })),
              );
            },
          ),
        ),
        // 하단 버튼
        Container(
          padding: ResponsiveHelper.cardPadding(context),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            border: Border(top: BorderSide(color: theme.dividerColor)),
          ),
          // 폭이 240 × 글자 배율보다 좁으면 세로로 쌓는다(「마감 취소 (N명)」 낱말 안 끊김 · 같은 파일 하단 묶음 선례 · 표시 휴리스틱).
          child: LayoutBuilder(builder: (context, c) {
          final wide = TextLayout.fits(context, c.maxWidth, 240);
          return Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: wide ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: wide ? 1 : 0,
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, _hasChanges),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.grey600,
                    side: BorderSide(color: theme.dividerColor),
                    padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
                    ),
                  ),
                  child: Text(
                    '닫기',
                    style: ResponsiveHelper.bodyStyle(context),
                  ),
                ),
              ),
              if (_transferredSelectedIds.isNotEmpty) ...[
                SizedBox(width: ResponsiveHelper.spacing(context, 8), height: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  flex: wide ? 1 : 0,
                  child: ElevatedButton.icon(
                    onPressed: _isProcessing ? null : _reverseCloseWages,
                    icon: _isProcessing
                        ? SizedBox(
                            width: ResponsiveHelper.spacing(context, 18),
                            height: ResponsiveHelper.spacing(context, 18),
                            child: const CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.textOnDark,
                            ),
                          )
                        : Icon(Icons.undo,
                            size: ResponsiveHelper.iconSize(context, 18),
                            color: AppColors.textOnDark),
                    label: Text(
                      '${WageStageText.cancelClose} (${_transferredSelectedIds.length}명)',
                      style: ResponsiveHelper.bodyStyle(context)
                          .copyWith(color: AppColors.textOnDark, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brand,
                      foregroundColor: AppColors.textOnDark,
                      padding: EdgeInsets.symmetric(
                        vertical: ResponsiveHelper.spacing(context, 14),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          );
          }),
        ),
      ],
    );
  }

  /// 선택 바
  Widget _buildSelectionBar(BuildContext context, ThemeData theme, List<ApplicationModel> workers, Set<String> selectedIds, bool isPending) {
    final hasSelection = selectedIds.isNotEmpty;
    // Tab 1 eligibility: wageConfirmed rows are read-only in Tab 1.
    // Tab 0 (isPending=true): all workers are wagePending → all eligible.
    final eligibleIds = isPending
        ? workers.map((a) => a.id).toSet()
        : workers
            .where((a) => widget.attendanceMap[a.id]?.wageStatus != AttendanceModel.wageConfirmed)
            .map((a) => a.id)
            .toSet();
    final selectAll = eligibleIds.isNotEmpty && selectedIds.containsAll(eligibleIds);
    final accentColor = theme.primaryColor;

    return Container(
      padding: ResponsiveHelper.symmetricPadding(context, horizontal: 16, vertical: 10),
      color: AppColors.grey50,
      child: Row(
        children: [
          AppCheckbox(
            value: selectAll,
            activeColor: accentColor,
            onTap: () => setState(() {
              if (!selectAll) {
                selectedIds.addAll(eligibleIds);
              } else {
                selectedIds.removeAll(eligibleIds);
              }
            }),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          // [DU630b] '전체 선택' 뒤 알약이 한 줄에 안 들어가면 알약이 다음 줄로(320×640 · 2.0 오른쪽 넘침 39).
          Expanded(child: Wrap(spacing: ResponsiveHelper.spacing(context, 6), runSpacing: ResponsiveHelper.spacing(context, 4), crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(
            '전체 선택',
            style: ResponsiveHelper.smallStyle(context).copyWith(
              color: AppColors.grey700,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (hasSelection) ...[
            Container(
              padding: ResponsiveHelper.symmetricPadding(context, horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: accentColor,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '${selectedIds.length}명 선택',
                style: ResponsiveHelper.tinyStyle(context).copyWith(
                  color: AppColors.textOnDark,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
          ])),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          Text(
            '총 ${workers.length}명',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400),
          ),
        ],
      ),
    );
  }

  /// 근무자 카드 — [12-07 대표] 100명이면 목록이 끝없이 길어졌다. 기본은 **접힌 한 줄**:
  ///   선택 · 이름 · (업무 — 목록에 업무가 섞일 때만) · 적용 시각 · 근태 표시 · 금액.
  ///   줄(체크박스 제외)을 누르면 펼쳐서 실제 출퇴근 · 계산식 · 공제 · 휴게 · 명세를 본다. 선택 동작은 그대로다.
  Widget _buildWorkerCard(
    BuildContext context,
    ThemeData theme,
    ApplicationModel app,
    Set<String> selectedIds,
    bool isPending, {
    bool isSelectable = true,
    bool showWorkType = false,
    ({String label, Color color})? status,
    VoidCallback? onSelect,
  }) {
    final user = widget.userMap[app.uid];
    final attendance = widget.attendanceMap[app.id];
    final wage = _calculatedWages[app.id];
    final isSelected = selectedIds.contains(app.id);
    final isExpanded = _expandedWorkerIds.contains(app.id);
    final accentColor = theme.primaryColor;
    double sp(double v) => ResponsiveHelper.spacing(context, v);

    final name = PersonName.worker(user?.name);
    final inTime = Kst.trimToHm(attendance?.checkIn) ?? '-';
    final outTime = Kst.trimToHm(attendance?.checkOut) ?? '-';
    // [12-07 대표] 금액 = 이 근무의 실수령(effectiveNetWage · 공제가 없으면 세전과 같다) — 아래 '선택 합계'와 같은 값.
    //   옆에 붙던 '시급' 칩은 단가의 이름이지 금액의 이름이 아니었다. 임금 형태·단가는 펼친 계산식 줄에 둔다.
    final amount = wage?.formattedNetWage ?? (_isInitializing ? '계산 중' : '계산 정보 없음');
    final flags = _wageFlags(app);

    // [Phase 3.1] 휴게 확인 필요 — 확정 전에 처리할 일이라 접힌 상태에서도 보인다.
    final scheduledBreakMins = _getScheduledBreakMinutes(app);
    final needsReview = _workerBreakReviewRequired[app.id] == true && _workerBreakReviewed[app.id] != true && isPending;

    // 체크박스 — 터치 영역 44dp. 이 영역 탭은 선택만 하고 펼치지 않는다.
    final Widget lead = isSelectable
        ? GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSelect ?? () => _handleWorkerCheckboxTap(app, selectedIds),
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(child: AppCheckbox(value: isSelected, activeColor: accentColor)),
            ),
          )
        : SizedBox(width: sp(12), height: 44);

    final info = Wrap(
      spacing: sp(6),
      runSpacing: sp(2),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // [TEXT-LAYOUT-CONSUMER.29] 이름은 말줄임하지 않는다.
        Text(
          TextLayout.identity(name),
          semanticsLabel: name,
          style: ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.bold),
        ),
        if (showWorkType) _buildCardChip(context, app.selectedWorkType, accentColor),
        // 급여에 적용되는 시각(계산 기준) — 자르지 않는다.
        Text(
          TextLayout.range(inTime, outTime),
          semanticsLabel: '$inTime ~ $outTime',
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
        ),
        if (flags.isNotEmpty) _buildFlagSummary(context, flags),
        if (status != null) _buildCardChip(context, status.label, status.color),
      ],
    );

    Widget amountText() => Text(
          amount,
          style: ResponsiveHelper.subtitleStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            color: status != null ? AppColors.grey700 : accentColor,
          ),
        );
    final chevron = Icon(
      isExpanded ? Icons.expand_less : Icons.expand_more,
      color: AppColors.grey400,
      size: ResponsiveHelper.iconSize(context, 20),
    );

    final head = InkWell(
      onTap: () => setState(() {
        if (!_expandedWorkerIds.remove(app.id)) _expandedWorkerIds.add(app.id);
      }),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: EdgeInsets.only(right: sp(8)),
        // 금액 + 펼침 표시가 이름 줄 옆에 들어가지 않으면(좁은 폭 · 큰 글자) 아래 줄 오른쪽으로 내린다.
        child: LayoutBuilder(builder: (context, c) {
          if (TextLayout.fits(context, c.maxWidth, 240)) {
            return Row(children: [
              lead,
              Expanded(child: Padding(padding: EdgeInsets.symmetric(vertical: sp(4)), child: info)),
              SizedBox(width: sp(8)),
              amountText(),
              chevron,
            ]);
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              lead,
              Expanded(child: Padding(padding: EdgeInsets.symmetric(vertical: sp(4)), child: info)),
            ]),
            Padding(
              padding: EdgeInsets.only(bottom: sp(6)),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                Flexible(child: amountText()),
                chevron,
              ]),
            ),
          ]);
        }),
      ),
    );

    return Container(
      margin: EdgeInsets.only(bottom: sp(8)),
      decoration: isSelected
          ? CommonWidgets.compactCardDecoration().copyWith(border: Border.all(color: accentColor, width: 2))
          : CommonWidgets.compactCardDecoration(),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            head,
            if (needsReview) _buildBreakReviewStrip(context, app, scheduledBreakMins),
            if (isExpanded)
              _buildCardDetail(context, app, attendance, wage, isPending, accentColor),
          ],
        ),
      ),
    );
  }

  /// 작은 글자 칩(업무 · 단계).
  Widget _buildCardChip(BuildContext context, String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: ResponsiveHelper.tinyStyle(context).copyWith(color: color, fontWeight: FontWeight.w600),
        ),
      );

  /// 휴게 확인 필요 — 접혀 있어도 보인다(확정 전에 할 일). 누르면 휴게 시트.
  Widget _buildBreakReviewStrip(BuildContext context, ApplicationModel app, int scheduledBreakMins) {
    return GestureDetector(
      onTap: () => _showBreakReviewSheet(context, app),
      child: Container(
        margin: EdgeInsets.fromLTRB(
            ResponsiveHelper.spacing(context, 10), 0, ResponsiveHelper.spacing(context, 10), ResponsiveHelper.spacing(context, 8)),
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 10),
          vertical: ResponsiveHelper.spacing(context, 6),
        ),
        decoration: BoxDecoration(
          color: AppColors.warning.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, size: 14, color: AppColors.warningDark),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Expanded(
              child: Text(
                '휴게 확인 필요 · 계약 ${FormatHelper.formatCompactHours(scheduledBreakMins)} 공제 예정',
                style: ResponsiveHelper.tinyStyle(context).copyWith(
                  color: AppColors.warningDark,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '확인',
              style: ResponsiveHelper.tinyStyle(context).copyWith(
                color: AppColors.warningDark,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 펼친 내용 — 실제 출퇴근(다를 때만) · 계산식 · 공제 · 연장 · 휴게 칩 · 명세.
  ///   칩·명세 밖 빈 곳을 눌러도 명세가 열린다(예전 카드 탭과 같은 길).
  Widget _buildCardDetail(
    BuildContext context,
    ApplicationModel app,
    AttendanceModel? attendance,
    WageDetailModel? wage,
    bool isPending,
    Color accentColor,
  ) {
    double sp(double v) => ResponsiveHelper.spacing(context, v);
    // [Phase 3.1] 총 적용 휴게시간 — 계산 완료 후에는 wageDetail에서, 미계산 상태는 추정값
    final breakMins = wage?.breakMinutes ?? _getEffectiveBreak(app);
    final appliedSchedBreak = wage?.effectiveAppliedScheduledBreak ?? _getAppliedScheduledBreak(app);
    final additionalBreakMins = wage?.effectiveAdditionalBreak ?? _getAdditionalBreak(app);
    final scheduledBreakMins = _getScheduledBreakMinutes(app);
    final hasBreakDetail = (appliedSchedBreak < scheduledBreakMins && scheduledBreakMins > 0) || additionalBreakMins > 0;
    final breakText = hasBreakDetail
        ? _formatBreakBadgeText(breakMins, appliedSchedBreak, scheduledBreakMins, additionalBreakMins)
        : '무급휴게 ${FormatHelper.formatCompactHours(breakMins)}';
    final deducted = wage?.totalCollectedDeduction ?? 0;

    final breakChip = GestureDetector(
      // [DU1 · 82_residual_corrections_1 §2] 칩 편집은 **미확정(pending)만**. 계산된 급여의 정정은 명세(저장값 base) 경로로만 한다.
      onTap: isPending ? () => _showBreakReviewSheet(context, app) : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.successBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.successDark.withValues(alpha: 0.2)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.pause_circle_outline, size: 11, color: AppColors.successDark),
            SizedBox(width: sp(3)),
            // [R7-P4.4E.6B] 휴게 문구 자체가 줄어들 수 있어야 좁은 폭에서 넘치지 않는다.
            Flexible(
              child: Text(
                hasBreakDetail ? TextLayout.keepWords(breakText) : TextLayout.unit(breakText),
                semanticsLabel: breakText,
                style: ResponsiveHelper.tinyStyle(context).copyWith(
                  color: AppColors.successDark,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (isPending) ...[
              SizedBox(width: sp(3)),
              Icon(Icons.edit_outlined, size: 10, color: AppColors.successDark.withValues(alpha: 0.6)),
            ],
          ],
        ),
      ),
    );

    return InkWell(
      onTap: () => _showWageDetailDialog(app, isCalculated: !isPending),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: EdgeInsets.fromLTRB(sp(12), 0, sp(12), sp(10)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Divider(height: 1, color: AppColors.grey100),
            SizedBox(height: sp(6)),
            // 근무자가 실제로 누른 시각 — 급여 적용 시각과 다를 때만
            _buildPunchDivergenceRow(context, attendance),
            if (wage != null) ...[
              Padding(
                padding: EdgeInsets.only(top: sp(4)),
                child: _buildWageFormulaLine(context, wage, accentColor),
              ),
              // 금액이 실수령일 때만 세전·공제를 함께 — 공제가 없으면 금액 = 세전이라 쓰지 않는다.
              if (deducted != 0)
                Padding(
                  padding: EdgeInsets.only(top: sp(3)),
                  child: Text(
                    '세전 ${wage.formattedTotal} · 공제 ${FormatHelper.formatWage(deducted)}',
                    style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500),
                  ),
                ),
              SizedBox(height: sp(6)),
              // [Phase 6] 추가 근무 canonical breakdown
              _buildCanonicalOvertimeSection(context, wage),
            ],
            SizedBox(height: sp(2)),
            Row(
              children: [
                Expanded(
                  child: Align(alignment: Alignment.centerLeft, child: breakChip),
                ),
                Text(
                  '명세',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                Icon(Icons.chevron_right, color: AppColors.grey400, size: ResponsiveHelper.iconSize(context, 18)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── [Phase 3.1] Break Review ────────────────────────────────
}
