part of 'worker_detail_dialog.dart';

// 근무자 상세 창 — 하단 버튼·확정/거절·계약 생성·확정 취소·리뷰·고정근무(본 파일에서 옮김 · 동작 그대로)
extension _WorkerDetailActions on _WorkerDetailDialogState {
  Widget _buildBottomButtons(BuildContext context, bool isPending) {
    final isConfirmed = AppStatus.confirmedStatuses.contains(widget.application?.status);
    final isLongTerm = widget.toItem?.to.isLongTerm ??
                       widget.application?.isLongTermApplication ??
                       false;
    final primary = Theme.of(context).primaryColor;

    // [COMMON-TEXT-LAYOUT.28] 칸(버튼·안내)을 모은 뒤, 한 줄에 칸당 [_footerCellMinWidth] × 글자 배율이
    //   들어가면 지금처럼 나란히, 아니면 칸마다 한 줄로 쌓는다(글자를 줄이지 않는다).
    final cells = <({Widget child, int flex})>[];
    final row = Row(
        children: [
          // 닫기 버튼 (항상)
          Expanded(
            child: _buildDialogButton(
              label: '닫기',
              icon: Icons.close,
              bgColor: AppColors.grey100,
              textColor: AppColors.grey600,
              onTap: () => Navigator.pop(context, _hasChanges),
            ),
          ),

          // 승인/거절 버튼 (대기중이고 showApprovalButtons가 true일 때만)
          // 블랙리스트 근무자는 승인 버튼 숨김 (지원 후 블랙리스트 등록된 경우 방어)
          // 확정 권한이 **확인된 거부**면 두 버튼 대신
          //   이유를 말한다(감추는 것은 확인된 거부일 때뿐 — 모름·오류는 아래
          //   게이트가 `확인 중`/회색으로 지킨다).
          if (isPending && widget.showApprovalButtons && widget.application != null &&
              !widget.user.isBlacklisted &&
              _confirmPermission(listen: true) == PermissionCheck.denied) ...[
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              flex: 2,
              child: Text(_noConfirmPermissionText,
                  style: ResponsiveHelper.smallStyle(context,
                      color: AppColors.grey600)),
            ),
          ] else if (isPending && widget.showApprovalButtons && widget.application != null &&
              !widget.user.isBlacklisted) ...[
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(child: _buildRejectButton()),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            // [ADMIN-DOC-REVIEW-UX] 서버 확정 조건(신분 확인)을 **알 때만** 연다.
            //   조회 중·조회 실패·확정 불가에서는 회색으로 두고 이유만 말한다
            //   (같은 파일의 `확정취소` 와 같은 방식).
            Expanded(
              child: Builder(builder: (context) {
                final gate =
                    _approvalGateWith(_confirmPermission(listen: true));
                final open = gate == ApprovalGate.ready;
                // 채용 행동은 '확정'(인력 현황·지원 검토와 같은 말).
                //   이 화면의 다음 일이므로 유일한 채움 버튼 — 열렸을 때만. 닫힘·확인 중은 회색 그대로.
                return _buildDialogButton(
                  label: gate == ApprovalGate.checking ? '확인 중' : '확정',
                  icon: gate == ApprovalGate.checking
                      ? Icons.hourglass_empty
                      : Icons.check_circle_outline,
                  bgColor: open ? AppColors.brand : AppColors.grey100,
                  textColor: open ? AppColors.textOnDark : AppColors.grey400,
                  onTap: () => _onApproveTap(gate),
                );
              }),
            ),
          ] else if (isPending && widget.showApprovalButtons && widget.application != null &&
              widget.user.isBlacklisted) ...[
            // 블랙리스트 경고 배너 (거절만 허용)
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 8),
                        vertical: ResponsiveHelper.spacing(context, 4)),
                    decoration: BoxDecoration(
                      color: AppColors.errorBg,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.block, color: AppColors.errorDark, size: 14),
                        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                        Text('이용 제한 근무자',
                            style: ResponsiveHelper.smallStyle(context,
                                color: AppColors.errorDark, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                  _buildRejectButton(),
                ],
              ),
            ),
          ],

          // 리뷰 버튼 (확정자 + businessId 있을 때)
          // 리뷰 확인/작성은 navigation action — success green이 아닌 brand secondary
          if (isConfirmed && widget.application != null && widget.businessId != null) ...[
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              // [impl_58] 확인된 권한 거부면 작성 입구 대신 '권한 없음'(누르면 이유) — rules 가 저장을 거절하는 길로 보내지 않는다.
              child: _reviewPermission(listen: true) == PermissionCheck.denied
                  ? _buildDialogButton(
                      label: '리뷰 권한 없음',
                      icon: Icons.lock_outline,
                      bgColor: AppColors.grey100,
                      textColor: AppColors.grey500,
                      onTap: () => ToastHelper.showInfo(_WorkerDetailDialogState._noReviewPermissionText),
                    )
                  : _buildDialogButton(
                      label: _hasWrittenReview == true ? '리뷰 확인' : '리뷰 작성',
                      icon: _hasWrittenReview == true
                          ? Icons.rate_review
                          : Icons.rate_review_outlined,
                      bgColor: primary.withValues(alpha: 0.08),
                      textColor: primary,
                      onTap: _openReviewDialog,
                    ),
            ),
          ],

          // 확정자 액션 버튼
          if (isConfirmed && widget.application != null) ...[
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),

            // 장기 + 로딩 중
            if ((_auxLoading || _isLoading) && isLongTerm) ...[
              Expanded(
                child: Container(
                  height: 44,
                  decoration: BoxDecoration(
                    color: AppColors.grey100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.grey400),
                    ),
                  ),
                ),
              ),
            // 장기 + 출퇴근 있음: 고정근무 관리 — 관리 창 진입 = 중립(O003 같은 진입과 같다).
            ] else if (isLongTerm && _hasAttendance == true) ...[
              Expanded(
                child: _buildDialogButton(
                  label: '고정근무 관리',
                  icon: Icons.settings_outlined,
                  bgColor: Colors.transparent,
                  textColor: AppColors.textSecondary,
                  onTap: _openFixedWorkerManagement,
                ),
              ),
            // 장기 + 출퇴근 없음 OR 단기: 확정취소
            ] else ...[
              Expanded(
                child: Builder(
                  builder: (context) {
                    // _hasAttendance: Firestore에서 직접 확인한 출퇴근 기록 여부
                    //   → 호출처에서 attendanceStatus를 넘기지 않아도 항상 정확하게 동작
                    // attendanceStatus: 당일명단에서 넘기는 실시간 상태 (보조 가드)
                    // null = 로딩중 → 버튼 비활성 (플래시 방지)
                    final canCancel = _hasAttendance == false &&
                                      (widget.attendanceStatus == null ||
                                       widget.attendanceStatus == 'pending');
                    // [R6 J15] 확인 실패 = 보류(취소 0) · 누르면 그 자리에서 다시 확인한다.
                    if (_attendanceCheckFailed) {
                      return _buildDialogButton(
                        label: _attendanceRechecking ? '확인 중' : '기록 다시 확인',
                        icon: Icons.refresh,
                        bgColor: AppColors.grey100,
                        textColor: AppColors.textSecondary,
                        onTap: _recheckAttendance,
                      );
                    }
                    // 사유창을 여는 진입 = 중립 행동 글/아이콘(textSecondary · 같은 줄 '고정근무 관리' 진입과 같은 꼴 · 판정199 :69).
                    //   빨강은 실제 손실 실행 순간(사유창 '확정 취소' errorDark 채움)에만. 활성 조건(canCancel) · 비활성 grey · 누를 때 동작 그대로.
                    return _buildDialogButton(
                      label: '확정취소',
                      icon: Icons.cancel_outlined,
                      bgColor: canCancel ? Colors.transparent : AppColors.grey100,
                      textColor: canCancel ? AppColors.textSecondary : AppColors.grey400,
                      onTap: () {
                        if (canCancel) {
                          _cancelConfirmation();
                        } else {
                          ToastHelper.showWarning('확정취소는 미출근 상태일 때만 가능합니다');
                        }
                      },
                    );
                  },
                ),
              ),
            ],
          ],
        ],
      );
    for (final w in row.children) {
      if (w is Expanded) cells.add((child: w.child, flex: w.flex));
    }
    return AppModalFooter(
      child: LayoutBuilder(builder: (context, c) {
        final fits = TextLayout.fits(context, c.maxWidth, _footerCellMinWidth * cells.length);
        if (fits) return row;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 쌓을 때는 다음 행동이 위, 닫기가 맨 아래.
            for (var i = cells.length - 1; i >= 0; i--) ...[
              cells[i].child,
              if (i > 0) SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            ],
          ],
        );
      }),
    );
  }

  /// 하단 버튼 한 칸이 아이콘+이름을 한 줄로 담는 폭(글자 배율 1.0, 논리 px).
  static const double _footerCellMinWidth = 88;

  /// 전화 걸기
  Future<void> _makePhoneCall(String? phone) async {
    if (phone == null || phone.isEmpty) {
      ToastHelper.showWarning('전화번호가 없습니다');
      return;
    }
    
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    } else {
      if (mounted) ToastHelper.showInfo('전화: $phone');
    }
  }

  /// [ADMIN-DOC-REVIEW-UX] `승인` 탭 — 확정 조건을 모르거나 충족하지 않으면
  ///   서버를 부르지 않고 이유를 말한다.
  void _onApproveTap(ApprovalGate gate) {
    // 같은 checking/unknown 이라도 원인이 권한인지 서류인지에 따라 말이 다르다.
    final perm = _confirmPermission();
    switch (gate) {
      case ApprovalGate.ready:
        _updateStatus(AppStatus.confirmed);
      case ApprovalGate.denied:
        ToastHelper.showWarning(_noConfirmPermissionText);
      case ApprovalGate.checking:
        ToastHelper.showInfo(perm == PermissionCheck.unknown
            ? '확정 권한을 확인하고 있어요. 잠시만 기다려 주세요.'
            : '서류 상태를 확인하고 있어요. 잠시만 기다려 주세요.');
      case ApprovalGate.unknown:
        ToastHelper.showWarning(perm == PermissionCheck.error
            ? '확정 권한을 확인하지 못해 확정할 수 없어요. 잠시 후 다시 열어 주세요.'
            : '서류 상태를 불러오지 못해 확정할 수 없어요. 서류 확인에서 다시 불러와 주세요.');
      case ApprovalGate.blocked:
        ToastHelper.showWarning(
            _docReview?.approvalBlockText ?? '아직 확정할 수 없어요.');
    }
  }

  /// 거절도 서버(callableRejectApplication)는 확정과
  ///   같은 권한(canManageTo)을 본다. 승인과 **같은 권한 상태**를 따른다 —
  ///   모름·조회 실패에서 실행 가능한 빨간 버튼으로 두지 않는다.
  Widget _buildRejectButton() {
    final perm = _confirmPermission(listen: true);
    final open = perm == PermissionCheck.allowed;
    // 위험 행동은 채움·연한 빨강 바탕 없이 글자로 — 확정과 경쟁하지 않게.
    return _buildDialogButton(
      label: '거절',
      icon: Icons.cancel_outlined,
      bgColor: open ? Colors.transparent : AppColors.grey100,
      textColor: open ? AppColors.errorDark : AppColors.grey400,
      onTap: () => _onRejectTap(perm),
    );
  }

  void _onRejectTap(PermissionCheck perm) {
    switch (perm) {
      case PermissionCheck.allowed:
        _updateStatus(AppStatus.rejected);
      case PermissionCheck.denied:
        ToastHelper.showWarning(_noConfirmPermissionText);
      case PermissionCheck.unknown:
        ToastHelper.showInfo('확정 권한을 확인하고 있어요. 잠시만 기다려 주세요.');
      case PermissionCheck.error:
        ToastHelper.showWarning('확정 권한을 확인하지 못해 거절할 수 없어요. 잠시 후 다시 열어 주세요.');
    }
  }

  static const _noConfirmPermissionText =
      '확정·거절은 TO 관리 권한이 있는 관리자만 할 수 있어요.';

  /// 상태 업데이트
  Future<void> _updateStatus(String newStatus) async {
    if (widget.application == null || _isLoading) return;
    // [ADMIN-DOC-REVIEW-UX] 버튼이 열린 뒤 판정이 바뀌었을 수 있다(재조회 실패 등).
    if (newStatus == AppStatus.confirmed &&
        _approvalGate != ApprovalGate.ready) {
      _onApproveTap(_approvalGate);
      return;
    }
    // 거절도 서버는 canManageTo 를 본다.
    if (newStatus == AppStatus.rejected &&
        _confirmPermission() != PermissionCheck.allowed) {
      _onRejectTap(_confirmPermission());
      return;
    }
    setState(() => _isLoading = true);

    final actionText = newStatus == AppStatus.confirmed ? '확정' : '거절'; // presentation-ok: 확인창 동작 낱말(확정/거절) — 맥락 문장
    final adminUID = context.read<UserProvider>().currentUser?.uid;
    String? rejectReason;

    if (newStatus == AppStatus.confirmed) {
      // 승인
      final confirm = await DialogHelper.showConfirm(
        context,
        title: '지원자 확정',
        message: '${widget.user.name}님을 확정하시겠습니까?\n계약 대기 상태가 되고, 계약서를 보내 근무자가 동의해야 출근할 수 있어요.',
        confirmText: '확정',
        confirmColor: AppColors.brand,
        icon: Icons.check_circle,
        iconColor: AppColors.brand,
      );

      if (confirm != true || !mounted) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
    } else {
      // 거절 - 사유 선택
      rejectReason = await DialogHelper.showRejectReasonPicker(
        context,
        title: '지원자 거절',
        targetName: widget.user.name,
      );

      if (rejectReason == null || !mounted) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
    }

    if (!mounted) return;
    try {
      await _firestoreService.updateApplicationStatus(
        applicationId: widget.application!.id,
        // [CONFIRM-BUSINESSID] 확정 CF 는 businessId 가 없으면 invalid-argument 로
        //   거절한다. 지원서 자신의 사업장을 보낸다(거절 경로는 이 값을 쓰지 않는다).
        businessId: widget.application!.businessId,
        status: newStatus,
        confirmedBy: newStatus == AppStatus.confirmed ? adminUID : null,
        rejectedBy: newStatus == AppStatus.rejected ? adminUID : null,
        message: rejectReason,
      );

      if (mounted) {
        if (newStatus == AppStatus.confirmed) {
          setState(() => _isLoading = false); // _createContractAndSign 진입 가드 해제
          // 승인(canManageTo)과 계약 생성(canManageContract) 분리.
          // 승인은 이미 서버에서 완료됐으므로 그대로 성공 처리하고,
          // 계약 권한이 없을 때만 후속 계약 flow를 열지 않는다.
          if (!_canManageContract()) {
            final callback = widget.onStatusChanged; // pop 전에 캡처
            Navigator.pop(context);
            ToastHelper.showSuccess('확정되었습니다. 계약서를 보내야 근무자가 동의할 수 있어요.');
            callback?.call();
            return;
          }
          await _createContractAndSign();
        } else {
          Navigator.pop(context);
          ToastHelper.showSuccess('$actionText 처리되었습니다');
          widget.onStatusChanged?.call();
        }
      }
    } catch (e) {
      debugPrint('❌ 상태 업데이트 실패: $e');
      if (mounted) {
        setState(() => _isLoading = false);
        // 겹침 확인 미완료(OVERLAP_CHECK_INCOMPLETE · 확정 0)는 다시 시도하라고 말한다.
        ToastHelper.showError(overlapCheckIncompleteMessageOf(e) ?? actionErrorMessage(e, fallback: '$actionText 처리 중 오류가 발생했습니다'));
      }
    }
  }

  Future<void> _createContractAndSign() async {
    if (_isLoading) return; // 이중 탭 방지
    final app = widget.application!;
    final businessId = widget.businessId ?? widget.toItem?.to.businessId;

    if (businessId == null) {
      final callback = widget.onStatusChanged; // pop 전에 캡처
      Navigator.pop(context);
      ToastHelper.showSuccess('확정되었습니다. 계약서를 보내야 근무자가 동의할 수 있어요.');
      callback?.call();
      return;
    }

    setState(() => _isLoading = true); // 첫 번째 await 이전 설정으로 이중 탭 방지

    // 템플릿 선택 먼저 — 취소하면 계약 생성 중단
    if (!mounted) return;
    final templatePick = await ContractTemplateSelectorDialog.pick(
      context,
      businessId: businessId,
    );
    final articles = templatePick?.articles;
    if (!mounted) return;
    if (articles == null) {
      // [UI-2] 이 함수는 확정이 서버에서 끝난 뒤에만 불린다. 템플릿만 닫았을 때
      //   상세를 그대로 두면 '대기중'·확정 버튼이 남아 다시 누르게 된다 —
      //   계약 권한 없음 경로와 같이 닫고 알리고 목록을 새로 읽는다.
      final callback = widget.onStatusChanged; // pop 전에 캡처
      Navigator.pop(context);
      ToastHelper.showSuccess('확정되었습니다. 계약서를 보내야 근무자가 동의할 수 있어요.');
      callback?.call();
      return;
    }

    try {
    // 해당 지원서에 맞는 WorkDetailData 찾기
    // toItem이 없을 때는 app.toId로 Firestore에서 직접 조회
    List<WorkDetailData> workDetails;
    if (widget.toItem != null) {
      workDetails = widget.toItem!.workDetails;
      if (workDetails.isEmpty) {
        workDetails = await _firestoreService.getWorkDetails(widget.toItem!.to.id);
      }
    } else {
      final toId = app.toId ?? '';
      workDetails = toId.isNotEmpty
          ? await _firestoreService.getWorkDetails(toId)
          : [];
    }

    if (!mounted) return;

    if (workDetails.isEmpty) {
      setState(() => _isLoading = false);
      ToastHelper.showError('업무 정보를 불러올 수 없습니다');
      return;
    }

    final workDetail = WorkDetailHelper.contractWorkDetailFor(app, workDetails);
    if (workDetail == null) {
      setState(() => _isLoading = false);
      ToastHelper.showError('이 근무의 업무를 공고에서 찾지 못해 계약서를 만들지 못했어요.');
      return;
    }

      // [R6 J14] 못 읽음은 던진다(null = 사업장 문서 없음만) — 실패는 catch 의 '계약서 생성에 실패' 경고로(예전엔 실패도 계약서 없는 확정 성공 안내였다).
      final business = await _firestoreService.getBusinessByIdOrThrow(businessId);
      if (!mounted) return;

      if (business == null) {
        final callback = widget.onStatusChanged; // pop 전에 캡처
        Navigator.pop(context);
        ToastHelper.showSuccess('확정되었습니다. 계약서를 보내야 근무자가 동의할 수 있어요.');
        callback?.call();
        return;
      }

      // updateApplicationStatus 완료 후 Firestore에는 computedWorkEndDate가
      // 저장되지만 로컬 app 객체는 구버전이라 workEndDate가 null일 수 있음.
      // 서버에서 최신 데이터를 재조회해 contractEnd 공백 발급 버그를 방지.
      final freshAppDoc = await readApplicationFromServer(app.id);
      // 승인 처리 직후 문서가 삭제된 경쟁 상태 방어 (catch(e)로 에러 토스트 처리됨)
      if (!freshAppDoc.exists) throw Exception('지원서를 찾을 수 없습니다');
      // tryFromMap — 손상된 Firestore 문서에서 크래시 방지
      final freshApp = ApplicationModel.tryFromMap(freshAppDoc.data()!, freshAppDoc.id);
      if (freshApp == null) throw Exception('지원서 데이터가 손상되었습니다');

      // findOrCreateContract: 기존 번들 계약서가 있으면 슬롯 추가,
      // 없으면 신규 생성. 중복 방지 + 단기 번들링 처리.
      final contract = await ContractService().findOrCreateContract(
        application: freshApp,
        business: business,
        worker: widget.user,
        workDetail: workDetail,
        articles: articles,
        templateId: templatePick?.templateId, // [DEFECT1-TEMPLATE]
      );

      if (!mounted) return;

      // 항상 서명 화면으로 이동 — 사업주가 계약서 내용 확인 후 직접 날인
      final nav = Navigator.of(context, rootNavigator: true);
      final callback = widget.onStatusChanged; // pop 전에 캡처
      Navigator.pop(context);
      callback?.call();
      await nav.push(MaterialPageRoute(
        builder: (_) => ContractSignScreen(contract: contract, role: 'employer'),
      ));
    } catch (e) {
      debugPrint('❌ 계약서 생성 실패: $e');
      if (mounted) {
        // 승인(status=confirmed)은 이미 완료됐지만 계약서 생성에 실패한 경우.
        // showSuccess가 아닌 showWarning으로 사용자에게 계약서 미생성 사실을 알림.
        final callback = widget.onStatusChanged; // pop 전에 캡처
        Navigator.pop(context);
        ToastHelper.showWarning('확정은 완료됐지만 계약서 생성에 실패했습니다.\n계약서 탭에서 다시 시도해주세요.');
        callback?.call();
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 신분증 열람 요청 다이얼로그
  // [PII-B4-R1] 근로자 상세의 개별 신분증 열람 요청 진입점 제거.
  //   이 화면의 신분증 섹션은 이제 세무 identity 확인 하나만 다룬다.
  //   근로자 승인 기반 수동 요청은 지원자 목록의 일괄 요청 경로에 남아 있다.

  /// 확정 취소 (CONFIRMED / CONTRACT_PENDING 모두 처리)
  Future<void> _cancelConfirmation() async {
    if (widget.application == null) return;
    // 확정자 기능 — 부가 조회(_hasAttendance 등)가 끝난 뒤에만(기존과 같다).
    if (_auxLoading || _isLoading) return; // 중복 실행 방어
    // _isLoading 설정 누락 — _showCancelReasonPicker await 중 재진입 가능
    setState(() => _isLoading = true);

    final adminUID = context.read<UserProvider>().currentUser?.uid;

    final cancelReason = await _showCancelReasonPicker();
    if (cancelReason == null || !mounted) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    try {
      // [impl_59] 결과판 — 예전: 서비스가 사유 토스트를 띄운 뒤 false, 여기서 '확정 취소 처리 중 오류가 발생했습니다'가 그 사유를 덮었다.
      final cancel = await _firestoreService.cancelConfirmedApplicationWithResult(
        widget.application!.id,
        applyNoShowPenalty: false,
        canceledBy: adminUID,
        cancelReason: cancelReason,
      );

      if (mounted && cancel.success) {
        Navigator.pop(context, true);
        ToastHelper.showSuccess('확정이 취소되었습니다');
        widget.onStatusChanged?.call();
      } else if (mounted && !cancel.success) {
        // 결과 모름이면 부모 목록이 서버 상태를 다시 읽게 한다(취소됐을 수도 있다). 창은 그대로 둔다.
        if (cancel.outcomeUnknown) widget.onStatusChanged?.call();
        ToastHelper.showError(cancel.message);
      }
    } catch (e) {
      debugPrint('❌ 확정 취소 실패: $e');
      if (mounted) {
        ToastHelper.showError(actionErrorMessage(e, fallback: '확정 취소 중 오류가 발생했습니다'));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 확정취소 사유 선택 다이얼로그
  Future<String?> _showCancelReasonPicker() async {
    String? selectedReason;
    final customReasonController = TextEditingController();
    // ignore: unawaited_futures — result awaited below; controller disposed after

    final reasons = [
      '일정 변경',
      '인원 조정',
      '업무 취소',
      '근무자 요청',
      '기타',
    ];

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: Container(
              width: double.maxFinite,
              constraints: const BoxConstraints(maxWidth: 400),
              child: SingleChildScrollView(
                child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 헤더
                  Container(
                    padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
                    // 머리 = 중립(판정138 :52) — 빨강 채움 → 창 바탕 그대로 + 아래 선(같은 창 하단 버튼 칸 윗선과 같은 border).
                    //   아이콘 · 닫기 = textSecondary · 제목 = textPrimary · 부제 = textSecondary(DU264 흰 머리 꼴) · 글 · 배치 · 닫기 동작 그대로.
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: AppColors.border)),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.cancel_outlined,
                          color: AppColors.textSecondary,
                          size: ResponsiveHelper.iconSize(context, 24),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '확정 취소',
                                style: ResponsiveHelper.subtitleStyle(context).copyWith(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                '${widget.user.name}님',
                                style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.close,
                            color: AppColors.textSecondary,
                            size: ResponsiveHelper.iconSize(context, 24),
                          ),
                          onPressed: () {
                            FocusManager.instance.primaryFocus?.unfocus();
                            Navigator.pop(context);
                          },
                        ),
                      ],
                    ),
                  ),

                  // 사유 선택
                  Padding(
                    padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '취소 사유를 선택해주세요',
                          style: ResponsiveHelper.bodyStyle(context).copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 12)),

                        // 사유 목록
                        ...reasons.map((reason) => Padding(
                          padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
                          child: InkWell(
                            onTap: () => setDialogState(() => selectedReason = reason),
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: ResponsiveHelper.spacing(context, 12),
                                vertical: ResponsiveHelper.spacing(context, 12),
                              ),
                              // 고른 사유 = brand 짝(brandSurface 면 · brand 선 · 라디오) — 고르기는 손실 실행이 아니다(판정138 :52 · C2).
                              //   안 고른 줄(grey100 · grey300 · grey400) · 누를 때 동작 · 기타 입력 그대로.
                              decoration: BoxDecoration(
                                color: selectedReason == reason
                                    ? AppColors.brandSurface
                                    : AppColors.grey100,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: selectedReason == reason
                                      ? AppColors.brand
                                      : AppColors.grey300,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    selectedReason == reason
                                        ? Icons.radio_button_checked
                                        : Icons.radio_button_off,
                                    color: selectedReason == reason
                                        ? AppColors.brand
                                        : AppColors.grey400,
                                    size: ResponsiveHelper.iconSize(context, 20),
                                  ),
                                  SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                                  Text(
                                    reason,
                                    style: ResponsiveHelper.bodyStyle(context),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )),

                        // 기타 사유 입력
                        if (selectedReason == '기타') ...[
                          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                          TextField(
                            controller: customReasonController,
                            decoration: InputDecoration(
                              hintText: '취소 사유를 입력하세요',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: ResponsiveHelper.spacing(context, 12),
                                vertical: ResponsiveHelper.spacing(context, 12),
                              ),
                            ),
                            style: ResponsiveHelper.bodyStyle(context),
                            maxLines: 2,
                          ),
                        ],
                      ],
                    ),
                  ),

                  // 하단 버튼
                  Container(
                    padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: AppColors.border)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () {
                              FocusManager.instance.primaryFocus?.unfocus();
                              Navigator.pop(context);
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.grey600,
                              side: BorderSide(color: AppColors.grey300),
                              padding: EdgeInsets.symmetric(
                                vertical: ResponsiveHelper.spacing(context, 12),
                              ),
                            ),
                            child: const Text('취소'),
                          ),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: selectedReason != null
                                ? () {
                                    final reason = selectedReason == '기타' &&
                                            customReasonController.text.trim().isNotEmpty
                                        ? customReasonController.text.trim()
                                        : selectedReason;
                                    FocusManager.instance.primaryFocus?.unfocus();
                                    Navigator.pop(context, reason);
                                  }
                                : null,
                            // 마지막 '확정 취소' = 사유 반환 뒤 곧바로 취소 호출(다음 확인창 0) — 빨강 채움 유지 ·
                            //   대비만 error(흰 글 3.68) → errorDark(흰 글 6.57 · fixed_worker_management 해지 요청과 같은 교정). 비활성 조건 · 반환값 그대로.
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.errorDark,
                              foregroundColor: AppColors.textOnDark,
                              padding: EdgeInsets.symmetric(
                                vertical: ResponsiveHelper.spacing(context, 12),
                              ),
                            ),
                            // B(320·2.0)에서 '확정 취 / 소' 음절 분리 → 낱말 경계(공백)에서만 줄바꿈(TextLayout.keepWords · 판정199 :68).
                            //   글 크기 · 말줄임 · 한 줄 강제 · 단추 폭/배치 변경 0. 화면 읽기 이름 = 원문(semanticsLabel). 비활성 조건 · 반환값 · 채움 그대로.
                            child: Text(
                              TextLayout.keepWords('확정 취소'),
                              semanticsLabel: '확정 취소',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              ),
            ),
          );
        },
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 400)).then((_) {
      customReasonController.dispose();
    });
    return result;
  }

  /// 🆕 리뷰 작성 다이얼로그 열기
  Future<void> _openReviewDialog() async {
    if (_auxLoading || _isLoading) return;
    final app = widget.application;
    if (app == null || widget.businessId == null) return;
    // [impl_58] 실행 시점 재확인 — 권한이 확인되지 않으면 작성 폼을 열지 않는다(저장은 rules 가 거절한다).
    switch (_reviewPermission()) {
      case PermissionCheck.allowed:
        break;
      case PermissionCheck.denied:
        ToastHelper.showInfo(_WorkerDetailDialogState._noReviewPermissionText);
        return;
      case PermissionCheck.unknown:
        ToastHelper.showInfo('리뷰 권한을 확인하고 있어요. 잠시만 기다려 주세요.');
        return;
      case PermissionCheck.error:
        ToastHelper.showWarning('리뷰 권한을 확인하지 못했어요. 잠시 뒤 다시 시도해 주세요.');
        return;
    }

    final reviewer = context.read<UserProvider>().currentUser;
    if (reviewer == null) return;

    final now = AppClock.now();

    // 리뷰 기준 월: 단기는 실제 근무일, 장기는 직전 완료 달
    int reviewYear;
    int reviewMonth;
    if (app.isLongTermApplication) {
      // 장기: 당월 5일 이전이면 전달, 이후면 이번달
      if (now.month == 1) {
        reviewYear = now.year - 1;
        reviewMonth = 12;
      } else {
        reviewYear = now.year;
        reviewMonth = now.day < 5 ? now.month - 1 : now.month;
      }
    } else {
      reviewYear = app.workDate.year;
      reviewMonth = app.workDate.month;
    }

    final requestKey = ReviewRequestModel.generateKey(
      businessId: widget.businessId!,
      workerId: widget.user.uid,
      year: reviewYear,
      month: reviewMonth,
    );
    // [R6 J14] 결과형 — 못 읽으면 폼을 열지 않는다(자격 보류·기작성을 모른 채 빈 폼을 열지 않음).
    final requestRead = await MonthlyReviewService().loadReviewRequest(requestKey);
    if (requestRead case ApiFailure(:final error)) {
      if (mounted) ToastHelper.showWarning(ApiErrorCopy.title(error, subject: '리뷰 요청'));
      return;
    }
    final reviewRequest = requestRead.valueOrNull;

    // review_request가 있으면 해당 년/월로 보정 (CF 기준이 정확)
    if (reviewRequest != null) {
      reviewYear = reviewRequest.reviewYear;
      reviewMonth = reviewRequest.reviewMonth;
    }

    if (!mounted) return;

    // 급여 마감을 되돌린 달은 작성 폼을 열지 않는다(요청을 못 읽은 경우는 위에서 이미 멈췄다 · null = 요청 없음).
    if (reviewRequest?.isEligibilitySuspended == true) {
      ToastHelper.showInfo(MonthlyReviewService.eligibilitySuspendedMessage);
      return;
    }

    // 기작성 리뷰 확인: monthly_reviews 직접 조회 (review_requests.adminStatus 갱신 여부 무관)
    final reviewKey = MonthlyReviewModel.generateKeyForUser(
      businessId: widget.businessId!,
      targetUserId: widget.user.uid,
      year: reviewYear,
      month: reviewMonth,
    );
    final existingRead = await MonthlyReviewService().loadReviewById(reviewKey);
    if (!mounted) return;
    if (existingRead case ApiFailure(:final error)) {
      ToastHelper.showWarning(ApiErrorCopy.title(error, subject: '작성한 리뷰'));
      return;
    }
    final existingReview = existingRead.valueOrNull;

    if (existingReview != null) {
      await showMonthlyReviewViewDialog(context, review: existingReview);
      return;
    }

    // 실제 근무일 수: wageStatus confirmed/transferred 출근기록 건수
    // canManageTo-only 경로: callableGetAdminAttendances → callableGetWorkerReviewSummary
    // raw attendance 없이 count aggregate만 반환 (GPS/체크인 시간 등 미포함)
    int workDaysInMonth = 0;
    // [REVIEW-WORKER-SUMMARY] 정시·지각 — 모르면 null(작성창 `확인 불가`). 조회 실패도 모름이다.
    int? onTimeDays;
    int? lateDays;
    try {
      final yearMonthStr =
          '$reviewYear-${reviewMonth.toString().padLeft(2, '0')}';
      final cfResult = await AlfitApi.instance.stats.getWorkerReviewSummary({
        'businessId': widget.businessId!,
        'workerId': widget.user.uid,
        'yearMonth': yearMonthStr,
      });
      // 서버 v2 는 목록·알림과 같은 실근무 기준(노쇼·결근 제외)으로 센다.
      //   구 서버면 근무일만 오고 정시·지각은 모른다 — 근무일 전체를 정시로 추측하지 않는다.
      final summary = AttendanceModel.parseWorkerReviewSummary(cfResult);
      workDaysInMonth = summary.workDays;
      onTimeDays = summary.onTime;
      lateDays = summary.late;
    } catch (e) {
      debugPrint('❌ 근무일 조회 실패: $e');
    }
    if (!mounted) return;

    final result = await showMonthlyReviewDialog(
      context,
      reviewerId: reviewer.uid,
      reviewerName: reviewer.name,
      businessId: widget.businessId!,
      businessName: widget.toItem?.to.businessName ?? '',
      targetUserId: widget.user.uid,
      targetUserName: widget.user.name,
      reviewYear: reviewYear,
      reviewMonth: reviewMonth,
      workDaysInMonth: workDaysInMonth,
      normalAttendanceDays: onTimeDays,
      lateDays: lateDays,
      requestId: reviewRequest?.id,
    );

    if (result == true && mounted) {
      setState(() {
        _hasChanges = true;
        _hasWrittenReview = true;
      });
      widget.onStatusChanged?.call();
    }
  }

  /// 고정근무 관리 다이얼로그 열기
  void _openFixedWorkerManagement() {
    final businessId = widget.businessId ?? widget.application?.businessId;
    
    if (businessId == null) {
      ToastHelper.showError('사업장 정보를 찾을 수 없습니다');
      return;
    }

    // 루트 Navigator context를 팝 이전에 캡처 (pop 이후 context는 unmount됨)
    final rootNav = Navigator.of(context, rootNavigator: true);
    final onStatusChanged = widget.onStatusChanged;
    Navigator.pop(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(AdminScopedDialogs.openFixedWorkers(
        rootNav.context,
        targetBusinessId: businessId,
        businessIds: [businessId],
        onChanged: () {
          onStatusChanged?.call();
        },
      ));
    });
  }
}
