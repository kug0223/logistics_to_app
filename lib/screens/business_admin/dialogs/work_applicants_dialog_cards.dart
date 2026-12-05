part of 'work_applicants_dialog.dart';

// 업무별 지원자 대화상자 — 지원자 카드·행동 버튼·배지·지원 시각. work_applicants_dialog.dart 에서 나눔(동작 동일).
extension _WorkApplicantsCards on _WorkApplicantsDialogState {
  /// 지원자 카드
  Widget _buildApplicantCard(BuildContext context, Map<String, dynamic> item, int index, {required bool isPending, WorkDetailModel? workOverride}) {
    final app = item['application'] as ApplicationModel;
    // ignore: unused_local_variable — 향후 확장용 (계약서 로직은 별도 메서드에서 _getWorkForApp 사용)
    final effectiveWork = workOverride ?? widget.work ?? _getWorkForApp(app);
    final user = item['user'] as UserModel?;
    final nameText = user?.name ?? app.applicantName ?? '이름 없음';
    final idCardStatus = _idCardStatusMap[user?.uid ?? ''] ?? 'none';
    // null = 로딩 전 / int = 로딩 완료 (0포함) → Wrap 조건부 포함으로 간격 오염 방지
    final weeklyCount = _weeklyWorkCountMap[user?.uid ?? ''];
    final isSelected = _selectedIds.contains(app.id);
    final isStarred = isPending && _starredIds.contains(app.id);
    final isNotificationTarget = widget.initialApplicationId != null && app.id == widget.initialApplicationId;

    Color cardBg = AppColors.textOnDark;
    Color cardBorder = AppColors.border;
    if (isNotificationTarget) {
      // 알림 딥링크로 진입한 지원자 — 파란 강조 (isSelected보다 우선)
      cardBg = Theme.of(context).primaryColor.withValues(alpha: 0.08);
      cardBorder = Theme.of(context).primaryColor;
    } else if (isSelected) {
      cardBg = Theme.of(context).primaryColor.withValues(alpha: 0.05);
      cardBorder = Theme.of(context).primaryColor;
    } else if (isStarred) {
      cardBg = AppColors.textOnDark;
      cardBorder = AppColors.border;
    } else if (!isPending) {
      // 확정은 완료된 사실 — 낮은 강조.
      //
      //   카드 전체 초록 tint 위에 초록 배지·초록 섹션 머리말이 겹쳐 같은
      //   사실을 세 번 말했다(D0: 반복 강조 축소 · 행당 강한 강조 제한 ·
      //   완료 정보 낮은 강조). tint 를 테두리로 낮춘다 — 배지 글자는
      //   그대로 둔다(상태를 색에만 의존하지 않는다).
      // '확정' 구획 제목이 이미 말한다 — 행마다 초록 테두리로 반복하지 않는다.
      cardBorder = AppColors.border;
    }

    // [R7-P1-2 DEVICE.1H.1] 표면은 `ApplicantRowSurface` 가 그린다 — 실제로
    //   렌더해 확인할 수 있어야 하기 때문이다. 강조 색 규칙은 이 화면이 그대로
    //   갖는다(알림 딥링크 강조·선택 alpha 가 홈 일자별과 다르다 — 통합하면
    //   한쪽 모양이 바뀐다).
    return ApplicantRowSurface(
      background: cardBg,
      border: cardBorder,
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: isPending
              ? (_isBatchMode
                  ? () => _toggleSelection(app.id)
                  : () => _showApplicantDetail(item))
              : () => _showApplicantDetail(item),
          borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 10)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 10),
              vertical: ResponsiveHelper.spacing(context, 8),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 신분증 선택모드 (확정자 전용)
                if (!isPending) ...[
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: _isIdCardSelectMode ? ResponsiveHelper.spacing(context, 28) : 0,
                    clipBehavior: Clip.hardEdge,
                    decoration: const BoxDecoration(),
                    child: _isIdCardSelectMode
                        ? Padding(
                            padding: EdgeInsets.only(right: ResponsiveHelper.spacing(context, 8)),
                            // 끝난 관계에는 새 신분증을
                            //   요청하지 않는다 — 선택 자체를 만들지 않는다.
                            child: IdCardHelper.isRequestable(idCardStatus) &&
                                    !_isEndedRelation(app)
                                ? AppCheckbox(
                                    value: _selectedIdCardUserIds.contains(user?.uid ?? ''),
                                    onTap: () => _toggleIdCardSelection(user?.uid ?? ''),
                                    activeColor: AppColors.brand,
                                    size: ResponsiveHelper.iconSize(context, 20),
                                  )
                                : AppCheckbox(
                                    value: true,
                                    enabled: false,
                                    size: ResponsiveHelper.iconSize(context, 20),
                                  ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],

                // 정보 영역 (전체 너비 사용)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 1줄: 순번 + 이름 + 성별·나이 | 배지/별
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                // 일괄선택 모드 선택 아이콘 (슬라이드인)
                                if (isPending) ...[
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    width: _isBatchMode ? ResponsiveHelper.spacing(context, 26) : 0,
                                    clipBehavior: Clip.hardEdge,
                                    decoration: const BoxDecoration(),
                                    child: _isBatchMode
                                        ? Padding(
                                            padding: EdgeInsets.only(right: ResponsiveHelper.spacing(context, 6)),
                                            child: AppCheckbox(
                                              value: isSelected,
                                              size: ResponsiveHelper.iconSize(context, 20),
                                            ),
                                          )
                                        : null,
                                  ),
                                ],
                                // [DU559] 순번 = 보조 14/1.45/400 textSecondary(13/700 grey400 — 흰 면 대비 미달 · 굵기 400/700 두 축).
                                Text(
                                  '$index.',
                                  style: AppTextStyles.roleSupport(),
                                ),
                                SizedBox(width: ResponsiveHelper.spacing(context, 5)),
                                Flexible(
                                  // [DU559 · PP-TYPOGRAPHY T3] 이름 = 카드 제목 17/1.3/700 textPrimary · 부가 식별(인력번호 · 성별 · 나이) = 보조 14/1.45/400 —
                                  //   둘 다 전문(말줄임 · 줄 제한 0 · 낱말 사이에서만 줄바꿈). Row → Wrap: 한 줄에 들어가면 이전처럼 이름 옆,
                                  //   안 들어가면 부가 식별이 이름 아래 줄로 내려간다(간격 4 그대로). 큰 글자에서도 사람 식별을 숨기지 않는다.
                                  child: Wrap(
                                    spacing: ResponsiveHelper.spacing(context, 4),
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      // [DU559] 이름 조판 = TextLayout.identity(이 앱의 이름 규칙 — 낱말 사이 · 띄어쓰기 없는 6자 이상 낱말은 가운데 한 곳에서만 줄바꿈) ·
                                      //   읽는 이름 = 원문(span semanticsLabel). Text.rich 라 Text 요소 바로 아래가 문단이다(NCG-N 의 renderObject<RenderParagraph>(find.text(이름)) 그대로).
                                      Text.rich(
                                        TextSpan(text: TextLayout.identity(nameText), semanticsLabel: nameText),
                                        style: AppTextStyles.roleCardTitle(),
                                      ),
                                      // [R7-PRE1A.1] 번호를 성별·나이와 같은 보조 줄에 둔다.
                                      //   이름만 있는 목록에서는 동명이인 두 줄이 똑같아 보인다.
                                      // [DIALOG-VISUAL-CLOSE] 보조 줄은 짧은 고정 폭으로 둔다.
                                      //   둘 다 Flexible 이면 남는 몫을 서로 돌려주지 않아 이름이
                                      //   행의 1/4 로 묶였다(Pixel 5: `QA 지…` 두 명을 구별 못 함).
                                      if (PersonLabel.secondary(
                                            user?.personNo,
                                            '${user?.gender ?? ''}'
                                            '${user?.age != null ? ' · ${user?.age}세' : ''}',
                                          ).isNotEmpty) ...[
                                        KeepWordsText(
                                          '(${PersonLabel.secondary(
                                            user?.personNo,
                                            '${user?.gender ?? ''}'
                                            '${user?.age != null ? ' · ${user?.age}세' : ''}',
                                          )})',
                                          style: AppTextStyles.roleSupport(),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // [DIALOG-VISUAL-CLOSE] 지원 시각은 2줄로 내렸다(아래 Wrap 첫 칸).
                          //   이 줄에서 `Expanded(이름)` 과 1:1 로 폭을 나눠 이름을 반으로 묶었다.
                          if (isPending) ...[
                            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                            GestureDetector(
                              onTap: () async {
                                final nowStarred = !_starredIds.contains(app.id);
                                // Optimistic update — 즉시 반영해 이중 탭 시 방향 뒤집힘 방지
                                setState(() {
                                  if (nowStarred) {
                                    _starredIds.add(app.id);
                                  } else {
                                    _starredIds.remove(app.id);
                                  }
                                });
                                try {
                                  await _firestoreService.updateApplicationFields(
                                    app.id,
                                    {'isStarred': nowStarred},
                                  );
                                } catch (e) {
                                  // 실패 시 UI 롤백
                                  if (mounted) {
                                    setState(() {
                                      if (nowStarred) {
                                        _starredIds.remove(app.id);
                                      } else {
                                        _starredIds.add(app.id);
                                      }
                                    });
                                    ToastHelper.showError('별 표시 저장에 실패했습니다');
                                  }
                                }
                              },
                              behavior: HitTestBehavior.opaque,
                              child: Padding(
                                padding: EdgeInsets.only(
                                  left: ResponsiveHelper.spacing(context, 6),
                                  top: ResponsiveHelper.spacing(context, 10),
                                  bottom: ResponsiveHelper.spacing(context, 10),
                                ),
                                child: Icon(
                                  isStarred ? Icons.star_rounded : Icons.star_border_rounded,
                                  size: ResponsiveHelper.iconSize(context, 18),
                                  color: isStarred ? AppColors.amber : AppColors.grey300,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      SizedBox(height: ResponsiveHelper.spacing(context, 5)),

                      // 2줄: 신뢰도 · 전화 · 주간횟수 · 평점
                      Wrap(
                        spacing: ResponsiveHelper.spacing(context, 5),
                        runSpacing: ResponsiveHelper.spacing(context, 3),
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // [R7-P1-2 DEVICE.1H.1] 큰 글자에서 넘치던 칸 — Wrap 안이라 줄바꿈된다.
                          // [DU559] 지원/초대 시각 = 보조 14/1.45/400 textSecondary(12 grey400 — 흰 면 대비 미달) · 말줄임 0 · 낱말 사이 줄바꿈.
                          KeepWordsText(
                            _relationTimeLabel(app),
                            style: AppTextStyles.roleSupport(),
                          ),
                          if (user?.effectivePhone != null && (user?.effectivePhone ?? '').isNotEmpty)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.phone, size: ResponsiveHelper.iconSize(context, 11), color: AppColors.grey400),
                                SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                                Text(
                                  FormatHelper.formatPhone(user?.effectivePhone ?? ''),
                                  style: AppTextStyles.roleSupport(),
                                ),
                              ],
                            ),
                          if (user != null && user.recentNoShowCount > 0)
                            _buildNoShowBadge(context, user.recentNoShowCount),
                          if (weeklyCount != null || _weeklyCountUnknown)
                            _buildWeeklyCountBadge(context, weeklyCount),
                          if (user != null && user.averageRating > 0)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.star, size: ResponsiveHelper.iconSize(context, 12), color: AppColors.amber),
                                SizedBox(width: ResponsiveHelper.spacing(context, 2)),
                                Text(
                                  user.averageRating.toStringAsFixed(1),
                                  style: AppTextStyles.roleSupport(),
                                ),
                              ],
                            ),
                        ],
                      ),

                      // 3줄: 배지 (리뷰·계약·신분증) — 확정자 전용
                      if (!isPending) ...[
                        SizedBox(height: ResponsiveHelper.spacing(context, 3)),
                        Wrap(
                          spacing: ResponsiveHelper.spacing(context, 4),
                          runSpacing: ResponsiveHelper.spacing(context, 3),
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            // [R7-P1-4 §11] 리뷰 배지 제거 — Day와 같은 이유.
                            //   확정자 전원에게 `리뷰미작성`이 붙어 근무 전
                            //   확정자·NO_SHOW-only에게도 없는 업무를 만들었고,
                            //   자격을 고쳐도 충원 판단에 쓰이는 정보가 아니다.
                            // [R7-P1-2 DEVICE.1E] lifecycle 을 먼저 말한다.
                            //   이 사람에 대한 나머지 배지는 전부 그 다음이다 —
                            //   끝난 관계인지 모른 채 `계약서 작성 필요`부터
                            //   읽으면 관리자는 없는 할 일을 먼저 본다.
                            // [R7-P1-2 DEVICE.1E.1] 라벨은 canonical 조합이
                            //   정한다 — 화면이 날짜 조건을 다시 쓰지 않는다.
                            if (staffingRelationLabel(app, _workApplicantsNow())
                                case final label?)
                              _buildRelationBadge(context, label,
                                  urgent: staffingRelationOf(app, _workApplicantsNow())
                                      .decisionPending),
                            _buildContractBadge(context, app,
                                isEnded: _isEndedRelation(app)),
                            //
                            //   종료된 관계에 `신분증 재요청 필요` 가 남아
                            //   있었다. 그 사람에게는 개별·선택·일괄 요청
                            //   경로가 모두 없다 — **행동이 없는데 행동을
                            //   요구하는 강조**만 남은 것이다.
                            //
                            //   요구형(none/expired/rejected = isRequestable)
                            //   만 내린다. 제출·승인 같은 **기록**은 그대로
                            //   둔다 — 그것은 과거 관계의 사실이고, 급여·
                            //   계약 정리에 필요한 정보다.
                            //   공용 IdCardHelper 문구를 전역으로 바꾸지 않는다.
                            if (!(_isEndedRelation(app) &&
                                IdCardHelper.isRequestable(idCardStatus)))
                              IdCardHelper.buildStatusBadge(
                                  context, idCardStatus),
                          ],
                        ),
                      ],

                      // 자기소개
                      if (app.applicationMessage?.isNotEmpty == true) ...[
                        SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: ResponsiveHelper.spacing(context, 8),
                            vertical: ResponsiveHelper.spacing(context, 4),
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.grey50,
                            borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 6)),
                          ),
                          child: Text(
                            app.applicationMessage!,
                            style: AppTextStyles.roleSupport(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],

                      // 장기 근무 정보
                      if (widget.toItem.to.isLongTerm && app.isLongTermApplication && app.workPeriodDisplay.isNotEmpty) ...[
                        SizedBox(height: ResponsiveHelper.spacing(context, 5)),
                        Row(
                          children: [
                            Icon(
                              Icons.date_range,
                              size: ResponsiveHelper.iconSize(context, 12),
                              color: app.desiredStartDate != null ? Theme.of(context).primaryColor : AppColors.grey500,
                            ),
                            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                            Flexible(
                              // 장기 희망/근무 기간 = 판단 16/1.5/400 textPrimary(이전 13 · w600 brand/grey600 · 한 줄 말줄임) · 낱말 사이 줄바꿈.
                              child: KeepWordsText(
                                app.desiredStartDate != null
                                    // [R7-P1-2 DEVICE.1] 근무 약속 날짜는 KST 달력이다.
                                    ? '희망: ${FormatHelper.formatDateShort(app.desiredStartDate!)}~'
                                        '${app.workEndDate != null ? " (${FormatHelper.formatDateShort(app.workEndDate!)}까지)" : ""}'
                                    : '장기: ${app.workPeriodDisplay}',
                                style: AppTextStyles.roleBody(),
                              ),
                            ),
                          ],
                        ),
                      ],

                      // 확정자 액션 버튼 (파트변경 / 계약서 작성 / 확정취소 or 고정근무 관리)
                      if (!isPending && !_isBatchMode) ...[
                        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                        _actionRow(
                          context,
                          primary: [
                            // [CROSS-DOMAIN-R5.3A] '파트변경' CTA 제거.
                            //   관리자 혼자 확정된 약속을 덮어쓰던 경로다.
                            //   업무를 옮기는 일은 제안이고 근로자가 수락해야
                            //   성립한다 — '다른 업무 제안'이 준비되면 돌아온다.
                            // 계약 미작성 시 개별 작성 버튼 — canManageContract 필수
                            // 끝난 관계에는 **현재 근무
                            //   계약서를 새로 만들라고 하지 않는다**. 이 버튼은
                            //   지금부터의 근로계약을 만드는 경로이고, 5일 전
                            //   종료된 약속에 그것을 붙이면 성립할 수 없는
                            //   약속을 권하는 것이다.
                            //   (이미 근무한 기간에 대한 사후 계약 정비가
                            //    필요한지는 이 Phase 가 정할 정책이 아니다 —
                            //    )
                            if (_canManageContract() &&
                                !_isEndedRelation(app) &&
                                _needsContractIssue(app))
                              _buildActionButton(
                                context,
                                label: '계약서 작성',
                                icon: Icons.description_outlined,
                                bgColor: AppColors.brand,
                                textColor: AppColors.textOnDark,
                                filled: true,
                                onTap: () => _createContractForConfirmedUser(item),
                              ),
                          ],
                          secondary: [
                            // [B-2] 장기근무자는 첫 출근 전에도 고정근무 관리 가능
                            if (widget.toItem.to.isLongTerm)
                              _buildActionButton(
                                context,
                                label: '고정근무 관리',
                                icon: Icons.settings,
                                bgColor: Colors.transparent,
                                textColor: AppColors.textSecondary,
                                // [B-3] item 전달 → 해당 근무자 uid로 자동 포커스
                                onTap: () => _openFixedWorkerManagement(item),
                              )
                            // 근무 이력 있는 단기 확정자 취소 버튼 숨김
                            else if (_canCancelConfirmation(app))
                              _buildActionButton(
                                context,
                                label: '확정취소',
                                icon: Icons.cancel_outlined,
                                bgColor: Colors.transparent,
                                textColor: AppColors.errorDark,
                                onTap: () => _cancelConfirmation(item),
                              ),
                          ],
                        ),
                        // [CROSS-DOMAIN-R5.3E.2] 확정 근로자 업무 변경 제안.
                        //
                        //   제안을 보냈다고 근무가 바뀌지 않는다. 그래서 이 줄은
                        //   확정 뱃지·스케줄을 건드리지 않고, 보낸 뒤에는
                        //   '변경 확인 대기'로만 바뀐다 — B로 확정된 것처럼
                        //   보이면 관리자가 실제 인력 상황을 잘못 읽는다.
                        if (!widget.toItem.to.isLongTerm &&
                            _canManageTo() &&
                            _canProposeReassignment(app)) ...[
                          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                          Align(
                            alignment: Alignment.centerRight,
                            child: _pendingReassignmentOf(app) != null
                                ? _buildActionButton(
                                    context,
                                    label: '변경 제안 철회',
                                    icon: Icons.hourglass_top,
                                    bgColor: Colors.transparent,
                                    textColor: AppColors.textSecondary,
                                    onTap: () => _cancelReassignment(app),
                                  )
                                : _buildActionButton(
                                    context,
                                    label: '근무 변경 제안',
                                    icon: Icons.swap_horiz,
                                    bgColor: Colors.transparent,
                                    textColor: AppColors.textSecondary,
                                    onTap: () =>
                                        _showConfirmedReassignmentSheet(item),
                                  ),
                          ),
                        ],
                      ],

                      // 대기 중 액션 버튼 (파트변경 / 거절 / 승인)
                      // [4J.0B] 거절: 항상 허용(PENDING 정리 목적), 승인: canApprovePending만 허용
                      // isClosed 통합 가드 제거 — isManualClosed TO에서도 거절 허용하기 위함
                      if (isPending && !_isBatchMode &&
                          _canManageTo()) ...[
                        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                        _actionRow(
                          context,
                          secondary: [
                            // [CROSS-DOMAIN-R5.3A] '파트변경' CTA 제거 (대기자 경로).
                            //   PENDING 지원자의 지원 조건을 동의 없이 덮어썼다.
                            // [CROSS-DOMAIN-R5.3B] 그 자리를 '다른 업무 제안'이 대신한다.
                            //   관리자는 바꾸지 않는다 — 제안하고, 근로자가 고른다.
                            //   제안할 다른 업무가 실제로 있을 때만 띄운다.
                            if (_offerableWorkDetails(app).isNotEmpty) ...[
                              _buildActionButton(
                                context,
                                label: '다른 업무 제안',
                                icon: Icons.swap_horiz,
                                bgColor: Colors.transparent,
                                textColor: AppColors.textSecondary,
                                onTap: () => _showAlternativeWorkOfferSheet(item),
                              ),
                            ],
                            _buildActionButton(
                              context,
                              label: '거절',
                              icon: Icons.close,
                              bgColor: Colors.transparent,
                              textColor: AppColors.errorDark,
                              onTap: () => _rejectApplication(item),
                            ),
                          ],
                          primary: [
                            if (widget.toItem.to.canApprovePending)
                              _buildActionButton(
                                context,
                                label: '확정',
                                icon: Icons.check,
                                bgColor: AppColors.brand,
                                textColor: AppColors.textOnDark,
                                filled: true,
                                onTap: () => _approveApplication(item),
                              ),
                          ],
                        ),
                        // [4J.1] FULL/TIME_EXPIRED 힌트 — 승인 버튼이 숨겨진 이유 안내
                        if (!widget.toItem.to.canApprovePending) ...[
                          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                          // [DU559] 확정이 막힌 이유 = 판단 정보 16/1.5/400 textPrimary(13 grey500 — 확정 버튼이 없는 이유가 가장 흐렸다).
                          // FULL 만 원인을 말한다. 그 밖(만료 · 서버 마감 · 장기 게시/지원 마감)은 이 분기에서
                          //   원인을 가르지 않으므로 확인하지 않은 원인을 단정하지 않는 표시 fallback — guard · 권한 · 기한 계산 · canApprovePending 그대로.
                          KeepWordsText(
                            widget.toItem.to.isFull
                                ? '정원이 모두 차서 추가로 확정할 수 없어요.'
                                : '지금은 추가로 확정할 수 없어요.',
                            style: AppTextStyles.roleBody(),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 행 버튼 줄 — 보조·위험은 왼쪽(줄을 넘길 수 있음), 주요 채움은 오른쪽 끝.
  ///   인력 현황(_actionRow)과 같은 배치. 보조가 없어도 주요 버튼 자리는 같다.
  Widget _actionRow(BuildContext context,
      {List<Widget> secondary = const [], List<Widget> primary = const []}) {
    // [DU527a] 인력 현황(O002 · DU517)과 같은 배치 — 두 묶음이 한 줄에 들어가면 보조 왼쪽 · 주요 오른쪽 끝,
    //   안 들어가면 묶음째 아래 줄로 내린다(오른쪽 맞춤). 이전 Row는 주요가 넓으면 보조 칸이 눌렸다.
    final secondaryWrap = Wrap(
      spacing: ResponsiveHelper.spacing(context, 4),
      runSpacing: ResponsiveHelper.spacing(context, 4),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: secondary,
    );
    if (primary.isEmpty) {
      return SizedBox(width: double.infinity, child: secondaryWrap);
    }
    return SizedBox(
      width: double.infinity,
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        spacing: ResponsiveHelper.spacing(context, 8),
        overflowSpacing: ResponsiveHelper.spacing(context, 6),
        overflowAlignment: OverflowBarAlignment.end,
        children: [
          secondaryWrap,
          Wrap(
            spacing: ResponsiveHelper.spacing(context, 8),
            runSpacing: ResponsiveHelper.spacing(context, 6),
            alignment: WrapAlignment.end,
            children: primary,
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton(
    BuildContext context, {
    required String label,
    required IconData icon,
    required Color bgColor,
    required Color textColor,
    required VoidCallback onTap,
    bool filled = false,
  }) {
    final effectiveBg = filled ? bgColor : Colors.transparent;
    final effectiveText = filled ? AppColors.textOnDark : textColor;
    return Material(
      color: effectiveBg,
      borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
        child: Container(
          // [DU527a] 받는 자리 — 인력 현황(O002 _actionButton)과 같은 여백: 주요 16×15.5 · 글자 행동 12×14.
          //   화면 폭 배율을 곱하지 않는다(곱하면 390 미만에서 48 아래로 내려간다). 모양 · 글자 크기는 그대로.
          // [DU527a r2] 이 창의 글자 줄 높이는 19 라 여백만으로는 글자 행동이 47 이었다(r1 TA) — 최소 높이 48 을 명시한다.
          //   alignment 는 주지 않는다(Wrap 안에서 가로로 늘어난다 — O002 :2492 주석). 주요(50)는 그대로.
          // 채움(확정 · 계약서 작성) 좌우 여백 16 → 12(글자 행동과 같은 폭 여백) — 채움 면적만 줄인다(이름보다 시선을 끌던 무게).
          //   높이(상하 15.5 · 주 버튼 최소 52 — Standards :1503) · brand 채움 · 흰 글 · 오른쪽 자리 · 48/hit 그대로(새 색 · 공용 버튼 0). O002 _actionButton(16×15.5)과는 갈린다(V11 후보).
          constraints: filled ? null : const BoxConstraints(minHeight: 48),
          padding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: filled ? 15.5 : 14,
          ),
          // 채움이 아닌 버튼(보조·위험)은 테두리 없이 글자로 —
          //   반복 명단에서 상자 세 개가 모두 시선을 끌었다(UI-1 사용자 의견).
          decoration: null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: ResponsiveHelper.iconSize(context, 13), color: effectiveText),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              // [DU559] 행동 글 = 조작 16/1.3/700(색 = effectiveText 그대로). 좁고 큰 글자에서는 낱말 사이에서 줄을 바꾼다(Row 넘침 0).
              Flexible(
                child: KeepWordsText(
                  label,
                  style: AppTextStyles.roleAction(color: effectiveText),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

/// 리뷰 작성 여부 배지

  /// [R7-P1-2 DEVICE.1E.1] 근무 관계의 primary lifecycle 배지.
  ///
  ///   문구는 `staffingRelationLabel` 이 정한다 — FixedWorker 관리·Home
  ///   만료 화면이 이미 쓰는 말이다. 같은 사람의 같은 사실을 화면마다
  ///   다른 단어로 부르지 않는다.
  ///
  ///   [urgent] 는 **할 일이 남은** 상태다(만료+미결정). 끝난 이력과 같은
  ///   회색으로 적으면 그 일이 없는 것처럼 읽힌다.
  Widget _buildRelationBadge(BuildContext context, String label,
      {bool urgent = false}) {
    final color = urgent ? AppColors.warningDark : AppColors.grey600;
    final bg = urgent ? AppColors.warningBg : AppColors.grey100;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 5),
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      // [DU559] 상태 배지 = 14/1.3/700(색 그대로 · 낱말 사이 줄바꿈).
      child: KeepWordsText(
        label,
        style: AppTextStyles.roleBadge(color: color),
      ),
    );
  }

/// 계약서 상태 배지 (확정자 전용)
  Widget _buildContractBadge(BuildContext context, ApplicationModel app,
      {bool isEnded = false}) {
    final appId = app.id;
    final status = _contractStatusMap.statuses[appId];
    final String label;
    final Color color;
    final Color bgColor;
    // [REISSUE-RECOVERY] 조회하지 못한 건은 **모른다고 말한다.**
    //   `계약서 작성 필요`로 적으면 있는 계약을 또 만들러 간다.
    if (_contractStatusMap.isUnresolved(appId)) {
      label = '계약 상태 확인 불가';
      color = AppColors.grey600;
      bgColor = AppColors.grey100;
    } else if (status == null || status.isEmpty) {
      // 계약 미작성은 실패가 아니라 **지금 할 수 있는 다음 일**이다.
      //   red는 NO_SHOW·무효처럼 실제로 잘못된 것에 남긴다.
      // 다만 끝난 관계에서는 그 `다음 일`이 없다.
      //   같은 사실(계약서가 없다)을 **요구**가 아니라 **기록**으로 적는다.
      // [DIALOG-VISUAL-CLOSE] `작성 필요`는 버튼과 같은 판정(_needsContractIssue)일 때만.
      //   노쇼·결근 근무일·좌석 반납에도 붙어 할 수 없는 일을 권했다(Pixel 5 10-23 관찰).
      if (isEnded) {
        label = '계약서 미작성';
      } else if (_needsContractIssue(app)) {
        label = '계약서 작성 필요';
      } else if (app.isContractIssuable &&
          _contractBlockedAppIds == null &&
          ContractAttendanceGate.attendanceDocId(app) != null) {
        label = '근태 확인 필요';
      } else {
        label = '계약 대상 아님';
      }
      final actionable = label == '계약서 작성 필요';
      color = actionable ? AppColors.warningDark : AppColors.grey600;
      bgColor = actionable ? AppColors.warningBg : AppColors.grey100;
    } else {
      switch (status) {
        // [R6 J31/J32 · A7 §5-14·24] 계약 상태 = 계약 표(관리자) 짧은 문구 · 색 짝
        //   ('관리자 서명' warning · '서명 대기' brand(J36) · '완료' success).
        case 'pending_employer':
        case 'pending_worker':
        case 'completed':
          final p = StatusPresentations.ofContractRaw(status);
          label = p.short;
          color = p.fg;
          bgColor = p.bg;
        case 'voided': // [R6 J35] 무효 = 지난 사건 → 표 neutral(대표 12-04 · 위험색은 지금 처리할 문제에만)
          final v = StatusPresentations.ofContract(ContractStatus.voided);
          label = v.label;
          color = v.fg;
          bgColor = v.bg;
        default:
          label = '계약중';
          color = AppColors.grey600;
          bgColor = AppColors.grey100;
      }
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 5),
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      // [DU559] 상태 배지 = 14/1.3/700(색 그대로 · 낱말 사이 줄바꿈).
      child: KeepWordsText(
        label,
        style: AppTextStyles.roleBadge(color: color),
      ),
    );
  }

  // 노쇼 팩트 배지 (신뢰도 점수 대체 — 5A.2A)
  Widget _buildNoShowBadge(BuildContext context, int count) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: AppColors.errorBg,
        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.warning_amber_rounded,
              size: ResponsiveHelper.iconSize(context, 10),
              color: AppColors.error),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          // [DU559] 노쇼 사실 배지 = 14/1.3/700(error 그대로) · 좁고 큰 글자에서 낱말 사이 줄바꿈(Row 넘침 0).
          Flexible(
            child: KeepWordsText(
              '최근 90일 노쇼 $count회',
              style: AppTextStyles.roleBadge(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
  }

  /// 이번 주 근무 횟수 배지 — 참고 정보다.
  ///
  /// null = 데이터 미로드, 0 = 이번 주 미근무.
  /// [R7-P1-PRODUCT §13] 색으로 등급을 매기지 않는다. 숫자가 사실이고,
  /// 그 사실을 어떻게 볼지는 관리자가 정한다.
  Widget _buildWeeklyCountBadge(BuildContext context, int? count) {
    // [R6 J14] null + 읽기 실패 = '주 확인 불가'(0회로 단정하지 않는다) · null + 로딩 전 = 그리지 않음.
    if (count == null && !_weeklyCountUnknown) return const SizedBox.shrink();

    final Color color;
    final Color bgColor;
    final IconData icon;

    // [R7-P1-PRODUCT §13] green/blue/orange 4단계 의미색을 쓰고 있었다.
    //
    //   주N회는 **빈도 사실**이지 상태가 아니다. 색 계약(§14)에 비춰 보면
    //   셋 다 오용이다 — green은 확정/성공, blue는 action/selection,
    //   orange는 지금 처리 가능한 미완료다. 주2회가 성공은 아니고,
    //   주3회가 누를 것도 아니며, 주5회가 처리할 일도 아니다.
    //
    //   한 카드에 strong color가 여러 개면 정작 눌러야 하는 것이 묻힌다.
    //   숫자 자체가 이미 정보를 담으므로 색을 빼고 참고 정보로 내린다.
    color = AppColors.grey600;
    bgColor = AppColors.grey100;
    icon = count == 0
        ? Icons.calendar_today_outlined
        : Icons.calendar_today;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 6),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(context, 8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 10), color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Text(
            count == null ? '주 확인 불가' : '주$count회',
            style: AppTextStyles.roleBadge(color: color),
          ),
        ],
      ),
    );
  }

  /// 지원 시간 포맷
  /// [INVITE-TIME-COPY] 초대로 들어온 사람은 초대한 시각(`초대 N분 전`). 기록이 없으면 `초대` 만.
  String _relationTimeLabel(ApplicationModel app) {
    if (app.invitedAt != null) {
      return _formatAppliedTime(app.invitedAt!).replaceFirst('지원', '초대');
    }
    if (app.invitedBy != null) return '초대';
    return _formatAppliedTime(app.appliedAt);
  }

  String _formatAppliedTime(DateTime appliedAt) {
    final now = _workApplicantsNow();
    final diff = now.difference(appliedAt);

    // 상대 표기에도 같은 이름을 붙인다.
    //   7일 경과 시의 절대 표기만 `지원 …` 이고 그 전까지는 `4일 전` 이어서,
    //   같은 자리의 같은 값이 어느 날 갑자기 이름을 얻었다.
    if (diff.isNegative || diff.inMinutes < 1) {
      return '지원 방금 전';
    }
    if (diff.inMinutes < 60) {
      return '지원 ${diff.inMinutes}분 전';
    } else if (diff.inHours < 24) {
      return '지원 ${diff.inHours}시간 전';
    } else if (diff.inDays < 7) {
      return '지원 ${diff.inDays}일 전';
    } else {
      // 이 절대시각에는 **이름이 없었다**.
      //
      //   `3일 전`은 무엇의 3일 전인지 자명하지만, 7일이 지나 형식이
      //   `09/15 00:00`으로 바뀌는 순간 그 숫자가 지원인지 확정인지
      //   계약인지 알 수 없어진다. 실기기 화면의 라벨 없는 timestamp가
      //   그것이다. 뜻을 지어내지 않고 **실제 이벤트 이름**을 붙인다.
      //
      //   그리고 KST로 말한다. appliedAt은 INSTANT이므로 상대 표기
      //   (`3일 전`)는 timezone과 무관하지만, 절대 표기는 아니다 —
      //   DEV 실측 09/15 09:00 KST가 UTC 기기에서 `09/15 00:00`으로 보였다.
      return '지원 ${FormatHelper.formatDateShort(appliedAt)} '
          '${FormatHelper.formatTime(appliedAt)}';
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // [CROSS-DOMAIN-R5.3B] 다른 업무 제안
  //
  //   R5.3A에서 '파트변경'을 얼린 이유는 그것이 **근로자가 동의한 적 없는 조건**
  //   으로 지원서를 덮어썼기 때문이다. 대체 경로는 덮어쓰지 않는다:
  //   같은 슬롯의 다른 업무(B)로 **새 제안**을 만들고, 원 지원(A)은 근로자가
  //   수락하는 순간에만 서버가 같은 트랜잭션에서 접는다.
  //
  //   그래서 이 화면의 문구는 "업무를 바로 변경합니다"가 될 수 없다.
  //   관리자가 하는 일은 제안을 보내는 것까지다.
  // ═══════════════════════════════════════════════════════════════════════════
}
