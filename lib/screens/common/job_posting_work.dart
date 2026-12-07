part of 'job_posting_screen.dart';

// 공고 상세 — 업무 목록 · 관계/겹침 칩 · 업무 카드
extension _JobPostingWork on _JobPostingScreenState {
  // ── 4. 업무 목록 ──────────────────────────────

  Widget _buildWorkSection(BuildContext context) {
    final s = _gutter(context);
    final workDetails = _currentWorkDetails;
    final currentSlot = _currentSlot;

    // [INVITE-CAPACITY] 위와 같은 이유로 슬롯 공고는 공고 합계로 폴백하지 않는다.
    final slotReq = currentSlot?.workDetails.fold<int>(0, (a, wd) => a + wd.requiredCount)
        ?? widget.slotTotalRequired ?? (_to!.isFlexType ? 0 : _to!.totalRequired);
    final slotConf = currentSlot?.confirmedCount
        ?? widget.slotConfirmedCount ?? (_to!.isFlexType ? 0 : _to!.totalConfirmed);
    final isOverallClosed = _to!.isClosed || (slotReq > 0 && slotConf >= slotReq);

    // 날짜 헤더 텍스트
    String sectionTitle = '업무 목록';
    if (_selectedSlotDate != null && _to!.isFlexType) {
      final weekDays = ['월', '화', '수', '목', '금', '토', '일'];
      final d = FormatHelper.toKstDate(_selectedSlotDate!);
      final dayStr = weekDays[d.weekday - 1];
      // 이 수는 '본인이 지금 지원 가능한 업무'가 아니다(기지원·확정·FULL 포함) — 범위 그대로 '업무 N개'.
      // 날짜 헤더는 공백 단위로 자연 줄바꿈된다 — keepWords(결합 문자)를 넣지 않는다(검색·읽기 문자열 보존)
      sectionTitle = '${d.month}월 ${d.day}일($dayStr) · 업무 ${workDetails.length}\u2060개'; // 숫자·단위를 떼지 않는다('1|개')
    }

    // [CP05] 정밀 §8 — 표면 밖 섹션 제목 20/700, 장식 아이콘 없음. 제목→카드 12, 섹션 사이 24.
    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(s, ConceptSpace.sectionGap, s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            sectionTitle,
            // [DU1] 날짜·업무 수는 판단 정보 — 320dp·2.0 에서 말줄임(업…) 대신 자연 줄바꿈
            style: ConceptText.section(),
          ),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          if (workDetails.isEmpty)
            _buildEmptyWorkState(context)
          else
            ...workDetails.map((wd) => _buildWorkCard(
                  context,
                  work: wd,
                  slot: currentSlot,
                  isOverallClosed: isOverallClosed,
                )),
        ],
      ),
    );
  }

  Widget _buildEmptyWorkState(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 32)),
      decoration: CommonWidgets.cardDecoration(),
      child: Column(
        children: [
          Icon(Icons.work_off_outlined, size: 40, color: AppColors.grey300),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          Text(
            _to!.isFlexType && _selectedSlotDate != null
                ? '이 날짜 업무가 없어요'
                : '업무 정보를 불러오는 중...',
            style: ResponsiveHelper.smallStyle(context).copyWith(color: AppColors.grey400),
          ),
        ],
      ),
    );
  }

  /// [R7-P4.4E.7A] 이미 관계가 있는 근무에 보여주는 상태 칩.
  ///
  ///   신규 지원 affordance(`선택`/`선택됨`)를 대신한다. 누를 수 없다 —
  ///   여기서 할 수 있는 일이 없기 때문이다. 상태 낱말은 새로 만들지 않고
  ///   기존 지원 UI(`WorkSelectionCard`)의 `확정` · `지원완료` 를 쓴다.
  /// [R7-APPLICATION-LIFECYCLE.1C] 확정 일정 겹침 — 이유가 보이는 chip.
  ///
  ///   색만으로 상태를 말하지 않는다(문구 + 아이콘). `마감` 과 다른 상태다 —
  ///   정원이 찬 것이 아니라 **내 일정**이 겹친 것이므로 문구도 달라야 한다.
  ///   "이미 지원한 일정" 도 아니다 — 관심이 아니라 약속이 이유다.
  Widget _buildConflictChip(
      BuildContext context, CommitmentConflictDecision conflict) {
    final unknown = conflict.isUnknown;
    final color = unknown ? AppColors.grey600 : AppColors.errorDark;
    final label = unknown ? '확인 필요' : '일정 겹침';
    final icon = unknown ? Icons.help_outline : Icons.event_busy_outlined;

    return Tooltip(
      message: unknown
          ? '내 일정을 확인할 수 없어요. 지원하기 전에 다시 확인해주세요.'
          : _conflictReason(conflict),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 8),
          vertical: ResponsiveHelper.spacing(context, 8),
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          border: Border.all(color: color.withValues(alpha: 0.35)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 14, color: color),
            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
            // 좁은 폭·큰 배율에서 줄을 바꿔 전체를 보여준다.
            Flexible(
              child: Text(
                label,
                style: ResponsiveHelper.tinyStyle(context)
                    .copyWith(color: color, fontWeight: FontWeight.w600),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 겹침 이유 한 줄. 시간·사업장은 **근로자 자신의** 일정이다.
  String _conflictReason(CommitmentConflictDecision conflict) {
    final time = conflict.conflictTime;
    final biz = conflict.conflictBusinessName;
    if (time == null) return '확정된 일정과 시간이 겹쳐 지원할 수 없어요.';
    if (biz == null) {
      return '확정된 일정($time)과 시간이 겹쳐 지원할 수 없어요.';
    }
    return '확정된 일정($biz $time)과 시간이 겹쳐 지원할 수 없어요.';
  }

  Widget _buildRelationChip(BuildContext context, WorkApplyRelation relation) {
    final (String label, IconData icon, Color color) = switch (relation) {
      WorkApplyRelation.confirmed ||
      WorkApplyRelation.contractPending =>
        ('확정', Icons.verified_outlined, AppColors.success),
      // [12-07 U5] 공용 행동 결과 표(예전 infoDark — 다른 카드는 infoDeep 였다).
      WorkApplyRelation.pending =>
        (StatusPresentations.applied.label, StatusPresentations.applied.icon!, StatusPresentations.applied.fg),
      // 초대는 수락·거절로 답하는 것이지 다시 지원하는 것이 아니다.
      //   [R6-B J31 · A7 §5-8] 같은 사건 = 같은 말·색 — 지원 카드와 같이 근로자 표 '근무 초대'(brand).
      WorkApplyRelation.invited => (
          StatusPresentations.ofApplication(AppStatus.invited, audience: StatusAudience.worker).label,
          Icons.mail_outline,
          StatusPresentations.ofApplication(AppStatus.invited, audience: StatusAudience.worker).fg,
        ),
      WorkApplyRelation.none => ('', Icons.circle, AppColors.grey400),
    };

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 14, color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          // 좁은 폭·큰 배율에서 줄을 바꿔 전체를 보여준다.
          Flexible(
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: ResponsiveHelper.tinyStyle(context, color: color)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  // ── 업무 카드 ─────────────────────────────────

  Widget _buildWorkCard(
    BuildContext context, {
    required WorkDetailModel work,
    required SlotModel? slot,
    required bool isOverallClosed,
  }) {
    final theme = Theme.of(context);
    // [WORKTYPE-IDENTITY] 이름으로 찾지 않는다 — 같은 이름을 다시 쓴 다른 업무의 안내가 붙는다.
    final workType = WorkTypeGuideResolver.resolve(
      workTypeId: work.workTypeId,
      workTypeName: work.workType,
      catalog: _workTypeCatalog,
      businessId: (_to ?? widget.to)?.businessId ?? '',
      // 화면 모델의 createdAt 은 누락 시 현재 시각이다 — 저장 문서의 값만 쓴다.
      postedAt: (_to ?? widget.to)?.storedCreatedAt,
    );

    // [R7-4 C4] 정원 판독은 공통 owner 하나로 한다.
    //
    //   예전에는 `workDetailStats != null` 하나로 "안다"고 판정했다. 그런데
    //   map 이 있다는 것과 **이 업무가 그 map 안에 있다**는 것은 다른 사실이다.
    //   슬롯 stats 에 master 업무 정의를 맞대면 조회가 빗나가고, 그때
    //   `confirmed = 0` 으로 접히면서 자리가 다 찬 업무가 `잔여 N명`이 된다.
    final reading = WorkCapacityReading.read(work, widget.workDetailStats);
    final workRequired = work.requiredCount;
    // 잔여 좌석에서 대기(PENDING)를 빼지 않는다.
    //
    //   PENDING은 관심이고 INVITED는 제안이다. 자리를 차지하는 것은
    //   CONTRACT_PENDING과 CONFIRMED뿐이다 — 관리자 쪽 모든 표면이 이미 그렇게
    //   센다. 여기만 대기까지 빼서, 필요 5 · 확정 2 · 대기 2인 근무를 관리자는
    //   `3명 부족`이라 보고 지원자는 `잔여 1명`으로 봤다. 그러면 아직 세 자리가
    //   열려 있는데 지원자는 거의 찼다고 판단해 지원을 포기한다.
    //
    //   같은 entity, 같은 사건, 같은 truth.
    //   [R7-4 C4] 모르면 잔여를 말하지 않는다 — null 이다.
    final workAvailable = reading.remaining;

    // 모르는 것을 마감이라고 하지 않는다. `isFull` 은 아는 경우에만 true 다.
    final isWorkFull = reading.isFull;
    final isTimeExpired = work.isTimeExpired;
    final isClosed = isOverallClosed || isWorkFull || isTimeExpired;

    final now = AppClock.now();
    // [B2 · 판정 §1 행1 · B2 보조 계약] 업무 배지 '마감임박' = 이 업무의 **실제 지원 마감**까지 0 이상 · 24시간 이하.
    //   예전 '잔여 1명 이하 OR 시작 2시간 이내'는 마감을 보지 않아 이름과 뜻이 달랐다 —
    //   잔여 1명은 아래 '잔여 N명' 본문이 그대로 말하고, 시작 2시간은 별도 보조정보 '곧 시작'(0 < 시작−지금 ≤ 2시간)으로 나눈다.
    final isDeadlineSoon = DeadlineText.isImminent(work.applicationDeadline, now, closed: isClosed);
    var isStartingSoon = false;
    if (slot != null) {
      // [DU1 후속15 §2.5] slot.date 는 KST 자정 instant — KST 달력일 + KST 벽시계로 절대 시각을 만든다.
      final startDt = FormatHelper.kstWallClockInstant(FormatHelper.toKstDate(slot.date), work.startTime);
      isStartingSoon = DeadlineText.isStartingSoon(startDt, now, closed: isClosed);
    }

    // [R7-P1-2] 모집중 = 진행. green 은 달성에 남긴다.
    final (badgeLabel, badgeColor) = isClosed
        ? ('마감', AppColors.grey500)
        : isDeadlineSoon
            ? (DeadlineText.imminentLabel, AppColors.warning)
            : ('모집중', AppColors.brand); // [R6 J36] 모집중 = 진행 → brand(대표 12-04 · 공고 표와 같은 토큰)

    // 이미지 유무로 레이아웃 분기 (16:9 대형 이미지 금지)
    final hasImage = workType?.thumbnailUrl != null;
    final isSelected = _isWorkSelected(work);
    // [R7-P4.4E.7A] 이미 관계가 있는 근무는 신규 선택 후보가 아니다.
    final relation = _relationFor(work, slot);
    // [R7-APPLICATION-LIFECYCLE.1C] 확정 일정과 겹치면 선택 후보가 아니다.
    final conflict = _commitmentConflictFor(work, slot);
    final canSelect = widget.mode == TODetailMode.applicant &&
        !isClosed &&
        !relation.blocksNewApplication &&
        !conflict.blocksNewApplication;
    // 업무 카드와 상세보기는 그대로 둔다 — 사용자는 한 공고에서 '이미 지원한
    // 업무' 와 '아직 지원하지 않은 업무' 를 나란히 비교해야 한다.
    final showRelation = widget.mode == TODetailMode.applicant &&
        relation.blocksNewApplication;
    // 관계 chip 이 이미 더 정확한 사실을 말하는 자리에는 겹침을 덧붙이지
    //   않는다(이미 지원·확정한 근무는 겹침 이전에 그 관계가 이유다).
    //   마감도 겹침보다 앞선다 — 공개 정원 상태가 개인 상태보다 먼저다.
    final showConflict = widget.mode == TODetailMode.applicant &&
        !isClosed &&
        !relation.blocksNewApplication &&
        (conflict.blocksNewApplication || conflict.isUnknown);

    // [CP05] 선택 의미 node 와 물리 버튼이 **같은 콜백 객체**를 쓴다(의미 tap == 실제 동작).
    void toggle() => _toggleWork(work, slot);
    // [CP05] 정밀 §8·§9 — 업무별 시간 20/700(시안처럼 범위는 en dash), 휴게·실근무는 같은 덩어리의 메타 14.
    final timeText = '${work.startTime}–${work.endTime}';
    final breakText = _breakTimeStr(work);
    final netText = _netTimeKorean(work);
    // [CP05] 정밀 §6·§8 conceptValue — 출처가 확정된 **이 업무의** 요율만 크게(30/700 brand, 단위 16/700).
    //   새 예상 총액·공제/수당 계산 0. 숫자·단위는 기존 formattedWage 문자열을 표시만 둘로 나눈다(의미 이름은 원문).
    // [F293-WAGE-01] 시급 업무는 하루 예상 금액이 주금액(크게) · 시급은 보조. 지급 시기(익일 등)와 환산 기준(하루)을 섞지 않는다.
    final expected = ExpectedDailyWage.forWorkDetail(work);
    // 큰 금액 자리에는 **확정된 금액만** — 하루 예상 또는 알려진 비시급 유형의 유효 원시 금액.
    //   시급 계산 불가 → '예상 금액 확인 필요'(유효 시급만 보조) · 유형 모름/누락 단가 → '급여 확인 필요'. 모델 0 을 '0원' 으로 말하지 않는다.
    final String? wageAmountText = expected.isEstimate
        ? FormatHelper.formatWage(expected.amount!)
        : (!expected.isHourly && !expected.typeUnknown && work.wage > 0)
            ? work.formattedWage
            : null;
    final wageStatusText = wageAmountText != null
        ? null
        : (expected.isHourly ? ExpectedWageText.needsCheck : ExpectedWageText.wageUnknown);
    final wageText = wageAmountText ?? '';
    final wageHasUnit = wageText.endsWith('원');
    final wageNumber = wageHasUnit ? wageText.substring(0, wageText.length - 1) : wageText;
    final sched = work.payScheduleTypeLabel;
    // 유형 모름 = 모델 기본 '시급' 으로 부르지 않는다.
    final typeLabel = expected.typeUnknown ? '급여' : work.wageTypeLabel;
    final wageLabel = expected.isEstimate
        ? '하루 예상'
        : (sched.isNotEmpty ? '$typeLabel · $sched' : typeLabel);
    // 보조 줄: 시급 원값(+ 지급 시기) · 계산 불가면 유효 시급만.
    final expectedSub = !expected.isHourly
        ? null
        : expected.isEstimate
            ? [ExpectedWageText.rate(expected)!, ExpectedWageText.shortNote, if (sched.isNotEmpty) '지급 $sched']
                .join(' · ')
            : ExpectedWageText.rate(expected);

    return Container(
      margin: const EdgeInsets.only(bottom: ConceptSpace.cardGap),
      decoration: BoxDecoration(
        color: isSelected
            ? theme.primaryColor.withValues(alpha: 0.03)
            : AppColors.textOnDark,
        borderRadius: BorderRadius.circular(16),
        // 업무 카드가 세로로 반복되며 회색 테두리가 화면 밀도를 높였다 — 미선택은 더 옅은 경계,
        //   선택은 brand 1.5 그대로(선택 의미는 테두리 색·두께가 맡는다).
        border: Border.all(
          color: isSelected ? theme.primaryColor : AppColors.borderLight,
          width: isSelected ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(ConceptSpace.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── 메인 콘텐츠 행 ─────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 좌: 업무 썸네일 (이미지 있을 때만, 없으면 영역 자체 제거)
                if (hasImage) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 88,
                      height: 88,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ImageHelper.buildCachedImage(
                            workType!.thumbnailUrl!,
                            fit: BoxFit.cover,
                            memCacheWidth: 264,
                            fadeInDuration: const Duration(milliseconds: 150),
                          ),
                          if (isClosed)
                            Container(
                                color: AppColors.scrim28),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],

                // 우: 업무 정보 (이미지 없으면 전체 너비)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 업무명 + 상태 배지
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              work.workType,
                              // [CP05] 정밀 §8 업무·본문 16, 굵기 700. 닫힘은 중립 글자.
                              style: ConceptText.body(
                                color: isClosed
                                    ? AppColors.textSecondary
                                    : AppColors.textPrimary,
                              ).copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          const SizedBox(width: 8),
                          // 보통 '모집중'은 상단 공고 상태가 이미 말한다 — 업무마다 같은 알약을 반복하면
                          //   시간·임금보다 먼저 읽혔다. 업무별 상태 계산은 그대로 두고 **보통 모집중만** 약한 텍스트로 낮춘다.
                          //   마감임박·마감은 알약 그대로(계속 읽혀야 하는 사유).
                          if (!isClosed && !isDeadlineSoon)
                            Text(
                              badgeLabel,
                              style: ConceptText.meta(),
                            )
                          else
                            // [CP05] 정밀 §4·§8 — 상태 필 13/700 H10/V4 r8. 마감임박 warningBg/Dark, 마감은 중립(선택불가 ≠ 오류).
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: badgeColor == AppColors.warning
                                    ? AppColors.warningBg
                                    : AppColors.grey100,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                badgeLabel,
                                style: ConceptText.pill(badgeColor == AppColors.warning
                                    ? AppColors.warningDark
                                    : AppColors.textSecondary),
                              ),
                            ),
                        ],
                      ),

                      // 한줄 업무 설명
                      // [CP05] 말줄임 없이 메타 14 로 전문(업무 안내 원문 그대로).
                      if (workType?.description != null &&
                          workType!.description!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          workType.description!,
                          style: ConceptText.meta(),
                        ),
                      ],

                      const SizedBox(height: 8),

                      // 근무시간 — [CP05] 업무별 시간 20/700
                      Text(
                        TextLayout.keepWords(timeText),
                        semanticsLabel: timeText,
                        style: ConceptText.adminWorkTime().copyWith(
                            color: isClosed ? AppColors.textSecondary : AppColors.textPrimary),
                      ),
                      if (breakText.isNotEmpty || netText.isNotEmpty || isStartingSoon) ...[
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 2,
                          children: [
                            // [B2 보조 계약] '곧 시작' — 모집 상태 배지(마감임박/모집중)와 따로 보이는 시작 보조정보.
                            if (isStartingSoon)
                              Text(DeadlineText.startingSoonLabel,
                                  style: ConceptText.meta().copyWith(
                                      color: AppColors.warningDark, fontWeight: FontWeight.w700)),
                            if (breakText.isNotEmpty)
                              Text(breakText, style: ConceptText.meta()),
                            if (netText.isNotEmpty)
                              Text(
                                '실근무 ${_netTimeKorean(work)}',
                                style: ConceptText.meta().copyWith(color: AppColors.textSecondary),
                                // [DU1-F2] 읽어야 하는 조건 — 비활성 회색(grey400) 대신 보조 글자색
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: ConceptSpace.infoGroupGap),

            // 급여 — [CP05] conceptValue(#EEF2FF r16, 테두리·그림자 0). 시간 다음 요율(시안 순서).
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(ConceptSpace.cardPadding),
              decoration: ConceptSurface.value(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    TextLayout.keepWords(wageLabel),
                    semanticsLabel: wageLabel,
                    style: ConceptText.infoLabel(),
                  ),
                  const SizedBox(height: 4),
                  Text.rich(
                    TextSpan(children: [
                      // 숫자 안에서 줄을 바꾸지 않는다(낱말 묶음) — 좁으면 숫자와 단위 사이에서만 내려간다.
                      if (wageStatusText != null)
                        TextSpan(
                          text: TextLayout.keepWords(wageStatusText),
                          style: ConceptText.detailRateUnit().copyWith(color: AppColors.textSecondary),
                        )
                      else ...[
                        TextSpan(text: TextLayout.keepWords(wageNumber), style: ConceptText.detailRate()),
                        if (wageHasUnit)
                          TextSpan(text: '원', style: ConceptText.detailRateUnit()),
                      ],
                    ]),
                    semanticsLabel: expected.isEstimate
                        ? '하루 예상 ${FormatHelper.formatWage(expected.amount!)}'
                        : wageStatusText ?? '$typeLabel ${work.formattedWage}',
                  ),
                  if (expectedSub != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      TextLayout.keepWords(expectedSub),
                      semanticsLabel: expectedSub,
                      style: ConceptText.meta().copyWith(color: AppColors.textSecondary),
                    ),
                  ],
                  // 세금 공제 — 낮은 우선순위 (보조 정보)
                  if (work.taxDeductionType != InsuranceRateModel.typeNone) ...[
                    const SizedBox(height: 4),
                    Text(
                      InsuranceRateModel.typeLabel(work.taxDeductionType),
                      style: ConceptText.meta().copyWith(color: AppColors.textSecondary),
                      // [DU1-F2] 공제 방식은 실수령에 영향 — 읽을 수 있는 대비
                    ),
                    // [12-05] 근로자 지원 전 공제 방식 안내(첫 달·하루 상한·이월) — DeductionPolicy 한 곳
                    if (DeductionPolicy.workerGuide(work.taxDeductionType) case final guide?) ...[
                      const SizedBox(height: 4),
                      Text(
                        TextLayout.keepWords(guide),
                        semanticsLabel: guide,
                        style: ConceptText.meta().copyWith(color: AppColors.textSecondary),
                      ),
                    ],
                  ],
                ],
              ),
            ),

            const SizedBox(height: ConceptSpace.infoGroupGap),

            // 모집인원 — 지원자 관점: 모집 n명 · 잔여 n명
            // [CP05] 정밀 §4 — 잔여 수는 중립 굵은 글자, 자리가 다 찬 `마감`은 중립(선택불가 ≠ 오류, 빨강 0).
            RichText(
              textScaler: MediaQuery.textScalerOf(context), // [SCALE-BALANCE.34] RichText 는 배율을 스스로 받지 않는다
              text: TextSpan(
                // RichText 는 DefaultTextStyle(앱 글꼴)을 병합하지 않는다 — 원 코드(ResponsiveHelper.tinyStyle)처럼 글꼴을 명시한다.
                style: ConceptText.meta().copyWith(fontFamily: 'NotoSansKR'),
                children: [
                  const TextSpan(text: '모집 '),
                  TextSpan(
                    text: '$workRequired명',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary),
                  ),
                  if (workAvailable != null) ...[
                    const TextSpan(text: ' · 잔여 '),
                    TextSpan(
                      // [R2.4.1 §2] 잔여 0은 자리가 다 찼다는 뜻이다.
                      //   예전에는 대기자 수까지 빼서 0이 될 수 있었고,
                      //   그때 `대기중`이라고 얼버무렸다. 이제 0은
                      //   확정이 정원에 닿았다는 사실 하나뿐이다.
                      text: workAvailable > 0
                          ? '$workAvailable명'
                          : '마감',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: workAvailable > 0
                            ? AppColors.textPrimary
                            : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // 본문/버튼 사이 내부 구분선 제거 — 카드 안 선이 정보를 한 번 더 끊었다.
            //   카드 테두리·버튼 행 padding 이 이미 구획을 만든다.

            // ── 버튼 행 ────────────────────────────
            // [CP05] 보조·선택 receiver ≥48(실제 버튼 최소 높이), 선택 버튼은 업무 이름·선택 상태를 가진 의미 node 하나.
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  // 상세보기는 보조 — 선택(brand 테두리)과 같은 테두리 버튼이라 주·보조가 구별되지 않았다
                  child: TextButton.icon(
                    onPressed: () =>
                        _showWorkTypeDetail(context, work, workType),
                    icon: const Icon(Icons.info_outline, size: 18),
                    label: Text(TextLayout.keepWords('업무 자세히 보기'),
                        semanticsLabel: '업무 자세히 보기'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      minimumSize: const Size(ConceptSpace.minTouch, ConceptSpace.minTouch),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 8),
                      textStyle: ConceptText.meta().copyWith(fontFamily: 'NotoSansKR', fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                // [R7-P4.4E.7A] 관계가 있으면 신규 지원 affordance 대신
                //   지금 관계를 말한다. vocabulary 는 기존 지원 UI 와 맞춘다.
                if (showRelation) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildRelationChip(context, relation),
                  ),
                ],
                // [R7-APPLICATION-LIFECYCLE.1C] 관계는 없는데 지원할 수 없는
                //   경우 — 이 시간에 내 **다른** 약속이 있다. 이유를 말하지
                //   않고 버튼만 지우면 사용자는 앱이 고장났다고 생각한다.
                if (showConflict) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildConflictChip(context, conflict),
                  ),
                ],
                if (canSelect) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Semantics(
                      container: true,
                      button: true,
                      selected: isSelected,
                      label: '${work.workType} ${isSelected ? '선택됨' : '선택'}',
                      excludeSemantics: true,
                      onTap: toggle,
                      child: isSelected
                        ? ElevatedButton.icon(
                            onPressed: toggle,
                            icon: const Icon(Icons.check_circle, size: 18),
                            label: const Text('선택됨'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: theme.primaryColor,
                              foregroundColor: AppColors.textOnDark,
                              minimumSize: const Size(ConceptSpace.minTouch, ConceptSpace.minTouch),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8)),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 8),
                              textStyle: ConceptText.meta().copyWith(fontFamily: 'NotoSansKR', fontWeight: FontWeight.w700),
                            ),
                          )
                        : OutlinedButton.icon(
                            onPressed: toggle,
                            icon: const Icon(Icons.add_circle_outline, size: 18),
                            label: const Text('선택'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: theme.primaryColor,
                              side: BorderSide(color: theme.primaryColor),
                              minimumSize: const Size(ConceptSpace.minTouch, ConceptSpace.minTouch),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8)),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 8),
                              textStyle: ConceptText.meta().copyWith(fontFamily: 'NotoSansKR', fontWeight: FontWeight.w700),
                            ),
                          ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
