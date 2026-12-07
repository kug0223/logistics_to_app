part of 'workforce_operational_view.dart';

// 근무 탭 화면의 그리는 부분 — 주간 달력 · 요약 칩 · 근무자 목록 · 빈/오류 상태 · 월 달력 시트.
// 상태(필드)·조회·대화상자 열기는 본 파일 State 에 있다.

extension _WorkforceOperationalSections on _WorkforceOperationalViewState {
  // ── Week Strip ─────────────────────────────────────────────────

  Widget _buildWeekStrip() {
    final monday = _weekMonday;
    final screenWidth = MediaQuery.sizeOf(context).width;
    // 360dp 미만: 요일 생략 (숫자만)
    final showDayLabel = screenWidth >= 360;

    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              // 7일 day chips
              Expanded(
                child: Row(
                  children: List.generate(7, (i) {
                    final day = monday.add(Duration(days: i));
                    return Expanded(child: _buildDayChip(day, showDayLabel));
                  }),
                ),
              ),
              // 月 버튼 — 누름 폭 48 · 보조색 아이콘 · 의미 이름
              Semantics(
                button: true,
                label: '월 달력 열기',
                child: GestureDetector(
                  onTap: _openMonthCalendar,
                  child: Container(
                    width: 48,
                    height: 52,
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.calendar_month_outlined,
                      size: 20,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // marker 조회만 실패했을 때.
          //   dot이 하나도 없는 달력은 "이번 달에 일이 없다"로 읽힌다.
          //   선택 날짜 명단은 따로 로드되므로 화면 전체를 오류로 만들지 않고,
          //   marker만 모른다는 사실을 한 줄로 알리고 다시 시도할 길을 둔다.
          if (_markerFailed)
            GestureDetector(
              // 재시도 터치 최소 높이 48(배율로 줄이지 않는 고정 하한) — opaque 로 그 안의 빈 곳도 탭을 받는다.
              behavior: HitTestBehavior.opaque,
              onTap: () => _loadMarkerRange(_selectedDay, force: true),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: Row(children: [
                  Icon(Icons.cloud_off_rounded,
                      size: 13, color: AppColors.grey500),
                  const SizedBox(width: 6),
                  Expanded(
                    // 큰 글자에서 음절로 끊기지 않게 낱말 사이에서만 줄을 바꾼다.
                    child: Text(
                      TextLayout.keepWords('근무가 있는 날짜를 표시하지 못했어요'),
                      semanticsLabel: '근무가 있는 날짜를 표시하지 못했어요',
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.grey500),
                    ),
                  ),
                  Text(
                    '다시 시도',
                    style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.grey600)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ]),
              ),
              ),
            ),
          const Divider(height: 1, color: AppColors.grey100),
        ],
      ),
    );
  }

  Widget _buildDayChip(DateTime day, bool showDayLabel) {
    final isSelected = DateUtils.isSameDay(day, _selectedDay);
    final isTodayDay = DateUtils.isSameDay(day, _WorkforceOperationalViewState._today());
    final isSunday = day.weekday == DateTime.sunday;
    final isSaturday = day.weekday == DateTime.saturday;

    Color dayNumColor = AppColors.textPrimary;
    if (isSunday) dayNumColor = AppColors.error;
    if (isSaturday) dayNumColor = AppColors.info;

    return GestureDetector(
      onTap: () => _selectDay(day),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        // 최소 높이 52 — 큰 글자에서 요일+날짜가 넘치면 늘어난다.
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: isSelected
              ? Theme.of(context).primaryColor
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (showDayLabel)
              Text(
                _weekdayLabel(day.weekday),
                style: TextStyle(
                  fontSize: 12,
                  color: isSelected
                      ? AppColors.textOnDark.withValues(alpha: 0.8)
                      : AppColors.grey500,
                  fontWeight: FontWeight.w500,
                ),
              ),
            const SizedBox(height: 2),
            Text(
              '${day.day}',
              style: TextStyle(
                fontSize: 15,
                fontWeight:
                    isSelected ? FontWeight.w700 : FontWeight.w400,
                color: isSelected ? AppColors.textOnDark : dayNumColor,
              ),
            ),
            // 오늘 indicator + 근무 marker
            //
            // 선택된 날짜에서도 marker가 사라지지
            //   않아야 한다 — 선택 배경 위에서는 흰 점으로 그린다.
            //   모르는 상태(_workDates == null)에서는 아무것도 그리지 않는다.
            //   "일이 없다"고 말하지 않기 위해서다.
            const SizedBox(height: 2),
            SizedBox(
              height: 4,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isTodayDay && !isSelected)
                    _dot(Theme.of(context).primaryColor),
                  if (isTodayDay && !isSelected && _hasWorkOn(day) == true)
                    const SizedBox(width: 3),
                  if (_hasWorkOn(day) == true)
                    _dot(isSelected ? AppColors.textOnDark : AppColors.grey600),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 4px 원 — 오늘 표시와 근무 marker가 공유하는 최소 형태.
  Widget _dot(Color color) => Container(
        width: 4,
        height: 4,
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
      );

  // [INV1 G12] 요일 표는 Kst 한 곳 — 칸의 day 는 KST 근무일 키(주 월요일 + i)이고 weekday 는 1–7.
  String _weekdayLabel(int weekday) => Kst.weekdaysKo[weekday - 1];

  // ── Summary Filter ─────────────────────────────────────────────

  Widget _buildSummaryFilter() {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final use2x2 = screenWidth < 400;

    final chips = [
      _SummaryChipData(
        filter: _SummaryFilter.all,
        label: '확정',
        count: _totalScheduled,
        color: Theme.of(context).primaryColor, // spec: 확정 → brand primary
      ),
      _SummaryChipData(
        filter: _SummaryFilter.checkedIn,
        label: '출근',
        count: _checkedInCount,
        color: AppColors.successDark,
      ),
      _SummaryChipData(
        filter: _SummaryFilter.notCheckedIn,
        label: '미출근',
        count: _notCheckedInCount,
        color: AppColors.warningDark,
      ),
      _SummaryChipData(
        filter: _SummaryFilter.noShow,
        label: '노쇼',
        count: _noShowCount,
        color: AppColors.errorDark,
      ),
    ];

    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 12),
        ResponsiveHelper.spacing(context, 6),
        ResponsiveHelper.spacing(context, 12),
        ResponsiveHelper.spacing(context, 8),
      ),
      child: use2x2
          ? Column(
              children: [
                Row(
                  children: [
                    Expanded(child: _buildSummaryChip(chips[0])),
                    const SizedBox(width: 6),
                    Expanded(child: _buildSummaryChip(chips[1])),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: _buildSummaryChip(chips[2])),
                    const SizedBox(width: 6),
                    Expanded(child: _buildSummaryChip(chips[3])),
                  ],
                ),
              ],
            )
          : Row(
              children: chips
                  .map((c) => Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: _buildSummaryChip(c),
                        ),
                      ))
                  .toList(),
            ),
    );
  }

  Widget _buildSummaryChip(_SummaryChipData data) {
    final isSelected = _activeFilter == data.filter;
    // 0 에는 상태가 없다 — 1 이상일 때만 의미색, 0 은 중립 숫자. 선택된 칸은 그 칸의 색으로 표시한다.
    final countColor = (!_isLoadingData && data.count == 0 && !isSelected)
        ? AppColors.grey500
        : data.color;
    return GestureDetector(
      onTap: () => _rebuild(() => _activeFilter = data.filter),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: isSelected ? data.color.withValues(alpha: 0.08) : Colors.transparent,
          border: Border.all(
            color: isSelected ? data.color : AppColors.grey200,
            width: isSelected ? 1.5 : 1,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              // 조회 실패도 '-' — 모름을 0 으로 확정하지 않는다.
              '${_isLoadingData || _loadError != null ? '-' : data.count}',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: countColor,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              data.label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                color: isSelected ? data.color : AppColors.grey500,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  // ── Worker List ────────────────────────────────────────────────

  Widget _buildSliverWorkerList() {
    final groups = _filteredGroups;

    if (groups.isEmpty) {
      return SliverFillRemaining(
        // 로딩/오류와 같은 이유 — 남은 높이보다 내용이 크면 넘치지 않고 스크롤한다.
        hasScrollBody: false,
        // filter-aware empty state — all/filter 기준으로 다른 메시지
        child: _buildEmptyState(filter: _activeFilter),
      );
    }

    // 60명 수준 대응: SliverList lazy rendering
    // 각 group은 section header + N worker rows
    // item index → (groupIdx, workerIdx | -1 for header)
    final items = <_ListItem>[];
    for (final g in groups) {
      items.add(_ListItemHeader(g));
      for (final w in g.workers) {
        items.add(_ListItemWorker(g, w));
      }
    }

    return SliverPadding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 0),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (ctx, i) {
            final item = items[i];
            if (item is _ListItemHeader) {
              return _buildGroupHeader(item.group);
            } else if (item is _ListItemWorker) {
              return _buildWorkerRow(item.group, item.worker);
            }
            return const SizedBox.shrink();
          },
          childCount: items.length,
        ),
      ),
    );
  }

  // ── Group Header ───────────────────────────────────────────────

  Widget _buildGroupHeader(_WorkGroup group) {
    return Container(
      color: AppColors.grey50,
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 10),
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    Text(
                      group.workType,
                      style: TextStyle(
                        fontSize: ResponsiveHelper.getFontSize(context, 13),
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    Text(
                      '${group.startTime}–${group.endTime}',
                      style: TextStyle(
                        fontSize: ResponsiveHelper.getFontSize(context, 12),
                        color: AppColors.grey600,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.grey100,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '${group.workerCount}명',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.grey600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          // TO 제목 secondary
          //   3순위 읽기색 · 말줄임 없이 전문을 줄바꿈으로 보인다.
          if (group.toTitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                group.toTitle,
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textTertiary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Worker Row ─────────────────────────────────────────────────

  Widget _buildWorkerRow(_WorkGroup group, _WorkerEntry worker) {
    final displayName = _workerDisplayName(worker);
    final timeText = _workerTimeText(worker);

    return Material(
      color: AppColors.surface,
      child: InkWell(
        // 근태 미확인 행은 행 탭으로도 수정 창을 열지 않는다.
        onTap: worker.attStatus == _AttStatus.unresolved
            ? null
            : () => _openAttendanceDialogForWorker(worker),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 16),
            vertical: ResponsiveHelper.spacing(context, 10),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── 이름 + 시간 + 상태 칩 ──
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      displayName,
                      style: TextStyle(
                        fontSize: ResponsiveHelper.getFontSize(context, 14),
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (timeText.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        timeText,
                        style: TextStyle(
                          fontSize: ResponsiveHelper.getFontSize(context, 12),
                          color: AppColors.grey600,
                        ),
                      ),
                    ],
                    if (worker.isContractPending) ...[
                      const SizedBox(height: 2),
                      Text(
                        '계약 미작성',
                        style: TextStyle(
                          fontSize: ResponsiveHelper.getFontSize(context, 12),
                          fontWeight: FontWeight.w500,
                          color: AppColors.warningDark,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    _buildStatusChip(worker),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // ── Action button (우측 상단 고정) ──
              _buildWorkerAction(worker),
            ],
          ),
        ),
      ),
    );
  }

  /// 상태 칩 — 정보 표시 전용, InkWell 없음
  /// status vs action 시각 구분: 작은 radius(6), soft bg, no elevation
  Widget _buildStatusChip(_WorkerEntry worker) {
    // 출근 전/예정 (미래 날짜 포함) → "출근 전" 표시
    final isBeforeStart = worker.attStatus == _AttStatus.notCheckedIn &&
        _isBeforeStart(worker.application);

    final String pillText;
    final Color pillColor;
    final Color pillBg;

    if (isBeforeStart) {
      pillText = '출근 전';
      // 3순위 읽기색(grey50 바탕 위 대비).
      pillColor = AppColors.textTertiary;
      pillBg = AppColors.grey50;
    } else {
      final pill = _statusPill(worker.attStatus);
      pillText = pill.text;
      pillColor = pill.fg;
      pillBg = pill.bg;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: pillColor.withValues(alpha: 0.35), width: 1),
      ),
      child: Text(
        pillText,
        style: TextStyle(
          fontSize: ResponsiveHelper.getFontSize(context, 12),
          fontWeight: FontWeight.w600,
          color: pillColor,
        ),
      ),
    );
  }

  Widget _buildWorkerAction(_WorkerEntry worker) {
    if (_isFuture) return const SizedBox.shrink();

    final status = worker.attStatus;
    String label = '';
    Color bg = Colors.transparent;
    Color fg = AppColors.grey500;
    bool isOutline = false;

    // 근태가 이 근무의 것인지 특정할 수 없으면 근태 처리·
    //   수정 입구를 열지 않는다 — 잘못된 근무의 근태를 고치게 되기 때문이다.
    if (status == _AttStatus.unresolved) return const SizedBox.shrink();

    if (_isToday) {
      switch (status) {
        case _AttStatus.unresolved:
          return const SizedBox.shrink();
        case _AttStatus.notCheckedIn: // presentation-ok: 행 행동 버튼 문구·색(상태 표시 아님)
        case _AttStatus.review:
        case _AttStatus.missedCheckout: // presentation-ok: 행 행동 버튼 문구·색(상태 표시 아님)
          label = '근태 처리';
          bg = Theme.of(context).primaryColor;
          fg = AppColors.textOnDark;
        case _AttStatus.late:
        case _AttStatus.present: // presentation-ok: 행 행동 버튼 문구·색(상태 표시 아님)
          label = '근태 확인';
          isOutline = true;
          fg = Theme.of(context).primaryColor;
        case _AttStatus.checkedOut: // presentation-ok: 행 행동 버튼 문구·색(상태 표시 아님)
          label = '확인';
          isOutline = true;
          fg = AppColors.grey600;
        case _AttStatus.noShow: // presentation-ok: 행 행동 버튼 문구·색(상태 표시 아님)
          // 보기 입구다 — 상태(노쇼)는 옆 배지가 빨강으로 이미 말한다.
          //   입구까지 빨강이면 파괴적 행동처럼 읽힌다.
          label = '상세';
          isOutline = true;
          fg = AppColors.grey600;
        case _AttStatus.absent:
          return const SizedBox.shrink();
      }
    } else {
      // 과거
      label = '수정';
      isOutline = true;
    }

    return GestureDetector(
      onTap: () => _openAttendanceDialogForWorker(worker),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: isOutline
              ? Border.all(color: fg)
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: ResponsiveHelper.getFontSize(context, 12),
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ),
    );
  }

  // ── Status pill helpers ────────────────────────────────────────

  /// 상태 칩 한 벌(문구 · 글자색 · 바탕). 근태 표에 있는 상태는 표 값을 쓴다.
  ({String text, Color fg, Color bg}) _statusPill(_AttStatus s) {
    ({String text, Color fg, Color bg}) table(String raw) {
      final p = StatusPresentations.ofAttendance(raw);
      return (text: p.short, fg: p.fg, bg: p.bg);
    }

    switch (s) {
      case _AttStatus.late:
        return table(AttendanceModel.statusLate);
      case _AttStatus.missedCheckout:
        return table(AttendanceModel.statusMissedCheckout);
      case _AttStatus.noShow:
        return table(AttendanceModel.statusNoShow);
      // presentation-ok: J31 오늘 보기 진행 문구 — 출근 뒤 아직 퇴근 전(퇴근 뒤는 '퇴근 완료'로 따로 갈림) · 색 = 근태 표 출근
      case _AttStatus.present:
        final t = table(AttendanceModel.statusPresent);
        return (text: '근무 중', fg: t.fg, bg: t.bg);
      // [R6 J32 · A7 §5-21] 결근 = 근태 표(error 짝 · PP-STATUS-PAIR)
      case _AttStatus.absent:
        return table(AttendanceModel.statusAbsent);
      case _AttStatus.review:
        return table(AttendanceModel.statusNoShowReview);
      case _AttStatus.notCheckedIn: // presentation-ok: 화면 파생 상태(근태 문서 없음 · 표에 없음)
        return (text: '미출근', fg: AppColors.grey500, bg: AppColors.grey100);
      case _AttStatus.checkedOut: // presentation-ok: 화면 파생 상태(퇴근 기록 있음 · 표에 없음)
        return (text: '퇴근 완료', fg: AppColors.grey600, bg: AppColors.grey100);
      case _AttStatus.unresolved: // presentation-ok: 근태↔근무 연결 모호(화면 전용 · 표의 '근태 확인 필요'와 다른 사건)
        return (text: '근태 미확인', fg: AppColors.warningDark, bg: AppColors.warningBg);
    }
  }

  // ── Empty / Error States ───────────────────────────────────────

  /// 사업장이 0개 — SETUP_REQUIRED.
  ///
  ///   "오늘 확정된 인력이 없습니다" 와 다른 말을 한다. 그쪽은 운영 중인
  ///   사업장에 오늘 아무도 확정되지 않았다는 뜻이고, 이쪽은 관리할 사업장
  ///   자체가 아직 없다는 뜻이다. 다음 행동도 다르다 — 공고를 열 게 아니라
  ///   준비를 이어가야 한다.
  Widget _buildNoBusinessState() {
    return AppEmptyState(
      icon: Icons.storefront_outlined,
      title: '아직 근무를 관리할 사업장이 없어요',
      subtitle: AdminCopyText.registerBusinessFirst,
      subtitleColor: AppColors.textSecondary, // 읽기 대비(호출부 opt-in)
      action: TextButton(
        onPressed: () =>
            AdminTabSwitcher.instance.switchToTab(AdminTabSwitcher.homeTab),
        // 목적지(홈 = 준비 단계 목록)를 라벨이 가리킨다.
        child: const Text('준비 단계 보기'),
      ),
    );
  }

  /// filter-aware empty state.
  /// filter == all  → 전체 데이터 없음 (날짜 기준 메시지)
  /// filter != all  → 필터 결과 없음 (필터 기준 메시지)
  Widget _buildEmptyState({_SummaryFilter filter = _SummaryFilter.all}) {
    final String message;
    if (filter == _SummaryFilter.all) {
      message = _isToday
          ? '오늘 확정된 인력이 없습니다.'
          : '이 날짜에 확정된 인력이 없습니다.';
    } else {
      switch (filter) {
        case _SummaryFilter.checkedIn:
          message = '출근한 인원이 없습니다.';
          break;
        case _SummaryFilter.notCheckedIn:
          message = '미출근 인원이 없습니다.';
          break;
        case _SummaryFilter.noShow:
          // 사람 수가 아니라 노쇼로 기록된 근무(지원서 한 건 · 위 칩 숫자와 같은 단위)를 말한다.
          message = '노쇼로 기록된 근무가 없습니다.';
          break;
        default:
          message = '해당 인원이 없습니다.';
      }
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.people_outline,
                size: 48, color: AppColors.grey300),
            const SizedBox(height: 12),
            // 큰 글자에서 음절 사이로 줄이 끊기지 않게 낱말 사이에서만 바꾼다 — 화면 읽기는 원문.
            Text(
              TextLayout.keepWords(message),
              semanticsLabel: message,
              style: TextStyle(
                fontSize: ResponsiveHelper.getFontSize(context, 14),
                color: AppColors.textSecondary, // 읽기 대비
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: AppColors.grey400),
            const SizedBox(height: 10),
            // 읽기 대비 · 큰 글자에서 낱말 사이에서만 줄을 바꾼다(화면 읽기는 원문).
            Text(
              TextLayout.keepWords(_loadError ?? '오류가 발생했습니다.'),
              semanticsLabel: _loadError ?? '오류가 발생했습니다.',
              style:
                  TextStyle(fontSize: 13, color: AppColors.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 14),
            TextButton(
              onPressed: _reload,
              child: const Text('다시 시도'),
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// 月 캘린더 Bottom Sheet
// ══════════════════════════════════════════════════════════════════

class _MonthCalendarSheet extends StatefulWidget {
  final DateTime initialDay;
  final void Function(DateTime) onDaySelected;

  /// 주간 strip과 **같은 집합**을 받는다.
  ///   월 달력이 자기 조회를 따로 하면 같은 날짜에 대해 두 화면이 다른 답을
  ///   낼 수 있다. null은 "아직 모름" — marker를 그리지 않는다.
  final Set<DateTime>? workDates;

  /// 달을 넘길 때 그 범위를 불러오도록 요청한다 (호출부가 캐시·중복 방지 담당).
  final void Function(DateTime anchor)? onMonthChanged;

  const _MonthCalendarSheet({
    required this.initialDay,
    this.workDates,
    this.onMonthChanged,
    required this.onDaySelected,
  });

  @override
  State<_MonthCalendarSheet> createState() => _MonthCalendarSheetState();
}

class _MonthCalendarSheetState extends State<_MonthCalendarSheet> {
  late DateTime _focusedDay;
  late DateTime _selectedDay;

  @override
  void initState() {
    super.initState();
    _focusedDay = widget.initialDay;
    _selectedDay = widget.initialDay;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Handle
        Container(
          margin: const EdgeInsets.only(top: 12, bottom: 8),
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: AppColors.grey300,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '날짜 선택',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 20),
                // 닫기 아이콘 보조색(읽기 대비)
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
        AppCalendar(
          focusedDay: _focusedDay,
          selectedDay: _selectedDay,
          onDaySelected: (selectedDay, focusedDay) {
            widget.onDaySelected(selectedDay);
          },
          onPageChanged: (focusedDay) {
            setState(() => _focusedDay = focusedDay);
            // 보이는 달이 바뀌면 그 범위의 marker를 요청한다.
            widget.onMonthChanged?.call(focusedDay);
          },
          // 주간 strip과 같은 집합을 읽는다.
          //   모르는 상태(null)면 빈 목록을 돌려 marker를 그리지 않는다 —
          //   "일이 없다"와 구분하기 위해서다.
          eventLoader: (day) {
            final dates = widget.workDates;
            if (dates == null) return const [];
            return dates.contains(FormatHelper.kstDayKeyOfCivil(day))
                ? const [_kWorkMarker]
                : const [];
          },
          markerBuilder: (ctx, day, events) {
            if (events.isEmpty) return null;
            return Container(
              width: 4,
              height: 4,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.grey600,
              ),
            );
          },
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}
