part of 'wage_confirm_dialog.dart';

// 급여 확정 대화상자 — 휴게 배지 문구 · 계산식 줄 · 아래 합계 · 묶음 머리 · 연장 근로 구역.
extension _WageConfirmSections on _WageConfirmDialogState {
  /// 휴게배지 텍스트 생성 (breakdown 있을 때)
  String _formatBreakBadgeText(int total, int applied, int scheduled, int additional) {
    if (additional > 0 && applied < scheduled) {
      return '무급휴게 ${FormatHelper.formatCompactHours(total)} (기본${FormatHelper.formatCompactHours(applied)}+추가${FormatHelper.formatCompactHours(additional)})';
    }
    if (additional > 0) {
      return '무급휴게 ${FormatHelper.formatCompactHours(total)} (기본${FormatHelper.formatCompactHours(applied)}+추가${FormatHelper.formatCompactHours(additional)})';
    }
    if (applied < scheduled) {
      return '무급휴게 ${FormatHelper.formatCompactHours(total)} (계약${FormatHelper.formatCompactHours(scheduled)}→실제${FormatHelper.formatCompactHours(applied)})';
    }
    return '무급휴게 ${FormatHelper.formatCompactHours(total)}';
  }

  /// 휴게 확인 바텀시트 — [Phase 3.1] 2-섹션 (기본 + 추가)
  /// needsReview = true인 근무자는 경고 색상, 일반 근무자도 배지 탭으로 진입 가능
  Future<void> _showBreakReviewSheet(BuildContext ctx, ApplicationModel app) async {
    final scheduledBreak = _getScheduledBreakMinutes(app);
    final needsReview = _workerBreakReviewRequired[app.id] == true;
    final wage = _calculatedWages[app.id];

    // 초기값: 이미 override된 값 우선, 없으면 현재 wage의 effectiveXxx
    int selApplied = _workerAppliedScheduledBreakOverride.containsKey(app.id)
        ? _workerAppliedScheduledBreakOverride[app.id]!
        : (wage?.effectiveAppliedScheduledBreak ?? scheduledBreak.clamp(0, wage?.breakMinutes ?? scheduledBreak));
    int selAdditional = _workerExtraBreakMinutes[app.id] ?? (wage?.effectiveAdditionalBreak ?? 0);

    // 기본 무급휴게 프리셋 (계약 기준)
    final appliedPresets = <int>[0];
    if (scheduledBreak >= 30 && !appliedPresets.contains(30)) appliedPresets.add(30);
    if (scheduledBreak >= 60 && !appliedPresets.contains(60)) appliedPresets.add(60);
    if (!appliedPresets.contains(scheduledBreak)) appliedPresets.add(scheduledBreak);
    appliedPresets.sort();

    const additionalPresets = [0, 30, 60, 90];

    final accentColor = AppColors.brand;

    final result = await DialogHelper.showSheet<(int, int)>(
      ctx,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx2, setS) {
          final totalBreak = selApplied + selAdditional;
          return SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16, 16, 16,
                MediaQuery.of(ctx2).viewInsets.bottom + 32,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 제목
                  Text(
                    needsReview ? '휴게시간 확인 필요' : '휴게시간 조정',
                    style: ResponsiveHelper.subtitleStyle(ctx2)
                        .copyWith(fontWeight: FontWeight.bold, color: needsReview ? AppColors.warningDark : null),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 4)),
                  Text(
                    needsReview
                        ? '일찍 퇴근해 실제 휴게와 다를 수 있어요 · 계약 ${FormatHelper.formatCompactHours(scheduledBreak)}'
                        : '기본은 계약 휴게, 추가는 식사 등',
                    style: ResponsiveHelper.smallStyle(ctx2, color: AppColors.grey600),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 20)),

                  // ── 섹션 1: 기본 무급휴게 (계약 기준) ──────────────
                  Text(
                    '기본 무급휴게 (계약 ${FormatHelper.formatCompactHours(scheduledBreak)} 기준)',
                    style: ResponsiveHelper.smallStyle(ctx2)
                        .copyWith(fontWeight: FontWeight.w600, color: AppColors.grey700),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 8)),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: appliedPresets.map((min) {
                      final isSelected = selApplied == min;
                      return GestureDetector(
                        onTap: () => setS(() => selApplied = min),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          decoration: BoxDecoration(
                            color: isSelected ? accentColor : AppColors.grey100,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isSelected ? accentColor : AppColors.grey300,
                            ),
                          ),
                          child: Text(
                            min == 0 ? '없음' : FormatHelper.formatCompactHours(min),
                            style: ResponsiveHelper.bodyStyle(ctx2).copyWith(
                              color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 20)),

                  // ── 섹션 2: 추가 무급휴게 ────────────────────────────
                  Text(
                    '추가 무급휴게',
                    style: ResponsiveHelper.smallStyle(ctx2)
                        .copyWith(fontWeight: FontWeight.w600, color: AppColors.grey700),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 4)),
                  Text(
                    '계약 외 추가로 쉰 휴게 시간',
                    style: ResponsiveHelper.tinyStyle(ctx2, color: AppColors.grey500),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 8)),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: additionalPresets.map((min) {
                      final isSelected = selAdditional == min;
                      return GestureDetector(
                        onTap: () => setS(() => selAdditional = min),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          decoration: BoxDecoration(
                            color: isSelected ? AppColors.brand : AppColors.grey100,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isSelected ? AppColors.brand : AppColors.grey300,
                            ),
                          ),
                          child: Text(
                            min == 0 ? '없음' : FormatHelper.formatCompactHours(min),
                            style: ResponsiveHelper.bodyStyle(ctx2).copyWith(
                              color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 16)),

                  // ── 합계 표시 ─────────────────────────────────────────
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppColors.grey50,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '총 무급휴게: ${FormatHelper.formatCompactHours(totalBreak)}'
                          '  (기본 ${FormatHelper.formatCompactHours(selApplied)} + 추가 ${FormatHelper.formatCompactHours(selAdditional)})',
                      style: ResponsiveHelper.smallStyle(ctx2)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(ctx2, 20)),

                  // ── 적용 버튼 ─────────────────────────────────────────
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(sheetCtx, (selApplied, selAdditional)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accentColor,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text(
                        '적용',
                        style: ResponsiveHelper.bodyStyle(ctx2).copyWith(
                          color: AppColors.textOnDark,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (result != null && mounted) {
      final (applied, additional) = result;
      await _setWorkerBreakComponents(app, applied, additional);
    }
  }

  /// 계산식 한 줄 요약 (예: "8.0h × 12,000원 +조출 3,000원 +연장 2,000원 +야간 1,000원")
  Widget _buildWageFormulaLine(BuildContext context, WageDetailModel wage, Color accentColor) {
    final parts = <String>[];

    if (wage.wageType == 'hourly') {
      // [12-07 대표] 임금 형태는 금액 옆 칩이 아니라 계산식에 둔다 — '시급 12,000원 × 1.0h'.
      parts.add('시급 ${FormatHelper.formatWage(wage.baseWage)} × ${wage.workHours.toStringAsFixed(1)}h');
    } else {
      parts.add('일급 ${FormatHelper.formatWage(wage.baseWage)} (${wage.workHours.toStringAsFixed(1)}h)');
      // 미근무 공제 (일급제 조퇴 등): 일급 전액 - 실지급 기본급
      final deduction = wage.baseWage - wage.baseAmount;
      if (deduction > 0) {
        parts.add('-미근무 ${FormatHelper.formatWage(deduction)}');
      }
    }
    // Phase 7.1: canonical record면 _buildCanonicalOvertimeSection에서 처리 → formula에서 생략
    if (wage.overtimeAmount > 0 && !wage.hasCanonicalExtraWorkBreakdown) {
      // earlyArrivalAmount: WageDetailModel에 저장된 실제 조출수당 (8h 기준 계산)
      // 구형 레코드(earlyArrivalAmount==0)는 비율 fallback
      final earlyMins = wage.earlyArrivalMinutes.clamp(0, wage.overtimeMinutes);
      int earlyAmt = wage.earlyArrivalAmount;
      if (earlyAmt == 0 && earlyMins > 0 && wage.overtimeMinutes > 0) {
        earlyAmt = (wage.overtimeAmount * earlyMins / wage.overtimeMinutes).round();
      }
      final regularAmt = wage.overtimeAmount - earlyAmt;
      if (earlyAmt > 0 && regularAmt > 0) {
        parts.add('+조출 ${FormatHelper.formatWage(earlyAmt)}');
        parts.add('+연장 근무 ${FormatHelper.formatWage(regularAmt)}');
      } else if (earlyAmt > 0) {
        parts.add('+조출 ${FormatHelper.formatWage(earlyAmt)}');
      } else {
        parts.add('+연장 근무 ${FormatHelper.formatWage(wage.overtimeAmount)}');
      }
    }
    if (wage.nightAmount > 0) {
      parts.add('+야간 ${FormatHelper.formatWage(wage.nightAmount)}');
    }
    if (wage.additionalAmount > 0) {
      parts.add('+추가 ${FormatHelper.formatWage(wage.additionalAmount)}');
    }
    if (wage.deductionAmount > 0) {
      parts.add('-공제 ${FormatHelper.formatWage(wage.deductionAmount)}');
    }

    return Row(
      children: [
        Icon(Icons.calculate_outlined,
            size: ResponsiveHelper.iconSize(context, 12), color: AppColors.grey400),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        Flexible(
          child: Text(
            // 계산 근거는 자르지 않는다 — 길면 줄을 바꾼다.
            parts.join('  '),
            style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
          ),
        ),
      ],
    );
  }

  /// 하단 섹션
  Widget _buildBottomSection(BuildContext context, ThemeData theme, Set<String> selectedIds, bool isPending) {
    final hasSelection = selectedIds.isNotEmpty;
    final totalWage = _getSelectedTotal(selectedIds);
    
    final buttonColor = theme.primaryColor;
    final buttonText = '${WageStageText.calculate} (${selectedIds.length}명)';
    
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 요약
          if (hasSelection)
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
              margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
              decoration: BoxDecoration(
                color: buttonColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.payments,
                    color: buttonColor,
                    size: ResponsiveHelper.iconSize(context, 20),
                  ),
                  SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                  // [DU630b] 금액이 한 줄에 안 들어가면 다음 줄(가운데)로(320×640 · 2.0 오른쪽 넘침 129).
                  Flexible(child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(
                    '선택 합계 ',
                    style: ResponsiveHelper.bodyStyle(context).copyWith(color: AppColors.grey800),
                  ),
                  Text(
                    FormatHelper.formatWage(totalWage),
                    style: ResponsiveHelper.subtitleStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                      color: buttonColor,
                    ),
                  ),
                  ])),
                ],
              ),
            ),
          
          // 전체 일괄 마감 버튼 (확정내역 탭 — wageCalculated 항목 있을 때)
          if (!isPending) ...[
            Builder(builder: (context) {
              final closableCount = _calculatedWorkers.where((app) {
                final att = widget.attendanceMap[app.id];
                return att?.wageStatus == AttendanceModel.wageCalculated;
              }).length;
              if (closableCount == 0) return const SizedBox.shrink();
              return Padding(
                padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _isProcessing ? null : () {
                      setState(() {
                        _calculatedSelectedIds
                          ..clear()
                          ..addAll(_calculatedWorkers
                            .where((app) => widget.attendanceMap[app.id]?.wageStatus == AttendanceModel.wageCalculated)
                            .map((app) => app.id));
                      });
                      _closeWages();
                    },
                    icon: Icon(Icons.lock_outline, size: ResponsiveHelper.iconSize(context, 18), color: AppColors.brand),
                    // E9 국소 확장 — 「전체 일괄 확정」 과 같은 꼴: 표시 글만 WORD JOINER 로 낱말 묶음(읽는 이름 = 원문) · 줄은 공백에서만.
                    label: Text.rich(
                      _keepSpan('전체 일괄 마감 ($closableCount명)'),
                      style: ResponsiveHelper.bodyStyle(context).copyWith(
                        color: AppColors.brand,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.brand,
                      side: BorderSide(color: AppColors.brand.withValues(alpha: 0.6)),
                      padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 12)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ],

          // 전체 일괄 확정 버튼 (미확정 탭에만)
          if (isPending && _pendingWorkers.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: (_isProcessing || _isInitializing) ? null : _confirmAllPending,
                  icon: (_isProcessing || _isInitializing)
                      ? SizedBox(
                          width: ResponsiveHelper.spacing(context, 16),
                          height: ResponsiveHelper.spacing(context, 16),
                          child: CircularProgressIndicator(
                            strokeWidth: ResponsiveHelper.spacing(context, 2),
                            color: AppColors.brand,
                          ),
                        )
                      : Icon(Icons.done_all, size: ResponsiveHelper.iconSize(context, 18), color: AppColors.brand),
                  // 좁은 폭 · 큰 글자에서 낱말 안에서 끊기지 않게 — 표시 글만 WORD JOINER 로 묶고(읽는 이름 = 원문) 줄은 공백에서만 · 높이는 글이 필요한 만큼.
                  label: Text.rich(
                    _keepSpan(_isInitializing ? '계산 중...' : '전체 ${WageStageText.calculate} (${_pendingWorkers.length}명)'),
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                      color: AppColors.brand,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.brand,
                    side: BorderSide(color: AppColors.brand.withValues(alpha: 0.6)),
                    padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 12)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
                    ),
                  ),
                ),
              ),
            ),

          // 버튼 — [DU630b] 폭이 240 × 글자 배율보다 좁으면 세로로 쌓는다(버튼 글 낱말 안 끊김 · 표시 휴리스틱).
          LayoutBuilder(builder: (context, c) {
          final wide = TextLayout.fits(context, c.maxWidth, 240);
          return Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: wide ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: wide ? 1 : 0,
                child: OutlinedButton(
                  onPressed: _isProcessing ? null : () => Navigator.pop(context, _hasChanges),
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
              SizedBox(width: ResponsiveHelper.spacing(context, 12), height: ResponsiveHelper.spacing(context, 8)),
              // 확정내역 탭: 확정 취소 + 마감하기
              if (!isPending) ...[
                Expanded(
                  flex: wide ? 1 : 0,
                  child: ElevatedButton.icon(
                    onPressed: (hasSelection && !_isProcessing) ? _cancelSelectedWages : null,
                    icon: _isProcessing
                        ? SizedBox(
                            width: ResponsiveHelper.spacing(context, 16),
                            height: ResponsiveHelper.spacing(context, 16),
                            child: CircularProgressIndicator(
                              strokeWidth: ResponsiveHelper.spacing(context, 2),
                              color: AppColors.textOnDark,
                            ),
                          )
                        : Icon(Icons.undo, size: ResponsiveHelper.iconSize(context, 18)),
                    label: Text(
                      WageStageText.cancelCalculate, // [F7-1 · 기기7] 작업 이름 = WageStageText(마감 탭 '마감 취소'와 짝)
                      style: ResponsiveHelper.bodyStyle(context).copyWith(
                        color: AppColors.textOnDark,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: hasSelection ? AppColors.error : theme.disabledColor,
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
                SizedBox(width: ResponsiveHelper.spacing(context, 8), height: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  flex: wide ? 2 : 0,
                  child: Builder(builder: (context) {
                    final closableSelected = _calculatedSelectedIds.where((id) =>
                      widget.attendanceMap[id]?.wageStatus == AttendanceModel.wageCalculated
                    ).length;
                    return ElevatedButton.icon(
                      onPressed: (closableSelected > 0 && !_isProcessing) ? _closeWages : null,
                      icon: _isProcessing
                          ? SizedBox(
                              width: ResponsiveHelper.spacing(context, 18),
                              height: ResponsiveHelper.spacing(context, 18),
                              child: CircularProgressIndicator(
                                strokeWidth: ResponsiveHelper.spacing(context, 2),
                                color: AppColors.textOnDark,
                              ),
                            )
                          : Icon(Icons.lock_outline, size: ResponsiveHelper.iconSize(context, 20)),
                      label: Text(
                        _isProcessing ? '처리 중...' : '마감 ($closableSelected명)',
                        style: ResponsiveHelper.bodyStyle(context).copyWith(
                          color: AppColors.textOnDark,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: closableSelected > 0 ? AppColors.brand : theme.disabledColor,
                        foregroundColor: AppColors.textOnDark,
                        padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 14),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
                        ),
                      ),
                    );
                  }),
                ),
              ],
              // 미확정 탭: 급여 확정
              if (isPending)
              Expanded(
                flex: wide ? 2 : 0,
                child: ElevatedButton.icon(
                  onPressed: (hasSelection && !_isProcessing && !_isInitializing)
                      ? _confirmWages
                      : null,
                  icon: (_isProcessing || _isInitializing)
                      ? SizedBox(
                          width: ResponsiveHelper.spacing(context, 18),
                          height: ResponsiveHelper.spacing(context, 18),
                          child: CircularProgressIndicator(
                            strokeWidth: ResponsiveHelper.spacing(context, 2),
                            color: AppColors.textOnDark,
                          ),
                        )
                      : Icon(
                          isPending ? Icons.check : Icons.edit_outlined,
                          size: ResponsiveHelper.iconSize(context, 20),
                        ),
                  label: Text(
                    _isInitializing ? '계산 중...' : (_isProcessing ? '처리 중...' : buttonText),
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                      color: AppColors.textOnDark,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: hasSelection ? buttonColor : theme.disabledColor,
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
          );
          }),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 그룹 섹션 UI (파트+시간대 단위)
  // ═══════════════════════════════════════════════════════════

  /// 파트+시간대 그룹 섹션 (헤더 + 근무자 카드 목록)
  Widget _buildGroupSection(
    BuildContext context,
    ThemeData theme,
    List<ApplicationModel> groupWorkers,
    Set<String> selectedIds,
  ) {
    return Padding(
      padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildGroupHeader(context, theme, groupWorkers, selectedIds),
          SizedBox(height: ResponsiveHelper.spacing(context, 6)),
          ...groupWorkers.map(
            (app) => _buildWorkerCard(context, theme, app, selectedIds, true),
          ),
        ],
      ),
    );
  }

  /// 그룹 헤더 — 파트명·시간대·인원 + 그룹 선택 + 추가공제 일괄 칩
  Widget _buildGroupHeader(
    BuildContext context,
    ThemeData theme,
    List<ApplicationModel> groupWorkers,
    Set<String> selectedIds,
  ) {
    // groupWorkers는 putIfAbsent().add() 로 생성 — 최소 1개 보장, .first 안전
    final first = groupWorkers.first;
    final groupKey = _getGroupKey(first);
    final workType = first.selectedWorkType;
    final timeRange = '${WorkDetailHelper.effectiveStart(first, widget.workDetailTimeMap)} ~ ${WorkDetailHelper.effectiveEnd(first, widget.workDetailTimeMap)}';
    final schedBreak = _getScheduledBreakMinutes(first);
    final extra = _groupExtraBreakMinutes[groupKey] ?? 0;
    const options = [0, 30, 60, 90];
    final allGroupSelected = groupWorkers.isNotEmpty &&
        groupWorkers.every((a) => selectedIds.contains(a.id));

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 그룹 체크박스 + 파트 배지 + 시간대 + 인원수
          // [TEXT-LAYOUT-CONSUMER.29] 392dp·2.0 에서 시간대 칸이 '17:35' 하나 폭이라 '17:35 / ~ / 18:35' 세 줄이
          //   됐다. 한 줄에 들어가면 지금처럼, 아니면 시간대를 아래 줄로 내린다(체크박스·업무·인원은 윗줄).
          LayoutBuilder(builder: (context, c) {
          final oneLine = TextLayout.fits(context, c.maxWidth, _groupHeaderMinWidth);
          final timeRow = Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.schedule_outlined, size: 12, color: AppColors.grey400),
            SizedBox(width: ResponsiveHelper.spacing(context, 3)),
            Flexible(
              child: Text(
                TextLayout.range(
                    WorkDetailHelper.effectiveStart(first, widget.workDetailTimeMap),
                    WorkDetailHelper.effectiveEnd(first, widget.workDetailTimeMap)),
                semanticsLabel: timeRange,
                style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
              ),
            ),
          ]);
          final top = Row(
            children: [
              AppCheckbox(
                value: allGroupSelected,
                onTap: () => setState(() {
                  if (allGroupSelected) {
                    for (final a in groupWorkers) { selectedIds.remove(a.id); }
                  } else {
                    for (final a in groupWorkers) { selectedIds.add(a.id); }
                  }
                }),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.brand.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  workType,
                  style: ResponsiveHelper.tinyStyle(context).copyWith(
                    color: AppColors.brand,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              // [R7-P4.4E.6B] 업무명·시간대·인원수가 모두 고정 폭이라
              //   Spacer 가 0 이 되어도 넘쳤다(실측 21px). 시간대를
              //   줄어들 수 있게만 바꾼다 — 자르지 않는다.
              if (oneLine) ...[
                SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                Flexible(child: timeRow),
              ],
              const Spacer(),
              Text(
                '${groupWorkers.length}명',
                style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400),
              ),
            ],
          );
          if (oneLine) return top;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            top,
            Padding(
              padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 4)),
              child: timeRow,
            ),
          ]);
          }),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          // [Phase 3.1] 추가 무급휴게 라벨 (석식·야식 등)
          Row(
            children: [
              Icon(Icons.restaurant_outlined, size: 12, color: AppColors.grey500),
              SizedBox(width: ResponsiveHelper.spacing(context, 3)),
              Flexible(
                child: Text(
                  schedBreak > 0
                      ? '추가 무급휴게 · 기본 ${FormatHelper.formatCompactHours(schedBreak)}'
                      : '추가 무급휴게',
                  style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 5)),
          // [Phase 3.1] 추가 무급휴게 칩 — 그룹 기본값, 근무자별 override 가능
          // [R7-P4.4E.6B] 칩 네 개가 한 줄에 고정이라 좁은 폭·큰 배율에서
          //   넘쳤다. 선택지를 줄이지 않고 줄을 바꾼다.
          Wrap(
            runSpacing: ResponsiveHelper.spacing(context, 5),
            children: options.map((min) {
              final isSelected = extra == min;
              final label = min == 0 ? '없음' : '+$min분';
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                // _isProcessing 중 그룹 break 칩 탭 차단 — 동시 요청 방지
                onTap: _isProcessing ? null : () => _setGroupBreak(groupWorkers, min),
                child: Container(
                  margin: EdgeInsets.only(right: ResponsiveHelper.spacing(context, 5)),
                  padding: ResponsiveHelper.symmetricPadding(
                      context, horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: isSelected ? AppColors.brand : AppColors.surface,
                    border: Border.all(
                      color: isSelected ? AppColors.brand : AppColors.grey300,
                      width: isSelected ? 1.5 : 1,
                    ),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    label,
                    style: ResponsiveHelper.tinyStyle(context).copyWith(
                      color: isSelected ? AppColors.textOnDark : AppColors.grey600,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 유틸 메서드
  // ═══════════════════════════════════════════════════════════

  // ═══════════════════════════════════════════════════════════
  // [Phase 6] Canonical 추가 근무 breakdown 헬퍼
  // ═══════════════════════════════════════════════════════════

  /// 분(minutes)을 "Xh Xm / X시간 X분" 형식으로 포맷
  String _fmtMins(int mins) {
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return '$m분';
    if (m == 0) return '$h시간';
    return '$h시간 $m분';
  }

  /// [Phase 6] canonical 추가 근무 breakdown 표시 위젯
  ///
  /// hasCanonicalExtraWorkBreakdown == true 이고 contractExcessMinutes > 0 인 경우만 렌더.
  /// 그 외(초과 0분 · 정보 없는 legacy)에는 SizedBox.shrink() 반환.
  /// [J2 · DEVICE6 감사 §4] 연장수당 0원이어도 머리+시간+구간은 표시하고 금액 칸만 비운다
  ///   (근로자 명세 창 F6-1 과 같은 패턴).
  Widget _buildCanonicalOvertimeSection(BuildContext context, WageDetailModel wage) {
    if (!wage.hasCanonicalExtraWorkBreakdown) return const SizedBox.shrink();
    final totalExtraMins = wage.contractExcessMinutes!;
    if (totalExtraMins <= 0) return const SizedBox.shrink();

    final extra1x = wage.extraWork1xMinutes;
    final extra15x = wage.extraWork15xMinutes;

    return Padding(
      padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 6)),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.warningBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.warningLight),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    '${OvertimeBreakdownText.title}  ${_fmtMins(totalExtraMins)}',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (wage.overtimeAmount > 0)
                  Text(
                    FormatHelper.formatWage(wage.overtimeAmount),
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
              ],
            ),
            if (extra1x > 0) ...[
              const SizedBox(height: 3),
              Text(
                '· ${OvertimeBreakdownText.within8h}  ${_fmtMins(extra1x)}',
                style: ResponsiveHelper.tinyStyle(context, color: AppColors.warningDark),
              ),
            ],
            if (extra15x > 0) ...[
              const SizedBox(height: 3),
              Text(
                '· ${OvertimeBreakdownText.over8h}  ${_fmtMins(extra15x)}',
                style: ResponsiveHelper.tinyStyle(context, color: AppColors.warningDark),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 근태 표시(조출·지각·조퇴·연장·야간) — 이름과 의미색.
  List<(String, Color)> _wageFlags(ApplicationModel app) {
    final attendance = widget.attendanceMap[app.id];
    final flags = AttendanceBadgeHelper.compute(
      checkIn: attendance?.checkIn,
      checkOut: attendance?.checkOut,
      effStart: WorkDetailHelper.effectiveStart(app, widget.workDetailTimeMap),
      effEnd: WorkDetailHelper.effectiveEnd(app, widget.workDetailTimeMap),
      wageDetail: _calculatedWages[app.id],
      graceMinutes: 5,
    );

    return [
      if (flags.isEarlyArrival) ('조출', AppColors.success),
      if (flags.isLate) ('지각', AppColors.error),
      if (flags.isEarlyLeave) ('조퇴', AppColors.warningDark),
      if (flags.isOvertime) ('연장', AppColors.info),
      if (flags.isNight) ('야간', AppColors.purpleDark),
    ];
  }

  /// [12-07 대표] 근태 표시를 배지 여러 개 대신 **알약 하나**로('조출·연장') — 접힌 한 줄에 들어가게. 낱말 색은 의미색 그대로.
  Widget _buildFlagSummary(BuildContext context, List<(String, Color)> flags) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text.rich(
        TextSpan(children: [
          for (var i = 0; i < flags.length; i++)
            TextSpan(
              text: i == 0 ? flags[i].$1 : '·${flags[i].$1}',
              style: TextStyle(color: flags[i].$2),
            ),
        ]),
        style: ResponsiveHelper.tinyStyle(context).copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }
}
