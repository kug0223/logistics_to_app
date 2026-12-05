part of 'worker_detail_dialog.dart';

// 근무자 상세 창 — 서류 확인·급여 정보·계약·신분증·세무 대조 구역(본 파일에서 옮김 · 동작 그대로)
extension _WorkerDetailSections on _WorkerDetailDialogState {
  Widget _buildApplicantDocumentReviewSection(BuildContext context) {
    final app = widget.application;
    final bizId = app?.businessId ?? widget.businessId;
    if (app == null || bizId == null || bizId.isEmpty) {
      return const SizedBox.shrink();
    }
    final r = _docReview;
    return _buildSection(
      context,
      title: '서류 확인',
      icon: Icons.assignment_ind_outlined,
      child: _docReviewLoading
          ? Padding(
              padding: EdgeInsets.symmetric(
                  vertical: ResponsiveHelper.spacing(context, 12)),
              child: const Center(
                  child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))),
            )
          : r == null
              // 실패를 '서류 없음'으로 말하지 않는다.
              // [ADMIN-DOC-REVIEW-UX] 모르면 승인도 닫혀 있다 — 여기서 다시 읽게 한다.
              ? Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: ResponsiveHelper.spacing(context, 8),
                  children: [
                    Text('서류 상태를 불러오지 못해 확정할 수 없어요.',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.grey600)),
                    TextButton(
                      onPressed: _loadApplicantDocumentReview,
                      child: Text('다시 불러오기',
                          style: ResponsiveHelper.smallStyle(context,
                              color: AppColors.brand)),
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // [ADMIN-DOC-REVIEW-UX] 확정 조건을 **먼저** 말한다 — 하단
                    //   `승인` 버튼이 따르는 바로 그 판정(matchingReadiness)이다.
                    _approvalStatusBanner(context, r),
                    SizedBox(height: ResponsiveHelper.spacing(context, 12)),
                    if (r.consentBlock != null) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.grey100,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(r.consentBlockLabel!,
                            style: ResponsiveHelper.smallStyle(context,
                                color: AppColors.textPrimary)),
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(context, 10)),
                    // 확정이 막힌 경우엔 위 배너가 이미
                    //   "누가 확인할 수 있는지"를 말한다 — 같은 문장을 두 번 쓰지 않는다.
                    ] else if (!r.canReviewDocuments && r.matchingReady) ...[
                      Text('서류를 확인하려면 TO 관리와 급여 관리 권한이 모두 필요합니다.',
                          style: ResponsiveHelper.smallStyle(context,
                              color: AppColors.grey600)),
                      SizedBox(height: ResponsiveHelper.spacing(context, 10)),
                    ],
                    _docRow(context, r, isId: true),
                    Padding(
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 10)),
                      child: const Divider(height: 1, thickness: 0.5),
                    ),
                    _docRow(context, r, isId: false),
                  ],
                ),
    );
  }

  /// [ADMIN-DOC-REVIEW-UX] 확정 조건 요약 — 하단 `승인` 과 같은 판정.
  ///
  ///   [PII-DOC-R1.5] 확정은 신분 확인만 본다. 급여계좌는 지급 단계의
  ///   문제이므로 확정을 막는 사유로 말하지 않는다.
  Widget _approvalStatusBanner(BuildContext context, ApplicantDocumentReview r) {
    // [E2-INVITE-NEXT-ACTION] 초대는 관리자가 확정하지 않는다 — 근로자가 수락한다.
    //   직접 지원의 `확정할 수 있어요` 문장을 초대 상세에 쓰지 않는다.
    final app = widget.application;
    final bool isInvite = app != null && app.status == AppStatus.invited;
    final deadline = isInvite ? app.effectiveInviteDeadline : null;
    final inviteExpired = deadline != null && !AppClock.now().isBefore(deadline);
    final ready = r.matchingReady && !inviteExpired;
    final String text;
    if (isInvite) {
      text = r.inviteNextActionText(
        expired: inviteExpired,
        deadlineLabel:
            deadline == null ? null : FormatHelper.formatDateTime(deadline),
      );
    } else if (ready) {
      // "확정할 수 있어요"는 확정 권한까지 있을 때만
      //   말한다 — 하단 승인이 회색인데 배너만 가능하다고 하면 위계가 어긋난다.
      final perm = _confirmPermission(listen: true);
      final String idLine;
      if (perm == PermissionCheck.allowed) {
        idLine = r.matchedAutomatically
            ? '신분증 정보가 자동 대조로 일치해 확정할 수 있어요.'
            : '신분증 확인이 끝나 확정할 수 있어요.';
      } else {
        final idFact = r.matchedAutomatically
            ? '신분증 정보가 자동 대조로 일치해요.'
            : '신분증 확인은 끝났어요.';
        final permLine = switch (perm) {
          PermissionCheck.unknown => '확정 권한을 확인하고 있어요.',
          PermissionCheck.error => '확정 권한을 확인하지 못했어요.',
          _ => '확정은 TO 관리 권한이 있는 관리자가 할 수 있어요.',
        };
        idLine = '$idFact\n$permLine';
      }
      text = r.okFor(isId: false)
          ? idLine
          : '$idLine\n급여계좌는 지급 전까지 확인하면 돼요.';
    } else {
      text = r.approvalBlockText ?? '아직 확정할 수 없어요.';
    }
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
      decoration: BoxDecoration(
        // [DU541] 확정 가능(정상)은 중립 띠 · 확정 불가(실제 주의)는 이 창의 대표 안내(E-NOTICE)로 둔다.
        color: ready ? AppColors.grey100 : AppColors.warningBg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(ready ? Icons.check_circle_outline : Icons.info_outline,
              size: ResponsiveHelper.iconSize(context, 16),
              color: ready ? AppColors.grey600 : AppColors.warningDark),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(text,
                style: ResponsiveHelper.smallStyle(context,
                    color: ready ? AppColors.textPrimary : AppColors.warningDark)),
          ),
        ],
      ),
    );
  }

  Widget _docRow(BuildContext context, ApplicantDocumentReview r,
      {required bool isId}) {
    final has = isId ? r.hasIdCard : r.hasBankbook;
    final ok = r.okFor(isId: isId);
    final canAct = r.canReviewDocuments && r.consentBlock == null && has;
    // 상태 글자색과 같은 판정 — 자동 대조 일치(낡지 않음)면 수동 확인은 선택이다.
    final manualNeeded =
        isId && !ok && !(r.matchedAutomatically && !r.idStale);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // [ADMIN-DOC-REVIEW-UX] 제목과 상태가 한 줄에 들어가지 않으면(좁은 폭·
        //   큰 글자) 상태가 줄을 바꾼다 — 잘리지 않는다.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: Text(isId ? '신분증' : '급여계좌 · 통장사본',
                  style: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.w600)),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            // 상태는 남은 폭의 2/5 까지 — Align 으로 그 칸의 오른쪽 끝에
            //   붙인다(그냥 두면 상태가 행 가운데에 떠 있었다).
            Flexible(
              flex: 2,
              child: Align(
                alignment: Alignment.topRight,
                child: Text(
                  // [DOC-APP-CLOSEOUT.10] 응답에 등록 기록이 없으면 '미등록'이 아니라 모름이다.
                  has ? r.labelFor(isId: isId) : (isId && !r.idPresenceKnown ? '확인 불가' : '미등록'),
                  textAlign: TextAlign.end,
                  style: ResponsiveHelper.smallStyle(context,
                      // 자동 대조 일치(`서류 정보 일치`)는
                      //   확정을 허용하는 상태다 — 위 배너가 초록인데 여기만
                      //   경고색이면 같은 사실을 두 색으로 말한다.
                      color: !has
                          ? AppColors.grey500
                          : ((ok || (isId && r.matchedAutomatically && !r.idStale))
                              ? AppColors.successDark
                              : AppColors.warningDark),
                      fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
        // 이 서류가 무엇에 쓰이는가 — 확정 조건인지, 지급 조건인지.
        Text(isId ? '근무 확정 전에 확인' : '급여 지급 전까지 확인',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500)),
        // 계좌 원문은 자격이 있을 때만 서버가 준다. 없으면 여기에도 없다.
        if (!isId && r.bankName != null) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          // [DEFECT1-ACCT] 계좌번호는 복호화·마스킹 값만 — 저장 암호문을 그대로 쓰지 않는다.
          Text('${r.bankName} · ${r.accountNumberMasked ?? '확인 불가'} · ${r.accountHolder ?? '-'}',
              key: const ValueKey('applicantReviewBankLine'),
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.grey600)),
        ],
        if (canAct) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          // [ADMIN-DOC-REVIEW-UX] Row + Spacer 는 360dp 에서 19·31px,
          //   320dp 에서 55·67px 넘쳐 `다시 등록 요청` 이 잘렸다(기기 실측).
          //   Wrap 은 자리가 모자라면 다음 줄로 보낸다 — 버튼이 사라지지 않는다.
          // [UI-3] 화면의 주된 행동은 하단 `확정` 이다. 서류 행동 셋은 같은 높이·
          //   모서리·테두리의 보조 행동으로 맞춘다(채움·그림자 반복 없음).
          //   수동 확인이 **확정 전에 필요한** 신분증일 때만 `확인 완료` 를 브랜드
          //   테두리로 드러낸다 — 자동 대조 일치·급여계좌는 선택 절차처럼 중립.
          Wrap(
            spacing: ResponsiveHelper.spacing(context, 8),
            runSpacing: ResponsiveHelper.spacing(context, 8),
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _docAction(context, isId ? '신분증 보기' : '통장사본 보기',
                  color: AppColors.textPrimary,
                  onPressed: () => _viewApplicantDocument(isId: isId)),
              if (!ok)
                _docAction(context, '확인 완료',
                    color: manualNeeded
                        ? AppColors.brand
                        : AppColors.textSecondary,
                    required: manualNeeded,
                    onPressed: () =>
                        _reviewApplicantDocument(isId: isId, ok: true)),
              _docAction(context, '다시 등록 요청',
                  color: AppColors.errorDark,
                  onPressed: () => _requestApplicantCorrection(isId: isId)),
            ],
          ),
        ],
      ],
    );
  }

  /// [UI-3] 서류 행동 한 칸 — 셋 모두 같은 높이(36)·모서리(8)·테두리.
  Widget _docAction(BuildContext context, String label,
      {required Color color,
      required VoidCallback onPressed,
      bool required = false}) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        minimumSize: const Size(0, 36),
        padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 12)),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        side: BorderSide(color: required ? AppColors.brand : AppColors.grey300),
      ),
      child: Text(label,
          style: ResponsiveHelper.smallStyle(context, color: color).copyWith(
              fontWeight: required ? FontWeight.w600 : FontWeight.w500)),
    );
  }

  /// 급여 정보 (확정자 + canManageWage 권한자만)
  Widget _buildPaymentInfo(BuildContext context) {
    // [SEC-01] 계좌 정보는 급여 담당 권한자만 열람 가능
    // [R6 J21·J20] 대상 사업장 급여 권한 · 네 상태 구독(통장사본 전용 gate 는 아래 그대로 · J24 보류).
    if (_targetPerm(Perm.manageWage, listen: true) != PermissionCheck.allowed) {
      return const SizedBox.shrink();
    }

    // [V3 BANKBOOK-SECURE-ACCESS] 통장사본 버튼 표시 조건:
    //   1) 확정(CONFIRMED) 지원서가 있어야 함
    //   2) documentAccessConsentGiven == true (V3) 또는 idCardConsentGiven == true (legacy)
    //   3) 통장사본 파일이 존재해야 함 (bankbookImagePath OR bankbookImageUrl)
    final app = widget.application;
    // [4J.0B] CONTRACT_PENDING은 CONFIRMED와 다름 — CF callableGetBankbookSignedUrl이
    // appStatus !== "CONFIRMED" 시 permission-denied 반환하므로 클라이언트도 동일하게 제한
    // confirmedStatuses.contains()는 contractPending을 포함하여 UI 버튼이 노출되지만 CF가 차단하는 불일치 수정
    final isConfirmedApp = app != null &&
        app.status == AppStatus.confirmed;
    // [V3] 통장사본은 documentAccessConsentGiven 전용 — idCardConsentGiven(legacy)는 신분증 접근만 허용
    // CF callableGetBankbookSignedUrl도 documentAccessConsentGiven만 검증하므로 UI와 일치시킴
    final hasConsent = app != null && app.documentAccessConsentGiven;
    final hasBankbookFile = widget.user.hasBankbookDocument;
    final canViewBankbook = isConfirmedApp && hasConsent && hasBankbookFile;

    return _buildSection(
      context,
      title: '급여 정보',
      icon: Icons.account_balance,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 목적별 reader 결과만 그린다. 예금주를 이름으로 대신 채우지 않는다
          //   (accountHolder 는 서버 저장값 — 정책 레지스트리 §4).
          ..._buildPayrollAccountRows(context),
          // [V3] 통장사본 보기 — bankbookImageUrl 직접 노출 금지, Signed URL 전용
          if (canViewBankbook) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _bankbookLoading ? null : _viewBankbook,
                icon: _bankbookLoading
                    ? SizedBox(
                        width: ResponsiveHelper.iconSize(context, 16),
                        height: ResponsiveHelper.iconSize(context, 16),
                        child: const CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(Icons.account_balance_wallet_outlined,
                        size: ResponsiveHelper.iconSize(context, 16)),
                label: Text(
                  _bankbookLoading ? '불러오는 중...' : '통장사본 보기',
                  style: ResponsiveHelper.bodyStyle(context),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// [CONSENT-R4b] '급여 정보' 계좌 줄 — 상태마다 다른 한 줄(같은 '-' 로 숨기지 않는다).
  List<Widget> _buildPayrollAccountRows(BuildContext context) {
    final r = _payrollAccount;
    if (r == null && !_payrollAccountLoading) {
      // [r4c] 명시 요청 버튼(48×48 이상) — 누르기 전에는 서버 호출 0.
      return [
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey('payrollAccountRequest'),
            onPressed: _loadPayrollAccount,
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            icon: Icon(Icons.account_balance_outlined, size: ResponsiveHelper.iconSize(context, 16)),
            label: Text('급여계좌 보기', style: ResponsiveHelper.bodyStyle(context)),
          ),
        ),
      ];
    }
    if (_payrollAccountLoading || r == null) {
      return [
        Padding(
          key: const ValueKey('payrollAccountLoading'),
          padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
          child: Text('급여계좌를 불러오는 중…',
              style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary)),
        ),
      ];
    }
    if (r.kind == WorkerPayrollAccountKind.ok) {
      return [
        _buildInfoRow(context, '은행', r.bankName ?? '-'),
        _buildInfoRow(context, '계좌번호', r.accountNumber ?? '-'),
        _buildInfoRow(context, '예금주', r.accountHolder ?? '-'),
      ];
    }
    return [
      Padding(
        key: ValueKey('payrollAccountStatus_${r.kind.name}_${r.reason ?? r.errorCode ?? ''}'),
        padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
        child: Text(TextLayout.keepWords(r.statusText ?? '지금은 계좌를 볼 수 없어요.'),
            semanticsLabel: r.statusText,
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary)),
      ),
      if (r.kind == WorkerPayrollAccountKind.error)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('payrollAccountRetry'),
            onPressed: _loadPayrollAccount,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text('다시 불러오기',
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.brand, fontWeight: FontWeight.w600)),
          ),
        ),
    ];
  }

  /// 근로계약서 섹션 (확정자만)
  Widget _buildContractStatusSection(BuildContext context) {
    return _buildSection(
      context,
      title: '근로계약서',
      icon: Icons.description_outlined,
      child: _buildContractContent(context),
    );
  }

  /// 계약 생성/서명은 canManageContract 전용 액션.
  /// 서버(callableGetContractsByBiz·callableFinalizeEmployerSignature)와 rules가
  /// 모두 canManageContract를 요구하므로 UI 진입도 동일 기준으로 정렬한다.
  /// BUSINESS_ADMIN은 UserProvider.can()이 항상 true.
  bool _canManageContract() => _targetPerm(Perm.manageContract) == PermissionCheck.allowed; // [R6 J21] 대상 사업장

  Widget _buildContractContent(BuildContext context) {
    final contract = _contract;

    if (contract == null && _contractReadFailed) {
      // [R6 J14] 못 읽은 것을 '계약서가 없습니다'(작성하기)로 말하지 않는다 — 다시 만들면 계약이 겹친다.
      return _buildReadFailedRow(context,
          message: '계약서 상태를 확인하지 못했어요', onRetry: _reloadContract);
    }

    if (contract == null) {
      // 승인/근무자 관리 권한만 있는 SUB_ADMIN에게
      // 계약서 작성 CTA를 노출하면 템플릿 선택·서명까지 진행 후 서버에서 거부된다.
      final canCreateBase = widget.isConfirmed &&
          widget.application != null &&
          (widget.toItem != null ||
              widget.application!.toId?.isNotEmpty == true);
      final canCreate = canCreateBase && _canManageContract();
      return Column(
        children: [
          Container(
            padding: ResponsiveHelper.cardPadding(context),
            decoration: BoxDecoration(
              color: AppColors.grey50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, color: AppColors.grey400, size: ResponsiveHelper.iconSize(context, 16)),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Text(
                  '계약서가 없습니다',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
                ),
              ],
            ),
          ),
          // 계약 권한 없는 관리자 안내 —
          // CTA 대신 요청 경로만 알린다 (별도 modal 없음).
          if (canCreateBase && !canCreate) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            Text(
              '계약서 발송 권한이 없습니다.\n계약 관리 권한이 있는 관리자에게 요청해주세요.',
              style:
                  ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
            ),
          ],
          if (canCreate) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            SizedBox(
              width: double.infinity,
              child: _buildDialogButton(
                label: '계약서 작성하기',
                icon: Icons.draw_outlined,
                bgColor: Theme.of(context).primaryColor.withValues(alpha: 0.08),
                textColor: Theme.of(context).primaryColor,
                onTap: _createContractAndSign,
              ),
            ),
          ],
        ],
      );
    }

    if (contract.status == ContractStatus.pendingEmployer) {
      return SizedBox(
        width: double.infinity,
        child: _buildDialogButton(
          label: '계약서 서명하기 (사업주)',
          icon: Icons.draw,
          bgColor: Theme.of(context).primaryColor.withValues(alpha: 0.08),
          textColor: Theme.of(context).primaryColor,
          onTap: () => _openExistingContractSign(contract),
        ),
      );
    }

    if (contract.status == ContractStatus.pendingWorker) {
      return Container(
        padding: ResponsiveHelper.cardPadding(context),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Icon(Icons.hourglass_top, color: AppColors.grey600, size: ResponsiveHelper.iconSize(context, 20)),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 근로자 응답 대기 — 관리자 할 일이 아니라 제목도 중립.
                  Text(
                    '근무자 서명 대기 중',
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  Text(
                    '근무자에게 서명 요청 알림이 발송되었습니다',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    if (contract.status == ContractStatus.completed) {
      return Container(
        padding: ResponsiveHelper.cardPadding(context),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Icon(Icons.verified, color: AppColors.grey600, size: ResponsiveHelper.iconSize(context, 20)),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Text(
              '계약서 서명 완료',
              style: ResponsiveHelper.bodyStyle(context).copyWith(
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
      );
    }

    // voided — 바깥 면 중립 + 작은 무효 표시 · 글 textPrimary(넓은 빨강 띠 0).
    //   [R6 J35] 작은 표시도 neutral 짝(grey100 원 · textSecondary 아이콘) — 같은 사건(무효) = 같은 톤(대표 12-04).
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            decoration: const BoxDecoration(color: AppColors.grey100, shape: BoxShape.circle),
            child: Icon(Icons.cancel_outlined, color: AppColors.textSecondary, size: ResponsiveHelper.iconSize(context, 20)),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Text(
            '계약 무효 처리됨',
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary),
          ),
        ],
      ),
    );
  }

  Future<void> _openExistingContractSign(EmploymentContractModel contract) async {
    var c = contract;

    // 조항 없는 구 계약서 → 서명 전에 템플릿 선택 유도
    if (c.articles.isEmpty) {
      final businessId = widget.businessId ?? widget.toItem?.to.businessId;
      if (businessId != null && mounted) {
        final templatePick = await ContractTemplateSelectorDialog.pick(
          context,
          businessId: businessId,
        );
        final articles = templatePick?.articles;
        if (articles == null || !mounted) return; // 취소 → 중단
        if (articles.isNotEmpty) {
          await ContractService().updateArticles(
            contractId: c.id,
            articles: articles,
            templateId: templatePick?.templateId, // [DEFECT1-TEMPLATE]
          );
          if (!mounted) return;
          c = c.copyWith(articles: articles);
        }
      }
    }

    if (!mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    Navigator.pop(context, _hasChanges);
    widget.onStatusChanged?.call();
    await nav.push(MaterialPageRoute(
      builder: (_) => ContractSignScreen(contract: c, role: 'employer'),
    ));
  }

  /// 신분증 섹션 (확정자만)
  Widget _buildIdCardSection(BuildContext context) {
    return _buildSection(
      context,
      title: '신분증',
      icon: Icons.badge,
      child: _buildIdCardContent(context),
    );
  }

  /// [PII-B4-R1] 세무 identity 확인 상태.
  ///
  ///   이 섹션이 답하는 질문은 하나다 — 소득신고에 쓸 등록 정보가
  ///   지금 제출된 신분증과 맞는가. 다이얼로그를 여는 것만으로 원본이
  ///   열리지 않는다(§22). 관리자가 [신분증 확인]을 누를 때만 연다.
  Widget _buildIdCardContent(BuildContext context) {
    final r = _taxReview;
    if (_taxReviewLoading && r == null) {
      return const Center(child: LoadingWidget());
    }
    final taxErr = _taxReviewError;
    if (r == null && taxErr != null) {
      // [R6 J14] 실패 종류대로 말하고 그 칸에서 다시 시도한다(다른 섹션은 그대로).
      return _buildReadFailedRow(context,
          message: ApiErrorCopy.title(taxErr, subject: '확인 상태'),
          onRetry: ApiErrorCopy.showsRetry(taxErr) ? _loadTaxIdentityReview : null);
    }
    if (r == null) {
      return Text('확인 상태를 불러오지 못했습니다. 다시 시도해주세요.',
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500));
    }
    if (!r.hasIdDocument) {
      return Text('신분증이 등록되어 있지 않습니다.',
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500));
    }

    final ok = r.state == TaxReviewState.reviewedOk;
    final color = ok ? AppColors.successDark : AppColors.warningDark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                size: 18, color: color),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Text(r.state.label,
                style: ResponsiveHelper.smallStyle(context,
                    color: color, fontWeight: FontWeight.w700)),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
        Text(r.state.description,
            style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500)),
        if (ok && r.reviewedAt != null) ...[
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Text('마지막 확인 ${FormatHelper.formatDateDot(r.reviewedAt!)}',
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400)),
        ],
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        SizedBox(
          width: double.infinity,
          child: _buildDialogButton(
            label: ok ? '다시 보기' : '신분증 확인',
            icon: Icons.badge_outlined,
            bgColor: Theme.of(context).primaryColor.withValues(alpha: 0.08),
            textColor: Theme.of(context).primaryColor,
            onTap: _openTaxIdentityReview,
          ),
        ),
      ],
    );
  }

  /// [§22·§23] 명시적 요청 시에만 원본을 열고, 등록 정보와 나란히 보여준다.
  Future<void> _openTaxIdentityReview() async {
    final r = _taxReview;
    final bizId = widget.application?.businessId ?? widget.businessId;
    if (r == null || bizId == null || bizId.isEmpty) return;

    String url;
    try {
      url = await TaxIdentityReviewService.idCardUrl(
        businessId: bizId,
        targetUid: widget.user.uid,
        expectedIdDocumentVersion: r.idDocumentVersion,
      );
    } catch (e) {
      debugPrint('❌ 신분증 열람 실패: $e');
      if (mounted) {
        ToastHelper.showError(e is FirebaseFunctionsException && e.code == ApiCode.aborted
            ? (e.message ?? '신분증이 변경되었습니다. 다시 시도해주세요.')
            : '신분증을 열지 못했습니다');
      }
      return;
    }
    if (!mounted || url.isEmpty) return;

    final decision = await DialogHelper.showSheet<String>(
      context,
      isScrollControlled: true,
      builder: (ctx) => _TaxIdentityReviewSheet(
        review: r, imageUrl: url,
        businessId: bizId, targetUid: widget.user.uid,
      ),
    );
    if (decision == null || !mounted) return;

    try {
      final res = await TaxIdentityReviewService.submit(
        businessId: bizId,
        targetUid: widget.user.uid,
        decision: decision,
        expectedIdDocumentVersion: r.idDocumentVersion,
        expectedTaxIdentityFingerprint: r.taxIdentityFingerprint,
      );
      if (!mounted) return;
      ToastHelper.showSuccess(res.correctionOpened
          ? '근로자에게 정보 수정을 요청했습니다'
          : '확인 완료했습니다');
      await _loadTaxIdentityReview();
    } catch (e) {
      if (!mounted) return;
      ToastHelper.showError(e is FirebaseFunctionsException && e.code == ApiCode.aborted
          ? (e.message ?? '정보가 변경되었습니다. 다시 확인해주세요.')
          : '확인 결과를 저장하지 못했습니다');
      debugPrint('❌ 세무 identity 확인 저장 실패: $e');
    }
  }

  Future<void> _loadTaxIdentityReview() async {
    final bizId = widget.application?.businessId ?? widget.businessId;
    if (bizId == null || bizId.isEmpty) return;
    if (mounted) setState(() => _taxReviewLoading = true);
    final r = await TaxIdentityReviewService.load(
        businessId: bizId, targetUid: widget.user.uid);
    if (!mounted) return;
    setState(() {
      // [R6 J14] 실패면 옛 값을 최신처럼 남기지 않는다(null) · 이유는 따로 둔다.
      _taxReview = r.valueOrNull;
      _taxReviewError = r.errorOrNull;
      _taxReviewLoading = false;
    });
  }

  /// [R6 J14] 한 칸 읽기 실패 — 그 칸만 '확인 불가' 문장 + 다시 시도(다른 섹션·본문은 그대로).
  Widget _buildReadFailedRow(BuildContext context,
      {required String message, VoidCallback? onRetry}) {
    return Row(
      children: [
        Icon(Icons.error_outline,
            color: AppColors.grey500, size: ResponsiveHelper.iconSize(context, 16)),
        SizedBox(width: ResponsiveHelper.spacing(context, 8)),
        Expanded(
          child: Text(message,
              style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary)),
        ),
        if (onRetry != null)
          TextButton(
            onPressed: onRetry,
            child: Text(ApiErrorCopy.retryLabel, style: ResponsiveHelper.smallStyle(context)),
          ),
      ],
    );
  }

  /// [R6 J14] 계약서 조회 — 실패는 [_contractReadFailed] 로 남기고 null(작성 CTA 로 읽히지 않게 그 칸이 따로 말한다).
  Future<EmploymentContractModel?> _readContract(ApplicationModel app) =>
      ContractService().getByApplication(app.id, businessId: app.businessId).then<EmploymentContractModel?>(
          (c) {
        _contractReadFailed = false;
        return c;
      }, onError: (Object e) { // err-ok: J14 선택 섹션(계약서)만 '확인 불가 · 다시 시도' — 작성하기 CTA 숨김 · 다른 섹션 보존
        debugPrint('⚠️ 근무자 상세 계약서 조회 실패: $e');
        _contractReadFailed = true;
        return null;
      });

  Future<void> _reloadContract() async {
    final app = widget.application;
    if (app == null) return;
    final c = await _readContract(app);
    if (!mounted) return;
    setState(() => _contract = c);
  }

  /// 공통 섹션 빌더
  Widget _buildSection(BuildContext context, {required String title, required IconData icon, required Widget child}) {
    // 구역 머리 막대(상태 · 행동을 말하지 않는 반복 장식) 제거 — 기능 아이콘 grey600(DU541b R5) · 제목 · 크기 · 읽기 순서 그대로.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: ResponsiveHelper.iconSize(context, 15), color: AppColors.grey600),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            // [ADMIN-DOC-REVIEW-UX] 큰 글자(2.0x)·좁은 폭에서 제목이 줄을
            //   바꾼다 — Flexible 이 없어 320dp 에서 70px 넘쳤다.
            Flexible(
              child: Text(
                title,
                style: ResponsiveHelper.subtitleStyle(context).copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        child,
      ],
    );
  }

  /// 라벨 칸 폭 — 가장 긴 라벨이 **지금 글자 배율로** 한 줄에
  ///   들어가는 폭과 기본 80 중 큰 값.
  ///
  ///   80 고정이었다. 320dp × 1.3 에서 `거주 지/역`, `지원 업/무` 처럼 글자 단위로
  ///   잘렸고, 411dp × 1.3 에서는 라벨이 칸을 꽉 채워 값과 붙었다. 모든 행이
  ///   같은 폭을 써야 값의 시작선이 맞으므로 행마다 재지 않고 기준 라벨로 잰다.
  ///   (이 화면 라벨은 모두 공백 포함 5자 이하다.)
  double _infoLabelWidth(BuildContext context, TextStyle style) {
    // Text 위젯은 DefaultTextStyle(테마 글꼴 등)에 style 을 합쳐 그린다 —
    //   같은 스타일로 재야 잰 폭과 그린 폭이 같다.
    final painter = TextPainter(
      text: TextSpan(
          text: '근무 시간',
          style: DefaultTextStyle.of(context).style.merge(style)),
      // 이 파일은 intl 을 import 해 `TextDirection` 이름이 겹친다 — 문맥 값을 쓴다.
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final measured = painter.width.ceilToDouble();
    painter.dispose();
    final base = ResponsiveHelper.spacing(context, 80);
    // 아주 큰 배율(2.0)에서 라벨이 값의 자리를 다 먹지 않게 화면 폭의 35% 로
    //   막는다. 그때는 라벨이 **단어 경계**(`근무`/`시간`)에서 줄을 바꾼다.
    final cap = MediaQuery.sizeOf(context).width * 0.35;
    final wanted = measured > base ? measured : base;
    return wanted > cap ? cap : wanted;
  }

  Widget _buildInfoRow(BuildContext context, String label, String value, {bool highlight = false}) {
    final theme = Theme.of(context);
    final labelStyle =
        ResponsiveHelper.bodyStyle(context, color: AppColors.grey500);
    return Padding(
      padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _infoLabelWidth(context, labelStyle),
            child: Text(
              label,
              style: labelStyle,
            ),
          ),
          // 라벨과 값 사이 간격 — 라벨이 칸을 다 써도 값과 붙지 않는다.
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              value,
              style: ResponsiveHelper.bodyStyle(
                context, 
                color: highlight ? theme.primaryColor : null,
              ).copyWith(
                fontWeight: highlight ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 하단 버튼
  Widget _buildDialogButton({
    required String label,
    required IconData icon,
    required Color bgColor,
    required Color textColor,
    required VoidCallback onTap,
    double verticalPadding = 12,
  }) {
    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: verticalPadding, horizontal: 4),
          // [COMMON-TEXT-LAYOUT.28] 예전엔 FittedBox 로 줄였다 — 사용자가 키운 글자까지 되돌려 작아졌다.
          //   글자는 그대로 두고, 한 줄에 다 안 들어가면 하단 바가 버튼을 쌓는다(_buildBottomButtons).
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: textColor),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
