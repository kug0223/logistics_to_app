part of 'attendance_status_dialog.dart';

// 당일 근태 창 — 업무별 묶음·근무자 줄·배지(본 파일에서 옮김 · 동작 그대로)
extension _AttStatusRows on _AttendanceStatusDialogState {
  /// 업무별 그룹
  Widget _buildWorkTypeGroups(ThemeData theme, {List<ApplicationModel>? workers}) {
    // ✅ workType + 시간 조합으로 그룹화 (장기/단기 합침)
    final Map<String, List<ApplicationModel>> workTypeGroups = {};

    final sourceWorkers = workers ?? _confirmedWorkers;
    final filteredSource = _nameFilter.isEmpty
        ? sourceWorkers
        : sourceWorkers.where((app) {
            final name = _userMap[app.uid]?.name ?? '';
            return name.contains(_nameFilter);
          }).toList();

    for (var app in filteredSource) {
      // [5B.2B] canonical group identity — Root 5B.1B와 동일 원칙.
      // workType_startTime_endTime 단독 key는 동일 business 내 다른 TO(다른 toId)가
      // 같은 workType·시간대를 가질 경우 cross-TO merge를 유발.
      //
      // canonical: businessId | toId | slotId | workDetailId
      // legacy fallback (toId 없음): businessId | workType_startTime_endTime | '' | ''
      final normStart = _normalizeTimeKey(app.startTime);
      final normEnd   = _normalizeTimeKey(app.endTime);
      final toSeg = app.toId ?? '${app.selectedWorkType.trim()}_${normStart}_$normEnd';
      final slotSeg = app.slotId ?? '';
      final wdSeg = app.workDetailId ?? '';
      final groupKey = '${app.businessId}|$toSeg|$slotSeg|$wdSeg';

      workTypeGroups.putIfAbsent(groupKey, () => []);
      workTypeGroups[groupKey]!.add(app);
    }

    // 업무명 → 시작시간 → 종료시간 순 정렬
    final sortedEntries = workTypeGroups.entries.toList()
      ..sort((a, b) {
        final appA = a.value.first;
        final appB = b.value.first;

        final typeCompare = appA.selectedWorkType.compareTo(appB.selectedWorkType);
        if (typeCompare != 0) return typeCompare;

        final timeCompare = AttendanceStatusHelper.timeToMinutes(appA.startTime)
            .compareTo(AttendanceStatusHelper.timeToMinutes(appB.startTime));
        if (timeCompare != 0) return timeCompare;

        return AttendanceStatusHelper.timeToMinutes(appA.endTime)
            .compareTo(AttendanceStatusHelper.timeToMinutes(appB.endTime));
      });

    return Column(
      children: sortedEntries.map((entry) {
        final firstApp = entry.value.first;
        return Padding(
          padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
          child: _buildWorkTypeSection(
            theme,
            firstApp.selectedWorkType,
            entry.value,
            groupKey: entry.key,
            startTime: _normalizeTimeKey(firstApp.startTime),
            endTime: _normalizeTimeKey(firstApp.endTime),
          ),
        );
      }).toList(),
    );
  }

  /// [R7-P1-3] 이 그룹에 **서로 다른 관계**가 섞여 있는가.
  ///
  ///   그룹 키의 조각은 `workDetailId` 이고, 그것이 없는 구 문서는 빈 문자열이
  ///   되어 같은 슬롯의 다른 업무가 한 그룹으로 합쳐진다. 그때 헤더가 첫 관계의
  ///   업무명만 말하면 나머지 행이 그 업무인 것처럼 읽히고, 행끼리도 구별되지
  ///   않는다(미출근 행은 시간 표시가 없다).
  ///   섞였는지는 **그 그룹이 실제로 들고 있는 값**으로만 판단한다.
  bool _isMixedRelationGroup(List<ApplicationModel> workers) {
    if (workers.length < 2) return false;
    final types = workers
        .map((a) => a.selectedWorkType.trim())
        .where((t) => t.isNotEmpty)
        .toSet();
    final ranges = workers.map(_scheduledRangeOf).where((r) => r.isNotEmpty).toSet();
    return types.length > 1 || ranges.length > 1;
  }

  /// [R7-P1-3] 그 관계의 **예정 근무시간** — 모르면 빈 문자열.
  ///
  ///   `WorkDetailHelper.effectiveStart/End` 는 값이 없을 때 '09:00'·'18:00' 을
  ///   돌려준다(입력 기본값 용도). 여기서는 사실 표시라서 그 기본값을 쓰지 않는다 —
  ///   모르는 것을 시간처럼 보여주지 않는다.
  String _scheduledRangeOf(ApplicationModel app) {
    final resolved = WorkDetailHelper.resolve(app, _workDetailTimeMap);
    final rs = (resolved?['startTime'] as String?)?.trim() ?? '';
    final re = (resolved?['endTime'] as String?)?.trim() ?? '';
    final st = rs.isNotEmpty ? rs : app.startTime.trim();
    final en = re.isNotEmpty ? re : app.endTime.trim();
    if (st.isEmpty || en.isEmpty) return '';
    return '$st ~ $en';
  }

  /// [R7-P1-3] 혼합 그룹의 행에 붙이는 문맥 — 업무명 · 예정 시간.
  ///   없는 값은 추정하지 않고 모른다고 적는다.
  String _relationContextOf(ApplicationModel app) {
    final type = app.selectedWorkType.trim();
    final range = _scheduledRangeOf(app);
    final typeLabel = type.isNotEmpty ? type : '업무 정보 없음';
    final rangeLabel = range.isNotEmpty ? range : '예정 시간 정보 없음';
    return '$typeLabel · $rangeLabel';
  }

  /// 업무 유형 섹션
  Widget _buildWorkTypeSection(
    ThemeData theme,
    String workType,
    List<ApplicationModel> workers, {
    required String groupKey,
    String? startTime,
    String? endTime,
  }) {
    // 정렬 모드: 0=상태순, 1=배지순, 2=이름순
    final sortMode = _groupSortMode[groupKey] ?? 0;
    final sortedWorkers = [...workers];
    switch (sortMode) {
      case 2: // 이름순
        sortedWorkers.sort((a, b) {
          final na = _userMap[a.uid]?.name ?? '';
          final nb = _userMap[b.uid]?.name ?? '';
          return na.compareTo(nb);
        });
        break;
      case 1: // 배지순 (배지 무게 높을수록 상단)
        sortedWorkers.sort((a, b) {
          final wa = _badgeWeight(a);
          final wb = _badgeWeight(b);
          if (wa != wb) return wb.compareTo(wa); // 무게 내림차순
          final na = _userMap[a.uid]?.name ?? '';
          final nb = _userMap[b.uid]?.name ?? '';
          return na.compareTo(nb);
        });
        break;
      default: // 0: 상태순 (처리 필요 순)
        sortedWorkers.sort((a, b) {
          final pa = _workerSortPriority(a);
          final pb = _workerSortPriority(b);
          if (pa != pb) return pa.compareTo(pb);
          // 동일 상태면 배지 무게 내림차순 (복잡한 케이스 우선)
          final wa = _badgeWeight(a);
          final wb = _badgeWeight(b);
          if (wa != wb) return wb.compareTo(wa);
          final na = _userMap[a.uid]?.name ?? '';
          final nb = _userMap[b.uid]?.name ?? '';
          return na.compareTo(nb);
        });
    }
    // ✅ 파라미터로 받은 시간 우선 사용
    String timeStr = '';
    if (startTime != null && startTime.isNotEmpty && 
        endTime != null && endTime.isNotEmpty) {
      timeStr = '$startTime ~ $endTime';
    }
    
    // 폴백: WorkDetail에서 시간 조회 (composite key 우선, workType 폴백)
    if (timeStr.isEmpty) {
      final compositeKey = startTime != null && endTime != null
          ? '${workType}_${startTime}_$endTime'
          : null;
      final workDetailTime = (compositeKey != null ? _workDetailTimeMap[compositeKey] : null)
          ?? _workDetailTimeMap[workType];
      if (workDetailTime != null) {
        final wdStartTime = workDetailTime['startTime'] ?? '';
        final wdEndTime = workDetailTime['endTime'] ?? '';
        if (wdStartTime.isNotEmpty && wdEndTime.isNotEmpty) {
          timeStr = '$wdStartTime ~ $wdEndTime';
        }
      }
    }
    
    // 최종 폴백: Application에서 시간 정보 가져오기
    // isNotEmpty 가드 내부 — workers.first 안전
    if (timeStr.isEmpty && workers.isNotEmpty) {
      final firstApp = workers.first;
      if (firstApp.startTime.isNotEmpty && firstApp.endTime.isNotEmpty) {
        timeStr = '${firstApp.startTime} ~ ${firstApp.endTime}';
      }
    }
    
    // [R7-P1-3] 혼합 그룹이면 제목·시간을 첫 관계로 말하지 않는다.
    //   개수는 그 그룹이 들고 있는 값에서 센다 — 없는 정보를 만들지 않는다.
    final isMixedGroup = _isMixedRelationGroup(workers);
    final mixedTypeCount = workers
        .map((a) => a.selectedWorkType.trim())
        .where((t) => t.isNotEmpty)
        .toSet()
        .length;
    final mixedRangeCount =
        workers.map(_scheduledRangeOf).where((r) => r.isNotEmpty).toSet().length;
    final headerTitle =
        (isMixedGroup && mixedTypeCount > 1) ? '여러 업무 $mixedTypeCount종' : workType;
    final headerTime = (isMixedGroup && mixedRangeCount > 1)
        ? '시간 $mixedRangeCount종 — 행에서 확인'
        : timeStr;

    // 업무유형 정보 가져오기
    final workTypeInfo = _workTypeMap[workType];
    final iconColor = workTypeInfo?.color != null 
        ? FormatHelper.parseColor(workTypeInfo!.color!)
        : theme.primaryColor;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 업무 유형 헤더
          Builder(builder: (ctx) {
            // 파트 내 출근 현황 계산
            final checkedInCount = workers.where((a) {
              final s = _getAttendanceStatus(a)['status'] as String;
              return s != 'pending' && s != 'noshow';
            }).length;
            final noShowCount = workers.where((a) {
              return (_getAttendanceStatus(a)['status'] as String) == 'noshow';
            }).length;
            final selectableWorkers = workers.where((a) {
              return (_getAttendanceStatus(a)['status'] as String) != 'noshow';
            }).toList();
            final allSelected = selectableWorkers.isNotEmpty &&
                selectableWorkers.every((a) => _selectedIds.contains(a.id));

            final attendBadgeColor = checkedInCount == workers.length - noShowCount
                ? AppColors.success
                : checkedInCount > 0
                    ? AppColors.warning
                    : AppColors.grey500;

            return GestureDetector(
              onTap: () {
                setState(() {
                  if (allSelected) {
                    for (final a in selectableWorkers) { _selectedIds.remove(a.id); }
                  } else {
                    for (final a in selectableWorkers) { _selectedIds.add(a.id); }
                  }
                  // 그룹 선택 후 _selectAll은 현재 탭의 selectable workers 기준으로 계산
                  // (_confirmedWorkers 전체 기준이면 탭 필터에 따라 checkbox 상태 불일치 발생)
                  final tabSelectable = _tabWorkers[_currentTabIndex]
                      .where((a) => (_getAttendanceStatus(a)['status'] as String) != 'noshow')
                      .toList();
                  _selectAll = tabSelectable.isNotEmpty &&
                      tabSelectable.every((a) => _selectedIds.contains(a.id));
                });
                // [DU305] 그룹을 선택했으면 처리 진입(일괄 버튼 첫 줄)만 맞춘다 — 목록은 사용자가 보고 있는 그 자리다.
                if (!allSelected) _revealAfterSelection(list: false);
              },
              child: Container(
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
                // [DU305] 출근·정렬 칩 열을 제목 오른쪽에 둘 때 시간 문구가 한 줄로 들어가면 지금 배치 그대로다.
                //   안 들어가면(B320·배율 2.0 관측: 시간이 '22:30 / ~ / 23:30' 세 줄로 갈림) 두 칩을
                //   제목·시간 아래 한 줄로 내린다 — 글자·문구·색·정보·탭 동작은 그대로, 배치만 바꾼다.
                //   시간 범위는 '~' 뒤에서만 줄을 바꾼다([_rangeDisplay]). 폭 판정은 실제 렌더와 같은 유효 스타일로
                //   잰 값이다([_lineWidth]·[_workTypeGlyphWidth]). 화면 폭·배율 임계값으로 나누지 않는다.
                child: LayoutBuilder(builder: (lctx, hc) {
                  final sm = _groupSortMode[groupKey] ?? 0;
                  const labels = ['상태순', '배지순', '이름순'];
                  const icons  = [Icons.swap_vert, Icons.filter_list, Icons.sort_by_alpha];
                  final isActive = sm != 0;
                  final badgeText = '출근 $checkedInCount/${workers.length - noShowCount}';
                  final badgeStyle = ResponsiveHelper.tinyStyle(context, color: attendBadgeColor)
                      .copyWith(fontWeight: FontWeight.bold);
                  final sortStyle = ResponsiveHelper.tinyStyle(
                    context,
                    color: isActive ? theme.primaryColor : AppColors.grey500,
                  ).copyWith(fontWeight: FontWeight.w600);
                  final timeStyle = ResponsiveHelper.smallStyle(context, color: AppColors.grey600);
                  final timeShown = _rangeDisplay(headerTime);
                  final glyphSize = ResponsiveHelper.iconSize(context, 14);

                  final lead = <Widget>[
                    // 파트 체크박스
                    AppCheckbox(value: allSelected),
                    SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                    // 업무유형 아이콘 (소형)
                    Container(
                      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 4)),
                      decoration: BoxDecoration(
                        color: iconColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: workTypeInfo != null
                          ? WorkTypeIcon.build(
                              workTypeInfo,
                              color: iconColor,
                              size: glyphSize,
                            )
                          : Icon(
                              Icons.work_outline,
                              color: iconColor,
                              size: glyphSize,
                            ),
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                  ];
                  final titleCol = Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          headerTitle,
                          style: ResponsiveHelper.subtitleStyle(context).copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (headerTime.isNotEmpty)
                          Text(
                            timeShown,
                            semanticsLabel: headerTime,
                            style: timeStyle,
                          ),
                      ],
                    ),
                  );
                  // 출근 현황 배지
                  final badge = Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 10),
                      vertical: ResponsiveHelper.spacing(context, 5),
                    ),
                    decoration: BoxDecoration(
                      color: attendBadgeColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: attendBadgeColor.withValues(alpha: 0.4)),
                    ),
                    child: Text(badgeText, style: badgeStyle),
                  );
                  // 정렬 토글 버튼 (탭마다 순환: 상태순→배지순→이름순)
                  final sortToggle = GestureDetector(
                    onTap: () => setState(() =>
                        _groupSortMode[groupKey] = (sm + 1) % 3),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 7),
                        vertical: ResponsiveHelper.spacing(context, 4),
                      ),
                      decoration: BoxDecoration(
                        color: isActive
                            ? theme.primaryColor.withValues(alpha: 0.12)
                            : AppColors.textOnDark,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isActive
                              ? theme.primaryColor.withValues(alpha: 0.4)
                              : AppColors.border,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icons[sm],
                            size: ResponsiveHelper.iconSize(context, 11),
                            color: isActive ? theme.primaryColor : AppColors.grey500,
                          ),
                          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                          Text(labels[sm], style: sortStyle),
                        ],
                      ),
                    ),
                  );

                  // 한 줄 판정: 앞부분(체크박스 Icon + 간격 + 아이콘 상자 + 간격) + 시간 한 줄 + 칩 열(넓은 칩) ≤ 머리 폭.
                  //   칩 폭 = 좌우 padding + 테두리 1+1 + 내용. 가운데 열 폭은 Row 가 정확히 이 차이로 준다.
                  final leadW = ResponsiveHelper.iconSize(context, 22) +
                      ResponsiveHelper.spacing(context, 10) * 2 +
                      ResponsiveHelper.spacing(context, 4) * 2 +
                      _workTypeGlyphWidth(lctx, workTypeInfo, glyphSize);
                  final badgeW = ResponsiveHelper.spacing(context, 10) * 2 + 2 +
                      _lineWidth(lctx, badgeText, badgeStyle);
                  final sortW = ResponsiveHelper.spacing(context, 7) * 2 + 2 +
                      ResponsiveHelper.iconSize(context, 11) + ResponsiveHelper.spacing(context, 3) +
                      _lineWidth(lctx, labels[sm], sortStyle);
                  final chipsW = badgeW > sortW ? badgeW : sortW;
                  final timeW = headerTime.isEmpty ? 0.0 : _lineWidth(lctx, timeShown, timeStyle);
                  final rowFits = leadW + timeW + chipsW <= hc.maxWidth;

                  if (rowFits) {
                    return Row(
                      children: [
                        ...lead,
                        titleCol,
                        // 출근현황 + 전체확인/취소 칩 + 정렬 토글
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            badge,
                            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                            sortToggle,
                          ],
                        ),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [...lead, titleCol]),
                      SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                      Wrap(
                        spacing: ResponsiveHelper.spacing(context, 6),
                        runSpacing: ResponsiveHelper.spacing(context, 4),
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [badge, sortToggle],
                      ),
                    ],
                  );
                }),
              ),
            );
          }),

          // 근무자 목록
          Padding(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 8)),
            child: Column(
              children: sortedWorkers
                  .map((app) =>
                      _buildWorkerCard(app, showRelationContext: isMixedGroup))
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }

  /// 퇴근 미처리 여부: 출근은 했으나 퇴근 미처리 + 예정 퇴근시간 초과
  bool _isMissedCheckout(ApplicationModel app) {
    final s = _getAttendanceStatus(app)['status'] as String;
    if (s != 'checkin' && s != 'late') return false;
    final effEnd = WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap);
    if (effEnd.isEmpty) return false;
    final parts = effEnd.split(':');
    if (parts.length != 2) return false;
    final endH = int.tryParse(parts[0]);
    final endM = int.tryParse(parts[1]);
    if (endH == null || endM == null) return false;
    // _kstDay 기준으로 퇴근 예정시각 계산 (야간 자정 넘김 보정)
    final workDay = _kstDay;
    var endAt = Kst.atMinutes(workDay, endH * 60 + endM); // [R6 J27 D5] KST 근무일 + 퇴근 예정(instant)
    final effStart = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
    final startParts = effStart.split(':');
    final startH = int.tryParse(startParts.first) ?? 0;
    final startM = startParts.length > 1 ? (int.tryParse(startParts[1]) ?? 0) : 0;
    if (endH < startH || (endH == startH && endM < startM)) endAt = endAt.add(const Duration(days: 1));
    return AppClock.now().isAfter(endAt);
  }

  /// 근무자 카드
  Widget _buildWorkerCard(ApplicationModel app,
      {bool showRelationContext = false}) {
    final theme = Theme.of(context);
    final statusInfo = _getAttendanceStatus(app);
    final isSelected = _selectedIds.contains(app.id);
    // [5B.2A] focused mode — 진입 시 해당 application 강조 (5초 후 자동 해제는 미구현, 탭 이동으로 맥락 제공)
    final isFocused = _highlightedAppId == app.id;
    final displayName = _getDisplayName(app.uid);
    final genderAge = _getGenderAge(app.uid);
    final overdueCheckout = _isMissedCheckout(app);
    // [DU305] 현재 탭에서 화면 순서상 첫 선택 카드 — 선택 직후 목록 맞춤 대상([_revealAfterSelection]).
    final isFirstSelected = isSelected && _firstSelectedPending;
    if (isFirstSelected) _firstSelectedPending = false;

    return KeyedSubtree(
      key: isFirstSelected ? _firstSelectedCardKey : null,
      child: Container(
      // [5B.2B] focused card에 GlobalKey 부여 → Scrollable.ensureVisible 대상
      key: isFocused ? _focusedCardKey : null,
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 6)),
      decoration: BoxDecoration(
        color: isSelected
            ? theme.primaryColor.withValues(alpha: 0.08)
            : isFocused
                ? AppColors.info.withValues(alpha: 0.06)
                : overdueCheckout
                    ? AppColors.warning.withValues(alpha: 0.04)
                    : AppColors.textOnDark,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isSelected
              ? theme.primaryColor
              : isFocused
                  ? AppColors.info
                  : overdueCheckout
                      ? AppColors.warning.withValues(alpha: 0.6)
                      : AppColors.border,
          width: isSelected || isFocused || overdueCheckout ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow03,
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            final user = _userMap[app.uid];
            if (user != null) {
              final statusInfo = _getAttendanceStatus(app);
              WorkerDetailDialog.show(
                context: context,
                user: user,
                application: app,
                businessId: _selectedBusinessId,
                isConfirmed: true,
                showApprovalButtons: false,
                attendanceStatus: statusInfo['status'] as String,
                onStatusChanged: () {
                  _hasChanges = true;
                  _loadData();
                },
              );
            }
          },
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 12),
              vertical: ResponsiveHelper.spacing(context, 8),
            ),
            // 노쇼 결원 복구 행동 = 카드 줄(체크박스 · 정보 · 확인/취소) 아래 카드 안 다음 줄 · 카드 안쪽 전체 폭(_withRecoveryLine).
            child: _withRecoveryLine(app, statusInfo['status'] == 'noshow' && !app.isStaffingReleased, Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // 체크박스 — GestureDetector로 격리하여 카드 탭과 분리
                // 누름 영역을 최소 48×48 로(불투명). 체크 그림의 위치·크기는 그대로(왼쪽 padding 유지)이고,
                //   늘어난 영역이 예전 뒤 간격(8s)을 대신하므로 그 간격은 뺀다. 카드 보기 탭은 이 영역 밖에서 그대로다.
                GestureDetector(
                  onTap: () => _toggleSelection(app.id),
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: ResponsiveHelper.spacing(context, 8),
                          vertical: ResponsiveHelper.spacing(context, 10),
                        ),
                        child: AppCheckbox(value: isSelected),
                      ),
                    ),
                  ),
                ),

                // 정보
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 장기 태그 + 이름 + 성별/나이
                      Row(
                        children: [
                          // 장기 배지 (이름 앞에)
                          if (app.isLongTermApplication) ...[
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: ResponsiveHelper.spacing(context, 6),
                                vertical: ResponsiveHelper.spacing(context, 2),
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.longTermBg,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '장기',
                                style: ResponsiveHelper.tinyStyle(
                                  context,
                                  color: AppColors.longTermDark,
                                ).copyWith(fontWeight: FontWeight.bold),
                              ),
                            ),
                            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                          ],
                          // [COMMON-TEXT-LAYOUT.28] 이름 + (인력번호·나이, 성별) 을 한 문단으로 — 이름은 말줄임하지 않는다.
                          //   320dp·글자 1.3 에서 괄호가 폭을 먼저 차지해 이름이 '합성 …' 이 됐다.
                          //   괄호는 한 덩어리로 다음 줄로 넘어간다.
                          Expanded(
                            child: Text.rich(
                              TextSpan(children: [
                                TextSpan(
                                  text: TextLayout.identity(displayName),
                                  semanticsLabel: displayName,
                                  style: ResponsiveHelper.bodyStyle(context).copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (genderAge.isNotEmpty)
                                  TextSpan(
                                    text: ' ${genderAge.replaceAll(' ', '\u00A0')}',
                                    semanticsLabel: ' $genderAge',
                                    style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
                                  ),
                              ]),
                            ),
                          ),
                        ],
                      ),

                      // [R7-P1-3] Row 1.5: 관계 문맥 — 혼합 그룹에서만.
                      //   미출근 행은 아래 '시간 정보' 가 비어 있어서, 같은 사람의
                      //   다른 관계와 구별할 단서가 없었다. 그 그룹에서만 붙인다.
                      if (showRelationContext)
                        Padding(
                          padding: EdgeInsets.only(
                              top: ResponsiveHelper.spacing(context, 3)),
                          child: Row(
                            children: [
                              Icon(Icons.work_outline,
                                  size: ResponsiveHelper.iconSize(context, 13),
                                  color: AppColors.grey500),
                              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                              Expanded(
                                child: Text(
                                  _relationContextOf(app),
                                  style: ResponsiveHelper.smallStyle(context,
                                      color: AppColors.grey600),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),

                      // Row 2: 시간 정보
                      Builder(builder: (context) {
                        final timeText = statusInfo['timeText'] as String?;
                        final attendance = _attendanceMap[app.id];
                        if (timeText == null) return const SizedBox.shrink();
                        return Padding(
                          padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 4)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.access_time,
                                    size: ResponsiveHelper.iconSize(context, 13),
                                    color: AppColors.grey500,
                                  ),
                                  SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                                  // [DU305] 출퇴근 시각 범위를 말줄임으로 숨기지 않는다(Standards §3, B320·2.0 관측 '06:00 ···').
                                  //   줄은 '~' 뒤에서만 바꾸고 시각 안에서는 끊지 않는다. 화면 읽기·검색은 원문이다.
                                  Flexible(
                                    child: Text(
                                      _rangeDisplay(timeText),
                                      semanticsLabel: timeText,
                                      style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
                                    ),
                                  ),
                                ],
                              ),
                              if (attendance != null &&
                                  (attendance.originalCheckIn != null ||
                                   attendance.originalCheckOut != null ||
                                   attendance.isModified == true))
                                Padding(
                                  padding: EdgeInsets.only(
                                    top: ResponsiveHelper.spacing(context, 2),
                                    left: ResponsiveHelper.spacing(context, 17),
                                  ),
                                  child: _buildOriginalTimeHint(attendance),
                                ),
                            ],
                          ),
                        );
                      }),

                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),

                      // Row 3: 상태 배지 + 추가 플래그 배지
                      Wrap(
                        spacing: ResponsiveHelper.spacing(context, 6),
                        runSpacing: ResponsiveHelper.spacing(context, 4),
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // 메인 상태 배지 (출근/퇴근/급여확정/최종확정 등)
                          _buildMainStatusBadge(statusInfo, theme),

                          // [ATTENDANCE-UNKNOWN-DEST.28] 기록된 근태 상태가 없다 — 통계의 '근태 확인 필요'와 같은 말.
                          //   위 배지는 출퇴근 시각으로 고른 것이라, 상태가 없다는 사실은 따로 둔다(추정하지 않는다).
                          if (_attendanceMap[app.id]?.status == AttendanceModel.statusUnconfirmed)
                            Container(
                              key: ValueKey('att-unconfirmed-${app.id}'),
                              padding: EdgeInsets.symmetric(
                                horizontal: ResponsiveHelper.spacing(context, 5),
                                vertical: ResponsiveHelper.spacing(context, 2),
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.purple.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text('근태 확인 필요',
                                  softWrap: false,
                                  style: ResponsiveHelper.tinyStyle(context,
                                      color: AppColors.purple, fontWeight: FontWeight.w600)),
                            ),

                          // 계약서 서명 상태 배지 (미작성·서명대기만 표시)
                          _buildContractBadge(app.id),

                          // 리컨펌 상태 배지 (출근확인/미응답)
                          _buildReconfirmBadge(app),

                          // 추가 플래그 배지 (지각/조퇴/연장/심야)
                          ..._buildExtraBadges(app),

                          // 출근 방식 배지 (GPS/비콘/수동)
                          _buildCheckInMethodBadge(_attendanceMap[app.id]),

                          // GPS 의심 출근 배지 (CF 서버 검증 결과)
                          if (_attendanceMap[app.id]?.checkInSuspicious == true)
                            _buildCheckInSuspiciousBadge(_attendanceMap[app.id]!),

                          // [R5.2] 대체 충원 진행 중 배지 — staffingReleasedAt 설정된 NO_SHOW
                          if (statusInfo['status'] == 'noshow' && app.isStaffingReleased)
                            _buildStaffingReleasedBadge(),

                          // 퇴근 미처리 경고 배지
                          if (overdueCheckout)
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: ResponsiveHelper.spacing(context, 7),
                                vertical: ResponsiveHelper.spacing(context, 2),
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.warning.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                    color: AppColors.warning.withValues(alpha: 0.4)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.warning_amber_rounded,
                                      size: ResponsiveHelper.iconSize(context, 11),
                                      color: AppColors.warning),
                                  SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                                  Text(
                                    '퇴근 미처리',
                                    style: ResponsiveHelper.tinyStyle(context,
                                            color: AppColors.warning)
                                        .copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),

                      // [DU584b r2] 결원 복구 행동(같은 조건 · 같은 _buildNoshowRecoveryButton)은 정보 열 밖 카드 다음 줄로 옮겼다 — _withRecoveryLine.
                    ],
                  ),
                ),

                // 확인/취소 버튼
                _buildConfirmButton(app),
              ],
            )),
          ),
        ),
      ),
    ),
    );
  }

  // [R5.2] NO_SHOW 대체 인력 충원 행동 줄 — 조건: status==noshow + !released(그 밖 !longTerm · canManageTo · 당일 · 모집 단위 열림은 _buildNoshowRecoveryButton 안).
  // 행동은 카드 줄(체크박스 · 정보 · 확인/취소) 아래 카드 안 다음 줄에 카드 안쪽 전체 폭으로 둔다.
  //   정보 열(Expanded) 안 · 왼쪽 32 들여쓰기에서는 320 · 글자 2.0 에서 글이 단추 밖으로 넘쳤다(g2 TB 넘침 43px). 조건이 아니면 카드 줄을 그대로 돌려준다(배치 불변).
  Widget _withRecoveryLine(ApplicationModel app, bool showRecovery, Widget row) {
    if (!showRecovery) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [row, _buildNoshowRecoveryButton(app)],
    );
  }

  // [R5.2] NO_SHOW 대체 인력 충원 버튼 구성
  // 조건: today + !isLongTerm + !isStaffingReleased + canManageTo + 모집 단위 open
  // 당일 운영 복구 전용 — 과거 날짜 미노출
  // 이미 released: Wrap에 _buildStaffingReleasedBadge() 표시 (위에서 처리)
  Widget _buildNoshowRecoveryButton(ApplicationModel app) {
    // [R6 J21·J20] 행의 지원서 사업장(실제 대상)으로 묻고 네 상태를 구독한다.
    final canManageTo = AdminPermissions.of(context).check(Perm.manageTo, app.businessId) == PermissionCheck.allowed;
    if (!canManageTo) return const SizedBox.shrink();
    if (app.isLongTermApplication) return const SizedBox.shrink();
    if (app.isStaffingReleased) return const SizedBox.shrink();
    // [CROSS-SLICE-1A] 종료된 모집 단위에는 권하지 않는다 — 반납해도 채울 수
    //   없고 서버도 같은 이유로 거절한다. 지원자 화면과 같은 판정이다.
    //   모르는 상태(null)는 숨기지 않는다 — 서버가 최종 판정한다.
    final wdId = app.wdId;
    if (wdId != null && _closedUnitByWdId?[wdId] == true) {
      return const SizedBox.shrink();
    }
    // 당일 날짜 게이트 (연/월/일 비교 — 시간값 비교 금지)
    final todayKst = FormatHelper.toKstDate(AppClock.now());
    final dialogDateKst = FormatHelper.toKstDate(_kstDay);
    if (dialogDateKst.year != todayKst.year ||
        dialogDateKst.month != todayKst.month ||
        dialogDateKst.day != todayKst.day) {
      return const SizedBox.shrink(); // 과거/미래 날짜 → CTA 숨김
    }

    return Padding(
      padding: EdgeInsets.only(
        top: ResponsiveHelper.spacing(context, 8),
        // [DU584b r2] 왼쪽 32 들여쓰기(체크박스 보정) 없음 — 이 행동 줄은 이제 카드 안쪽 전체 폭이다(_withRecoveryLine).
      ),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton(
          onPressed: _isSeatReleasing
              ? null
              : () => unawaited(_releaseNoshowSeat(app)),
          style: OutlinedButton.styleFrom(
            // [DU584b] 진입 = brand 글 · brand 외곽선(알파 그대로) · brand 아이콘 — 판정170 §5 · O002 같은 행동과 맞춤. 노쇼 배지 · 당일/종료 가드 · 확인창 그대로.
            foregroundColor: AppColors.brand,
            side: BorderSide(color: AppColors.brand.withValues(alpha: 0.7)),
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 10),
              vertical: ResponsiveHelper.spacing(context, 6),
            ),
            minimumSize: Size.zero,
            // visual compact 유지 + touch target >= 48dp
            tapTargetSize: MaterialTapTargetSize.padded,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8)),
            textStyle: ResponsiveHelper.smallStyle(context)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.group_add_outlined,
                size: ResponsiveHelper.iconSize(context, 14),
                color: AppColors.brand),
            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
            // [DU584b r2] 글은 줄이지 않는다(말줄임 · 숨김 0) — 자리가 모자라면 단추 밖으로 넘치지 않고 단추 안에서 줄을 바꾼다(안전망).
            // O002 같은 행동과 같은 글 — 낱말 안 끊김 0(읽는 이름 원문). 조건 · 색 · 아이콘 · 콜백 그대로.
            Flexible(child: Text(TextLayout.keepWords('빈자리 다시 모집'), semanticsLabel: '빈자리 다시 모집')),
          ]),
        ),
      ),
    );
  }

  /// [R5.2] 대체 충원 진행 중 배지 — Wrap 내 인라인 (staffingReleasedAt 설정된 상태)
  Widget _buildStaffingReleasedBadge() {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppColors.grey300),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.people_outline,
            size: ResponsiveHelper.iconSize(context, 11),
            color: AppColors.grey500),
        SizedBox(width: ResponsiveHelper.spacing(context, 3)),
        // 처리 결과 이름(O002 배지와 같은 글) — 조건(노쇼 + 좌석 반납 처리 이력) · 회색 칩 · 크기 · 자리 그대로. 지금 모집 중이라고 말하지 않는다.
        // 칩 안 글이 남은 폭보다 길면 칩 밖으로 넘치지 않고 낱말(띄어쓰기)에서만 줄을 바꾼다 — 글 · 색 · 크기 · 조건 그대로 · 읽는 이름 원문.
        Flexible(
          child: Text(TextLayout.keepWords('자리 비움 처리됨'),
              semanticsLabel: '자리 비움 처리됨',
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500)
                  .copyWith(fontWeight: FontWeight.w500)),
        ),
      ]),
    );
  }

  /// [R5.2] NO_SHOW 좌석 반납 → seat release CF 호출 → 성공 시 DayApplicantsDialog(오늘)
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_releaseNoshowSeatLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _releaseNoshowSeat(ApplicationModel app) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('attendanceStatus._isSeatReleasing', this), () => _releaseNoshowSeatLocked(app));

  Future<void> _releaseNoshowSeatLocked(ApplicationModel app) async {
    if (_isSeatReleasing) return;

    // O002 확인창과 같은 제목 · 본문 · 확인 글(이름 = 이 창의 근로자 이름 · 없으면 해당 근무자). 셸 기본 brand · 뒤 실행 · 가드 그대로.
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '빈자리 다시 모집',
      message:
          '${_userMap[app.uid]?.name ?? '해당 근무자'}님의 오늘 근무가 노쇼로 기록됐어요. 이 자리를 비우고 다시 모집해요.\n'
          '확정 기록은 그대로 남고, 이 근무가 차지하던 1자리를 모집 정원으로 돌려요.',
      confirmText: '다시 모집',
      cancelText: '취소',
    );
    if (!confirmed || !mounted) return;

    setState(() => _isSeatReleasing = true);

    final success = await _firestoreService.releaseNoshowSeat(
        applicationId: app.id);

    if (!mounted) return;
    setState(() => _isSeatReleasing = false);

    // [12-06 FSM B4] 결과 모름 = 서버가 반납했을 수 있다 — 화면을 다시 읽고(오래된 정원 표시 0) 다음 단계는 열지 않는다.
    if (success == null) {
      _hasChanges = true;
      unawaited(_loadData());
      return;
    }
    // §17: 실패 시 dialog 미오픈, 현재 화면에 남음
    if (!success) return;

    // Reload to reflect staffingReleasedAt
    _hasChanges = true;
    unawaited(_loadData()); // non-blocking refresh

    // §13: seat release 성공 → DayApplicantsDialog(오늘) 오픈
    // _buildNoshowRecoveryButton isToday gate 통과 후
    // 이 경로에 도달하므로 _kstDay == today 보장. DateTime.now() ambient clock 불필요.
    if (!mounted) return;
    final bizId = _selectedBusinessId ??
        (widget.businessIds.isEmpty ? null : widget.businessIds.first);
    if (bizId == null) return;
    // [ISG2-REFRESH] 이 진입점은 결과를 버리고 있었다 — 여기서 확정·초대를
    //   해도 공고 탭·Home 은 모르고 있었다(좌석 반납 직후라 바뀌는 쪽이다).
    final changed = await AdminScopedDialogs.openDayApplicants(
      context,
      date: _kstDay,
      targetBusinessId: bizId,
      businessIds: [bizId],
      businesses: widget.businesses ?? [],
    );
    if (changed == true && mounted) {
      WorkforceController.notifyDataChanged(
        origin: AdminMutationOrigin.workforce,
      );
    }
  }

  /// 계약서 서명 상태 배지 — 미작성·서명대기만 표시, 완료는 생략
  Widget _buildContractBadge(String appId) {
    final status = _contractStatusMap.statuses[appId];
    final IconData icon;
    final String label;
    final Color color;
    // [REISSUE-RECOVERY] `계약미작성` 은 "없다고 확인됐다"는 말이다.
    //   조회하지 못한 것을 그렇게 적으면 있는 계약을 또 만들러 가고,
    //   배지를 아예 지우면(이 화면은 완료 시 배지를 생략한다) 다 됐다고 읽힌다.
    if (_contractStatusMap.isUnresolved(appId)) {
      icon = Icons.help_outline;
      label = '계약확인불가';
      color = AppColors.grey600;
    } else if (_contractStatusMap.isMissingContract(appId)) {
      icon = Icons.assignment_late_outlined;
      label = '계약미작성';
      color = AppColors.error;
    } else if (status == ContractStatus.pendingWorker.value) {
      // [R6 J31/J32] 근무자 서명 대기 = 계약 표(관리자) 짧은 문구 '서명 대기' · brand(J36) · 아이콘
      final p = StatusPresentations.ofContract(ContractStatus.pendingWorker);
      icon = p.icon!; // 표 행에 아이콘이 있다(draw_outlined)
      label = p.short;
      color = p.fg;
    } else {
      return const SizedBox.shrink();
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 5),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 9, color: color),
          const SizedBox(width: 2),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context, color: color)
                .copyWith(fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  /// 리컨펌(재확인) 상태 배지 — confirmed(출근확인)/pending(미응답)만 표시
  Widget _buildReconfirmBadge(ApplicationModel app) {
    final status = app.reconfirmStatus;
    if (status == null || status == 'declined') return const SizedBox.shrink();
    // [RECONFIRM-ADMIN-BADGE] 응답 없이 출근해도 서버는 reconfirmStatus 를 바꾸지 않는다
    //   (출퇴근 writer 는 이 필드를 쓰지 않는다) — 퇴근까지 끝난 지원서도 pending 이다.
    //   출근 기록이 있으면 '미응답'은 더 이상 운영 신호가 아니므로 숨긴다.
    //   판정은 이 화면이 이미 가진 그 지원서의 근태(_attendanceMap[app.id])로만 한다.
    if (status == 'pending' && _attendanceMap[app.id]?.checkInAt != null) {
      return const SizedBox.shrink();
    }

    final IconData icon;
    final String label;
    final Color color;

    if (status == 'confirmed') {
      icon = Icons.check_circle_outline_rounded;
      label = '출근확인';
      color = AppColors.successDark;
    } else {
      // 'pending' — H-2 알림 발송됨, 아직 미응답
      icon = Icons.help_outline_rounded;
      label = '미응답';
      color = AppColors.warningDark;
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 5),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 9, color: color),
          const SizedBox(width: 2),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context, color: color)
                .copyWith(fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  /// 메인 상태 배지 (출근/퇴근/급여확정/최종확정 등 워크플로 단계)
  Widget _buildMainStatusBadge(Map<String, dynamic> statusInfo, ThemeData theme) {
    final status = statusInfo['status'] as String;
    final Color color;
    final String text;

    switch (status) {
      // presentation-ok: J31 단계 배지 — 지각 출근도 단계는 '출근'(지각은 옆 보조 배지가 따로 표시)
      case 'late':
        text = '출근';
        color = theme.primaryColor;
        break;
      // presentation-ok: J31 단계 배지 — 조퇴도 단계는 '퇴근'(조퇴는 옆 보조 배지가 따로 표시)
      case 'early_leave':
        text = '퇴근';
        color = AppColors.purple;
        break;
      default:
        // wage_confirmed(조퇴) 같은 조합 텍스트에서 괄호 제거
        text = (statusInfo['text'] as String)
            .replaceAll(_AttendanceStatusDialogState._parenRe, '')
            .trim();
        color = statusInfo['color'] as Color;
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: ResponsiveHelper.tinyStyle(context, color: color)
            .copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }

  /// 추가 플래그 배지 목록 (지각/조퇴/연장/심야)
  List<Widget> _buildExtraBadges(ApplicationModel app) {
    final attendance = _attendanceMap[app.id];
    if (attendance == null) return [];
    if (attendance.status == AttendanceModel.statusNoShow) return [];

    final flags = AttendanceBadgeHelper.compute(
      checkIn: attendance.checkIn,
      checkOut: attendance.checkOut,
      effStart: WorkDetailHelper.effectiveStart(app, _workDetailTimeMap),
      effEnd: WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap),
      wageDetail: attendance.wageDetail,
    );

    return [
      if (flags.isEarlyArrival) _buildFlagBadge('조출', AppColors.success),
      if (flags.isLate) _buildFlagBadge('지각', AppColors.warningDark),
      if (flags.isEarlyLeave) _buildFlagBadge('조퇴', AppColors.warningDark), // [R6-B A7-22] 조퇴 = 근태 표 warning 톤 글자(amber → warningDark · 지각과 같은 톤)
      if (flags.isOvertime) _buildFlagBadge('연장', AppColors.info),
      if (flags.isNight) _buildFlagBadge('심야', AppColors.purple),
    ];
  }

  Widget _buildFlagBadge(String text, Color color) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: ResponsiveHelper.tinyStyle(context, color: color)
            .copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }

  /// 관리자가 시간 수정 시 원본 근무자 기록을 작은 텍스트로 표시
  Widget _buildOriginalTimeHint(AttendanceModel attendance) {
    // 초(秒) 제거 후 비교: originalCheckIn은 "HH:mm:ss", checkIn은 반올림 후 "HH:mm"일 수 있음
    final hasOriginalIn = attendance.originalCheckIn != null &&
        _trimSeconds(attendance.originalCheckIn!) != _trimSeconds(attendance.checkIn ?? '');
    final hasOriginalOut = attendance.originalCheckOut != null &&
        _trimSeconds(attendance.originalCheckOut!) != _trimSeconds(attendance.checkOut ?? '');
    if (!hasOriginalIn && !hasOriginalOut) return const SizedBox.shrink();

    final parts = <String>[];
    if (hasOriginalIn) parts.add('출근 ${_trimSeconds(attendance.originalCheckIn!)}');
    if (hasOriginalOut) parts.add('퇴근 ${_trimSeconds(attendance.originalCheckOut!)}');

    return Tooltip(
      message: '근무자 원본 기록: ${parts.join(' / ')}',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.history, size: ResponsiveHelper.iconSize(context, 10),
              color: AppColors.grey400),
          SizedBox(width: ResponsiveHelper.spacing(context, 2)),
          Text(
            parts.join(' / '),
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400),
          ),
        ],
      ),
    );
  }

  /// 출근 방식 배지 (GPS / 비콘 / 수동)
  Widget _buildCheckInMethodBadge(AttendanceModel? attendance) {
    final method = attendance?.checkInMethod;
    if (method == null || method.isEmpty) return const SizedBox.shrink();

    final (IconData icon, String label, Color color) = switch (method) {
      'gps'    => (Icons.gps_fixed, 'GPS', AppColors.info),
      'beacon' => (Icons.bluetooth, '비콘', AppColors.purple),
      'manual' => (Icons.edit_outlined, '수동', AppColors.grey500),
      _        => (Icons.help_outline, method, AppColors.grey400),
    };

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 11), color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context, color: color,
                fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  /// GPS 의심 출근 배지 — CF 서버 검증에서 반경 초과로 마킹된 경우 표시
  Widget _buildCheckInSuspiciousBadge(AttendanceModel attendance) {
    final distance = attendance.checkInDistance;
    final label = distance != null ? '위치의심 ${distance}m' : '위치의심';
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppColors.error.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_off_outlined,
              size: ResponsiveHelper.iconSize(context, 11),
              color: AppColors.error),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context,
                color: AppColors.error, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  /// 확인/취소 버튼
  /// - 완료 탭(isDone): 숨김
  /// - 확인 탭(adminConfirmed): ✕ 버튼
  /// - 그 외 + 출퇴근 둘 다 있음: ✓ 버튼
  Widget _buildConfirmButton(ApplicationModel app) {
    final attendance = _attendanceMap[app.id];
    final isDone = attendance?.wageStatus == AttendanceModel.wageCalculated ||
                   attendance?.wageStatus == AttendanceModel.wageConfirmed ||
                   attendance?.wageStatus == AttendanceModel.wageTransferred ||
                   attendance?.status == AttendanceModel.statusNoShow;
    if (isDone) return const SizedBox.shrink();
    // [UI-3] 글자 없는 빨간 X 는 삭제·리셋처럼 읽혔다 — 무엇을 하는지 이름으로 말한다.
    //   확인 = 정산 준비 1차 확인(브랜드), 확인 취소 = 그 표시만 되돌림(중립 글자).
    final isAdminConfirmed = attendance?.adminConfirmed == true;
    if (isAdminConfirmed) {
      return _rowTextAction('확인 취소', AppColors.textSecondary,
          () => _unconfirmWorker(app));
    }
    final canConfirm = attendance?.checkIn != null && attendance?.checkOut != null;
    if (!canConfirm) return const SizedBox.shrink();
    return _rowTextAction('확인', AppColors.brand, () => _confirmWorker(app));
  }

  Widget _rowTextAction(String label, Color color, VoidCallback onTap) {
    return TextButton(
      onPressed: _isLoading ? null : onTap,
      style: TextButton.styleFrom(
        foregroundColor: color,
        padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 8)),
        minimumSize: const Size(0, 36),
      ),
      child: Text(label,
          style: ResponsiveHelper.smallStyle(context, color: color)
              .copyWith(fontWeight: FontWeight.w600)),
    );
  }
}
