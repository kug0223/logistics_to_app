part of 'day_applicants_dialog.dart';

// 당일 명단 대화상자 — 지원자 카드·배지·초대 현황·신분증 요청·계약 일괄 구역. day_applicants_dialog.dart 에서 나눔(동작 동일).
extension _DayApplicantsCards on _DayApplicantsDialogState {
  Widget _buildApplicantCard(BuildContext context, ApplicationModel app,
      {required bool isPending, bool isGroupIdCardMode = false, int index = 0,
      bool hasMultipleParts = false, bool isRecruitClosed = false}) {
    final user = _userMap[app.uid];
    final isSelected = _selectedIds.contains(app.id);
    final isStarred = isPending && _starredIds.contains(app.id);
    final idCardStatus = _idCardStatusMap[user?.uid ?? ''] ?? 'none';
    final canManageTo = _canForSelectedBiz(Perm.manageTo);
    final canManageContract = _canForSelectedBiz(Perm.manageContract);

    // 확정은 **완료된 사실**이다 — 낮은 강조.
    //
    //   카드 전체 초록 tint + 초록 테두리 + 초록 배지가 함께 서 있었다.
    //   D0 은 반복 강조 축소와 행당 강한 강조 제한을 규정하고, 완료 정보는
    //   낮은 강조로 둔다. 셋 다 같은 사실을 세 번 말하는 동안 정작 눌러야
    //   하는 것(계약서·서류 보완)이 묻힌다.
    //   배경 tint 를 내리고 테두리만 남긴다.
    //
    // [R7-P1-2 DEVICE.1H.1] 그 규칙을 `dayApplicantRowColors` 로 떼어 냈다 —
    //   실제로 그려서 확인할 수 있어야 하기 때문이다. 색 값은 여기서 넘기므로
    //   이 화면의 모양은 바뀌지 않는다.
    final rowColors = dayApplicantRowColors(
      isSelected: isSelected,
      isStarred: isStarred,
      isPending: isPending,
      // [UI-SCREEN-CONSISTENCY.1] 선택은 대표색이다 — 체크 표시(파랑)와 카드(주황)가 다른 색으로 같은 사실을 말했다.
      selectedBg: AppColors.brand.withValues(alpha: 0.06),
      selectedBorder: AppColors.brand,
      starredBg: AppColors.textOnDark,
      starredBorder: AppColors.grey200,
      // [UI-SCREEN-CONSISTENCY.1] '확정' 구획 제목이 이미 말한다 — 행마다 초록 테두리로 반복하지 않는다.
      confirmedBorder: AppColors.grey200,
      plainBorder: AppColors.grey200,
    );

    return GestureDetector(
      onTap: () {
        if (isPending && _isBatchMode) {
          setState(() {
            if (isSelected) {
              _selectedIds.remove(app.id);
            } else {
              _selectedIds.add(app.id);
            }
          });
        } else if (!isPending && isGroupIdCardMode &&
            IdCardHelper.isRequestable(idCardStatus)) {
          _toggleIdCardSelection(user?.uid ?? '');
        } else {
          _showWorkerDetail(app, user, isPending: isPending);
        }
      },
      child: ApplicantRowSurface(
        background: rowColors.background,
        border: rowColors.border,
        borderWidth: rowColors.width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Row 1: 체크박스/점 + 이름 + 나이성별 + 시간 + 별/리뷰 ──
            Row(
              children: [
                if (isPending)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: _isBatchMode
                        ? ResponsiveHelper.spacing(context, 26)
                        : 0,
                    clipBehavior: Clip.hardEdge,
                    decoration: const BoxDecoration(),
                    child: _isBatchMode
                        ? Padding(
                            padding: EdgeInsets.only(
                                right: ResponsiveHelper.spacing(context, 6)),
                            child: AppCheckbox(
                              value: isSelected,
                              onTap: () => setState(() {
                                if (isSelected) {
                                  _selectedIds.remove(app.id);
                                } else {
                                  _selectedIds.add(app.id);
                                }
                              }),
                            ),
                          )
                        : const SizedBox.shrink(),
                  )
                else if (isGroupIdCardMode)
                  Padding(
                    padding: EdgeInsets.only(
                        right: ResponsiveHelper.spacing(context, 6)),
                    child: IdCardHelper.isRequestable(idCardStatus)
                        ? AppCheckbox(
                            value: _selectedIdCardUserIds
                                .contains(user?.uid ?? ''),
                            onTap: () =>
                                _toggleIdCardSelection(user?.uid ?? ''),
                            activeColor: AppColors.brand,
                          )
                        : SizedBox(
                            width: ResponsiveHelper.spacing(context, 22)),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      '$index.',
                      style: ResponsiveHelper.smallStyle(context,
                              color: AppColors.grey400)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          user?.name ?? '근무자',
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      // [R7-PRE1A.1] 번호를 이름 옆 보조 문구로 — badge 가 아니다.
                      //   동명이인이 한 명단에 있으면 이름만으로는 어느 쪽을
                      //   고르는지 알 수 없다.
                      if (PersonLabel.secondary(
                              user?.personNo, _genderAge(user)).isNotEmpty) ...[
                        const SizedBox(width: 3),
                        Text(
                            PersonLabel.secondary(
                                user?.personNo, _genderAge(user)),
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.grey500)),
                      ],
                    ],
                  ),
                ),
                // [UI-SCREEN-CONSISTENCY.1] 윗줄은 이름·인력번호·별표만 — 지원 시각은 아래 보조 줄로 옮겼다.
                //   긴 이름 옆에서 번호·시각·별표가 한 줄을 다투며 이름이 잘리고 'P-006지원 6분 전' 으로 붙어 읽혔다.
                if (isPending)
                  GestureDetector(
                    onTap: () async {
                      final nowStarred = !_starredIds.contains(app.id);
                      setState(() {
                        if (nowStarred) { _starredIds.add(app.id); }
                        else { _starredIds.remove(app.id); }
                      });
                      try {
                        await _svc.updateApplicationFields(
                            app.id, {'isStarred': nowStarred});
                      } catch (e) {
                        if (mounted) {
                          setState(() {
                            if (nowStarred) { _starredIds.remove(app.id); }
                            else { _starredIds.add(app.id); }
                          });
                          ToastHelper.showError('별 표시 저장에 실패했습니다');
                        }
                      }
                    },
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        ResponsiveHelper.spacing(context, 5),
                        2,
                        0,
                        2,
                      ),
                      child: Icon(
                        isStarred
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        size: ResponsiveHelper.iconSize(context, 16),
                        color: isStarred ? AppColors.amber : AppColors.grey300,
                      ),
                    ),
                  ),
              ],
            ),

            // ── Row 2: 보조 정보 (지원 시각·전화·노쇼·주간횟수·별점) ──
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // 줄을 넘길 수 있는 칸이다 — 큰 글자에서도 넘치지 않는다(R7-P1-2 DEVICE.1H.1 의 요구).
                Text(
                  _relationTimeAgo(app),
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.textTertiary),
                ),
                if (user?.effectivePhone != null && user!.effectivePhone!.isNotEmpty)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.phone_outlined,
                        size: 10, color: AppColors.grey400),
                    const SizedBox(width: 2),
                    Text(FormatHelper.formatPhone(user.effectivePhone!),
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.grey600)),
                  ]),
                if (user != null && user.recentNoShowCount > 0)
                  _buildNoShowBadge(context, user.recentNoShowCount),
                _weeklyCountBadge(context, app.uid),
                if (user != null && user.averageRating > 0)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.star_rounded,
                        size: 11, color: AppColors.amber),
                    const SizedBox(width: 2),
                    Text(
                      user.averageRating.toStringAsFixed(1),
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.grey700),
                    ),
                  ]),
              ],
            ),

            // ── Row 3: 배지 (리뷰·계약·신분증) — 정보 라인과 분리, Wrap 자동 줄바꿈 ──
            const SizedBox(height: 3),
            Wrap(
              spacing: 4,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // [R7-P1-4 §11] 리뷰 배지 제거.
                //   두 가지 문제가 겹쳐 있었다.
                //   (1) `_reviewWrittenMap`이 **확정자 전원**에 대해 만들어졌다.
                //       아직 근무 전인 사람, NO_SHOW만 있는 사람에게도
                //       `리뷰미작성`이 붙어 존재하지 않는 업무를 만들었다.
                //       canonical 자격은 실근무 + 마감이다
                //       (AttendanceModel.isActualFinalizedWork).
                //   (2) 자격을 맞춰도 이 카드에 있을 정보가 아니다. 여기서
                //       관리자가 판단하는 것은 충원이지 리뷰가 아니다.
                //       리뷰는 전용 화면(admin_review_list_screen)이 맡는다.
                _contractBadge(context, app, isPending: isPending),
                if (!isPending)
                  IdCardHelper.buildStatusBadge(context, idCardStatus),
              ],
            ),

            // ── Row 4: 액션 버튼 ──
            // [4J.0C] 거절: 항상 허용(PENDING 정리), 승인: canApprovePending만 허용 — WorkApplicants parity
            // _toCache에 TO가 없으면 true(낙관적 허용) — CF가 최종 gate
            if (isPending && !_isBatchMode && canManageTo) ...[
              const SizedBox(height: 8),
              // [R7-P1-2 DEVICE.1H.1] 고정 Row 라 320dp·배율 2.0 에서 버튼이
              //   행 밖으로 밀려 **눌리지 않았다**(세 개 중 하나가 사라졌다).
              //   버튼을 지우거나 글자 배율을 무효화하지 않는다 — 줄을 넘긴다.
              _actionRow(
                context,
                secondary: [
                  // [CROSS-DOMAIN-R5.3B] 다른 업무 제안 — WorkApplicants와 같은 행동.
                  //   후보 판정에 필요한 슬롯 WorkDetail은 이 화면이 들고 있지
                  //   않으므로 눌렀을 때 읽는다. 상시 listener를 붙이지 않는다.
                  // 이 슬롯에 다른 업무가 없다고 **확실하면** 숨긴다
                  //   (누르면 '제안할 수 있는 다른 업무가 없습니다' 만 나오던 버튼). 모르면 그대로 둔다.
                  if (app.slotId != null && app.toId != null && !_surelyNoOtherWork(app))
                    _actionButton(
                      context,
                      label: '다른 업무 제안',
                      role: _ActionRole.secondary,
                      onTap: () => _offerAlternativeWork(app, user),
                    ),
                  _actionButton(
                    context,
                    label: '거절',
                    role: _ActionRole.destructive,
                    onTap: () => _rejectApp(app),
                  ),
                ],
                primary: [
                  if (_toCache[app.toId]?.canApprovePending ?? true)
                    _actionButton(
                      context,
                      label: '확정',
                      role: _ActionRole.primary,
                      onTap: () => _approveApp(app),
                    ),
                ],
              ),
            ] else if (!isPending) ...[
              // [R5.1] 대체 충원 진행 중 배지 — staffingReleasedAt 설정 시 표시
              if (app.isStaffingReleased) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.warning.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: AppColors.warning, width: 1),
                    ),
                    child: Text(
                      // 사람 부재로 읽히던 배지 이름 → 처리 결과 이름(앱의 노쇼 처리됨 · 계약 무효 처리됨 칩 꼴 ·
                      //   성공 토스트와 같은 낱말). 조건(staffingReleasedAt 처리 이력) · 색 · 크기 · 자리 그대로 — 현재 모집 상태를 말하지 않는다.
                      '자리 비움 처리됨',
                      style: ResponsiveHelper.captionStyle(context).copyWith(
                        color: AppColors.warning,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
              // 계약서 작성·확정취소·파트변경·대체충원 중 하나라도 표시할 때 Row 렌더링
              if (((_needsContractIssue(app) && canManageContract) ||
                  (_canCancelConfirmation(app) && canManageTo) ||
                  (app.toId != null && hasMultipleParts && canManageTo) ||
                  // [R5.1] NO_SHOW + 미반납 + 단기 + 권한 있을 때 버튼 표시
                  // [CROSS-SLICE-1] 종료된 날짜는 제외 — 반납해도 채울 수 없다
                  (_noShowApplicationIds.contains(app.id) && !app.isStaffingReleased &&
                      !app.isLongTermApplication && canManageTo &&
                      _isReplacementActionable && !isRecruitClosed))) ...[
                const SizedBox(height: 8),
                // [R7-P1-2 DEVICE.1H.1] 확정 행의 버튼 줄도 같은 이유로 넘쳤다.
                _actionRow(
                  context,
                  primary: [
                    // [R5.1] 대체 인력 충원 버튼 — NO_SHOW 확인 후 미반납 상태에서만 표시
                    if (_noShowApplicationIds.contains(app.id) &&
                        !app.isStaffingReleased &&
                        !app.isLongTermApplication &&
                        canManageTo &&
                        _isReplacementActionable &&
                        !isRecruitClosed) ...[
                      _actionButton(
                        context,
                        label: '빈자리 다시 모집',
                        // [DU584b] 결원 복구(좌석 반납 · 다시 모집)는 일반 운영 실행 = primary 역할(brand 채움 · 흰 글) — 판정170 §5. 표시 조건 · 콜백 · 노쇼 상태 그대로.
                        role: _ActionRole.primary,
                        onTap: () => _releaseNoshowSeat(app),
                      ),
                    ],
                    // 계약 미작성 시 개별 계약서 작성 버튼
                    if (_needsContractIssue(app) && canManageContract) ...[
                      _actionButton(
                        context,
                        label: '계약서 작성',
                        role: _ActionRole.primary,
                        onTap: () => _createContractForOne(app),
                      ),
                    ],
                  ],
                  secondary: [
                    // 근무 완료·장기계약 시작 후에는 확정취소 버튼 숨김
                    if (_canCancelConfirmation(app) && canManageTo) ...[
                      _actionButton(
                        context,
                        label: '확정취소',
                        role: _ActionRole.destructive,
                        onTap: () => _cancelConfirmation(app),
                      ),
                    ],
                    // [CROSS-DOMAIN-R5.3A] '파트변경' CTA 제거.
                    //   관리자 혼자 확정된 약속을 덮어쓰는 경로였다. 업무를 옮기는
                    //   일은 제안이고 근로자가 수락해야 성립한다 — 그 구조(다른 업무
                    //   제안)가 준비되면 이 자리에 돌아온다. 서버도 함께 막혀 있다.
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  /// [UI-SCREEN-CONSISTENCY.1] 행 버튼은 역할로 모양을 정한다(색 이름이 아니라).
  ///   primary     — 그 행의 다음 일(확정·계약서 작성): 브랜드색 채움, 행마다 하나
  ///   secondary   — 부가 행동(다른 업무 제안): 테두리 없는 보조 글자, 같은 자리 유지
  ///   destructive — 되돌리기 어려운 행동(거절·확정취소): 테두리 없는 절제된 빨간 글자. 확인 창은 그대로
  ///   urgent      — 사고 대응(노쇼 대체 충원): 경고색 채움
  ///   [DU584b] 이 파일의 노쇼 결원 복구 행동은 판정170 §5 로 primary — urgent 매핑은 남긴다(이 파일 호출 0 · 공용 전역 치환 0).
  ///   높이·여백·모서리는 넷 다 같다. 예전에는 파랑·빨강·초록이 같은 무게로 행마다 반복됐다.
  /// 행 버튼 줄 — 보조 행동은 왼쪽(줄을 넘길 수 있음), 주요 행동은 카드 오른쪽 끝에 고정.
  ///   예전에는 버튼이 왼쪽부터 나열돼 확정이 묶음의 마지막 항목처럼 보였다.
  Widget _actionRow(BuildContext context,
      {List<Widget> secondary = const [], List<Widget> primary = const []}) {
    // [DU517] 이전에는 Row라서 주요 버튼이 넓으면(320×640 · 2.0 의 '계약서 작성') 보조 칸이 한 글자 폭으로
    //   눌려 '확정취소'가 '확/정/취/소'로 세로로 쪼개졌다(DU515 r3 B-MULTI). 두 묶음이 한 줄에 다 들어가면 이전과 같은 자리
    //   (보조 왼쪽 · 주요 오른쪽 끝 · 세로 가운데)이고, 안 들어가면 묶음째 아래 줄로 내린다(오른쪽 맞춤). 글자 크기 · 배율 · 말줄임은 건드리지 않는다.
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

  Widget _actionButton(
    BuildContext context, {
    required String label,
    required _ActionRole role,
    required VoidCallback onTap,
  }) {
    final (Color bg, Color border, Color fg) = switch (role) {
      _ActionRole.primary => (AppColors.brand, AppColors.brand, AppColors.textOnDark),
      // 반복 명단에서 세 상자가 모두 시선을 끌었다 — 보조·위험은 테두리 없이 글자로만.
      _ActionRole.secondary =>
        (Colors.transparent, Colors.transparent, AppColors.textSecondary),
      _ActionRole.destructive =>
        (Colors.transparent, Colors.transparent, AppColors.errorDark),
      _ActionRole.urgent =>
        (AppColors.warningDark, AppColors.warningDark, AppColors.textOnDark),
    };
    return InkWell(
      onTap: _isProcessing ? null : onTap,
      borderRadius: BorderRadius.circular(8),
      // alignment·minHeight 를 주면 Wrap 안에서 가로 전체로 늘어나 버튼이 세로로 쌓인다(UI-1 실측) —
      //   높이는 상하 여백으로만 맞춘다.
      // 실측(B2-L-M, 392·1.0): 주 행동 '확정' 높이 37px — 공통 기준 터치 48 미만.
      //   위 주석의 부작용(minHeight·alignment → Wrap 안 가로 팽창) 없이 **주·긴급 행동만** 상하 여백으로 맞춘다.
      //   [후속39 §2] 기준 주 버튼 높이 52(터치 48 은 최소) — 글자 21 + 15.5×2 = 52. 글자 배율이 크면 글자 높이만큼 함께 커진다.
      //   보조·위험(글자 행동)은 그대로 둔다 — 반복 명단의 무게를 늘리지 않는다.
      // 보조·위험(글자 행동) 실제 터치가 46.4×37 이었다(거절, 감사75) — 공통 최소 48×48 미만.
      //   모양(테두리 없는 글자)·배치(왼쪽)·무게는 그대로 두고 **보이지 않는 여백만** 넓힌다: 상하 14(글자 약 21 + 28 ≈ 49 —
      //   13.5 는 실측 47.99999 로 부동소수 경계에 걸렸다, r1),
      //   좌우 12(두 글자 '거절' 26.4 + 24 = 50.4). minWidth/alignment 는 Wrap 가로 팽창을 일으켜 쓰지 않는다(위 주석).
      child: Container(
        padding: EdgeInsets.symmetric(
            horizontal: role == _ActionRole.primary || role == _ActionRole.urgent
                ? 16
                : 12,
            vertical: role == _ActionRole.primary || role == _ActionRole.urgent ? 15.5 : 14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: border),
        ),
        child: Text(
          label,
          style: ResponsiveHelper.smallStyle(context, color: fg)
              .copyWith(fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  // ── Badges ─────────────────────────────────────────────────────────────────

  Widget _weeklyCountBadge(BuildContext context, String uid) {
    // [R6 J14] 주간 근태를 읽지 못했으면(null) '주0회'로 단정하지 않는다 — 이 배지만 '주 확인 불가'.
    final weekly = _weeklyWorkCountMap;
    final count = weekly?[uid] ?? 0;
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
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 10), color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Text(weekly == null ? '주 확인 불가' : '주$count회',
              style: ResponsiveHelper.tinyStyle(context, color: color)
                  .copyWith(fontWeight: FontWeight.w600)),
        ],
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
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.warning_amber_rounded,
              size: ResponsiveHelper.iconSize(context, 10),
              color: AppColors.error),
          SizedBox(width: ResponsiveHelper.spacing(context, 3)),
          Text('최근 90일 노쇼 $count회',
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.error)
                  .copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _contractBadge(BuildContext context, ApplicationModel app,
      {bool isPending = false}) {
    final appId = app.id;
    // [REISSUE-RECOVERY] 조회하지 못한 건은 **모른다고 말한다.**
    //   `계약서 작성 필요`로 적으면 있는 계약을 또 만들러 가고, 아무 말도
    //   안 하면 계약이 다 된 줄 안다. 둘 다 거짓이다.
    if (_contractStatusMap.isUnresolved(appId)) {
      if (isPending) return const SizedBox.shrink();
      return _iconChip(context,
          icon: Icons.help_outline,
          label: '계약 상태 확인 불가',
          color: AppColors.grey600);
    }
    final status = _contractStatusMap.statuses[appId];
    if (status == null || status.isEmpty) {
      if (isPending) return const SizedBox.shrink();
      // [DIALOG-VISUAL-CLOSE] 배지는 버튼과 같은 판정(_needsContractIssue)으로 말한다.
      //   계약서가 없다는 사실만 보고 `작성 필요`를 붙이면, 노쇼·결근 근무일이나
      //   좌석 반납처럼 버튼이 없는 행에 할 수 없는 일을 권한다(Pixel 5 10-23 관찰).
      final missing = _missingContractChip(app);
      return _iconChip(context,
          icon: missing.icon, label: missing.label, color: missing.color);
    }
    switch (status) {
      // [R6 J31/J32 · A7 §5-14·24] 계약 상태 = 계약 표(관리자) 짧은 문구 · 색 짝.
      //   근무자 서명 대기 '서명 대기' brand(J36) · 사업주 서명 대기 '관리자 서명' warning(바탕 warningBg) · 계약 완료 '완료' success.
      case 'pending_worker':
        final p = StatusPresentations.ofContract(ContractStatus.pendingWorker);
        return _iconChip(context, icon: p.icon!, label: p.short, color: p.fg);
      case 'pending_employer':
        final p = StatusPresentations.ofContract(ContractStatus.pendingEmployer);
        return _chip(context, label: p.short, color: p.fg, bgColor: p.bg);
      case 'completed':
        final p = StatusPresentations.ofContract(ContractStatus.completed);
        return _chip(context, label: p.short, color: p.fg, bgColor: p.bg);
      case 'voided': // [R6 J35] 무효 = 지난 사건 → 표 neutral(대표 12-04 · 위험색은 지금 처리할 문제에만)
        final v = StatusPresentations.ofContract(ContractStatus.voided);
        return _chip(context, label: v.label, color: v.fg, bgColor: v.bg);
      default:
        return _chip(context,
            label: '계약중',
            color: AppColors.grey600,
            bgColor: AppColors.grey600.withValues(alpha: 0.1));
    }
  }

  // 아이콘 + 텍스트 조합 칩 — 액션이 필요한 계약 상태(미작성·서명대기)에 사용
  Widget _iconChip(BuildContext context,
      {required IconData icon, required String label, required Color color}) {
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
      // [R7-P1-2 DEVICE.1H.1] 글자가 커지면 `계약서 작성 필요` 가 Wrap 의 남은
      //   폭을 넘어 칩 안에서 잘렸다. 값을 줄이지 않고 **두 줄로 흐르게** 한다.
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 9, color: color),
          const SizedBox(width: 2),
          Flexible(
            child: Text(
              label,
              style: ResponsiveHelper.tinyStyle(context, color: color)
                  .copyWith(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }


  Widget _chip(BuildContext context,
      {required String label,
      required Color color,
      required Color bgColor}) {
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
      child: Text(label,
          style: ResponsiveHelper.tinyStyle(context, color: color)
              .copyWith(fontWeight: FontWeight.bold)),
    );
  }

  Widget _buildGroupStats(BuildContext context, _GroupData g) {
    // staffingReleased 좌석 반납 앱 제외 — NO_SHOW 반납 후 FULL 오판정 방지
    final confirmed = g.seatedConfirmed;
    final pending = g.pendingApps.length;
    final required = g.requiredCount;
    final isFull = required > 0 && confirmed >= required;
    final statusColor = isFull ? AppColors.successDark : AppColors.infoDark;

    // [R7-P1-2 DEVICE.1H.1] 고정 Row 라 글자가 커지면 머리줄이 넘쳤다.
    //   아이콘과 그 숫자는 한 덩어리로 붙여 두고, **덩어리끼리** 줄을 넘긴다.
    //   수치를 지우거나 합치지 않는다 — 지원과 초대는 다른 사실이다.
    return Wrap(
      spacing: ResponsiveHelper.spacing(context, 6),
      runSpacing: ResponsiveHelper.spacing(context, 2),
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _statGroup(
          context,
          icon: isFull ? Icons.check_circle : Icons.people_outline,
          iconSize: 14,
          label: required > 0 ? '$confirmed/$required명' : '$confirmed명',
          color: statusColor,
        ),
        // [SYSTEM-INTEGRATION-R2.2] 지원 대기와 초대 중을 합치지 않는다.
        //   하나로 합치면 몇이 내가 보낸 초대이고 몇이 들어온 지원인지 모른다.
        if (pending > 0)
          _statGroup(context,
              icon: Icons.schedule,
              label: '지원 $pending',
              // [UI-SCREEN-CONSISTENCY.1] 지원 수는 사실 — 정원(확정/필요)만 강조한다.
              color: AppColors.textSecondary),
        // [SYSTEM-INTEGRATION-R2.2.1] 지금 수락될 수 있는 초대만 센다.
        if (g.activeInvites.isNotEmpty)
          _statGroup(context,
              icon: Icons.send_outlined,
              label: '초대 ${g.activeInvites.length}',
              color: AppColors.infoDark),
        // capacity 를 모르는 초대는 숫자 대신 물음표로 둔다.
        if (g.unknownInvites.isNotEmpty)
          _statGroup(context,
              icon: Icons.help_outline,
              label: '초대 ?',
              color: AppColors.grey500),
      ],
    );
  }

  /// 아이콘과 그 수치는 떨어지면 뜻을 잃는다 — 한 덩어리로 유지한다.
  Widget _statGroup(BuildContext context,
      {required IconData icon,
      required String label,
      required Color color,
      double iconSize = 12}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon,
            size: ResponsiveHelper.iconSize(context, iconSize), color: color),
        SizedBox(width: ResponsiveHelper.spacing(context, 2)),
        // 한 덩어리가 남은 폭보다 넓어지는 마지막 한 픽셀까지 접히게 둔다.
        Flexible(
          child: Text(
            label,
            style: ResponsiveHelper.smallStyle(context, color: color)
                .copyWith(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }

  /// 인력 현황을 읽지 못했을 때 충원 CTA 자리에 서는 안내.
  ///
  ///   CTA가 사라진 이유가 `부족 0`이 아니라 `읽지 못함`임을 말한다.
  /// [R7-P1-PRODUCT] 장기 부족의 충원 경로 안내.
  ///
  /// 이 화면에서 장기 초대를 보낼 수 없는 것은 권한이나 상태 때문이 아니라
  /// **아직 그 경로가 없기 때문**이다. 이유를 말하지 않고 버튼만 없으면
  /// 관리자는 부족을 보고 들어와 아무것도 하지 못한 채 되돌아간다.
  Widget _buildLongTermInviteHint(BuildContext context) {
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 16, color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              '장기 공고 충원은 공고 목록의 ⋮ 메뉴에서 보낼 수 있어요.',
              style:
                  ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCapacityUnknownNotice(BuildContext context) {
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, size: 16, color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            // [DU523] 320×640 · 2.0 에서 '확인/하지'처럼 낱말 안에서 끊겼다(DU519 합성 B-UNK) — 줄바꿈은 공백 · 개행에서만.
            //   읽는 이름 · 글 원문(toPlainText)은 그대로다(span 의 semanticsLabel · DU519 와 같은 방식).
            child: Text.rich(
              TextSpan(
                text: TextLayout.keepWords(
                    '모집 정원을 확인하지 못해 부족한 자리가 있는지 알 수 없어요.\n다시 여세요.'),
                semanticsLabel:
                    '모집 정원을 확인하지 못해 부족한 자리가 있는지 알 수 없어요.\n다시 여세요.',
              ),
              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
            ),
          ),
        ],
      ),
    );
  }

  // ── [SYSTEM-INTEGRATION-R2.2] 초대 현황 ────────────────────────────────────

  /// 초대의 현재 의미 — canonical status + 기존 signal에서 읽는다.
  /// 새 enum을 만들지 않는다.
  ///
  /// [R2.2.1] INVITED는 capacity를 함께 봐야 의미가 정해진다. 자리가 찼는데도
  /// `초대 중`이라고 하면 관리자는 오지 않을 응답을 기다린다 — 근로자 화면은
  /// 이미 `모집이 완료된 초대예요`라고 말하고 서버도 수락을 거부하는 상태다.
  (String, Color) _inviteStateLabel(
    ApplicationModel app, {
    InviteCapacityState capacity = InviteCapacityState.unknown,
  }) =>
      // [E2-INVITED-SEAT] 업무별 창과 같은 문구를 쓰도록 공용 함수로 옮겼다.
      inviteStateLabelOf(app, capacity: capacity);

  Widget _buildInviteSection(BuildContext context, _GroupData g) {
    // 조회 실패를 '초대 중 0명'으로 바꾸지 않는다 (ERROR != ZERO).
    if (_dayInvitations == null) {
      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 12),
          vertical: ResponsiveHelper.spacing(context, 6),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline, size: 14, color: AppColors.errorDark),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            // [DU518] 글이 칸보다 길면(320×640 · 2.0) 오른쪽으로 117px 넘쳤다(DU515 r3 B-UNK) — 남은 폭 안에서 아래 줄로 넘긴다.
            //   한 줄에 들어가는 폭에서는 자리 그대로다. 글 · 색 · 크기는 그대로.
            Expanded(
              // [DU519] 아래 줄로 넘길 때 '확인하/지'처럼 낱말 안에서 끊겼다(DU518 B-UNK) — 줄바꿈은 공백에서만.
              //   읽는 이름 · 글 원문(toPlainText)은 그대로 '초대 현황을 확인하지 못했어요' 다(span 의 semanticsLabel).
              child: Text.rich(
                TextSpan(
                  text: TextLayout.keepWords('초대 현황을 확인하지 못했어요'),
                  semanticsLabel: '초대 현황을 확인하지 못했어요',
                ),
                style: ResponsiveHelper.smallStyle(context, color: AppColors.errorDark),
              ),
            ),
          ],
        ),
      );
    }

    // [R2.2.1] 아직 응답하지 않은 초대를 capacity로 가른다.
    //   상태(INVITED)는 그대로 두고 지금의 의미만 나눈다 — 자리가 다시 열리면
    //   같은 초대가 다시 `초대 중`으로 돌아온다.
    //   capacity를 모르는 초대는 어느 쪽에도 넣지 않는다.
    //   `초대 중`에 넣으면 수락을 기다리라는 말이 되고, `모집 완료`에 넣으면
    //   끝났다는 말이 된다. 둘 다 확인한 적 없는 주장이다.
    final outstanding = g.activeInvites;
    final stale = g.staleInvites;
    final unitClosed = g.unitClosedInvites;
    final unknown = g.unknownInvites;

    // 끝난 초대는 최근 3건만 — 기록 전체를 운영 화면에 펼치지 않는다.
    //   수락도 초대의 결과다. 확정 명단에만 두면 그 확정이 초대에서 왔다는
    //   사실이 사라진다(§5 provenance).
    final closed = [...g.closedInvites, ...g.acceptedInvites]
      ..sort((a, b) => (b.invitedAt ?? b.appliedAt).compareTo(a.invitedAt ?? a.appliedAt));
    final recentClosed = closed.take(3).toList();
    if (outstanding.isEmpty && stale.isEmpty && unitClosed.isEmpty &&
        unknown.isEmpty && recentClosed.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (outstanding.isNotEmpty) ...[
          // [INVITE-CLOSURE-PROJECTION] 공개 모집이 끝나도 이미 보낸 초대는
          //   기한까지 유효하다 — 관리자가 `모집 종료`로 읽고 포기하지 않게 말한다.
          _sectionDivider(
              context,
              g.invitesOutliveIntake
                  ? '초대 중 · 공개 모집 마감 (${outstanding.length}명)'
                  : '초대 중 (${outstanding.length}명)',
              AppColors.infoDark),
          ...outstanding.map((a) => _buildInviteRow(context, a,
              capacity: InviteCapacityState.available)),
        ],
        if (stale.isNotEmpty) ...[
          _sectionDivider(
              context, '모집 완료 · 정원 마감 (${stale.length}명)', AppColors.grey500),
          ...stale.map((a) =>
              _buildInviteRow(context, a, capacity: InviteCapacityState.full)),
        ],
        if (unitClosed.isNotEmpty) ...[
          _sectionDivider(
              context, '모집 종료 (${unitClosed.length}명)', AppColors.grey500),
          ...unitClosed.map((a) =>
              _buildInviteRow(context, a, capacity: InviteCapacityState.closed)),
        ],
        if (unknown.isNotEmpty) ...[
          _sectionDivider(
              context, '상태 확인 불가 (${unknown.length}명)', AppColors.grey500),
          ...unknown.map((a) => _buildInviteRow(context, a,
              capacity: InviteCapacityState.unknown)),
        ],
        if (recentClosed.isNotEmpty) ...[
          _sectionDivider(context, '최근 초대 응답', AppColors.grey500),
          ...recentClosed.map((a) => _buildInviteRow(context, a)),
        ],
      ],
    );
  }

  Widget _buildInviteRow(
    BuildContext context,
    ApplicationModel app, {
    InviteCapacityState capacity = InviteCapacityState.unknown,
  }) {
    final (label, color) = _inviteStateLabel(app, capacity: capacity);
    final user = _userMap[app.uid];
    final name = user?.displayName ?? user?.name ?? app.applicantName ?? '근무자';
    final sentAt = app.invitedAt;
    // [INVITE-PREACCEPT] 대기 중인 초대는 눌러서 근로자 상세를 연다 —
    //   거기의 `서류 확인` 영역이 동의 여부·현재 문서 버전·검토를 서버
    //   판정대로 보여준다. 이 입구가 없어서 관리자가 초대받은 사람의
    //   서류를 확인할 방법이 없었고, 그 결과 근로자가 수락할 수 없었다.
    //   끝난 초대(거절·만료·철회)는 열지 않는다 — 검토할 지원이 아니다.
    final canOpen = app.status == AppStatus.invited && user != null;
    return InkWell(
      onTap: canOpen ? () => _showInvitedWorkerDetail(app, user) : null,
      child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 20),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  style: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
                if (sentAt != null)
                  Text(
                    '${FormatHelper.formatDateTime(sentAt)} 발송',
                    style: ResponsiveHelper.smallStyle(
                        context, color: AppColors.grey500),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // [R7-P1-2 DEVICE.1H.1] 상태 배지가 고정 폭이라, 글자가 커지면
          //   `초대 수락 · 확정` 처럼 긴 라벨이 행 밖으로 나갔다. 이 라벨은
          //   초대가 어떻게 끝났는지를 말하는 값이라 줄이지 않는다 — 대신
          //   배지 자체가 남은 폭 안에서 두 줄로 흐르게 한다.
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                label,
                style: ResponsiveHelper.smallStyle(context, color: color)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          if (canOpen) ...[
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, size: 18, color: AppColors.grey400),
          ],
        ],
      ),
      ),
    );
  }

  /// [INVITE-PREACCEPT] 초대받은 근로자 상세 — **승인 버튼 없이** 연다.
  ///
  /// 초대는 관리자가 확정하는 것이 아니라 근로자가 수락하는 것이다. 여기서
  /// 관리자가 하는 일은 서류 확인뿐이고, 그 판정·권한·버전 검사는 상세의
  /// `서류 확인` 영역이 서버(callableGetApplicantDocumentReview 등)로 한다.
  /// 확인 결과는 초대 상태를 바꾸지 않으므로 목록 갱신은 닫힌 뒤 한 번만 한다.
  Future<void> _showInvitedWorkerDetail(ApplicationModel app, UserModel user) async {
    await WorkerDetailDialog.show(
      context: context,
      user: user,
      application: app,
      businessId: _selectedBusinessId,
      isConfirmed: false,
      showApprovalButtons: false,
    );
    if (mounted) await _load();
  }

  // ── ID Card Request ────────────────────────────────────────────────────────

  Widget _buildIdCardRequestSection(
      BuildContext context, _GroupData g, int requestableCount) {
    final isActive = _idCardSelectGroupKey == g.groupKey;
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      // [COMMON-TEXT-LAYOUT.28] 안내와 버튼이 한 줄을 나눠 '요청 가능 / 6명' 으로 갈렸다 — 좁으면 버튼을 아래로.
      child: AdaptiveActionRow(
        minRowWidth: 220,
        leading: Row(
        children: [
          // [UI-SCREEN-CONSISTENCY.1] 일괄 패널도 행 버튼과 같은 기준 — 안내는 중립, 채움은 실행 하나.
          Icon(Icons.badge,
              size: ResponsiveHelper.iconSize(context, 18),
              color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              isActive
                  ? '${_selectedIdCardUserIds.length}명 선택됨'
                  // `미요청`은 none·expired·rejected 셋을 한
                  //   낱말로 덮었다. 거절당한 사람과 아직 요청하지 않은 사람이
                  //   같아 보였고, 만료된 건은 다시 요청해야 한다는 사실이
                  //   사라졌다. 이 숫자의 canonical 의미는
                  //   IdCardHelper.isRequestable — `지금 요청할 수 있는 사람`이다.
                  //   원천 상태는 건드리지 않고 집계 이름만 그 뜻에 맞춘다.
                  : TextLayout.keepWords('요청 가능 $requestableCount명'),
              semanticsLabel: isActive
                  ? '${_selectedIdCardUserIds.length}명 선택됨'
                  : '요청 가능 $requestableCount명',
              style: ResponsiveHelper.bodyStyle(context,
                  color: AppColors.textPrimary),
            ),
          ),
        ]),
        actions: [
          if (isActive && _selectedIdCardUserIds.isNotEmpty)
            InkWell(
              onTap: _batchRequestIdCard,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 12),
                  vertical: ResponsiveHelper.spacing(context, 6),
                ),
                decoration: BoxDecoration(
                  color: AppColors.brand,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text('요청하기',
                    softWrap: false,
                    style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.textOnDark)
                        .copyWith(fontWeight: FontWeight.w600)),
              ),
            ),
          InkWell(
            onTap: () {
              setState(() {
                if (isActive) {
                  _idCardSelectGroupKey = null;
                  _selectedIdCardUserIds.clear();
                } else {
                  _idCardSelectGroupKey = g.groupKey;
                  _selectAllRequestableUsers(g);
                  // 다른 모드와 상호 배제
                  _isBatchMode = false;
                  _selectedIds.clear();
                  _contractBatchGroupKey = null;
                }
              });
            },
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 12),
                vertical: ResponsiveHelper.spacing(context, 6),
              ),
              decoration: BoxDecoration(
                color: isActive ? AppColors.grey100 : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                isActive ? '취소' : '신분증 요청',
                softWrap: false,
                style: ResponsiveHelper.smallStyle(
                  context,
                  color: isActive ? AppColors.grey700 : AppColors.brand,
                ).copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _selectAllRequestableUsers(_GroupData g) {
    _selectedIdCardUserIds.clear();
    for (final app in g.confirmedApps) {
      final user = _userMap[app.uid];
      if (user == null) continue;
      if (IdCardHelper.isRequestable(_idCardStatusMap[user.uid] ?? 'none')) {
        _selectedIdCardUserIds.add(user.uid);
      }
    }
  }

  void _toggleIdCardSelection(String uid) {
    setState(() {
      if (_selectedIdCardUserIds.contains(uid)) {
        _selectedIdCardUserIds.remove(uid);
      } else {
        _selectedIdCardUserIds.add(uid);
      }
    });
  }

  Future<void> _batchRequestIdCard() async {
    if (_isProcessing) return;
    if (_selectedIdCardUserIds.isEmpty) return;
    final currentUser = context.read<UserProvider>().currentUser;
    if (currentUser == null) {
      ToastHelper.showError('로그인이 필요합니다');
      return;
    }
    if (!_businessesReadyOrHint()) return;
    final bizId = _selectedBusinessId ?? '';
    if (bizId.isEmpty || _businesses.isEmpty) {
      ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
      return;
    }
    // [특이사항] orElse 폴백 제거 — bizId가 _businesses에 없으면 중단.
    // 폴백으로 첫 번째 사업장을 사용하면 잘못된 사업장 명의로 신분증 요청이 생성된다.
    final bizIdx = _businesses.indexWhere((b) => b.id == bizId);
    if (bizIdx < 0) return;
    final business = _businesses[bizIdx];

    // 선택된 사용자 정보 수집 — 확정 앱 우선, uid 중복 스킵
    final targets = <Map<String, String>>[];
    final seenUids = <String>{};
    for (final app in [..._confirmedApps, ..._pendingApps]) {
      final user = _userMap[app.uid];
      if (user == null || !_selectedIdCardUserIds.contains(user.uid)) continue;
      if (!seenUids.add(user.uid)) continue;
      targets.add({
        'uid': user.uid,
        'name': user.name,
        'applicationId': app.id,
      });
    }

    if (targets.isEmpty) {
      ToastHelper.showWarning('요청 가능한 대상이 없습니다');
      return;
    }

    if (!mounted) return;
    setState(() => _isProcessing = true);
    try {
      final successCount = await IdCardHelper.showBatchRequestDialog(
        context: context,
        firestoreService: _svc,
        requester: {'uid': currentUser.uid, 'name': currentUser.name},
        business: {'id': bizId, 'name': business.name},
        targets: targets,
      );

      if (!mounted) return;
      if (successCount > 0) {
        _hasChanges = true;
        setState(() {
          for (final uid in _selectedIdCardUserIds) {
            _idCardStatusMap[uid] = 'pending';
          }
          _idCardSelectGroupKey = null;
          _selectedIdCardUserIds.clear();
          _isProcessing = false;
        });
      }
    } catch (e) {
      debugPrint('❌ [day_batchRequestIdCard] 신분증 요청 실패: $e');
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '신분증 요청 중 오류가 발생했습니다'));
    } finally {
      if (mounted && _isProcessing) setState(() => _isProcessing = false);
    }
  }

  // ── Contract Batch Section ─────────────────────────────────────────────────

  Widget _buildContractBatchSection(
      BuildContext context, _GroupData g, int noContractCount) {
    final isProcessing = _contractBatchGroupKey == g.groupKey;
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 8),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      // [COMMON-TEXT-LAYOUT.28] 버튼 이름이 '계약서 일괄작 / 성' 으로 갈렸다 — 좁으면 버튼을 아래로, 이름은 한 줄.
      child: AdaptiveActionRow(
        minRowWidth: 300,
        leading: Row(
        children: [
          Icon(Icons.description_outlined,
              size: ResponsiveHelper.iconSize(context, 18),
              color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              TextLayout.keepWords('계약서 미작성 $noContractCount명'),
              semanticsLabel: '계약서 미작성 $noContractCount명',
              style: ResponsiveHelper.bodyStyle(context,
                  color: AppColors.textPrimary),
            ),
          ),
        ]),
        actions: [
          if (isProcessing)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            // [R7-P4.4E.6B] 안내문과 이 CTA 가 둘 다 고정 폭이라 배율을 올리면 넘쳤다(실측 6.8px).
            // [COMMON-TEXT-LAYOUT.28] 줄이는 대신 좁으면 아래 줄로 — AdaptiveActionRow.
            InkWell(
                onTap: () => _batchCreateContracts(g),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 12),
                    vertical: ResponsiveHelper.spacing(context, 6),
                  ),
                  decoration: BoxDecoration(
                    color: Colors.transparent,
                    border: Border.all(color: AppColors.brand, strokeAlign: BorderSide.strokeAlignOutside),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '계약서 일괄작성',
                    softWrap: false,
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.brand)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
