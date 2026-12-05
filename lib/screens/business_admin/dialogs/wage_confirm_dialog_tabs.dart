part of 'wage_confirm_dialog.dart';

// 급여 확정 대화상자 — 머리 · 탭 · 탭별 목록 · 선택 막대 · 근무자 카드.
extension _WageConfirmTabs on _WageConfirmDialogState {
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
              label: '미확정',
              count: _pendingWorkers.length,
              badgeColor: AppColors.warning,
              urgent: _pendingWorkers.isNotEmpty,
            ),
          ),
          Tab(
            child: AppTabLabel(
              label: '확정내역',
              count: _calculatedWorkers.length,
              badgeColor: theme.primaryColor,
            ),
          ),
          Tab(
            child: AppTabLabel(
              label: '마감내역',
              count: _transferredWorkers.length,
              badgeColor: AppColors.grey500,
            ),
          ),
        ],
      );
      }),
    );
  }

  /// 미확정 탭 — 파트+시간대별 그룹 레이아웃
  Widget _buildPendingTab(BuildContext context, ThemeData theme) {
    if (_pendingWorkers.isEmpty) {
      return const AppEmptyState(
        icon: Icons.check_circle_outline,
        title: '미확정 인원이 없습니다',
        subtitle: '당일명단 → 확인탭에서 출근 처리한 근무자가\n퇴근 완료 후 여기에 표시됩니다',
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

  /// 급여확정 탭 (calculated + confirmed 통합)
  Widget _buildCalculatedTab(BuildContext context, ThemeData theme) {
    if (_calculatedWorkers.isEmpty) {
      return const AppEmptyState(
        icon: Icons.receipt_long_outlined,
        title: '급여 확정된 인원이 없습니다',
        subtitle: '미확정 탭에서 급여를 계산·확정하면\n여기에 표시됩니다',
      );
    }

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
              return RepaintBoundary(child: Stack(
                children: [
                  _buildWorkerCard(context, theme, app, _calculatedSelectedIds, false, isSelectable: !isConfirmed),
                  if (isConfirmed)
                    Positioned(
                      top: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.success,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '최종확정',
                          style: ResponsiveHelper.tinyStyle(context).copyWith(
                            color: AppColors.textOnDark,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ));
            },
          ),
        ),
        _buildBottomSection(context, theme, _calculatedSelectedIds, false),
      ],
    );
  }

  /// 마감내역 탭 (wageConfirmed = 최종확정, wageTransferred = 송금완료)
  Widget _buildTransferredTab(BuildContext context, ThemeData theme) {
    if (_transferredWorkers.isEmpty) {
      return const AppEmptyState(
        icon: Icons.done_all,
        title: '마감된 내역이 없습니다',
        subtitle: '확정내역 탭에서 마감하면\n최종 확정되어 여기에 표시됩니다',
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

    return _WageTabColumn(
      children: [
        // 안내 바: 최종확정 N명 / 송금완료 N명 + 전체선택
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
                    if (confirmedCount > 0) '최종확정 $confirmedCount명',
                    if (transferredCount > 0) '송금완료 $transferredCount명',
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
              final user = widget.userMap[app.uid];
              final attendance = widget.attendanceMap[app.id];
              final wage = _calculatedWages[app.id];

              final name = user?.name ?? '이름 없음';
              final workTime = '${attendance?.checkIn?.split(':').take(2).join(':') ?? '-'} ~ ${attendance?.checkOut?.split(':').take(2).join(':') ?? '-'}';
              final workHours = wage?.workHours.toStringAsFixed(1) ?? '-';
              final netWage = wage != null
                  ? FormatHelper.formatWage(wage.effectiveNetWage)
                  : '계산 정보 없음';
              final isTransferred =
                  attendance?.wageStatus == AttendanceModel.wageTransferred;
              final isConfirmed =
                  attendance?.wageStatus == AttendanceModel.wageConfirmed;
              final isSelected = _transferredSelectedIds.contains(app.id);

              return RepaintBoundary(child: GestureDetector(
                onTap: () => _showWageDetailDialog(app, isCalculated: true),
                child: Container(
                  margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isSelected ? AppColors.brand : AppColors.grey200,
                      width: isSelected ? 1.5 : 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.shadow04,
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: ResponsiveHelper.cardPadding(context),
                    // [DU630b] 카드 안 폭이 200 × 글자 배율보다 좁으면 상태 배지 · 금액을 이름 블록 아래로(세로 Flex · 표시 휴리스틱).
                    child: LayoutBuilder(builder: (context, c) {
                    final wide = TextLayout.fits(context, c.maxWidth, 200);
                    return Flex(
                      direction: wide ? Axis.horizontal : Axis.vertical,
                      crossAxisAlignment: wide ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                      children: [
                        // 체크박스 (wageConfirmed만)
                        if (isConfirmed) ...[
                          AppCheckbox(
                            value: isSelected,
                            activeColor: AppColors.brand,
                            onTap: () {
                              setState(() {
                                if (isSelected) {
                                  _transferredSelectedIds.remove(app.id);
                                } else {
                                  _transferredSelectedIds.add(app.id);
                                }
                              });
                            },
                          ),
                          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                        ],
                        // 좌측: 이름 + 파트 + 시간
                        Expanded(
                          flex: wide ? 1 : 0,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  // [TEXT-LAYOUT-CONSUMER.29] 이름은 말줄임하지 않는다.
                                  Flexible(
                                    child: Text(
                                      TextLayout.identity(name),
                                      semanticsLabel: name,
                                      style: ResponsiveHelper.bodyStyle(context)
                                          .copyWith(fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                  SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppColors.grey100,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      app.selectedWorkType,
                                      style: ResponsiveHelper.tinyStyle(context).copyWith(
                                        color: AppColors.grey600,
                                        fontWeight: FontWeight.w600,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: 1,
                                    ),
                                  ),
                                ],
                              ),
                              SizedBox(height: ResponsiveHelper.spacing(context, 5)),
                              Row(
                                children: [
                                  Icon(Icons.schedule_outlined, size: 13, color: AppColors.grey400),
                                  SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                                  // 출퇴근 시각·시간은 임금 근거 — 자르지 않고 줄바꿈.
                                  Flexible(
                                    child: Text(
                                      '$workTime (${workHours}h)',
                                      style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
                                    ),
                                  ),
                                ],
                              ),
                              // 근무자가 실제로 누른 시각 — 적용 시각과 다를 때만
                              _buildPunchDivergenceRow(context, attendance),
                            ],
                          ),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 12), height: ResponsiveHelper.spacing(context, 6)),
                        // 우측: 배지 + 금액
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: (isTransferred ? AppColors.info : AppColors.success)
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                isTransferred ? '송금완료' : '최종확정',
                                style: ResponsiveHelper.tinyStyle(context).copyWith(
                                  color: isTransferred ? AppColors.info : AppColors.success,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                            Text(
                              netWage,
                              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                                fontWeight: FontWeight.bold,
                                color: AppColors.grey700,
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                    }),
                  ),
                ),
              ));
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
                      '마감 취소 (${_transferredSelectedIds.length}명)',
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

  /// 근무자 카드
  Widget _buildWorkerCard(BuildContext context, ThemeData theme, ApplicationModel app, Set<String> selectedIds, bool isPending, {bool isSelectable = true}) {
    final user = widget.userMap[app.uid];
    final attendance = widget.attendanceMap[app.id];
    final wage = _calculatedWages[app.id];
    final isSelected = selectedIds.contains(app.id);

    final name = user?.name ?? '이름 없음';
    final genderAge = _formatGenderAge(user);
    final workTime = '${attendance?.checkIn?.split(':').take(2).join(':') ?? '-'} ~ ${attendance?.checkOut?.split(':').take(2).join(':') ?? '-'}';
    final workHours = wage?.workHours.toStringAsFixed(1) ?? '-';
    final hasDeductions = wage != null &&
        wage.taxDeductionType != InsuranceRateModel.typeNone &&
        wage.totalInsuranceDeduction > 0;
    final totalAmount = hasDeductions
        ? wage.formattedNetWage
        : (wage?.formattedTotal ?? '계산 중...');
    final accentColor = theme.primaryColor;
    // [Phase 3.1] 총 적용 휴게시간 — 계산 완료 후에는 wageDetail에서, 미계산 상태는 추정값
    final breakMins = wage?.breakMinutes ?? _getEffectiveBreak(app);
    // break 상세: 계약 휴게 조정 여부 + 추가 여부
    final appliedSchedBreak = wage?.effectiveAppliedScheduledBreak ?? _getAppliedScheduledBreak(app);
    final additionalBreakMins = wage?.effectiveAdditionalBreak ?? _getAdditionalBreak(app);
    final scheduledBreakMins = _getScheduledBreakMinutes(app);
    final hasReducedBreak = appliedSchedBreak < scheduledBreakMins && scheduledBreakMins > 0;
    final hasAdditional = additionalBreakMins > 0;
    final needsReview = _workerBreakReviewRequired[app.id] == true && _workerBreakReviewed[app.id] != true && isPending;
    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isSelected ? accentColor : AppColors.grey200,
          width: isSelected ? 2 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow04,
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: () => _showWageDetailDialog(app, isCalculated: !isPending),
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: ResponsiveHelper.cardPadding(context),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── 상단: 체크박스 + 정보 ──────────────────────
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 체크박스 — wageConfirmed는 Tab 1에서 read-only (isSelectable: false)
                    if (isSelectable) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: AppCheckbox(
                          value: isSelected,
                          activeColor: accentColor,
                          onTap: () => _handleWorkerCheckboxTap(app, selectedIds),
                        ),
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                    ],

                    // 정보 — Expanded로 전체 너비 확보
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 이름 + 성별나이 + 배지 (한 줄)
                          Row(
                            children: [
                              // [TEXT-LAYOUT-CONSUMER.29] '합성 …' 으로 이름이 잘렸다 — 이름 전체 +
                              //   (성별, 나이)는 한 덩어리로 다음 줄. 근태 화면(.28)과 같은 규칙.
                              Expanded(
                                child: Text.rich(TextSpan(children: [
                                  TextSpan(
                                    text: TextLayout.identity(name),
                                    semanticsLabel: name,
                                    style: ResponsiveHelper.bodyStyle(context)
                                        .copyWith(fontWeight: FontWeight.bold),
                                  ),
                                  if (genderAge.isNotEmpty)
                                    TextSpan(
                                      text: ' ${genderAge.replaceAll(' ', '\u00A0')}',
                                      semanticsLabel: ' $genderAge',
                                      style: ResponsiveHelper.tinyStyle(context,
                                          color: AppColors.grey400),
                                    ),
                                ])),
                              ),
                              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 80),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: accentColor.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    app.selectedWorkType,
                                    style: ResponsiveHelper.tinyStyle(context)
                                        .copyWith(
                                      color: accentColor,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: ResponsiveHelper.spacing(context, 5)),

                          // 출퇴근 시간 + 실근무 시간
                          Row(
                            children: [
                              Icon(Icons.schedule_outlined,
                                  size: 13, color: AppColors.grey400),
                              SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                              // [R7-P4.4E.6B] 출퇴근 시각과 실근무 시간은 임금
                              //   산정 근거다. 줄어들 수 없어 넘쳤던 것을
                              //   줄바꿈으로 풀고, 자르지 않는다(실측 68px).
                              Expanded(
                                child: Text(
                                  '$workTime ${TextLayout.unit('(실근무 ${workHours}h)')}',
                                  semanticsLabel: '$workTime (실근무 ${workHours}h)',
                                  style: ResponsiveHelper.smallStyle(context,
                                      color: AppColors.grey500),
                                ),
                              ),
                            ],
                          ),

                          // 근무자가 실제로 누른 시각 — 급여 적용 시각과 다를 때만
                          _buildPunchDivergenceRow(context, attendance),

                          // 상태 배지 (지각/조퇴/연장/심야)
                          Builder(builder: (context) {
                            final flagBadges = _buildWageFlagBadges(app);
                            if (flagBadges.isEmpty) return const SizedBox.shrink();
                            return Padding(
                              padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 5)),
                              child: Row(children: flagBadges),
                            );
                          }),

                        ],
                      ),
                    ),
                  ],
                ),

                // ── 구분선 ─────────────────────────────────────
                Padding(
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 10)),
                  child: Divider(height: 1, color: AppColors.grey100),
                ),

                // ── 계산식 한 줄 ────────────────────────────────
                if (wage != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 6)),
                    child: _buildWageFormulaLine(context, wage, accentColor),
                  ),

                // ── [Phase 6] 추가 근무 canonical breakdown ──────────
                if (wage != null) _buildCanonicalOvertimeSection(context, wage),

                // ── [Phase 3.1] 휴게 확인 필요 배너 ─────────────────
                if (needsReview) ...[
                  GestureDetector(
                    onTap: () => _showBreakReviewSheet(context, app),
                    child: Container(
                      width: double.infinity,
                      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 10),
                        vertical: ResponsiveHelper.spacing(context, 7),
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
                              '휴게시간 확인 필요 · 계약 ${FormatHelper.formatCompactHours(scheduledBreakMins)} 공제 예정',
                              style: ResponsiveHelper.tinyStyle(context).copyWith(
                                color: AppColors.warningDark,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            '확인 →',
                            style: ResponsiveHelper.tinyStyle(context).copyWith(
                              color: AppColors.warningDark,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],

                // ── 하단: 휴게 배지 + 급여 금액 ─────────────────
                // [TEXT-LAYOUT-CONSUMER.29] 배지와 금액이 서로 Flexible 로 줄어들어 392dp·1.0 에서도
                //   '무급휴 / 게 0h' 로 갈렸다. 두 덩어리(휴게 배지 · 임금 형태+금액)로 두고 들어가면 양 끝,
                //   모자라면 금액 덩어리가 다음 줄로 간다. 휴게·금액 모두 숨기거나 줄이지 않는다.
                // 부모 Column 이 왼쪽 정렬이라 Wrap 이 내용 폭만 차지하면 양 끝 정렬이 안 된다 — 전체 폭을 준다.
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: ResponsiveHelper.spacing(context, 6),
                  children: [
                    // [Phase 3.1] 배지 탭으로 휴게 조정 — [DU1 · 82_residual_corrections_1 §2] **미확정(pending)만**.
                    //   계산된·확정·이체 행에서 이 칩은 화면 미리보기만 다시 계산해 저장 모델(expectedCurrent 기준)을
                    //   대신할 수 있었다. 계산된 급여의 정정은 명세(저장값 base) 경로로만 한다 — 여기서는 읽기 전용 표시.
                    GestureDetector(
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
                            Icon(Icons.pause_circle_outline,
                                size: 11, color: AppColors.successDark),
                            SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                            // [Phase 3.1] breakdown이 있으면 상세 표시
                            // [R7-P4.4E.6B] 배지를 Flexible 로 묶어도 이 안쪽
                            //   Row 가 경직되어 있으면 줄어들지 않는다. 휴게
                            //   문구 자체가 줄어들 수 있어야 한다.
                            if ((hasReducedBreak || hasAdditional) && !needsReview)
                              Flexible(
                                child: Text(
                                  TextLayout.keepWords(_formatBreakBadgeText(breakMins, appliedSchedBreak, scheduledBreakMins, additionalBreakMins)),
                                  semanticsLabel: _formatBreakBadgeText(breakMins, appliedSchedBreak, scheduledBreakMins, additionalBreakMins),
                                  style: ResponsiveHelper.tinyStyle(context).copyWith(
                                    color: AppColors.successDark,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              )
                            else
                              // 한 덩어리 — 줄 하나 전체보다 길 때만(아주 큰 글자) 강제로 끊긴다. 넘치지 않는다.
                              Flexible(
                                child: Text(
                                  TextLayout.unit('무급휴게 ${FormatHelper.formatCompactHours(breakMins)}'),
                                  semanticsLabel: '무급휴게 ${FormatHelper.formatCompactHours(breakMins)}',
                                  style: ResponsiveHelper.tinyStyle(context).copyWith(
                                    color: AppColors.successDark,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (isPending) ...[
                              SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                              Icon(Icons.edit_outlined,
                                  size: 10, color: AppColors.successDark.withValues(alpha: 0.6)),
                            ],
                          ],
                        ),
                      ),
                    ),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                    if (wage?.wageTypeLabel != null) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: accentColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          wage!.wageTypeLabel,
                          style: ResponsiveHelper.tinyStyle(context).copyWith(
                            color: accentColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    ],
                    // 금액은 자르지 않는다 — 덩어리째 다음 줄로 가고, 줄 하나보다 길 때만 줄을 바꾼다.
                    Flexible(
                      child: Text(
                        totalAmount,
                        style: ResponsiveHelper.subtitleStyle(context).copyWith(
                          fontWeight: FontWeight.bold,
                          color: accentColor,
                        ),
                      ),
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 2)),
                    Icon(Icons.chevron_right,
                        color: AppColors.grey300,
                        size: ResponsiveHelper.iconSize(context, 18)),
                    ]),
                  ],
                ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── [Phase 3.1] Break Review ────────────────────────────────
}
