part of 'create_to_screen.dart';

// 공고 등록 — 사전조건 화면 · 사업장/유형 · 제목/그룹 · 근무 유형 칩 · 날짜 선택 섹션
extension _CreateTOSections on _AdminCreateTOScreenState {
  /// 공고 등록 사전조건 체크 화면 — 3가지를 한 번에 보여줌
  // [SCAFFOLD_MIGRATION] Scaffold → AppPageScaffold (prerequisite state)
  /// 남은 개수는 **Home 이 센 것**을 그대로 쓴다.
  ///
  ///   여기서 다시 세면 두 화면이 다른 숫자를 말한다(실제로 4 vs 5 였다).
  ///   Home 이 아직 계산하지 않았으면 숫자를 지어내지 않는다.
  String _pendingSetupSentence() {
    // [Q26 · 12-05] 다른 축은 끝났고 선택 사업장의 근태·급여 기준 확인만 남았다 — Home 집계(다른 사업장 기준)로 말하지 않는다.
    if (!_policyConfirmed &&
        _businessApproved && _workTypesReady && _contractTemplatesReady && _hasLicense && _hasSeal) {
      return '이 사업장의 근태·급여 처리 기준 확인이 필요해요.\n사업장 설정에서 기준을 확인하면 공고를 등록할 수 있어요.';
    }
    final snap = FirstPostingReadinessStore.current.value;
    // 다시 세는 동안에도 아는 값으로 말한다(공용 판단 `displayValue`).
    final r = snap.displayValue;
    if (r == null || r.allReady) {
      return '준비 상태를 확인한 뒤 공고를 등록할 수 있습니다.';
    }
    final remaining = FirstPostingReadiness.totalTasks - r.completedCount;
    return '아직 $remaining가지 준비가 남아 있습니다.\n준비를 마치면 공고를 등록할 수 있어요.';
  }

  Widget _buildPrerequisiteScreen() {
    if (_businessLoadFailed) {
      return AppPageScaffold(
        title: '공고 등록',
        actions: [_buildNotificationAction()],
        body: AppEmptyState(
          key: const ValueKey('create-to-business-load-failed'),
          icon: Icons.error_outline,
          title: '사업장 정보를 불러오지 못했어요',
          subtitle: '잠시 뒤 다시 시도해 주세요.',
          action: TextButton(
            onPressed: () {
              setState(() => _businessLoadFailed = false);
              _loadMyBusinesses();
            },
            child: const Text('다시 시도'),
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    return AppPageScaffold(
      title: '공고 등록',
      actions: [_buildNotificationAction()],
      body: SingleChildScrollView(
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 20)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 준비 항목을 여기서 **다시 나열하지 않는다.**
            //
            //   예전에는 이 화면이 큰 카드 5개로 Home 과 똑같은 체크리스트를
            //   한 번 더 소유했다. 그래서 같은 사업장을 두고 Home 은 "4가지 중
            //   1개 완료", 이 화면은 "5가지" 라고 말했고, 서버의 기술 축
            //   (사업자등록증)이 사용자 task 로 한 번 더 노출됐다.
            //
            //   Home 이 setup owner 다(P4.2C). 여기는 **gate + 돌아갈 길**만
            //   맡는다. 무엇이 남았는지는 Home 한 곳에서만 센다.
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 18)),
              decoration: BoxDecoration(
                color: theme.primaryColor.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(16),
                border:
                    Border.all(color: theme.primaryColor.withValues(alpha: 0.18)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.checklist_rounded,
                          color: theme.primaryColor,
                          size: ResponsiveHelper.iconSize(context, 24)),
                      SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                      Expanded(
                        child: Text('공고 등록 준비가 필요해요',
                            style: ResponsiveHelper.subtitleStyle(context)
                                .copyWith(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  Text(
                    _pendingSetupSentence(),
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.grey600),
                  ),
                ],
              ),
            ),

            SizedBox(height: ResponsiveHelper.spacing(context, 16)),

            // 복구 목적지는 Home 하나다 — 새 navigation 대상을 만들지 않는다.
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).maybePop();
                  AdminTabSwitcher.instance
                      .switchToTab(AdminTabSwitcher.homeTab);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primaryColor,
                  foregroundColor: AppColors.textOnDark,
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 14)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('준비 단계 보기',
                    style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),

            SizedBox(height: ResponsiveHelper.spacing(context, 32)),

            // 다시 확인 + 공고 등록하기 버튼
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    // [APPROVAL-RECOVERY] 미승인 사업장이 있으면 서버 재판정까지 수행.
                    //   복구 진입점은 이 버튼 하나로만 둔다 — 같은 기능을
                    //   여러 버튼에 중복 구현하지 않는다.
                    onPressed: _isRecheckingApproval ? null : _onRecheckPressed,
                    icon: _isRecheckingApproval
                        ? SizedBox(
                            width: ResponsiveHelper.iconSize(context, 18),
                            height: ResponsiveHelper.iconSize(context, 18),
                            child: const CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                    label: const Text('다시 확인'),
                    style: OutlinedButton.styleFrom(
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 14)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    onPressed: _allPrerequisitesMet
                        ? () => setState(() => _formUnlocked = true)
                        : null,
                    icon: const Icon(Icons.edit_note),
                    label: const Text('공고 등록하기'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.primaryColor,
                      foregroundColor: AppColors.textOnDark,
                      disabledBackgroundColor: AppColors.grey300,
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 14)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 사업장 + 근무 유형 통합 카드 (카드 2개 → 1개)
  Widget _buildBusinessAndTypeSection() {
    return TOSectionContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 사업장 선택
          AppSelectField<BusinessModel>(
            value: _selectedBusiness,
            hintText: '사업장을 선택하세요',
            sheetTitle: '사업장 선택',
            items: _myBusinesses,
            labelOf: (b) => b.name,
            prefixIcon: Icons.business,
            // 긴 사업장 이름이 B(320 · 2.0)에서 'QA 평택 제2…' 로 잘렸다(DU600b TA att bz full=false) —
            //   이 칸만 낱말 단위로 두 줄까지 보인다(그래도 남으면 끝 말줄임 · 전체 이름은 선택 목록 · 읽는 이름 원문). 공용 기본값 그대로 · O002 와 같은 opt-in.
            wrapLabel: true,
            onChanged: (value) {
              if (value != null) {
                setState(() {
                  _selectedBusiness = value;
                  _workDetails.clear();
                  _hasChanges = true;
                });
                _loadWorkTypes();
              }
            },
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          const Divider(height: 1, thickness: 0.5),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          // 근무 유형
          Text('근무 유형',
              style: ResponsiveHelper.subtitleStyle(context)
                  .copyWith(fontWeight: FontWeight.bold)),
          SizedBox(height: ResponsiveHelper.spacing(context, 10)),
          Row(
            children: [
              Expanded(
                child: _buildJobTypeChip(
                    label: '단기 근무', value: TOType.flex, icon: Icons.today),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 10)),
              Expanded(
                child: _buildJobTypeChip(
                    label: '장기 근무', value: TOType.contract, icon: Icons.event_note),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 공고 제목 + 카드 제목 통합 카드 (카드 2개 → 1개)
  Widget _buildTitleAndGroupSection() {
    final theme = Theme.of(context);
    return TOSectionContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 공고 제목
          Text(
            '공고 제목',
            style: ResponsiveHelper.subtitleStyle(context).copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          TextFormField(
            controller: _titleController,
            style: ResponsiveHelper.bodyStyle(context),
            decoration: InputDecoration(
              hintText: '예: 분류작업, 피킹업무',
              hintStyle: ResponsiveHelper.smallStyle(
                context,
                color: AppColors.textTertiary, // [DU319] grey400 1.88 → textTertiary
              ),
              prefixIcon: Icon(
                Icons.title,
                color: theme.primaryColor,
                size: ResponsiveHelper.iconSize(context, 24),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: AppColors.grey300),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: AppColors.grey300),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.primaryColor, width: 2),
              ),
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return '공고 제목을 입력해주세요';
              }
              if (value.trim().length < 2) {
                return '제목은 최소 2자 이상이어야 합니다';
              }
              if (value.trim().length > 100) {
                return '제목은 100자 이내여야 합니다';
              }
              return null;
            },
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          const Divider(height: 1, thickness: 0.5),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          // 카드 제목 (선택)
          Text(
            '공고 카드 제목 (선택)',
            style: ResponsiveHelper.subtitleStyle(context).copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          // [DU319] 360·1.0 에서 '공 / 고 제목' 으로 끊겼다 — 낱말 단위 · grey500(2.68) → textTertiary(5.25)
          Text(
            TextLayout.keepWords('관리자 화면에서 표시할 카드 제목입니다. 비워두면 공고 제목이 사용됩니다.'),
            semanticsLabel: '관리자 화면에서 표시할 카드 제목입니다. 비워두면 공고 제목이 사용됩니다.',
            style: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 10)),
          TextFormField(
            controller: _groupTitleController,
            style: ResponsiveHelper.bodyStyle(context),
            decoration: InputDecoration(
              hintText: '예: 5월 분류작업 묶음',
              hintStyle: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary), // [DU319] grey400 → textTertiary
              prefixIcon: Icon(
                Icons.label_outline,
                color: theme.primaryColor,
                size: ResponsiveHelper.iconSize(context, 24),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: AppColors.grey300),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: AppColors.grey300),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.primaryColor, width: 2),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 근무 유형 선택 칩 (단기/고정)
  Widget _buildJobTypeChip({
    required String label,
    required String value,
    required IconData icon,
  }) {
    final isSelected = _selectedJobType == value;
    return GestureDetector(
      onTap: () async => _onJobTypeChanged(value),
      child: Container(
        // 수직 패딩 16→10: 칩 높이 축소
        padding:
            EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 10)),
        decoration: BoxDecoration(
          color: isSelected ? Theme.of(context).primaryColor : AppColors.grey100,
          borderRadius: BorderRadius.circular(12),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: Theme.of(context).primaryColor.withValues(alpha: 0.3),
                    blurRadius: 8,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon,
                color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                size: ResponsiveHelper.iconSize(context, 20)),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Flexible(
              child: Text(label,
                  style: ResponsiveHelper.subtitleStyle(context).copyWith(
                    color: isSelected ? AppColors.textOnDark : AppColors.grey700,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDateSelector() {
    return TODateSelector(
      isLongTerm: _selectedJobType == TOType.contract,
      selectedDates: _selectedDates,
      onDateToggle: _onDateToggle,
      onClearAll: _clearAllDates,
      rangeStart: _rangeStart,
      rangeEnd: _rangeEnd,
      selectedWeekdays: _selectedWeekdays,
      onRangeStartChanged: (date) => setState(() { _rangeStart = date.year == 0 ? null : date; _hasChanges = true; }),
      onRangeEndChanged: (date) => setState(() { _rangeEnd = date; _hasChanges = true; }),
      onWeekdayToggle: _onWeekdayToggle,
      contractPeriodType: _contractPeriodType,
      onContractPeriodTypeChanged: (type) => setState(() {
        _contractPeriodType = type;
        _hasChanges = true;
        if (type != 'custom') _rangeEnd = null;
        // 계약 타입 변경 시 근무 시작 가능기간 초기화
        _workStartAvailableFrom = null;
        _workStartAvailableUntil = null;
      }),
      workStartAvailableFrom: _workStartAvailableFrom,
      workStartAvailableUntil: _workStartAvailableUntil,
      onWorkStartAvailableFromChanged: (date) => setState(() {
        _workStartAvailableFrom = date;
        _hasChanges = true;
      }),
      onWorkStartAvailableUntilChanged: (date) => setState(() {
        _workStartAvailableUntil = date;
        _hasChanges = true;
      }),
    );
  }
}
