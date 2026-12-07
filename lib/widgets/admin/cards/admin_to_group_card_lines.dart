part of 'admin_to_group_card.dart';

// 공고 그룹 카드 — 날짜 칩·당일 패널 · 접힌 요약 줄(제목·언제·업무·인원) · 행동 줄 · 지원 현황 열기 · 상태 배지.
extension _GroupCardLines on _TOGroupCardState {
  /// 날짜 칩 + 당일 패널 (링/통계는 카드 헤더로 이동됨)
  Widget _buildMultiSlotLayout(
      BuildContext context, ThemeData theme, List<TOItem> filteredTOs) {
    final selected = _selectedChipDate == null
        ? null
        : filteredTOs.cast<TOItem?>().firstWhere(
            (ti) =>
                ti!.slot?.date != null &&
                // [DECIDE1 DR-4] 칩 선택 = KST 날짜 키 비교(양쪽 모두 slot.date · 기기 시간대 무관).
                Kst.dayKey(ti.slot!.date) == Kst.dayKey(_selectedChipDate!),
            orElse: () => null,
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 날짜별 현황 헤더
        Row(
          children: [
            Icon(Icons.calendar_month, size: 13, color: AppColors.grey600),
            const SizedBox(width: 4),
            Text(
              '날짜별 현황',
              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        // 가로 스크롤 날짜 칩
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filteredTOs.map((ti) {
              final isSelected = ti.slot?.date != null &&
                  _selectedChipDate != null &&
                  Kst.dayKey(ti.slot!.date) == Kst.dayKey(_selectedChipDate!);
              return _buildDateChip(context, theme, ti, isSelected);
            }).toList(),
          ),
        ),
        // 선택 날짜 슬롯 패널
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: selected == null
              ? const SizedBox.shrink()
              : _buildDayPanel(context, theme, selected),
        ),
      ],
    );
  }

  /// 날짜 칩 하나 (상태 탭 + 날짜 + 미니바 + 인원)
  Widget _buildDateChip(
      BuildContext context, ThemeData theme, TOItem ti, bool isSelected) {
    final slotDate = ti.slot?.date;
    final stats = ti.resolveStats();
    final statusColor = _chipStatusColor(theme, ti);

    return GestureDetector(
      onTap: () => _onChipTap(ti),
      child: Container(
        width: 62,
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(
          color: isSelected ? statusColor.withValues(alpha: 0.08) : AppColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? statusColor : AppColors.grey200,
            width: isSelected ? 1.5 : 1.0,
          ),
        ),
        child: Stack(
          children: [
            // 상단 상태 색상 탭
            Positioned(
              top: 0,
              left: 6,
              right: 6,
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  color: statusColor,
                  borderRadius:
                      const BorderRadius.vertical(bottom: Radius.circular(2)),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 11, 6, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (slotDate != null) ...[
                    Text(
                      _weekdayLabel(slotDate),
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.grey500, height: 1.2),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      // [R7-P1-2 DEVICE.1] 공고 요약은 이미 KST 로 그린다
                      //   (`FormatHelper.formatDateShort`). 여기만 기기 성분을
                      //   직접 읽어 UTC 기기에서 `9/26~9/28` 요약 아래
                      //   `9/25 9/26 9/27` 칩이 섰다. 같은 카드가 두 달력을
                      //   말하고 있었다.
                      FormatHelper.formatDateShort(slotDate),
                      style: ResponsiveHelper.smallStyle(context)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ] else
                    Text('?', style: ResponsiveHelper.smallStyle(context)),
                  const SizedBox(height: 5),
                  _buildChipMiniBar(stats.confirmed, stats.pending, stats.required),
                  const SizedBox(height: 4),
                  Text(
                    '${stats.confirmed}/${stats.required}',
                    style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.grey600,
                        fontWeight: FontWeight.w600,
                        height: 1.2),
                  ),
                  if (stats.pending > 0)
                    Container(
                      margin: const EdgeInsets.only(top: 3),
                      padding:
                          const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '+${stats.pending}대기',
                        style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.warning,
                            fontWeight: FontWeight.w800,
                            height: 1.2),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 확정(녹)/대기(앰버)/미충원(회) 3-레이어 수평 미니 바
  Widget _buildChipMiniBar(int confirmed, int pending, int required) {
    if (required <= 0) return const SizedBox(height: 3, width: 50);
    final confirmedF = (confirmed / required).clamp(0.0, 1.0);
    final pendingF = ((confirmed + pending) / required).clamp(0.0, 1.0);
    const w = 50.0;
    return SizedBox(
      height: 3,
      width: w,
      child: Stack(
        children: [
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: AppColors.grey200,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          if (pendingF > 0)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: w * pendingF,
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.warning,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          if (confirmedF > 0)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: w * confirmedF,
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.success,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 선택된 날짜의 슬롯 상세 패널
  Widget _buildDayPanel(BuildContext context, ThemeData theme, TOItem toItem) {
    final itemKey = toItem.slot?.id ?? toItem.to.id;
    final isLoading = widget.loadingTOs.contains(itemKey) ||
        _statsRetryingKeys.contains(itemKey);
    final workDetails = toItem.workDetails;

    // 공고 카드 → 회색 테두리 패널 → 흰 테두리 업무 행으로 카드가 3단 겹쳤다(시안: 카드 속 카드 억제).
    //   선택 날짜는 위 칩의 선택 표시가 말하므로 패널의 면·테두리를 걷고 업무 행 카드와 명단 버튼만 남긴다. 내용·순서·동작 그대로.
    return Container(
      margin: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 업무 상세 목록
          if (isLoading)
            const Padding(
              padding: EdgeInsets.all(20),
              child: LoadingWidget(message: '불러오는 중...'),
            )
          else if (workDetails.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
              child: Text(
                toItem.needsWorkDetailLoad ? '데이터 불러오는 중...' : '업무 상세 없음',
                style:
                    ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: workDetails.map((work) {
                  // [R7-PRE0] canonical(wdId) 로 먼저 찾고 composite 로 폴백한다.
                  //   work.id 만 보면 wdId 로 집계된 통계를 놓쳐 확정자가
                  //   있는 근무가 `확정 0`으로 보인다.
                  final stats = work.lookupByIdentity(toItem.workDetailStats);
                  return WorkDetailRow(
                    work: work,
                    confirmedCount: stats?['confirmed'] ?? 0,
                    pendingCount: stats?['pending'] ?? 0,
                    toItem: toItem,
                    firestoreService: widget.firestoreService,
                    onChanged: widget.onChanged,
                    onLocalStatsChanged: () => setState(() {}),
                    onAffectedTOsChanged: widget.onAffectedTOsChanged,
                    // [POSTING-V2-01B] 이 슬롯의 통계 조회 실패 여부
                    // [R7-P1-2 DEVICE.1A] 미로드(null)도 0으로 말하지 않는다.
                    // [DATE-SCOPE] 요약과 **같은 판정**을 쓴다. `hasLoadedStats`
                    //   는 이 목적으로 만들어졌는데 아무도 읽지 않아, 요약이
                    //   카운터로 `충원 1` 이라고 말하는 동안 이 행은 집계의
                    //   거짓 0 으로 `확정 0 · 미충원 1` 이라고 말했다.
                    statsFailed: toItem.workDetailStatsFailed ||
                        !toItem.hasLoadedStats ||
                        stats == null,
                    onRetryStats: () => _retryWorkDetailStats(toItem),
                    mode: _presentationMode,
                  );
                }).toList(),
              ),
            ),
          // 명단 보기 버튼 — _panelBottomKey: 칩 탭 시 이 위젯이 화면에 보이도록 스크롤
          const Divider(height: 1, color: AppColors.grey200),
          InkWell(
            key: _panelBottomKey,
            onTap: () => _showSlotRoster(context, toItem),
            borderRadius:
                const BorderRadius.vertical(bottom: Radius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.people_outline, size: 15, color: theme.primaryColor),
                  const SizedBox(width: 6),
                  Text(
                    '당일 명단 전체 보기',
                    style: ResponsiveHelper.smallStyle(context,
                            color: theme.primaryColor)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 날짜 칩 탭 핸들러
  void _onChipTap(TOItem toItem) {
    final slotDate = toItem.slot?.date;
    if (slotDate == null) return;

    final alreadySelected = _selectedChipDate != null &&
        Kst.dayKey(_selectedChipDate!) == Kst.dayKey(slotDate); // [DECIDE1 DR-4]

    setState(() => _selectedChipDate = alreadySelected ? null : slotDate);

    if (alreadySelected) {
      // 칩 해제 → 부모에 비활성화 신호
      widget.onGroupDeactivated?.call();
    } else {
      // 아코디언: 이 카드가 활성화됨을 부모에 알림
      widget.onGroupActivated?.call(widget.groupItem.id);
      // 업무 상세 미로드 시 로드 트리거
      final itemKey = toItem.slot?.id ?? toItem.to.id;
      if (toItem.needsWorkDetailLoad &&
          !widget.loadingTOs.contains(itemKey) &&
          !widget.expandedTOs.contains(itemKey)) {
        widget.onToggleTOExpand(itemKey);
      }
      // 마지막 카드일 때만 패널 하단이 보이도록 스크롤
      if (widget.isLastCard) {
        _scrollTimer?.cancel();
        _scrollTimer = Timer(const Duration(milliseconds: 280), () {
          if (!mounted) return;
          final ctx = _panelBottomKey.currentContext;
          if (ctx == null) return;
          // ignore: use_build_context_synchronously
          Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
        });
      }
    }
  }

  /// 당일 명단 다이얼로그 — DayApplicantsDialog를 해당 공고로 필터링해 표시
  Future<void> _showSlotRoster(BuildContext context, TOItem toItem) async {
    final date = toItem.slot?.date ?? _selectedChipDate;
    if (date == null || !mounted) return;
    final masterTO = widget.groupItem.masterTO;

    // DayApplicantsDialog 계약/신분증 기능을 위해 사업장 정보 로드
    // [R6 J14] 실패는 빈 목록으로 접지 않고 다이얼로그에 그대로 넘긴다 — 다이얼로그가 실패를 받아(onError) 받는 중
    //   잠금을 풀고, 사업장 문서가 필요한 행동에서 '사업장 정보를 불러올 수 없습니다'로 말한다(명단 본문은 그대로).
    // [PERF-P8] 예전에는 사업장 문서(서버 읽기)를 받은 **뒤에** 다이얼로그를 열었다 — 로딩 표시도 없어
    //   카드를 눌러도 한동안 반응이 없었다. 이제 바로 열고, 명단은 그동안 읽기 시작한다.
    //   사업장 문서가 필요한 행동은 다이얼로그가 이 future 가 끝날 때까지 잠근다.
    final bizFuture = widget.firestoreService
        .getBusinessByIdOrThrow(masterTO.businessId)
        .then<List<BusinessModel>>((b) => b != null ? [b] : const []);
    // 다이얼로그를 열지 못하고 돌아가도(아래 mounted) 처리되지 않은 오류로 새지 않게 — 다이얼로그의 onError 는 그대로 받는다.
    bizFuture.ignore();
    if (!mounted) return;

    final hasChanges = await AdminScopedDialogs.openDayApplicants(
      this.context,
      date: date,
      targetBusinessId: masterTO.businessId,
      businessIds: [masterTO.businessId],
      businessesFuture: bizFuture,
      filterToId: masterTO.id,
    );
    if (hasChanges == true && mounted) {
      widget.onChanged();
      // [POSTING-V2-02B.2] 확정·거절·초대·좌석 반납은 Home 인력 현황에 영향을 준다
      WorkforceController.notifyDataChanged(
        origin: AdminMutationOrigin.jobs,
      );
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // [POSTING-V2-03R.1] collapsed 정보 구조
  //
  // 카드가 답해야 하는 순서: 언제 → 어떤 일/어디 → 인원 → 모집 상태 → 다음 행동.
  // 모든 요약은 **priority date의 실제 데이터**에서 나온다. 값을 하나로 확정할
  // 수 없으면 대표값을 지어내지 않고 "N개"라고 말하거나 생략한다 —
  // 첫 workDetail을 대표로 쓰면 나머지가 없는 것처럼 보인다.
  // ═══════════════════════════════════════════════════════════════

  /// 요약의 재료가 되는 workDetails. priority date 기준이다.
  List<WorkDetailData> _collapsedWorkDetails(TOModel masterTO) {
    final calSlot = widget.calendarSlot;
    if (calSlot != null) {
      final slotDetails = calSlot.slot?.workDetails ?? const <WorkDetailData>[];
      if (slotDetails.isNotEmpty) return slotDetails;
      return calSlot.workDetails.isNotEmpty
          ? calSlot.workDetails
          : masterTO.workDetails;
    }
    if (masterTO.isLongTerm) return masterTO.workDetails;

    // FLEX — priority date의 슬롯. 그 슬롯을 못 찾으면 다른 날짜의 업무를
    //   이 날짜의 것처럼 보여주지 않는다.
    final slot = widget.groupItem.operationalSlot;
    if (slot == null) return const [];
    final slotDetails = slot.slot?.workDetails ?? const <WorkDetailData>[];
    return slotDetails.isNotEmpty ? slotDetails : slot.workDetails;
  }

  /// collapsed 날짜 문구. 모르면 null.
  String? _collapsedDateText(TOModel masterTO) {
    // 캘린더 모드는 이미 날짜가 선택된 문맥이다.
    final calSlot = widget.calendarSlot;
    if (calSlot != null) {
      final date = calSlot.slot?.date;
      return date == null ? null : FormatHelper.formatDate(date);
    }
    if (masterTO.isLongTerm) {
      final start = masterTO.rangeStart;
      // rangeStart가 없으면 createdAt으로 대체하지 않는다 — 등록일은 근무일이 아니다.
      if (start == null) return null;
      return FormatHelper.formatWorkPeriod(
        startDate: start,
        endDate: masterTO.rangeEnd,
        isLongTerm: true,
        workDays: masterTO.workDays.isEmpty ? null : masterTO.workDays,
      );
    }
    // FLEX — controller가 정렬에 쓴 그 날짜를 그대로 쓴다.
    final date = widget.groupItem.operationalDate;
    return date == null ? null : FormatHelper.formatDate(date);
  }

  /// collapsed 시간 문구. 하나로 확정되지 않으면 개수로 말한다.
  String? _collapsedTimeText(TOModel masterTO) =>
      collapsedTimeSummary(_collapsedWorkDetails(masterTO));

  /// collapsed 업무 문구. 여러 업무를 하나로 대표하지 않는다.
  String? _collapsedWorkText(TOModel masterTO) =>
      collapsedWorkSummary(_collapsedWorkDetails(masterTO));

  /// FLEX 남은 운영 날짜 수. 종료된 날짜는 세지 않는다.
  String? _collapsedRemainingText(TOModel masterTO, DateTime now) {
    if (masterTO.isLongTerm) {
      final label = masterTO.contractPeriodLabel;
      return label.isEmpty ? null : '계약 $label';
    }
    if (widget.calendarSlot != null) return null;
    // 슬롯을 못 읽었으면 개수를 주장하지 않는다.
    if (!widget.groupItem.isGroupDetailLoaded) return null;
    final open = widget.groupItem.openSlotCount(now);
    return open <= 0 ? null : '남은 $open일';
  }

  /// [R7-P1-2][3] 공고 제목 — 카드의 1순위. **어떤 경우에도 생략하지 않는다.**
  ///
  /// canonical posting identity는 `displayGroupTitle`(= groupTitle ?? title)이다.
  /// 그것이 비어 있을 때만 masterTO.title로 내려가고, 그마저 비면 침묵하지 않고
  /// `제목 없는 공고`라고 말한다 — 빈 줄은 "제목이 없다"가 아니라 "카드가
  /// 무엇인지 모르겠다"로 읽힌다.
  ///
  /// 업무명과 같아도 지우지 않는다. 같은 말이 두 번 나오는 비용보다,
  /// 목록에서 공고를 못 알아보는 비용이 크다.
  Widget _buildTitleLine(
    BuildContext context, {
    required TOModel masterTO,
  }) {
    var name = widget.groupItem.groupName.trim();
    if (name.isEmpty) name = masterTO.title.trim();
    final known = name.isNotEmpty;
    return Text(
      known ? name : '제목 없는 공고',
      style: ResponsiveHelper.subtitleStyle(
        context,
        color: known ? AppColors.textPrimary : AppColors.grey500,
        fontWeight: FontWeight.w700,
      ).copyWith(height: 1.25),
      // 2줄 말줄임을 풀었다 — 320@2.0 에서 긴 제목의 끝 문구
      //   (예: `안전화 지참 필수`)가 `…` 로 잘려 공고를 식별할 수 없었다. 제목은 카드의 1순위
      //   identity 다(위 주석). 글자를 줄이지 않고 줄바꿈으로 전문을 보인다.
    );
  }

  /// [4] 언제 · 어디 — strong secondary.
  ///
  /// [R7-P1-2] 상태 배지는 1행으로 올라갔고, 사업장명이 여기 tertiary로 내려왔다.
  Widget _buildWhenLine(
    BuildContext context, {
    required TOModel masterTO,
  }) {
    final date = _collapsedWhenText(masterTO);
    final String label;
    final bool known = date != null;
    if (!known) {
      // ERROR != UNKNOWN — 조회 실패를 '미정'으로 덮지 않는다.
      // LOADING != UNSET — 일정을 다시 읽는 동안(재시도·펼침)은
      //   controller 가 실패 표시를 먼저 지운다. 그 사이 '근무일 미정'(정해지지 않음)이라고 말하지 않고
      //   진행 중임을 말한다. 표시 연결만이다 — controller 의 오류 수명은 바꾸지 않는다.
      label = widget.hasGroupDetailError
          ? '근무일 확인 필요'
          : (widget.isGroupLoading ? '근무일 확인 중' : '근무일 미정');
    } else {
      label = date;
    }
    final biz = widget.groupItem.businessName.trim();
    return _richWithPlainLabel(
      // [SCALE-BALANCE.34] RichText 는 사용자 글자 배율을 받지 않아 확대에서 이 줄만 작게 남았다 —
      //   Text.rich 로 배율을 따르고, 1줄 말줄임 대신 줄바꿈(부족·대기 숫자가 잘리지 않게).
      TextSpan(
        style: ResponsiveHelper.bodyStyle(
          context,
          color: known ? AppColors.textPrimary : AppColors.grey500,
        ).copyWith(fontWeight: FontWeight.w600, height: 1.25),
        children: [
          // [SCALE-BALANCE.34] 줄을 바꾸면 '[합|성] E7' 처럼 이름 안에서 끊겼다 — 낱말 단위로만.
          TextSpan(text: TextLayout.keepWords(label)),
          if (biz.isNotEmpty)
            TextSpan(
              text: '  ·  ${TextLayout.identity(biz)}',
              style: ResponsiveHelper.bodyStyle(context,
                  color: AppColors.grey600),
            ),
        ],
      ),
    );
  }

  /// [R7-P1-2] collapsed 날짜·시간 문구.
  ///
  /// FLEX 다중 날짜에서는 날짜 하나를 공고 정체성처럼 보이게 하지 않는다 —
  /// 실제로 여러 날 운영되는 공고인데 `9/24`만 크게 보이면 그 날짜만의
  /// 공고로 읽힌다. 날짜 범위를 알 수 있으면 `9/24~9/26`으로 말하고,
  /// 그때는 시간을 붙이지 않는다(그 시간은 한 날짜의 것이다).
  /// 상세를 아직 못 읽었으면 범위를 **주장하지 않고** 운영 날짜만 쓴다.
  String? _collapsedWhenText(TOModel masterTO) {
    final range = _collapsedDateRangeText(masterTO);
    if (range != null) return range;
    final date = _collapsedDateText(masterTO);
    if (date == null) return null;
    final time = _collapsedTimeText(masterTO);
    return time == null ? date : '$date · $time';
  }

  /// FLEX 다중 날짜 범위. 하나로 확정되거나 알 수 없으면 null.
  String? _collapsedDateRangeText(TOModel masterTO) {
    if (widget.calendarSlot != null) return null; // 날짜가 이미 선택된 문맥
    if (masterTO.isLongTerm) return null; // 계약기간은 _collapsedDateText가 말한다
    if (!widget.groupItem.isGroupDetailLoaded) return null;
    final dates = <DateTime>{};
    for (final item in widget.groupItem.groupTOs) {
      final d = item.slot?.date;
      if (d != null) dates.add(FormatHelper.toKstDate(d));
    }
    if (dates.length < 2) return null;
    final sorted = dates.toList()..sort();
    return '${FormatHelper.formatDateShort(sorted.first)}'
        '~${FormatHelper.formatDateShort(sorted.last)}';
  }

  /// [5] 어떤 일 · 얼마나 남았나.
  Widget _buildWorkLine(
    BuildContext context, {
    required TOModel masterTO,
    required DateTime now,
  }) {
    final parts = <String>[];
    final work = _collapsedWorkText(masterTO);
    if (work != null) parts.add(work);
    final remaining = _collapsedRemainingText(masterTO, now);
    if (remaining != null) parts.add(remaining);
    if (parts.isEmpty) return const SizedBox.shrink();
    // 한 줄 말줄임을 풀었다 — 긴 업무명 뒤의 '남은 N일'·'계약 기간'이 '…' 로 사라졌다(감사229).
    //   업무명은 낱말 사이·구분점 뒤에서만 줄을 바꾸고([TextLayout.phrases]), 남은 기간은 공백을 줄바꿈 없는
    //   공백으로 두어 한 덩어리로 읽힌다('남은 / 1일' 로 갈리지 않게). 계산·순서·색·화면 읽기 원문은 그대로다.
    if (remaining != null) {
      parts[parts.length - 1] = remaining.replaceAll(' ', String.fromCharCode(0xA0)); // NBSP
    }
    return _richWithPlainLabel(TextSpan(
      text: TextLayout.phrases(parts.join(' · ')),
      style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey700),
    ));
  }

  /// [7] 인원 — 세 variant 공통 언어.
  ///
  /// `확정`과 `대기`를 합치지 않는다. 지원은 관심이고 확정은 약속이라,
  /// 둘을 더한 숫자는 채워지지 않은 자리를 채워진 것처럼 보이게 한다.
  /// `미충원`(required-confirmed-pending)은 여기서 쓰지 않는다 — 그 정의를
  /// 이번 IA에서 확대하지 않기 위해 원천 상태 셋만 말한다.
  ///
  /// [R7-P1-PRODUCT §9] `부족`을 직접 말한다.
  ///
  ///   `확정 2 / 필요 9 · 대기 1`은 관리자에게 9−2를 시킨다. R7의 방향은
  ///   shortage를 운영 진입점으로 삼는 것이므로, 세어야 알 수 있는 것을
  ///   세어서 보여 준다.
  ///
  ///   `미충원`과 다른 수다. 미충원은 `required−confirmed−pending`이라
  ///   지원자를 채워진 자리로 쳤고, 그래서 이 카드에서 쫓아냈다(07-d).
  ///   `부족`은 대기를 빼지 않는다 — staffingShortageOf와 같은 뜻이다.
  ///
  ///   정원을 모르면(필요 미설정) 부족도 주장하지 않는다. 다 찼으면
  ///   `부족 0`을 덧붙이지 않는다 — 확정이 이미 green으로 그 사실을 말한다.
  Widget _buildStaffingLine(
    BuildContext context, {
    required int confirmed,
    required int required,
    required int pending,
    required int shortage,
    required bool isFull,
    required bool requiredKnown,
  }) {
    // CF syncTOStats 교정 전 낙관적 increment가 음수로 보이는 순간 방어
    final safeConfirmed = confirmed < 0 ? 0 : confirmed;
    final base = ResponsiveHelper.bodyStyle(context, color: AppColors.grey700);
    // [ADMIN-DOC-REVIEW-UX] `부족`은 지금 처리 가능한 미완료다(§14). 마감된
    //   업무·슬롯은 [shortage] 계산(TOItem.persistedOpenShortage)이 이미 뺀다 —
    //   날짜 창과 같은 저장 상태 기준이다. `충원 / 필요` 는 사실이라 그대로.
    final showShortage = required > 0 && !isFull && shortage > 0;
    return _richWithPlainLabel(
      // [SCALE-BALANCE.34] RichText 는 사용자 글자 배율을 받지 않아 확대에서 이 줄만 작게 남았다 —
      //   Text.rich 로 배율을 따르고, 1줄 말줄임 대신 줄바꿈(부족·대기 숫자가 잘리지 않게).
      TextSpan(style: base, children: [
        TextSpan(
          // [R7-P1-2 DEVICE.1C] 이 숫자는 **지금 자리를 채우고 있는 사람 수**다.
          //
          //   `확정`이라고 부르면 사람의 상태(지원=관심, 확정=약속)와 같은
          //   말이 된다. 계약이 끝난 사람도 확정됐던 것은 사실이라, 같은
          //   단어로 두 가지를 말하면 `확정 0`이 과거를 부정하는 것처럼
          //   읽힌다. 운영 집계는 `충원`으로 부른다 — 사람의 `확정`은
          //   그대로 둔다.
          text: TextLayout.keepWords('충원 $safeConfirmed'),
          style: base.copyWith(
            fontWeight: FontWeight.bold,
            color: isFull ? AppColors.successDark : AppColors.textPrimary,
          ),
        ),
        TextSpan(
          // [COLLAPSED-EXPANDED] 모르는 것을  으로 적지 않는다.
          //    은 운영 사실(정원을 안 정했다)이고,  은
          //   우리가 못 읽은 것이다 — 관리자의 다음 행동이 다르다.
          // [UI-BALANCE.38] 덩어리 안에서 끊지 않는다('대|기 0' 재발 방지 — .34 Text.rich 전환 때 빠졌다).
          text: TextLayout.keepWords(!requiredKnown
              ? ' / 필요 확인 불가'
              : (required == 0 ? ' / 필요 미설정' : ' / 필요 $required')),
        ),
        if (showShortage) ...[
          const TextSpan(text: '  ·  '),
          TextSpan(
            // [§14] 부족은 지금 처리 가능한 미완료 — orange. red는 실패에 남긴다.
            text: TextLayout.keepWords('부족 $shortage'),
            style: base.copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.warningDark,
            ),
          ),
        ],
        const TextSpan(text: '  ·  '),
        TextSpan(
          text: TextLayout.keepWords('대기 $pending'),
          style: base.copyWith(
            // 0은 중립이지만 읽어야 하는 집계다 — grey500(#9E9E9E, 흰 2.68) → DU 3순위 글자
            //   textTertiary(#686C77, 흰 5.25). `/ 필요`(grey700 6.19)보다 한 단계 옅어 0의 조용한 위계는 그대로다.
            color: pending > 0 ? AppColors.warningDark : AppColors.textTertiary,
          ),
        ),
      ]),
    );
  }

  /// [8] 액션 바 — collapsed에서 발견 가능한 유일한 운영 CTA.
  ///
  /// 역할 분담: 카드 본체 tap = 더 보기 / `지원 현황` = 지원자 처리 / `⋮` = 관리.
  /// 이 바는 헤더 InkWell 바깥에 있어 CTA가 펼침과 함께 걸리지 않는다.
  Widget _buildActionBar(BuildContext context) {
    final target = _applicantTarget();
    return Container(
      // [POSTING-V2-03S.1] 카드 안의 separator는 한 tone만 쓴다.
      //   아래 expanded divider와 같은 grey200 — 이유 없이 두 회색이 섞여 있었다.
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.grey200)),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              // target이 없으면 어디로 갈지 확정할 수 없다 — 임의의 업무/날짜로
              //   들어가는 대신 기존 펼침 선택 흐름으로 넘긴다.
              onTap: target == null
                  ? widget.onToggleExpand
                  : () => _openApplicants(context, target),
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(widget.isExpanded ? 0 : 16),
              ),
              // 터치 최소 48 — 360@1.0 에서 35.2 높이였다.
              //   배율(ResponsiveHelper)로 줄이지 않는 고정 하한이다. 글자가 커지면 그대로 늘어난다.
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                padding: ResponsiveHelper.symmetricPadding(context,
                    horizontal: 12, vertical: 9),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.people_outline,
                        size: ResponsiveHelper.iconSize(context, 15),
                        color: Theme.of(context).primaryColor),
                    SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                    Flexible(
                      child: Text(
                        // [R7-P1-7 §15] 여는 화면의 이름과 같게 한다.
                        '지원·근무 현황',
                        style: ResponsiveHelper.smallStyle(context,
                                color: Theme.of(context).primaryColor)
                            .copyWith(fontWeight: FontWeight.w600),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              ),
            ),
          ),
          InkWell(
            onTap: widget.onToggleExpand,
            borderRadius: BorderRadius.only(
              bottomRight: Radius.circular(widget.isExpanded ? 0 : 16),
            ),
            // 펼침 화살표 터치 최소 48×48 — 320/360 에서
            //   40.8×32.3 / 43.2×34.2 였다(padding·icon 이 배율로 함께 줄었다). 그림 크기는 그대로다.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Padding(
                padding: ResponsiveHelper.symmetricPadding(context,
                    horizontal: 14, vertical: 9),
                child: Icon(
                  widget.isExpanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: ResponsiveHelper.iconSize(context, 20),
                  color: AppColors.grey400,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// `지원 현황`이 열 대상. 하나로 확정할 수 없으면 null.
  _ApplicantTarget? _applicantTarget() {
    final calSlot = widget.calendarSlot;
    if (calSlot != null) {
      return calSlot.slot?.date == null ? null : _ApplicantTarget.slot(calSlot);
    }

    if (!widget.groupItem.masterTO.isLongTerm) {
      // FLEX — 카드에 보이는 그 날짜의 명단으로 간다.
      //
      // [DATE-SCOPE] 카드가 `10/12~10/13` 처럼 **기간**으로 말하는 중이면
      //   "보이는 그 날짜" 라는 것이 없다. R7-P1-2 가 이미
      //   "다중 날짜에서 날짜 하나를 공고 정체성처럼 보이게 하지 않는다" 로
      //   정했고(`_collapsedDateRangeText`), 같은 술어를 여기서도 쓴다.
      //   기간 합계(`충원 1 / 필요 4`) 아래의 버튼이 말없이 하루(10/13)만
      //   열면, 관리자는 다른 날짜(10/12)에 있는 확정자를 못 보고 `확정 0`
      //   을 본다. 확정할 수 없으면 CONTRACT 다업무와 똑같이 **펼침
      //   (날짜별 현황)** 으로 넘긴다 — 임의 날짜로 들어가지 않는다.
      if (_collapsedDateRangeText(widget.groupItem.masterTO) != null) {
        return null;
      }
      final slot = widget.groupItem.operationalSlot;
      return slot == null ? null : _ApplicantTarget.slot(slot);
    }

    // CONTRACT — 날짜 명단이라는 개념이 없다. 업무가 하나뿐일 때만 확정된다.
    final details = _collapsedWorkDetails(widget.groupItem.masterTO);
    if (details.length != 1) return null;
    return _ApplicantTarget.work(_getSingleTOItem(), details.first);
  }

  /// [R7-P1-CORR] 같은 대상의 명단은 하나만 뜬다. 빠른 연속 탭에서 명단
  ///   다이얼로그가 두 겹 쌓이면, 아래 겹은 위에서 처리한 확정·거절을 모른 채
  ///   낡은 목록을 들고 있다 — 거기서 누른 확정은 이미 찬 자리를 다시 채운다.
  Future<void> _openApplicants(
          BuildContext context, _ApplicantTarget target) =>
      ActionGuard.runVoid(
        ActionGuard.keyOf('applicants', [
          widget.groupItem.masterTO.id,
          target.slot?.slot?.id,
          target.work?.id,
        ]),
        () => _openApplicantsInner(context, target),
      );

  Future<void> _openApplicantsInner(
      BuildContext context, _ApplicantTarget target) async {
    final slot = target.slot;
    if (slot != null) {
      // 기존 canonical 경로 — 날짜 명단(DayApplicantsDialog)
      await _showSlotRoster(context, slot);
      return;
    }
    final item = target.toItem!;
    final work = target.work!;
    final result = await showDialog<WorkApplicantsDialogResult>(
      context: context,
      builder: (_) => WorkApplicantsDialog(
        toItem: item,
        work: work,
        onChanged: widget.onChanged,
        // [POSTING-V2-02G.1] 권한은 이 공고가 속한 사업장 기준 — 다이얼로그가 공용 check(to.businessId)로 판정한다
        //   ([DECIDE1 PM-2] snapshot 주입 제거).
      ),
    );
    if (result != null && result.hasChanges && mounted) {
      setState(() {});
      widget.onChanged();
      // [ISG2-REFRESH] Home 은 `confirmed` 로 말한다 — 초대만 바뀐 경우는
      //   Home 의 진실이 그대로이므로 full refresh 를 깨우지 않는다.
      if (result.homeRelevant) {
        WorkforceController.notifyDataChanged(origin: AdminMutationOrigin.jobs);
      }
      if (result.affectedTOIds.isNotEmpty) {
        widget.onAffectedTOsChanged?.call(result.affectedTOIds);
      }
    }
  }

  /// 그룹 카드 상태 배지
  ///
  /// allClosed 계산 책임은 호출자에 있음:
  ///   - 슬롯 미로드: groupItem.isClosed (TOGroupItem getter — isManualClosed 포함)
  ///   - 슬롯 로드됨: CloseStateUtils.isToItemClosed 전체 판단
  /// 상태 분류 자체는 SlotStatusUtil.groupStatus에 위임.
  Widget _buildStatusBadge(BuildContext context, {
    required bool allClosed,
    required List<TOItem> targetTOs,
  }) {
    final status = SlotStatusUtil.groupStatus(
      allClosed: allClosed,
      masterTO: widget.groupItem.masterTO,
      targetTOs: targetTOs,
    );
    final scheduledAt = SlotStatusUtil.groupScheduledAt(
      masterTO: widget.groupItem.masterTO,
      targetTOs: targetTOs,
    );

    // [4I.1] closed 상태일 때 종료 원인에 따라 contextual 레이블 전달
    //   FULL       → '모집 완료' (인원 충족, 관리자 종료 아님)
    //   isManualClosed → '종료'  (관리자 직접 종료)
    //   TIME_EXPIRED   → '지원 마감' (applicationDeadline/근무시간 경과)
    //   POSTING_EXPIRED→ '공고 만료' (게시기간 경과)
    //   기타(legacy)   → null → '마감' fallback
    // [POSTING-V2-03S.1] FULL은 라벨뿐 아니라 색·아이콘도 달라야 하므로
    //   recruitmentComplete로 함께 넘긴다.
    final isRecruitmentComplete =
        status == SlotDisplayStatus.closed && widget.groupItem.isFull;
    String? closedLabel;
    if (status == SlotDisplayStatus.closed) {
      final to = widget.groupItem.masterTO;
      if (widget.groupItem.isFull) {
        closedLabel = SlotStatusBadge.recruitmentCompleteLabel;
      } else if (to.isManualClosed) {
        closedLabel = '종료';
      } else if (widget.groupItem.closedReasonCode == 'TIME_EXPIRED') {
        closedLabel = '지원 마감';
      } else if (widget.groupItem.closedReasonCode == 'POSTING_EXPIRED') {
        closedLabel = '공고 만료';
      }
    }

    return SlotStatusBadge(
      status: status,
      scheduledAt: scheduledAt,
      closedLabel: closedLabel,
      recruitmentComplete: isRecruitmentComplete,
    );
  }

  Widget _buildUrgentBadge(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        DeadlineText.imminentLabel,
        style: ResponsiveHelper.tinyStyle(
          context,
          color: AppColors.warningDark,
        ).copyWith(fontWeight: FontWeight.bold),
      ),
    );
  }
}
