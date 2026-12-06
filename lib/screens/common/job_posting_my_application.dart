part of 'job_posting_screen.dart';

// 공고 상세 — 내 지원 상태 카드 · 지원 하단 바 · 초대 수락/거절 · 지원 취소
extension _JobPostingMyApplication on _JobPostingScreenState {
  // ═══════════════════════════════════════════════════════════════════════════
  // 내 지원 상태 카드 (내 지원에서 진입 시)
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildMyApplicationSection(BuildContext context) {
    final app = widget.myApplication!;
    final contract = widget.myContract;
    final s = ResponsiveHelper.spacing(context, 16);

    // ── 상태별 표시 정보 결정 ──────────────────────────────────────────────
    String badgeLabel;
    Color badgeColor;
    Color badgeBgColor;
    String mainMessage;
    String? subMessage;
    bool showDateRow = false;
    bool showCancelAction = false;
    bool showContractAction = false;
    bool showInviteActions = false;

    // [R6-B J31/J32] 칩 문구·색 = 상태 표(근로자) 한 곳 — 화면은 상황 문장만 정한다.
    StatusPresentation chip(String s) => StatusPresentations.ofApplication(s, audience: StatusAudience.worker);
    StatusPresentation contractChip(ContractStatus s) => StatusPresentations.ofContract(s, audience: StatusAudience.worker);
    switch (app.status) {
      case AppStatus.pending: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
        badgeLabel  = chip(app.status).label;
        badgeColor  = chip(app.status).fg;
        badgeBgColor = chip(app.status).bg;
        mainMessage = '관리자가 지원 내용을 확인하고 있어요.\n확정되면 알려드릴게요.';
        showCancelAction = true;

      case AppStatus.contractPending: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
        if (contract == null) {
          // 근로자 표 '계약 진행 중' · brand 짝(PP-STATUS-PAIR).
          badgeLabel  = chip(app.status).label;
          badgeColor  = chip(app.status).fg;
          badgeBgColor = chip(app.status).bg;
          mainMessage = '채용이 결정되었어요.\n관리자가 계약서를 준비하고 있습니다.';
        } else {
          switch (contract.status) {
            case ContractStatus.pendingWorker: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
              // [J32 · A7 §5-25] 실제 서명할 일 = 근로자 계약 표 '서명 필요' warning(PP-MYAPPLICATIONS).
              badgeLabel  = contractChip(contract.status).label;
              badgeColor  = contractChip(contract.status).fg;
              badgeBgColor = contractChip(contract.status).bg;
              mainMessage = '계약서가 도착했어요.\n내용을 확인하고 서명해주세요.';
              showContractAction = true;
            case ContractStatus.pendingEmployer: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
              // [J31 · A7 §5-15] 근로자 계약 표 '계약서 준비 중' · brand.
              badgeLabel  = contractChip(contract.status).label;
              badgeColor  = contractChip(contract.status).fg;
              badgeBgColor = contractChip(contract.status).bg;
              mainMessage = '계약서 작성이 완료되었어요.\n관리자 서명을 기다리고 있습니다.';
            default:
              // 계약 완료(표 '계약 완료' · success).
              badgeLabel  = contractChip(ContractStatus.completed).label;
              badgeColor  = contractChip(ContractStatus.completed).fg;
              badgeBgColor = contractChip(ContractStatus.completed).bg;
              mainMessage = '계약이 완료되었어요.';
          }
        }

      case AppStatus.confirmed: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
        badgeLabel  = chip(app.status).label;
        badgeColor  = chip(app.status).fg;
        badgeBgColor = chip(app.status).bg;
        mainMessage = '근무가 확정되었습니다.';
        showDateRow = true;

      case AppStatus.rejected: // presentation-ok: J34 문구·색은 근로자 표 위임 · 이 분기는 거절 사유 문장만
        // [J34] 근로자 거절 표시 = 근로자 표('지원 종료' · neutral 짝) — 화면 손 분기 대신 표에 위임.
        final rejected = StatusPresentations.ofApplication(AppStatus.rejected, audience: StatusAudience.worker);
        badgeLabel  = rejected.short;
        badgeColor  = rejected.fg;
        badgeBgColor = rejected.bg;
        mainMessage = '이번 지원은 확정되지 않았어요.';
        if (app.rejectMessage?.isNotEmpty == true) {
          subMessage = app.rejectMessage;
        }

      case AppStatus.canceled: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
        badgeLabel  = chip(app.status).label;
        badgeColor  = chip(app.status).fg;
        badgeBgColor = chip(app.status).bg;
        mainMessage = _endReasonDetailText(app);

      case AppStatus.autoCanceled: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
        // 제안을 받아들여 접힌 지원은 취소가 아니다.
        //   판정은 cancelReason 하나로 한다(ApplicationModel.isReassignedAway).
        if (app.isReassignedAway) {
          // 사건 문장('다른 업무로 확정됨' · A7 §4 맥락 문장) — 색은 확정 짝(표 confirmed).
          badgeLabel  = '다른 업무로 확정됨';
          badgeColor  = chip(AppStatus.confirmed).fg;
          badgeBgColor = chip(AppStatus.confirmed).bg;
        } else {
          badgeLabel  = chip(app.status).label;
          badgeColor  = chip(app.status).fg;
          badgeBgColor = chip(app.status).bg;
        }
        mainMessage = _endReasonDetailText(app);

      case AppStatus.invited: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
        badgeLabel  = chip(app.status).label;
        badgeColor  = chip(app.status).fg;
        badgeBgColor = chip(app.status).bg;
        mainMessage = '새로운 근무 초대가 도착했어요.';
        showInviteActions = true;

      case AppStatus.expired: // presentation-ok: J31 칩 문구·색 = 근로자 표 위임 · 이 분기는 상황 문장만
        // [J31 · A7 §5-9] '초대 종료' → 표 '초대 만료'(neutral).
        badgeLabel  = chip(app.status).label;
        badgeColor  = chip(app.status).fg;
        badgeBgColor = chip(app.status).bg;
        mainMessage = '응답 기간이 지나 초대가 종료되었어요.';

      default:
        return const SizedBox.shrink();
    }

    // [12-06 표시 E] 맥락 이름은 내 지원 화면과 같은 공통 판정(StatusPresentations.workerApplicationContext).
    //   예전에는 이 카드만 내가 거절한 초대를 '지원 종료 · 확정되지 않았어요'로, 근무일 지난 계약 대기를
    //   '계약 진행 중'으로 보여 내 지원 화면과 말이 달랐다.
    final ctx = StatusPresentations.workerApplicationContext(app, AppClock.now());
    if (ctx != null) {
      badgeLabel = ctx.label;
      badgeColor = ctx.fg;
      badgeBgColor = ctx.bg;
      if (app.status == AppStatus.rejected) { // presentation-ok: 맥락 이름(공통 표) 뒤 상황 문장만 고름
        mainMessage = '초대를 거절했어요.';
        subMessage = null;
      } else if (app.status == AppStatus.contractPending) { // presentation-ok: 맥락 이름(공통 표) 뒤 상황 문장만 고름
        subMessage = '근무일이 지났지만 계약이 완료되지 않았어요.';
      }
    }

    // ── 날짜/시간 행 (CONFIRMED) ───────────────────────────────────────────
    Widget? dateRowWidget;
    if (showDateRow) {
      final days = ['월', '화', '수', '목', '금', '토', '일'];
      String dateStr;
      if (app.isLongTermApplication) {
        final start = app.desiredStartDate ?? app.workDate;
        final end   = app.actualResignDate ?? app.workEndDate;
        final startS = FormatHelper.formatDateCompact(start);
        dateStr = end != null
            ? '$startS ~ ${FormatHelper.formatDateCompact(end)}'
            : startS;
      } else {
        // [12-06 표시 F] 근무일은 KST 달력일 — 기기 시간대가 달라도 내 지원 화면과 같은 날짜.
        final dt = FormatHelper.toKstDate(app.workDate);
        dateStr = '${dt.month}월 ${dt.day}일(${days[dt.weekday - 1]})';
        if (app.startTime.isNotEmpty && app.endTime.isNotEmpty) {
          dateStr += ' · ${app.startTime}~${app.endTime}';
        }
      }
      dateRowWidget = Row(
        children: [
          const Icon(Icons.calendar_today_outlined,
              size: 13, color: AppColors.grey500),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              dateStr,
              style: ResponsiveHelper.smallStyle(context)
                  .copyWith(color: AppColors.grey700),
            ),
          ),
        ],
      );
    }

    // ── 레이아웃 ─────────────────────────────────────────────────────────────
    return Container(
      margin: EdgeInsets.only(top: s / 2),
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(s, s, s, s + 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 라벨 "내 지원"
          Text(
            '내 지원',
            // [DU466] 구역 이름표 grey400(1.88) → textSecondary.
            style: ResponsiveHelper.tinyStyle(context).copyWith(
              color: AppColors.textSecondary,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 10)),

          // 배지 + 메인 메시지
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeBgColor,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                // [DU466e] B 에서 '확 / 정되지' 처럼 낱말 안에서 끊겼다 — 낱말 사이에서만 줄바꿈(읽기는 원문).
                child: Text(
                  TextLayout.keepWords(mainMessage),
                  semanticsLabel: mainMessage,
                  style: ResponsiveHelper.smallStyle(context).copyWith(
                    color: AppColors.textPrimary,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),

          // 거절 메시지 (있을 때만)
          if (subMessage != null && subMessage.isNotEmpty) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text(
              // [DU466e] 거절 사유도 낱말 단위('맞지 않 / 아' 끊김).
              TextLayout.keepWords(subMessage),
              semanticsLabel: subMessage,
              style: ResponsiveHelper.tinyStyle(context)
                  // [DU466] 거절 안내 grey500(2.68) → textTertiary(보조 줄).
                  .copyWith(color: AppColors.textTertiary, height: 1.4),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],

          // 날짜/시간 (CONFIRMED)
          if (dateRowWidget != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            dateRowWidget,
          ],

          // 계약서 확인 버튼 (CONTRACT_PENDING + pendingWorker)
          if (showContractAction) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 14)),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _isContractSignOpening
                    ? null : _openContractSignFromDetail,
                icon: const Icon(Icons.draw_outlined, size: 16),
                label: Text(
                  _isContractSignOpening ? '열고 있습니다...' : '계약서 확인하기',
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.brand,
                  foregroundColor: AppColors.textOnDark,
                  disabledBackgroundColor: AppColors.grey200,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 12)),
                  textStyle: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],

          // 초대 수락/거절 버튼 (INVITED)
          if (showInviteActions) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: ElevatedButton(
                    onPressed: (_isAcceptingInvite || _isDecliningInvite)
                        ? null : _acceptInviteFromDetail,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brand,
                      foregroundColor: AppColors.textOnDark,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 10)),
                      textStyle: ResponsiveHelper.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    child: Text(_isAcceptingInvite ? '처리 중...'
                        // [R5.3B.1] 제안은 초대가 아니다 — 기존 지원을 대신한다.
                        : (widget.myApplication?.isAlternativeWorkOffer ?? false)
                            ? '제안 수락' : '초대 수락'),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: OutlinedButton(
                    onPressed: (_isAcceptingInvite || _isDecliningInvite)
                        ? null : _declineInviteFromDetailTap,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.grey600,
                      side: const BorderSide(color: AppColors.grey300),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 10)),
                      textStyle: ResponsiveHelper.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    child: Text(_isDecliningInvite ? '처리 중' : '거절'),
                  ),
                ),
              ],
            ),
          ],

          // 지원 취소 링크 (PENDING)
          if (showCancelAction) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            // [DU575] 일반 취소 진입 = 중립 textSecondary 밑줄 글(판정139 §4 544-11 · 내 지원 '취소' 진입과 같다) — errorDark 는 최종 취소 확인에만.
            GestureDetector(
              onTap: _isCancellingApplication ? null : _cancelApplicationFromDetailTap,
              child: Text(
                _isCancellingApplication ? '취소 처리 중...' : '지원 취소하기',
                style: TextStyle(
                  fontSize: 12,
                  color: _isCancellingApplication
                      ? AppColors.grey400 : AppColors.textSecondary,
                  decoration: TextDecoration.underline,
                  decorationColor: _isCancellingApplication
                      ? AppColors.grey400 : AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── 내 지원 진입 시 하단 바 ──────────────────────────────────────────────────

  Widget _buildApplicationBottomBar(BuildContext context) {
    final app = widget.myApplication!;
    final contract = widget.myContract;

    // CONTRACT_PENDING + 근로자 서명 필요 → "계약서 확인하기" sticky CTA
    if (app.status == AppStatus.contractPending &&
        contract?.status == ContractStatus.pendingWorker) {
      return SafeArea(
        top: false,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 16),
            vertical: ResponsiveHelper.spacing(context, 12),
          ),
          decoration: BoxDecoration(
            color: AppColors.surface,
            boxShadow: [
              BoxShadow(
                color: AppColors.shadow08, // [R6-B J38] 그림자 검정 0.08 = 토큰
                blurRadius: 12,
                offset: const Offset(0, -3),
              ),
            ],
          ),
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _isContractSignOpening
                  ? null : _openContractSignFromDetail,
              icon: const Icon(Icons.draw_outlined, size: 18),
              label: Text(
                _isContractSignOpening ? '열고 있습니다...' : '계약서 확인하기'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.brand,
                foregroundColor: AppColors.textOnDark,
                disabledBackgroundColor: AppColors.grey200,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                padding: EdgeInsets.symmetric(
                    vertical: ResponsiveHelper.spacing(context, 14)),
                textStyle: ResponsiveHelper.bodyStyle(context)
                    .copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ),
      );
    }

    // INVITED → "초대 수락" / "거절" sticky 버튼
    if (app.status == AppStatus.invited) {
      return SafeArea(
        top: false,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 16),
            vertical: ResponsiveHelper.spacing(context, 12),
          ),
          decoration: BoxDecoration(
            color: AppColors.surface,
            boxShadow: [
              BoxShadow(
                color: AppColors.shadow08, // [R6-B J38] 그림자 검정 0.08 = 토큰
                blurRadius: 12,
                offset: const Offset(0, -3),
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                flex: 2,
                // [CROSS-DOMAIN-R5.3D] 정보 접근과 수락 가능 여부를 분리한다.
                //   FULL/CLOSED/UNKNOWN이어도 초대 조건은 위에 그대로 보이고,
                //   여기 버튼만 잠긴다. 이유는 promise 카드가 말한다.
                child: ElevatedButton(
                  onPressed: (_isAcceptingInvite || _isDecliningInvite ||
                          !(_invitationProjection(postingLoaded: _to != null)
                                  ?.canAccept ??
                              true))
                      ? null : _acceptInviteFromDetail,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.brand,
                    foregroundColor: AppColors.textOnDark,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    padding: EdgeInsets.symmetric(
                        vertical: ResponsiveHelper.spacing(context, 14)),
                    textStyle: ResponsiveHelper.bodyStyle(context)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                  child: Text(_isAcceptingInvite ? '처리 중...'
                        // [R5.3B.1] 제안은 초대가 아니다 — 기존 지원을 대신한다.
                        : (widget.myApplication?.isAlternativeWorkOffer ?? false)
                            ? '제안 수락' : '초대 수락'),
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: OutlinedButton(
                  onPressed: (_isAcceptingInvite || _isDecliningInvite)
                      ? null : _declineInviteFromDetailTap,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.grey600,
                    side: const BorderSide(color: AppColors.grey300),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    padding: EdgeInsets.symmetric(
                        vertical: ResponsiveHelper.spacing(context, 14)),
                    textStyle: ResponsiveHelper.bodyStyle(context)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                  child: Text(_isDecliningInvite ? '처리 중...' : '거절'),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // CONFIRMED / PENDING / REJECTED / CANCELED / EXPIRED → 하단 CTA 없음
    return const SizedBox.shrink();
  }

  // ── cancelReason 사용자 메시지 ────────────────────────────────────────────

  // [12-05 상태값 전수] 이 화면에 있던 이유 사전 사본을 지웠다 — 사본은 canonical 보다 코드가
  //   적어(BLACKLISTED·USER_DELETED·BUSINESS_DELETED·RECRUIT_CLOSED 등) 같은 지원서가 화면마다
  //   다른 문장이 됐다. 문장은 `ApplicationModel.workerEndReasonSentence` 하나에서 온다.
  //   이 화면이 덧붙이는 것은 제안 수락 정리의 안심 한 줄뿐이다.
  String _endReasonDetailText(ApplicationModel app) {
    final base = app.workerEndReasonSentence;
    if (app.cancelReason == 'REASSIGNMENT_ACCEPTED') {
      return '$base\n이 정리는 노쇼로 기록되지 않았어요.';
    }
    return base;
  }

  // ── 내 지원 액션 핸들러 ───────────────────────────────────────────────────

  /// [I9 · impl_18] 확인 창이 먼저 떠도 터치 차단막은 **다음 프레임**에 덮인다 — 같은 프레임의 두 번째 탭이
  ///   창을 하나 더 띄우고 처리까지 한 번 더 갈 수 있다. 첫 await 전에 같은 화면·같은 잠금 묶음을 잠근다.
  Future<void> _cancelApplicationFromDetailTap() => ActionGuard.runVoid(
      ActionGuard.ownerKey('jobPosting._isCancellingApplication', this),
      () => _cancelApplicationFromDetail());
  Future<void> _declineInviteFromDetailTap() => ActionGuard.runVoid(
      ActionGuard.ownerKey('jobPosting._isDecliningInvite', this),
      () => _declineInviteFromDetail());

  Future<void> _cancelApplicationFromDetail() async {
    if (_isCancellingApplication) return;
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) { ToastHelper.showError('로그인이 필요합니다.'); return; }

    final confirmed = await DialogHelper.showCancelConfirm(
      context,
      title: '지원 취소',
      message: '지원을 취소할까요?',
    );
    if (!confirmed || !mounted) return;

    setState(() => _isCancellingApplication = true);
    try {
      final success = await _firestoreService.cancelApplication(
          widget.myApplication!.id, uid);
      // [12-06 감사9 A9-05] 결과 안내는 서비스가 한 번 한다(예전: '이미 거절된 지원서' 안내 뒤 '지원을 취소했어요'를 겹쳐 띄움).
      if (mounted && success) Navigator.pop(context, true);
    } catch (e) {
      debugPrint('❌ 지원 취소 오류: $e');
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '지원을 취소하지 못했어요.'));
    } finally {
      if (mounted) setState(() => _isCancellingApplication = false);
    }
  }

  Future<void> _openContractSignFromDetail() async {
    if (_isContractSignOpening || widget.myContract == null) return;
    setState(() => _isContractSignOpening = true);
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ContractSignScreen(
            contract: widget.myContract!,
            role: 'worker',
          ),
        ),
      );
      // 서명 여부와 무관하게 목록으로 돌아가 상태 새로고침
      if (mounted) Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => _isContractSignOpening = false);
    }
  }

  /// [DU575] 초대/제안 수락 확인창의 행동 두 개(취소 글자 단추 · 채운 주 행동) — 내 지원 화면 _acceptDialogActions 와 같은 배치.
  ///   큰 글자(배율>1.0)에서 반 칸에 든 주 행동 글이 낱말 안에서 끊겼다(내 지원 같은 확인창 320·2.0 · DU573 관측) —
  ///   공용 확인창 행동(DialogHelper F48-1 · StyledDialog SD4)과 같이 그때는 세로 전체 폭으로 쌓고 주 행동을 위에 둔다.
  ///   기본 배율(1.0)은 지금 가로 두 칸 그대로(셸 showCustom 이 행동마다 반 칸). 반환값 · 누를 때 동작은 각 단추가 그대로 가진다.
  List<Widget> _acceptDialogActions({required Widget cancel, required Widget accept}) {
    if (MediaQuery.textScalerOf(context).scale(1) <= 1.0) return [cancel, accept];
    return [
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [accept, SizedBox(height: ResponsiveHelper.spacing(context, 8)), cancel],
      ),
    ];
  }

  Future<void> _acceptInviteFromDetail() async {
    if (_isAcceptingInvite) return;
    // 첫 await(세무 축 조회) 전에 잠그고 처리 중으로 표시한다(예전: 확인창 뒤에야 잠금).
    //   (판정 계약 34: 수락 **동작** 안에서 meetsApplyPrerequisites 를 지난다 — 그래서 본문을 이 함수 안에 둔다.)
    setState(() => _isAcceptingInvite = true);
    try {
    final app = widget.myApplication!;

    // 이 화면의 수락은 R5.2 이후 **항상 실패**하고 있었다.
    //
    //   R5.2가 수락을 직접 지원과 같은 문턱에 올리면서(서류 준비 + 이 건에
    //   대한 동의) 내 지원내역 화면만 고쳤다. 공고 상세의 수락 버튼은
    //   applicationId만 보내 서버가 invalid-argument로 되돌려보냈다.
    //   DEV 실측: 400 "소득신고·급여처리 목적 서류 접근에 동의해야…"
    //
    //   같은 commitment를 만드는 버튼이므로 같은 조건을 쓴다.
    final isOffer = app.isAlternativeWorkOffer;
    final user = context.read<UserProvider>().currentUser;
    if (user == null) { ToastHelper.showError('로그인이 필요합니다.'); return; }
    final isFlex = _to?.isFlexType ?? true;
    // 상세를 여는 동안 미리 출발한 같은 조회를 쓴다(60초 안·성공일 때만 — 아니면 지금 다시 읽는다).
    //   판정은 그대로 — 최종 판단은 callableAcceptTOInvitation 이다.
    final acceptTax = await _takeTaxStatus();
    if (!mounted) return;
    if (!meetsApplyPrerequisites(user,
        isFlexType: isFlex, taxStatus: acceptTax)) {
      ToastHelper.showWarning('근무 확정을 위해 서류 등록이 필요합니다.');
      final ok = await ApplyPrerequisitesScreen.show(context, isFlexType: isFlex, taxStatus: acceptTax);
      if (!ok || !mounted) return;
    }

    final confirmed = await DialogHelper.showCustom<bool>(
      context,
      title: isOffer ? '다른 업무 제안 수락' : '초대 수락',
      icon: isOffer ? Icons.swap_horiz : Icons.check_circle_outline,
      // [DU575] 머리 아이콘 = grey600(판정139 §4 544-7 · 초대 · 제안 모두) — 확정 의미 초록을 확인창에 쓰지 않는다.
      iconColor: AppColors.grey600,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KeepWordsText(
            isOffer
                // 제안은 초대와 결과가 다르다 — 기존 지원이 접힌다는 것을 먼저 말한다.
                ? '수락하면 제안받은 업무로 확정되고, 기존 지원'
                    '${app.sourceWorkType != null ? "(${app.sourceWorkType})" : ""}'
                    // [R5.3D.1] 이력은 남는다 — 사라지는 것은 불이익이다.
                    "은 '다른 업무로 확정됨'으로 정리돼요.\n"
                    '이 정리는 노쇼로 기록되지 않아요.'
                : '이 근무 초대를 수락할까요?\n확정된 다른 근무와 시간이 겹치면 수락할 수 없어요. 수락이 완료되면 근무가 확정돼요.',
          ),
          const SizedBox(height: 12),
          DocumentAccessConsent.inviteCard(app.businessName),
        ],
      ),
      actions: _acceptDialogActions(
        cancel: TextButton(
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
          child: const Text('취소'),
        ),
        accept: ElevatedButton(
          // [DU575] 주 행동 = brand 채움 + 흰 글(판정139 §4 544-7 · 내 지원 수락 확인창 · 이 화면 아래 '초대 수락' 단추와 같다).
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.brand),
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
          // [DU575] 내 지원 확인창(.29-A1)과 같이 띄어쓰기에서만 줄바꿈 — 읽는 이름은 원문.
          child: Text(TextLayout.keepWords(isOffer ? '동의하고 제안 수락' : '동의하고 초대 수락'),
              semanticsLabel: isOffer ? '동의하고 제안 수락' : '동의하고 초대 수락',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textOnDark)),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isAcceptingInvite = true);
    try {
      // 내 지원내역 경로와 **같은** payload — 두 곳이 다른 것을 보내면 안 된다.
      await AlfitApi.instance.application.acceptTOInvitation({
        'applicationId': app.id,
        'documentAccessConsentGiven': true,
        'documentAccessConsentVersion': DocumentAccessConsent.inviteVersion,
      });
      if (!mounted) return;
      ToastHelper.showSuccess('수락했어요. 근무가 확정됐어요.');
      Navigator.pop(context, true);
    } on FirebaseFunctionsException catch (e) {
      // [impl_63] OVERLAP_CHECK_INCOMPLETE — 겹침 확인을 끝내지 못해 수락하지 않았다(확정 0) · 다시 시도 안내.
      if (mounted) ToastHelper.showError(inviteAcceptRejectMessageOf(e) ?? adminActionErrorMessage(e, fallback: '수락하지 못했어요.'));
    } catch (e) {
      if (mounted) ToastHelper.showError('수락하지 못했어요.');
    } finally {
      if (mounted) setState(() => _isAcceptingInvite = false);
    }
    } finally {
      // 확인창에서 물러남·전제조건 미충족 등 모든 끝에서 잠금을 푼다.
      if (mounted) setState(() => _isAcceptingInvite = false);
    }
  }

  Future<void> _declineInviteFromDetail() async {
    if (_isDecliningInvite) return;
    final confirmed = await DialogHelper.showDeclineInviteConfirm(context);
    if (!confirmed || !mounted) return;

    setState(() => _isDecliningInvite = true);
    try {
      // [INVITE-DECLINE-INTENT] 상태를 보여 준 뒤의 명시 거절임을 서버에 알린다.
      await AlfitApi.instance.application.declineTOInvitation({
        'applicationId': widget.myApplication!.id,
        'declineIntent': 'EXPLICIT',
      });
      if (!mounted) return;
      ToastHelper.showInfo('초대를 거절했어요.');
      Navigator.pop(context, true);
    } on FirebaseFunctionsException catch (e) {
      if (mounted) ToastHelper.showError(adminActionErrorMessage(e, fallback: '거절하지 못했어요.'));
    } catch (e) {
      if (mounted) ToastHelper.showError('거절하지 못했어요.');
    } finally {
      if (mounted) setState(() => _isDecliningInvite = false);
    }
  }
}
