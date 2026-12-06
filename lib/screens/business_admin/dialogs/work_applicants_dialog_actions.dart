part of 'work_applicants_dialog.dart';

// 업무별 지원자 대화상자 — 다른 업무 제안·확정·거절·확정 취소·변경 제안·고정 근무자·상세·하단 줄(행동). work_applicants_dialog.dart 에서 나눔(동작 동일).
extension _WorkApplicantsActions on _WorkApplicantsDialogState {
  /// 이 지원자에게 제안할 수 있는 다른 업무들 — 판정은 공용 시트가 갖는다.
  List<WorkDetailModel> _offerableWorkDetails(ApplicationModel app) =>
      AlternativeWorkOfferSheet.offerableFrom(
          widget.toItem.workDetails, _getWorkForApp(app));

  /// 이 업무에 지금 확정된 인원 수 — 화면에 이미 로드된 지원서에서 센다.
  int _confirmedCountForWork(WorkDetailModel work) {
    return _applicants.where((item) {
      final a = item['application'] as ApplicationModel;
      return _appMatchesWork(a, work) &&
          AppStatus.confirmedStatuses.contains(a.status);
    }).length;
  }

  /// [R7-P1-CORR] 대체 업무 제안은 제안 문서 + 알림을 만든다 — 두 번 실행되면
  ///   같은 근로자가 같은 제안을 두 통 받는다. 시트 await 구간에 두 번째 탭이
  ///   통과할 수 있었으므로 single-flight로 감싼다.
  Future<void> _showAlternativeWorkOfferSheet(Map<String, dynamic> item) {
    final app = item['application'] as ApplicationModel;
    return ActionGuard.runVoid(
      ActionGuard.keyOf('altWorkOffer', [app.id]),
      () => _showAlternativeWorkOfferSheetInner(item),
    );
  }

  Future<void> _showAlternativeWorkOfferSheetInner(
      Map<String, dynamic> item) async {
    if (_isProcessing) return;
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    final workerName = _personLabelOf(user, '지원자');
    final currentWork = _getWorkForApp(app);
    final candidates = _offerableWorkDetails(app);
    if (candidates.isEmpty) {
      ToastHelper.showWarning('제안할 수 있는 다른 업무가 없습니다.');
      return;
    }

    // [R5.3C.1] 개별 급여 제안은 canManageWage가 따로 필요하다 — 서버도 같다.
    //   권한이 없어도 옵션을 숨기지 않고 비활성 + 이유를 보여준다.
    final canManageWage = _permissionFor(Perm.manageWage);
    final picked = await AlternativeWorkOfferSheet.pickOffer(
      context,
      workerName: workerName,
      currentWork: currentWork,
      candidates: candidates,
      confirmedCountOf: _confirmedCountForWork,
      sourceWage: app.wage,
      sourceWageType: app.wageType,
      canManageWage: canManageWage,
    );
    if (picked == null || !mounted) return;
    final target = candidates.firstWhere((w) => w.id == picked.wdId);

    // [R7-P1-CORR] 시트 await 뒤 재확인 — 체크 시점의 false는 이미 낡았다.
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final sent = await AlternativeWorkOfferSheet.confirmAndSend(
        context,
        workerName: workerName,
        sourceApplicationId: app.id,
        target: target,
        option: picked.option,
        sourceWage: app.wage,
      );
      if (!sent || !mounted) return;
      await _loadApplicants();
      if (!mounted) return;
      await _updateLocalStats();
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 개별 승인
  Future<void> _approveApplication(Map<String, dynamic> item) async {
    if (_isProcessing) return;
    // 지원서 승인은 canManageTo 권한 필요
    if (!_canManageTo()) {
      ToastHelper.showWarning('지원서 처리 권한이 없습니다.');
      return;
    }
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    final userProvider = context.read<UserProvider>();

    // 인원 체크 (일괄 승인과 동일 기준)
    final effectiveWork = _getWorkForApp(app) ?? widget.work;
    final blockReason = _capacityBlockReason(effectiveWork, 1);
    if (blockReason != null) {
      ToastHelper.showWarning(blockReason);
      return;
    }

    setState(() => _isProcessing = true);
    try {
      final confirm = await DialogHelper.showConfirm(
        context,
        title: '지원 확정',
        message: '${_personLabelOf(user, '지원자')}님을 확정하시겠습니까?\n'
            '확정하면 바로 계약서 작성으로 이어지고, 근무자가 동의해야 출근할 수 있어요.',
        confirmText: '확정',
      );

      if (confirm != true || !mounted) return;

      final adminUID = userProvider.currentUser?.uid;

      final affectedTOIds = await _firestoreService.updateApplicationStatus(
        applicationId: app.id,
        // 서버가 문서를 읽기 전에 인가하도록 사업장을 함께 보낸다
        businessId: app.businessId,
        status: AppStatus.confirmed,
        confirmedBy: adminUID,
      );

      // 🔥 충돌로 취소된 TO ID 수집
      if (affectedTOIds.isNotEmpty) {
        _affectedOtherTOIds.addAll(affectedTOIds);
        debugPrint('⚠️ 충돌로 ${affectedTOIds.length}개 TO 영향: $affectedTOIds');
      }

      if (!mounted) return;
      // 계약 권한이 없으면 발송 대기와 인계처를 말한다.
      if (_canManageContract()) {
        ToastHelper.showSuccess('${_personLabelOf(user, '지원자')}님이 확정되었습니다. 계약서를 작성해 주세요.');
      } else {
        ToastHelper.showInfo("${_personLabelOf(user, '지원자')}님 확정 — 계약서 발송 대기예요. 계약 권한이 있는 관리자가 홈 '계약 미발송'에서 보낼 수 있어요.");
      }
      await _loadApplicants();
      if (!mounted) return;
      await _updateLocalStats();
      // [CONTRACT-BEFORE-CHECKIN] 확정 → 바로 계약서 발송(2026-10-25 사용자 지시). 기존 '계약서 작성'
      //   흐름(템플릿 → 사업주 날인 → 미리보기 → 서명)을 그대로 잇는다. 닫으면 발송되지 않은 채로 남고
      //   확정 행의 '계약서 작성' 버튼이 다음 일이다. 근무자는 동의해야 출근할 수 있다(서버 판정).
      if (!mounted) return;
      final fresh = _confirmed.where((i) => (i['application'] as ApplicationModel).id == app.id).firstOrNull;
      // 계약 권한이 없으면 잇지 않는다(행의 작성 버튼과 같은 조건 — worker_detail_dialog 와 대칭)
      if (fresh != null && _canManageContract() && _needsContractIssue(fresh['application'] as ApplicationModel)) {
        setState(() => _isProcessing = false);
        await _createContractForConfirmedUser(fresh);
      }
    } catch (e) {
      // [P4.4C.2A] 계약 준비가 깨져 확정이 막힌 경우는 이유를 준비 단계로
      //   잇는다. 여기는 원래 모든 실패를 한 문장으로 뭉갰다 — 관리자가
      //   무엇을 고쳐야 하는지 알 수 없었다.
      if (mounted) {
        if (PostingNotReady.parse(e) case final blocked?) {
          // 이 이유만은 **그 지원자**에서 해결된다.
          //   이 화면은 사업장 문서를 들고 있지 않다 — 비교용 현재 기준 없이
          //   지원 당시 기준만 보여 준다. 읽기를 더하지 않는다(§31).
          if (blocked.reason ==
              PostingNotReadyReason.applicationPolicyNotAcknowledged) {
            final acked = await ApplicationPolicyAcknowledgeSheet.show(
              context,
              application: app,
              workerName: _personLabelOf(user, '지원자'),
            );
            if (acked && mounted) {
              setState(() => _isProcessing = false);
              await _approveApplication(item);
              return;
            }
            return;
          }
          final canSetUp = !context.read<UserProvider>().isSubAdmin;
          ToastHelper.showError(
              blocked.confirmBlockedNotice(canSetUp: canSetUp));
        } else {
          // 겹침 확인 미완료(OVERLAP_CHECK_INCOMPLETE · 확정 0)는 다시 시도하라고 말한다.
          ToastHelper.showError(overlapCheckIncompleteMessageOf(e) ?? actionErrorMessage(e, fallback: '확정 처리 중 오류가 발생했습니다'));
        }
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 개별 거절
  Future<void> _rejectApplication(Map<String, dynamic> item) async {
    if (_isProcessing) return;
    // 지원서 거절은 canManageTo 권한 필요
    if (!_canManageTo()) {
      ToastHelper.showWarning('지원서 처리 권한이 없습니다.');
      return;
    }
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    final userProvider = context.read<UserProvider>();

    setState(() => _isProcessing = true);
    try {
      final reason = await DialogHelper.showRejectReasonPicker(
        context,
        title: '지원 거절',
        message: '${_personLabelOf(user, '지원자')}님을 거절합니다.\n거절 사유를 선택해주세요.',
      );

      if (reason == null || !mounted) return;

      final adminUID = userProvider.currentUser?.uid;

      await _firestoreService.updateApplicationStatus(
        applicationId: app.id,
        status: AppStatus.rejected,
        rejectedBy: adminUID,
        message: reason,
      );

      if (!mounted) return;
      ToastHelper.showSuccess('${_personLabelOf(user, '지원자')}님이 거절되었습니다');
      await _loadApplicants();
      if (!mounted) return;
      await _updateLocalStats();
    } catch (e) {
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '거절 처리 중 오류가 발생했습니다'));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 확정취소 가능 여부
  /// 단기 근무자 전용 — 장기는 이미 UI에서 '고정근무 관리' 버튼으로 분기됨
  bool _canCancelConfirmation(ApplicationModel app) {
    return _hasWorkedMap[app.uid] != true;
  }

  // ── [CROSS-DOMAIN-R5.3E.2] 확정 근무 변경 제안 ────────────────────────────

  /// 이 확정자에게 변경을 제안할 수 있는가 — 서버 조건의 화면 사본이다.
  ///
  /// 서버가 다시 전부 판정한다(계약·근태·정원·마감). 여기서는 눌러도 반드시
  /// 거절될 것만 미리 감춘다: 이미 근무했거나, 옮길 업무 자체가 없을 때.
  bool _canProposeReassignment(ApplicationModel app) {
    if (app.status != 'CONFIRMED') return false;
    if (_hasWorkedMap[app.uid] == true) return false;
    return _offerableWorkDetails(app).isNotEmpty;
  }

  ConfirmedReassignmentProposal? _pendingReassignmentOf(ApplicationModel app) {
    for (final p in _reassignProposals) {
      if (p.sourceApplicationId == app.id && p.isActionable) return p;
    }
    return null;
  }

  Future<void> _loadReassignProposals() async {
    final bizId = widget.toItem.to.businessId;
    if (bizId.isEmpty) return;
    final gen = ++_proposalsGen;
    try {
      final list = await _reads.reassignProposals(bizId);
      if (!mounted || gen != _proposalsGen) return;
      setState(() => _reassignProposals = list);
    } catch (e) {
      // 읽기 실패를 "제안 없음"으로 바꾸지 않는다 — 이전 목록을 유지한다.
      // [R6 J14] 유지한 목록이 최신이라고 말하지 않는다 — 첫 읽기면 비어 보이므로 알린다(목록은 덮지 않음).
      debugPrint('[R5.3E.2] 변경 제안 목록 조회 실패: $e');
      if (mounted && gen == _proposalsGen) {
        ToastHelper.showWarning('근무 변경 제안을 불러오지 못했어요. 새로고침해 주세요.');
      }
    }
  }

  /// [R7-P1-CORR] 근무 변경 제안도 제안 문서 + 알림을 만든다. 여기는 await가
  ///   둘(시트 + 확인)이라 중복 진입 창이 더 넓었다.
  Future<void> _showConfirmedReassignmentSheet(Map<String, dynamic> item) {
    final app = item['application'] as ApplicationModel;
    return ActionGuard.runVoid(
      ActionGuard.keyOf('confirmedReassign', [app.id]),
      () => _showConfirmedReassignmentSheetInner(item),
    );
  }

  Future<void> _showConfirmedReassignmentSheetInner(
      Map<String, dynamic> item) async {
    if (_isProcessing) return;
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    final workerName = _personLabelOf(user, '근로자');
    final candidates = _offerableWorkDetails(app);
    if (candidates.isEmpty) {
      ToastHelper.showWarning('변경할 수 있는 다른 업무가 없습니다.');
      return;
    }
    final picked = await AlternativeWorkOfferSheet.pickOffer(
      context,
      workerName: workerName,
      currentWork: _getWorkForApp(app),
      candidates: candidates,
      confirmedCountOf: _confirmedCountForWork,
      sourceWage: app.wage,
      sourceWageType: app.wageType,
      canManageWage: _permissionFor(Perm.manageWage),
      sourceIsConfirmed: true,
    );
    if (picked == null || !mounted) return;
    final target = candidates.firstWhere((w) => w.id == picked.wdId);

    final ok = await DialogHelper.showConfirm(
      context,
      title: '근무 변경 제안',
      message: '$workerName님에게 ‘${target.workType}’ 업무로 변경을 제안합니다.\n'
          '${target.startTime}~${target.endTime}\n\n'
          '제안을 보내도 지금 확정된 근무는 그대로 유지됩니다. '
          '근로자가 수락한 순간에만 변경이 반영되고, '
          '기존 조건을 유지하면 아무것도 바뀌지 않습니다.',
      confirmText: '제안 보내기',
      cancelText: '취소',
    );
    if (ok != true || !mounted) return;

    // [R7-P1-CORR] 두 번의 await를 지나온 값이다 — 여기서 다시 확인한다.
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final pid = await ConfirmedReassignmentService.instance.propose(
        sourceApplicationId: app.id,
        targetWdId: target.id,
        compensationOption: picked.option,
      );
      if (pid == null || !mounted) return;
      ToastHelper.showSuccess('변경 제안을 보냈습니다. 근로자 확인을 기다립니다.');
      await _loadReassignProposals();
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _cancelReassignment(ApplicationModel app) async {
    final p = _pendingReassignmentOf(app);
    if (p == null || _isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final done = await ConfirmedReassignmentSheet.confirmCancel(context, p);
      if (!mounted) return;
      // [12-06 FSM B4] 결과 모름 = 서버가 철회했을 수 있다 — 성공 안내 없이 제안 목록만 다시 읽는다.
      if (done == null) {
        await _loadReassignProposals();
        return;
      }
      if (!done) return;
      ToastHelper.showSuccess('변경 제안을 철회했습니다.');
      await _loadReassignProposals();
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 확정취소 (단기)
  Future<void> _cancelConfirmation(Map<String, dynamic> item) async {
    if (_isProcessing) return;
    // 확정 취소는 canManageTo 권한 필요
    if (!_canManageTo()) {
      ToastHelper.showWarning('확정 취소 권한이 없습니다.');
      return;
    }
    setState(() => _isProcessing = true);  // 사유 선택 다이얼로그 중 재진입 방지
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    final userProvider = context.read<UserProvider>();

    // [CONFIRM-CANCEL-COPY] 지원 거절 창이 아니라 확정 취소 전용 창(사유·버튼·기본 문구).
    final reason = await DialogHelper.showConfirmCancelReasonPicker(
      context,
      message: '${_personLabelOf(user, '근무자')}님의 확정된 근무를 취소합니다.\n취소 사유를 선택해 주세요.',
    );

    // [역전패턴 수정] 원래 "if (reason == null || !mounted)"였으나 !mounted 시에도 setState 호출되는 버그.
    // reason==null(사용자 취소)이면 로딩 해제 후 리턴, unmount면 setState 생략하고 리턴.
    if (reason == null) {
      if (mounted) setState(() => _isProcessing = false);
      return;
    }
    if (!mounted) return;
    try {
      final adminUID = userProvider.currentUser?.uid;

      // [impl_59] 결과판 — 서비스는 토스트를 띄우지 않고 사유를 돌려준다(예전: 서비스 사유 토스트를 아래 일반 안내가 덮었다).
      final cancel = await _firestoreService.cancelConfirmedApplicationWithResult(
        app.id,
        canceledBy: adminUID,
        cancelReason: reason,
      );

      if (!mounted) return;
      // [impl_58] 실패 = 서버 거절 또는 결과 확인 불가 — 성공이라 말하지 않고 서버에서 다시 읽은 뒤 사유를 말한다.
      if (!cancel.success) {
        await _loadApplicants();
        if (!mounted) return;
        await _updateLocalStats();
        if (!mounted) return;
        ToastHelper.showError(cancel.adminToast);
        return;
      }
      ToastHelper.showSuccess('${_personLabelOf(user, '근무자')}님의 확정이 취소되었습니다');
      await _loadApplicants();
      if (!mounted) return;
      await _updateLocalStats();
    } catch (e) {
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '확정 취소 중 오류가 발생했습니다'));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 고정근무 관리 다이얼로그 열기 (장기)
  // [B-3] item 파라미터 추가 → 해당 근무자 uid 전달로 자동 포커스
  void _openFixedWorkerManagement(Map<String, dynamic> item) {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    final app = item['application'] as ApplicationModel;
    final businessId = widget.toItem.to.businessId;
    final onChanged = widget.onChanged;
    // 루트 Navigator는 이 다이얼로그가 pop된 후에도 유효
    final rootNav = Navigator.of(context, rootNavigator: true);
    Navigator.of(context).pop(_dialogResult);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(AdminScopedDialogs.openFixedWorkers(
        rootNav.context,
        targetBusinessId: businessId,
        businessIds: [businessId],
        onChanged: onChanged,
        workerUid: app.uid,
      ));
    });
  }

  /// 지원자 상세 보기 - 공통 위젯 사용
  Future<void> _showApplicantDetail(Map<String, dynamic> item) async{
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    
    if (user == null) {
      ToastHelper.showError('사용자 정보를 불러올 수 없습니다');
      return;
    }

    final isPending = app.status == AppStatus.pending;
    final isConfirmed = app.status == AppStatus.confirmed ||
        app.status == AppStatus.contractPending;

    final changed = await WorkerDetailDialog.show(
      context: context,
      user: user,
      application: app,
      toItem: widget.toItem,
      businessId: widget.toItem.to.businessId,
      isConfirmed: isConfirmed,
      showApprovalButtons: isPending,
      onStatusChanged: () async {
        await _loadApplicants();
        if (!mounted) return;
        _updateLocalStats();
      },
    );
    

    
    // 신분증 상태만 업데이트 (전체 새로고침 X)
    if (changed == true && mounted) {
      final userProvider = context.read<UserProvider>();
      final currentUserId = userProvider.currentUser?.uid ?? '';
      
      final newStatus = await IdCardHelper.loadStatusBatch(
        firestoreService: _firestoreService,
        requesterId: currentUserId,
        targetUserIds: [user.uid],
      );
      
      if (mounted) {
        setState(() {
          _idCardStatusMap.addAll(newStatus);
        });
      }
    }
  }

  /// 하단 액션 바
  Widget _buildBottomBar(BuildContext context) {
    if (!_isBatchMode) {
      return AppModalFooter(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.pop(context, _dialogResult),
              child: Text('닫기', style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey600)),
            ),
          ],
        ),
      );
    }

    // [impl_25 r2] 명단 유지 다시 읽기 중에는 일괄 확정·거절을 열지 않는다(처리 전 명단의 선택이다).
    final hasSelection = _selectedIds.isNotEmpty && !_refreshingAfterMutation;
    // batch approve = 승인+계약 통합 action → canManageContract 필요
    // 거절은 canManageTo만으로 충분 (계약 생성 없음).
    final canApproveWithContract = _canManageContract();
    return AppModalFooter(
      // [DU528] 한 줄에 다 들어가면 이전과 같은 자리(글 왼쪽 · 버튼 오른쪽 끝 · 세로 가운데), 안 들어가면 버튼 묶음을 아래 줄로(오른쪽 맞춤).
      child: SizedBox(width: double.infinity, child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        overflowSpacing: ResponsiveHelper.spacing(context, 6),
        children: [
          Text(
            // [BULK-DISPATCH] 선택 단위는 지원서(=근무일)다. 슬롯 없이 들어오면
            //   같은 근로자의 다른 날짜가 여러 건으로 잡힌다 — "명"이 아니다.
            '선택: ${_selectedIds.length}건',
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey600),
          ),
          Row(mainAxisSize: MainAxisSize.min, children: [
          _buildBottomBarButton(
            context,
            label: '거절',
            icon: Icons.close,
            // [DU527a] 위험 행동은 면 없는 글자(행 버튼 '거절'과 같은 errorDark) — 확인 창은 그대로.
            bgColor: Colors.transparent,
            textColor: hasSelection ? AppColors.errorDark : AppColors.grey400,
            onTap: hasSelection ? () => _batchReject() : null,
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          // 계약 권한 없으면 승인 버튼 비활성(회색) — canManageTo만 있는 사용자에게
          // 실행 불가 action을 클릭 가능한 상태로 노출하지 않는다.
          _buildBottomBarButton(
            context,
            label: '확정',
            icon: Icons.check,
            // [DU527a] 주요 행동 하나만 brand 채움(행 버튼 '확정'과 같다).
            bgColor: (hasSelection && canApproveWithContract) ? AppColors.brand : AppColors.grey100,
            textColor: (hasSelection && canApproveWithContract) ? AppColors.textOnDark : AppColors.grey400,
            onTap: (hasSelection && canApproveWithContract) ? () => _batchApprove() : null,
          ),
          ]),
        ],
      )),
    );
  }

  Widget _buildBottomBarButton(
    BuildContext context, {
    required String label,
    required IconData icon,
    required Color bgColor,
    required Color textColor,
    required VoidCallback? onTap,
  }) {
    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 10)),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 10)),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 18),
            vertical: 14, // [DU527a] 받는 자리 세로 ≥48(본문 글자 약 24 + 28). 가로 · 글자 크기는 그대로.
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: ResponsiveHelper.iconSize(context, 15), color: textColor),
              SizedBox(width: ResponsiveHelper.spacing(context, 5)),
              Text(
                label,
                style: ResponsiveHelper.bodyStyle(context, color: textColor)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
