part of 'payroll_payment_dashboard_screen.dart';

// 급여 지급 현황 — 연월 머리·전체 미지급·이체 대기/완료·요청 탭 그리기(본 파일에서 옮김 · 동작 그대로)
extension _PayDashTabs on _PayrollPaymentDashboardScreenState {
  // ─── 연/월 헤더 ───────────────────────────────────────────
  Widget _buildYearMonthHeader(ThemeData theme) {
    return Container(
      color: theme.primaryColor.withValues(alpha: 0.04),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // ← 년도 →
          _NavArrow(onTap: () => _changeYear(-1), icon: Icons.chevron_left),
          Text('$_selectedYear년',
              style: ResponsiveHelper.subtitleStyle(context,
                  fontWeight: FontWeight.w700)),
          _NavArrow(onTap: () => _changeYear(1), icon: Icons.chevron_right),
          const SizedBox(width: 16),
          Container(width: 1, height: 16, color: AppColors.grey300),
          const SizedBox(width: 16),
          // ← 월 →
          _NavArrow(onTap: () => _changeMonth(-1), icon: Icons.chevron_left),
          Text('$_selectedMonth월',
              style: ResponsiveHelper.subtitleStyle(context,
                  fontWeight: FontWeight.w700)),
          _NavArrow(onTap: () => _changeMonth(1), icon: Icons.chevron_right),
        ],
      ),
    );
  }

  // ─── 미이체 탭 ───────────────────────────────────────────
  // ─── 홈 진입 전체 미이체 뷰 ─────────────────────────────────────
  // showAllOutstanding=true 일 때 _buildPendingTransferTab 대신 호출됨.
  // 날짜 필터 없음, 배치모드 없음 — 모든 wageStatus=confirmed 미이체 건 표시.
  /// 읽지 못한 급여 기록 안내 — 재시도로 안 풀리면 확인 필요.
  String _unreadableGuidance() =>
      '읽을 수 없는 급여 기록 $_outstandingUnreadable건 · 건수·금액 숨김. '
      '계속되면 확인이 필요해요'
      '${_outstandingRef == null ? '' : ' (참조 $_outstandingRef)'}';

  Widget _buildStaleOutstandingNotice() {
    return Container(
      key: const ValueKey('payroll-stale-notice'),
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _outstandingIncomplete
                ? '${AdminCopyText.partialLoaded} · 이전 조회 결과 표시 중'
                : '새로고침 실패 · 이전 조회 결과 표시 중',
            style: ResponsiveHelper.smallStyle(context,
                color: AppColors.warningDark, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            _outstandingUnreadable > 0
                ? _unreadableGuidance()
                : '다시 조회한 뒤 이체할 수 있어요',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.warningDark),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _outstandingLoading ? null : _loadAllOutstanding,
              child: Text(_outstandingLoading ? '조회 중…' : '다시 조회'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllOutstandingView() {
    // 4-state rendering:
    //   STATE-1: 초기 로딩 (기존 데이터 없음)
    //   STATE-2: 성공 + 데이터 (기존 list)
    //   STATE-3: 성공 + empty ("미이체 급여가 없습니다")
    //   STATE-4: 초기 실패 (기존 데이터 없음 → inline error)
    //
    // refresh 실패 (기존 데이터 있음) → STATE-2 유지 + ToastHelper로 안내
    // → error flag가 true여도 기존 데이터가 있으면 list를 계속 표시

    // STATE-1: 첫 조회 중 (아직 데이터 없음)
    if (_outstandingLoading && _outstandingAll.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    // STATE-4: 초기 진입 실패 (기존 데이터도 없음) — inline error UI
    if (_outstandingLoadError && _outstandingAll.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_outlined, size: 48,
                  color: AppColors.textSecondary),
              const SizedBox(height: 16),
              Text(
                _outstandingIncomplete
                    ? '급여 정보를 끝까지 불러오지 못했습니다'
                    : '급여 정보를 불러오지 못했습니다',
                style: ResponsiveHelper.bodyStyle(context,
                    fontWeight: FontWeight.w600),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                // 일부만 받은 건수·금액은 보이지 않는다.
                _outstandingIncomplete
                    ? (_outstandingUnreadable > 0
                        ? _unreadableGuidance()
                        : '${AdminCopyText.partialLoaded} · 건수·금액 숨김. 다시 시도해 주세요')
                    : '잠시 후 다시 시도해주세요',
                style: ResponsiveHelper.tinyStyle(context,
                    color: AppColors.textSecondary),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              OutlinedButton(
                onPressed: _loadAllOutstanding,
                child: const Text('다시 시도'),
              ),
            ],
          ),
        ),
      );
    }

    final groups   = _getPendingGroupsAll();
    final allRecs  = groups.expand((e) => e.value).toList();
    // [B7 표시 합계] 알려진 실수령 합(SettledNetSum) — 금액 누락만 '부분합 · 확인 필요'. 이체 실행값(_sumNet)과 분리.
    final totalSum  = SettledNetSum.of(allRecs);
    final totalNet  = totalSum.known;
    final totalNote = totalSum.missingNote;
    // [PAYROLL-V3-CONNECTED] 기준 날짜를 말한다 — 이 목록을 만든 조회의 KST 날짜(자정을 넘겨도 바뀌지 않는다).
    final headerLabel =
        '${widget.outstandingDueByToday ? '${_dueCutoffLabel()}까지 지급 예정 미이체' : '전체 미이체'}'
        '${_outstandingStale ? ' · 이전 조회' : ''}';

    return Column(children: [
      // 이전 조회 결과 — 이유·재시도, 쓰기 버튼은 내리고 있다.
      if (_outstandingStale) _buildStaleOutstandingNotice(),
      // ── 헤더 요약 박스
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.errorBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.error.withValues(alpha: 0.2)),
          ),
          child: Row(children: [
            const Icon(Icons.schedule_outlined, size: 16, color: AppColors.error),
            const SizedBox(width: 10),
            // [UI-3] 320dp·글자 1.3 에서 기준 문구가 줄을 못 바꿔 건수 배지를 25px
            //   밀어냈다(기기 실측). Expanded 로 문구가 줄을 바꾸고 배지는 남는다.
            Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // [UI-BALANCE.38] 392·2.0 기기에서 '지급 예 / 정 미이체' 로 음절이 갈렸다 — 낱말 사이에서만 줄을 바꾼다(표시만).
                Text(TextLayout.keepWords(headerLabel),
                    semanticsLabel: headerLabel,
                    style: ResponsiveHelper.tinyStyle(context,
                        color: AppColors.errorDark, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  FormatHelper.formatWage(totalNet),
                  style: ResponsiveHelper.titleStyle(context, color: AppColors.errorDark)
                      .copyWith(fontSize: 22, fontWeight: FontWeight.w800),
                ),
                if (totalNote != null)
                  Text(totalNote,
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.errorDark, fontWeight: FontWeight.w600)),
              ],
            )),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.error,
                borderRadius: BorderRadius.circular(20),
              ),
              // [PAYROLL-BANNER-DUE-SCOPE] 배너는 급여 **건수**를 센다 — 배너 진입에선 같은 단위.
              child: Text('${widget.outstandingDueByToday ? allRecs.length : groups.length}건',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.textOnDark, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 8),

      // ── 목록
      Expanded(
        child: groups.isEmpty
            ? AppEmptyState(
                icon: Icons.check_circle_outline,
                title: widget.outstandingDueByToday
                    ? '오늘까지 지급할 미이체 급여가 없습니다'
                    : '미이체 급여가 없습니다',
                subtitle: kPayrollEmptyConfirmHint,
                action: payrollOpenUnclosedQueueAction(context, onChanged: () {
                  if (mounted) _loadAllOutstanding();
                }),
              )
            : RefreshIndicator(
                onRefresh: _loadAllOutstanding,
                child: ListView.builder(
                  padding: ResponsiveHelper.listPadding(context).copyWith(top: 4),
                  itemCount: groups.length,
                  itemBuilder: (ctx, i) {
                    final entry      = groups[i];
                    final uid        = _uidFromKey(entry.key);
                    final recs       = entry.value;
                    final netSum     = SettledNetSum.of(recs); // [B7 표시 합계]
                    final dueDate    = _dueDateFromKey(entry.key) ?? _earliestDue(recs);
                    final isOver     = _groupIsOverdue(recs);
                    final isToday2   = _groupIsDueToday(recs);
                    final schLabel   = _scheduleLabel(recs);
                    final daysUntil  = dueDate?.difference(_PayDashActions._today).inDays;
                    final bankStr    = _bankLineFor(recs);
                    final workerName = _displayNameOf(uid); // [PAYROLL-V3-NAME] uid 를 이름 자리에 쓰지 않는다

                    return RepaintBoundary(child: _WorkerPayCard(
                      workerName:    workerName,
                      personLabel:   _personLabelOf(uid),
                      bankInfo:      bankStr,
                      businessName:  recs.first.businessName,
                      netAmount:     netSum.known,
                      amountNote:    netSum.missingNote,
                      recordCount:   recs.length,
                      isTransferred: false,
                      isPending:     true,
                      isBatchMode:   false,
                      isSelected:    false,
                      isOverdue:     isOver,
                      isDueToday:    isToday2,
                      dueDate:       dueDate,
                      scheduleLabel: schLabel,
                      daysUntilDue:  daysUntil,
                      onCardTap: () async {
                        final result = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => _WorkerPayDetailScreen(
                              workerName:        _confirmLabelOf(uid),
                              records:           recs,
                              bankInfo:          bankStr,
                              businessId: widget.businessId,
                            ),
                          ),
                        );
                        if (result == true && mounted) _loadAllOutstanding();
                      },
                      onSelect:          null,
                      // 이전 조회 결과에는 쓰기 버튼을 달지 않는다.
                      onMarkTransferred: _outstandingWritable && !_isTransferring
                          ? () => _markWorker(recs)
                          : null,
                      onRefreshSnapshot: _outstandingWritable && !_isTransferring && _needsSnapshotRefresh(recs)
                          ? () => _refreshSnapshots(recs)
                          : null,
                      onReviewBankDocument: _bankViewEligible(recs) && _outstandingWritable && !_isTransferring
                          ? () => _reviewBankDocument(recs)
                          : null,
                      bankViewAttention: _needsManualReview(recs),
                      waitLabel: _payrollWaitLabel(recs),
                    ));
                  },
                ),
              ),
      ),
    ]);
  }

  Widget _buildPendingTransferTab() {
    // 홈 전체 미이체 진입 시 all-outstanding 뷰로 override
    if (widget.showAllOutstanding) return _buildAllOutstandingView();

    final groups      = _pendingGroups; // H1: 캐시 사용
    final pendingRecs = groups.expand((e) => e.value).toList();
    // [B7 표시 합계] 알려진 실수령 합 — 선택 합계·이체 확인창(_sumNet)과 분리.
    final totalSum    = SettledNetSum.of(pendingRecs);
    final totalNet    = totalSum.known;
    final totalNote   = totalSum.missingNote;
    final allIds      = groups.expand((e) => e.value.map((r) => r.id)).toSet();
    final d           = _selectedTransferDate;
    final isToday     = d == _PayDashActions._today;

    // 이체 예정일이 선택 날짜 이하인 APPROVED 중간정산 → 미이체 탭 상단 표시
    final approvedSettlements = _settlementRequests.where((req) {
      if (!req.isApproved) return false;
      final sd = req.scheduledTransferDate;
      if (sd == null) return false;
      final sdDay = FormatHelper.toKstDate(sd);
      return !sdDay.isAfter(d);
    }).toList();

    return Column(children: [
      // ── 날짜 피커
      // [.81] 월 범위 진입은 날짜 화살표 대신 어떤 범위를 보는지 말한다.
      if (widget.pendingWholeMonth) _buildPendingMonthScopeLabel() else _buildPendingDatePicker(d, isToday),

      // ── 요약 헤더 — 이체현황 탭과 동일한 배경색
      Container(
        color: Theme.of(context).primaryColor.withValues(alpha: 0.04),
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 액션 버튼 행
            Row(children: [
              const Spacer(),
              ConstrainedBox(
                // [UI-INTEGRATION.33] 고정 높이 26 은 큰 글자에서 버튼 글자 위아래를 잘랐다 — 최소 높이만.
                constraints: const BoxConstraints(minHeight: 26),
                child: TextButton.icon(
                  onPressed: _isExporting ? null : () => _exportPendingCsv(pendingRecs),
                  icon: _isExporting
                      ? const SizedBox(width: 11, height: 11,
                          child: CircularProgressIndicator(strokeWidth: 1.5))
                      : const Icon(Icons.download_outlined, size: 13),
                  label: const Text('엑셀'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 26),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: AppColors.brand,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    textStyle: ResponsiveHelper.tinyStyle(context, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              ConstrainedBox(
                // [UI-INTEGRATION.33] 고정 높이 26 은 큰 글자에서 버튼 글자 위아래를 잘랐다 — 최소 높이만.
                constraints: const BoxConstraints(minHeight: 26),
                child: OutlinedButton.icon(
                  onPressed: _toggleBatchMode,
                  icon: Icon(_batchMode ? Icons.close : Icons.checklist_outlined, size: 13),
                  label: Text(_batchMode ? '취소' : '일괄'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 26),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: _batchMode ? AppColors.textSecondary : AppColors.grey600,
                    side: BorderSide(
                        color: _batchMode ? AppColors.border : AppColors.grey300),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    textStyle: ResponsiveHelper.tinyStyle(context, fontWeight: FontWeight.w600),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 6),
            // 미이체 요약 박스 — 이체현황 오렌지 카드와 동일 스타일
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.errorBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.error.withValues(alpha: 0.2)),
              ),
              // [UI-INTEGRATION.33] 12억대 금액 + '1,234명' 이 392·2.0 에서 오른쪽으로 15px 넘쳤다
              //   (금액 칸에 flex 없음 + Spacer). 금액 칸이 남는 폭을 차지하고 쉼표 뒤로 줄을 바꾼다.
              // [AMOUNT-LAYOUT.34] 채택 — '미이체'·인원 줄과 금액 줄을 나눈다. 금액은 상자 전체 폭,
              //   기본 크기 22→19 범위 조정(사용자 배율 유지), 그래도 길면 쉼표 뒤 줄바꿈.
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    const Icon(Icons.schedule_outlined, size: 16, color: AppColors.error),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('미이체',
                          style: ResponsiveHelper.smallStyle(context,
                              color: AppColors.errorDark, fontWeight: FontWeight.w600)),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.error,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text('${FormatHelper.formatNumber(groups.length)}명',
                          style: ResponsiveHelper.tinyStyle(context,
                              color: AppColors.textOnDark, fontWeight: FontWeight.w700)),
                    ),
                  ]),
                  const SizedBox(height: 4),
                  AmountText.total(
                    FormatHelper.formatWage(totalNet),
                    style: ResponsiveHelper.titleStyle(context, color: AppColors.errorDark)
                        .copyWith(fontSize: 22, fontWeight: FontWeight.w800),
                  ),
                  if (totalNote != null)
                    Text(totalNote,
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.errorDark, fontWeight: FontWeight.w600)),
                ]),
            ),
          ],
        ),
      ),

      // ── 일괄 선택 바
      if (_batchMode)
        AppBatchActionBar(
          selectedCount:  _selectedIds.length,
          selectedAmount: _selectedNet,
          onSelectAll:    () => setState(() => _selectedIds.addAll(allIds)),
          onDeselectAll:  () => setState(() => _selectedIds.clear()),
          // [P12] 처리 중에는 누를 수 없고, 버튼 자리에 진행 표시를 그린다.
          onAction: _selectedIds.isNotEmpty && _selectedNet > 0 && !_isTransferring ? _markBatch : null,
          busy: _isTransferring,
          actionLabel: '이체 완료 처리', // [5C.2-P2] ACTION 용어 통일
          actionIcon: Icons.send,
        ),

      // ── 목록
      Expanded(
        child: (groups.isEmpty && approvedSettlements.isEmpty)
            ? AppEmptyState(
                icon: Icons.check_circle_outline,
                title: widget.pendingWholeMonth
                    ? '$_selectedMonth월 근무의 미이체 급여가 없습니다'
                    : isToday
                        ? '오늘 이체할 급여 없음'
                        : '${d.month}월 ${d.day}일 이체할 급여 없음',
                subtitle: kPayrollEmptyConfirmHint,
                action: payrollOpenUnclosedQueueAction(context, onChanged: () {
                  if (mounted) _load();
                }),
              )
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView.builder(
                  padding: ResponsiveHelper.listPadding(context).copyWith(top: 8),
                  // approvedSettlements 섹션 헤더 + 카드들 + 일반 그룹
                  itemCount: (approvedSettlements.isEmpty ? 0 : approvedSettlements.length + 1) + groups.length,
                  itemBuilder: (ctx, i) {
                    // ── 중간정산 APPROVED 섹션 ──
                    final settlementOffset = approvedSettlements.isEmpty ? 0 : approvedSettlements.length + 1;
                    if (approvedSettlements.isNotEmpty) {
                      if (i == 0) {
                        // 섹션 헤더
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6, top: 4),
                          child: Row(children: [
                            Container(width: 3, height: 14, color: AppColors.teal,
                                margin: const EdgeInsets.only(right: 6)),
                            Text('중간정산 이체 대기',
                                style: ResponsiveHelper.smallStyle(ctx,
                                    color: AppColors.tealDark,
                                    fontWeight: FontWeight.w700)),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppColors.tealBg,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text('${approvedSettlements.length}건',
                                  style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.tealDark)),
                            ),
                          ]),
                        );
                      }
                      if (i <= approvedSettlements.length) {
                        final req = approvedSettlements[i - 1];
                        final sdLabel = req.scheduledTransferDate != null
                            ? DateFormat('MM/dd').format(FormatHelper.toKstDate(req.scheduledTransferDate!)) /* [impl_40] UTC 자정 저장값 → 기기 시간대 무관 같은 날짜 */
                            : '-';
                        return RepaintBoundary(child: _RequestCard(
                          title:       '${req.workerName} · 중간정산',
                          subtitle:    '${req.periodLabel} · ${req.recordCount}건  ·  이체 예정일 $sdLabel',
                          detail:      '실수령: ${FormatHelper.formatWage(req.netAmount)}',
                          onProcess:   _isTransferring ? null : () => _processSettlement(req),
                          statusLabel: '이체 대기',
                        ));
                      }
                    }

                    // ── 일반 미이체 그룹 ──
                    final entry    = groups[i - settlementOffset];
                    final uid      = _uidFromKey(entry.key);
                    final recs     = entry.value;
                    final netSum   = SettledNetSum.of(recs); // [B7 표시 합계]
                    final dueDate  = _dueDateFromKey(entry.key) ?? _earliestDue(recs);
                    final isOver   = _groupIsOverdue(recs);
                    final isToday2 = _groupIsDueToday(recs);
                    final schLabel = _scheduleLabel(recs);
                    final daysUntil= dueDate?.difference(_PayDashActions._today).inDays;
                    final allSel   = recs.every((r) => _selectedIds.contains(r.id));
                    final bankStr  = _bankLineFor(recs);

                    final workerName = _displayNameOf(uid); // [PAYROLL-V3-NAME] uid 를 이름 자리에 쓰지 않는다
                    return RepaintBoundary(child: _WorkerPayCard(
                      workerName:               workerName,
                      personLabel:              _personLabelOf(uid),
                      bankInfo:                 bankStr,
                      businessName:             recs.first.businessName,
                      netAmount:                netSum.known,
                      amountNote:               netSum.missingNote,
                      recordCount:              recs.length,
                      isTransferred:            false,
                      isPending:                true,
                      isBatchMode:              _batchMode,
                      isSelected:               allSel,
                      isOverdue:                isOver,
                      isDueToday:               isToday2,
                      dueDate:                  dueDate,
                      scheduleLabel:            schLabel,
                      daysUntilDue:             daysUntil,
                      onCardTap: !_batchMode ? () async {
                        final result = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => _WorkerPayDetailScreen(
                              workerName: _confirmLabelOf(uid),
                              records:    recs,
                              bankInfo:   bankStr,
                              businessId: widget.businessId,
                            ),
                          ),
                        );
                        // [R8-P1D] 상세화면의 mutation 은 이체 취소뿐이다
                        //   (callableCancelTransfer → attendance only).
                        if (result == true && mounted) {
                          _refreshAfterMutation(base: true);
                        }
                      } : null,
                      onSelect: _batchMode ? () {
                        setState(() {
                          if (allSel) {
                            _selectedIds.removeAll(recs.map((r) => r.id));
                          } else {
                            _selectedIds.addAll(recs.map((r) => r.id));
                          }
                        });
                      } : null,
                      onMarkTransferred: !_batchMode && !_isTransferring ? () => _markWorker(recs) : null,
                      onRefreshSnapshot: !_batchMode && !_isTransferring && _needsSnapshotRefresh(recs)
                          ? () => _refreshSnapshots(recs)
                          : null,
                      onReviewBankDocument:
                          !_batchMode && !_isTransferring && _bankViewEligible(recs)
                              ? () => _reviewBankDocument(recs)
                              : null,
                      bankViewAttention:
                          !_batchMode && _needsManualReview(recs),
                      waitLabel: !_batchMode ? _payrollWaitLabel(recs) : null,
                    ));
                  },
                ),
              ),
      ),
    ]);
  }

  /// [.81] 월 범위 진입의 범위 표시 — 월 상세의 `미이체 N건`과 같은 집합이다.
  Widget _buildPendingMonthScopeLabel() {
    final label = '$_selectedYear년 $_selectedMonth월 근무 · 미이체 전체';
    return Container(
      width: double.infinity,
      color: AppColors.grey50,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Text(TextLayout.keepWords(label),
          semanticsLabel: label,
          textAlign: TextAlign.center,
          style: ResponsiveHelper.bodyStyle(context, fontWeight: FontWeight.w700)),
    );
  }

  Widget _buildPendingDatePicker(DateTime d, bool isToday) {
    return Container(
      color: AppColors.grey50,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(children: [
        _NavArrow(
          onTap: () => setState(() {
            _selectedTransferDate = d.subtract(const Duration(days: 1));
            _recomputeDerived();
          }),
          icon: Icons.chevron_left,
        ),
        Expanded(
          child: GestureDetector(
            onTap: _showPendingCalendar,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.calendar_today, size: 14, color: AppColors.grey600),
                const SizedBox(width: 6),
                // [UI-INTEGRATION.33] 392·2.0 에서 날짜 + '오늘' 이 1.9px 넘쳤다 — 날짜는 낱말 단위로 줄을 바꾼다.
                Flexible(
                  child: Text(
                    TextLayout.keepWords('${d.year}년 ${d.month}월 ${d.day}일'),
                    semanticsLabel: '${d.year}년 ${d.month}월 ${d.day}일',
                    textAlign: TextAlign.center,
                    style: ResponsiveHelper.bodyStyle(context,
                        fontWeight: FontWeight.w700),
                  ),
                ),
                if (isToday) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: AppColors.warning.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text('오늘',
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.warningDark,
                            fontWeight: FontWeight.w600)),
                  ),
                ],
              ],
            ),
          ),
        ),
        _NavArrow(
          onTap: () => setState(() {
            _selectedTransferDate = d.add(const Duration(days: 1));
            _recomputeDerived();
          }),
          icon: Icons.chevron_right,
        ),
      ]),
    );
  }

  // ─── 이체현황 탭 ──────────────────────────────────────────
  Widget _buildTransferTab() {
    final groups = _filteredGroups; // H1: 캐시 사용

    final pendingGroups  = groups.where((e) =>
        !e.value.every((r) => r.wageStatus == AttendanceModel.wageTransferred)).toList();
    final completedGroups = groups.where((e) =>
        e.value.every((r) => r.wageStatus == AttendanceModel.wageTransferred)).toList();

    final pendingRecords   = pendingGroups.expand((e) => e.value).toList();
    final allFilteredRecs  = groups.expand((e) => e.value).toList();

    // 연체 카운트 (미이체 그룹만)
    final overdueCount = pendingGroups.where((e) => _groupIsOverdue(e.value)).length;

    return Column(children: [
      // ── 연/월 헤더 (이체현황 탭 전용)
      _buildYearMonthHeader(Theme.of(context)),
      // ── 급여형태 필터 칩
      _buildPayTypeChips(allFilteredRecs),

      // ── 서브필터 (주급→주차, 일급→날짜)
      if (_selectedPayType == 'weekly') _buildWeekSubFilter(),
      if (_selectedPayType == 'daily')  _buildDaySubFilter(),

      // ── 요약 헤더 (필터 적용된 금액 기준, 일괄선택 없음)
      // 부분이체 근로자: wageTransferred/wageConfirmed 기록이 혼재하므로
      // 상태별로 직접 필터링해야 정확한 금액이 나온다.
      _DashboardSummaryHeader(
        // [PERF-3] 캐시된 금액 사용 — _recomputeDerived()에서 갱신됨
        pendingAmount:     _cachedConfirmedNet.known,
        transferredAmount: _cachedTransferredNet.known,
        pendingNote:       _cachedConfirmedNet.missingNote,
        transferredNote:   _cachedTransferredNet.missingNote,
        pendingCount:      pendingGroups.length,
        completedCount:    completedGroups.length,
        overdueCount:      overdueCount,
        isExporting:       _isExporting,
        onExportCsv:       () => _exportCsv(pendingRecords, allFilteredRecs),
      ),

      // ── 목록
      Expanded(
        child: groups.isEmpty
            ? AppEmptyState(
                icon: Icons.inbox_outlined,
                title: _searchQuery.isNotEmpty
                    ? '"$_searchQuery" 검색 결과 없음'
                    : '$_selectedYear년 $_selectedMonth월 이체 기록 없음',
                subtitle: _searchQuery.isNotEmpty
                    ? '다른 이름으로 검색해 보세요'
                    : '마감된 급여가 없거나 모두 처리되었습니다',
              )
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView.builder(
                  padding: ResponsiveHelper.listPadding(context).copyWith(top: 8),
                  itemCount: groups.length,
                  itemBuilder: (ctx, i) {
                    final entry      = groups[i];
                    final groupKey   = entry.key;
                    final uid        = _uidFromKey(groupKey);
                    final recs       = entry.value;
                    final isXfer     = recs.every((r) => r.wageStatus == AttendanceModel.wageTransferred);
                    final isPartial  = !isXfer && recs.any((r) => r.wageStatus == AttendanceModel.wageTransferred);
                    final netSum     = SettledNetSum.of(recs); // [B7 표시 합계]
                    // [PERF-1] dueDate 계산 1회 후 재사용 — _groupIsOverdue/_groupIsDueToday의 _earliestDue 중복 제거
                    final dueDate    = _dueDateFromKey(groupKey) ?? _earliestDue(recs);
                    final today      = _PayDashActions._today; // static getter 1회만 호출
                    final isOverdue  = !isXfer && dueDate != null && dueDate.isBefore(today);
                    final isDueToday = !isXfer && dueDate == today;
                    final schLabel   = _scheduleLabel(recs);
                    final daysUntil  = dueDate?.difference(today).inDays;

                    // 이체완료인 경우 bankInfo 대신 이체일 표시 (recs는 미정렬 → max transferDate 사용)
                    final latestTransferDate = recs.where((r) => r.transferDate != null)
                        .fold<DateTime?>(null, (m, r) => m == null || r.transferDate!.isAfter(m) ? r.transferDate : m);
                    final bankInfoStr = isXfer
                        ? (latestTransferDate != null
                            ? '이체: ${FormatHelper.formatDateDot(latestTransferDate)}'
                            : '이체완료')
                        : isPartial
                            ? '부분이체 완료'
                            : _bankLineFor(recs);

                    return RepaintBoundary(child: _WorkerPayCard(
                      workerName:              _displayNameOf(uid),
                      personLabel:             _personLabelOf(uid),
                      bankInfo:                bankInfoStr,
                      businessName:            recs.first.businessName,
                      netAmount:               netSum.known,
                      amountNote:              netSum.missingNote,
                      recordCount:             recs.length,
                      isTransferred:           isXfer,
                      isPartiallyTransferred:  isPartial,
                      isOverdue:               isOverdue,
                      isDueToday:              isDueToday,
                      dueDate:                 dueDate,
                      scheduleLabel:           schLabel,
                      daysUntilDue:            daysUntil,
                      onCardTap: () async {
                        final result = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => _WorkerPayDetailScreen(
                              workerName: _confirmLabelOf(uid),
                              records:    recs,
                              bankInfo:   _bankLineFor(recs),
                              businessId: widget.businessId,
                            ),
                          ),
                        );
                        if (result == true && mounted) {
                          _refreshAfterMutation(base: true);
                        }
                      },
                    ));
                  },
                ),
              ),
      ),
    ]);
  }

  // ─── 급여형태 필터 칩 ─────────────────────────────────────
  Widget _buildPayTypeChips(List<AttendanceModel> filtered) {
    // [PERF-2] 카운트는 _recomputeDerived()에서 캐시된 값 사용 — build()마다 3회 순회 방지
    final cMonthly   = _cMonthly;
    final cWeekly    = _cWeekly;
    final cDaily     = _cDaily;
    final totalCount = _cTotal; // [W1] 달력 월 기준(예전과 같은 합 · 주급 칩만 주차 구간)

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          AppFilterChip(
            label: '전체',
            count: totalCount,
            isSelected: _selectedPayType == null,
            color: AppColors.grey800,
            onTap: () => _setPayType(null),
          ),
          const SizedBox(width: 6),
          AppFilterChip(
            label: PayScheduleGroupText.monthly,
            count: cMonthly,
            isSelected: _selectedPayType == 'monthly',
            color: AppColors.successDark,
            onTap: () => _setPayType('monthly'),
          ),
          const SizedBox(width: 6),
          AppFilterChip(
            label: PayScheduleGroupText.weekly,
            count: cWeekly,
            isSelected: _selectedPayType == 'weekly',
            color: AppColors.infoDark,
            onTap: () => _setPayType('weekly'),
          ),
          const SizedBox(width: 6),
          AppFilterChip(
            label: PayScheduleGroupText.daily,
            count: cDaily,
            isSelected: _selectedPayType == 'daily',
            color: AppColors.warningDark,
            onTap: () => _setPayType('daily'),
          ),
        ]),
      ),
    );
  }

  // ─── 주급 서브필터 (주차 칩) ──────────────────────────────
  Widget _buildWeekSubFilter() {
    final weeks = _PayDashActions._calcWeekRanges(_selectedYear, _selectedMonth);
    return Padding(
      padding: EdgeInsets.only(
        left: ResponsiveHelper.spacing(context, 12),
        right: ResponsiveHelper.spacing(context, 12),
        bottom: ResponsiveHelper.spacing(context, 2),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: List.generate(weeks.length, (i) {
            final weekNum = i + 1;
            final range   = weeks[i];
            final isSelected = _selectedWeek == weekNum;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: AppFilterChip(
                label: '$weekNum주 (${_PayDashActions._weekRangeLabel(range, _selectedMonth)})',
                isSelected: isSelected,
                color: AppColors.infoDark,
                onTap: () => setState(() {
                  _selectedWeek = isSelected ? null : weekNum;
                  _recomputeDerived(); // H1
                }),
              ),
            );
          }),
        ),
      ),
    );
  }

  // ─── 일급 서브필터 (날짜 선택) ───────────────────────────
  Widget _buildDaySubFilter() {
    return Padding(
      padding: EdgeInsets.only(
        left: ResponsiveHelper.spacing(context, 12),
        right: ResponsiveHelper.spacing(context, 12),
        bottom: ResponsiveHelper.spacing(context, 2),
      ),
      child: Row(children: [
        GestureDetector(
          onTap: _showDayCalendar,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: _selectedDay != null ? AppColors.infoBg : AppColors.grey100,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _selectedDay != null ? AppColors.info : AppColors.grey300),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.calendar_today, size: 13,
                  color: _selectedDay != null ? AppColors.infoDark : AppColors.grey500),
              const SizedBox(width: 5),
              Text(
                _selectedDay != null
                    ? '${_selectedDay!.month}월 ${_selectedDay!.day}일'
                    : '날짜 선택',
                style: ResponsiveHelper.smallStyle(context,
                    color: _selectedDay != null ? AppColors.infoDark : AppColors.grey500,
                    fontWeight: _selectedDay != null ? FontWeight.w600 : FontWeight.normal),
              ),
              if (_selectedDay != null) ...[
                const SizedBox(width: 4),
                GestureDetector(
                  onTap: () => setState(() { _selectedDay = null; _recomputeDerived(); }),
                  child: const Icon(Icons.close, size: 13, color: AppColors.grey500),
                ),
              ],
            ]),
          ),
        ),
      ]),
    );
  }

  // ─── 변경요청 탭 ──────────────────────────────────────────
  Widget _buildChangeRequestTab() {
    // [R8-P1B] 아직 못 받은 것과 없는 것은 다른 화면이다.
    if (!_changeRequestsLoaded) {
      if (_changeRequestsInFlight) {
        return const LoadingWidget(message: '변경 요청 불러오는 중...');
      }
      return AppEmptyState(
        icon: Icons.cloud_off_outlined,
        iconColor: AppColors.grey500,
        title: _changeRequestsError ?? '변경 요청을 불러오지 못했습니다.',
        action: TextButton(
          // [R8-P1D] 실패한 목록만 다시 시도한다 — 옆 탭까지 끌어오지 않는다.
          onPressed: () => unawaited(_reloadChangeRequests()),
          child: const Text('다시 시도'),
        ),
      );
    }
    if (_changeRequests.isEmpty) {
      return const AppEmptyState(
          icon: Icons.swap_horiz_outlined, title: '지급방식 변경 요청이 없습니다');
    }
    return ListView.builder(
      padding: ResponsiveHelper.listPadding(context),
      itemCount: _changeRequests.length,
      itemBuilder: (_, i) {
        final req = _changeRequests[i];
        return _RequestCard(
          title:     '${req.workerName} · 지급방식 변경',
          subtitle:  req.changeDescription,
          detail:    '효력: ${req.effectiveFrom}부터 · 사유: ${req.requestReason ?? '-'}',
          onApprove: _isTransferring ? null : () => _approveChangeRequest(req),
          onReject:  _isTransferring ? null : () => _rejectChangeRequest(req),
        );
      },
    );
  }

  // ─── 중간정산 탭 ──────────────────────────────────────────
  Widget _buildSettlementTab() {
    // [R8-P1B] 아직 못 받은 것과 없는 것은 다른 화면이다.
    if (!_settlementsLoaded) {
      if (_settlementsInFlight) {
        return const LoadingWidget(message: '중간정산 요청 불러오는 중...');
      }
      return AppEmptyState(
        icon: Icons.cloud_off_outlined,
        iconColor: AppColors.grey500,
        title: _settlementRequestsError ?? '중간정산 요청을 불러오지 못했습니다.',
        action: TextButton(
          // [R8-P1D] 실패한 목록만 다시 시도한다 — 옆 탭까지 끌어오지 않는다.
          onPressed: () => unawaited(_reloadSettlements()),
          child: const Text('다시 시도'),
        ),
      );
    }
    // Home Action 진입 시 PENDING 전용 필터
    // 일반 탭 진입(showPendingSettlementOnly=false)은 PENDING+APPROVED 그대로
    final displayList = widget.showPendingSettlementOnly
        ? _settlementRequests.where((r) => r.isPending).toList()
        : _settlementRequests;

    if (displayList.isEmpty) {
      return AppEmptyState(
          icon: Icons.account_balance_wallet_outlined,
          title: widget.showPendingSettlementOnly
              ? '처리 대기 중인 중간정산이 없습니다'
              : '중간정산 요청이 없습니다');
    }
    return ListView.builder(
      padding: ResponsiveHelper.listPadding(context),
      itemCount: displayList.length,
      itemBuilder: (_, i) {
        final req = displayList[i];
        final scheduledLabel = req.scheduledTransferDate != null
            ? '이체 예정일: ${DateFormat('MM/dd').format(FormatHelper.toKstDate(req.scheduledTransferDate!)) /* [impl_40] UTC 자정 저장값 → 기기 시간대 무관 같은 날짜 */}'
            : null;
        return _RequestCard(
          title:        '${req.workerName} · 중간정산 요청',
          subtitle:     '${req.periodLabel} · ${req.recordCount}건',
          detail:       '실수령: ${FormatHelper.formatWage(req.netAmount)}'
              '${scheduledLabel != null ? '  ·  $scheduledLabel' : ''}',
          onApprove:         req.isPending  && !_isTransferring ? () => _approveSettlement(req)         : null,
          onReject:          req.isPending  && !_isTransferring ? () => _rejectSettlement(req)          : null,
          onProcess:         req.isApproved && !_isTransferring ? () => _processSettlement(req)         : null,
          // APPROVED 취소 버튼 — 실제 은행 이체 전 lock 해제용
          onCancelApproved:  req.isApproved && !_isTransferring ? () => _cancelApprovedSettlement(req) : null,
          statusLabel:  req.statusLabel,
        );
      },
    );
  }
}
