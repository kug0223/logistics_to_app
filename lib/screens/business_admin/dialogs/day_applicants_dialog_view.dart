part of 'day_applicants_dialog.dart';

// 당일 명단 대화상자 — 머리·통계·목록·공고/업무 구역·초대 버튼(화면 구성). day_applicants_dialog.dart 에서 나눔(동작 동일).
extension _DayApplicantsView on _DayApplicantsDialogState {
  /// 이 화면이 **무엇을 조회한 범위**인지 머리말이 말한다.
  ///
  ///   공고탭의 인력 현황은 제목에 업무명이 있어 대상이 하나임이 드러난다.
  ///   이 화면은 날짜만 적혀 있어서 「1 공고」인지 「그 날짜의 여러 공고」인지
  ///   알 수 없었다 — 같은 제목·같은 날짜로 두 화면이 다른 모집단을 말했다.
  ///
  ///   세는 기준은 canonical identity 다. 업무 **이름의 종류 수**가 아니라
  ///   `wdId`(없으면 composite) 단위의 업무 건수를 센다 — 같은 업무명이 시간대
  ///   별로 두 건이면 2다.
  ///
  ///   **완전한 결과일 때만 적는다.** `_dayStaffingRows == null` 은 조회 실패
  ///   (UNKNOWN)이므로 `공고 0개` 같은 수를 만들어 내지 않고 날짜만 남긴다.
  ///   `전체` 라는 말은 쓰지 않는다 — 사업장 전체인지 진입 시 좁혀진 범위인지
  ///   이 화면이 단정할 수 없다.
  ///
  /// [R7-P1-2 DEVICE.1I] **본문과 같은 projection 을 센다.**
  ///
  ///   DEVICE.1H 는 `_dayStaffingRows`(filter 이전 raw rows)를 셌다. 그런데
  ///   `_buildGroups` 는 `row.isClosed` 인 모집 단위로 **새 그룹을 세우지
  ///   않는다**(채울 수 없으므로). 그래서 종료된 단위가 섞인 날에는 머리말이
  ///   `공고 8개 · 업무 8개` 라고 하면서 본문에는 2개만 보였다 — 실기기
  ///   9/28·9/30 캡처가 그것이다.
  ///
  ///   제목·머리말 count·요약·본문은 같은 범위를 말해야 한다. 그래서
  ///   `_cachedGroups`(본문이 그리는 바로 그 목록)에서 센다. 새 query 를
  ///   만들지 않고 기존 filtered projection 을 그대로 쓴다.
  ///
  ///   업무 단위는 그룹 하나 = `toId + wdId` 하나다(그룹 키가 그렇게 만들어
  ///   진다). 공고 수는 그 그룹들의 distinct `toId` 다.
  String _headerScopeLabel() {
    final groups = _cachedGroups;
    final toIds = <String>{};
    for (final g in groups) {
      final id = g.toId;
      if (id != null && id.isNotEmpty) toIds.add(id);
    }
    return DayStaffingRow.scopeLabel(
      dateLabel: FormatHelper.formatDateLong(widget.date),
      rowsUnknown: _dayStaffingRows == null,
      postingIds: toIds,
      workUnitCount: groups.length,
    );
  }

  Widget _buildHeader(BuildContext context) {
    return AppModalHeader(
      // [R7-P1-7 §15] `지원명단` → `인력 현황`.
      //   WorkApplicantsDialog는 같은 역할을 `지원자 관리`라고 불렀다. 같은 일을
      //   하는 두 화면이 서로 다른 이름을 갖고 있었고, 어느 쪽도 이 화면이
      //   실제로 하는 일을 담지 못했다 — 여기서는 지원만 보는 게 아니라
      //   확정·초대·계약·서류 후속까지 처리한다.
      title: '지원·근무 현황',
      // [COMMON-TEXT-LAYOUT.28] 좁은 폭에서 다음 줄이 '· 업무 3개' 로 시작했다 — 구분점을 앞 조각에 붙인다.
      // joinParts 는 조각('2026년 9월 29일 (화)')을 한 덩어리로 묶어, 칸보다 길면 Flutter 가 '29|일' 로
      //   강제로 끊었다(320·2.0). phrases 는 구분점을 앞 조각에 붙이는 규칙은 같고, 조각 안 **공백에서만** 줄을 바꾼다.
      subtitle: TextLayout.phrases(_headerScopeLabel()),
      onClose: () => Navigator.pop(context, _hasChanges),
      // [AH-V2-04B] 선택지 기준으로 판단한다. businesses(이름 조회용 전체 목록)로
      //   판단하면 실제 옵션이 1개여도 selector가 떴다.
      //   (Home 부족 진입·노쇼 좌석반납 진입이 businessIds를 좁혀서 넘긴다)
      trailing: widget.businessIds.length > 1
          ? AppSelectField<String>(
              value: _selectedBusinessId,
              hintText: '사업장을 선택하세요',
              sheetTitle: '사업장 선택',
              items: widget.businessIds,
              labelOf: (id) => _bizName(id),
              prefixIcon: Icons.business,
              // [DU520] 긴 사업장 이름이 '강남구 테헤…'로 잘렸다(DU515 r3 B-MULTI) — 이 칸만 낱말 단위로 줄을 넘겨 전부 보인다.
              wrapLabel: true,
              onChanged: (value) {
                if (value != null && value != _selectedBusinessId) {
                  setState(() => _selectedBusinessId = value);
                  // [impl_25] 다른 사업장의 명단이다 — 아래 _load 는 명단을 유지하지 않는다(keepVisible: false).
                  AdminBusinessContext.userPicked(context, value); // [R6 J12] 사용자 선택 = 공용 focus(계정별 저장은 A1)
                  _load(keepVisible: false);
                }
              },
            )
          : null,
    );
  }

  // ── Stats Strip ────────────────────────────────────────────────────────────

  Widget _buildStatsStrip(BuildContext context) {
    // 총 부족 = workDetail별 max(required_i - confirmed_i, 0) 합산
    // aggregate 공식(Σrequired - Σconfirmed)은 과충원 그룹이 다른 그룹 부족을 상쇄하므로 사용 금지
    // [R2.4] 계산식은 _GroupData.shortage 하나다 — 반납 좌석·모집 종료 포함.
    final totalShortage =
        _cachedGroups.fold<int>(0, (acc, g) => acc + g.shortage);
    // 부족은 **실패가 아니라 지금 처리 가능한 미완료**다.
    //   red를 쓰면 NO_SHOW·이체 실패 같은 실제 문제와 같은 무게가 되고,
    //   모집 초기의 정상 상태(아직 아무도 안 뽑음)가 사고처럼 보인다.
    //   red는 실제 문제에 남겨 둔다.
    final shortageColor =
        totalShortage > 0 ? AppColors.warningDark : AppColors.grey500;
    final showBatchToggle = _pendingApps.length >= 2 || _isBatchMode;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.grey200)),
      ),
      // 320·2.0 에서 일괄선택 버튼이 같은 줄 폭을 가져가 세 통계 칸이 좁아졌고, '3|0|건'·'지|원' 처럼
      //   글자 단위로 세로로 쌓였다(고정 영역이 커져 목록 표시 높이도 줄었다). **글자 배율로 나눈 폭이 좁을 때만**
      //   일괄선택을 통계 아래 오른쪽 줄로 내린다 — 통계 셋은 전폭을 쓴다. 넓은 폭(392·1.0 등)은 지금 한 줄 그대로.
      child: LayoutBuilder(builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final stacked = showBatchToggle && constraints.maxWidth / scale < 260;
        final stats = <Widget>[
          // 부족 = 필요한 자리 수 → `명`
          _statCell(context, '부족', totalShortage, shortageColor),
          _statDivider(context),
          // 지원·확정 = 관계 건수 → `건` (같은 사람이 두 공고에 걸칠 수 있다)
          // [UI-SCREEN-CONSISTENCY.1] 지원·확정 수는 사실이다 — 의미색은 처리할 일(부족)에만 남긴다.
          _statCell(context, '지원', _pendingApps.length,
              _pendingApps.isEmpty ? AppColors.grey500 : AppColors.textPrimary,
              unit: '건'),
          _statDivider(context),
          _statCell(context, '확정', _confirmedApps.length,
              _confirmedApps.isEmpty ? AppColors.grey500 : AppColors.textPrimary,
              unit: '건'),
        ];
        // 일괄선택에는 아무 게이트도 없었다.
        //   이 버튼의 bulk 대상은 PENDING 지원자다(일괄 확정·거절).
        //   1명이면 그 사람 카드의 action이 이미 같은 일을 한다.
        //   이미 들어가 있는 동안에는 계속 보여 준다 — `취소`가 여기 있다.
        final toggle = showBatchToggle ? Material(
            color: _isBatchMode
                ? Theme.of(context).primaryColor.withValues(alpha: 0.1)
                : AppColors.grey100,
            borderRadius: BorderRadius.circular(
                ResponsiveHelper.spacing(context, 8)),
            child: InkWell(
              onTap: () {
                // BATCH-STRIP-01: 일괄 확정 진입 시 canManageTo 확인
                if (!_isBatchMode) {
                  if (!_canForSelectedBiz(Perm.manageTo)) {
                    ToastHelper.showWarning('일괄 확정 권한이 없습니다.');
                    return;
                  }
                }
                setState(() {
                  _isBatchMode = !_isBatchMode;
                  if (!_isBatchMode) {
                    _selectedIds.clear();
                  } else {
                    // 다른 모드와 상호 배제
                    _idCardSelectGroupKey = null;
                    _selectedIdCardUserIds.clear();
                    _contractBatchGroupKey = null;
                  }
                });
              },
              borderRadius: BorderRadius.circular(
                  ResponsiveHelper.spacing(context, 8)),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 8),
                  vertical: ResponsiveHelper.spacing(context, 4),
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
          ) : null;
        if (toggle == null) return Row(children: stats);
        if (!stacked) return Row(children: [...stats, _statDivider(context), toggle]);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: stats),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Align(alignment: Alignment.centerRight, child: toggle),
          ],
        );
      }),
    );
  }

  /// 단위를 모집단에 맞춘다.
  ///
  ///   세 셀이 모두 `N명` 이었다. `부족` 은 필요한 **자리 수**라 `명` 이 맞지만
  ///   `지원`·`확정` 은 `_pendingApps`/`_confirmedApps`(= `List<ApplicationModel>`)
  ///   의 길이, 즉 **관계 건수**다. 이 화면은 그 날짜의 여러 공고를 함께 보므로
  ///   한 사람이 두 건을 가질 수 있고, 그때 `2명` 이라고 말하게 된다.
  ///
  ///   수치는 바꾸지 않는다(모집단 재정의 금지). 단위만 사실에 맞춘다.
  Widget _statCell(BuildContext context, String label, int count, Color color,
      {String unit = '명'}) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$count$unit',
              style: ResponsiveHelper.smallStyle(context)
                  .copyWith(fontWeight: FontWeight.bold, color: color)),
          Text(label,
              style:
                  ResponsiveHelper.tinyStyle(context, color: AppColors.grey500)),
        ],
      ),
    );
  }

  Widget _statDivider(BuildContext context) {
    return Container(
      width: 1,
      height: 24,
      color: AppColors.grey200,
      margin: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 8)),
    );
  }

  // ── Body ───────────────────────────────────────────────────────────────────

  /// [DU524] 통계 줄 + 본문. 머리(제목 · 날짜 · 사업장 칸)와 하단을 빼고 남은 칸이 화면 높이의 45% 미만이면(320×640 · 2.0 · 사업장 둘:
  ///   남은 칸 약 203 = 32%, 그중 통계 86 을 빼면 목록이 한 줄 남짓) 통계 줄을 목록 스크롤의 첫 항목으로 옮겨 목록에 칸을 내준다.
  ///   그 밖(390×844 약 66% · 320×640 사업장 하나 약 61%)은 이전과 같은 배치(통계 고정 → 본문)다. 실패 · 빈 상태는 어느 쪽이든 통계 고정.
  ///   통계 값 · 글 · 색 · 크기 · 순서는 같은 위젯 그대로다.
  Widget _buildStatsAndBody(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final stats = _buildStatsStrip(context);
      if (constraints.maxHeight < MediaQuery.sizeOf(context).height * 0.45) {
        final body = _buildBody(context, statsFirst: stats);
        if (body is CustomScrollView) return body;
        return Column(children: [stats, Expanded(child: body)]);
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [stats, Flexible(child: _buildBody(context))],
      );
    });
  }

  Widget _buildBody(BuildContext context, {Widget? statsFirst}) {
    final rows = _dayStaffingRows;
    // [R2.2] 초대만 있는 날도 보여줄 것이 있다 — 관리자가 보낸 초대의 결과다.
    final hasApps = _pendingApps.isNotEmpty ||
        _confirmedApps.isNotEmpty ||
        (_dayInvitations?.isNotEmpty ?? false);

    // [SYSTEM-INTEGRATION-R2] 지원자가 없다고 해서 '할 일이 없다'가 아니다.
    //
    //   Home이 `3명 부족 ›`으로 보낸 화면이 여기서 `지원자 없음`으로 끝나면
    //   관리자는 부족을 보고 들어와 아무것도 하지 못한 채 되돌아간다.
    //   지원서가 0건이어도 모집 단위가 있으면 부족과 `인력 초대`를 보여준다.
    if (!hasApps) {
      if (rows == null) {
        // 조회 실패 — '충원할 것이 없다'로 바꾸지 않는다 (ERROR != ZERO).
        final retry = TextButton(
          onPressed: _load,
          child: const Text('다시 시도'),
        );
        // [DU517] 큰 글자(320×640 · 2.0)에서 안내 글이 본문 칸보다 길어 '다시 시도'가 203px 아래로 밀렸다(DU515 r3 B-FAIL).
        //   큰 글자일 때만 안내 글은 위 칸에서 스크롤하고 '다시 시도'는 그 아래에 고정한다 — 글 · 버튼 · 색은 그대로, 배치만.
        //   기본 글자 크기(배율 1.3 이하)는 이전 배치 그대로다.
        if (MediaQuery.textScalerOf(context).scale(1) > 1.3) {
          return Column(
            children: [
              const Expanded(
                child: AppEmptyState(
                  icon: Icons.error_outline,
                  iconColor: AppColors.error,
                  title: '지원·근무 현황을 불러오지 못했어요',
                  subtitle: '지원자와 부족 인원을 확인할 수 없습니다.',
                ),
              ),
              Padding(
                padding: EdgeInsets.only(
                    bottom: ResponsiveHelper.spacing(context, 8)),
                child: retry,
              ),
            ],
          );
        }
        return Padding(
          padding: const EdgeInsets.all(32),
          child: AppEmptyState(
            icon: Icons.error_outline,
            iconColor: AppColors.error,
            title: '지원·근무 현황을 불러오지 못했어요',
            subtitle: '지원자와 부족 인원을 확인할 수 없습니다.',
            action: retry,
          ),
        );
      }
      if (rows.isEmpty) {
        return const Padding(
          padding: EdgeInsets.all(32),
          child: AppEmptyState(
            icon: Icons.people_outline,
            title: '지원자 없음',
            subtitle: '이 날짜에 지원하거나 확정된 근무자가 없습니다.',
          ),
        );
      }
      // 모집 단위는 있는데 지원자가 없다 — 부족과 충원 CTA를 보여주는 경로.
    }
    return _buildListBody(context, statsFirst: statsFirst);
  }

  Widget _buildListBody(BuildContext context, {Widget? statsFirst}) {
    final groups = _cachedGroups;
    if (groups.isEmpty) {
      return const AppEmptyState(
        icon: Icons.people_outline,
        title: '지원자가 없습니다',
      );
    }

    // 공고별로 묶기 (순서 유지)
    final byTO = <String, List<_GroupData>>{};
    for (final g in groups) {
      byTO.putIfAbsent(g.toKey, () => []).add(g);
    }

    final toKeys = byTO.keys.toList();
    // [NOSHOW-CONTRACT-GUARD] 근태를 몰라 발행을 멈춘 행이 있으면 맨 위에 이유·재시도.
    final notice = _contractAttendanceSuppressed ? 1 : 0;
    if (statsFirst != null) {
      // [DU524] 통계 줄을 목록 첫 항목으로 — 통계는 여백 밖(창 폭 그대로), 묶음 목록은 아래 ListView 와 같은 여백 · 간격 · 항목.
      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: statsFirst),
          SliverPadding(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
            sliver: SliverList.separated(
              itemCount: toKeys.length + notice,
              separatorBuilder: (_, __) =>
                  SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              itemBuilder: (_, i) => i < notice
                  ? ContractAttendanceUnknownNotice(
                      onRetry: _retryContractAttendance,
                      retrying: _contractAttRetrying)
                  : _buildTOSection(context, byTO[toKeys[i - notice]]!),
            ),
          ),
        ],
      );
    }
    return ListView.separated(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      itemCount: toKeys.length + notice,
      separatorBuilder: (_, __) =>
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
      itemBuilder: (_, i) => i < notice
          ? ContractAttendanceUnknownNotice(
              onRetry: _retryContractAttendance,
              retrying: _contractAttRetrying)
          : _buildTOSection(context, byTO[toKeys[i - notice]]!),
    );
  }

  // ── TO Section (공고 헤더 + 업무 서브섹션들) ──────────────────────────────

  Widget _buildTOSection(BuildContext context, List<_GroupData> groups) {
    final first = groups.first;
    final totalPending = groups.fold(0, (s, g) => s + g.pendingApps.length);
    final totalConfirmed = groups.fold(0, (s, g) => s + g.confirmedApps.length);

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 공고 헤더 ──
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 12),
              vertical: ResponsiveHelper.spacing(context, 10),
            ),
            decoration: const BoxDecoration(
              color: AppColors.grey50,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(12),
                topRight: Radius.circular(12),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 5),
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: first.isLongTerm
                        ? AppColors.longTermBg
                        : AppColors.shortTermBg,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: first.isLongTerm
                          ? AppColors.longTermDark.withValues(alpha: 0.3)
                          : AppColors.shortTermDark.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Text(
                    first.isLongTerm ? '장기' : '단기',
                    style: ResponsiveHelper.tinyStyle(
                      context,
                      color: first.isLongTerm
                          ? AppColors.longTermDark
                          : AppColors.shortTermDark,
                    ).copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 8),
                // 320·2.0 에서 공고 제목이 '단…' 으로 말줄임돼 어느 공고인지 사라졌다(제목 말줄임 금지) —
                //   단어 단위로 줄바꿈한다. 오른쪽 통계 Wrap 은 그대로(좁으면 배지가 아래로).
                Expanded(
                  child: Text(
                    TextLayout.keepWords(first.toTitle.isNotEmpty ? first.toTitle : first.workType),
                    style: ResponsiveHelper.subtitleStyle(context)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                // 전체 통계 요약
                // [R7-P4.4E.6B] 이 요약이 줄어들 수 없어 제목과 함께 줄을
                //   넘쳤다(배율 2.0 55px, 지원 120·확정 48 표본 127px).
                //   지원·확정 수는 운영 판단의 근거이므로 감추지 않고
                //   좁아지면 배지를 아래로 내린다.
                // [DU523] 합계 배지는 업무가 둘 이상일 때만 나온다. 배지가 없을 때도 이 칸이 제목(Expanded)과 남은 폭을 반씩 나눠,
                //   제목 칸이 한 낱말보다 좁아져 '야간/상하/차'로 끊겼다(320×640 · 2.0 · DU517 B-MULTI) — 보일 배지가 없으면 칸을 두지 않는다.
                if (groups.length > 1 && (totalPending > 0 || totalConfirmed > 0))
                Flexible(
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    runSpacing: ResponsiveHelper.spacing(context, 2),
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                    // [UI-SCREEN-CONSISTENCY.1] 업무가 하나면 이 합계는 바로 아래 업무 줄과 같은 숫자다.
                    //   같은 값을 두 번 강조하지 않는다 — 업무가 둘 이상(합계가 다를 때)만, 중립색으로.
                    if (totalPending > 0 && groups.length > 1)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        margin: const EdgeInsets.only(left: 4),
                        decoration: BoxDecoration(
                          color: AppColors.grey100,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '지원 $totalPending',
                          style: ResponsiveHelper.tinyStyle(context,
                                  color: AppColors.textSecondary)
                              .copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                    if (totalConfirmed > 0 && groups.length > 1)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        margin: const EdgeInsets.only(left: 4),
                        decoration: BoxDecoration(
                          color: AppColors.grey100,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '확정 $totalConfirmed',
                          style: ResponsiveHelper.tinyStyle(context,
                                  color: AppColors.textSecondary)
                              .copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // ── 업무별 서브섹션 ──
          ...groups.asMap().entries.map((e) {
            final isLast = e.key == groups.length - 1;
            return _buildWorkSubSection(context, e.value,
                isLast: isLast, hasMultipleParts: groups.length > 1);
          }),
        ],
      ),
    );
  }

  // ── Work SubSection (업무별 서브섹션) ──────────────────────────────────────

  Widget _buildWorkSubSection(BuildContext context, _GroupData g,
      {required bool isLast, bool hasMultipleParts = false}) {
    final pendingIds = g.pendingApps.map((a) => a.id).toList();
    final allSelected = pendingIds.isNotEmpty &&
        pendingIds.every((id) => _selectedIds.contains(id));
    final someSelected = pendingIds.any((id) => _selectedIds.contains(id));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── 업무 서브헤더 ──
        GestureDetector(
          onTap: (!_isBatchMode || pendingIds.isEmpty)
              ? null
              : () => setState(() {
                    if (allSelected) {
                      _selectedIds.removeAll(pendingIds);
                    } else {
                      _selectedIds.addAll(pendingIds);
                    }
                  }),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 12),
              vertical: ResponsiveHelper.spacing(context, 8),
            ),
            // [UI-SCREEN-CONSISTENCY.1] 회색 바탕이 이미 업무 줄을 구획한다 — 파란 세로선은 같은 일을 두 번 했다.
            decoration: const BoxDecoration(color: AppColors.grey100),
            child: Row(
              children: [
                if (_isBatchMode && pendingIds.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: AppCheckbox(
                      value: allSelected || someSelected,
                      activeColor: someSelected && !allSelected
                          ? AppColors.grey400
                          : null,
                    ),
                  ),
                // 업무명 + 시간
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        g.workType,
                        style: ResponsiveHelper.bodyStyle(context)
                            .copyWith(fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                      // [COMMON-TEXT-LAYOUT.28] 시간 범위 — 줄을 바꿔야 하면 '~' 뒤에서만('00:00 ~' / '23:30'). 자르지 않는다.
                      Text(
                        TextLayout.range(g.startTime, g.endTime),
                        semanticsLabel: '${g.startTime} ~ ${g.endTime}',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.grey500),
                      ),
                    ],
                  ),
                ),
                // 업무별 통계 배지
                // [R7-P1-2 DEVICE.1H.1] 고정 폭이라 대기 인원이 있는 묶음의
                //   머리줄이 320dp·배율 2.0 에서 6px 넘쳤다. 수치를 지우지 않고
                //   남은 폭 안으로 접는다.
                Flexible(child: _buildGroupStats(context, g)),
              ],
            ),
          ),
        ),

        // ── 대기 중 섹션 ──
        // [R4] Hierarchy: 이미 지원한 대기자를 먼저 검토 → outbound invite는 그 아래
        if (g.pendingApps.isNotEmpty) ...[
          // [CROSS-DOMAIN-R5.3B] 지원서 건수다. 다른 업무를 제안받은 사람은
          //   A(PENDING)와 B(INVITED)로 두 줄에 나타나므로 `명`이 아니다.
          _sectionDivider(
              context, '지원 (${g.pendingApps.length}건)', AppColors.warning),
          Padding(
            padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 8)),
            child: Column(
              children: g.pendingApps
                  .asMap()
                  .entries
                  .map((e) => _buildApplicantCard(context, e.value,
                      isPending: true, index: e.key + 1))
                  .toList(),
            ),
          ),
        ],

        // ── [SYSTEM-INTEGRATION-R2.2] 초대 현황 — 지원 섹션 다음, 초대 CTA 앞 ──
        //   보낸 초대가 어떻게 됐는지 먼저 보이고, 그래도 부족하면 더 보낸다.
        _buildInviteSection(context, g),

        // ── 인력 초대 버튼 — pending 섹션 이후 표시 ──
        // pending 먼저 처리 후 여전히 부족할 때 outbound invite CTA 노출
        // [R5.1] 좌석 반납된 확정자는 정원 계산에서 제외
        // capacity를 **알고 있고 자리가 남은** 경우에만 띄운다.
        //
        //   `!= true`로 두면 UNKNOWN도 통과한다. 인력 현황을 읽지 못한 상태에서
        //   `인력 초대 (N명 부족)`을 띄우는 것은 확인하지 못한 부족을 확인한 것처럼
        //   말하는 것이고, 보내도 수락될 수 없는 초대를 낳을 수 있다.
        //   UNKNOWN일 때는 CTA 대신 `_buildCapacityUnknownNotice`가 선다.
        //
        // [R7-P1R §14] 장기도 여기서 초대할 수 있다.
        //
        //   직전까지는 막아 두었다. 이 화면이 쓰는 contextual 경로가
        //   workEndDate·workDays를 싣지 못해 장기 공고에 하루짜리 지원서를
        //   만들었기 때문이다. 이제 그 두 값을 canonical row가 실어 오고
        //   contextual 생성자가 그대로 전달한다 — 일반 모드(⋮ 메뉴)와
        //   같은 키, 같은 의미다.
        //
        //   그래도 약속 범위를 **모르면** 세우지 않는다. 장기인데
        //   workEndDate가 비어 있으면 하루짜리가 만들어지던 그 상태와
        //   같으므로, 그때는 CTA 대신 다른 경로를 안내한다.
        // [INVITE-TERMINAL] 공개 지원은 자동 마감됐지만 근무 시작 전이라 **인력 초대는
        //   가능한** 단위. 두 행동이 다르다는 것을 말하고 초대만 연다(공개 지원·
        //   대기자 확정을 다시 열지 않는다). 수동 마감·사업장 비활성은 inviteEnded 라
        //   여기 오지 않는다. 장기는 이 화면에서 열지 않는다.
        if (g.toId != null && g.requiredCount > 0 && !g.isLongTerm &&
            g.slotId != null && g.privateInviteShortage > 0)
          Builder(builder: (ctx) {
            if (!_canForSelectedBiz(Perm.manageTo)) {
              return const SizedBox.shrink();
            }
            return _buildPrivateInviteButton(g, g.slotId!);
          }),

        if (g.toId != null && g.requiredCount > 0 &&
            g.capacityState == InviteCapacityState.available &&
            g.shortage > 0)
          Builder(builder: (ctx) {
            if (!_canForSelectedBiz(Perm.manageTo)) {
              return const SizedBox.shrink();
            }
            if (g.isLongTerm) {
              // 약속 범위를 모르면 초대하지 않는다 — 하루짜리가 만들어진다.
              if (g.workEndDate == null) return _buildLongTermInviteHint(ctx);
              return _buildInviteButton(g, null);
            }
            // [R2] slotId는 그룹 자신이 안다. 이전에는 지원서에서 유도해
            //   지원자가 0명인 모집 단위에서 null이 되고 CTA가 사라졌다 —
            //   충원이 가장 필요한 상태에서 충원 수단이 없어지는 경로였다.
            final slotId = g.slotId;
            if (slotId == null) return const SizedBox.shrink();
            return _buildInviteButton(g, slotId);
          }),

        // capacity UNKNOWN — 없는 것처럼 지나가지 않는다.
        //   충원 CTA를 내린 이유를 말해 준다. `부족 0`이라서가 아니라
        //   **읽지 못해서**다 (ERROR != ZERO).
        if (g.toId != null && (g.isLongTerm || g.slotId != null) &&
            g.isCapacityUnknown && _dayStaffingRows == null &&
            _canForSelectedBiz(Perm.manageTo))
          _buildCapacityUnknownNotice(context),

        // ── 확정 섹션 ──
        if (g.confirmedApps.isNotEmpty) ...[
          _sectionDivider(
              context, '확정 (${g.confirmedApps.length}명)', AppColors.success),
          Builder(builder: (ctx) {
            final requestableCount = g.confirmedApps.where((app) {
              final user = _userMap[app.uid];
              if (user == null) return false;
              return IdCardHelper.isRequestable(
                  _idCardStatusMap[user.uid] ?? 'none');
            }).length;
            // 1명이면 bulk UI를 세우지 않는다.
            //   한 사람에게 보낼 요청을 "일괄 처리" 패널로 감싸면, row에도
            //   같은 action이 있어 같은 일이 두 군데서 강하게 보인다.
            //   1명은 개인 카드의 action이 이미 처리한다.
            if (requestableCount < 2) return const SizedBox.shrink();
            return _buildIdCardRequestSection(ctx, g, requestableCount);
          }),
          Builder(builder: (ctx) {
            // [REISSUE-RECOVERY] 세는 것은 **계약서가 없다고 확인된** 확정자다.
            //   조회 실패를 여기 합산하면 가짜 업무가 생기고, 좌석을 반납한
            //   노쇼 건을 합산하면 보내면 안 되는 계약을 권하게 된다.
            //   [NOSHOW-CONTRACT-GUARD] 판정은 행과 같은 `_needsContractIssue` 하나다.
            final noContractCount = g.confirmedApps
                .where(_needsContractIssue)
                .length;
            // 1명이면 개인 카드 action만 — bulk 패널 없음.
            if (noContractCount < 2) return const SizedBox.shrink();
            return _buildContractBatchSection(ctx, g, noContractCount);
          }),
          Padding(
            padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 8)),
            child: Column(
              children: g.confirmedApps
                  .asMap()
                  .entries
                  .map((e) => _buildApplicantCard(context, e.value,
                      isPending: false,
                      isGroupIdCardMode: _idCardSelectGroupKey == g.groupKey,
                      index: e.key + 1,
                      hasMultipleParts: hasMultipleParts,
                      // [CROSS-SLICE-1] 종료된 모집 단위에는 대체충원을 권하지 않는다
                      isRecruitClosed: g.canonicalClosed))
                  .toList(),
            ),
          ),
        ],

        // ── 구분선 (마지막 업무 섹션 제외) ──
        if (!isLast)
          Divider(
            height: 1,
            thickness: 1,
            color: AppColors.border,
            indent: ResponsiveHelper.spacing(context, 12),
            endIndent: ResponsiveHelper.spacing(context, 12),
          )
        else
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
      ],
    );
  }

  /// [UI-SCREEN-CONSISTENCY.1] 구획 제목은 중립색 한 가지다. 지원·확정·초대를 색 세로선과 의미색으로
  ///   나누면 한 화면에 주황·초록·파랑 막대가 겹쳤다 — 구분은 제목 글자가 한다.
  ///   [color] 는 호출부 호환을 위해 받지만 쓰지 않는다.
  Widget _sectionDivider(BuildContext context, String label, Color color) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 12),
        ResponsiveHelper.spacing(context, 10),
        ResponsiveHelper.spacing(context, 12),
        ResponsiveHelper.spacing(context, 4),
      ),
      child: Row(
        children: [
          // [R7-P4.4E.6B] 구분선 라벨이 줄어들 수 없어 배율을 올리면 넘쳤다.
          Expanded(
            child: Text(label,
                style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.textSecondary)
                    .copyWith(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  // ── 인력 초대 버튼 + InviteMethodSheet 라우팅 ─────────────

  Widget _buildInviteButton(_GroupData g, String? slotId) {
    // [R2.4] 같은 계산식 — 이 버튼의 숫자와 열리는 시트의 숫자가 갈라지지 않는다.
    final shortage = g.shortage;
    // pendingCount >= shortage: 현재 대기자 풀로 이론적 부족 충족 가능
    // → 기존 지원자 처리가 운영 우선순위이므로 CTA를 tertiary 약화로 신호.
    // PENDING을 공식 shortage/capacity에서 차감하지 않음 — 시각 강도만 조정.
    // [CROSS-DOMAIN-R5.3B] 여기서만은 **사람 수**로 센다.
    //   "대기자 풀로 부족을 메울 수 있는가"는 사람에 대한 질문이고, 한 사람이
    //   A(PENDING)와 B(INVITED)로 두 건을 갖고 있어도 메울 수 있는 자리는 하나다.
    final isPendingSufficient =
        g.pendingApps.map((a) => a.uid).toSet().length >= shortage;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: isPendingSufficient
          ? TextButton.icon(
              onPressed: () => _openInviteMethod(g, slotId),
              icon: const Icon(Icons.person_add_outlined, size: 16),
              label: Text('근무 초대 ($shortage명 부족)'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.grey600,
                alignment: Alignment.centerLeft,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            )
          : OutlinedButton.icon(
              onPressed: () => _openInviteMethod(g, slotId),
              icon: const Icon(Icons.person_add_outlined, size: 16),
              label: Text('근무 초대 ($shortage명 부족)'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.brand,
                side: const BorderSide(color: AppColors.brand),
                alignment: Alignment.centerLeft,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            ),
    );
  }

  /// [INVITE-TERMINAL] 공개 지원 마감 후 비공개 인력 초대 — 같은 초대 시트를 연다.
  Widget _buildPrivateInviteButton(_GroupData g, String slotId) {
    final shortage = g.privateInviteShortage;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '공개 지원은 마감됐어요 · 근무 시작 전까지 근무 초대는 가능해요',
            style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
          ),
          const SizedBox(height: 4),
          OutlinedButton.icon(
            onPressed: () => _openInviteMethod(g, slotId),
            icon: const Icon(Icons.person_add_outlined, size: 16),
            label: Text('근무 초대 ($shortage명 부족)'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.brand,
              side: const BorderSide(color: AppColors.brand),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
          ),
        ],
      ),
    );
  }

  /// [R7-P1-CORR] 같은 모집 단위의 초대 시트는 하나만 뜬다.
  Future<void> _openInviteMethod(_GroupData g, String? slotId) =>
      ActionGuard.runVoid(
        ActionGuard.keyOf('inviteMethod', [g.toId, slotId, g.wdId]),
        () => _openInviteMethodInner(g, slotId),
      );

  Future<void> _openInviteMethodInner(_GroupData g, String? slotId) async {
    if (!mounted) return;
    // [R2.4] 통계 스트립·초대 CTA와 **같은 값**을 쓴다.
    // [INVITE-TERMINAL] 공개 지원이 자동 마감된 단위의 비공개 초대 CTA 는
    //   공개 부족이 0 이라 그 CTA 가 보여 준 값(privateInviteShortage)을 넘긴다.
    final shortage = g.shortage > 0 ? g.shortage : g.privateInviteShortage;

    // 1. 인력 초대 방식 선택 시트 — State.context 사용 (mounted 보장)
    //
    // 장기는 방식 선택을 건너뛴다.
    //
    //   `근무 가능 인력` 시트(AvailableWorkersBottomSheet)와 그 뒤의
    //   callableGetAvailableWorkers는 slotId를 요구한다. 장기에는 슬롯이
    //   없고, 그 경로가 장기에서 올바른 결과를 주는지 확인되지 않았다.
    //   고를 수 없는 선택지를 보여 주고 눌렀을 때 실패시키지 않는다.
    //
    //   직접 초대는 이제 장기 약속 범위를 그대로 싣는다(§14).
    final String choice;
    if (slotId == null) {
      choice = 'direct';
    } else {
      final picked = await DialogHelper.showSheet<String>(
        context,
        builder: (ctx) => InviteMethodSheet(
          workType: g.workType,
          date: widget.date,
          startTime: g.startTime,
          endTime: g.endTime,
          shortage: shortage,
        ),
      );
      if (!mounted || picked == null) return;
      choice = picked;
    }
    if (!mounted) return;
    // [PERF-P8] 초대 문구에 사업장명이 들어간다 — 사업장 문서를 받는 중이면 기다리게 한다.
    if (!_businessesReadyOrHint()) return;

    // 사업장명 취득
    final biz = _businesses.where((b) => b.id == _selectedBusinessId)
        .isNotEmpty
        ? _businesses.firstWhere((b) => b.id == _selectedBusinessId)
        : (_businesses.isNotEmpty ? _businesses.first : null);
    final businessName = biz?.name ?? '';

    if (choice == 'availability' && slotId != null) {
      // 2a. 근무 가능 인력 시트 — 슬롯이 있는 단기 전용이다.
      if (!mounted) return;
      await DialogHelper.showSheet<void>(
        context,
        isScrollControlled: true,
        builder: (ctx) => AvailableWorkersBottomSheet(
          toId: g.toId!,
          slotId: slotId,
          workDetailId: g.workDetailId,
          businessId: _selectedBusinessId ?? '',
          date: widget.date,
          workType: g.workType,
          startTime: g.startTime,
          endTime: g.endTime,
          requiredCount: g.requiredCount,
          // 반납 좌석을 뺀 값 — 이 시트 헤더의 `확정 N · 부족 M`이
          //   방금 누른 `인력 초대 (M명 부족)` 버튼과 어긋나지 않게 한다.
          confirmedCount: g.seatedConfirmed,
          // 초대는 `대기`를 올리는 writer 다. 이 화면도,
          //   이 화면을 연 공고 카드도 그걸 모르고 있었다 — 아래 `_hasChanges`
          //   가 닫힐 때 카드의 `onChanged()` 와 Home 알림을 깨운다.
          onInviteSucceeded: () {
            if (!mounted) return;
            // [ISG2-REFRESH] 같은 공용 식을 쓴다.
            final outcome = inviteSheetOutcome(anySucceeded: true);
            if (outcome.propagate) _hasChanges = true;
            if (outcome.reload) _load();
          },
        ),
      );
    } else if (choice == 'direct') {
      // 2b. 직접 초대 다이얼로그 (contextual mode — 날짜·슬롯 재선택 없음)
      if (!mounted) return;
      // 다이얼로그는 닫힌 이유를 돌려준다 —
      //   그동안 `<void>` 로 받아 버리고 있었다.
      // [E1-AMBIGUOUS-INVITE] bool → InviteDialogResult(sent/canceled/unconfirmed).
      final invited = await showDialog<InviteDialogResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => InviteWorkerDialog.contextual(
          toId: g.toId!,
          businessId: _selectedBusinessId ?? '',
          businessName: businessName,
          date: widget.date,
          slotId: slotId,
          workType: g.workType,
          startTime: g.startTime,
          endTime: g.endTime,
          // [R7-P1R §14] 장기면 약속 범위를 함께 넘긴다 — 없으면 단기다.
          workEndDate: g.workEndDate,
          workDays: g.workDays.isEmpty ? null : g.workDays,
        ),
      );
      // [ISG2-REFRESH] 네 결과 판단은 `inviteDialogOutcome` 한 곳이 한다 —
      //   같은 규칙을 화면마다 다시 적지 않는다.
      if (!mounted) return;
      // [E1-AMBIGUOUS-INVITE] 불명확하게 닫혔으면 대상 지원서를 다시 읽어
      //   **저장이 확인된 경우에만** 상위로 전파한다.
      final resolved = await InviteSaveVerifier.resolve(
          inviteDialogOutcome(invited),
          businessId: _selectedBusinessId ?? '');
      if (!mounted) return;
      InviteSaveVerifier.announceClose(resolved.check);
      final outcome = resolved.outcome;
      if (outcome.propagate) _hasChanges = true;
      if (outcome.reload) await _load();
    }
  }

  // ── Applicant Card ─────────────────────────────────────────────────────────
}
