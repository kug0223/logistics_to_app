part of 'user_home_screen.dart';

// 근로자 홈 — 수입·연장 제안·서류 정정·신분증 요청·계약 해지·시작 준비 카드.
extension _UserHomeCards on _UserHomeScreenState {
  // ── 수입 현황 — 이번 달 compact (섹션 → IncomeDetailScreen) ──────────
  Widget _buildIncomeSection(BuildContext context, double s, ThemeData theme) {
    // [R7-P2-1 최종] '이번 달'의 기준은 **KST 달력월**이다.
    //   원장(`getMyMonthlyAttendances`)은 서버가 KST 로 잘라 준다. 여기서
    //   기기 로컬 연·월을 쓰면 비-KST 기기에서 라벨과 금액이 **다른 달**을
    //   말하고, KST 1일에 일한 돈이 이번 달에서 빠진다.
    final now = FormatHelper.toKstDate(_now());
    final monthApps = CalendarHelper.getThisMonthApplications(_applications, now);

    // 근무 완료: 관리자가 임금 확정/지급 처리한 금액 (attendance.finalWage)
    final wageCompleted = CalendarHelper.getConfirmedIncome(_attendances, now);

    // 근무 예정: 이번 달 확정 지원서 중 아직 벌 예정인 것 (시급 환산 포함)
    // [PREDEVICE-INCOME-NOSHOW] 미출근 여부만 보면 NO_SHOW·결근이 계속
    //   "벌 예정"으로 남는다 — 그 날은 벌 돈이 0으로 이미 마감됐다.
    //   판정은 CalendarHelper.isScheduledIncome 한 곳에 있다.
    // [AUD-3 M3 · 판정293 §6] 근무 1회 금액은 하루 예상 helper 와 같은 계산(CalendarHelper.expectedShiftWage —
    //   약속 휴게 차감 · 종료=시작/휴게 모름 = 계산 불가 · 월급·유형 모름은 근무 1회 금액 없음). 계산할 수 없는 근무는
    //   합계에 0 으로 넣지 않고 '금액 확인 필요 N건' 으로 따로 말한다.
    var wageScheduled = 0;
    var scheduledUnknown = 0;
    for (final a in monthApps
        .where((a) => AppStatus.confirmedStatuses.contains(a.status))
        .where((a) =>
            CalendarHelper.isScheduledIncome(a, _attendances, now: _now()))) {
      final w = CalendarHelper.expectedShiftWage(a);
      if (w == null) {
        scheduledUnknown++;
      } else {
        wageScheduled += w;
      }
    }

    // 일했지만 금액이 아직 확정되지 않은 근무 — 어느 합계에도 더하지 않는다.
    final settlementPending =
        CalendarHelper.settlementPendingCount(_attendances, now);

    final wageTotal = wageCompleted + wageScheduled;

    return Container(
      color: AppColors.surface,
      // [CP03 Q9] 좌우 화면 여백만 — 섹션 사이 24 는 본문 리듬이 맡는다.
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 섹션 헤더 — 대상 월 행동 `{년}년 {월}월` + 꺾쇠 아이콘 1개(문자열 `›` 삭제). 목적지·대상 월 그대로.
          _sectionHeader(
            context,
            title: '수입 현황',
            actionText: '${TextLayout.keepWords('${now.year}년')} ${TextLayout.unit('${now.month}월')}', // [DU203 C201-2] 연/월 사이만 줄바꿈
            actionLabel: '${now.year}년 ${now.month}월',
            onAction: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => IncomeDetailScreen(
                  initialYear: now.year,
                  initialMonth: now.month,
                ),
              ),
            ),
          ),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          // 신규 사용자 Empty State — 수입 기록 없음
          // [R7-P2-1 후속 P21-E] 근태를 못 읽었으면 "수입이 없다"고 말할 수
          //   없다 — 0원은 조회 성공일 때만 쓸 수 있는 말이다.
          if (!_isLoadingData &&
              !_attendancesFailed &&
              wageCompleted == 0 &&
              wageScheduled == 0 &&
              scheduledUnknown == 0)
            Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(vertical: 20 * s, horizontal: 16 * s),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  Icon(Icons.account_balance_wallet_outlined,
                      color: AppColors.textHint, size: 30 * s),
                  SizedBox(height: 8 * s),
                  Text(TextLayout.keepWords('아직 표시할 수입 금액이 없어요'), // [DU203 C201-3] '없어요' 등 낱말 안 분절 0
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textSecondary,
                      ),
                      textAlign: TextAlign.center),
                  SizedBox(height: 3 * s),
                  // [DU1 구현99 C99-1] 읽어야 하는 안내 — textHint(#BDBDBD, 화면 바탕 1.754:1 실측) → textSecondary.
                  // [DU398 후보] 낱말 안 줄바꿈 0 — 제목과 같은 keepWords, 읽기 이름 원문(B320@2.0 '수 / 입' 분절, DU397 관측)
                  Text(TextLayout.keepWords('확정 금액과 근무 예정 수입이 여기에 표시돼요'),
                      semanticsLabel: '확정 금액과 근무 예정 수입이 여기에 표시돼요',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                      textAlign: TextAlign.center),
                ],
              ),
            )
          else
            // 3행 테이블: 근무 완료 / 근무 예정 / 구분선 / 총 예상 수입
            Container(
              padding: EdgeInsets.all(16 * s),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  // ── 근무 완료 행 — 관리자가 임금 처리 완료한 금액 ──────
                  _incomeRow(
                    s: s,
                    label: '근무 완료',
                    labelColor: AppColors.textSecondary,
                    value: _isLoadingData
                        ? null
                        : (_attendancesFailed
                            ? '확인 못함'
                            : FormatHelper.formatWage(wageCompleted)),
                    valueColor: (!_attendancesFailed && wageCompleted > 0)
                        ? AppColors.successDark
                        : AppColors.textSecondary,
                    valueBold: false,
                  ),
                  // ── 근무 예정 행 — 확정된 미출근 근무의 예상 수입 ────────
                  SizedBox(height: 8 * s),
                  _incomeRow(
                    s: s,
                    label: '근무 예정',
                    labelColor: AppColors.textSecondary,
                    // [AUD-3 M3 · 판정296] 계산할 수 없는 근무가 있으면 부분합·0원을 전체처럼 말하지 않는다.
                    value: _isLoadingData ? null : ExpectedWageText.partialTotal(wageScheduled, scheduledUnknown),
                    valueColor: AppColors.textPrimary,
                    valueBold: false,
                  ),
                  // ── 금액 확인 필요 행 — 근무 예정이지만 예상 금액을 계산할 수 없는 근무 [AUD-3 M3] ──
                  if (!_isLoadingData && scheduledUnknown > 0) ...[
                    SizedBox(height: 8 * s),
                    _incomeRow(
                      s: s,
                      label: '금액 확인 필요',
                      labelColor: AppColors.textSecondary,
                      value: '$scheduledUnknown건',
                      valueColor: AppColors.textPrimary,
                      valueBold: false,
                    ),
                  ],
                  // ── 정산 중 행 — 일했지만 금액이 아직 확정되지 않은 근무 ──
                  // [PREDEVICE-PENDING-WAGE-VISIBILITY] 그 날은 출근했으므로
                  //   근무 예정에서 빠지고, 아직 확정 전이라 근무 완료에도 들어
                  //   가지 않는다. 두 합계 어디에도 없으면 일한 하루가 사라진
                  //   것처럼 보인다. 확정 전 금액을 확정 금액인 양 더하지 않고
                  //   건수만 말한다. 0건이면 줄을 만들지 않는다.
                  if (!_isLoadingData && settlementPending > 0) ...[
                    SizedBox(height: 8 * s),
                    _incomeRow(
                      s: s,
                      label: '정산 중',
                      labelColor: AppColors.textSecondary,
                      value: '$settlementPending건',
                      // [DU595b · 판정139 §3 :42 PP-STATUS-PAIR] '정산 중' 건수 = C2 중립 집계(일반값 textPrimary · 같은 표 '근무 예정' 값과 같다) — 경고 아님.
                      valueColor: AppColors.textPrimary,
                      valueBold: false,
                    ),
                  ],
                  SizedBox(height: 12 * s),
                  Divider(height: 1, color: AppColors.borderLight),
                  SizedBox(height: 12 * s),
                  // ── 예상 수입 합계 ────────────────────────────────────
                  // 합계는 확정 부분을 모르면 만들 수 없다 — 반쪽을 총액이라
                  //   부르지 않는다.
                  _incomeRow(
                    s: s,
                    label: '예상 수입',
                    labelColor: AppColors.brand,
                    value: _isLoadingData
                        ? null
                        : (_attendancesFailed
                            ? '확인 못함'
                            : ExpectedWageText.partialTotal(wageTotal, scheduledUnknown)),
                    valueColor: AppColors.brand,
                    valueBold: true,
                  ),
                  if (_attendancesFailed) ...[
                    SizedBox(height: 10 * s),
                    // [DU306 §12.2·§12.3] 재시도 링크 = brand(infoDark 대신), 실제 receiver 최소 높이 48(글자 밖 빈 곳도 탭).
                    //   문구·목적지·로딩 중 비활성은 그대로다.
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _isLoadingData ? null : () => _loadHomeData(),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: ConceptSpace.minTouch),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.cloud_off_rounded,
                              size: 14 * s, color: AppColors.textSecondary),
                          SizedBox(width: 5 * s),
                          Flexible(
                            child: Text('이번 달 근무 기록을 불러오지 못했어요 · 다시 시도',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.brand,
                                )),
                          ),
                        ]),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }


  // ── [DS-03] 신분증 열람 요청 진입점 ────────────────────────────
  /// 처리 대기 중인 신분증 열람 요청이 있을 때만 표시하는 Compact Card.
  ///
  /// - 표시 판단: 요청 컬렉션 조회 결과 (notification 무관)
  /// - 홈이 담당하는 것: 발견 + 진입. 승인·거절·요청 목록은 다이얼로그가 처리
  /// - 0건이 되면 자동 소멸
  ///
  /// 지원 준비 카드보다 강한 색을 쓰되 경고색(빨강)은 쓰지 않는다.
  /// 사용자 잘못이 아니라 상대방이 보낸 처리 대기 건이다.
  /// [PII-DOC-R1.6.1] 서류 보완 할 일 카드.
  ///
  ///   source는 서버의 OPEN correction이다. 알림이 아니다 — 알림을 읽거나
  ///   지워도 할 일은 남고, 실제로 서류가 해결돼야 사라진다.
  ///
  ///   지급이 막힌 건은 이미 일한 대가가 멈춰 있다는 뜻이므로 가장 먼저
  ///   보여준다. 금액이 사라진 것은 아니라는 말도 함께 한다.
  /// [RENEWAL-PROPOSAL-COMMITMENT] 연장 제안 할 일 카드.
  ///
  ///   source 는 알림이 아니라 제안 문서다. 알림을 읽거나 지워도, 앱을
  ///   다시 켜도 수락/거절하기 전까지 이 카드는 남는다.
  Widget _buildRenewalProposalCard(BuildContext context, double s) {
    if (!_zoneRevealed) return const SizedBox.shrink(); // [PERF-P1]
    if (!_renewalProposalsLoaded) return const SizedBox.shrink();
    if (_renewalProposals.isEmpty) return const SizedBox.shrink();
    final first = _renewalProposals.first;
    final more = _renewalProposals.length - 1;
    // [DU306 Standards §12.2] 연장 제안은 '확정·달성'이 아니라 근로자 응답을 기다리는 요청이다 —
    //   녹색(success) 대신 같은 홈의 기다리는 요청 카드(신분증 열람·초대)와 같은 brand 한 겹.
    const accent = AppColors.brand;
    final start = FormatHelper.toKstDate(first.effectiveStart);
    final end = FormatHelper.toKstDate(first.effectiveEnd);
    final title = more > 0 ? '계약 연장 제안 ${more + 1}건' : '계약 연장 제안';
    final subtitle = '${first.businessName} · '
        '${start.month}/${start.day}~${end.month}/${end.day}';

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9] 간격은 본문 리듬
      child: GestureDetector(
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) =>
                  RenewalProposalScreen(focusProposalId: first.id),
            ),
          );
          if (mounted) _loadHomeData();
        },
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.30)),
          ),
          // [DU306 §12.3] 제목 1줄·부제 2줄 말줄임 제거 — 사업장 이름·연장 기간은 잘리면 다른 제안으로 읽힌다.
          //   같은 홈의 필수응답 카드와 같은 공용 배치(_taskCardRow): 제목은 낱말, 부제는 구분점 조각 사이에서만
          //   줄을 바꾸고, 본문 폭이 모자라면 `확인하기`를 아래 오른쪽 줄로 내린다(카드 전체 탭·목적지 그대로).
          child: _taskCardRow(
            context,
            s,
            icon: Container(
              width: 38 * s,
              height: 38 * s,
              decoration:
                  const BoxDecoration(color: accent, shape: BoxShape.circle),
              child: Icon(Icons.autorenew,
                  size: 20 * s, color: AppColors.textOnDark),
            ),
            iconWidth: 38 * s,
            title: title,
            titleDisplay: TextLayout.keepWords(title),
            titleStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
            subtitle: subtitle,
            subtitleDisplay: TextLayout.phrases(subtitle),
            subtitleStyle: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
            actionText: '확인하기',
            actionStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: accent),
          ),
        ),
      ),
    );
  }

  /// [R7-P2-1 후속 H6-E] 서류 보완 **확인 실패** 표면.
  ///
  ///   있는지 없는지 모른다고만 말한다 — pending Task 를 지어내지 않는다.
  ///   다른 여섯 읽기와 확정 근무·수입 카드는 건드리지 않는다(홈 전체를
  ///   오류 페이지로 바꾸지 않는다).
  Widget _buildCorrectionFailureCard(BuildContext context, double s) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9] 간격은 본문 리듬
      // [DU306 §12.3] `다시 시도` 글자 receiver 가 약 30 높이였다 — 같은 홈의 다른 조회 실패 카드(미퇴근·계약해지)처럼
      //   카드 전체를 같은 재조회(_reloadCorrections, 이 읽기 하나만)로 누르게 한다. 진행 중에는 둘 다 비활성.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _isReloadingCorrections ? null : _reloadCorrections,
        child: Container(
        padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
        decoration: BoxDecoration(
          color: AppColors.grey100,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.divider),
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off_rounded,
                color: AppColors.textHint, size: 22 * s),
            SizedBox(width: 12 * s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('서류 요청을 확인하지 못했어요',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      )),
                  SizedBox(height: 2 * s),
                  Text('요청이 없다는 뜻은 아니에요',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      )),
                ],
              ),
            ),
            SizedBox(width: 8 * s),
            // 이 읽기 하나만 다시 부른다 — 홈 전체를 다시 읽지 않는다.
            GestureDetector(
              onTap: _isReloadingCorrections ? null : _reloadCorrections,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: EdgeInsets.symmetric(
                    horizontal: 8 * s, vertical: 6 * s),
                child: Text(
                  _isReloadingCorrections ? '확인 중' : '다시 시도',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.brand, // [DU306 §12.2] 재시도 = brand(infoDark 대신)
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }


  Widget _buildCorrectionTaskCard(BuildContext context, double s) {
    if (!_zoneRevealed) return const SizedBox.shrink(); // [PERF-P1]
    if (!_correctionsLoaded) return const SizedBox.shrink();
    // [R7-P2-1 후속 H6-E] 조회 실패는 "할 일 없음"이 아니다.
    //
    //   전에는 카드를 숨기고 다음 조회를 기다렸다. 거짓말은 아니었지만
    //   **아무 말도 하지 않았다** — 요청이 있는지 모르는 상태와 없는 상태가
    //   화면에서 같아진다. 그리고 이 요청을 다시 보여주는 다른 화면이 없다:
    //   내 서류 화면은 보완 요청을 읽지 않는다(grep 0건). 즉 실패하면
    //   사용자는 어디서도 단서를 못 받고 다시 시도할 방법도 없었다.
    //
    //   그래서 **없는 할 일을 지어내지 않으면서** 확인에 실패했다고 말하고
    //   다시 시도를 준다. 문구·아이콘은 홈의 기존 실패 어휘를 쓴다.
    if (_correctionSurface.loadFailed) {
      return _buildCorrectionFailureCard(context, s);
    }
    final task = _correctionSurface.primary;
    if (task == null) return const SizedBox.shrink();

    final more = _correctionSurface.tasks.length - 1;
    final subtitle = more > 0 ? '${task.subtitleFor()} · 외 $more건' : task.subtitleFor();
    const accent = AppColors.warning;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9] 간격은 본문 리듬
      child: GestureDetector(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(
              builder: (_) => const DocumentManagementScreen()),
        ),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.30)),
          ),
          // [DU595c · 판정114 §6 :99 · 판정177 §6] 제목 · 부제 말줄임(2줄) 제거 — 같은 홈의 필수응답 카드와 같은 공용 배치(_taskCardRow): 제목은 낱말,
          //   부제는 구분점 조각 사이에서만 줄을 바꾸고 본문 폭이 모자라면 `등록하기`를 아래 오른쪽 줄로(카드 전체 탭 · 목적지 · 표시 조건 그대로).
          //   원 아이콘 = warning 의 진한 짝(warningDark 면 · 흰 글리프 · DU595b J084b 그대로) · 카드 면 · 테두리는 accent(warning) 그대로.
          child: _taskCardRow(
            context,
            s,
            icon: Container(
              width: 38 * s,
              height: 38 * s,
              decoration: const BoxDecoration(
                  color: AppColors.warningDark, shape: BoxShape.circle),
              child: Icon(Icons.assignment_late_outlined,
                  size: 20 * s, color: AppColors.textOnDark),
            ),
            iconWidth: 38 * s,
            title: task.title,
            titleDisplay: TextLayout.keepWords(task.title),
            titleStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
            subtitle: subtitle,
            subtitleDisplay: TextLayout.phrases(subtitle),
            subtitleStyle: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
            // [DU476] 급여 안내 textTertiary · 행동 글자 · 화살표 warningDark — 값 그대로.
            note: task.isPayroll ? '확정된 급여 금액은 그대로 유지돼요' : null,
            noteStyle: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
            actionText: '등록하기',
            actionStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.brand,
            ),
            actionTrailing: Icon(Icons.chevron_right, color: AppColors.brand, size: 20 * s),
            actionTrailingWidth: 20 * s,
          ),
        ),
      ),
    );
  }

  Widget _buildIdRequestCard(BuildContext context, double s, UserProvider up) {
    if (!_zoneRevealed) return const SizedBox.shrink(); // [PERF-P1]
    // LOADING: 첫 조회 전에는 자리 차지 없음
    if (!_idRequestsLoaded) return const SizedBox.shrink();
    // EMPTY (조회 실패 포함): 노출 없음
    if (!_idRequestSurface.isVisible) return const SizedBox.shrink();
    final uid = up.currentUser?.uid;
    if (uid == null) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final accent = theme.primaryColor;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9] 간격은 본문 리듬
      child: GestureDetector(
        onTap: () => _openMyRequests(uid),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.32)),
          ),
          // [CP03 C1] 제목 말줄임(2줄) 제거 — 제목·부제 전문·자연 높이, 낱말 사이에서만 줄바꿈.
          //   본문 폭이 모자라면 `요청 확인`을 아래 오른쪽 줄로(카드 전체 탭·목적지 그대로).
          child: _taskCardRow(
            context,
            s,
            // 채워진 아이콘 배지 — 지원 준비 카드(연한 배지)보다 한 단계 강하게
            icon: Container(
              width: 38 * s,
              height: 38 * s,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
              child: Icon(Icons.badge_outlined, size: 20 * s, color: AppColors.textOnDark),
            ),
            iconWidth: 38 * s,
            title: _idRequestSurface.title,
            titleDisplay: TextLayout.keepWords(_idRequestSurface.title),
            titleStyle: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
            subtitle: _idRequestSurface.subtitle,
            subtitleDisplay: TextLayout.keepWords(_idRequestSurface.subtitle),
            subtitleStyle: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            actionText: '요청 확인',
            actionStyle: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: accent,
            ),
            actionTrailing: Icon(Icons.chevron_right, color: accent, size: 20 * s),
            actionTrailingWidth: 20 * s,
          ),
        ),
      ),
    );
  }

  // ── 계약해지 응답 카드 ──────────────────────────────────────
  //
  // [BLOCKER-TERMINATION-REQUEST-NO-WORKER-TASK]
  //
  //   관리자가 계약해지를 요청하면 승인·거절할 사람은 근로자다. 그런데
  //   홈에는 그 일이 없었고 알림 하나가 유일한 경로였다. 알림을 읽거나
  //   지우면 길이 사라지는데 요청은 D+3 에 자동 승인된다 — 자기 고용이
  //   끝나는 일에 대한 동의가 알림 수명에 묶여 있었다.
  //
  //   `Notification ≠ Task`: 이 카드는 canonical 도메인 상태
  //   (terminationStatus == PENDING) 에서만 파생된다.
  //
  //   신분증 열람 요청 카드와 합치지 않는다 — 정보 제공 동의와 고용 종료
  //   동의는 같은 사건이 아니다.
  Widget _buildTerminationRequestCard(
      BuildContext context, double s, UserProvider up) {
    // LOADING: 첫 조회 전에는 자리 차지 없음 · [PERF-P1] 재조회 중에는 마지막 값 유지 · 첫 표시 전 숨김
    if (!_zoneRevealed || !_mainRoundDone) return const SizedBox.shrink();
    final uid = up.currentUser?.uid;
    if (uid == null) return const SizedBox.shrink();

    final surface = PendingTerminationSurface.from(
      _applications,
      available: !_homeLoadFailed,
    );

    // [ERROR ≠ EMPTY] 확인하지 못한 것을 "요청 없음"으로 접지 않는다.
    //   응답하지 않으면 자동 승인되는 일이라 침묵이 가장 위험하다.
    if (surface.isUnavailable) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9] 간격은 본문 리듬
        child: GestureDetector(
          onTap: _isLoadingData ? null : () => _loadHomeData(),
          child: Container(
            padding:
                EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.borderLight),
            ),
            child: Row(children: [
              Icon(Icons.cloud_off_outlined,
                  size: 20 * s, color: AppColors.textSecondary),
              SizedBox(width: 10 * s),
              Expanded(
                child: Text(
                  '계약해지 요청을 확인하지 못했어요',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              // [DU306 §12.2] 재시도 = 일반 진행 행동 → brand(예전 파랑 infoDark #1976D2 대신). 카드 전체 탭·목적지 그대로.
              Text('다시 시도',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.brand,
                  )),
            ]),
          ),
        ),
      );
    }

    if (!surface.isVisible) return const SizedBox.shrink();

    // 고용이 끝나는 일이다 — 신분증 요청보다 한 단계 강한 색을 쓴다.
    const accent = AppColors.error;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9] 간격은 본문 리듬
      child: GestureDetector(
        onTap: () => _openMyRequests(uid),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.32)),
          ),
          child: Row(
            children: [
              Container(
                width: 38 * s,
                height: 38 * s,
                decoration:
                    const BoxDecoration(color: accent, shape: BoxShape.circle),
                child: Icon(Icons.event_busy_outlined,
                    size: 20 * s, color: AppColors.textOnDark),
              ),
              SizedBox(width: 12 * s),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      surface.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: 3 * s),
                    Text(
                      surface.subtitle,
                      style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
              SizedBox(width: 8 * s),
              Text('요청 확인',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  )),
              Icon(Icons.chevron_right, color: accent, size: 20 * s),
            ],
          ),
        ),
      ),
    );
  }

  // ── 온보딩 배너 ─────────────────────────────────────────────
  /// 지원 준비 Compact Card — APPLICANT ONBOARDING READINESS
  ///
  /// [PII-DOC-R1.5.4] ① 신분 확인 · ② 급여정보 두 항목으로 복구.
  ///
  ///   ALfit은 가입을 가볍게 두는 대신 지원 전에 기본자료를 갖추게 한다.
  ///   그래서 이 둘은 실제로 지원을 막는 항목이고, Home에 있어야 한다.
  ///
  ///   묻는 것은 등록 여부뿐이다 — 관리자 검수 상태(writer 없는
  ///   bankVerificationStatus)는 읽지 않는다. 지급 시점의 유효성은
  ///   R1.6 Payroll Readiness가 따로 판단한다.
  ///
  /// 날짜 Hero보다 시각적 우선순위가 낮은 Compact 스타일.
  /// 탭 → DocumentManagementScreen (내 서류 관리)
  /// [대표 결정 2026-11-25] 오늘의 약속 · 새 확정 근무 Hero 가 있는가 — 있으면 「시작 준비」를 그 아래에 둔다.
  bool get _hasPromiseHero => _heroTodayApp != null || _heroNewConfirmApp != null;

  Widget _buildReadinessCard(BuildContext context, double s, UserProvider up) {
    final user = up.currentUser;
    if (user == null) return const SizedBox.shrink();

    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 대표 결정 2026-11-25] 「시작 준비」 — 일할 지역 → 신분증/외국인등록증 →
    //   급여 계좌·통장사본. 가입 때 묻지 않은 것을 홈에서 단계별로 안내한다. 지원 시점의 서버 gate·사전 안내는 그대로.
    //   판정은 기존 값 그대로(새 판정 0): 지역 = homeRegion 존재 · 신분 = hasIdDocument ·
    //   급여 = 계좌 3필드 + 통장사본 등록 여부(presence only — 검수 상태는 읽지 않는다).
    // ⓪ 일할 지역: 가입 때 묻지 않는다(지역 gate 제거). 없으면 일자리는 전체 지역으로 보인다.
    final hasRegion = user.homeRegion != null;
    // ① 신분 확인: 신분증 이미지 등록 여부 (idCardImagePath 신규 flow + idCardImageUrl legacy 양쪽 허용)
    // [12-06 FSM P6] 반려·재등록 요청된 신분증은 '완료'가 아니다(표시만 · 지원 gate 는 서버 그대로).
    final idNeedsRedo = user.idCardNeedsReupload;
    final hasId = user.hasIdDocument && !idNeedsRedo;
    // ② 급여정보: 계좌 3필드 + 통장사본 등록 여부 (presence only)
    final hasWage = user.hasBankAccount && user.hasBankbookDocument;

    // 하나라도 남으면 모든 줄을 보인다 — 하나만 하면 끝나는 것처럼 말하지 않는다. 전부 끝나면 카드 없음.
    final completed = (hasRegion ? 1 : 0) + (hasId ? 1 : 0) + (hasWage ? 1 : 0);
    if (completed == 3) return const SizedBox.shrink();

    // 국적 미확정(새 계정 · 서류 전)은 두 서류를 같은 틀로 받는다는 것을 말한다. 옛 계정 문구는 '신분증'.
    final idTitle = user.isNationalityUnconfirmed ? '신분증 또는 외국인등록증 등록' : '신분증 등록';
    void openDocuments() => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const DocumentManagementScreen()),
        );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9] 간격은 본문 리듬
      child: StartReadinessCard(
        items: [
          StartReadinessItem(
            icon: Icons.place_outlined,
            title: '일할 지역 고르기',
            // [판정287 C287-02] 거리 계산이 없다 — 행정구역(시·군·구) 우선이라는 실제 동작만 말한다.
            subtitle: '선택한 지역의 일자리를 먼저 보여 드려요',
            done: hasRegion,
            onTap: () => openHomeRegionSetup(context),
          ),
          StartReadinessItem(
            icon: Icons.badge_outlined,
            title: idNeedsRedo ? '신분증 다시 등록' : idTitle,
            subtitle: idNeedsRedo ? '다시 등록해 달라는 요청이 있어요' : '지원하기 전에 한 번 등록해요',
            done: hasId,
            onTap: openDocuments,
          ),
          StartReadinessItem(
            icon: Icons.account_balance_outlined,
            title: '급여 계좌 · 통장사본 등록',
            subtitle: '급여를 받을 본인 계좌예요',
            done: hasWage,
            onTap: openDocuments,
          ),
        ],
      ),
    );
  }

  // ── 지금 지원 가능한 일자리 — 추천 공고 (지원현황 아래) ──────────────
  //
  // 레벨 정의:
  //   Level 0: totalWorkDays == 0 && _applications.isEmpty → 숨김 (Hero C로 충분)
  //   Level 1+: 지원 기록 or 근무 이력 있으면 표시
  //
  // 점수 기준 (높을수록 우선 노출):
  //   preferredJobRegions 일치(city) +3  / district 추가 +2
  //   homeRegion 일치(city) +2           / district 추가 +1
  //   이미 지원한 TO 제외, 마감·만원 TO 제외
  /// [PERF-P6] 홈 추천 섹션에 **보이는** 공고(최대 2)와 STATE — 화면과 사진 미리 불러오기가 같이 쓴다.
  ///   (분류 규칙은 예전 `_buildRecommendSection` 본문 그대로 옮겼다.)
  ({int recState, List<TOModel> tos}) _homeRecommendPick(
      UserModel user, List<TOModel> allRecommended) {
    final homeRegion = user.homeRegion;
    final List<TOModel> displayedTos;
    final int recState; // 0=no_home, 1=A, 2=B, 3=C, 4=D

    if (!_isLoadingData && homeRegion != null) {
      final cityTos = allRecommended
          .where((to) => to.businessCity == homeRegion.city)
          .toList();
      final nonCityTos = allRecommended
          .where((to) => to.businessCity != homeRegion.city)
          .toList();
      if (cityTos.length >= 2) {
        recState = 1;
        displayedTos = cityTos.take(2).toList();
      } else if (cityTos.length == 1) {
        recState = 2;
        displayedTos = [
          cityTos.first,
          if (nonCityTos.isNotEmpty) nonCityTos.first,
        ];
      } else if (nonCityTos.isNotEmpty) {
        recState = 3;
        displayedTos = nonCityTos.take(2).toList();
      } else {
        recState = 4;
        displayedTos = [];
      }
    } else {
      recState = 0;
      displayedTos = allRecommended.take(2).toList();
    }
    return (recState: recState, tos: displayedTos);
  }
}
