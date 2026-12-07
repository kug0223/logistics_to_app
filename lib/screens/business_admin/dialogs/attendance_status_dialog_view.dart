part of 'attendance_status_dialog.dart';

// 당일 근태 창 — 머리·통계·묶음 처리 막대(본 파일에서 옮김 · 동작 그대로)
extension _AttStatusView on _AttendanceStatusDialogState {
  /// 헤더 (flat white + accent bar + 사업장 드롭다운)
  Widget _buildHeader(ThemeData theme, String dateStr) {
    return AppModalHeader(
      title: '당일명단',
      subtitle: dateStr,
      onClose: () {
        FocusScope.of(context).unfocus();
        Navigator.pop(context, _hasChanges);
      },
      trailing: widget.businessIds.length > 1
          ? AppSelectField<String>(
              value: _selectedBusinessId,
              hintText: '사업장을 선택하세요',
              sheetTitle: '사업장 선택',
              items: widget.businessIds,
              labelOf: (id) => _businessNameMap[id] ?? id,
              prefixIcon: Icons.business,
              // 이 칸만 긴 사업장 이름을 낱말 단위로 줄을 넘겨 보인다(O002 DU520 · DU521 선례 opt-in) — 공용 기본값 · 시트 · 콜백 그대로.
              wrapLabel: true,
              onChanged: (value) {
                if (value != null && value != _selectedBusinessId) {
                  setState(() => _selectedBusinessId = value);
                  AdminBusinessContext.userPicked(context, value); // [R6 J12] 사용자 선택 = 공용 focus(계정별 저장은 A1)
                  _loadData();
                }
              },
            )
          : null,
    );
  }

  /// 빈 상태 — **조회에 성공했고 결과가 0명**일 때만 쓴다.
  /// 직전 결과를 보이는 동안 — 얇은 진행 표시 + 확인 시각 + 누르기 잠금.
  ///   하단 바·선택 바는 `_isLoading` 이라 지금처럼 숨는다. 새 결과가 앉으면 한 번에 바뀐다.
  Widget _buildSnapshotBody(ThemeData theme) {
    final at = _snapshotShownAt!;
    final hhmm = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    return Column(
      key: const ValueKey('att-snapshot-body'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
          child: Text(
            '$hhmm 확인 기준 · 새로 불러오는 중',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500),
          ),
        ),
        Flexible(
          child: AbsorbPointer(absorbing: true, child: _buildContent(theme)),
        ),
      ],
    );
  }

  Widget _buildEmptyState() {
    return const AppEmptyState(
      icon: Icons.people_outline,
      title: '확정된 근무자가 없습니다',
    );
  }

  /// 조회 실패 상태 — 없음과 다른 말을 하고, 다시 시도할
  /// 길을 준다. 자동 재시도·폴링은 두지 않는다.
  Widget _buildErrorState() {
    return AppEmptyState(
      icon: Icons.cloud_off_outlined,
      iconColor: AppColors.grey500,
      title: _loadError ?? '명단을 불러오지 못했어요',
      subtitle: '다시 시도해 주세요',
      action: TextButton.icon(
        onPressed: _isLoading ? null : _loadData,
        icon: const Icon(Icons.refresh, size: 18),
        label: const Text('다시 시도'),
      ),
    );
  }

  /// 메인 콘텐츠
  Widget _buildContent(ThemeData theme) {
    final padding = ResponsiveHelper.cardPadding(context);
    final needsReview = _tabWorkers[0];
    final normal = _tabWorkers[1];
    final adminConfirmedWorkers = _tabWorkers[2];
    final done = _tabWorkers[3];

    // [DU304] 고정 상단(탭·통계·일괄 액션)이 가용 높이를 다 쓰면 목록(TabBarView)이 0 이 된다
    //   (B320·배율 2.0 실측: 가용 325.4, 상단 348.15–421.65 → 목록 0·넘침 22.75–96.25).
    //   상단은 자연 높이가 상한 이하이면 지금처럼 고정으로 다 보이고, 넘칠 때만 상한 안에서 따로 스크롤된다.
    //   목록은 남은 높이를 쓴다. 상한은 실제 가용 높이의 비율이라 화면 폭·배율 상수 분기가 아니다.
    return LayoutBuilder(builder: (context, hostC) {
      const topShare = 0.5;
      final topMax = hostC.maxHeight.isFinite ? hostC.maxHeight * topShare : double.infinity;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 탭 바 + 통계 + 액션바 — 스크롤 영역 밖 고정(상한을 넘을 때만 그 안에서 스크롤)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: topMax),
            child: SingleChildScrollView(
            primary: false,
            child: Padding(
            padding: EdgeInsets.fromLTRB(
                padding.left, ResponsiveHelper.spacing(context, 6),
                padding.right, 0),
            child: Column(
              children: [
                // 탭 바 — 압축 라벨로 4개 탭 항상 표시 (360dp 오버플로우 없음)
                // [COMMON-TEXT-LAYOUT.28] 글자가 크면 4개가 한 줄에 안 들어가 '확인 / 필요' 로 갈렸다 —
                //   그때만 가로 스크롤(탭 이름은 한 줄).
                LayoutBuilder(builder: (context, c) {
                final tabsFit = TextLayout.tabsFit(context, c.maxWidth, 4);
                return TabBar(
                  controller: _tabController,
                  isScrollable: !tabsFit,
                  tabAlignment: tabsFit ? null : TabAlignment.start,
                  labelPadding: tabsFit
                      ? EdgeInsets.zero
                      : EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 12)),
                  labelStyle: ResponsiveHelper.smallStyle(context, fontWeight: FontWeight.bold),
                  unselectedLabelStyle: ResponsiveHelper.smallStyle(context),
                  onTap: (index) {
                    final hadSelection = _selectedIds.isNotEmpty;
                    setState(() {
                      _currentTabIndex = index;
                      _selectedIds.clear();
                      _selectAll = false;
                      _showSearch = false;
                      _nameFilter = '';
                      _searchController.clear();
                    });
                    if (hadSelection) {
                      ToastHelper.showInfo('탭 전환으로 선택이 초기화됐습니다.');
                    }
                  },
                  tabs: [
                    Tab(child: AppTabLabel(label: '확인필요', count: needsReview.length, urgent: needsReview.isNotEmpty)),
                    Tab(child: AppTabLabel(label: '정상', count: normal.length)),
                    // [5B.2B] "확인완료": 관리자가 근태 확인한 사람들의 탭
                    Tab(child: AppTabLabel(label: '확인완료', count: adminConfirmedWorkers.length, badgeColor: AppColors.brand)),
                    Tab(child: AppTabLabel(label: '처리완료', count: done.length, badgeColor: AppColors.grey500)),
                  ],
                );
                }),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildCompactStats(theme, _confirmedWorkers),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildBatchActionBar(theme),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ],
            ),
          ),
            ),
          ),

          // 탭별 콘텐츠 — 스크롤
          Flexible(
            child: TabBarView(
              controller: _tabController,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _buildTabContent(theme, needsReview, padding),
                _buildTabContent(theme, normal, padding),
                _buildTabContent(theme, adminConfirmedWorkers, padding),
                _buildTabContent(theme, done, padding),
              ],
            ),
          ),
        ],
      );
    });
  }

  /// 탭 라벨 위젯 (카운트 배지 포함)
  /// 탭별 콘텐츠 (빈 상태 또는 업무 그룹 목록)
  Widget _buildTabContent(ThemeData theme, List<ApplicationModel> tabWorkers, EdgeInsets padding) {
    if (tabWorkers.isEmpty) {
      return const AppEmptyState(
        icon: Icons.people_outline,
        title: '해당 근무자가 없습니다',
      );
    }
    // [DU305] 현재 탭이면 이 목록을 만드는 동안 첫 선택 카드 표시를 켠다(화면 순서 = 만드는 순서).
    _firstSelectedPending = identical(tabWorkers, _tabWorkers[_currentTabIndex]);
    final groups = _buildWorkTypeGroups(theme, workers: tabWorkers);
    _firstSelectedPending = false;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(padding.left, 0, padding.right, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          groups,
        ],
      ),
    );
  }

  /// 통계 컴팩트 스트립 — 현재 탭 기준 수치만 표시
  Widget _buildCompactStats(ThemeData theme, List<ApplicationModel> tabWorkers) {
    final stats = _calculateStats(workers: tabWorkers);
    final badges = <_StatChip>[];
    if ((stats['earlyArrival'] ?? 0) > 0) badges.add(_StatChip('조출', stats['earlyArrival']!, AppColors.success));
    if ((stats['late'] ?? 0) > 0)              badges.add(_StatChip('지각', stats['late']!, AppColors.warningDark));
    if ((stats['earlyLeave'] ?? 0) > 0)        badges.add(_StatChip('조퇴', stats['earlyLeave']!, AppColors.warningDark)); // [R6-B A7-22] 근태 표 warning 톤
    // [DECIDE1 B9 · B4_B9_server_punch_name_audit_1 §1] 이름 = 공용 근태 상태표('퇴근 미확인') · 색은 그대로.
    if ((stats['missedCheckout'] ?? 0) > 0)    badges.add(_StatChip(StatusPresentations.ofAttendance(AttendanceModel.statusMissedCheckout).label, stats['missedCheckout']!, AppColors.error));

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 4),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 주요 4개 — Expanded로 균등 분배 (오버플로우 방지)
          // [DU305] 균등 칸에 모든 칸(건수 줄·이름 줄 중 넓은 쪽)이 한 줄로 들어가면 지금 그대로다.
          //   안 들어가고(B320·배율 2.0 관측 '미출 / 근') 필요폭 합이 가용폭 이하이면, 칸마다 need + 남는 폭 균등분을
          //   그대로 준다 — 반올림이 없어 모든 칸 폭 ≥ need(한 줄)다. 필요폭 합이 가용폭보다 크면 need 비율로 나누며,
          //   이때는 한 줄을 보장하지 않는다(지금처럼 줄바꿈, 잘림·축소 없음).
          //   글자 크기·문구·색·구분선·순서는 그대로다. 필요폭은 실제 렌더 위치의 유효 스타일로 잰다([_lineWidth]).
          LayoutBuilder(builder: (lctx, c) {
            // [UI-3] 확정·출근은 사실(기본 글자색), 미출근·노쇼는 양수일 때만
            //   경고색 — 0은 평온한 회색(근무 탭 집계와 같은 규칙).
            final cells = <(String, int, Color)>[
              ('확정',   stats['total']!,        AppColors.textPrimary),
              ('출근',   stats['checkedIn']!,    AppColors.textPrimary),
              ('미출근', stats['notCheckedIn']!, AppColors.warningDark),
              ('노쇼',   stats['noShow']!,       AppColors.errorDark),
            ];
            final dividerW = 1 + 2 * ResponsiveHelper.spacing(context, 4);
            final avail = c.maxWidth - dividerW * (cells.length - 1);
            final needs = [for (final cell in cells) _statCellNeed(lctx, cell.$1, cell.$2)];
            if (needs.every((w) => w <= avail / cells.length)) {
              return Row(
                children: [
                  for (var i = 0; i < cells.length; i++) ...[
                    if (i > 0) _buildStatDivider(),
                    Expanded(child: _buildStatCell(cells[i].$1, cells[i].$2, cells[i].$3)),
                  ],
                ],
              );
            }
            final sumNeed = needs.fold<double>(0, (a, b) => a + b);
            final slack = avail - sumNeed;
            return Row(
              children: [
                for (var i = 0; i < cells.length; i++) ...[
                  if (i > 0) _buildStatDivider(),
                  SizedBox(
                    width: slack >= 0 ? needs[i] + slack / cells.length : avail * needs[i] / sumNeed,
                    child: _buildStatCell(cells[i].$1, cells[i].$2, cells[i].$3),
                  ),
                ],
              ],
            );
          }),
          // 보조 통계 — 이상 있을 때만 두 번째 줄
          if (badges.isNotEmpty) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Wrap(
              spacing: ResponsiveHelper.spacing(context, 10),
              runSpacing: 0,
              children: badges.map((b) => _buildMiniDot(b)).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStatCell(String label, int count, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$count건',
          style: ResponsiveHelper.smallStyle(context).copyWith(
            fontWeight: FontWeight.bold,
            color: count > 0 ? color : AppColors.grey500,
          ),
        ),
        Text(label, style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500)),
      ],
    );
  }

  Widget _buildStatDivider() => Container(
    width: 1, height: 24, color: AppColors.grey200,
    margin: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 4)),
  );

  /// [DU305] 통계 칸 하나가 줄바꿈 없이 필요한 폭 — 건수 줄과 이름 줄 중 넓은 쪽.
  ///   [_buildStatCell] 과 같은 글자 스타일로 잰다(색은 폭과 무관).
  double _statCellNeed(BuildContext c, String label, int count) {
    final countW = _lineWidth(c, '$count건',
        ResponsiveHelper.smallStyle(context).copyWith(fontWeight: FontWeight.bold));
    final labelW = _lineWidth(c, label, ResponsiveHelper.tinyStyle(context));
    return countW > labelW ? countW : labelW;
  }

  /// [DU305] 한 줄 필요폭 — `Text.build` 와 같은 유효 스타일로 잰다: inherit 이면 DefaultTextStyle 병합,
  ///   `MediaQuery.boldTextOf` 이면 굵게, 그리고 TextScaler·locale·방향·textWidthBasis·textHeightBehavior.
  ///   [c] 는 그 글자가 그려질 자리의 context(대화상자 Material 안)여야 한다.
  ///   화면 폭·글자 배율 임계값으로 나누지 않는다([DU303] 시각 줄 판정과 같은 방식).
  double _lineWidth(BuildContext c, String text, TextStyle style) {
    final dts = DefaultTextStyle.of(c);
    var effective = style.inherit ? dts.style.merge(style) : style;
    if (MediaQuery.boldTextOf(c)) {
      effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final tp = TextPainter(
      text: TextSpan(text: text, style: effective),
      textDirection: Directionality.of(c),
      textScaler: MediaQuery.textScalerOf(c),
      locale: Localizations.maybeLocaleOf(c),
      textWidthBasis: dts.textWidthBasis,
      textHeightBehavior: dts.textHeightBehavior,
      maxLines: 1,
    )..layout();
    final w = tp.maxIntrinsicWidth;
    tp.dispose();
    return w;
  }

  /// [DU305] 그룹 머리 아이콘 상자 안 글리프 폭 — `WorkTypeIcon.build` 의 세 경로를 그대로 따른다.
  ///   업무 정보 없음·Material 아이콘 → Icon(size) 폭 = size. 아이콘 문자열 없음 → 이름 첫 글자 Text(굵게),
  ///   이모지 → 그 문자열 Text — 둘 다 배율·굵게를 받으므로 [_lineWidth] 로 실측한다.
  double _workTypeGlyphWidth(BuildContext c, BusinessWorkTypeModel? info, double size) {
    if (info == null) return size;
    if (info.icon.isEmpty) {
      final first = info.name.isNotEmpty ? info.name.characters.first : '?';
      return _lineWidth(c, first, TextStyle(fontSize: size, fontWeight: FontWeight.bold));
    }
    if (WorkTypeIcon.isEmoji(info.icon)) {
      return _lineWidth(c, info.icon, TextStyle(fontSize: size));
    }
    return size;
  }

  /// [DU305] 시각 범위 표시 — 'A ~ B' 는 '~' 뒤에서만 줄을 바꾸고 각 시각 안에서는 끊지 않는다([TextLayout.range]).
  ///   범위가 아니면(시각 하나·'시간 N종 — 행에서 확인' 등) 원문 그대로다. 화면 읽기는 호출부가 원문을 준다.
  String _rangeDisplay(String s) {
    final i = s.indexOf(' ~ ');
    if (i <= 0 || s.indexOf(' ~ ', i + 3) >= 0) return s;
    return TextLayout.range(s.substring(0, i), s.substring(i + 3));
  }

  Widget _buildMiniDot(_StatChip c) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: c.color, shape: BoxShape.circle)),
        const SizedBox(width: 3),
        Text('${c.label} ${c.count}건', style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600)),
      ],
    );
  }

  /// 일괄 처리 액션 바
  Widget _buildBatchActionBar(ThemeData theme) {
    // 서브어드민 권한 체크 — canManageWorkers=false이면 모든 조작 버튼 비활성화
    // [R6 J21·J20] 이 창이 고른 사업장(실제 대상)으로 묻고 네 상태를 구독한다.
    final canManage = AdminPermissions.of(context).check(Perm.manageWorkers, _selectedBusinessId) == PermissionCheck.allowed;

    int checkInCount = 0;
    int adjustCount = 0;
    int checkOutCount = 0;
    int resetCount = 0;

    for (final id in _selectedIds) {
      final app = _workerIdMap[id];
      if (app == null) continue;
      final s = _getAttendanceStatus(app)['status'] as String;
      final att = _attendanceMap[app.id];
      if (s == 'pending') {
        checkInCount++;
      } else {
        // final_confirmed / transferred 는 급여확정 완료 상태 — 시간 조정 불가이므로 카운트 제외
        if (s != 'final_confirmed' && s != 'transferred') {
          adjustCount++;
        }
        if (s == 'checkin' || s == 'late' || s == 'missed_checkout') checkOutCount++;
      }
      // statusAbsent(결근) 근로자는 checkIn이 없어도 리셋 대상
      // _showBatchResetDialog H-3 설계와 일치: att.checkIn != null || att.status == statusAbsent
      // [ATTENDANCE-UNKNOWN-DEST.28] status 없음은 예전엔 결근으로 읽혀 리셋 대상이었다 — 그대로 둔다.
      if (att?.checkIn != null || att?.status == AttendanceModel.statusAbsent ||
          att?.status == AttendanceModel.statusUnconfirmed) {
        resetCount++;
      }
    }

    // 탭별 조건부 칩
    final tabWorkers = _tabWorkers[_currentTabIndex];
    // [R7-NOSHOW-ADMIN-ELIGIBILITY] 버튼이 서버보다 먼저 말하지 않게 한다.
    //   서버는 예정 시작 + 지각 유예 이후에만 미출근을 확정한다. 이전에는 이
    //   칩이 근무일 00:00부터 떠서, 시작 전에 눌러도 되는 것처럼 보였다.
    //   판정식을 새로 만들지 않고 서버와 같은 규칙 해석을 쓴다
    //   (`effectiveAttendanceRules` = snapshot 우선, 서버 srvEffectiveAttendanceRules).
    final noShowTargets = _currentTabIndex == 0
        ? tabWorkers.where((a) =>
            _getAttendanceStatus(a)['status'] == 'pending' && _noShowJudgeable(a)).toList()
        : <ApplicationModel>[];
    final cancelNoShowTargets = _currentTabIndex == 3
        ? tabWorkers.where((a) => _attendanceMap[a.id]?.status == AttendanceModel.statusNoShow).toList()
        : <ApplicationModel>[];

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 4),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Row 1: 전체 선택 + 조건부 칩 + 검색
          Row(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _toggleSelectAll(!_selectAll),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppCheckbox(value: _selectAll, onTap: () => _toggleSelectAll(!_selectAll)),
                    SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                    Text('전체', style: ResponsiveHelper.smallStyle(context)),
                    Builder(builder: (ctx) {
                      // 현재 탭 workers 중 선택된 수만 표시
                      final tabSelectedCount = tabWorkers
                          .where((a) => _selectedIds.contains(a.id))
                          .length;
                      if (tabSelectedCount == 0) return const SizedBox.shrink();
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                          Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: ResponsiveHelper.spacing(context, 6),
                              vertical: ResponsiveHelper.spacing(context, 2),
                            ),
                            decoration: BoxDecoration(
                              color: theme.primaryColor.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text('$tabSelectedCount',
                                style: ResponsiveHelper.tinyStyle(context, color: theme.primaryColor, fontWeight: FontWeight.bold)),
                          ),
                        ],
                      );
                    }),
                  ],
                ),
              ),
              const Spacer(),
              // 노쇼 칩 (검토 탭) — canManageWorkers 없는 서브어드민 숨김
              // [5A.1] 미래 날짜 노쇼 차단 — server future guard defense-in-depth
              if (noShowTargets.isNotEmpty && canManage &&
                  !_kstDay.isAfter(_todayKst))
                _buildActionChip(
                  label: '노쇼 (${noShowTargets.length})',
                  color: AppColors.error,
                  onTap: () => _showBatchNoShowDialog(noShowTargets),
                ),
              // 노쇼취소 칩 (완료 탭)
              if (cancelNoShowTargets.isNotEmpty && canManage)
                _buildActionChip(
                  label: '노쇼취소 (${cancelNoShowTargets.length})',
                  color: AppColors.brand,
                  onTap: () => _showBatchCancelNoShowDialog(cancelNoShowTargets),
                ),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              // 이름 검색 돋보기
              InkWell(
                onTap: () => setState(() {
                  _showSearch = !_showSearch;
                  if (!_showSearch) { _nameFilter = ''; _searchController.clear(); }
                }),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 4)),
                  child: Icon(
                    _showSearch ? Icons.search_off : Icons.search,
                    size: ResponsiveHelper.iconSize(context, 18),
                    color: _showSearch ? theme.primaryColor : AppColors.grey500,
                  ),
                ),
              ),
            ],
          ),

          // 검색 필드 (토글)
          if (_showSearch) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            TextField(
              controller: _searchController,
              autofocus: true,
              style: ResponsiveHelper.tinyStyle(context),
              decoration: InputDecoration(
                hintText: '이름 검색',
                hintStyle: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400),
                isDense: true,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 10),
                  vertical: ResponsiveHelper.spacing(context, 7),
                ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: AppColors.border)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: AppColors.border)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: theme.primaryColor)),
                filled: true,
                fillColor: AppColors.surface,
                suffixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                suffixIcon: _nameFilter.isNotEmpty
                    ? GestureDetector(
                        onTap: () => setState(() { _nameFilter = ''; _searchController.clear(); }),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Icon(Icons.clear, size: ResponsiveHelper.iconSize(context, 14), color: AppColors.grey400),
                        ),
                      )
                    : null,
              ),
              onChanged: (v) => setState(() => _nameFilter = v.trim()),
            ),
          ],

          // 검토 탭에서 상태별 빠른 선택 칩
          if (_currentTabIndex == 0) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Builder(builder: (ctx) {
              final reviewWorkers = _tabWorkers[0];
              final pendingList = reviewWorkers.where((a) => _getAttendanceStatus(a)['status'] == 'pending').toList();
              final lateList    = reviewWorkers.where((a) => _getAttendanceStatus(a)['status'] == 'late').toList();
              final missedList  = reviewWorkers.where((a) => _getAttendanceStatus(a)['status'] == 'missed_checkout').toList();
              if (pendingList.isEmpty && lateList.isEmpty && missedList.isEmpty) return const SizedBox.shrink();
              return Wrap(
                spacing: ResponsiveHelper.spacing(context, 6),
                children: [
                  if (pendingList.isNotEmpty)
                    _buildActionChip(
                      label: '미출근 ${pendingList.length}건',
                      color: AppColors.warning,
                      onTap: () {
                        final grows = pendingList.any((a) => !_selectedIds.contains(a.id)); // [DU305] 선택이 늘 때만 맞춘다
                        setState(() {
                          _selectedIds.addAll(pendingList.map((a) => a.id));
                          _selectAll = _selectedIds.length >= reviewWorkers.length;
                        });
                        if (grows) _revealAfterSelection(list: true);
                      },
                    ),
                  if (lateList.isNotEmpty)
                    _buildActionChip(
                      label: '지각 ${lateList.length}건',
                      color: AppColors.error,
                      onTap: () {
                        final grows = lateList.any((a) => !_selectedIds.contains(a.id)); // [DU305] 선택이 늘 때만 맞춘다
                        setState(() {
                          _selectedIds.addAll(lateList.map((a) => a.id));
                          _selectAll = _selectedIds.length >= reviewWorkers.length;
                        });
                        if (grows) _revealAfterSelection(list: true);
                      },
                    ),
                  if (missedList.isNotEmpty)
                    _buildActionChip(
                      label: '퇴근미기록 ${missedList.length}건',
                      color: AppColors.warningDark,
                      onTap: () {
                        final grows = missedList.any((a) => !_selectedIds.contains(a.id)); // [DU305] 선택이 늘 때만 맞춘다
                        setState(() {
                          _selectedIds.addAll(missedList.map((a) => a.id));
                          _selectAll = _selectedIds.length >= reviewWorkers.length;
                        });
                        if (grows) _revealAfterSelection(list: true);
                      },
                    ),
                ],
              );
            }),
          ],

          SizedBox(height: ResponsiveHelper.spacing(context, 8)),

          // Row 2: 출근 / 조정 / 퇴근 / 리셋 — canManage=false·미래 날짜면 모두 비활성화
          // [5A.1] 미래 날짜 UX guard — server authority defense-in-depth
          Builder(builder: (ctx2) {
            final today = _todayKst;
            final isFutureDate = _kstDay.isAfter(today);
            return Column(
              children: [
                // 반응형 배치: LayoutBuilder 실측 후 분기
                // maxWidth < 380dp → 2×2 그리드 (폰 전체 범위)
                // maxWidth ≥ 380dp → 4열 (태블릿)
                // 근거: '시간 조정' 라벨이 폰 크기(320~430dp)에서 우측 오버플로우
                //   유발 (실측 5.5px @ 380dp). 레이아웃 전환이 font 축소보다 우선(§1).
                LayoutBuilder(builder: (_, constraints) {
                  final isNarrow = constraints.maxWidth < 380;

                  // [UI-3] 네 행동을 색 네 가지로 같은 무게로 두지 않는다 —
                  //   현재 단계(출근·퇴근)는 채움, 시간 조정은 테두리 보조, 리셋은
                  //   테두리 + 빨간 글자로 맨 끝에 둔다(확인 창은 그대로).
                  final ci = Expanded(child: _buildActionButton(icon: Icons.login,   label: '출근',     role: _BatchRole.step,        count: checkInCount,  onPressed: (checkInCount  > 0 && canManage && !isFutureDate) ? _showBatchCheckInDialog    : null));
                  final ad = Expanded(child: _buildActionButton(icon: Icons.tune,    label: '시간 조정', role: _BatchRole.secondary,   count: adjustCount,   onPressed: (adjustCount   > 0 && canManage && !isFutureDate) ? _showBatchAdjustTimeDialog : null));
                  final co = Expanded(child: _buildActionButton(icon: Icons.logout,  label: '퇴근',     role: _BatchRole.step,        count: checkOutCount, onPressed: (checkOutCount > 0 && canManage && !isFutureDate) ? _showBatchCheckOutDialog   : null));
                  final rs = Expanded(child: _buildActionButton(icon: Icons.refresh, label: '리셋',     role: _BatchRole.destructive, count: resetCount,    onPressed: (resetCount    > 0 && canManage && !isFutureDate) ? _showBatchResetDialog     : null));

                  if (isNarrow) {
                    // 2×2 그리드: 각 버튼이 절반 폭을 차지해 '시간 조정' 완전 표시
                    //   윗줄 = 단계 행동(출근·퇴근), 아랫줄 = 보조(시간 조정)·위험(리셋)
                    return Column(mainAxisSize: MainAxisSize.min, children: [
                      // [DU305] 선택 직후 맞춤 대상 — 단계 행동(출근·퇴근) 줄
                      KeyedSubtree(
                        key: _batchStepRowKey,
                        child: Row(children: [
                          ci,
                          SizedBox(width: ResponsiveHelper.spacing(context, 5)),
                          co,
                        ]),
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(context, 5)),
                      Row(children: [
                        ad,
                        SizedBox(width: ResponsiveHelper.spacing(context, 5)),
                        rs,
                      ]),
                    ]);
                  }
                  // 4열 (태블릿): Flexible 안전망이 _buildActionButton 내부에 적용됨
                  // [DU305] 선택 직후 맞춤 대상 — 네 행동이 한 줄
                  return KeyedSubtree(
                    key: _batchStepRowKey,
                    child: Row(children: [
                      ci,
                      SizedBox(width: ResponsiveHelper.spacing(context, 5)),
                      co,
                      SizedBox(width: ResponsiveHelper.spacing(context, 5)),
                      ad,
                      SizedBox(width: ResponsiveHelper.spacing(context, 5)),
                      rs,
                    ]),
                  );
                }),
                if (isFutureDate) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                  Text(
                    '근무일 당일부터 근태 처리가 가능합니다.',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
                    textAlign: TextAlign.center,
                  ),
                ],
              ],
            );
          }),
        ],
      ),
    );
  }

  Widget _buildActionChip({required String label, required Color color, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 8),
          vertical: ResponsiveHelper.spacing(context, 4),
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Text(label, style: ResponsiveHelper.tinyStyle(context, color: color, fontWeight: FontWeight.bold)),
      ),
    );
  }

  /// 액션 버튼
  Widget _buildActionButton({
    required IconData icon,
    required String label,
    required _BatchRole role,
    int count = 0,
    VoidCallback? onPressed,
  }) {
    final isEnabled = onPressed != null;
    final color = switch (role) {
      _BatchRole.step => AppColors.textOnDark,
      _BatchRole.secondary => AppColors.textPrimary,
      _BatchRole.destructive => AppColors.errorDark,
    };
    final bg = !isEnabled
        ? AppColors.grey100
        : role == _BatchRole.step
            ? AppColors.brand
            : AppColors.textOnDark;
    final border = !isEnabled || role == _BatchRole.step
        ? BorderSide.none
        : BorderSide(
            color: role == _BatchRole.destructive
                ? AppColors.errorDark.withValues(alpha: 0.5)
                : AppColors.grey300);

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8), side: border),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 8),
            vertical: ResponsiveHelper.spacing(context, 8),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    icon,
                    size: ResponsiveHelper.iconSize(context, 15),
                    color: isEnabled ? color : AppColors.grey400,
                  ),
                  SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                  // Flexible: 4열 레이아웃에서 긴 라벨('시간 조정' 등)이
                  // Row 경계를 넘지 않도록 수축 허용 (안전망 — 주요 fix는 2×2 전환)
                  Flexible(
                    child: Text(
                      label,
                      style: ResponsiveHelper.smallStyle(
                        context,
                        color: isEnabled ? color : AppColors.grey400,
                      ).copyWith(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                ],
              ),
              if (_selectedIds.isNotEmpty) ...[
                SizedBox(height: ResponsiveHelper.spacing(context, 3)),
                Text(
                  isEnabled ? '$count건' : '0건',
                  style: ResponsiveHelper.tinyStyle(
                    context,
                    color: isEnabled ? color : AppColors.grey400,
                  ).copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 시간 문자열 정규화 — HH:mm 앞 5자리만 사용 (HH:mm:ss 형식 차이 제거)
  String _normalizeTimeKey(String t) {
    final s = t.trim();
    return s.length >= 5 ? s.substring(0, 5) : s;
  }
}
