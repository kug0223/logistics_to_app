part of 'user_to_card.dart';

// 공고 카드 — 펼친 상태 · 날짜-슬롯 목록 · 업무 목록 · 공통 소위젯
extension _UserTOCardExpanded on _UserTOCardState {
  // ── 펼친 상태 ──────────────────────────────────────────

  Widget _buildExpanded(BuildContext context) {
    final isPending = widget.to.isPendingPublish;

    return Padding(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isPending) ...[
            _pendingNotice(context),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          ],
          if (widget.to.description?.isNotEmpty == true) ...[
            _descriptionPreview(context),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          ],
          // flex TO: 날짜-슬롯 목록 / contract TO: 업무 목록
          if (widget.to.isFlexType)
            _buildFlexSlotList(context)
          else
            Opacity(
              opacity: isPending ? 0.4 : 1.0,
              child: _buildWorkList(context),
            ),
        ],
      ),
    );
  }

  // ── flex TO 날짜-슬롯 목록 ─────────────────────────────

  Widget _buildFlexSlotList(BuildContext context) {
    if (_showSlotsLoading) {
      return Padding(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
        child: const LoadingWidget(),
      );
    }

    // null = 아직 fetch 안 됨 / 빈 리스트 = fetch 완료 후 슬롯 없음
    if (widget.slots == null) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 8)),
        child: Text(
          '날짜 정보를 불러오는 중...',
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
        ),
      );
    }
    if (widget.slots!.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 8)),
        child: Text(
          '등록된 날짜가 없습니다',
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey400),
        ),
      );
    }

    final slots = widget.slots!;
    final now = _buildNow;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.calendar_month_outlined,
                size: ResponsiveHelper.iconSize(context, 14),
                color: AppColors.grey600),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Text(
              '날짜별 근무',
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.grey700, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Text(
              '${slots.length}개 날짜',
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 10)),
        ...slots.map((slot) => _buildSlotRow(context, slot, now)),
      ],
    );
  }

  Widget _buildSlotRow(BuildContext context, SlotModel slot, DateTime now) {
    final isPending = slot.visibleFrom != null && slot.visibleFrom!.isAfter(now);
    // 모델 단일 진실 소스 사용 — wd.isClosed(수동마감) + slot.applicationDeadline 모두 포함
    final isEffectivelyClosed = slot.isEffectivelyClosed;
    final isDisabled = isPending || isEffectivelyClosed;

    final hasApplied = _hasAppliedForSlot(slot);

    // 배지 우선순위: 지원완료 > 예약(visibleFrom 미래) > 충족 > 마감 > 모집중
    // isFull을 isEffectivelyClosed보다 먼저 체크: slot.isFull은 isEffectivelyClosed에
    // 포함되지만 '충족'과 '마감'을 구분 표시하기 위해 별도 처리.
    // TO 레벨 isManualClosed는 공고 목록 필터에서 이미 제외되므로 여기서 불필요.
    String statusLabel;
    Color statusBg;
    Color statusFg;
    if (hasApplied) {
      // [12-07 U5] 공용 행동 결과 표 — 예전 글자색 info(밝은 파랑 · 대비 부족)를 다른 카드와 같은 infoDeep 로.
      statusLabel = StatusPresentations.applied.short;
      statusBg = StatusPresentations.applied.bg;
      statusFg = StatusPresentations.applied.fg;
    } else if (isPending) {
      statusLabel = '예약';
      statusBg = AppColors.warningBg;
      statusFg = AppColors.warningDark;
    } else if (slot.isFull) {
      statusLabel = '충족';
      statusBg = AppColors.grey100;
      statusFg = AppColors.grey500;
    } else if (isEffectivelyClosed) {
      statusLabel = '마감';
      statusBg = AppColors.grey100;
      statusFg = AppColors.grey500;
    } else {
      // [R7-P1-2] 모집중은 진행 상태다 — green 은 충족·확정에 남긴다.
      statusLabel = '모집중';
      statusBg = AppColors.brandSurface; // [R6 J36] 모집중 = 진행 → brand(대표 12-04 · 공고 표와 같은 토큰)
      statusFg = AppColors.brand;
    }

    // 업무 힌트 (슬롯 자체 workDetails 사용)
    final workHint = slot.workDetails.isEmpty
        ? null
        : slot.workDetails.length == 1
            ? slot.workDetails.first.workType
            : '${slot.workDetails.first.workType} 외 ${slot.workDetails.length - 1}개';

    final slotDate = slot.date;
    // KST calendar date 기준 표시 — device timezone 무관
    final kstSlotDate = FormatHelper.toKstDate(slotDate);
    final dateLabel = '${kstSlotDate.month}월 ${kstSlotDate.day}일';
    final semanticDesc = isDisabled
        ? '$dateLabel 슬롯, 마감됨'
        : hasApplied
            ? '$dateLabel 슬롯, 지원 완료, 상세 보기'
            : '$dateLabel 슬롯, 지원 가능, 공고 상세 보기';

    return Semantics(
      label: semanticDesc,
      button: !(isDisabled && !hasApplied),
      enabled: !(isDisabled && !hasApplied),
      child: GestureDetector(
      // 마감된 슬롯은 상세 진입 불가 (지원완료 상태는 확인 가능하도록 허용)
      onTap: (isDisabled && !hasApplied) ? null : () => _goToDetailForSlot(slot),
      child: Opacity(
      opacity: (isDisabled && !hasApplied) ? 0.55 : 1.0,
      child: Container(
        margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 10),
          vertical: ResponsiveHelper.spacing(context, 9),
        ),
        decoration: BoxDecoration(
          color: hasApplied
              ? AppColors.infoBg
              : isDisabled
                  ? AppColors.grey50
                  : AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: hasApplied
                ? AppColors.infoLight
                : isDisabled
                    ? AppColors.grey200
                    : AppColors.grey300,
          ),
        ),
        child: Row(
          children: [
            // 날짜 배지
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 7),
                vertical: ResponsiveHelper.spacing(context, 3),
              ),
              decoration: BoxDecoration(
                color: AppColors.shortTermBg,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.shortTermLight),
              ),
              child: Text(
                FormatHelper.formatDateCompact(slot.date),
                style: ResponsiveHelper.tinyStyle(context,
                    color: AppColors.shortTermDark,
                    fontWeight: FontWeight.bold),
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            // 업무 힌트
            Expanded(
              child: workHint != null
                  ? Text(
                      workHint,
                      style: ResponsiveHelper.smallStyle(context,
                          color: AppColors.grey600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : const SizedBox.shrink(),
            ),
            // 인원 현황 — "확정/모집" 또는 "확정/모집 +대기" (예약 슬롯 미표시)
            if (!isPending) ...[
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              // Flexible 필수: Row 내 무한 제약 → overflow: ellipsis 미동작 방지
              Flexible(
                fit: FlexFit.loose,
                child: Builder(builder: (_) {
                  final req = slot.totalRequired;
                  if (req <= 0) return const SizedBox.shrink();
                  final conf = slot.confirmedCount;
                  final pend = slot.pendingCount;
                  final label = pend > 0 ? '$conf/$req +$pend' : '$conf/$req';
                  final color = slot.isFull
                      ? AppColors.grey400
                      : pend > 0
                          ? AppColors.warning
                          : AppColors.grey500;
                  return Text(
                    label,
                    style: ResponsiveHelper.tinyStyle(context, color: color),
                    overflow: TextOverflow.ellipsis,
                  );
                }),
              ),
            ],
            // 상태 칩
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            _statusChip(context, statusLabel, statusBg, statusFg),
            // 지원 버튼 (마감 아닐 때만)
            if (!isDisabled) ...[
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              _slotApplyBtn(context, slot, hasApplied),
            ],
          ],
        ),
      ),
    ), // Opacity
    ), // GestureDetector
    ); // Semantics
  }

  Widget _slotApplyBtn(BuildContext context, SlotModel slot, bool hasApplied) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => _openApplyDialogForSlot(slot),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 10),
          vertical: ResponsiveHelper.spacing(context, 5),
        ),
        decoration: BoxDecoration(
          color: hasApplied
              ? Colors.transparent
              : theme.primaryColor,
          borderRadius: BorderRadius.circular(6),
          border: hasApplied
              ? Border.all(color: AppColors.brand)
              : null,
        ),
        child: Text(
          hasApplied ? '지원관리' : '지원하기',
          style: ResponsiveHelper.tinyStyle(context,
              color: hasApplied ? AppColors.brand : AppColors.textOnDark,
              fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _statusChip(BuildContext context, String label, Color bg, Color fg) =>
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 72),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 6),
            vertical: ResponsiveHelper.spacing(context, 3),
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(label,
              style: ResponsiveHelper.tinyStyle(context,
                  color: fg, fontWeight: FontWeight.bold),
              overflow: TextOverflow.ellipsis,
              maxLines: 1),
        ),
      );

  // ── contract TO 업무 목록 ──────────────────────────────

  Widget _pendingNotice(BuildContext context) => Container(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
        decoration: BoxDecoration(
          color: AppColors.warningBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.warningLight),
        ),
        child: Row(
          children: [
            Icon(Icons.schedule,
                size: ResponsiveHelper.iconSize(context, 16),
                color: AppColors.warningDark),
            SizedBox(width: ResponsiveHelper.spacing(context, 10)),
            Expanded(
              child: Text(
                widget.to.publishAtDisplay != null
                    ? '${widget.to.publishAtDisplay}에 오픈됩니다'
                    : '곧 오픈 예정입니다',
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.warningDark, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );

  Widget _descriptionPreview(BuildContext context) => Container(
        width: double.infinity,
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
        decoration: BoxDecoration(
          color: AppColors.grey50,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.grey200),
        ),
        child: Text(
          widget.to.description!,
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      );

  Widget _buildWorkList(BuildContext context) {
    if (_showLoading) {
      return Padding(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
        child: const LoadingWidget(),
      );
    }
    if (_workDetails.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(
            vertical: ResponsiveHelper.spacing(context, 8)),
        child: Text('업무 목록을 불러오는 중...',
            style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500)),
      );
    }

    final dups = _workDetails
        .map((w) => w.workType)
        .fold<Map<String, int>>({}, (m, t) {
          m[t] = (m[t] ?? 0) + 1;
          return m;
        })
        .entries
        .where((e) => e.value > 1)
        .map((e) => e.key)
        .toSet();

    return Column(
      children: _workDetails
          .map((work) => _WorkItem(
                work: work,
                application: _appForWork(work),
                to: widget.to,
                showTimeLabel: dups.contains(work.workType),
              ))
          .toList(),
    );
  }

  // ── 공통 소위젯 ───────────────────────────────────────

  Widget _typeBadge(BuildContext context) {
    final long = widget.to.isLongTerm;
    return _pill(
      context,
      long ? '장기' : '단기',
      long ? AppColors.longTermBg : AppColors.shortTermBg,
      long ? AppColors.longTermDark : AppColors.shortTermDark,
      border: long ? AppColors.longTermLight : AppColors.shortTermLight,
    );
  }

  Widget _pill(
    BuildContext context,
    String label,
    Color bg,
    Color text, {
    Color? border,
  }) =>
      Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 7),
          vertical: ResponsiveHelper.spacing(context, 3),
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
          border: border != null ? Border.all(color: border) : null,
        ),
        child: Text(
          label,
          style: ResponsiveHelper.tinyStyle(context,
              color: text, fontWeight: FontWeight.bold),
        ),
      );

  Widget _divider(BuildContext context) => Padding(
        padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 7)),
        child: Container(width: 1, height: 11, color: AppColors.grey200),
      );

  Widget _actionBtn(
    BuildContext context, {
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    bool primary = true,
    bool expand = false,
  }) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 14),
          vertical: ResponsiveHelper.spacing(context, 8),
        ),
        decoration: BoxDecoration(
          color: primary ? theme.primaryColor : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: primary ? null : Border.all(color: AppColors.grey300),
        ),
        child: Row(
          // [DU450] 전체 폭(expand)일 때만 가운데 정렬 — 기본(false)은 예전과 같다.
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: expand ? MainAxisAlignment.center : MainAxisAlignment.start,
          children: [
            Icon(icon,
                size: ResponsiveHelper.iconSize(context, 13),
                color: primary ? AppColors.textOnDark : AppColors.grey700),
            SizedBox(width: ResponsiveHelper.spacing(context, 5)),
            Text(
              label,
              style: ResponsiveHelper.smallStyle(context,
                  color: primary ? AppColors.textOnDark : AppColors.grey700,
                  fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loadingBtn(BuildContext context, ThemeData theme) => Container(
        height: ResponsiveHelper.spacing(context, 34),
        width: ResponsiveHelper.spacing(context, 84),
        decoration: BoxDecoration(
          color: theme.primaryColor,
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Center(
          child: SizedBox(
            width: 16, height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.textOnDark),
          ),
        ),
      );
}
