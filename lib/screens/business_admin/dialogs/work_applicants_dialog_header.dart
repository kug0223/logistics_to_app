part of 'work_applicants_dialog.dart';

// 업무별 지원자 대화상자 — 머리·정원·초대 방법·통계·전체 선택·빈/오류/권한 없음 상태. work_applicants_dialog.dart 에서 나눔(동작 동일).
extension _WorkApplicantsHeader on _WorkApplicantsDialogState {
  /// 이 화면이 다루는 **범위**.
  ///
  ///   장기 공고인데 머리말이 `9/9 (수)` 한 날짜만 말했다. 9/9~10/23 을
  ///   운영하는 공고에서 그 한 줄은 "9월 9일 하루의 인력 현황"으로 읽힌다.
  ///   단기는 실제로 하루짜리 모집 단위이므로 그대로 둔다 — 장기만 기간을
  ///   말한다.
  ///
  ///   공고의 기간이다. 이 사람의 계약 기간이 아니다(그건 행이 말한다).
  String get _headerScope {
    final to = widget.toItem.to;
    if (to.isLongTerm && widget.toItem.slot == null) {
      final start = to.rangeStart;
      final end = to.rangeEnd;
      if (start != null && end != null) {
        return '장기 ${FormatHelper.formatDateShort(start)}~'
            '${FormatHelper.formatDateShort(end)}';
      }
      // 기간을 모르면 지어내지 않는다.
      if (start != null) return '장기 ${FormatHelper.formatDateShort(start)}~';
      return '장기';
    }
    return FormatHelper.formatDate(
        widget.toItem.slot?.date ?? widget.initialDate ?? to.date);
  }

  /// 머리 제목 원문. [R7-P1-7 §15] `지원자 관리` → `인력 현황` — Day와 같은 이름.
  String get _headerTitle => widget.work != null
      ? '${widget.work!.workType} · 지원·근무 현황'
      : '${widget.toItem.to.title} · 지원·근무 현황';

  /// [F293-WAGE-01] 머리 임금 조각 — 시급이면 '| 하루 예상 N원 · 시급 N원'(+ '예상·세전'), 아니면 예전 '| 일급 N원'.
  ///   조각 안은 예전처럼 `TextLayout.unit` 으로 묶어 줄은 조각 사이에서만 바뀐다.
  String _headerWageText() {
    final w = widget.work!;
    final e = ExpectedDailyWage.forWorkDetail(w);
    final c = ExpectedWageText.combined(e);
    // 알려진 비시급 단가 누락(0 이하)은 '0원' 대신 '급여 확인 필요'(읽는 이름과 같은 원천).
    if (c == null) return '${TextLayout.unit('| ${w.wageTypeLabel}')} ${TextLayout.unit(ExpectedWageText.rawWage(w.wage))}';
    final pieces = c.split(' · ');
    final head = TextLayout.unit('| ${pieces.first}');
    final rest = pieces.skip(1).map(TextLayout.unit).join(' · ');
    final note = e.isEstimate ? ' ${TextLayout.unit(ExpectedWageText.shortNote)}' : '';
    return rest.isEmpty ? '$head$note' : '$head · $rest$note';
  }

  /// 머리 임금의 읽는 이름 — 보이는 글과 같은 문구(짧은 말 포함).
  String _headerWageSemantics() {
    final w = widget.work!;
    final e = ExpectedDailyWage.forWorkDetail(w);
    final c = ExpectedWageText.combined(e);
    if (c == null) return '${w.wageTypeLabel} ${ExpectedWageText.rawWage(w.wage)}';
    return e.isEstimate ? '$c ${ExpectedWageText.shortNote}' : c;
  }

  /// 머리 보조 줄(날짜/범위 · 시간 · 임금) — 머리 안과 좁은 창의 본문 첫 항목이 같은 위젯을 쓴다(글 · 읽는 이름 한 곳).
  Widget _headerSub() => Text.rich(
        TextSpan(
          // 머리 임금 = 이 머리가 보여 주는 업무 시간(같은 원천)으로 계산한 하루 예상 + 시급 보조.
          //   시급이 아니면 예전 '| 일급 N원' 그대로.
          text: widget.work != null
              ? '${TextLayout.phrases('$_headerScope · ${widget.work!.startTime}~${widget.work!.endTime}')} '
                '${_headerWageText()}'
              : TextLayout.phrases('$_headerScope · 업무 ${widget.toItem.workDetails.length}종'),
          semanticsLabel: widget.work != null
            ? '$_headerScope · ${widget.work!.startTime}~${widget.work!.endTime}'
              ' | ${_headerWageSemantics()}'
            : '$_headerScope · 업무 ${widget.toItem.workDetails.length}종',
        ),
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: AppColors.textSecondary,
        ),
      );

  /// [DU532] 좁은 업무별 창에서 머리 대신 본문 스크롤의 첫 항목으로 서는 보조 줄(통계 줄과 같은 여백 · 흰 바탕).
  Widget _buildHeadInfoRow(BuildContext context) => Container(
        width: double.infinity,
        alignment: Alignment.centerLeft,
        padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 16), vertical: ResponsiveHelper.spacing(context, 12)),
        child: _headerSub(),
      );

  /// 헤더 — ALfit modal grammar (flat white + grey200 divider)
  ///   [DU532] [dense] 면 제목 · 닫기만 둔다(보조 줄은 본문 첫 항목 — _buildHeadInfoRow).
  Widget _buildHeader(BuildContext context, ThemeData theme, {bool dense = false}) {
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(AppDialogSize.borderRadius),
          topRight: Radius.circular(AppDialogSize.borderRadius),
        ),
        border: Border(bottom: BorderSide(color: AppColors.grey200)),
      ),
      child: Row(
        children: [
          // 업무 아이콘 (그룹 모드: grey 플레이스홀더, 단일 모드: 업무 아이콘)
          if (widget.work != null)
            WorkTypeIcon.buildWithBackground(
              iconString: widget.work!.workTypeIcon,
              backgroundColor: widget.work!.workTypeBackgroundColor,
              size: ResponsiveHelper.iconSize(context, 24),
              containerSize: ResponsiveHelper.spacing(context, 44),
            )
          else
            Container(
              width: ResponsiveHelper.spacing(context, 44),
              height: ResponsiveHelper.spacing(context, 44),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
              ),
              child: Icon(Icons.people, color: AppColors.grey500, size: ResponsiveHelper.iconSize(context, 24)),
            ),
          SizedBox(width: ResponsiveHelper.spacing(context, 12)),

          // 제목
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // [DU530] 큰 글자(320×640 · 2.0)에서 제목이 '홀서빙 · …'로 잘리고 보조 줄은 금액 끝 '원' 한 글자만 다음 줄로 떨어졌다.
                //   말줄임을 빼고 줄은 공백에서만 바꾼다(구분점 · 세로줄은 옆 낱말에 붙인다). 글 원문 · 읽는 이름은 그대로(span 의 semanticsLabel).
                Text.rich(
                  TextSpan(
                    text: TextLayout.phrases(_headerTitle),
                    semanticsLabel: _headerTitle,
                  ),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                if (!dense) _headerSub(),
              ],
            ),
          ),

          // 닫기 버튼
          IconButton(
            onPressed: () => Navigator.pop(context, _dialogResult),
            icon: const Icon(Icons.close, color: AppColors.grey500, size: 20),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          ),
        ],
      ),
    );
  }

  // ── [R7-P1-3] staffing parity ──────────────────────────────────────────
  //
  // DayApplicantsDialog와 이 화면은 **같은 모집 단위**를 여는 두 개의 문이다.
  // 그런데 이쪽은 `지원 N · 확정 N · 필요 N명`까지만 말하고 부족도 초대도
  // 없었다. 같은 자리가 어느 문으로 들어오느냐에 따라 `2명 부족 + 인력 초대`
  // 이기도 하고 아무 말도 없기도 했다 — business truth가 진입경로를 탄 것이다.
  //
  // 공식을 여기서 새로 쓰지 않는다. `inviteCapacityStateOf`와
  // `staffingShortageOf` — DayApplicantsDialog가 쓰는 바로 그 두 함수다.

  bool get _capacityLoading => _capacity.loading;

  Future<void> _loadCapacity() async {
    if (widget.work == null) return; // 그룹 모드 — 단일 capacity 없음
    await _capacity.load();
  }

  /// 승인 전 정원 관문 — 단건 승인과 일괄 승인이 **같은 계약**을 쓴다.
  ///
  ///   막을 이유가 있으면 그 문구를, 없으면 null 을 돌려준다.
  ///
  ///   예전에는 두 자리가 각각 `stats?['confirmed'] ?? 0` 으로 정원을 읽었다.
  ///   identity 가 빗나가면 확정 수가 0 이 되고, 남은 자리는 정원만큼 열려
  ///   있는 것처럼 보였다. 정원이 다 찬 업무에서 승인 버튼이 열리고,
  ///   `현재 0명 확정`이라는 틀린 문장까지 붙었다.
  ///
  ///   모르는 것은 0 이 아니다. 모르면 모른다고 말하고 멈춘다 —
  ///   대기(UNKNOWN)를 `인원 충족`이라고 바꿔 말하지도 않는다.
  ///
  ///   이 판정은 **최종 권위가 아니다.** 마지막 한 자리를 두고 동시에 누르는
  ///   경우는 서버 transaction 이 막는다. 여기서 하는 일은 서버가 거절할 것을
  ///   미리 알려 주는 것뿐이다.
  ///   판정 본체는 [capacityBlockReason] 에 있다 — 화면 없이 실행해 확인한다.
  ///   여기서는 canonical 확정 수를 어디서 읽는지만 정한다.
  String? _capacityBlockReason(WorkDetailModel? work, int addCount) {
    if (work == null) return null;
    return capacityBlockReason(
      confirmed: _capacity.confirmedFor(work),
      requiredCount: work.requiredCount,
      addCount: addCount,
    );
  }

  /// 이 업무의 canonical 확정 수. 정원 조회가 말하는 값이고, 못 읽었으면 null.
  ///
  /// 지원서에서 세지 않는다 — 이 다이얼로그가 로드한 지원서는 권한·페이징에
  /// 따라 일부일 수 있고, 그 부분집합으로 정원을 판정하면 `부족`이 부풀려진다.
  int? get _canonicalConfirmed => _capacity.confirmedFor(widget.work);

  /// 이 모집 단위가 지금 초대를 받을 수 있는가 — Day와 같은 세 상태 + UNKNOWN.
  InviteCapacityState get _capacityState => inviteCapacityStateOf(
        canonicalConfirmed: _canonicalConfirmed,
        requiredCount: widget.work?.requiredCount ?? 0,
        isClosed: CloseStateUtils.isToItemClosed(
            widget.toItem, widget.toItem.to, _workApplicantsNow()),
      );

  /// 부족 — null이면 확인하지 못했다는 뜻이다 (UNKNOWN != ZERO).
  int? get _shortage {
    final work = widget.work;
    if (work == null) return null;
    // 좌석을 반납한 확정(NO_SHOW 대체충원)은 정원을 소모하지 않는다.
    final seated = _applicants.where((item) {
      final a = item['application'] as ApplicationModel;
      return _appMatchesWork(a, work) &&
          AppStatus.confirmedStatuses.contains(a.status) &&
          !a.isStaffingReleased;
    }).length;
    final canonical = _canonicalConfirmed;
    return staffingShortageOf(
      capacity: _capacityState,
      requiredCount: work.requiredCount,
      // canonical을 우선한다 — 화면 목록은 부분집합일 수 있다.
      seatedConfirmed: canonical ?? seated,
    );
  }

  /// 통계 바
  ///   [DU533] [compact](좁은 업무별 창 = DU532 의 narrow)이면 항목을 내용 폭으로 줄여 아래 Wrap 이 가로로 흘린다(항목 단위 줄바꿈).
  ///   항목 · 글 · 색 · 순서 · 표시 조건은 그대로다. 넓은 창 · 묶음 창은 이전처럼 항목마다 한 줄.
  Widget _buildStatsBar(BuildContext context, int pendingCount, int confirmedCount, {bool compact = false}) {
    final work = widget.work;
    final shortage = _shortage;
    final capacity = _capacityState;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 12),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      // [R7-P1-PRODUCT] Row → Wrap.
      //
      //   Row에 `지원 · 확정 · Spacer · 필요` 셋이 있던 자리에 `부족`을
      //   더하면서 360dp에서 넘칠 수 있는 구조가 됐다. 이 Row에는
      //   Flexible이 하나도 없어 Text가 줄지 못하고, Spacer는 0 아래로
      //   내려가지 못한다 — 폰트 배율을 키우거나 `정원 확인 불가`가 뜨면
      //   RenderFlex overflow다.
      //
      //   Wrap이면 좁을 때 둘째 줄로 흐르고 아무것도 잘리지 않는다.
      //   (CLAUDE.md: 텍스트+아이콘 조합이 길어지면 Wrap으로 줄바꿈 허용)
      //   우측 정렬 하나를 포기하는 대신 네 사실이 모두 남는다.
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: ResponsiveHelper.spacing(context, 14),
        runSpacing: ResponsiveHelper.spacing(context, 6),
        children: [
          // [R7-P1-2 DEVICE.1G] 0 은 처리할 일이 아니다.
          //
          //   orange 는 이 앱의 색 계약에서 **지금 처리 가능한 미완료**다.
          //   `지원 0` 에 그것을 쓰면 없는 할 일을 강조하고, 바로 옆
          //   `부족 2` 와 같은 경고 강도로 경쟁한다. 같은 파일의 `부족` 이
          //   이미 `> 0` 일 때만 강조하고 있었다 — 같은 규칙을 맞춘다.
          // 지원·초대·확정 수는 사실이다 — 의미색은 부족(처리할 일)에만.
          _buildStatItem(context, '지원', pendingCount,
              pendingCount > 0 ? AppColors.textPrimary : AppColors.grey500, compact: compact),
          // [E2-INVITED-SEAT] 직접 지원과 초대를 나눠 말한다 — `지원 0 · 초대 1`.
          //   0 이면 세우지 않는다(초대가 없는 업무에 빈 칸을 늘리지 않는다).
          if (_invites.isNotEmpty)
            _buildStatItem(context, '초대', _invites.length, AppColors.textPrimary, compact: compact),
          _buildStatItem(context, '확정', confirmedCount,
              confirmedCount > 0 ? AppColors.textPrimary : AppColors.grey500, compact: compact),
          // [R7-P1-6] 부족은 실패가 아니라 **지금 처리 가능한 미완료**다.
          //   red는 NO_SHOW·실패에 남겨 둔다.
          if (work != null && shortage != null)
            _buildStatItem(context, '부족', shortage,
                shortage > 0 ? AppColors.warningDark : AppColors.grey500, compact: compact),
          // [R7-P1-2 DEVICE.1E.2A] 정원 문구는 전용 component 가 그린다.
          //
          //   필요 인원은 공고가 정한 값이라 조회 상태와 무관하게 유효하다 —
          //   `정원 확인 불가`로 통째로 대체하면 알 수 있는 것까지 잃는다.
          //   충원 수는 canonical 일 때만 적는다(그 규칙은 위젯이 갖는다).
          if (work != null)
            CapacitySummaryText(
              requiredCount: work.requiredCount,
              capacity: capacity,
              isPending: _capacity.isPending,
            ),
        ],
      ),
    );
  }

  /// [R7-P1-3] 부족 해소 진입 — Day와 같은 조건, 같은 시트.
  ///
  /// `FULL`·`CLOSED`·`UNKNOWN`에서는 서지 않는다. 특히 UNKNOWN에서 CTA를 띄우면
  /// 확인하지 못한 부족을 확인한 것처럼 말하게 되고, 보내도 수락될 수 없는
  /// 초대를 낳는다. 대신 그 자리에 왜 판단할 수 없는지를 남긴다.
  Widget _buildStaffingActionRow(BuildContext context) {
    final work = widget.work;
    if (work == null) return const SizedBox.shrink();
    if (!_canManageTo()) return const SizedBox.shrink();

    final capacity = _capacityState;
    // [R7-P1R] UNKNOWN 안내는 subtype과 무관하다.
    //
    //   여기에 `if (isLongTerm) return SizedBox.shrink()`가 있었다. 초대
    //   CTA를 막으려던 것인데, 그 한 줄이 **왜 판단할 수 없는지**를 말하는
    //   안내와 `다시 시도`까지 함께 지웠다. 장기 공고에서는 통계가 아직
    //   로드되지 않았을 때 `정원 확인 불가`만 보이고 복구 수단이 없었다.
    //   ERROR != ZERO를 지키려고 만든 표면이 subtype 때문에 사라진 것이다.
    if (capacity == InviteCapacityState.unknown) {
      // [R7-P1-2 DEVICE.1E.2] 갱신 중에는 오류 안내를 세우지 않는다.
      //
      //   mutation 은 성공했다. 여기서 `확인하지 못했어요 + 다시 시도`를
      //   띄우면 관리자는 방금 한 확정·취소가 실패한 줄 알고 다시 누른다 —
      //   중복 약속을 만드는 안내다. 조회가 끝나면 정상 수치로 대체된다.
      if (_capacity.isPending) return _buildCapacityPendingNotice(context);
      return _buildCapacityUnknownNotice(context);
    }
    // 초대 CTA만 단기로 제한한다 — 이 화면에는 장기 약속 범위가 없다.
    //   장기 초대는 당일 명단(약속 범위를 canonical row로 받는다)과
    //   공고 ⋮ 메뉴가 맡는다.
    //
    // 다만 **아무 말도 하지 않는 것**은 다른 문제다.
    //
    //   화면은 `부족 2`를 보여 주면서 다음 경로를 말하지 않았다. 관리자는
    //   부족을 보고 여기서 할 수 있는 일이 없다는 것만 알게 된다.
    //   초대를 여기서 열지 않는 이유는 권한이 아니라 **약속 범위가 없기
    //   때문**이고, 실제 경로는 공고 카드의 ⋮ 메뉴다(거기 게이트는
    //   `_canInviteNow` — 마감·충원 상태를 따로 본다).
    //
    //   새 초대 경로를 만들지 않는다. 있는 길을 가리킬 뿐이다.
    if (widget.toItem.to.isLongTerm) {
      final shortage = _shortage ?? 0;
      if (capacity == InviteCapacityState.available && shortage > 0) {
        return _buildLongTermShortageRoute(context, shortage);
      }
      return const SizedBox.shrink();
    }
    if (capacity != InviteCapacityState.available) {
      return const SizedBox.shrink();
    }
    final shortage = _shortage ?? 0;
    if (shortage <= 0) return const SizedBox.shrink();
    final slotId = widget.toItem.slot?.id;
    final toId = widget.toItem.to.id;
    if (slotId == null || slotId.isEmpty || toId.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      child: OutlinedButton.icon(
        onPressed: () => _openInviteMethod(work, toId, slotId, shortage),
        icon: const Icon(Icons.person_add_outlined, size: 16),
        // [DU530] 큰 글자에서 '부/족'으로 끊겼다 — 줄은 공백에서만 바꾼다. 글 원문 · 읽는 이름은 그대로(DU519 와 같은 방식).
        label: Text.rich(TextSpan(
          text: TextLayout.keepWords('근무 초대 ($shortage명 부족)'),
          semanticsLabel: '근무 초대 ($shortage명 부족)',
        )),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.brand,
          side: const BorderSide(color: AppColors.brand),
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        ),
      ),
    );
  }

  /// 장기 공고의 부족 — 다음 경로를 말한다.
  ///
  ///   버튼이 아니라 안내다. 이 화면에서 초대를 열면 약속 범위(시작·종료)를
  ///   여기서 정하게 되고, 그건 이 다이얼로그가 갖지 않은 계약 정보다.
  ///   모집 재개·권한 우회는 하지 않는다 — 공고 카드의 게이트가 그대로
  ///   판단한다.
  Widget _buildLongTermShortageRoute(BuildContext context, int shortage) {
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.person_add_outlined,
              size: 16, color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              '$shortage명이 더 필요해요. 장기 근무 초대는 근무 기간을 정해야 해서\n'
              '공고 카드의 ⋮ 메뉴 > 근무 초대에서 보낼 수 있어요.',
              style:
                  ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
            ),
          ),
        ],
      ),
    );
  }

  /// [R7-P1-2 DEVICE.1E.2] 갱신 중 — 실패가 아니다.
  ///
  ///   방금 한 처리는 성공했고, 정원만 다시 세는 중이다. `다시 시도` 를 두지
  ///   않는다 — 여기서 재시도를 권하면 도메인 처리를 다시 하라는 말로 읽힌다.
  ///   표시용 수치는 있으나 `FULL`·`부족`을 확정하지 않는다(출처가 canonical
  ///   이 아니다).
  Widget _buildCapacityPendingNotice(BuildContext context) {
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          SizedBox(
            width: ResponsiveHelper.iconSize(context, 14),
            height: ResponsiveHelper.iconSize(context, 14),
            child: const CircularProgressIndicator(
                strokeWidth: 2, color: AppColors.grey500),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 10)),
          Expanded(
            child: Text(
              // [R7-P1-2 DEVICE.1E.2A] 여기에 `(충원 N)` 을 적고 있었다.
              //
              //   그 N 은 mutation 직후 화면이 손으로 다시 센 값이고,
              //   canonical 과 identity 규칙이 다르다 — wdId 충돌로 필요 12 에
              //   15 가 나올 수 있다고 직접 증명한 값이다. `갱신 중` 이라는
              //   말과 함께라도 현재 충원처럼 보여 줄 수 없다.
              //
              //   처리가 성공했다는 사실만 말한다. 숫자는 canonical 이
              //   도착한 뒤에 나온다.
              '처리를 반영했어요. 모집 정원을 다시 확인하는 중이에요.',
              style:
                  ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
            ),
          ),
        ],
      ),
    );
  }

  /// UNKNOWN을 없는 것처럼 지나가지 않는다 — ERROR != ZERO.
  Widget _buildCapacityUnknownNotice(BuildContext context) {
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, size: 16, color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              _capacityLoading
                  ? '모집 정원을 확인하는 중이에요.'
                  : '모집 정원을 확인하지 못해 부족한 자리가 있는지 알 수 없어요.\n다시 시도해 주세요.',
              style:
                  ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
            ),
          ),
          // [R7-P1-2 DEVICE.1E] 정원을 다시 읽는다.
          //
          //   여기는 `_loadApplicants` 를 불렀다. 그 함수는 지원서만 다시
          //   읽고 정원 map 은 건드리지 않는다 — 몇 번을 눌러도 이 배너는
          //   사라질 수 없었다. 실패한 것을 다시 하는 버튼이어야 한다.
          if (!_capacityLoading)
            TextButton(
              onPressed: _loadCapacity,
              child: const Text('다시 시도'),
            ),
        ],
      ),
    );
  }

  /// Day와 **같은** 초대 시트를 연다. 별도 초대 경로를 만들지 않는다.
  ///
  /// [R7-P1-CORR] 같은 모집 단위의 초대 시트는 하나만 뜬다. 두 개가 쌓이면
  /// 관리자는 같은 자리에 초대를 두 번 보낼 수 있다.
  Future<void> _openInviteMethod(
          WorkDetailModel work, String toId, String slotId, int shortage) =>
      ActionGuard.runVoid(
        ActionGuard.keyOf('inviteMethod', [toId, slotId, work.id]),
        () => _openInviteMethodInner(work, toId, slotId, shortage),
      );

  Future<void> _openInviteMethodInner(
      WorkDetailModel work, String toId, String slotId, int shortage) async {
    if (!mounted) return;
    final date = widget.toItem.slot?.date ??
        widget.initialDate ??
        widget.toItem.to.date;
    final choice = await DialogHelper.showSheet<String>(
      context,
      builder: (ctx) => InviteMethodSheet(
        workType: work.workType,
        date: date,
        startTime: work.startTime,
        endTime: work.endTime,
        shortage: shortage,
      ),
    );
    if (!mounted || choice == null) return;

    final businessId = widget.toItem.to.businessId;
    // [ISG2-REFRESH] 네 결과를 구분한다.
    //   성공 → `_hasChanges`(상위 카드·홈 전파) + 재조회
    //   취소 → 아무것도 하지 않는다(성공으로 보이게 하지 않는다)
    //   실패·응답 불명확 → 성공으로 세지 않되 **재조회는 한다**
    //     (쓰기가 실제로 들어갔을 수 있다 — 진실은 서버에서 다시 읽는다)
    var sheetSucceeded = false;
    InviteDialogResult? directResult;
    if (choice == 'availability') {
      await DialogHelper.showSheet<void>(
        context,
        isScrollControlled: true,
        builder: (ctx) => AvailableWorkersBottomSheet(
          onInviteSucceeded: () => sheetSucceeded = true,
          // 확인하지 못한 대상 — 성공으로 세지 않고 기억만 한다.
          onInviteUnconfirmed: (uid) {
            final t = InviteVerifyTarget(
                toId: toId, targetUid: uid, slotId: slotId);
            if (!_unconfirmedInviteTargets.contains(t)) {
              _unconfirmedInviteTargets.add(t);
            }
          },
          toId: toId,
          slotId: slotId,
          workDetailId: work.id,
          businessId: businessId,
          date: date,
          workType: work.workType,
          startTime: work.startTime,
          endTime: work.endTime,
          requiredCount: work.requiredCount,
          // canonical 이 아니면 null — 0 으로 되접지 않는다.
          //   `workDetailId: work.id` 는 그대로 둔다. 서버
          //   `callableGetAvailableWorkers` 는 이 값을
          //   `workType_startTime_endTime`(또는 workType)으로 매칭한 뒤
          //   거기서 wdId 를 역산한다. canonicalId 를 넘기면 매칭에 실패해
          //   **첫 번째 업무로 폴백**한다 — 지금 값이 맞는 값이다.
          confirmedCount: _canonicalConfirmed,
        ),
      );
    } else if (choice == 'direct') {
      // Day와 같은 contextual 생성자 — 날짜·슬롯을 다시 고르게 하지 않는다.
      // [E1-AMBIGUOUS-INVITE] 다이얼로그는 sent / canceled / unconfirmed 로
      //   닫힌다. 예전 bool 에서는 저장 시도 뒤 응답이 불명확해도 사용자가
      //   닫으면 false(=취소)였다.
      final invited = await showDialog<InviteDialogResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => InviteWorkerDialog.contextual(
          toId: toId,
          businessId: businessId,
          businessName: widget.toItem.to.businessName,
          date: date,
          slotId: slotId,
          workType: work.workType,
          startTime: work.startTime,
          endTime: work.endTime,
        ),
      );
      directResult = invited;
    }
    if (!mounted) return;
    // [ISG2-REFRESH] 판단은 공용 식 하나가 한다.
    //   이 다이얼로그는 자기 목록만 다시 읽고 `_hasChanges` 를 세우지
    //   않았다 — 그래서 초대를 보내고 닫아도 상위 카드의 대기 수가
    //   그대로였다.
    // [E1-AMBIGUOUS-INVITE] 불명확하게 닫혔으면 대상 지원서를 다시 읽어
    //   **저장이 확인된 경우에만** 전파한다.
    final requested = choice == 'availability'
        ? inviteSheetOutcome(anySucceeded: sheetSucceeded)
        : inviteDialogOutcome(directResult);
    final resolved =
        await InviteSaveVerifier.resolve(requested, businessId: businessId);
    if (!mounted) return;
    InviteSaveVerifier.announceClose(resolved.check);
    final outcome = resolved.outcome;
    // [E1-W3] 확인하지 못한 대상은 남겨 두고, 아래 재조회(그리고 이후의
    //   성공한 재조회)에서 그 초대를 읽었을 때만 전파한다.
    final pending = requested.verify;
    if (pending != null &&
        resolved.check != InviteSaveCheck.saved &&
        !_unconfirmedInviteTargets.contains(pending)) {
      _unconfirmedInviteTargets.add(pending);
    }
    // [ISG2-REFRESH] 초대는 `_inviteChanged` 다 — 카드는 다시 그리되
    //   Home full refresh 는 깨우지 않는다(기록된 결정).
    if (outcome.propagate) _inviteChanged = true;
    if (outcome.reload) await _loadApplicants();
  }

  Widget _buildStatItem(BuildContext context, String label, int count, Color color, {bool compact = false}) {
    return Row(
      mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Container(
          width: ResponsiveHelper.spacing(context, 8),
          height: ResponsiveHelper.spacing(context, 8),
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
          ),
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 6)),
        Text(
          '$label: ',
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
        ),
        Text(
          '$count명',
          style: ResponsiveHelper.bodyStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }

  /// 전체 선택 행
  Widget _buildSelectAllRow(BuildContext context, int pendingCount) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          // [DU528] 왼쪽 묶음을 Wrap 으로 — 큰 글자에서 건수 칩이 아래 줄로 내려간다(이전 Row 는 오른쪽으로 넘쳤다).
          //   묶음이 한 줄에 들어가면 자리 · 간격 · 세로 가운데는 이전과 같다. 일괄 모드가 아니면 빈 칸(이전 Spacer 와 같다).
          Expanded(child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: ResponsiveHelper.spacing(context, 4),
              children: [
          if (_isBatchMode) ...[
            AppCheckbox(
              value: _selectAll,
              onTap: () => _toggleSelectAll(!_selectAll),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Text('전체 선택', style: ResponsiveHelper.bodyStyle(context)),
            if (_selectedIds.isNotEmpty) ...[
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 8),
                  vertical: ResponsiveHelper.spacing(context, 3),
                ),
                decoration: BoxDecoration(
                  color: Theme.of(context).primaryColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 10)),
                ),
                child: Text(
                  '${_selectedIds.length}건',
                  style: ResponsiveHelper.smallStyle(context, color: Theme.of(context).primaryColor),
                ),
              ),
            ],
          ],
          ])),
          // 일괄선택 토글 버튼
          Material(
            color: _isBatchMode
                ? Theme.of(context).primaryColor.withValues(alpha: 0.1)
                : AppColors.grey100,
            borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
            child: InkWell(
              onTap: () => setState(() {
                _isBatchMode = !_isBatchMode;
                if (!_isBatchMode) {
                  _selectedIds.clear();
                  _selectAll = false;
                } else {
                  // 다른 모드와 상호 배제
                  _isIdCardSelectMode = false;
                  _selectedIdCardUserIds.clear();
                }
              }),
              borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 10),
                  vertical: ResponsiveHelper.spacing(context, 6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _isBatchMode ? Icons.close : Icons.checklist,
                      size: ResponsiveHelper.iconSize(context, 14),
                      color: _isBatchMode
                          ? Theme.of(context).primaryColor
                          : AppColors.grey600,
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                    Text(
                      _isBatchMode ? '취소' : '일괄선택',
                      style: ResponsiveHelper.smallStyle(
                        context,
                        color: _isBatchMode
                            ? Theme.of(context).primaryColor
                            : AppColors.grey600,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 빈 상태 — **조회에 성공했고 정말로 0명**일 때만 쓴다.
  Widget _buildEmptyState() {
    return const AppEmptyState(
      icon: Icons.people_outline,
      title: '지원자가 없습니다',
    );
  }

  /// [R7-P1-2] 최초 로드 실패 — 보여줄 명단이 없다.
  ///
  ///   `지원자가 없습니다`라고 쓰지 않는다. 지원자가 있는지 **확인하지 못했다.**
  ///   Day와 같은 어휘·같은 복구 수단을 쓴다(공통 위젯만 재사용, 복붙 아님).
  Widget _buildLoadErrorState() {
    return Padding(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 24)),
      child: AppEmptyState(
        icon: Icons.error_outline,
        iconColor: AppColors.error,
        title: '지원·근무 현황을 불러오지 못했어요',
        subtitle: '지원자가 있는지 확인하지 못했습니다.',
        action: TextButton(
          onPressed: _isProcessing ? null : _loadApplicants,
          child: const Text('다시 시도'),
        ),
      ),
    );
  }

  /// [R7-P1-2.1] 확인된 권한 없음 — 고장이 아니다.
  ///
  ///   `불러오지 못했어요`(ERROR)도 `지원자가 없습니다`(ZERO)도 아니다.
  ///   둘 다 쓰면 관리자는 다시 시도하거나 지원자가 없다고 믿는다. 실제로는
  ///   볼 자격이 사라진 것이고, 다시 시도해서 열릴 문이 아니다.
  ///   그래서 retry loop 대신 닫기를 준다 — 권한은 이 화면이 되돌릴 수 없다.
  Widget _buildNoPermissionState() {
    return Padding(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 24)),
      child: const AppEmptyState(
        icon: Icons.lock_outline,
        iconColor: AppColors.grey400,
        title: '지원자 정보를 볼 권한이 없습니다',
        subtitle: 'TO 관리 권한이 있는 관리자에게 문의해주세요.',
      ),
    );
  }
}
