part of 'admin_to_group_card.dart';

// 공고 그룹 카드 — ⋮ 메뉴(단일·달력) · 초대 · 보낸 초대 · 수정/마감/재오픈/삭제/다시 모집 행동.
extension _GroupCardMenu on _TOGroupCardState {
  // ═══════════════════════════════════════════════════════════════
  // 메뉴 관련 (기존 유지)
  // ═══════════════════════════════════════════════════════════════

  /// 단일 TO 메뉴
  Widget _buildSingleTOMenu(BuildContext context) {
    return IconButton(
      icon: Icon(
        Icons.more_vert,
        size: ResponsiveHelper.iconSize(context, 20),
        color: AppColors.grey600,
      ),
      padding: EdgeInsets.zero,
      tooltip: '메뉴',
      onPressed: () => _showSingleTOMenuSheet(context),
    );
  }

  void _showSingleTOMenuSheet(BuildContext context) {
    if (widget.displayMode == TOCardDisplayMode.calendar) {
      _showCalendarMenuSheet(context);
      return;
    }
    final isContract = widget.groupItem.masterTO.isContractType;
    final isClosed = widget.groupItem.isClosed;
    final isManualClosed = widget.groupItem.isManualClosed;
    final isFull = widget.groupItem.isFull; // [4I.1A] FULL guard용
    final up = context.read<UserProvider>();
    // [POSTING-V2-02G.1] 대상 사업장 기준 — 서버 guard와 같은 단위.
    // [R6 J20·J25] 대상 공고의 사업장으로 네 상태 판정 — 구독 오류·사장 목록 밖 = 열지 않음(서버가 최종).
    final canDelete = AdminPermissions.fromUserProvider(up).check(Perm.manageTo, widget.groupItem.businessId) == PermissionCheck.allowed;
    // [POSTING-V2-01C.2] 삭제는 미공개(DRAFT) 공고 정리 수단으로만 남긴다.
    // 공개된 공고는 수정 / 종료 / 재오픈 / 다시 모집 lifecycle로 운영하고 기록을 남긴다.
    // 서버(callableDeleteTO/Slots)는 relation-zero면 어떤 status든 허용하지만,
    // 클라이언트는 의도적으로 더 좁게 노출한다 — ACTIVE에 지원자가 없다고 해서
    // 삭제를 권할 이유가 없고, 잘못 낸 공고의 정상 해결책은 수정 또는 종료다.
    // 최종 가능 여부는 서버가 판정한다 (DRAFT에도 초대가 붙어 있을 수 있다).
    final isDraft = widget.groupItem.masterTO.status == TOStatus.draft;
    // TO-02: 쓰기 작업 항목은 canManageTo 권한 있을 때만 표시
    final canManageTo = canDelete;
    // WHITELIST / FAIL-CLOSED:
    // 알려진 정상 모집 종료 상태만 명시 허용. 알 수 없는 미래 closedReason은 기본 비표시.
    final repostReasonCode = widget.groupItem.closedReasonCode;
    final canRepost = canManageTo &&
        isClosed &&
        (isManualClosed ||
            isFull ||
            repostReasonCode == 'POSTING_EXPIRED' ||
            repostReasonCode == 'TIME_EXPIRED' ||
            repostReasonCode == 'ALL_SLOTS_EXPIRED' ||
            repostReasonCode == 'ALL_WORKDETAILS_CLOSED' ||
            repostReasonCode == 'ALL_CHILDREN_CLOSED');
    AppMenuSheet.show(
      context: context,
      itemGroups: [
        // 공고 상세보기 (contract 전용)
        if (isContract)
          [
            AppMenuSheetItem(
              icon: Icons.visibility,
              label: '지원자 화면 미리보기',
              color: AppColors.info,
              onTap: () => _handleSingleTOMenuAction(context, 'preview'),
            ),
          ],
        // 수정 (canManageTo) — [4H.0B-CLOSED-01] isClosed 시 Edit 숨김 (재오픈 후 수정)
        if (canManageTo && !isClosed)
          [
            AppMenuSheetItem(
              icon: isContract ? Icons.edit : Icons.edit_calendar,
              label: isContract ? '수정' : '일괄수정',
              color: AppColors.warning,
              onTap: () => _handleSingleTOMenuAction(context, isContract ? 'edit' : 'batchEdit'),
            ),
          ],
        // [4I.1] 마감 / 재오픈 — lifecycle semantics 기반 정확한 분기
        // CONTRACT
        //   !isClosed → 공고 종료
        //   isManualClosed=true → 공고 재오픈 (callableUpdateTO)
        //   TIME_EXPIRED/POSTING_EXPIRED → 재오픈 HIDE (badge로 상태 전달)
        // FLEX
        //   !isClosed → 일괄 종료
        //   isManualClosed=true(TO level) → 공고 재오픈 (callableUpdateTO)
        //   !isManualClosed && hasReopenableManualSlots → 종료한 날짜 재오픈 (callableReopenSlots)
        //   FULL / TIME_EXPIRED / eligible slots 없음 → HIDE
        if (canManageTo) ...[
          if (isContract) ...[
            // [12-06 감사3 #5] 미공개(DRAFT)는 서버 종료 대상(ACTIVE/FULL/SCHEDULED)이 아니다 — 삭제만 보인다.
            if (!isClosed && !isDraft)
              [
                AppMenuSheetItem(
                  icon: Icons.lock_outline,
                  label: '공고 종료',
                  color: AppColors.warning,
                  onTap: () => _handleSingleTOMenuAction(context, 'close'),
                ),
              ],
            if (isClosed && isManualClosed)
              [
                AppMenuSheetItem(
                  icon: Icons.lock_open,
                  label: '공고 재오픈',
                  color: AppColors.success,
                  onTap: () => _handleSingleTOMenuAction(context, 'reopen'),
                ),
              ],
            // CONTRACT TIME_EXPIRED / POSTING_EXPIRED: 재오픈 HIDE (다시 모집하기 사용)
          ] else ...[
            // FLEX
            if (!isClosed)
              [
                AppMenuSheetItem(
                  icon: Icons.lock_outline,
                  label: '일괄 종료',
                  color: AppColors.warning,
                  onTap: () => _handleSingleTOMenuAction(context, 'batchClose'),
                ),
              ],
            if (isClosed && isManualClosed)
              [
                AppMenuSheetItem(
                  icon: Icons.lock_open,
                  label: '공고 재오픈',
                  color: AppColors.success,
                  onTap: () => _handleSingleTOMenuAction(context, 'reopen'),
                ),
              ],
            // FLEX: slot 수동 종료된 eligible date 존재 시에만 표시
            // [4I.1A] FULL guard 추가 — FULL 상태에서는 서버가 차단하므로 메뉴도 숨김
            // [INVITE-CAPACITY] 슬롯 공고의 FULL 은 "열린 날짜가 다 찼다"라 수동 마감한
            //   미충원 날짜 재오픈을 막지 않는다(서버 callableReopenSlots 와 같은 규칙).
            //   이 메뉴 자체가 FLEX 전용이다.
            if (isClosed && !isManualClosed &&
                widget.groupItem.hasReopenableManualSlots)
              [
                AppMenuSheetItem(
                  icon: Icons.lock_open,
                  label: '종료한 날짜 재오픈',
                  color: AppColors.success,
                  onTap: () => _handleSingleTOMenuAction(context, 'batchReopen'),
                ),
              ],
            // FULL / TIME_EXPIRED / eligible 없음: 재오픈 HIDE
            // [F295-CLOSE-01 · impl_41] 종료한 날짜의 남은 정리 재진입 — '나중에'를 고른 뒤나 화면을 떠난 뒤에도
            //   여기서 같은 정리를 다시 보낸다(cleanupOnly · 종료 기록은 그대로). 고를 날짜가 없으면 선택 창이 빈 상태를 말한다.
            [
              AppMenuSheetItem(
                icon: Icons.cleaning_services_outlined,
                label: '종료한 날짜 다시 정리',
                color: AppColors.grey600,
                onTap: () => _handleSingleTOMenuAction(context, 'batchCleanup'),
              ),
            ],
          ],
        ],
        // 다시 모집하기 — WHITELIST/FAIL-CLOSED (canRepost 조건 참조)
        if (canRepost)
          [
            AppMenuSheetItem(
              icon: Icons.replay,
              label: '다시 모집하기',
              color: AppColors.info,
              onTap: () => _handleSingleTOMenuAction(context, 'repost'),
            ),
          ],
        if (canManageTo)
          [
            AppMenuSheetItem(
              icon: Icons.drive_file_rename_outline,
              label: '관리용 카드명 변경',
              color: AppColors.purple,
              onTap: () => _handleSingleTOMenuAction(context, 'renameCard'),
            ),
          ],
        // 업무별 마감·재오픈·긴급모집 종료(WorkDetailManagementDialog)의 진입은 캘린더 모드 메뉴뿐이었다.
        //   그 메뉴를 쓰던 캘린더 뷰(WorkforceCalendarView → TOItemCard)가 f27721d(09-06)에서 지워진 뒤로 앱 어디서도 열리지
        //   않았다(유일 생성처 workforce_list_view 는 기본 list 모드). 같은 항목 · 같은 권한(canManageTo)을 여기 둔다.
        //   대상이 **한 날짜(슬롯 1개)로 정해질 때만** 보인다 — 여러 날짜 공고는 날짜를 고르는 단계가 없어 열지 않는다(남은 일).
        if (canManageTo && _listModeWorkDetailTarget() != null)
          [
            AppMenuSheetItem(
              icon: Icons.assignment_turned_in,
              label: '업무별 마감',
              color: Theme.of(context).primaryColor,
              onTap: () => _handleSingleTOMenuAction(context, 'manageWorkDetails'),
            ),
          ],
        // 근로자 초대 / 보낸 초대 관리 (canManageTo)
        // FULL/CLOSED에서는 초대 진입을 내린다 — 서버 거절에
        //   UX를 의존하지 않는다. `보낸 초대 관리`는 남긴다(이미 보낸 것의 결과다).
        if (canManageTo)
          [
            if (_canInviteNow())
              AppMenuSheetItem(
                icon: Icons.person_add_outlined,
                label: '근무 초대',
                color: AppColors.success,
                onTap: () => _showInviteWorkerDialog(context),
              ),
            AppMenuSheetItem(
              icon: Icons.mail_outline,
              label: '보낸 초대 관리',
              color: AppColors.info,
              onTap: () => _showSentInvitesSheet(context),
            ),
          ],
        // [POSTING-V2-01C.2] 삭제 — 미공개(DRAFT) 공고에서만 노출
        // 공개 이후(SCHEDULED/ACTIVE/FULL/CLOSED/EXPIRED)에는 메뉴 자체가 없다.
        if (canDelete && isDraft)
          [
            AppMenuSheetItem(
              icon: Icons.delete,
              label: isContract ? '미공개 공고 삭제' : '날짜 일괄삭제',
              color: AppColors.error,
              isDanger: true,
              onTap: () => _handleSingleTOMenuAction(context, isContract ? 'delete' : 'batchDelete'),
            ),
          ],
      ],
    );
  }

  /// 캘린더 모드 메뉴
  void _showCalendarMenuSheet(BuildContext context) {
    final theme = Theme.of(context);
    final isContract = widget.groupItem.masterTO.isContractType;
    final isClosed = widget.groupItem.isClosed;
    final isManualClosed = widget.groupItem.isManualClosed;
    final up = context.read<UserProvider>();
    // [POSTING-V2-02G.1] 대상 사업장 기준 — 서버 guard와 같은 단위.
    // [R6 J20·J25] 대상 공고의 사업장으로 네 상태 판정 — 구독 오류·사장 목록 밖 = 열지 않음(서버가 최종).
    final canDelete = AdminPermissions.fromUserProvider(up).check(Perm.manageTo, widget.groupItem.businessId) == PermissionCheck.allowed;
    // TO-02: 쓰기 작업 항목은 canManageTo 권한 있을 때만 표시
    final canManageTo = canDelete;

    if (isContract) {
      AppMenuSheet.show(
        context: context,
        itemGroups: [
          [
            AppMenuSheetItem(
              icon: Icons.visibility,
              label: '지원자 화면 미리보기',
              color: AppColors.info,
              onTap: () => _handleSingleTOMenuAction(context, 'preview'),
            ),
          ],
          // [4H.0B-CLOSED-02] 캘린더 뷰 contract TO — isClosed 시 수정 숨김 (재오픈 후 수정)
          if (canManageTo && !isClosed)
            [
              AppMenuSheetItem(
                icon: Icons.edit,
                label: '수정',
                color: AppColors.warning,
                onTap: () => _handleSingleTOMenuAction(context, 'edit'),
              ),
            ],
          // UI-02: 시간만료(isClosed=true, isManualClosed=false) 시 빈 그룹 제외
          if (canManageTo && ((isClosed && isManualClosed) || !isClosed))
            [
              if (isClosed && isManualClosed)
                AppMenuSheetItem(
                  icon: Icons.lock_open,
                  label: '재오픈',
                  color: AppColors.success,
                  onTap: () => _handleSingleTOMenuAction(context, 'reopen'),
                )
              else if (!isClosed)
                AppMenuSheetItem(
                  icon: Icons.lock_outline,
                  label: '공고 종료',
                  color: AppColors.warning,
                  onTap: () => _handleSingleTOMenuAction(context, 'close'),
                ),
            ],
          // FULL/CLOSED에서는 초대 진입을 내린다.
          if (canManageTo)
            [
              if (_canInviteNow())
                AppMenuSheetItem(
                  icon: Icons.person_add_outlined,
                  label: '근무 초대',
                  color: AppColors.success,
                  onTap: () => _showInviteWorkerDialog(context),
                ),
              AppMenuSheetItem(
                icon: Icons.mail_outline,
                label: '보낸 초대 관리',
                color: AppColors.info,
                onTap: () => _showSentInvitesSheet(context),
              ),
            ],
          if (canDelete)
            [
              AppMenuSheetItem(
                icon: Icons.delete,
                label: '삭제',
                color: AppColors.error,
                isDanger: true,
                onTap: () => _handleSingleTOMenuAction(context, 'delete'),
              ),
            ],
        ],
      );
    } else {
      // 단기 슬롯: calendarSlot 기준
      AppMenuSheet.show(
        context: context,
        itemGroups: [
          [
            AppMenuSheetItem(
              icon: Icons.visibility,
              label: '지원자 화면 미리보기',
              color: AppColors.info,
              onTap: () => _handleSingleTOMenuAction(context, 'preview'),
            ),
          ],
          if (canManageTo)
            [
              AppMenuSheetItem(
                icon: Icons.edit,
                label: '수정',
                color: AppColors.warning,
                onTap: () => _handleSingleTOMenuAction(context, 'edit'),
              ),
              if (canDelete)
                AppMenuSheetItem(
                  icon: Icons.delete,
                  label: '삭제',
                  color: AppColors.error,
                  isDanger: true,
                  onTap: () => _handleSingleTOMenuAction(context, 'delete'),
                ),
            ],
          // FULL/CLOSED에서는 초대 진입을 내린다.
          if (canManageTo)
            [
              if (_canInviteNow())
                AppMenuSheetItem(
                  icon: Icons.person_add_outlined,
                  label: '근무 초대',
                  color: AppColors.success,
                  onTap: () => _showInviteWorkerDialog(context),
                ),
              AppMenuSheetItem(
                icon: Icons.mail_outline,
                label: '보낸 초대 관리',
                color: AppColors.info,
                onTap: () => _showSentInvitesSheet(context),
              ),
            ],
          if (canManageTo)
            [
              AppMenuSheetItem(
                icon: Icons.assignment_turned_in,
                label: '업무별 마감',
                color: theme.primaryColor,
                onTap: () => _handleSingleTOMenuAction(context, 'manageWorkDetails'),
              ),
            ],
        ],
      );
    }
  }

  /// 인력 초대 다이얼로그 (일반 모드 — TO 카드 메뉴 진입)
  /// [POSTING-V2-02B.2] 초대 성공 시 이 카드만 갱신한다.
  ///
  /// 초대는 slot.pendingCount / workDetailCounts.pendingCount / TO.totalPending을
  /// 올리므로 카드의 '대기' 수치가 바뀐다. InviteWorkerDialog는 이미 성공 시
  /// `Navigator.pop(context, true)`를 반환하는데 그동안 호출부가 무시하고 있었다.
  ///
  /// Home에는 알리지 않는다 — Home 인력 현황은 confirmed 기준이고
  /// 지원 검토 건수는 PENDING 기준이라 초대(INVITED)로 바뀌지 않는다.
  /// [R7-P1-CORR] 같은 공고의 초대 다이얼로그는 하나만 뜬다.
  Future<void> _showInviteWorkerDialog(BuildContext context) =>
      ActionGuard.runVoid(
        ActionGuard.keyOf('inviteWorker', [widget.groupItem.masterTO.id]),
        () => _showInviteWorkerDialogInner(context),
      );

  Future<void> _showInviteWorkerDialogInner(BuildContext context) async {
    final masterTO = widget.groupItem.masterTO;
    final invited = await showDialog<InviteDialogResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => InviteWorkerDialog(
        groupItem: widget.groupItem,
        businessId: masterTO.businessId,
        businessName: widget.groupItem.businessName,
      ),
    );
    if (!mounted) return;
    // [E1-AMBIGUOUS-INVITE] 불명확하게 닫혔으면 대상 지원서를 다시 읽어
    //   저장이 확인된 경우에만 카드를 갱신한다. 이 카드에는 목록이 없으므로
    //   reload 는 곧 onChanged 다 — 확인되지 않으면 부르지 않는다.
    final resolved = await InviteSaveVerifier.resolve(
        inviteDialogOutcome(invited),
        businessId: masterTO.businessId);
    if (!mounted) return;
    InviteSaveVerifier.announceClose(resolved.check);
    if (resolved.outcome.propagate) widget.onChanged();
  }

  /// 보낸 초대 관리 바텀시트 — INVITED 상태 지원서 목록 + 취소 버튼
  Future<void> _showSentInvitesSheet(BuildContext context) =>
      ActionGuard.runVoid(
        ActionGuard.keyOf('sentInvites', [widget.groupItem.masterTO.id]),
        () => _showSentInvitesSheetInner(context),
      );

  Future<void> _showSentInvitesSheetInner(BuildContext context) async {
    final toId = widget.groupItem.masterTO.id;
    final businessId = widget.groupItem.masterTO.businessId;
    if (toId.isEmpty || businessId.isEmpty) return;

    await DialogHelper.showSheet<void>(
      context,
      isScrollControlled: true,
      builder: (ctx) => _SentInvitesSheet(toId: toId, businessId: businessId),
    );
  }

  /// 단일 TO 메뉴 액션
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_handleSingleTOMenuActionLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _handleSingleTOMenuAction(
      BuildContext context, String value) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('adminToGroupCard.menuAction', this), () => _handleSingleTOMenuActionLocked(context, value));

  Future<void> _handleSingleTOMenuActionLocked(
      BuildContext context, String value) async {
    final masterTO = widget.groupItem.masterTO;

    switch (value) {
      case 'preview':
        if (widget.calendarSlot != null) {
          // 캘린더 단기 슬롯: 슬롯 기준 미리보기
          final calSlot = widget.calendarSlot!;
          final workDetails = _getSingleTOWorkDetails();
          if (workDetails.isEmpty && calSlot.needsWorkDetailLoad) {
            // 이 mounted 체크는 첫 await 이전이라 비동기 갭 보호 효과 없음 — 실질 보호는 1077/1081/1083행
            if (!mounted) return;
            final rootNav = Navigator.of(context, rootNavigator: true);
            showDialog(context: this.context, barrierDismissible: false,
                builder: (_) => const Center(child: LoadingWidget()));
            try {
              final result = await widget.firestoreService.loadTOWorkDetails(
                calSlot.to, slotId: calSlot.slot?.id, slotWorkDetails: calSlot.slot?.workDetails,
              );
              calSlot.setWorkDetails(
                result['workDetails'] as List<WorkDetailData>,
                result['workStats'] as Map<String, Map<String, int>>,
                // [POSTING-V2-01B] 통계 실패를 0으로 확정하지 않는다
                statsFailed: result['statsFailed'] == true,
              );
            } catch (e) {
              if (mounted) ToastHelper.showError('데이터를 불러오는데 실패했습니다.');
              return;
            } finally {
              if (rootNav.mounted && rootNav.canPop()) rootNav.pop();
            }
          }
          if (!mounted) return;
          final resolvedStats = calSlot.resolveStats();
          Navigator.push(this.context, MaterialPageRoute(
            builder: (_) => JobPostingScreen(
              to: calSlot.to,
              // [R7-4 C4] 슬롯 업무 정의가 비면 master 로 떨어지지만,
              //   그때 넘기는 stats 는 **슬롯의 것**이다. 두 identity 원천을
              //   짝지으면 조회가 빗나가고, 빗나간 자리는 0 으로 접혀
              //   `잔여 N명`이 된다. 정의가 master 면 슬롯 stats 는 붙이지 않는다.
              workDetails: calSlot.workDetails.isNotEmpty
                  ? calSlot.workDetails
                  : masterTO.workDetails,
              mode: TODetailMode.adminPreview,
              slotDate: calSlot.slot?.date,
              slotTotalRequired: resolvedStats.required,
              slotConfirmedCount: resolvedStats.confirmed,
              slotPendingCount: resolvedStats.pending,
              workDetailStats: calSlot.workDetails.isNotEmpty
                  ? calSlot.workDetailStats
                  : null,
            ),
          ));
        } else {
          // contract TO: workDetails는 masterTO 문서에 직접 포함됨
          Navigator.push(
            this.context,
            MaterialPageRoute(
              builder: (_) => JobPostingScreen(
                to: masterTO,
                workDetails: masterTO.workDetails,
                mode: TODetailMode.adminPreview,
                slotTotalRequired: masterTO.totalRequired,
                slotConfirmedCount: masterTO.totalConfirmed,
                slotPendingCount: masterTO.totalPending,
                workDetailStats: widget.groupItem.workDetailStats,
              ),
            ),
          );
        }
        break;

      case 'edit':
        if (widget.calendarSlot != null) {
          // [4H.0C-CLOSED-03] 슬롯 레벨 마감 체크 — TO 레벨 가드는 1301줄에서 처리됨
          if (widget.calendarSlot!.slot?.isClosed == true) {
            ToastHelper.showError('종료된 날짜는 수정할 수 없습니다. 먼저 재오픈해주세요.');
            return;
          }
          // 캘린더 단기 슬롯: 슬롯 단위 수정
          await NavigationHelper.push<bool>(
            context,
            useRootNavigator: true,
            destination: AdminEditTOScreen(to: masterTO, slot: widget.calendarSlot!.slot),
            onReturn: (result) {
              if (result == true && mounted) {
                widget.firestoreService.clearCache(toId: masterTO.id);
                // [R8-P4.1] 슬롯 하나 수정도 영향 범위는 이 공고다 — 일괄수정과 같은 경로.
                _notifyTOChanged(masterTO.id);
              }
            },
          );
        } else {
          await NavigationHelper.push<bool>(
            context,
            useRootNavigator: true,
            destination: AdminEditTOScreen(to: masterTO),
            onReturn: (result) {
              if (result == true && mounted) {
                widget.firestoreService.clearCache();
                widget.onChanged();
              }
            },
          );
        }
        break;

      case 'batchEdit':
        final editSelection = await SlotBatchSelectDialog.show(
          context: context,
          to: masterTO,
          firestoreService: widget.firestoreService,
          seedSlots: _seedSlots(),
          title: '일괄수정 날짜 선택',
          confirmLabel: '수정',
          openOnly: true, // [4H.0C-CLOSED-02] 마감된 슬롯 선택 방지
        );
        if (editSelection == null || editSelection.isEmpty || !mounted) return;
        final editSlots = editSelection.slots;
        await NavigationHelper.push<bool>(
          this.context,
          useRootNavigator: true,
          destination: AdminEditTOScreen(to: masterTO, batchSlots: editSlots),
          onReturn: (result) {
            if (result == true && mounted) {
              widget.firestoreService.clearCache(toId: masterTO.id);
              // [R8-P4.1] 일괄수정이 건드린 것은 이 공고의 슬롯과 totalRequired뿐이다.
              //   전체 목록을 다시 읽지 않고 이 공고만 최신화한다.
              _notifyTOChanged(masterTO.id);
            }
          },
        );
        break;

      case 'batchClose':
        // [4I.1] 로딩 guard — 연타 방지
        if (_isLifecycleActionRunning) return;
        // uid는 await 이전에 캡처 (async gap 후 context 접근 방지)
        final closeUid = context.read<UserProvider>().currentUser?.uid ?? 'UNKNOWN';
        final closeSelection = await SlotBatchSelectDialog.show(
          context: context,
          to: masterTO,
          firestoreService: widget.firestoreService,
          seedSlots: _seedSlots(),
          title: '종료할 날짜 선택',
          confirmLabel: '종료',
          openOnly: true,
        );
        if (closeSelection == null || closeSelection.isEmpty || !mounted) return;
        final closeSlots = closeSelection.slots;
        final confirmed = await showDialog<bool>(
          context: this.context,
          barrierDismissible: false,
          builder: (dialogCtx) => StyledDialog(
            title: '날짜 종료',
            subtitle: '선택한 ${closeSlots.length}개 날짜를 종료할까요?',
            icon: Icons.lock_outline,
            headerColor: AppColors.warning,
            // [4I.1] PENDING 거절 영향 명시 + 재오픈 가능 안내
            content: StyledDialogInfoCard.warning(
              '종료한 날짜는 신규 지원을 받지 않으며, 대기 중인 지원자는 거절 처리됩니다.\n'
              '확정된 근무 기록은 유지됩니다.\n\n'
              '근무 전 날짜는 종료 후 다시 열 수 있습니다.',
            ),
            actions: [
              StyledDialogButton.cancel(
                  onPressed: () => Navigator.pop(dialogCtx, false)),
              StyledDialogButton.primary(
                text: '종료',
                backgroundColor: AppColors.warning,
                onPressed: () => Navigator.pop(dialogCtx, true),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        setState(() => _isLifecycleActionRunning = true);
        try {
          await widget.firestoreService.batchCloseSlots(
            toId: masterTO.id,
            businessId: masterTO.businessId,
            slotIds: closeSlots.map((s) => s.id).toList(),
            closedBy: closeUid,
          );
          widget.firestoreService.clearCache(toId: masterTO.id);
          if (mounted) {
            widget.onChanged();
            // [POSTING-V2-02B.2] 날짜 종료는 Home 인력 현황의 대상 날짜를 줄인다
            WorkforceController.notifyDataChanged(
              origin: AdminMutationOrigin.jobs,
            );
            ToastHelper.showSuccess('${closeSlots.length}개 날짜가 종료되었습니다');
          }
        } catch (e) {
          if (mounted && isPostingPartialRevoke(e)) {
            // [POSTING-AUTH-45] 앞 단계는 반영됐다 — 목록을 새로 읽어 보여 준다.
            widget.firestoreService.clearCache(toId: masterTO.id);
            widget.onChanged();
            WorkforceController.notifyDataChanged(
              origin: AdminMutationOrigin.jobs,
            );
            ToastHelper.showWarning(postingPartialRevokeMessage);
          } else if (mounted && isPostingIncomplete(e)) {
            // [판정294 F294-CLOSE-01] 날짜 종료는 커밋됐고 남은 정리가 끝나지 않았다 — 목록을 새로 읽고
            //   이 자리에서 다시 시도를 제안한다(종료한 날짜는 종료 선택 목록에 다시 나오지 않는다).
            _refreshAfterClose(masterTO.id);
            await _offerCloseRetry(
              masterTO: masterTO,
              slotIds: closeSlots.map((s) => s.id).toList(),
              closedBy: closeUid,
              error: e,
            );
          } else if (mounted) {
            final msg = _cfErrorMessage(e, fallback: '종료 처리에 실패했습니다');
            ToastHelper.showError(msg);
          }
        } finally {
          if (mounted) setState(() => _isLifecycleActionRunning = false);
        }
        break;

      case 'batchCleanup':
        if (_isLifecycleActionRunning) return;
        final cleanupUid = context.read<UserProvider>().currentUser?.uid ?? 'UNKNOWN';
        final cleanupSelection = await SlotBatchSelectDialog.show(
          context: context,
          to: masterTO,
          firestoreService: widget.firestoreService,
          seedSlots: _seedSlots(),
          title: '다시 정리할 날짜 선택',
          confirmLabel: '다시 정리',
          closedOnly: true,
        );
        if (cleanupSelection == null || cleanupSelection.isEmpty || !mounted) return;
        final cleanupIds = cleanupSelection.slots.map((s) => s.id).toList();
        setState(() => _isLifecycleActionRunning = true);
        try {
          final res = await widget.firestoreService.batchCloseSlots(
            toId: masterTO.id,
            businessId: masterTO.businessId,
            slotIds: cleanupIds,
            closedBy: cleanupUid,
            cleanupOnly: true,
          );
          if (!mounted) return;
          _refreshAfterClose(masterTO.id);
          final notClosed = postingNotClosedSlotIds(res);
          if (notClosed.isNotEmpty) {
            ToastHelper.showInfo('${notClosed.length}개 날짜는 그 사이 다시 열려 있어 정리하지 않았어요');
          } else {
            ToastHelper.showSuccess('남은 정리를 마쳤어요');
          }
        } catch (e) {
          if (mounted && isPostingPartialRevoke(e)) {
            _refreshAfterClose(masterTO.id);
            ToastHelper.showWarning(postingPartialRevokeMessage);
          } else if (mounted && isPostingIncomplete(e)) {
            _refreshAfterClose(masterTO.id);
            await _offerCloseRetry(masterTO: masterTO, slotIds: cleanupIds, closedBy: cleanupUid, error: e);
          } else if (mounted) {
            ToastHelper.showError(_cfErrorMessage(e, fallback: '정리에 실패했습니다'));
          }
        } finally {
          if (mounted) setState(() => _isLifecycleActionRunning = false);
        }
        break;

      case 'batchReopen':
        // [4I.1] 로딩 guard — 연타 방지
        if (_isLifecycleActionRunning) return;
        final reopenSelection = await SlotBatchSelectDialog.show(
          context: context,
          to: masterTO,
          firestoreService: widget.firestoreService,
          seedSlots: _seedSlots(),
          // [4I.1] "종료한 날짜 재오픈" copy
          title: '다시 열 날짜 선택',
          confirmLabel: '다시 열기',
          closedAndReopenable: true,
        );
        if (reopenSelection == null || reopenSelection.isEmpty || !mounted) {
          return;
        }
        final reopenSlots = reopenSelection.slots;
        final reopenConfirmed = await showDialog<bool>(
          context: this.context,
          barrierDismissible: false,
          builder: (dialogCtx) => StyledDialog(
            // [4I.1] 제목/설명 copy 업데이트
            title: '날짜 다시 열기',
            subtitle: '종료한 ${reopenSlots.length}개 날짜를 다시 열까요?',
            icon: Icons.lock_open,
            headerColor: AppColors.success,
            content: StyledDialogInfoCard.notice(
              '선택한 날짜가 모집 중으로 전환됩니다.\n'
              '이미 거절된 지원자는 재지원이 필요합니다.',
            ),
            actions: [
              StyledDialogButton.cancel(
                  onPressed: () => Navigator.pop(dialogCtx, false)),
              StyledDialogButton.primary(
                text: '다시 열기',
                onPressed: () => Navigator.pop(dialogCtx, true),
              ),
            ],
          ),
        );
        if (reopenConfirmed != true || !mounted) return;
        setState(() => _isLifecycleActionRunning = true);
        try {
          final result = await widget.firestoreService.batchReopenSlots(
            toId: masterTO.id,
            slotIds: reopenSlots.map((s) => s.id).toList(),
            businessId: masterTO.businessId,
          );
          widget.firestoreService.clearCache(toId: masterTO.id);
          if (mounted) {
            widget.onChanged();
            // [POSTING-V2-02B.2] 날짜 재오픈은 Home 인력 현황의 대상 날짜를 늘린다
            WorkforceController.notifyDataChanged(
              origin: AdminMutationOrigin.jobs,
            );
            // [4I.1] Partial success UX — CF 응답 reopenedCount 비교
            final requestedCount = reopenSlots.length;
            final reopenedCount =
                result.containsKey('reopenedCount')
                    ? (result['reopenedCount'] as int? ?? requestedCount)
                    : requestedCount;
            if (reopenedCount < requestedCount) {
              ToastHelper.showWarning(
                '$requestedCount개 중 $reopenedCount개 날짜를 다시 열었습니다.',
              );
            } else {
              ToastHelper.showSuccess('$reopenedCount개 날짜를 다시 열었습니다.');
            }
          }
        } catch (e) {
          if (mounted) {
            final msg = _cfErrorMessage(e, fallback: '날짜 재오픈에 실패했습니다');
            ToastHelper.showError(msg);
          }
        } finally {
          if (mounted) setState(() => _isLifecycleActionRunning = false);
        }
        break;

      case 'batchDelete':
        // [4I.1] 로딩 guard — 연타 방지
        if (_isLifecycleActionRunning) return;
        // [POSTING-V2-03M.1] 해석하지 못한 슬롯도 복구 항목으로 함께 고른다.
        //   서버는 slotId만 알면 지울 수 있는데, 이전에는 목록에서 조용히
        //   빠져 있어 그 날짜를 가진 미공개 공고를 정리할 방법이 없었다.
        final deleteSelection = await SlotBatchSelectDialog.show(
          context: context,
          to: masterTO,
          firestoreService: widget.firestoreService,
          seedSlots: _seedSlots(),
          title: '일괄삭제 날짜 선택',
          confirmLabel: '삭제',
          includeMalformed: true,
        );
        if (deleteSelection == null || deleteSelection.isEmpty || !mounted) {
          return;
        }
        final deleteSlotIds = deleteSelection.slotIds;
        final hasMalformedSelected = deleteSelection.malformedSlotIds.isNotEmpty;

        // [POSTING-V2-03L.1] 여기서 "전부 삭제인가"를 계산하지 않는다.
        //   이전에는 전체 날짜 수를 읽어 선택 수와 비교한 뒤, 그 boolean으로
        //   공고 삭제까지 따로 호출했다. 확인 다이얼로그를 사이에 두고 그 값이
        //   낡을 수 있었고 — 그 사이 다른 관리자가 날짜를 추가하면 남아 있는
        //   날짜째로 공고가 지워졌다 — 서버는 남은 날짜를 확인하지 않았다.
        //   이제 클라이언트가 보내는 의도는 "이 날짜들을 지워라" 하나뿐이고,
        //   마지막 날짜였는지는 서버가 canonical slot 문서로 판정한다.
        //   [BACKLOG-BATCH-DELETE-DELETESALL-DERIVED-FROM-COUNT] 해소.
        final deleteConfirmed = await showDialog<bool>(
          context: this.context,
          barrierDismissible: false,
          builder: (dialogCtx) => StyledDialog(
            title: '날짜 삭제',
            // [POSTING-V2-03M.1] 날짜를 읽을 수 없는 항목이 섞이면 '날짜'라고
            //   부를 수 없다 — '항목'으로 말한다.
            subtitle: hasMalformedSelected
                ? '선택한 ${deleteSlotIds.length}개 항목을 삭제하시겠습니까?'
                : '선택한 ${deleteSlotIds.length}개 날짜를 삭제하시겠습니까?',
            icon: Icons.delete_forever,
            headerColor: AppColors.error,
            // [POSTING-V2-01C.2] 서버 계약(relation-zero only)과 같은 말을 한다.
            // 옛 문구는 '자동 취소'를 전제했지만 이제 관계가 있으면 삭제 자체가 거부된다.
            // [POSTING-V2-03L.1] 결과를 단정하지 않는 조건부 문구다 — 저장 직전
            //   다른 관리자가 날짜를 더해도 거짓말이 되지 않는다.
            content: StyledDialogInfoCard.warning(
              '삭제한 날짜는 복구할 수 없습니다.\n'
              '지원·초대·근무 기록이 있는 날짜는 삭제할 수 없습니다.\n\n'
              '${hasMalformedSelected ? '날짜 정보를 확인할 수 없는 항목이 포함되어 있습니다.\n' : ''}'
              '삭제 후 남은 날짜가 없으면 미공개 공고도 함께 삭제됩니다.',
            ),
            actions: [
              StyledDialogButton.cancel(
                  onPressed: () => Navigator.pop(dialogCtx, false)),
              StyledDialogButton.danger(
                text: '삭제',
                onPressed: () => Navigator.pop(dialogCtx, true),
              ),
            ],
          ),
        );
        if (deleteConfirmed != true || !mounted) return;
        setState(() => _isLifecycleActionRunning = true);
        try {
          final result = await widget.firestoreService.batchDeleteSlots(
            toId: masterTO.id,
            businessId: masterTO.businessId,
            slotIds: deleteSlotIds,
          );
          if (!mounted) return;
          widget.firestoreService.clearCache(toId: masterTO.id);
          widget.onChanged();
          // [POSTING-V2-02B.2] Workforce 신호는 보내지 않는다. 이 경로는
          //   DRAFT(미공개) 공고 전용이라 확정 근무자가 없고, Home 인력 현황의
          //   truth가 바뀌지 않는다. 종료·재오픈이 신호를 보내는 것은 그쪽이
          //   공개 공고를 다루기 때문이다 — 같은 이유로 여기서는 보내지 않는다.
          // 결과는 서버가 말해 준다 — 추론하지 않는다.
          //
          // [POSTING-V2-03L.1] 여기까지 왔다는 것은 mutation이 통째로
          //   성공했다는 뜻이다. 마지막 날짜를 지우는 요청에서 공고 관계가
          //   막으면 서버가 날짜 삭제까지 되돌리고 예외를 던지므로,
          //   "날짜는 지워졌는데 공고는 남았다"는 중간 상태가 없다.
          if (result['postingDeleted'] == true) {
            ToastHelper.showSuccess('공고가 삭제되었습니다');
          } else {
            final deleted =
                (result['deletedSlotCount'] as num?)?.toInt() ??
                    deleteSlotIds.length;
            // [POSTING-V2-03M.1] 복구 항목이 섞였으면 '날짜'로 부르지 않는다.
            ToastHelper.showSuccess(hasMalformedSelected
                ? '$deleted개 항목이 삭제되었습니다'
                : '$deleted개 날짜가 삭제되었습니다');
          }
        } catch (e) {
          if (mounted && isPostingPartialRevoke(e)) {
            // [POSTING-AUTH-45] 늦게 들어온 지원서 정리는 반영됐다 — 목록을 새로 읽는다.
            widget.firestoreService.clearCache(toId: masterTO.id);
            widget.onChanged();
            ToastHelper.showWarning(postingPartialRevokeMessage);
          } else if (mounted && isPostingIncomplete(e)) {
            // [판정294 F294-DEL-01] 늦은 지원서 정리 일부만 반영됐고 날짜는 아직 지우지 않았다 —
            //   목록을 새로 읽는다. 날짜가 남아 있어 같은 삭제를 다시 하면 남은 것만 처리된다.
            widget.firestoreService.clearCache(toId: masterTO.id);
            widget.onChanged();
            ToastHelper.showWarning(postingDeleteIncompleteMessage);
          } else if (mounted && isPostingRelationAfterCheck(e)) {
            // 확인 뒤 새 지원(또는 실근무가 있는 확정)이 있어 삭제가 막혔다.
            //   그 사이 대기 거절 등 정리분이 반영됐을 수 있어 목록을 새로 읽는다. 안내는 서버 메시지 그대로.
            widget.firestoreService.clearCache(toId: masterTO.id);
            widget.onChanged();
            ToastHelper.showError(
                _cfErrorMessage(e, fallback: '삭제 처리에 실패했습니다'));
          } else if (mounted) {
            final msg = _cfErrorMessage(e, fallback: '삭제 처리에 실패했습니다');
            ToastHelper.showError(msg);
          }
        } finally {
          if (mounted) setState(() => _isLifecycleActionRunning = false);
        }
        break;

      case 'close':
        widget.dialogs.showCloseTODialog(masterTO);
        break;

      case 'reopen':
        widget.dialogs.showReopenTODialog(masterTO);
        break;

      case 'repost':
        // CLOSED TO에서 다시 모집하기 — initialTO prefill, sourceToId 없음 (독립 신규 공고)
        await NavigationHelper.push<bool>(
          context,
          useRootNavigator: true,
          destination: AdminCreateTOScreen(
            initialBusinessId: masterTO.businessId,
            initialTO: masterTO,
          ),
          // [POSTING-V2-02B.2] CreateTO는 성공 시 popWithChange(true)를 반환하는데
          //   그동안 호출부가 결과를 받지 않아 새 공고가 목록에 나타나지 않았다.
          //   onChanged는 result == true일 때만 호출된다.
          onChanged: () {
            if (!mounted) return;
            widget.onChanged();
            // 새 공고는 Home 인력 현황·첫 공고 준비에도 영향을 준다
            WorkforceController.notifyDataChanged(
              origin: AdminMutationOrigin.jobs,
            );
          },
        );
        break;

      case 'delete':
        // 캘린더 단기 슬롯: 해당 슬롯만 삭제
        if (widget.calendarSlot != null) {
          widget.dialogs.showDeleteTODialog(widget.calendarSlot!);
          break;
        }
        // Contract TO는 groupTOs가 비어있으므로 masterTO로 합성 TOItem 사용
        final deleteTarget = widget.groupItem.groupTOs.isNotEmpty
            ? widget.groupItem.groupTOs.first
            : TOItem(
                to: widget.groupItem.masterTO,
                confirmedCount: widget.groupItem.totalConfirmed,
                pendingCount: widget.groupItem.totalPending,
                totalRequired: widget.groupItem.totalRequired,
              );
        widget.dialogs.showDeleteTODialog(deleteTarget);
        break;

      case 'renameCard':
        final currentTitle = masterTO.groupTitle ?? masterTO.title;
        final controller = TextEditingController(text: currentTitle);
        final newTitle = await showDialog<String>(
          context: this.context,
          barrierDismissible: false,
          builder: (ctx) => StyledDialog(
            title: '관리용 카드명 변경',
            subtitle: '공고 카드에 표시될 관리용 이름을 설정합니다',
            icon: Icons.drive_file_rename_outline,
            headerColor: AppColors.purple,
            content: StyledDialogTextField(
              controller: controller,
              labelText: '카드 제목',
              hintText: masterTO.title,
              prefixIcon: Icons.title,
              autofocus: true,
              onFieldSubmitted: (_) {
                FocusManager.instance.primaryFocus?.unfocus();
                Navigator.pop(ctx, controller.text.trim());
              },
            ),
            actions: [
              StyledDialogButton.cancel(
                onPressed: () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  Navigator.pop(ctx);
                },
              ),
              StyledDialogButton.primary(
                text: '저장',
                backgroundColor: AppColors.purple,
                onPressed: () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  Navigator.pop(ctx, controller.text.trim());
                },
              ),
            ],
          ),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
        if (newTitle == null || !mounted) return;
        try {
          await widget.firestoreService.updateTO(masterTO.id, {
            'groupTitle': newTitle.isNotEmpty ? newTitle : null,
          }, expectedEditRevision: masterTO.editRevision);
          widget.onChanged();
          if (mounted) ToastHelper.showSuccess('카드 제목이 변경되었습니다');
        } catch (e) {
          // 허용 밖 항목 거절(TO_FIELD_NOT_ALLOWED)은 그 사실을 말한다.
          if (mounted) ToastHelper.showError(postingInputRejectMessageOf(e) ?? '제목 변경에 실패했습니다');
        }
        break;

      case 'manageWorkDetails':
        // 캘린더 단기 슬롯: 업무별 마감 관리
        final toItemForManage = _getSingleTOItem();
        if (!toItemForManage.isWorkDetailLoaded || toItemForManage.workDetails.isEmpty) {
          if (!mounted) return;
          final rootNav = Navigator.of(context, rootNavigator: true);
          showDialog(context: this.context, barrierDismissible: false,
              builder: (_) => const Center(child: LoadingWidget()));
          try {
            // [impl_59] 리스트 모드(슬롯 1개)도 그 슬롯 기준으로 읽는다 — 캘린더 모드와 같은 범위.
            final calSlotForManage = widget.calendarSlot ??
                (toItemForManage.slot != null ? toItemForManage : null);
            final result = calSlotForManage != null
                ? await widget.firestoreService.loadTOWorkDetails(
                    toItemForManage.to,
                    slotId: calSlotForManage.slot?.id,
                    slotWorkDetails: calSlotForManage.slot?.workDetails,
                  )
                : await widget.firestoreService.loadTOWorkDetails(toItemForManage.to);
            toItemForManage.setWorkDetails(
              result['workDetails'] as List<WorkDetailData>,
              result['workStats'] as Map<String, Map<String, int>>,
              // [POSTING-V2-01B] 통계 실패를 0으로 확정하지 않는다
              statsFailed: result['statsFailed'] == true,
            );
          } catch (e) {
            if (mounted) ToastHelper.showError('데이터를 불러오는데 실패했습니다.');
            return;
          } finally {
            if (rootNav.mounted && rootNav.canPop()) rootNav.pop();
          }
        }
        if (!mounted) return;
        WorkDetailManagementDialog(
          context: this.context,
          toItem: toItemForManage,
          firestoreService: widget.firestoreService,
          onComplete: widget.onChanged,
          onLocalStatsChanged: () {
            if (mounted) setState(() {});
          },
        ).show();
        break;
    }
  }
}
