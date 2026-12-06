part of 'work_applicants_dialog.dart';

// 업무별 지원자 대화상자 — 닫기 줄·갱신 실패 띠·명단·업무 구역·초대 행·신분증 요청·계약 일괄 구역. work_applicants_dialog.dart 에서 나눔(동작 동일).
extension _WorkApplicantsList on _WorkApplicantsDialogState {
  /// 권한 없음 상태의 하단 바 — 닫기만 남긴다.
  Widget _buildCloseOnlyBar(BuildContext context) {
    return AppModalFooter(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: () => Navigator.pop(
              context,
              _dialogResult,
            ),
            child: Text('닫기',
                style:
                    ResponsiveHelper.bodyStyle(context, color: AppColors.grey600)),
          ),
        ],
      ),
    );
  }

  /// [R7-P1-2] 새로고침 실패 — 명단은 남기고 낡았다는 사실만 알린다.
  Widget _buildRefreshFailedBanner(BuildContext context) {
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.sync_problem, size: 16, color: AppColors.warningDark),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              '최신 정보를 불러오지 못했어요. 아래는 이전에 받은 내용입니다.',
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.warningDark),
            ),
          ),
          TextButton(
            onPressed: _isProcessing ? null : _loadApplicants,
            child: const Text('다시 시도'),
          ),
        ],
      ),
    );
  }

  /// 지원자 목록: 별표시 먼저 → 주간 근무 적은 순 → 이름순
  List<Map<String, dynamic>> _sortedPending(List<Map<String, dynamic>> pending) {
    final sorted = List<Map<String, dynamic>>.from(pending);
    sorted.sort((a, b) {
      final aApp = a['application'] as ApplicationModel;
      final bApp = b['application'] as ApplicationModel;
      final aUser = a['user'] as UserModel?;
      final bUser = b['user'] as UserModel?;

      final aStarred = _starredIds.contains(aApp.id) ? 0 : 1;
      final bStarred = _starredIds.contains(bApp.id) ? 0 : 1;
      if (aStarred != bStarred) return aStarred.compareTo(bStarred);

      final aCount = _weeklyWorkCountMap[aUser?.uid ?? ''] ?? 0;
      final bCount = _weeklyWorkCountMap[bUser?.uid ?? ''] ?? 0;
      if (aCount != bCount) return aCount.compareTo(bCount);

      return (aUser?.name ?? '').compareTo(bUser?.name ?? '');
    });
    return sorted;
  }

  /// [DU528] [leading] 이 있으면(좁은 창) 통계 · 초대 · 전체 선택 줄을 같은 스크롤의 첫 항목으로 둔다 —
  ///   없으면 이전과 같은 위젯 그대로다(목록 여백 · 항목 변경 0).
  Widget _buildApplicantList(BuildContext context, List<Map<String, dynamic>> pending, List<Map<String, dynamic>> confirmed,
      {List<Widget> leading = const []}) {
    return SingleChildScrollView(
      padding: leading.isEmpty ? ResponsiveHelper.cardPadding(context) : null,
      child: _leadingThenList(context, leading, Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 대기 중 섹션 (별 표시 항목 상단 고정)
            if (pending.isNotEmpty) ...[
              _buildSectionHeader(context, '지원', pending.length, AppColors.warning),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ..._sortedPending(pending).asMap().entries.map((entry) =>
                  _buildApplicantCard(context, entry.value, entry.key + 1, isPending: true)),
              SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            ],

            // [E2-INVITED-SEAT] 초대 섹션 — 승인 버튼 없이, 날짜별 명단과 같은 문구.
            if (_invites.isNotEmpty) ...[
              _buildSectionHeader(
                  context, '초대', _invites.length, AppColors.infoDark),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ..._invites.map((item) => _buildInviteRow(context, item,
                  capacity: _inviteRowCapacity)),
              SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            ],

            // 확정 섹션
            if (confirmed.isNotEmpty) ...[
              _buildSectionHeader(context, '확정', confirmed.length, AppColors.success),
              // [NOSHOW-CONTRACT-GUARD] 근태를 몰라 발행을 멈춘 행이 있으면 이유·재시도.
              if (_contractAttendanceSuppressed) ...[
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                ContractAttendanceUnknownNotice(
                    onRetry: _retryContractAttendance,
                    retrying: _contractAttRetrying),
              ],
              Builder(builder: (context) {
                final requestableCount = _applicants.where((item) {
                  final app = item['application'] as ApplicationModel;
                  final user = item['user'] as UserModel?;
                  if ((app.status != AppStatus.confirmed && app.status != AppStatus.contractPending) || user == null) return false;
                  // 끝난 관계에 새 신분증을 요구하지
                  //   않는다. 온보딩이 남은 사람과 이미 끝난 사람은 다르다.
                  if (_isEndedRelation(app)) return false;
                  return IdCardHelper.isRequestable(_idCardStatusMap[user.uid] ?? 'none');
                }).length;
                // 1명이면 bulk UI를 세우지 않는다.
                //   한 사람에게 보낼 요청을 "일괄 처리" 패널로 감싸면, row에도
                //   같은 action이 있어 같은 일이 두 군데서 강하게 보인다.
                //   1명은 개인 카드의 action이 이미 처리한다.
                if (requestableCount < 2) return const SizedBox.shrink();
                return _buildIdCardRequestSection(context, requestableCount);
              }),
              Builder(builder: (context) {
                // canManageContract 없는 사용자에게 계약서 일괄작성 버튼 숨김
                if (!_canManageContract()) return const SizedBox.shrink();
                final noContractCount = confirmed.where((item) {
                  final app = item['application'] as ApplicationModel;
                  final status = _contractStatusMap.statuses[app.id];
                  return status == null || status.isEmpty || status == 'voided';
                }).length;
                // 1명이면 개인 카드 action만 — bulk 패널 없음.
                if (noContractCount < 2) return const SizedBox.shrink();
                return _buildContractBatchSection(context, noContractCount);
              }),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ...confirmed.asMap().entries.map((entry) {
                final index = entry.key;
                final item = entry.value;
                return _buildApplicantCard(context, item, index + 1, isPending: false);
              }),
            ],

            // [R7-P1-2 DEVICE.1E.1] 현재 인력이 아닌 관계를 **세 갈래**로 나눈다.
            //
            //   새 탭 체계를 만들지 않는다. 이 화면이 이미 쓰는
            //   `_buildSectionHeader` + 카드 목록 그대로, 자리만 나눈다.
            //   숨기지 않는 이유: 그 사람이 확정됐던 사실과 근무·계약·급여
            //   이력은 남아 있고 관리자가 거기로 갈 길이 필요하다.
            //
            //   순서는 급한 것부터다 — 할 일이 남은 쪽이 위다.

            // ① 만료 + 미결정 — 좌석은 비었지만 **결정이 남아 있다.**
            if (_decisionPending.isNotEmpty) ...[
              if (confirmed.isNotEmpty)
                SizedBox(height: ResponsiveHelper.spacing(context, 16)),
              _buildSectionHeader(context, '계약 확인 필요',
                  _decisionPending.length, AppColors.warningDark, urgent: true),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ..._decisionPending.asMap().entries.map((entry) =>
                  _buildApplicantCard(context, entry.value, entry.key + 1,
                      isPending: false)),
            ],

            // ② 좌석 반납 — 자리는 비었지만 관계는 끝나지 않았다.
            if (_released.isNotEmpty) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 16)),
              _buildSectionHeader(
                  context, '좌석 반납', _released.length, AppColors.grey500),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ..._released.asMap().entries.map((entry) => _buildApplicantCard(
                  context, entry.value, entry.key + 1, isPending: false)),
            ],

            // ③ 결정까지 끝난 이력.
            if (_ended.isNotEmpty) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 16)),
              _buildSectionHeader(
                  context, '계약 종료', _ended.length, AppColors.grey500),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ..._ended.asMap().entries.map((entry) => _buildApplicantCard(
                  context, entry.value, entry.key + 1, isPending: false)),
            ],
          ],
        )),
      );
  }

  /// [DU528] 머리와 하단 사이 남은 칸(창이 내용만큼 줄어드는 성질은 그대로)에서 그 칸의 최대 높이를 [builder] 에 준다.
  Widget _measuredBody(Widget Function(BuildContext context, BoxConstraints box) builder) =>
      Flexible(child: LayoutBuilder(builder: builder));

  /// [DU532] 머리 + 본문 칸. [probe](업무별 창 · 권한 있음)가 아니면 이전과 같은 두 위젯 그대로다(narrow = false).
  ///   probe 면 '창 최대 높이 − 하단 − 전체형 머리'를 실측 한 가지로 먼저 얻는다: 전체형 머리의 그리지 않는 사본(Offstage —
  ///   배치만 · 그림 · 터치 · 읽는 이름 · 포커스 없음)을 같은 제약으로 배치하고 그 아래 남는 칸의 최대 높이를 받는다.
  ///   이 값은 실제 머리가 어느 모양이든 같다 — 보조 줄을 본문으로 내려도 바뀌지 않으므로 판정이 뒤집히지 않는다(순환 없음).
  ///   그 칸이 화면 높이의 60% 에 못 미치면(DU528 의 좁은 창 식 · 같은 값) narrow: 머리는 제목 · 닫기만, 보조 줄은 본문 첫 항목.
  ///   실제 머리 · 본문은 사본 다음에 배치 중 짓는다(LayoutBuilder · Stack 은 자식을 순서대로 배치) — 같은 프레임 · 글자 배율 상수 없음.
  List<Widget> _headAndBody(BuildContext context, ThemeData theme, bool probe,
      Widget Function(BuildContext context, BoxConstraints box, bool narrow) body) {
    if (!probe) return [_buildHeader(context, theme), _measuredBody((c, box) => body(c, box, false))];
    return [
      Flexible(
        child: Stack(children: [
          Offstage(
            child: ExcludeFocus(
              child: Column(children: [
                _buildHeader(context, theme),
                _measuredBody((_, ref) {
                  _fullHeadBox = ref.maxHeight;
                  return const SizedBox.shrink();
                }),
              ]),
            ),
          ),
          LayoutBuilder(builder: (context, _) {
            final narrow = _fullHeadBox < MediaQuery.sizeOf(context).height * 0.6;
            return Column(mainAxisSize: MainAxisSize.min, children: [
              _buildHeader(context, theme, dense: narrow),
              _measuredBody((c, box) => body(c, box, narrow)),
            ]);
          }),
        ]),
      ),
    ];
  }

  Widget _leadingThenList(BuildContext context, List<Widget> leading, Widget list) => leading.isEmpty
      ? list
      : Column(children: [...leading, Padding(padding: ResponsiveHelper.cardPadding(context), child: list)]);

  /// 그룹 모드: 업무별 섹션으로 나눈 지원자 목록
  Widget _buildGroupedApplicantList(BuildContext context) {
    final works = widget.toItem.workDetails;
    if (works.isEmpty) return _buildEmptyState();

    return SingleChildScrollView(
      padding: ResponsiveHelper.cardPadding(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final work in works) ..._buildWorkSection(context, work),
        ],
      ),
    );
  }

  /// 업무 섹션 (헤더 + 대기 카드 + 확정 카드)
  List<Widget> _buildWorkSection(BuildContext context, WorkDetailModel work) {
    final workApplicants = _applicants.where((item) {
      final app = item['application'] as ApplicationModel;
      return _appMatchesWork(app, work);
    }).toList();

    // [E2-INVITED-SEAT] 초대만 있는 업무도 섹션을 세운다.
    final workInvites = _invites.where((item) => _appMatchesWork(
        item['application'] as ApplicationModel, work)).toList();

    if (workApplicants.isEmpty && workInvites.isEmpty) return [];

    final pending = workApplicants.where((item) =>
        (item['application'] as ApplicationModel).status == AppStatus.pending).toList();
    final confirmed = workApplicants.where((item) {
      final s = (item['application'] as ApplicationModel).status;
      return AppStatus.confirmedStatuses.contains(s);
    }).toList();

    return [
      // 업무 섹션 헤더
      Container(
        margin: EdgeInsets.only(
          bottom: ResponsiveHelper.spacing(context, 8),
          top: ResponsiveHelper.spacing(context, 12),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 12),
          vertical: ResponsiveHelper.spacing(context, 8),
        ),
        decoration: BoxDecoration(
          color: AppColors.grey50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            WorkTypeIcon.buildWithBackground(
              iconString: work.workTypeIcon,
              backgroundColor: work.workTypeBackgroundColor,
              size: ResponsiveHelper.iconSize(context, 16),
              containerSize: ResponsiveHelper.spacing(context, 32),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    work.workType,
                    style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey800)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    // 원시 단가 — 누락(0 이하)은 '0원' 대신 '급여 확인 필요'.
                    '${work.startTime}~${work.endTime}  ${ExpectedWageText.rawWage(work.wage)}',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
                  ),
                ],
              ),
            ),
            if (pending.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.grey100,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '지원 ${pending.length}',
                  style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary),
                ),
              ),
            if (pending.isNotEmpty && confirmed.isNotEmpty)
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
            if (confirmed.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.grey100,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '확정 ${confirmed.length}',
                  style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary),
                ),
              ),
          ],
        ),
      ),
      // 대기 섹션
      if (pending.isNotEmpty) ...[
        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
        ..._sortedPending(pending).asMap().entries.map((entry) =>
            _buildApplicantCard(context, entry.value, entry.key + 1, isPending: true, workOverride: work)),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
      ],
      // [E2-INVITED-SEAT] 초대 — 그룹 모드에는 업무별 canonical 정원이 없어
      //   자리 여부를 단정하지 않는다(UNKNOWN). 행은 상세로 이어진다.
      if (workInvites.isNotEmpty) ...[
        ...workInvites.map((item) => _buildInviteRow(context, item,
            capacity: InviteCapacityState.unknown)),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
      ],
      // 확정 섹션
      if (confirmed.isNotEmpty) ...[
        ...confirmed.asMap().entries.map((entry) =>
            _buildApplicantCard(context, entry.value, entry.key + 1, isPending: false, workOverride: work)),
        SizedBox(height: ResponsiveHelper.spacing(context, 16)),
      ],
    ];
  }

  /// [E2-INVITED-SEAT] 초대 행이 말할 자리 상태.
  ///
  ///   `_capacityState` 의 closed 는 **공개 모집** 마감(기기 시계 판정 포함)이다.
  ///   공개 접수만 자동 마감된 단위의 초대는 기한까지 수락될 수 있는데, 이
  ///   화면은 그것을 가를 서버 투영(canonicalInviteEnded)을 갖고 있지 않다.
  ///   그래서 closed 를 `모집 종료` 로 단정하지 않고 UNKNOWN 으로 둔다 —
  ///   정확한 갈래는 날짜별 명단(서버 row)이 말한다.
  InviteCapacityState get _inviteRowCapacity {
    final c = _capacityState;
    return c == InviteCapacityState.closed ? InviteCapacityState.unknown : c;
  }

  /// [E2-INVITED-SEAT] 초대 한 줄 — [InviteRosterRow] 가 그린다(화면 없이 렌더 검증).
  Widget _buildInviteRow(
    BuildContext context,
    Map<String, dynamic> item, {
    required InviteCapacityState capacity,
  }) {
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    return InviteRosterRow(
      application: app,
      name: user?.displayName ?? app.applicantName ?? '근무자',
      capacity: capacity,
      onTap: user == null ? null : () => _showInvitedWorkerDetail(app, user),
    );
  }

  /// [E2-INVITED-SEAT] 초대받은 근로자 상세 — **승인 버튼 없이** 연다.
  ///   날짜별 명단 `_showInvitedWorkerDetail` 과 같은 호출이다.
  Future<void> _showInvitedWorkerDetail(
      ApplicationModel app, UserModel user) async {
    await WorkerDetailDialog.show(
      context: context,
      user: user,
      application: app,
      businessId: widget.toItem.to.businessId,
      isConfirmed: false,
      showApprovalButtons: false,
    );
    if (mounted) await _loadApplicants();
  }

  /// 매칭 헬퍼: app이 특정 work에 속하는지 확인
  bool _appMatchesWork(ApplicationModel app, WorkDetailModel work) {
    final wdId = app.workDetailId;
    if (wdId != null && wdId.isNotEmpty) {
      if (wdId == work.id) return true;
      if (wdId == work.workType) {
        return app.startTime == work.startTime && app.endTime == work.endTime;
      }
      return false;
    }
    return app.selectedWorkType == work.workType &&
        app.startTime == work.startTime &&
        app.endTime == work.endTime;
  }

  /// app에 대응하는 WorkDetailModel 반환 (그룹 모드용)
  WorkDetailModel? _getWorkForApp(ApplicationModel app) {
    for (final w in widget.toItem.workDetails) {
      if (_appMatchesWork(app, w)) return w;
    }
    return widget.work;
  }

  /// 신분증 일괄 요청 섹션 (confirmed_list_dialog와 동일한 패턴)
  Widget _buildIdCardRequestSection(BuildContext context, int requestableCount) {
    return Container(
      margin: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 8)),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 12)),
        border: Border.all(color: AppColors.border),
      ),
      // [DU534] 좁은 창에서 안내와 버튼이 한 줄을 나눠 안내가 한 글자씩 끊겼다 — 날짜별 창과 같은 AdaptiveActionRow.
      child: AdaptiveActionRow(
        minRowWidth: 220,
        gap: ResponsiveHelper.spacing(context, 8),
        leading: Row(
        children: [
          Icon(Icons.badge, size: ResponsiveHelper.iconSize(context, 18), color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              _isIdCardSelectMode
                  ? '${_selectedIdCardUserIds.length}명 선택됨'
                  // Day와 같은 수정 — canonical 의미는
                  //   `지금 요청할 수 있는 사람`(IdCardHelper.isRequestable)이다.
                  : TextLayout.keepWords('요청 가능 $requestableCount명'),
              semanticsLabel: _isIdCardSelectMode ? '${_selectedIdCardUserIds.length}명 선택됨' : '요청 가능 $requestableCount명',
              style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary),
            ),
          ),
        ]),
        actions: [
          if (_isIdCardSelectMode && _selectedIdCardUserIds.isNotEmpty)
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _batchRequestIdCard(),
                borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 12),
                    vertical: ResponsiveHelper.spacing(context, 6),
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.brand,
                    borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
                  ),
                  child: Text(
                    '요청하기',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.textOnDark)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () {
                setState(() {
                  _isIdCardSelectMode = !_isIdCardSelectMode;
                  if (!_isIdCardSelectMode) {
                    _selectedIdCardUserIds.clear();
                  } else {
                    _selectAllRequestableUsers();
                    // 다른 모드와 상호 배제
                    _isBatchMode = false;
                    _selectedIds.clear();
                    _selectAll = false;
                  }
                });
              },
              borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 12),
                  vertical: ResponsiveHelper.spacing(context, 6),
                ),
                decoration: BoxDecoration(
                  color: _isIdCardSelectMode ? AppColors.grey100 : Colors.transparent,
                  borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
                ),
                child: Text(
                  _isIdCardSelectMode ? '취소' : '신분증 요청',
                  style: ResponsiveHelper.smallStyle(
                    context,
                    color: _isIdCardSelectMode ? AppColors.grey700 : AppColors.brand,
                  ).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 계약서 일괄작성 섹션 (확정자 중 계약 미작성자)
  Widget _buildContractBatchSection(BuildContext context, int noContractCount) {
    return Container(
      margin: EdgeInsets.only(
        top: ResponsiveHelper.spacing(context, 4),
        bottom: ResponsiveHelper.spacing(context, 4),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: AdaptiveActionRow(
        minRowWidth: 270,
        gap: ResponsiveHelper.spacing(context, 8),
        leading: Row(
        children: [
          Icon(
            Icons.description_outlined,
            size: ResponsiveHelper.iconSize(context, 18),
            color: AppColors.grey600,
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              TextLayout.keepWords('계약서 미작성 $noContractCount명'),
              semanticsLabel: '계약서 미작성 $noContractCount명',
              style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary),
            ),
          ),
        ]),
        actions: [
          if (_isContractBatchProcessing)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            InkWell(
              onTap: _batchCreateContractsForConfirmed,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 12),
                  vertical: ResponsiveHelper.spacing(context, 6),
                ),
                decoration: BoxDecoration(
                  color: Colors.transparent,
                  border: Border.all(color: AppColors.brand, strokeAlign: BorderSide.strokeAlignOutside),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '계약서 일괄작성',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.brand)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 미요청자 전체 선택
  void _selectAllRequestableUsers() {
    _selectedIdCardUserIds.clear();
    for (final item in _applicants) {
      final app = item['application'] as ApplicationModel;
      final user = item['user'] as UserModel?;
      if ((app.status != AppStatus.confirmed && app.status != AppStatus.contractPending) || user == null) continue;
      // 끝난 관계는 전체 선택에도 들어가지 않는다.
      if (_isEndedRelation(app)) continue;

      final status = _idCardStatusMap[user.uid] ?? 'none';
      if (IdCardHelper.isRequestable(status)) {
        _selectedIdCardUserIds.add(user.uid);
      }
    }
  }

  /// 신분증 선택 토글
  void _toggleIdCardSelection(String uid) {
    setState(() {
      if (_selectedIdCardUserIds.contains(uid)) {
        _selectedIdCardUserIds.remove(uid);
      } else {
        _selectedIdCardUserIds.add(uid);
      }
    });
  }

  /// 일괄 신분증 요청
  Future<void> _batchRequestIdCard() async {
    if (_isProcessing) return; // 이중 탭 방지 — 중복 요청 전송 차단
    if (_selectedIdCardUserIds.isEmpty) return;
    setState(() => _isProcessing = true);
    try {
    final userProvider = context.read<UserProvider>();
    final currentUser = userProvider.currentUser;
    if (currentUser == null) {
      ToastHelper.showError('로그인이 필요합니다');
      return;
    }

    // 선택된 사용자 정보 수집
    final targets = <Map<String, String>>[];
    for (final item in _applicants) {
      final app = item['application'] as ApplicationModel;
      final user = item['user'] as UserModel?;
      if (user == null || !_selectedIdCardUserIds.contains(user.uid)) continue;
      
      targets.add({
        'uid': user.uid,
        'name': user.name,
        'applicationId': app.id,
      });
    }

    final businessId = widget.toItem.to.businessId;
    // [R6 J14] 못 읽음은 던진다(null = 사업장 문서 없음만) — 실패면 사업장 이름 없이 요청을 보내지 않고 catch 가 오류 안내.
    final business = await _firestoreService.getBusinessByIdOrThrow(businessId);

    if (!mounted) return;
    final successCount = await IdCardHelper.showBatchRequestDialog(
      context: context,
      firestoreService: _firestoreService,
      requester: {
        'uid': currentUser.uid,
        'name': currentUser.name,
      },
      business: {
        'id': businessId,
        'name': business?.name ?? '',
      },
      targets: targets,
    );

    if (!mounted) return;
    if (successCount > 0) {
      _hasChanges = true;

      // 상태 맵 업데이트 (요청 성공한 사용자들)
      setState(() {
        for (final uid in _selectedIdCardUserIds) {
          _idCardStatusMap[uid] = 'pending';
        }
        _isIdCardSelectMode = false;
        _selectedIdCardUserIds.clear();
        _isProcessing = false;
      });
    }
    } catch (e) {
      debugPrint('❌ [_batchRequestIdCard] 신분증 요청 실패: $e');
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '신분증 요청 중 오류가 발생했습니다'));
    } finally {
      if (mounted && _isProcessing) setState(() => _isProcessing = false);
    }
  }

  /// 섹션 헤더
  /// 구획 제목은 중립색 한 가지 — 지원·확정·초대를 색 막대와 의미색으로
  ///   나누면 주황·초록·파랑이 겹쳤다(인력 현황 UI-1 과 같은 기준). [urgent] 는 결정이 남은 구획
  ///   ('계약 확인 필요')만 — 그 강조는 할 일이라서 남긴다. [color] 는 urgent 일 때만 쓴다.
  Widget _buildSectionHeader(BuildContext context, String title, int count, Color color,
      {bool urgent = false}) {
    final c = urgent ? color : AppColors.textSecondary;
    return Row(
      children: [
        if (urgent) ...[
          Container(
            width: ResponsiveHelper.spacing(context, 4),
            height: ResponsiveHelper.spacing(context, 20),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 2)),
            ),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
        ],
        Text(
          '$title ($count명)',
          style: ResponsiveHelper.subtitleStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            color: c,
          ),
        ),
      ],
    );
  }
}
