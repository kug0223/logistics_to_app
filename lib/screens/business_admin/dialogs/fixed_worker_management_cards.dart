part of 'fixed_worker_management_dialog.dart';

// 명단 · 카드 · 띠 · 칩 · 행동 시트 행 위젯.
extension _FwCards on _FixedWorkerManagementDialogState {
  /// 목록 위 내용(날짜 머리 · 통계 · 만료 임박 띠 · 검색) — 이전 build 의 고정 칸 위젯 · 순서 · 조건 그대로.
  ///   기본 글자 크기 · 로딩 · 조회 실패 · 빈 상태에서는 머리 아래 고정 칸으로, 큰 글자 명단에서는 목록 스크롤의 첫 칸([_scrollWithTop])으로 쓴다.
  List<Widget> _buildTopArea(BuildContext context) => <Widget>[
        // 날짜 모드 서브헤더
        if (_isDateMode) _buildDateModeSubHeader(context),

        // 통계 바
        _buildStatsBar(context),

        // 계약 만료 임박 경고 배너
        if (!_isDateMode && (!isLoading || _keepRowsWhileLoading))
          Builder(builder: (context) {
            final expiring = _expiringWorkers;
            return expiring.isNotEmpty
                ? _buildExpiringWarningBanner(context, expiring.length)
                : const SizedBox.shrink();
          }),

        // 검색바
        Padding(
          padding: EdgeInsets.fromLTRB(
            ResponsiveHelper.spacing(context, 16),
            ResponsiveHelper.spacing(context, 8),
            ResponsiveHelper.spacing(context, 16),
            0,
          ),
          child: AppSearchBar(
            controller: _searchController,
            hintText: '이름으로 검색...',
            padding: EdgeInsets.zero,
          ),
        ),
      ];

  /// 헤더
  Widget _buildHeader(BuildContext context, ThemeData theme) {
    return AppModalHeader(
      title: '고정근무자 관리',
      onClose: () {
        FocusScope.of(context).unfocus();
        Navigator.pop(context);
      },
      trailing: _showBusinessSelector ? _buildBusinessDropdown(context) : null,
    );
  }

  /// 사업장 선택 드롭다운
  Widget _buildBusinessDropdown(BuildContext context) {
    return AppSelectField<String>(
      value: _selectedBusinessId,
      hintText: '사업장을 선택하세요',
      sheetTitle: '사업장 선택',
      items: _businessIds,
      labelOf: (id) => _businessNameMap[id] ?? id,
      prefixIcon: Icons.business,
      onChanged: (value) {
        if (value != null && value != _selectedBusinessId) {
          _selectBusiness(value);
          _searchController.clear();
          AdminBusinessContext.userPicked(context, value); // [R6 J12] 사용자 선택 = 공용 focus(계정별 저장은 A1)
          _loadFixedWorkers();
        }
      },
    );
  }

  Widget _buildStatChip(BuildContext context, String label, int count, Color color) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 6),
              vertical: ResponsiveHelper.spacing(context, 2),
            ),
            decoration: BoxDecoration(
              color: AppColors.grey100,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$count',
              style: ResponsiveHelper.tinyStyle(context, color: color).copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 빈 상태
  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.people_outline,
            size: ResponsiveHelper.iconSize(context, 64),
            color: AppColors.grey300,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          Text(
            '고정근무자가 없습니다',
            style: ResponsiveHelper.subtitleStyle(context, color: AppColors.textSecondary),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          Text(
            '장기 공고에서 지원자를 확정하면\n이곳에 표시됩니다',
            textAlign: TextAlign.center,
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }

  /// 조회 실패 — 빈 상태 문구로 쓰지 않는다. 고정근무자가 있는지 확인하지 못했다(O002 · O003 조회 실패와 같은 아이콘 · 색 · 버튼).
  ///   큰 글자(배율 1.3 초과)에서는 안내가 본문 칸보다 길다 — 안내는 위 칸에서 스크롤하고 다시 시도 버튼은 그 아래에 고정한다(O002 DU517 과 같은 배치).
  Widget _buildLoadErrorState(BuildContext context) {
    final big = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final retry = TextButton(
      onPressed: _loadFixedWorkers,
      child: const Text('다시 시도'),
    );
    final info = AppEmptyState(
      icon: Icons.error_outline,
      iconColor: AppColors.error,
      title: '고정근무자 목록을 불러오지 못했어요',
      action: big ? null : retry,
    );
    if (!big) return info;
    return Column(
      children: [
        Expanded(child: info),
        Padding(
          padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
          child: retry,
        ),
      ],
    );
  }

  /// 같은 사업장 재조회 실패 안내 — O003 새로고침 실패 띠의 글 · 면 · 아이콘 · 다시 시도(기존 읽기) + 이 창 만료 띠의 적응 행(좁으면 버튼 아래).
  Widget _buildStaleNotice(BuildContext context) {
    const notice = '최신 정보를 불러오지 못했어요. 아래는 이전에 받은 내용입니다.';
    return Container(
      padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 12), vertical: ResponsiveHelper.spacing(context, 8)),
      decoration: BoxDecoration(color: AppColors.warningBg, borderRadius: BorderRadius.circular(8)),
      child: AdaptiveActionRow(
        minRowWidth: 260,
        gap: ResponsiveHelper.spacing(context, 8),
        leading: Row(children: [
          const Icon(Icons.sync_problem, size: 16, color: AppColors.warningDark),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(TextLayout.keepWords(notice),
                semanticsLabel: notice, style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark)),
          ),
        ]),
        actions: [TextButton(onPressed: isLoading ? null : _loadFixedWorkers, child: const Text('다시 시도'))],
      ),
    );
  }

  /// 근무자 목록
  /// 이전 명단(같은 사업장 재조회 실패)이면 안내를 목록과 같은 스크롤의 첫 항목으로 둔다 — 좁은 창에서도 고정 칸을 늘리지 않는다.
  Widget _buildWorkerList(BuildContext context) {
    final workers = _filteredFixedWorkers;
    final stale = _showingStale ? _buildStaleNotice(context) : null;

    if (workers.isEmpty) {
      final none = Center(
        child: Padding(
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 32)),
          child: Text(
            _searchQuery.isEmpty ? '고정근무자가 없습니다' : '"$_searchQuery" 검색 결과가 없습니다',
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        ),
      );
      if (stale == null) return none;
      return ListView(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
        children: [stale, none],
      );
    }

    if (!_isDateMode) {
      return ListView.separated(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
        itemCount: workers.length + (stale == null ? 0 : 1),
        separatorBuilder: (_, __) => SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        itemBuilder: (context, index) => stale == null ? _buildWorkerCard(workers[index]) : (index == 0 ? stale : _buildWorkerCard(workers[index - 1])),
      );
    }

    // 날짜 모드: 해당날 관련자 / 비관련자 분리
    final active = workers.where((w) {
      final s = _getWorkerDayStatus(w.application);
      return s != _WorkerDayStatus.notWorkingDay && s != _WorkerDayStatus.notInPeriod;
    }).toList();
    final inactive = workers.where((w) {
      final s = _getWorkerDayStatus(w.application);
      return s == _WorkerDayStatus.notWorkingDay || s == _WorkerDayStatus.notInPeriod;
    }).toList();

    return ListView(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      children: [
        if (stale != null) Padding(padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)), child: stale),
        if (active.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 24)),
            child: Center(
              child: Text('이 날 근무 예정인 계약직이 없습니다',
                  style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary)),
            ),
          ),
        ...active.map((w) => Padding(
              padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
              child: _buildWorkerCard(w),
            )),
        if (inactive.isNotEmpty) ...[
          Padding(
            padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 8)),
            child: Row(children: [
              const Expanded(child: Divider()),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 8)),
                // 보는 날은 달력에서 고른 날이다(오늘이 아닐 수 있다) — '선택일 비근무' · 중립 읽기 글 textSecondary(이전 grey400 · 감사143 :64). 인원 집계식 그대로.
                child: Text('선택일 비근무 (${inactive.length}명)',
                    style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary)),
              ),
              const Expanded(child: Divider()),
            ]),
          ),
          ...inactive.map((w) => Padding(
                padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
                // 카드 전체를 흰 70% 로 덮던 필터를 뺐다 — 이름 · 기간 · 날짜는 읽어야 할 정보다(감사137 §4).
                //   비근무는 위 구역 이름과 카드의 날짜 배지(비근무일 · 계약기간 외)로 구별한다. 카드 탭(행동 시트)은 그대로.
                child: _buildWorkerCard(w),
              )),
        ],
      ],
    );
  }

  /// 큰 글자 명단 — 목록 위 내용([top] · 창 폭 그대로)을 목록과 같은 스크롤의 첫 칸으로 두고, 그 아래에 [list](= [_buildWorkerList])의
  ///   여백 · 항목 공급자를 그대로 잇는다(카드 · 구역 · 간격 · 순서 · 지연 생성 같음 — 지원자 창 DU524 CustomScrollView 와 같은 꼴). 검색 결과 없음 글은 한 칸이다.
  Widget _scrollWithTop(List<Widget> top, Widget list) {
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: Column(mainAxisSize: MainAxisSize.min, children: top)),
        if (list is ListView)
          SliverPadding(
            padding: list.padding ?? EdgeInsets.zero,
            sliver: SliverList(delegate: list.childrenDelegate),
          )
        else
          SliverToBoxAdapter(child: list),
      ],
    );
  }

  /// 근무자 카드
  Widget _buildWorkerCard(_FixedWorkerItem item) {
    final app = item.application;
    final user = item.user;
    // 동명이인이 있으면 이름만으로는 어느 근무자인지 알 수 없다.
    final name = user?.nameWithPersonNo ?? '이름 없음';

    final hasResignRequest = app.resignStatus == AppStatus.pending;
    final hasTerminationRequest = app.terminationStatus == AppStatus.pending;

    // 날짜 모드 상태
    final dayStatus = _isDateMode ? _getWorkerDayStatus(app) : null;
    final hasPendingRequest = dayStatus == _WorkerDayStatus.leavePending ||
        dayStatus == _WorkerDayStatus.extraWorkPending;

    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 2,
      shadowColor: AppColors.shadow08,
      child: InkWell(
        onTap: () => _showWorkerActions(item),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
          child: Column(
            children: [
              // 해지/퇴사 요청 중 배너 (날짜 모드 포함 항상 표시)
              if (hasResignRequest || hasTerminationRequest)
                _buildStatusBanner(app, hasResignRequest, hasTerminationRequest),

              // 계약서 서명 대기 배너 (연장 후 근무자 미서명)
              // 이미 끝난 관계에는 처리할 계약이 없다.
              //   status 는 CONTRACT_PENDING 으로 남지만(이력), 기간이
              //   지났으면 관리자가 할 일은 사라진다. 끝난 일을 할 일로
              //   계속 띄우면 실제 할 일이 묻힌다.
              if (app.status == AppStatus.contractPending &&
                  app.occupiesSeatOn(AppClock.now()))
                _buildContractPendingBanner(context),

              // 계약 결정 배너 (곧 종료 또는 이미 만료 · 미결정) — 리스트 모드에서만
              //   예전 지역 판정은 diff >= 0 이라 종료일이 지나는 순간
              //   배너가 꺼졌다. action 은 살아 있는데 신호만 사라진 것이다.
              //   제안을 보낸 뒤에는 "응답 대기"다 — 관리자에게 같은
              //   결정을 또 하라고 말하지 않는다.
              if (!_isDateMode &&
                  _waitingProposalOldAppIds.contains(app.id))
                _buildWaitingProposalBanner(context),
              if (!_isDateMode &&
                  needsManagerRenewalAction(
                      app,
                      FormatHelper.toKstDate(AppClock.now()),
                      _waitingProposalOldAppIds))
                _buildRenewalBanner(context, app, item.user),

              // 계약 갱신 결정 완료 배너 (날짜 모드 포함 항상 표시)
              if (app.renewalDecision != null)
                _buildRenewalDecisionBanner(context, app),

              // 기본 정보
              _buildCardInfoLine(context, dayStatus,
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 이름 · 성별/나이 — 한 줄에 안 들어가면 성별/나이가 다음 줄로(이전 Row 는 넘쳤다).
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: ResponsiveHelper.spacing(context, 6),
                          children: [
                            Text(
                              name,
                              style: ResponsiveHelper.bodyStyle(context).copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            if (user?.gender != null)
                              Text(
                                '${user?.gender ?? ''}${user?.age != null ? ' · ${user?.age}세' : ''}',
                                style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                              ),
                          ],
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                        // 업무 정보
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 업무 아이콘
                            if (item.workTypeIcon != null)
                              WorkTypeIcon.buildWithBackground(
                                iconString: item.workTypeIcon!,
                                iconColor: item.workTypeColor,
                                backgroundColor: item.workTypeBackgroundColor,
                                size: 12,
                                containerSize: 20,
                              )
                            else
                              Icon(
                                Icons.work_outline,
                                size: ResponsiveHelper.iconSize(context, 14),
                                color: AppColors.textSecondary,
                              ),
                            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                            Flexible(child: Text(
                              app.selectedWorkType,
                              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
                            )),
                          ],
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                        // 요일 (별도 Row) — [DU551] 말줄임 없이 쉼표 뒤에서 줄을 바꾼다(말줄임은 어느 요일인지 숨겼다).
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.calendar_today_outlined,
                              size: ResponsiveHelper.iconSize(context, 12),
                              color: AppColors.textTertiary,
                            ),
                            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                            Flexible(
                              child: Text(
                                _formatWorkDays(app.workDays),
                                // 요일 · 기간은 읽어야 할 정보다 — grey500(흰 2.68) → 중립 읽기 글 textSecondary(감사143 :64 · disabled 면제 아님).
                                style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                        // 시작일: 희망시작일 우선(+확정일 보정), 종료일: 퇴사일 우선
                        //
                        // 여기가 두 가지로 틀려 있었다.
                        //
                        //   ① 아래 Text 가 `DateFormat('M/d')` 로 찍었다. 그것은
                        //      DateTime 자신의 zone 으로 찍는다 — UTC 기기에서
                        //      `9/9 KST` 가 `9/8`, `9/22 KST` 가 `9/21` 이 된다.
                        //      실기기 화면이 정확히 `9/8~9/21` 이었다.
                        //      바로 아래 D-day 계산은 이미 `toKstDate` 를 쓰고
                        //      있었다 — 한 블록에서 두 달력을 함께 쓴 셈이다.
                        //
                        //   ② 시작일에 **확정일 보정이 빠져** 있었다. 같은 약속을
                        //      인력 현황은 `9/16~`, 여기는 `9/9~` 로 말했다.
                        //      판정식은 `app.effectiveStartDate` 하나다.
                        Builder(builder: (_) {
                          final effectiveStartDate = app.effectiveStartDate;
                          final effectiveEndDate = app.effectiveEndDate;
                          int? daysLeft;
                          // 종료가 발효되기 전까지는 남은 일수를 보여준다 —
                          // 승인된 해지도 D 까지는 "며칠 남았는지"가 정보다.
                          if (effectiveEndDate != null &&
                              !app.isExitEffectiveNow) {
                            final todayOnly = AppClock.now();
                            final today = FormatHelper.toKstDate(todayOnly);
                            final end = FormatHelper.toKstDate(effectiveEndDate);
                            final diff = end.difference(today).inDays;
                            if (diff >= 0) daysLeft = diff;
                          }
                          // 기간과 D-day 칩이 한 줄에 안 들어가면 칩을 다음 줄에 둔다(이전 Row 는 넘쳤다).
                          return Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: ResponsiveHelper.spacing(context, 5),
                            runSpacing: 2,
                            children: [
                              Text(
                                '${FormatHelper.formatDateShort(effectiveStartDate)} ~ '
                                '${effectiveEndDate != null ? FormatHelper.formatDateShort(effectiveEndDate) : '미정'}',
                                // 기간도 위 요일과 같은 중립 읽기 글.
                                style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary),
                              ),
                              if (daysLeft != null) _buildDDayChip(context, daysLeft),
                            ],
                          );
                        }),
                      ],
                    ),
              ),

              // 날짜 모드: 대기 요청 인라인 승인/거절
              if (hasPendingRequest) _buildPendingActions(context, app),
            ],
          ),
        ),
      ),
    );
  }

  /// 카드 기본 정보 줄 — 일반 모드: 이전 Row 그대로(정보 + 더보기 아이콘). 날짜 모드: 정보와 날짜 배지를 Wrap 으로 —
  ///   넉넉하면 이전처럼 배지가 오른쪽(세로 가운데), 좁거나 글자가 크면 정보 아래 줄로(이전 Row 는 정보 칸을 좁혀 이름 · 업무 줄이 넘쳤다).
  Widget _buildCardInfoLine(BuildContext context, _WorkerDayStatus? dayStatus, Widget info) {
    if (dayStatus == null) {
      return Row(children: [
        Expanded(child: info),
        Icon(Icons.chevron_right, color: AppColors.grey400, size: ResponsiveHelper.iconSize(context, 24)),
      ]);
    }
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: ResponsiveHelper.spacing(context, 8),
        runSpacing: ResponsiveHelper.spacing(context, 8),
        children: [info, _buildDayStatusBadge(context, dayStatus)],
      ),
    );
  }

  /// 상태 배너
  /// 반복 카드의 해지 · 퇴사 안내 — 넓은 주의 띠(옅은 빨강 · 노랑 면)를 중립 면(흰 · 선) · 회색 아이콘으로 낮추고,
  ///   실제 상태(…요청중)만 작은 짝 칩([_statusChip])으로 둔다. 자동 처리까지 남은 일수 · 예정일 안내는 칩 아래 본문으로 그대로 보인다
  ///   (낱말 그대로 · 한 줄 괄호를 칩/본문 두 줄로 나눴다) — 같은 창 계약 처리 필요 띠(J8 · DU536)와 같은 꼴. bgColor · textColor 는 칩의 짝 색이다.
  Widget _buildStatusBanner(ApplicationModel app, bool hasResignRequest, bool hasTerminationRequest) {
    Color bgColor;
    Color textColor;
    IconData icon;
    String statusText;
    String detailText;

    if (hasTerminationRequest) {
      bgColor = AppColors.errorBg;
      textColor = AppColors.errorDark;
      icon = Icons.cancel_outlined;
      final requestedAt = app.terminationRequestedAt;
      final daysLeft = () {
        if (requestedAt == null) return 0;
        final t = FormatHelper.toKstDate(AppClock.now());
        final r = FormatHelper.toKstDate(requestedAt);
        return (3 - t.difference(r).inDays).clamp(0, 3);
      }();
      statusText = '계약해지 요청중';
      detailText = daysLeft > 0 ? '$daysLeft일 후 자동 해지' : '오늘 자동 해지';
    } else {
      bgColor = AppColors.warningBg;
      textColor = AppColors.warningDark;
      icon = Icons.exit_to_app;
      // 소급 요청은 자동 승인되지 않는다 — 일정은 서버와 같은 식으로 정한다.
      final plan = ResignAutoApproval.of(
        requestedAt: app.resignRequestedAt,
        requestDate: app.resignRequestDate,
        now: AppClock.now(),
      );
      statusText = '퇴사 요청중';
      detailText = plan.adminBannerText;
    }

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 16), color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _statusChip(context, statusText, bgColor, textColor),
                Text(
                  detailText,
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textPrimary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 카드 띠의 작은 상태 칩 — 계약 처리 필요 칩(J8 · DU536)과 같은 여백 · 모서리 · 글 굵기 · 짝 색(옅은 면 + 진한 글).
  ///   글은 낱말 사이에서만 줄을 바꾼다(읽는 이름은 원문). 칩 폭은 글 폭이다(부모가 늘리지 않는다 — 해지 · 퇴사 띠 Column(start) · 만료 띠 Flexible).
  Widget _statusChip(BuildContext context, String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        TextLayout.keepWords(label),
        semanticsLabel: label,
        style: ResponsiveHelper.smallStyle(context, color: fg).copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }

  /// 계약 만료 임박 경고 배너
  Widget _buildExpiringWarningBanner(BuildContext context, int count) {
    final label = '계약 만료 임박 $count명 (D-15 이내)';
    return Container(
      margin: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 8),
        ResponsiveHelper.spacing(context, 16),
        0,
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
      ),
      // 좁거나 글자가 크면 안내를 위에, 일괄 연장을 그 아래 오른쪽에 둔다(O002 · O003 띠와 같은 공용 배치). 넉넉하면 이전 한 줄 그대로.
      child: AdaptiveActionRow(
        minRowWidth: 260,
        gap: ResponsiveHelper.spacing(context, 8),
        leading: Row(children: [
          Icon(
            Icons.event_busy,
            color: AppColors.warningDark,
            size: ResponsiveHelper.iconSize(context, 18),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              TextLayout.keepWords(label),
              semanticsLabel: label,
              style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ]),
        actions: [
          TextButton(
            onPressed: isLoading || _showingStale ? null : _batchExtendExpiringWorkers,
            style: TextButton.styleFrom(
              foregroundColor: AppColors.brand,
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 12),
                vertical: ResponsiveHelper.spacing(context, 6),
              ),
              // 받는 자리 최소 48×48 — 글자 줄 높이 · 여백에 기대지 않고 최소 크기를 명시한다(모양 · 색 · 자리 · 동작 그대로).
              minimumSize: const Size(48, 48),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '일괄 연장',
              style: ResponsiveHelper.smallStyle(context, color: _showingStale ? AppColors.textDisabled : AppColors.brand)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRenewalBanner(BuildContext context, ApplicationModel app, UserModel? user) {
    // needsRenewalDecision()은 actualResignDate ?? workEndDate로 판단하므로
    // workEndDate가 null이어도 true를 반환할 수 있음 → workEndDate! NPE 방지
    final endDate = app.actualResignDate ?? app.workEndDate;
    if (endDate == null) return const SizedBox.shrink();
    final today = AppClock.now();
    final todayOnly = FormatHelper.toKstDate(today);
    final endOnly = FormatHelper.toKstDate(endDate);
    final daysLeft = endOnly.difference(todayOnly).inDays;
    final title = daysLeft < 0
        ? '계약 만료 · 결정 필요 — ${-daysLeft}일 지남 (${FormatHelper.formatDateShort(endDate)})'
        : '계약 만료 D-$daysLeft (${FormatHelper.formatDateShort(endDate)})';

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        // 만료 결정 띠 — 넓은 주의 면을 중립 면(흰 · 선) · 회색 아이콘으로 낮추고 만료 상태 줄만 작은 짝 칩으로(글 · 날짜 · 연장/종료 그대로).
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.event_note, size: ResponsiveHelper.iconSize(context, 14), color: AppColors.grey600),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              // 큰 글자에서 한 줄에 다 안 들어가면 낱말 단위로 줄을 바꾼다(이전에는 오른쪽으로 넘쳤다).
              // 상태 줄 = 작은 짝 칩(글 폭만큼 · Flexible — 넘치면 칩 안에서 낱말 단위로 줄바꿈 · 위 DU538 그대로).
              Flexible(
                child: _statusChip(context, title, AppColors.warningBg, AppColors.warningDark),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          Row(
            children: [
              Expanded(
                child: _actionButton(
                  context,
                  label: '연장',
                  icon: Icons.autorenew,
                  bgColor: _showingStale ? AppColors.disabledBackground : AppColors.brand,
                  textColor: _showingStale ? AppColors.textDisabled : AppColors.textOnDark,
                  onTap: _showingStale ? null : () => _showRenewalDecisionDialog(app, user, extend: true),
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: _actionButton(
                  context,
                  label: '종료',
                  icon: Icons.stop_circle_outlined,
                  bgColor: Colors.transparent,
                  textColor: _showingStale ? AppColors.textDisabled : AppColors.textSecondary,
                  onTap: _showingStale ? null : () => _showRenewalDecisionDialog(app, user, extend: false),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 계약 처리 필요 배너 (CONTRACT_PENDING — 계약서 미작성 또는 서명 미완료)
  // 계약서 존재 여부에 따라 "미작성"/"서명대기"가 다르지만, 이 화면에서는
  //        계약 문서 상태를 별도 로드하지 않으므로 두 케이스를 포괄하는 문구를 사용한다.
  Widget _buildContractPendingBanner(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 10),
        vertical: ResponsiveHelper.spacing(context, 7),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(Icons.draw_outlined, size: ResponsiveHelper.iconSize(context, 14), color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '계약 처리 필요',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  '계약서를 작성하거나 계약 진행 상태를 확인해 주세요.',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textPrimary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 남은 계약일수 D-day 배지
  Widget _buildDDayChip(BuildContext context, int daysLeft) {
    final Color color;
    final Color bg;
    final Color line;
    if (daysLeft <= 7) {
      color = AppColors.errorDark; bg = AppColors.errorBg; line = AppColors.errorDark.withValues(alpha: 0.5);
    } else if (daysLeft <= 15) {
      color = AppColors.warningDark; bg = AppColors.warningBg; line = AppColors.warningDark.withValues(alpha: 0.5);
    } else if (daysLeft <= 30) {
      color = AppColors.textSecondary; bg = AppColors.grey100; line = AppColors.border;
    } else {
      color = AppColors.textSecondary; bg = AppColors.grey100; line = AppColors.border;
    }
    final label = daysLeft == 0 ? 'D-Day' : 'D-$daysLeft';

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 5),
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: line),
      ),
      child: Text(
        label,
        style: ResponsiveHelper.tinyStyle(context, color: color)
            .copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }

  Widget _actionButton(
    BuildContext context, {
    required String label,
    required IconData icon,
    required Color bgColor,
    required Color textColor,
    required VoidCallback? onTap,
  }) {
    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        // 받는 자리 최소 높이 48 — 글자 줄 높이 · 여백에 기대지 않는다. 폭은 부모 칸이 정한다 · 색 · 글 · 동작 그대로(연장 · 종료 두 곳만 이 함수를 쓴다).
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 8)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: ResponsiveHelper.iconSize(context, 14), color: textColor),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              Text(label, style: ResponsiveHelper.smallStyle(context, color: textColor)
                  .copyWith(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }

  /// 하단 버튼
  Widget _buildBottomBar(BuildContext context) {
    return AppModalFooter(
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton(
          onPressed: () {
            FocusScope.of(context).unfocus();
            Navigator.pop(context);
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.grey600,
            side: const BorderSide(color: AppColors.grey300),
            padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 14)),
          ),
          child: const Text('닫기'),
        ),
      ),
    );
  }

  /// 근무 요일 포맷
  String _formatWorkDays(List<String>? workDays) {
    if (workDays == null || workDays.isEmpty) return '매일';
    if (workDays.length == 7) return '매일';
    return workDays.join(', ');
  }

  /// 액션 아이템 빌더
  Widget _buildActionItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _showingStale ? null : () { if (!_showingStale) onTap(); },
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 8),
            vertical: ResponsiveHelper.spacing(context, 12),
          ),
          child: Row(
            children: [
              Container(
                padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
                decoration: BoxDecoration(
                  color: _showingStale ? AppColors.disabledBackground : color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: _showingStale ? AppColors.textDisabled : color, size: ResponsiveHelper.iconSize(context, 22)),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 14)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: ResponsiveHelper.bodyStyle(context).copyWith(
                        fontWeight: FontWeight.w600, color: _showingStale ? AppColors.textDisabled : null,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: AppColors.grey400,
                size: ResponsiveHelper.iconSize(context, 20),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
