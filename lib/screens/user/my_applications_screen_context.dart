part of 'my_applications_screen.dart';

// 내 지원 화면 — 카드 맥락 행·초대 준비 줄·초대 주요 행동 버튼. my_applications_screen.dart 에서 나눔(동작 동일).
extension _MyApplicationsContext on _MyApplicationsScreenState {
  /// [12-07 P7] 카드 맥락 행의 중립 행동 버튼 — 대기 '취소'와 같은 모양(받는 자리 48 · 처리 중 표시 · 빨강은 확인창에서만).
  Widget _rowNeutralAction({
    required String label,
    required String busyLabel,
    required bool busy,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: busy ? null : onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.grey100,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Center(
          widthFactor: 1,
          child: busy
              ? Row(mainAxisSize: MainAxisSize.min, children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.grey400),
                  ),
                  const SizedBox(width: 6),
                  Text(busyLabel, style: AppTextStyles.roleAction(color: AppColors.grey400)),
                ])
              : Text(label, style: AppTextStyles.roleAction(color: AppColors.textSecondary)),
        ),
      ),
    );
  }

  Widget _buildContextRow(
    ApplicationModel app,
    EmploymentContractModel? contract, {
    required DateTime now,
  }) {
    switch (app.status) {
      // ── 대기 중 ─────────────────────────────────────────────────────────────
      case AppStatus.pending: // presentation-ok: 카드 맥락 문장·행동(상태 이름 아님)
        // [DU556] 좁거나 글자가 크면 '취소'를 문장 아래로(AdaptiveActionRow · stale 안내와 같은 기준 260) · 받는 자리 48 · 조작 16.
        return AdaptiveActionRow(
          minRowWidth: 260,
          leading: KeepWordsText('지원 결과를 기다리고 있어요', style: AppTextStyles.roleBody()),
          actions: [
            // 취소 버튼
            GestureDetector(
              onTap: _cancellingIds.contains(app.id)
                  ? null
                  : () => _cancelApplication(app.id),
              // [DU544] 확인창을 여는 진입이라 중립 — 같은 카드 줄의 거절 버튼(DU469)과 같은 짝. 빨강은 확인창에서만.
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                decoration: BoxDecoration(
                  color: AppColors.grey100,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Center(
                  widthFactor: 1,
                  // 처리 중에는 글자만 흐려지던 것을 진행 표시와 함께 보인다(누른 뒤 무반응 0 · 다시 누르기 잠금은 그대로).
                  child: _cancellingIds.contains(app.id)
                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.grey400),
                          ),
                          const SizedBox(width: 6),
                          Text('취소 중', style: AppTextStyles.roleAction(color: AppColors.grey400)),
                        ])
                      : Text('취소', style: AppTextStyles.roleAction(color: AppColors.textSecondary)),
                ),
              ),
            ),
          ],
        );

      // ── 계약 진행 중 ─────────────────────────────────────────────────────────
      case AppStatus.contractPending:
        // [DEVICE-MISMATCH-FIX] 지난 근무는 계약 진행보다 근태 결말이 먼저다.
        //   DEV 실측: NO_SHOW 로 마감된 CONTRACT_PENDING 3건이 모두
        //   `관리자가 계약서를 준비 중이에요`로 보였다(그중 1건은 좌석 반납으로
        //   관리자 미발송 목록에서도 빠져 계약서가 오지 않는다).
        final pastOutcome = _pastShiftOutcome(app, now: now);
        if (pastOutcome != null) return pastOutcome;

        // [B2 · 2026-12-02] 근무일이 지났는데 계약이 끝나지 않았다 — 배지(`계약 미완료`)와 같은 사실을 문장도 말한다.
        //   서명할 계약(근로자 차례)·관리자 서명 대기·완료 문장은 지금도 맞는 말이라 그대로 둔다.
        final workPassed = app.isContractPendingPastWorkAt(now);
        final String ctxText;
        final VoidCallback? action;

        if (contract == null && _contractsFailed) {
          // [R8-P7.3] 계약이 없는 것과 계약을 못 읽은 것은 다르다.
          //   못 읽었는데 "준비 중"이라고 말하면, 서명을 기다리는 계약이
          //   있어도 근로자는 그 사실도 서명 버튼도 보지 못한다.
          ctxText = '계약 정보를 불러오지 못했어요. 다시 시도해주세요';
          action  = () => _refreshContracts();
        } else if (contract == null) {
          ctxText = workPassed
              ? _MyApplicationsScreenState._contractIncompletePastText(app)
              : '관리자가 계약서를 준비 중이에요';
          action  = null;
        } else {
          switch (contract.status) {
            case ContractStatus.pendingWorker: // presentation-ok: 카드 맥락 문장·행동(상태 이름 아님)
              ctxText = '계약서를 확인하고 서명해주세요';
              action  = _isContractSignOpening
                  ? null
                  : () => _openContractSign(contract);
            case ContractStatus.pendingEmployer: // presentation-ok: 카드 맥락 문장·행동(상태 이름 아님)
              ctxText = '관리자 서명을 기다리고 있어요';
              action  = null;
            case ContractStatus.completed: // presentation-ok: 카드 맥락 문장·행동(상태 이름 아님)
              ctxText = '계약이 완료되었어요';
              action  = null;
            default:
              ctxText = workPassed
                  ? _MyApplicationsScreenState._contractIncompletePastText(app)
                  : '계약 진행 중이에요';
              action  = null;
          }
        }
        final contractRow = _contextTextRow(
          text: ctxText,
          // [DU544] 누를 수 있을 때(서명 · 다시 시도)만 brand — 기다리는 문장은 중립.
          color: action != null ? AppColors.brand : AppColors.textPrimary,
          action: action,
        );
        // [12-07 P7-1 · P5P6P7 감사 §3] KST 앞날 단기 CONTRACT_PENDING 도 확정계열이다(서버 CONFIRMED_STATUSES) —
        //   CONFIRMED 앞날과 같은 중립 '확정 취소' 진입을 계약 안내(서명 · 다시 시도 · 서명 대기) 옆에 둔다.
        //   계약 조회 성공·서명은 선행조건이 아니다(못 읽어도 열림). 확인창·callable·서버 판정(실근무·노쇼·권한) 그대로.
        //   오늘·지난 근무와 장기 근무(퇴사 절차)는 열지 않는다.
        if (app.isLongTermApplication ||
            !FormatHelper.toKstDate(app.workDate).isAfter(FormatHelper.toKstDate(now))) {
          return contractRow;
        }
        return AdaptiveActionRow(
          minRowWidth: 260,
          leading: contractRow,
          actions: [
            _rowNeutralAction(
              label: '확정 취소',
              busyLabel: '취소 중',
              busy: _cancellingIds.contains(app.id),
              onTap: () => _cancelConfirmedApplication(app),
            ),
          ],
        );

      // ── 확정 ─────────────────────────────────────────────────────────────────
      case AppStatus.confirmed:
        final rd     = _reviewDate(app);
        final review = _reviewMap[app.id];
        final today  = FormatHelper.toKstDate(now);

        if (rd != null) {
          final rdDate = FormatHelper.toKstDate(rd);
          if (!rdDate.isAfter(today)) {
            // ── [E1-MYA] 오늘이거나 지난 확정 근무 ───────────────────────
            //
            //   예전에는 `rdDate.isBefore(today)` 하나로 `근무 완료`를 말하고
            //   리뷰까지 권했다. **날짜가 지났다는 것은 근무를 마쳤다는 뜻이
            //   아니다** — DEV 실측에서 노쇼로 기록된 근무 3건이 모두
            //   `리뷰를 작성해 주세요`로 보였다.
            //
            //   여기서부터는 실제 근태가 말한다. 판정식은 새로 만들지 않고
            //   출퇴근 화면·홈과 같은 술어를 쓴다(노쇼/결근 → 출근 → 퇴근),
            //   완료 여부는 리뷰 자격이 이미 쓰던 기준(`isWageConfirmed ||
            //   isWageTransferred`)을 그대로 따른다.
            final att = _attendanceOf(app);

            // 못 읽었으면 완료도 노쇼도 말하지 않는다(ERROR ≠ ZERO). 이 행의 달 기준.
            if (att == null && _attendanceUnknownFor(app)) {
              return _contextTextRow(
                text: '근무 상태를 확인하지 못했어요',
                color: AppColors.brand,
                action: () => _loadApplications(),
              );
            }

            if (att != null && att.isNoShow) {
              return KeepWordsText(
                '${_dayFactPrefix(app, att)}노쇼 처리됐어요',
                style: AppTextStyles.roleBody(
                    color: AppColors.errorDark),
              );
            }
            if (att != null && att.isAbsent) {
              return KeepWordsText(
                '${_dayFactPrefix(app, att)}결근 처리됐어요',
                style: AppTextStyles.roleBody(
                    color: AppColors.errorDark),
              );
            }

            if (att == null) {
              // 근태 문서가 없다. 오늘이면 아직 근무 전일 수 있고, 지난 날이면
              //   완료라고 말할 근거가 없다.
              // [DEVICE-MISMATCH-FIX] 오늘이어도 예정 시간이 끝났으면 "예정"이
              //   아니다 — DEV 실측 Zdn7(10:00~11:00, 근태 없음)이 14시 넘어서도
              //   `오늘 근무 예정이에요`였다.
              if (rdDate == today && app.hasShiftEndedAt(now)) {
                return _MyApplicationsScreenState._missedShiftText;
              }
              // 장기 계약의 지난 마지막 날에 근태가 없다 — 하루 결말(근무 기록 없음)이 아니라 계약 전체 사실만 말한다.
              //   다른 날 근태로 완료·리뷰를 정하지 않는다.
              if (app.isLongTermApplication && rdDate != today) {
                // [12-06 N3] 위 장기 배너가 이미 같은 사실(+연장 결정 중)을 말하면 다시 말하지 않는다 — 줄째 생략(구분선도).
                if (_showsContractEndedBanner(app)) return const SizedBox.shrink();
                return KeepWordsText(
                  '계약 기간이 끝났어요',
                  style: AppTextStyles.roleBody(),
                );
              }
              return rdDate == today
                  ? KeepWordsText(
                      '오늘 근무 예정이에요',
                      style: AppTextStyles.roleBody(),
                    )
                  : KeepWordsText(
                      '근무 기록이 없어요',
                      style: AppTextStyles.roleBody(),
                    );
            }
            if (!att.hasCheckedIn) {
              return KeepWordsText(
                '${_dayFactPrefix(app, att)}출근 기록이 없어요',
                style: AppTextStyles.roleBody(
                    color: AppColors.warningDark),
              );
            }
            if (!att.hasCheckedOut) {
              // [B2 · 2026-12-02] 예정 종료가 지났으면 `근무 중` 이 아니라 퇴근 기록 없음.
              return _checkedInNoCheckoutText(app, att, now);
            }
            if (!(att.isWageConfirmed || att.isWageTransferred)) {
              // 퇴근까지 했지만 근태·급여 확정 전이다. 둘을 같은 말로 합치지
              //   않는다 — 리뷰도 이 단계에서는 권하지 않는다.
              // [DEVICE-MISMATCH-FIX] 홈·수입의 `정산 중`과 같은 이름으로 부른다.
              return _MyApplicationsScreenState._settlingText;
            }

            // ── 여기부터가 기존 완료 분기 — 근태가 확정된 근무뿐이다 ──
            // [R6 J14] 리뷰 작성 여부를 못 읽었으면 '리뷰를 작성해 주세요'(없음)로 말하지 않는다.
            if (review == null && _reviewUnknownAppIds.contains(app.id)) {
              return _contextTextRow(
                text: '리뷰 작성 여부를 확인하지 못했어요',
                color: AppColors.brand,
                action: () => _loadApplications(),
              );
            }
            if (review != null) {
              return KeepWordsText(
                '근무 완료 · 리뷰 작성 완료',
                style: AppTextStyles.roleBody(),
              );
            }
            // 리뷰 작성 가능 윈도우
            final monthEnd = Kst.midnightOf(rdDate.year, rdDate.month + 1, 0); // [R6-B J27] 근무 KST 달의 말일 00:00(KST) 시각
            final withinWindow = now.isBefore(monthEnd.add(const Duration(days: 15)));
            if (withinWindow) {
              return _contextTextRow(
                text: '리뷰를 작성해 주세요',
                color: AppColors.brand,
                action: _reviewDialogOpenIds.contains(app.id)
                    ? null
                    : () => _openReviewDialog(app, rd),
              );
            }
            return KeepWordsText(
              '근무 완료',
              style: AppTextStyles.roleBody(),
            );
          }
        }

        // 출근 예정 (미래 또는 장기 공고 진행 중)
        {
          final workDate = app.isLongTermApplication
              ? (app.desiredStartDate ?? app.workDate)
              : app.workDate;
          // [R1.2] KST calendar date — device timezone 무관
          final dateStr  = FormatHelper.formatDateKorean(workDate);
          // [DU610b] 시작일이 지난 장기 근무는 '출근 예정'이 아니다 — 시작일 정보로만 말한다(판정139 :65 544-10 장기 시작일 문구 ·
          //   실근태 없이 출근 완료/근무 중 단정 0 · 오늘/앞날 시작과 단기 근무는 아래 문장 그대로).
          if (app.isLongTermApplication && FormatHelper.toKstDate(workDate).isBefore(today)) {
            return KeepWordsText('시작일 $dateStr', style: AppTextStyles.roleBody());
          }
          final planned = KeepWordsText(
            '$dateStr 출근 예정이에요',
            style: AppTextStyles.roleBody(),
          );
          // [12-07 P7 · DEVICE5 판정 §3] 앞날 단기 확정 근무 — 본인 확정 취소 진입(기존 확인창 · 기존 callable 그대로).
          //   노쇼·실근무 판정은 서버가 한다. 장기 근무는 퇴사 절차라 여기서 열지 않는다.
          if (app.isLongTermApplication) return planned;
          return AdaptiveActionRow(
            minRowWidth: 260,
            leading: planned,
            actions: [
              _rowNeutralAction(
                label: '확정 취소',
                busyLabel: '취소 중',
                busy: _cancellingIds.contains(app.id),
                onTap: () => _cancelConfirmedApplication(app),
              ),
            ],
          );
        }

      // ── 거절 ─────────────────────────────────────────────────────────────────
      case AppStatus.rejected:
        // [SYSTEM-INTEGRATION-R2.2] REJECTED에는 서로 다른 두 사건이 들어 있다.
        //
        //   관리자가 지원을 거절한 경우와, 근로자가 받은 초대를 스스로 거절한
        //   경우다. 같은 값이라서 둘 다 `거절 / 이번 지원은 확정되지 않았어요`로
        //   보였고, 자기가 거절한 초대가 거절당한 것처럼 읽혔다.
        //
        //   새 status를 만들지 않는다. `invitedAt`은 초대로 생긴 지원서에만
        //   있고(callableInviteWorker가 기록, callableApplyToTO는 쓰지 않는다)
        //   후보 자격 검사도 이미 같은 신호로 둘을 구분하고 있다.
        if (app.invitedAt != null) {
          return KeepWordsText(
            '초대를 거절했어요',
            style: AppTextStyles.roleBody(),
          );
        }
        return KeepWordsText(
          app.rejectMessage?.isNotEmpty == true
              ? app.rejectMessage!
              : '이번 지원은 확정되지 않았어요',
          // [DU557] 거절 사유 = 판단 정보 — 두 줄 말줄임 없이 전문(§6.3).
          style: AppTextStyles.roleBody(),
        );

      // ── 취소 / 자동취소 ──────────────────────────────────────────────────────
      case AppStatus.canceled:
      case AppStatus.autoCanceled:
        // [R7-APPLICATION-LIFECYCLE.1E] 문구는 canonical 사전 하나에서 온다.
        //   일정 겹침이면 **내 다른 약속**의 맥락을 한 줄 더 보여준다 —
        //   내 일정이므로 사업장명·시간을 말할 수 있다.
        final conflictContext = app.scheduleConflictContext;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            KeepWordsText(
              app.workerEndReasonSentence,
              style: AppTextStyles.roleBody(),
            ),
            if (conflictContext != null) ...[
              const SizedBox(height: 4),
              KeepWordsText(
                conflictContext,
                // 겹친 내 다른 약속(사업장 · 시간) = 판단 정보 16 — 보조 14 미채택.
                style: AppTextStyles.roleBody(),
              ),
            ],
          ],
        );

      // ── 초대받음 ─────────────────────────────────────────────────────────────
      case AppStatus.invited:
        // [SYSTEM-INTEGRATION-R2.2] 이미 인원이 찬 초대에는 수락 버튼을 두지 않는다.
        //
        //   남은 자리 1에 두 명을 초대하면 한 명이 수락한 순간 나머지는 수락할 수
        //   없다. 서버는 정확히 막지만(`정원이 초과되어…`), 화면은 `수락하기`를
        //   그대로 띄워 눌러야 실패를 아는 action이었다.
        //   상태는 INVITED 그대로 두고 — 자리가 다시 열리면 되살아나야 한다 —
        //   지금 할 수 있는 것만 보여준다. 거절은 계속 가능하다.
        //
        // 세 갈래다.
        //
        //   `찼다`와 `모른다`는 다르다. 서버가 slot을 읽지 못했거나 wdId 계약이
        //   깨졌을 때 이전에는 필드가 없었고, 그것이 false로 읽혀 `수락하기`가
        //   떴다. 읽지 못한 것은 자리가 있다는 뜻이 아니다.
        //   관리자 화면과 같은 어휘(InviteCapacityState)를 쓴다.
        if (app.workInstanceCapacityState == InviteCapacityState.full) {
          // [INVITE-CLOSURE-PROJECTION] 정원이 찬 초대는 **끝난 초대가 아니다** —
          //   INVITED 그대로이고 자리가 다시 생기면 수락할 수 있다(R2.2).
          //   그래서 `초대 정리`(=끝난 것을 치우는 말)가 아니라 근로자 자신의
          //   결정인 `거절`을 그 이름 그대로 둔다.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 초대 판단 정보 = 본문 16/1.5/400(중립 textPrimary · 의미색 그대로) · 낱말 사이에서만 줄바꿈.
              KeepWordsText(
                '모집 인원이 찼어요',
                style: AppTextStyles.roleBody(),
              ),
              const SizedBox(height: 2),
              KeepWordsText(
                '자리가 다시 생기면 수락할 수 있어요',
                style: AppTextStyles.roleBody(),
              ),
              const SizedBox(height: 8),
              _inviteActionButton(
                label: '거절',
                // [DU469] grey600/grey100(4.23) → textSecondary(5.43 · 중립 배지 DU468 과 같은 짝).
                color: AppColors.textSecondary,
                bgColor: AppColors.grey100,
                loading: _decliningIds.contains(app.id),
                onTap: () => _declineInvite(app.id),
              ),
            ],
          );
        }
        if (app.workInstanceCapacityState == InviteCapacityState.closed) {
          // [INVITE-CLOSURE-PROJECTION] `closed` 는 이제 **초대 효력이 끝난 것**만
          //   말한다(수동 마감·공고 삭제·사업장 비활성 등 — 서버 수락 tx 와 같은
          //   판정). 공개 지원 접수의 자동 마감은 여기 오지 않는다.
          //
          //   정리 버튼을 두지 않는다. 그 버튼은 거절(REJECTED, `근로자가
          //   거절함`)을 썼는데 실제 사건은 사업장 쪽 종료다 — 원장의 사유와
          //   다른 기록이 남는다. 초대는 유효 기한에 만료(EXPIRED)로 정리되고
          //   그때 대기 인원도 돌려준다.
          final deleted = app.inviteEndedReason == 'POSTING_DELETED';
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 초대 판단 정보 = 본문 16/1.5/400(중립 textPrimary · 의미색 그대로) · 낱말 사이에서만 줄바꿈.
              KeepWordsText(
                deleted ? '삭제된 공고의 초대예요' : '모집이 마감된 초대예요',
                style: AppTextStyles.roleBody(),
              ),
              const SizedBox(height: 2),
              KeepWordsText(
                deleted
                    ? '이 근무는 더 이상 진행되지 않아요'
                    : '사업장이 모집을 마감해 수락할 수 없어요',
                style: AppTextStyles.roleBody(),
              ),
              const SizedBox(height: 2),
              KeepWordsText(
                '초대 기한이 지나면 목록에서 자동으로 정리돼요',
                // 수락 불가를 16 으로 말한 뒤의 목록 관리 부연만 보조 14/1.45/400 textSecondary.
                style: AppTextStyles.roleSupport(),
              ),
            ],
          );
        }
        if (app.workInstanceCapacityState == InviteCapacityState.unknown) {
          // 찼다고도 비었다고도 말하지 않는다. 수락 CTA는 내리되 초대 자체는
          // 그대로 둔다 — 다시 조회되면 available/full 어느 쪽으로든 돌아온다.
          // 거절은 남긴다: 자리 상태와 무관하게 근로자가 언제나 할 수 있는
          // 자기 결정이고, 서버도 capacity를 보지 않는다.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 초대 판단 정보 = 본문 16/1.5/400(중립 textPrimary · 의미색 그대로) · 낱말 사이에서만 줄바꿈.
              KeepWordsText(
                '근무 가능 여부를 확인하지 못했어요',
                style: AppTextStyles.roleBody(),
              ),
              const SizedBox(height: 2),
              KeepWordsText(
                '새로고침 후 다시 확인해 주세요',
                style: AppTextStyles.roleBody(),
              ),
              const SizedBox(height: 8),
              _inviteActionButton(
                label: '거절',
                // [DU469] grey600/grey100(4.23) → textSecondary(5.43 · 중립 배지 DU468 과 같은 짝).
                color: AppColors.textSecondary,
                bgColor: AppColors.grey100,
                loading: _decliningIds.contains(app.id),
                onTap: () => _declineInvite(app.id),
              ),
            ],
          );
        }
        // [CROSS-DOMAIN-R5.3B] 제안은 초대와 다르다 — 원래 지원(A)이 살아 있다.
        //   `근무 초대가 도착했어요`라고만 하면 근로자는 이것이 **기존 지원을
        //   대신하는 선택**이라는 것을 모른다. 무엇을 포기하는지 먼저 말한다.
        final isOffer = app.isAlternativeWorkOffer;
        // [ISG2] 수락 가능 여부는 이 화면의 시계로 본다 — 목록의 다른
        //   날짜 판정과 같은 시각을 써야 한 화면 안에서 말이 엇갈리지 않는다.
        final inviteDeadline = app.effectiveInviteDeadline;
        final acceptable =
            inviteDeadline == null || _now().isBefore(inviteDeadline);
        // [ISG2] 마감 표기는 **KST 고정**이다. `DateFormat.format` 은 받은
        //   DateTime 의 자기 성분을 쓰므로 기기 시간대에 따라 다른 시각이
        //   찍힌다(실측: KST 20:00 마감이 11:00 으로 렌더).
        final inviteDeadlineLabel = inviteDeadline == null
            ? ''
            : FormatHelper.formatKstMonthDayTime(inviteDeadline);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 초대 판단 정보 = 본문 16/1.5/400(중립 textPrimary · 의미색 그대로) · 낱말 사이에서만 줄바꿈.
            KeepWordsText(
              isOffer ? '다른 업무 제안이 도착했어요' : '근무 초대가 도착했어요',
              style: AppTextStyles.roleBody(),
            ),
            if (isOffer) ...[
              // [CROSS-DOMAIN-R5.3C.1] 실제 수락할 조건이 primary다.
              //   공고 기본급은 경쟁하는 또 하나의 진실로 띄우지 않는다 —
              //   근로자가 답할 수 없는 "왜 나는 다른가"를 만들지 않는다.
              if (app.hasIndividualCompensation) ...[
                const SizedBox(height: 2),
                KeepWordsText(
                  '${_expectedLine(app) ?? ExpectedWageText.rawWage(app.wage)} · 회원님께 제안된 급여입니다',
                  style: AppTextStyles.roleBody(color: AppColors.brand),
                ),
              ],
              const SizedBox(height: 2),
              KeepWordsText(
                '수락하면 기존 지원'
                '${app.sourceWorkType != null ? "(${app.sourceWorkType})" : ""}'
                '은 자동으로 정리돼요',
                style: AppTextStyles.roleBody(),
              ),
            ],
            // [ISG2] 표시하는 마감은 **실제로 수락 가능한 마지막 시각**이다.
            //   저장된 inviteExpiresAt 만 읽으면, 그 계약 이전에 만들어진
            //   초대에서 근무가 끝난 다음 날까지 수락 가능한 것처럼 보인다.
            //   데이터를 고치지 않고 읽는 쪽에서 같은 계약을 적용한다.
            if (app.effectiveInviteDeadline != null) ...[
              const SizedBox(height: 2),
              KeepWordsText(
                acceptable
                    ? '~$inviteDeadlineLabel 만료'
                    : '수락 기한이 지났어요 (~$inviteDeadlineLabel)',
                // [DU558] 기한 = 판단 정보 16 · 중립 textPrimary · 지남 errorDark('노쇼 처리됐어요'와 같다).
                style: AppTextStyles.roleBody(color: acceptable ? AppColors.textPrimary : AppColors.errorDark),
              ),
            ],
            // [INVITE-PREACCEPT] 기한 안에서는 **수락 준비 상태**를 말한다.
            //   판정은 서버 값 그대로다. [INVITE-PARITY] 모르면(unknown·
            //   unavailable) 이유를 말하고 수락을 막는다 — 다시 확인이 먼저다.
            // [INVITE-CLOSURE-PROJECTION] 공개 지원은 끝났어도 이 초대는 유효하다 —
            //   공고 목록에서 사라진 근무라 근로자가 헷갈리지 않게 한 줄로 말한다.
            if (acceptable && app.publicIntakeClosed) ...[
              const SizedBox(height: 2),
              KeepWordsText(
                '모집 마감 · 초대는 기한까지 수락 가능',
                style: AppTextStyles.roleBody(),
              ),
            ],
            if (acceptable) ..._inviteReadinessLine(app),
            const SizedBox(height: 8),
            // [INVITE-PREACCEPT] 좁은 화면·큰 글자에서 버튼이 줄 밖으로 나가지
            //   않게 Row 대신 Wrap — 넘치면 다음 줄로 내려간다.
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                // [ISG2] 마감이 지난 초대는 눌러도 서버가 거절한다.
                //   누를 수 있게 두고 실패 토스트를 보여 주는 대신,
                //   버튼을 비활성으로 두고 이유를 위에서 말한다.
                ..._invitePrimaryActions(app, isOffer: isOffer, acceptable: acceptable),
                _inviteActionButton(
                  label: '거절',
                  // [DU469] grey600/grey100(4.23) → textSecondary(5.43).
                  color: AppColors.textSecondary,
                  bgColor: AppColors.grey100,
                  loading: _decliningIds.contains(app.id),
                  onTap: () => _declineInvite(app.id),
                ),
              ],
            ),
          ],
        );

      // ── 초대 만료 ────────────────────────────────────────────────────────────
      case AppStatus.expired: // presentation-ok: 카드 맥락 문장·행동(상태 이름 아님)
        return KeepWordsText(
          '초대 유효기간이 종료되었어요',
          style: AppTextStyles.roleBody(),
        );

      default:
        return const SizedBox.shrink();
    }
  }

  /// 텍스트 + 선택적 chevron 행
  Widget _contextTextRow({
    required String text,
    required Color color,
    VoidCallback? action,
  }) {
    final child = Row(
      children: [
        Expanded(
          child: KeepWordsText(
            text,
            style: AppTextStyles.roleBody(
              color: color,
            ),
          ),
        ),
        if (action != null)
          Icon(Icons.chevron_right, size: 16, color: color),
      ],
    );
    if (action == null) return child;
    return GestureDetector(
      onTap: action,
      behavior: HitTestBehavior.opaque,
      // [DU556] 받는 자리 48(문장 · 꺾쇠 줄 전체).
      child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: child),
    );
  }

  /// 초대 수락/거절 버튼
  /// [INVITE-PREACCEPT] 기한 안의 초대가 지금 어느 단계인지 한 줄로 말한다.
  ///
  /// 서버가 준 [InviteAcceptReadiness] 그대로다. ready·unknown 은 덧붙이지
  /// 않는다 — 수락 버튼이 곧 다음 행동이다.
  List<Widget> _inviteReadinessLine(ApplicationModel app) {
    final String? text;
    switch (app.inviteAcceptReadiness) {
      case InviteAcceptReadiness.consentRequired:
        text = '사업장이 서류를 확인해야 수락할 수 있어요. 먼저 서류 열람에 동의해 주세요.';
        break;
      case InviteAcceptReadiness.reviewPending:
        text = '사업장 서류 확인 중 · 끝나면 수락 가능';
        break;
      case InviteAcceptReadiness.documentRequired:
        text = '신분증을 등록해야 수락할 수 있어요.';
        break;
      case InviteAcceptReadiness.unavailable:
        // 서버가 확인하려다 못 했다 — READY 가 아니다. 다시 확인하게 한다.
        text = '수락 가능 여부 확인 실패 · 다시 확인해 주세요';
        break;
      case InviteAcceptReadiness.unknown:
        // [INVITE-PARITY] 서버가 이 값을 아예 주지 않았다(구버전 서버). 조회
        //   실패와 다른 이유다 — 근로자가 할 수 있는 일은 같다(다시 확인).
        text = '수락 가능 여부를 알 수 없어요 · 잠시 후 다시 확인';
        break;
      case InviteAcceptReadiness.ready:
        text = null;
        break;
    }
    if (text == null) return const [];
    return [
      const SizedBox(height: 4),
      // [DU558] 수락 준비 상태 = 판단 정보 16 · 중립 textPrimary · 낱말 사이에서만 줄바꿈.
      KeepWordsText(text, style: AppTextStyles.roleBody()),
    ];
  }

  /// [INVITE-PREACCEPT] 단계별 주 버튼.
  ///
  ///   동의 필요   → `서류 열람 동의` (수락이 아니다)
  ///   확인 대기   → `수락하기` 비활성(서버가 거절할 버튼을 열어 두지 않는다)
  ///   신분증 없음 → `서류 등록하기`
  ///   수락 가능   → `수락하기`
  ///   조회 실패·모름 → `다시 확인` + `수락하기` 비활성
  ///   기한 종료   → `수락하기` 비활성
  List<Widget> _invitePrimaryActions(
    ApplicationModel app, {
    required bool isOffer,
    required bool acceptable,
  }) {
    final acceptLabel = isOffer ? '제안 조건으로 수락' : '수락하기';
    Widget accept({required bool enabled}) => _inviteActionButton(
          label: acceptLabel,
          // [DU544] 주 행동 = brand 채움 + 흰 글(공고 상세 초대 수락 버튼과 같다) — 동의 · 서류 등록 · 다시 확인도 같다.
          color: AppColors.textOnDark,
          bgColor: AppColors.brand,
          loading: _acceptingIds.contains(app.id),
          onTap: enabled ? () => _acceptInvite(app.id) : null,
        );
    if (!acceptable) return [accept(enabled: false)];
    switch (app.inviteAcceptReadiness) {
      case InviteAcceptReadiness.consentRequired:
        return [
          _inviteActionButton(
            label: '서류 열람 동의',
            color: AppColors.textOnDark,
            bgColor: AppColors.brand,
            loading: _consentingIds.contains(app.id),
            onTap: () => _giveInviteConsent(app),
          ),
        ];
      case InviteAcceptReadiness.reviewPending:
        return [accept(enabled: false)];
      case InviteAcceptReadiness.documentRequired:
        return [
          _inviteActionButton(
            label: '서류 등록하기',
            color: AppColors.textOnDark,
            bgColor: AppColors.brand,
            loading: false,
            onTap: () async {
              await ApplyPrerequisitesScreen.show(context, isFlexType: true);
              if (mounted) _loadApplications();
            },
          ),
        ];
      case InviteAcceptReadiness.unavailable:
      case InviteAcceptReadiness.unknown:
        // [INVITE-PARITY] 모르면 수락하지 않게 한다. 확인되지 않은 상태로
        //   누르게 두면 서버 거절을 사용자가 처음 듣는 자리가 된다.
        //   다시 확인이 다음 행동이다.
        return [
          _inviteActionButton(
            label: '다시 확인',
            color: AppColors.textOnDark,
            bgColor: AppColors.brand,
            loading: false,
            onTap: _loadApplications,
          ),
          accept(enabled: false),
        ];
      case InviteAcceptReadiness.ready:
        return [accept(enabled: true)];
    }
  }

  Widget _inviteActionButton({
    required String label,
    required Color color,
    required Color bgColor,
    required bool loading,
    // [ISG2] null 이면 비활성 — 마감이 지난 초대의 `수락하기`가 그렇다.
    //   누를 수 있게 두고 서버 실패 토스트로 알리는 대신 미리 막는다.
    required VoidCallback? onTap,
  }) {
    final disabled = loading || onTap == null;
    return GestureDetector(
      onTap: disabled ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          color: disabled ? AppColors.grey100 : bgColor,
          borderRadius: BorderRadius.circular(8),
        ),
        // [INVITE-PREACCEPT] 진행 중이면 **보이는** 표시를 준다 — 글자색만
        //   흐려지면 눌렸는지 알 수 없어 다시 누르게 된다.
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading) ...[
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.grey400),
              ),
              const SizedBox(width: 6),
            ],
            Flexible(child: Text(label, style: AppTextStyles.roleAction(color: disabled ? AppColors.grey400 : color))),
          ],
        ),
      ),
    );
  }

  // ─── cancelReason → 사용자 문장 ──────────────────────────────────────────────
  //
  // [R7-APPLICATION-LIFECYCLE.1E] 이 화면에 있던 사전을 지웠다. 같은 이유
  //   코드의 문장이 화면마다 복제되면 한쪽만 고쳐지는 날이 온다 — canonical
  //   은 `ApplicationModel.workerEndReasonSentence` 하나다.

  // ─── 상태 정보 헬퍼 ──────────────────────────────────────────────────────────
}
