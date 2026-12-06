part of 'create_to_screen.dart';

// 공고 등록 — 기존 공고 불러오기 · 업무 상세 추가/수정/삭제
extension _CreateTOLoadExisting on _AdminCreateTOScreenState {
  // ============================================================
  // 기존 공고 불러오기
  // ============================================================

  Future<void> _showLoadFromExistingDialog() async {
    if (_selectedBusiness == null) {
      ToastHelper.showWarning('먼저 사업장을 선택해주세요');
      return;
    }

    final rootNav = Navigator.of(context, rootNavigator: true);
    DialogHelper.showLoading(context, message: '공고 목록 불러오는 중...');

    try {
      _recentTOsForLoad = await _firestoreService.getTOsByBusiness(
        _selectedBusiness!.id,
        limit: 30,
      );
    } catch (e) {
      debugPrint('❌ TO 목록 로드 실패: $e');
      if (mounted) ToastHelper.showError('공고 목록을 불러올 수 없습니다');
      return;
    } finally {
      if (rootNav.mounted && rootNav.canPop()) rootNav.pop();
    }

    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;

    final selectedTO = await DialogHelper.showSheet<TOModel>(
      context,
      isScrollControlled: true,
      builder: (_) => _buildLoadFromExistingSheet(),
    );

    if (selectedTO != null && mounted) {
      _loadDataFromTO(selectedTO);
    }
  }

  void _loadDataFromTO(TOModel to) {
    setState(() {
      _titleController.text = to.title;
      _groupTitleController.text = to.groupTitle ?? '';
      _descriptionController.text = to.description ?? '';
      _hoursBeforeStart = to.hoursBeforeStart ?? 2;
      // 단기/장기 타입 동기화
      _selectedJobType = to.type;
      // 장기(contract) 계약 필드 복원 (날짜는 과거이므로 제외, 구조만 복원)
      if (to.type == 'contract') {
        _contractPeriodType = to.contractPeriodType;
        _selectedWeekdays
          ..clear()
          ..addAll(to.workDays);
        // rangeStart/rangeEnd는 과거값이므로 복사하지 않음 (새 공고에 맞게 직접 입력)
      } else {
        _contractPeriodType = null;
        _selectedWeekdays.clear();
        _selectedDates.clear();
      }
      _workDetails.clear();
      for (final work in to.workDetails) {
        _workDetails.add(WorkDetailInput(
          // 새 공고에 옮긴다 — 서버가 이 id 가 지금 활성인 같은 이름의 업무인지 다시 본다.
          workTypeId: work.workTypeId,
          workType: work.workType,
          workTypeIcon: work.workTypeIcon,
          workTypeColor: work.workTypeColor,
          workTypeBackgroundColor: work.workTypeBackgroundColor,
          wage: work.wage,
          wageType: work.wageType,
          requiredCount: work.requiredCount,
          startTime: work.startTime,
          endTime: work.endTime,
          shiftType: work.shiftType,
          nightAllowanceApplied: work.nightAllowanceApplied,
          nightIncluded: work.nightIncluded,
          breakMinutes: work.breakMinutes,
          baseHourlyWage: work.baseHourlyWage,
          payScheduleType: work.payScheduleType,
          payScheduleDay: work.payScheduleDay,
          payScheduleTime: work.payScheduleTime,
          taxDeductionType: work.taxDeductionType,
          description: work.description,
        ));
      }
    });
    ToastHelper.showSuccess('공고 정보를 불러왔습니다');
  }

  /// 기존 공고 불러오기 — 바텀시트 버전 (DialogHelper.showSheet 전용)
  Widget _buildLoadFromExistingSheet() {
    String searchQuery = '';
    // 아래 안내 원문 — 화면 글(낱말 사이 · '·' 뒤에서만 줄바꿈)과 읽기 이름이 같은 원문을 쓴다.
    const loadNote = '공고 제목·관리용 카드명·공통 안내·근무유형·요일·업무 설정을 불러옵니다. 날짜와 공개 설정은 포함되지 않습니다.';
    return StatefulBuilder(
      builder: (context, setSheetState) {
        final theme = Theme.of(context);
        // MEDIUM-2: searchQuery를 소문자로 보관 → 항목마다 toLowerCase() 호출 1회 절감
        final filteredTOs = searchQuery.isEmpty
            ? _recentTOsForLoad
            : _recentTOsForLoad
                .where((to) => to.title.toLowerCase().contains(searchQuery))
                .toList();

        // 큰 글자(B 320 · 2.0)에서 머리 · 검색 · 아래 안내 띠가 커져 빈 목록이 안내 띠 앞에서 반쯤 잘렸다(DU488 B) —
        //   보통 글자(배율 1.0)는 이전 그대로 화면 높이의 72%, 글자를 키운 만큼 시트도 키워(최대 = 시트가 허용하는 높이) 본문 칸을 먼저 확보한다.
        //   본문(빈 목록 · 목록)은 그 안에서 따로 스크롤하고 아래 안내 띠는 자연 높이 그대로다.
        return SizedBox(
          height: MediaQuery.of(context).size.height *
              (0.72 * MediaQuery.textScalerOf(context).scale(14) / 14).clamp(0.72, 1.0),
          child: Column(
            children: [
              // 시트 헤더
              Padding(
                padding: EdgeInsets.fromLTRB(
                  ResponsiveHelper.spacing(context, 20),
                  ResponsiveHelper.spacing(context, 16),
                  ResponsiveHelper.spacing(context, 8),
                  ResponsiveHelper.spacing(context, 8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.file_copy_outlined,
                        color: theme.primaryColor,
                        size: ResponsiveHelper.iconSize(context, 22)),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Expanded(
                      // [DU488] 큰 글자에서 '불러 / 오기'처럼 음절 사이에서 끊겼다 — 낱말 사이에서만 줄을 바꾼다. 읽기 도구에는 원문.
                      child: Text(TextLayout.keepWords('기존 공고 불러오기'),
                          semanticsLabel: '기존 공고 불러오기',
                          style: ResponsiveHelper.subtitleStyle(context)
                              .copyWith(fontWeight: FontWeight.bold)),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                      iconSize: ResponsiveHelper.iconSize(context, 20),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  ],
                ),
              ),
              // 검색창
              Padding(
                padding: EdgeInsets.fromLTRB(
                  ResponsiveHelper.spacing(context, 16),
                  0,
                  ResponsiveHelper.spacing(context, 16),
                  ResponsiveHelper.spacing(context, 8),
                ),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: '공고 제목 검색...',
                    prefixIcon: Icon(Icons.search,
                        size: ResponsiveHelper.iconSize(context, 20)),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12)),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 16),
                      vertical: ResponsiveHelper.spacing(context, 12),
                    ),
                  ),
                  style: ResponsiveHelper.bodyStyle(context),
                  onChanged: (v) =>
                      setSheetState(() => searchQuery = v.toLowerCase()),
                ),
              ),
              // 목록
              Expanded(
                child: filteredTOs.isEmpty
                    // [DU488] 큰 글자(320 × 2.0)에서 빈 목록이 남은 높이보다 커서 아래로 29px 넘쳤다 — 맞으면 가운데, 모자라면 스크롤.
                    ? Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.inbox_outlined,
                                  size: ResponsiveHelper.iconSize(context, 48),
                                  color: AppColors.grey400),
                              SizedBox(
                                  height: ResponsiveHelper.spacing(context, 12)),
                              Text(
                                searchQuery.isEmpty
                                    ? '등록된 공고가 없습니다'
                                    : '검색 결과가 없습니다',
                                style: ResponsiveHelper.bodyStyle(context,
                                    color: AppColors.grey600),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: EdgeInsets.symmetric(
                            horizontal: ResponsiveHelper.spacing(context, 12)),
                        itemCount: filteredTOs.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1, color: AppColors.divider),
                        itemBuilder: (ctx, index) =>
                            _buildTOListTile(filteredTOs[index], ctx),
                      ),
              ),
              // D: 정확한 안내 텍스트
              Container(
                padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
                color: AppColors.grey100,
                child: Row(
                  children: [
                    Icon(Icons.info_outline,
                        size: ResponsiveHelper.iconSize(context, 16),
                        color: AppColors.grey600),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Expanded(
                      // [DU487] grey600(grey100 위 4.23) → textSecondary(중립 칩 짝 textSecondary/grey100 과 같다 · 기준 4.5 이상).
                      // 가운뎃점 덩어리가 B 폭보다 길어 낱말 안에서 끊겼다('…요 / 일…' · DU488 B) — 낱말 사이와 '·' 뒤에서만 줄을 바꾼다
                      //   (DU349 OCR 안내 · 계약서 미리보기 안내와 같은 꼴 · 문구 그대로 · 읽기 도구에는 원문).
                      child: Text(
                        TextLayout.keepWords(loadNote).replaceAll('·\u2060', '·\u200B'),
                        semanticsLabel: loadNote,
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTOListTile(TOModel to, BuildContext ctx) {
    final isFlexNoRange = to.isFlexType && to.rangeStart == null;
    final displayDate = to.rangeStart ?? to.createdAt;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => Navigator.pop(ctx, to),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(ctx, 4),
            vertical: ResponsiveHelper.spacing(ctx, 12),
          ),
          child: Row(
            children: [
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(ctx, 10),
                  vertical: ResponsiveHelper.spacing(ctx, 6),
                ),
                decoration: BoxDecoration(
                  color: to.isContractType
                      ? AppColors.longTermBg
                      : Theme.of(ctx).primaryColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isFlexNoRange
                      ? '${to.totalSlots}일'
                      : DateFormat('MM/dd').format(displayDate),
                  style: ResponsiveHelper.smallStyle(
                    ctx,
                    color: to.isContractType
                        ? AppColors.longTermDark
                        : Theme.of(ctx).primaryColor,
                  ).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(ctx, 12)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      to.title,
                      style: ResponsiveHelper.bodyStyle(ctx)
                          .copyWith(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(ctx, 2)),
                    Row(
                      children: [
                        // [단기] / [고정] 배지 — 항상 표시
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: ResponsiveHelper.spacing(ctx, 5),
                            vertical: ResponsiveHelper.spacing(ctx, 2),
                          ),
                          decoration: BoxDecoration(
                            color: to.isContractType
                                ? AppColors.longTermBg
                                : Theme.of(ctx)
                                    .primaryColor
                                    .withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            to.isContractType ? '장기' : '단기',
                            style: ResponsiveHelper.tinyStyle(
                              ctx,
                              color: to.isContractType
                                  ? AppColors.longTermDark
                                  : Theme.of(ctx).primaryColor,
                            ).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(ctx, 6)),
                        Icon(Icons.people_outline,
                            size: ResponsiveHelper.iconSize(ctx, 12),
                            color: AppColors.grey500),
                        SizedBox(width: ResponsiveHelper.spacing(ctx, 4)),
                        Text('${to.totalRequired}명',
                            style: ResponsiveHelper.tinyStyle(ctx,
                                color: AppColors.grey600)),
                      ],
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right,
                  color: AppColors.grey400,
                  size: ResponsiveHelper.iconSize(ctx, 20)),
            ],
          ),
        ),
      ),
    );
  }

  // ============================================================
  // 업무 상세 관리
  // ============================================================

  Future<void> _showAddWorkDetailDialog() async {
    if (_selectedBusiness == null) {
      ToastHelper.showWarning('사업장을 먼저 선택해주세요');
      return;
    }
    if (_businessWorkTypes.isEmpty) {
      ToastHelper.showWarning('업무를 먼저 등록해주세요');
      return;
    }

    final result = await WorkDetailDialog.showAddDialog(
      context: context,
      businessWorkTypes: _businessWorkTypes,
      workYears: _selectedDates.map((d) => d.year), // [12-06] 고른 근무일(달력 성분 = KST 날짜)의 연도
    );

    if (result != null && mounted) {
      final isDuplicate = _workDetails.any((w) =>
          w.workType == result.workType &&
          w.startTime == result.startTime &&
          w.endTime == result.endTime);
      if (isDuplicate) {
        ToastHelper.showWarning('동일한 업무·시간대가 이미 추가되어 있습니다');
        return;
      }
      setState(() { _workDetails.add(result); _hasChanges = true; });
    }
  }

  Future<void> _editWorkDetail(int index) async {
    final detail = _workDetails[index];
    if (!detail.isValid) return;

    final tempData = WorkDetailData(
      workType: detail.workType!,
      workTypeIcon: detail.workTypeIcon,
      workTypeColor: detail.workTypeColor,
      workTypeBackgroundColor: detail.workTypeBackgroundColor ?? '#E3F2FD',
      wage: detail.wage!,
      wageType: detail.wageType,
      requiredCount: detail.requiredCount!,
      startTime: detail.startTime!,
      endTime: detail.endTime!,
      shiftType: detail.shiftType,
      nightAllowanceApplied: detail.nightAllowanceApplied,
      nightIncluded: detail.nightIncluded,
      breakMinutes: detail.breakMinutes,
      baseHourlyWage: detail.baseHourlyWage,
      payScheduleType: detail.payScheduleType,
      payScheduleDay: detail.payScheduleDay,
      payScheduleTime: detail.payScheduleTime,
      taxDeductionType: detail.taxDeductionType,
      description: detail.description,
    );

    final result = await WorkDetailDialog.showEditDialog(
      context: context,
      work: tempData,
      businessWorkTypes: _businessWorkTypes,
      workYears: _selectedDates.map((d) => d.year),
    );

    if (result != null && mounted) {
      setState(() {
        _workDetails[index] = WorkDetailInput(
          // [D7] 수정은 업무 정체성을 바꾸지 않는다 — 고른 업무유형 id 를 그대로 둔다.
          workTypeId: detail.workTypeId,
          workType: result['workType'] ?? detail.workType,
          workTypeIcon: result['workTypeIcon'] ?? detail.workTypeIcon,
          workTypeColor: result['workTypeColor'] ?? detail.workTypeColor,
          workTypeBackgroundColor:
              result['workTypeBackgroundColor'] ?? detail.workTypeBackgroundColor,
          wage: result['wage'],
          wageType: result['wageType'],
          requiredCount: result['requiredCount'],
          startTime: result['startTime'],
          endTime: result['endTime'],
          shiftType: result['shiftType'],
          nightAllowanceApplied: result['nightAllowanceApplied'] ?? true,
          nightIncluded: result['nightIncluded'] ?? false,
          breakMinutes: result['breakMinutes'] ?? 0,
          baseHourlyWage: result['baseHourlyWage'],
          payScheduleType: result['payScheduleType'],
          payScheduleDay: result['payScheduleDay'],
          payScheduleTime: result['payScheduleTime'],
          taxDeductionType: result['taxDeductionType'] ?? detail.taxDeductionType,
          description: result['description'],
        );
        _hasChanges = true;
      });
    }
  }

  void _removeWorkDetail(int index) {
    setState(() {
      _workDetails.removeAt(index);
      _hasChanges = true;
    });
  }
}
