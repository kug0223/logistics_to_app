part of 'attendance_check_screen.dart';

// 출퇴근 화면 — 상태별 화면·근무 카드·재확인·배너 그리기(본 파일에서 옮김 · 동작 그대로)
extension _AttendanceCheckView on _AttendanceCheckScreenState {
  /// 읽지 못한 상태 — "근무 없음" 과 구분한다.
  Widget _buildErrorState() {
    return AppEmptyState(
      icon: Icons.cloud_off_outlined,
      iconColor: AppColors.grey500,
      title: '근무 정보를 불러오지 못했어요',
      subtitle: '잠시 후 다시 시도해 주세요.',
      action: TextButton.icon(
        onPressed: _isLoading ? null : _loadTodayWorks,
        icon: const Icon(Icons.refresh, size: 18),
        label: const Text('다시 시도'),
      ),
    );
  }

  /// 지원서를 상한까지만 읽어 오늘 근무가 빠졌을 수 있는 상태 — '없음' 과 구분한다.
  Widget _buildPartialState() {
    return AppEmptyState(
      icon: Icons.manage_search_outlined,
      iconColor: AppColors.grey500,
      title: '지원 내역을 일부만 불러왔어요',
      subtitle: '오늘 근무가 빠졌을 수 있어요. 다시 시도해 주세요.',
      action: TextButton.icon(
        onPressed: _isLoading ? null : _loadTodayWorks,
        icon: const Icon(Icons.refresh, size: 18),
        label: const Text('다시 시도'),
      ),
    );
  }

  /// 빈 상태
  Widget _buildEmptyState() {
    return AppEmptyState(
      icon: Icons.event_busy,
      title: '오늘 확정된 근무가 없습니다',
      subtitle: '새로운 공고에 지원해보세요',
      action: FilledButton.icon(
        onPressed: () {
          final scope = UserTabScope.of(context);
          Navigator.of(context).pop();
          scope?.switchToTab(1);
        },
        icon: const Icon(Icons.search, size: 18),
        label: const Text('공고 보러가기'),
      ),
    );
  }

  /// 출근 버튼 영역 — 이 근무의 근로계약에 동의(양측 서명 완료)해야 열린다.
  ///
  /// [CONTRACT-BEFORE-CHECKIN] 2026-10-25 사용자 지시로 계약 동의를 출근 조건으로 되돌린다.
  ///
  ///   연혁: 2026-09-16 a713dbc([PREDEVICE-CONTRACT-GATE])는 이 화면의 계약 gate 를
  ///   걷어 냈다. 당시 서버 callableCheckIn 은 계약을 읽지 않았고(계약 없는
  ///   CONTRACT_PENDING 도 출근 성공), gate 는 pending_worker 만 막는 뒤집힌
  ///   모양이었으며, 앱만 막아 놓고 다음 날 06:00 자동 NO_SHOW 가 벌점을 주는
  ///   구조라는 이유였다.
  ///
  ///   지금은 사용자 지시("관리자가 확정 시 계약서를 보내고, 지원자가 동의하지
  ///   않으면 출근 버튼 비활성화")에 따라:
  ///     · 서버 callableCheckIn 이 같은 판정(계약 문서 기준)으로 출근을 거절한다.
  ///     · 판정은 지원서 status 가 아니라 계약 문서다 — 초대 수락은 계약 전 CONFIRMED.
  ///     · 계약 없음·사업주 서명 대기·근로자 동의 대기·무효·읽기 실패 → 모두 닫힘.
  ///   자동 노쇼는 바꾸지 않는다(2026-10-25 R1) — 동의하지 않아 출근 기록이 없으면
  ///   기존대로 결근 처리되고, 실제로 일했다면 관리자 근태 정정으로 고친다.
  ///   그래서 안내 문구도 그 결과를 숨기지 않는다.
  Widget _buildCheckInArea(ApplicationModel work) {
    final userProvider = Provider.of<UserProvider>(context, listen: false);
    final uid = userProvider.currentUser?.uid ?? '';
    final gate = CheckInContractGate.evaluate(
        work: work, uid: uid, contracts: _contracts);

    // [SIM-CHECKIN-EARLY] 서버가 아직 받지 않는 시각에는 요청 버튼을 열지 않는다.
    //   그 전에 누르면 위치 안내·권한·GPS 를 다 치른 뒤 서버 거절을 듣는다.
    //   판정의 권위는 그대로 서버다 — 이 화면은 같은 기준으로 미리 말할 뿐이다.
    final opensAt = AttendanceCheckScreen.checkInOpensAt(work, _now());
    final notYetOpen = opensAt != null && _now().isBefore(opensAt);
    if (notYetOpen && gate.allowsCheckIn) _scheduleOpensAtRebuild(opensAt);

    final button = LoadingButton.primary(
      text: '출근하기',
      icon: Icons.login,
      expand: true,
      isLoading: _isProcessing,
      loadingText: _stage,
      onPressed:
          (notYetOpen || !gate.allowsCheckIn) ? null : () async => _checkIn(work),
    );
    final Widget checkInButton = (notYetOpen && gate.allowsCheckIn)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              button,
              SizedBox(height: ResponsiveHelper.spacing(context, 6)),
              Text(
                '${FormatHelper.formatKstMonthDayTime(opensAt).split(' ').last}'
                '부터 출근할 수 있어요',
                textAlign: TextAlign.center,
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.textSecondary),
              ),
            ],
          )
        : gate.allowsCheckIn
            // [UI-4] 지금 상태와 다음 단계를 말한다 — 버튼 하나만 있으면 출근 전인지,
            //   누르면 무엇을 하는지(위치 1회 확인) 화면에서 알 수 없었다.
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '누르면 위치 확인 후 출근해요',
                    textAlign: TextAlign.center,
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.textSecondary),
                  ),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                  button,
                ],
              )
            : button;

    if (gate.allowsCheckIn) return checkInButton;

    final (String title, String body) = switch (gate.state) {
      CheckInContractState.workerPending => (
          '근로계약서에 동의해야 출근할 수 있어요',
          '계약서를 확인하고 동의(서명)하면 출근 버튼이 열려요. '
              '출근 기록이 없으면 기존 기준대로 결근 처리될 수 있어요.',
        ),
      CheckInContractState.employerPending => (
          '사업주 서명을 기다리고 있어요',
          '사업주가 서명한 계약서를 받으면 동의 후 출근할 수 있어요. '
              '사업장 연락처는 근무 상세에서 확인해 주세요.',
        ),
      CheckInContractState.missing => (
          '아직 근로계약서를 받지 않았어요',
          '사업장에서 계약서를 보내면 동의 후 출근할 수 있어요. '
              '사업장 연락처는 근무 상세에서 확인해 주세요.',
        ),
      CheckInContractState.unknown => (
          '계약서 상태를 확인하지 못했어요',
          '확인되기 전에는 출근할 수 없어요. 다시 시도해 주세요.',
        ),
      CheckInContractState.completed => ('', ''),
    };
    final signable = gate.signable;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const ValueKey('checkin-contract-gate'),
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
          decoration: BoxDecoration(
            // [DU581b] 근로자 서명 필요(signable)일 때만 warningBg 면 · warningDark 아이콘/제목 · 설명 textSecondary(판정139 §4 545-R6) — 사업주 서명 대기 · 계약 없음 · 확인 실패 안내와 테두리는 그대로.
            color: signable != null ? AppColors.warningBg : AppColors.yellowWarnBg,
            borderRadius: BorderRadius.circular(8),
            // [DU581c] 서명 필요 안내 테두리 = 중립선 grey200(판정171 §4 DU581b '후속 중립선 정렬 가능' · 감사171 하위 선택) — 그 밖 갈래 테두리는 그대로.
            border: Border.all(color: signable != null ? AppColors.grey200 : AppColors.yellowWarnBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.draw_outlined,
                  color: signable != null ? AppColors.warningDark : AppColors.yellowWarnDark, size: 18),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: ResponsiveHelper.smallStyle(context).copyWith(
                        color: signable != null ? AppColors.warningDark : AppColors.yellowWarnText,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                    Text(
                      body,
                      style: ResponsiveHelper.smallStyle(context).copyWith(
                        color: signable != null ? AppColors.textSecondary : AppColors.yellowWarnText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        if (signable != null) ...[
          // [DU581c] 이 안내가 보이는 동안 하단 서명 띠를 중립면으로 낮춘다(대표 주의 = 이 안내 · 판정171 §4 DU581b) — 크기 0 · 누르기 0.
          const _SignNoticeHold(),
          OutlinedButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => ContractSignScreen(
                  contract: signable,
                  role: 'worker',
                ),
              ),
            ).then((result) async {
              // 서명 결과는 화면이 다시 읽은 계약 문서로만 판단한다(돌아온 값·캐시를 믿지 않는다).
              if (!mounted) return;
              // 서명이 끝났으면(서명 화면이 갱신된 계약을 돌려줌) 서명 화면이 이미 미서명 목록을
              //   새로 읽고 돌아왔다 — 같은 조회를 한 번 더 하지 않는다. 그 밖(뒤로 나옴 등)은 예전처럼 읽는다.
              //   출근 판정 근거(계약 목록)는 아래 다시 읽기가 언제나 새로 받는다.
              if (result is! EmploymentContractModel) {
                await userProvider.refreshPendingContracts();
                if (!mounted) return;
              }
              await _loadTodayWorks();
            }),
            icon: const Icon(Icons.description_outlined, size: 18),
            label: const Text('계약서 확인하고 동의하기'),
            style: OutlinedButton.styleFrom(
              // [DU581b] 계약서 확인하고 동의하기 = brand 글 · brand 외곽선(판정139 §4 545-R6 조작 brand · 이 단추는 서명 필요일 때만 있다).
              foregroundColor: AppColors.brand,
              side: const BorderSide(color: AppColors.brand),
              minimumSize: const Size(double.infinity, 44),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        ] else if (gate.state == CheckInContractState.employerPending ||
            gate.state == CheckInContractState.missing) ...[
          // [U3 / W301-04 · 판정302 §3 · 12-05] '관리자에게 문의' 만 있고 연락할 길이 없었다 —
          //   일정 카드와 같은 근무 상세(사업장 주소·전화하기)를 그대로 연다. 새 연락 채널·추가 조회 0(상세가 스스로 읽는다).
          //   번호가 없는 사업장은 상세에 주소만 보인다 — 없는 번호를 만들지 않는다. 계약 gate·노쇼 정책은 그대로.
          TextButton.icon(
            onPressed: () => DialogHelper.showSheet(
              context,
              isScrollControlled: true,
              useRootNavigator: true,
              builder: (_) => ScheduleDetailDialog(application: work),
            ),
            icon: const Icon(Icons.contact_phone_outlined, size: 18),
            label: const Text('근무 상세·연락처 보기'),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        ] else if (gate.state == CheckInContractState.unknown) ...[
          TextButton.icon(
            onPressed: _isLoading ? null : _loadTodayWorks,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('다시 시도'),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        ],
        checkInButton,
      ],
    );
  }

  /// 근무 카드
  Widget _buildWorkCard(ApplicationModel work, AttendanceModel? attendance) {
    final hasCheckedIn = attendance?.hasCheckedIn ?? false;
    final hasCheckedOut = attendance?.hasCheckedOut ?? false;
    // [DEVICE-MISMATCH-FIX] 출근 기록 없이 예정 시간이 끝난 근무 — 이 화면에서 출근 버튼을 닫는다
    //   (DEV 실측 Zdn7 10:00~11:00: 14:58 에도 출근 버튼이 눌렸다).
    //   서버 callableCheckIn 도 같은 경계로 거절한다([CHECKIN-END-GUARD] SHIFT_ENDED).
    //   [12-06] 장기 근무도 오늘(KST) 근무의 종료로 판정한다(예전: 단기만 · 장기는 버튼이 보이고 서버가 거절).
    final kstToday = FormatHelper.toKstDate(_now());
    final shiftEnded = !hasCheckedIn && work.hasShiftEndedOn(kstToday, _now());
    if (!hasCheckedIn && !shiftEnded) {
      final endsAt = work.shiftEndInstantOn(kstToday);
      if (endsAt != null) _scheduleShiftEndRebuild(endsAt);
    }

    // [DU253] 그림자 카드 → 흰 면·반경 16·grey200 선(S010·S082 와 같은 평평한 카드).
    return Card(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 16)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.grey200),
      ),
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      child: Padding(
        padding: ResponsiveHelper.listPadding(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 사업장 정보
            Row(
              crossAxisAlignment: CrossAxisAlignment.start, // 이름이 여러 줄이면 배지는 첫 줄에
              children: [
                // 단기/장기 배지
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 8),
                    vertical: ResponsiveHelper.spacing(context, 4),
                  ),
                  decoration: BoxDecoration(
                    color: work.isLongTermApplication
                        ? AppColors.longTermBg
                        : AppColors.shortTermBg,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    work.isLongTermApplication ? '장기' : '단기',
                    style: ResponsiveHelper.smallStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                      color: work.isLongTermApplication
                          ? AppColors.longTermDark
                          : AppColors.shortTermDark,
                    ),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  // [DU253] 말줄임 없이 줄을 바꾼다(식별 정보 — 잘리면 어느 근무인지 모른다).
                  //   [v2] 이름은 낱말 단위로(긴 낱말은 가운데에서만) — 'TextLayout.identity'. 읽기 도구에는 원문.
                  child: Text(
                    TextLayout.identity(work.businessName),
                    semanticsLabel: work.businessName,
                    style: ResponsiveHelper.subtitleStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),

            SizedBox(height: ResponsiveHelper.spacing(context, 12)),

            // 근무 정보
            _buildInfoRow(Icons.work_outline, work.selectedWorkType),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            // [DU253] 시안 '오늘의 약속'처럼 근무 시간을 크게 — 이 화면에서 가장 먼저 확인하는 값이다.
            _buildBigTime('${work.startTime} ~ ${work.endTime}'),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            _buildInfoRow(
              Icons.payments_outlined,
              Money.per(work.wage, work.wageType == 'daily' ? '일' : '시간'),
            ),

            Divider(
              height: ResponsiveHelper.spacing(context, 24),
              color: AppColors.dividerLight,
            ),

            // 리컨펌 요청 섹션 (단기 미출근 + reconfirmStatus=='pending'일 때만)
            if (!work.isLongTermApplication &&
                !hasCheckedIn &&
                !shiftEnded &&
                work.reconfirmStatus == 'pending')
              _buildReconfirmSection(work),

            // 출근 상태 정보
            if (hasCheckedIn) ...[
              _buildAttendanceInfo(attendance!),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            ],

            // 출근/퇴근 버튼
            if (attendance?.status == AttendanceModel.statusNoShow ||
                attendance?.status == AttendanceModel.statusAbsent)
              _buildNoShowBanner(attendance!.status)
            else if (shiftEnded)
              _buildShiftEndedBanner()
            else if (!hasCheckedIn && work.hasInvalidSchedule)
              // [B5 invalid] 시작 == 종료 약속 — 서버 출근이 SHIFT_TIME_INVALID 로 거절한다. 누를 것 대신 확인 안내.
              _buildShiftEndedBanner(text: '${WorkerCopyText.shiftTimeInvalid} · 관리자에게 문의해 주세요')
            else if (!hasCheckedIn)
              _buildCheckInArea(work)
            else if (!hasCheckedOut)
              LoadingButton(
                text: '퇴근하기',
                icon: Icons.logout,
                expand: true,
                // [UI-4] 지금 할 행동 하나 = 브랜드 채움(홈 Hero 와 같은 색). 출근·퇴근은
                //   글자·아이콘·위 `출근 완료` 상자로 구별되고, 확인 단계는 그대로다.
                backgroundColor: AppColors.brand,
                isLoading: _isProcessing,
                loadingText: _stage,
                onPressed: () async => _checkOut(work, attendance!),
              )
            else
              Container(
                width: double.infinity,
                padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
                decoration: BoxDecoration(
                  color: AppColors.successBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.successLight),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.check_circle,
                      color: AppColors.successDark,
                      size: ResponsiveHelper.iconSize(context, 20),
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Text(
                      '출퇴근 완료',
                      style: ResponsiveHelper.bodyStyle(context).copyWith(
                        fontWeight: FontWeight.bold,
                        color: AppColors.successDark,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 리컨펌 섹션 — 단기 근무 중 reconfirmStatus=='pending'이고 미출근일 때 카드 내 표시
  /// [SIM-RECONFIRM-ACCESS] 내일 근무의 리컨펌 응답 카드 — 응답만 받는다.
  ///
  ///   근무 카드와 같은 모양이되 출근 요청 영역(`_buildCheckInArea`)·출근 기록
  ///   조회를 붙이지 않는다. 그 근무의 출근은 당일 오늘 근무 카드에서, 기존
  ///   허용 시각(`checkInOpensAt`)부터 열린다.
  Widget _buildUpcomingReconfirmCard(ApplicationModel work) {
    const dow = ['월', '화', '수', '목', '금', '토', '일'];
    final d = FormatHelper.toKstDate(work.workDate);
    final dateLabel = '${d.month}월 ${d.day}일(${dow[d.weekday - 1]})';
    // [DU253] 근무 카드와 같은 평평한 흰 카드.
    return Card(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 16)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.grey200),
      ),
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      child: Padding(
        padding: ResponsiveHelper.listPadding(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '내일 근무 · $dateLabel',
              // '내일 근무 · 날짜' 머리 글 = 일반 강조 brand(같은 카드의 두 번째 파랑 infoDark 정리 · 흰 카드 위 5.58).
              style: ResponsiveHelper.smallStyle(context, color: AppColors.brand)
                  .copyWith(fontWeight: FontWeight.bold),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text(
              TextLayout.identity(work.businessName), //
              semanticsLabel: work.businessName,
              style: ResponsiveHelper.subtitleStyle(context)
                  .copyWith(fontWeight: FontWeight.bold),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            _buildInfoRow(Icons.work_outline, work.selectedWorkType),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            SizedBox(height: ResponsiveHelper.spacing(context, 2)),
            _buildBigTime('${work.startTime} ~ ${work.endTime}'), // [DU253]
            Divider(
              height: ResponsiveHelper.spacing(context, 24),
              color: AppColors.dividerLight,
            ),
            _buildReconfirmSection(work,
                question: '$dateLabel 근무에 출근하실 수 있으신가요?'),
          ],
        ),
      ),
    );
  }

  Widget _buildReconfirmSection(ApplicationModel work, {String? question}) {
    return Container(
      width: double.infinity,
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 14)),
      decoration: BoxDecoration(
        color: AppColors.infoBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.infoLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.help_outline_rounded,
                color: AppColors.infoDark,
                size: ResponsiveHelper.iconSize(context, 16),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
              Text(
                '출근 확인 요청',
                style: ResponsiveHelper.smallStyle(context).copyWith(
                  fontWeight: FontWeight.bold,
                  color: AppColors.infoDark,
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          Text(
            question ?? '오늘 근무에 출근하실 수 있으신가요?',
            style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 10)),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _isReconfirming
                      ? null
                      : () async {
                          // [SIM-RECONFIRM-DECLINE-ALIGN] 서버는 '출근 불가'를 기존 확정취소와
                          //   같은 기준(시작 5분 전부터 노쇼 제재)으로 처리한다. 누르기 전에
                          //   같은 안내·같은 시각 기준을 보여 준다 — 기존 확정취소 확인창 그대로.
                          final noShows = Provider.of<UserProvider>(context, listen: false)
                                  .currentUser
                                  ?.recentNoShowCount ??
                              0;
                          final result = await ConfirmCancelDialog.show(
                            context: context,
                            workDate: work.workDate,
                            workType: work.selectedWorkType,
                            timeRange: '${work.startTime}~${work.endTime}',
                            businessName: work.businessName,
                            currentNoShowCount: noShows,
                            scheduledStartTime: work.startTime,
                            now: _now(),
                          );
                          if (result == ConfirmCancelResult.proceed && mounted) {
                            await _respondToReconfirm(work, 'declined');
                          }
                        },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.grey600,
                    side: BorderSide(color: AppColors.grey300),
                    padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 8),
                    ),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                  ),
                  child: Text(
                    '아니요, 취소할게요',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
                  ),
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: FilledButton(
                  onPressed: _isReconfirming
                      ? null
                      : () => _respondToReconfirm(work, 'confirmed'),
                  style: FilledButton.styleFrom(
                    // '네, 출근합니다' = 대표 행동 brand 채움(흰 글 5.58 · 출근하기 · 퇴근하기와 같은 색).
                    backgroundColor: AppColors.brand,
                    padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 8),
                    ),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                  ),
                  child: Text(
                    '네, 출근합니다',
                    style: ResponsiveHelper.smallStyle(context)
                        .copyWith(color: AppColors.textOnDark, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 노쇼/결근 안내 배너
  /// [DEVICE-MISMATCH-FIX] 출근 기록 없이 근무 시간이 끝났다 — 누를 것이 없다.
  ///   노쇼 확정은 서버 자동 처리(다음 날 06:00) 또는 관리자 몫이므로
  ///   여기서 `노쇼`라고 단정하지 않는다.
  Widget _buildShiftEndedBanner({String text = WorkerCopyText.shiftEndedNoCheckIn}) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.warningLight),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.event_busy,
            color: AppColors.warningDark,
            size: ResponsiveHelper.iconSize(context, 20),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Flexible(
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: ResponsiveHelper.bodyStyle(context).copyWith(
                fontWeight: FontWeight.bold,
                color: AppColors.warningDark,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoShowBanner(String status) {
    final isNoShow = status == AttendanceModel.statusNoShow;
    // 명시 결근 결과 = 노쇼와 같은 error 짝(면 errorBg · 선 errorLight · 아이콘/글 errorDark).
    //   시간이 지난 미출근 배너(_buildShiftEndedBanner)는 warning 그대로 — 노쇼/결근 문구만 isNoShow 로 가른다.
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: AppColors.errorBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: AppColors.errorLight,
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.block,
            color: AppColors.errorDark,
            size: ResponsiveHelper.iconSize(context, 20),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Text(
            StatusPresentations.attendanceOutcome(isNoShow ? AttendanceModel.statusNoShow : AttendanceModel.statusAbsent), // [12-07 U4]
            style: ResponsiveHelper.bodyStyle(context).copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.errorDark,
            ),
          ),
        ],
      ),
    );
  }

  /// 정보 행
  Widget _buildInfoRow(IconData icon, String text) {
    return Row(
      children: [
        Icon(
          icon,
          size: ResponsiveHelper.iconSize(context, 16),
          color: AppColors.grey600,
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 8)),
        Expanded(
          // [DU253] 보조색, 말줄임 없이 줄바꿈(큰 글자에서 업무명·시급이 잘리지 않게).
          child: Text(
            text,
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary),
          ),
        ),
      ],
    );
  }

  /// [DU253] 근무 시간 — 시안 '오늘의 약속'의 큰 시간 글자(22 bold 본문색). 문자열은 그대로다.
  Widget _buildBigTime(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.bold,
        color: AppColors.textPrimary,
        letterSpacing: -0.3,
      ),
    );
  }

  /// "HH:mm:ss" → "HH:mm"
  String _punchLine(PunchText t) => '${t.label} 시각: ${t.value}';

  String _trimSeconds(String? t) {
    if (t == null) return '-';
    return Kst.trimToHm(t);
  }

  /// 출근 정보 카드
  Widget _buildAttendanceInfo(AttendanceModel attendance) {
    // 상태에 따른 색상/아이콘/라벨
    final Color bgColor;
    final Color borderColor;
    final Color iconColor;
    final IconData icon;
    final String label;

    if (attendance.hasCheckedOut) {
      if (attendance.isEarlyLeave) {
        bgColor = AppColors.warningBg;
        borderColor = AppColors.warningLight;
        iconColor = AppColors.warningDark;
        icon = Icons.directions_run;
        label = '조퇴';
      } else {
        bgColor = AppColors.successBg;
        borderColor = AppColors.successLight;
        iconColor = AppColors.successDark;
        icon = Icons.check_circle;
        label = '출퇴근 완료';
      }
    } else if (attendance.isLate) {
      bgColor = AppColors.warningBg;
      borderColor = AppColors.warningLight;
      iconColor = AppColors.warningDark;
      icon = Icons.warning_amber_rounded;
      label = '지각';
    } else {
      bgColor = AppColors.infoBg;
      borderColor = AppColors.infoLight;
      iconColor = AppColors.infoDark;
      icon = Icons.check_circle;
      label = '출근 완료';
    }

    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: iconColor, size: ResponsiveHelper.iconSize(context, 20)),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Text(
                label,
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                  fontWeight: FontWeight.bold,
                  color: iconColor,
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          Text(
            // [12-07 P2] 저장 시각 = 인정 시각 — 실제 시각과 다르면 함께 보인다.
            _punchLine(AttendancePunchText.of(isCheckIn: true, finalText: _trimSeconds(attendance.checkIn), finalHm: attendance.checkIn, originalHm: attendance.originalCheckIn)),
            style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
          ),
          if (attendance.hasCheckedOut) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Text(
              _punchLine(AttendancePunchText.of(isCheckIn: false, finalText: _trimSeconds(attendance.checkOut), finalHm: attendance.checkOut, originalHm: attendance.originalCheckOut)),
              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Text(
              // [12-06 표시 A] 급여 계산 뒤 = 실근무(휴게 제외) · 계산 전 = 출근~퇴근 경과(휴게 포함)라고 이름을 붙인다.
              attendance.recognizedWorkMinutes != null
                  ? '근무 시간: ${(attendance.recognizedWorkMinutes! / 60).toStringAsFixed(1)}시간 (휴게 제외)'
                  : '출근~퇴근: ${attendance.workHours?.toStringAsFixed(1) ?? '-'}시간 (휴게 포함)',
              style: ResponsiveHelper.smallStyle(context).copyWith(
                fontWeight: FontWeight.bold,
                color: AppColors.grey800,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
