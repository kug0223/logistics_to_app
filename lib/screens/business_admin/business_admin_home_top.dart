part of 'business_admin_home_screen.dart';

// 관리자 홈 — 상단 영역: 상태 배너 · 급여 탭 드릴다운 · 머리(이름·배지·역할 전환) · 큰 운영 머리 ·
//   첫 공고 준비 카드 · 섹션 배치·머리. State 의 값·loader 는 본 파일(business_admin_home_screen.dart)에 있다.
extension _HomeTopSections on _BusinessAdminHomeScreenState {
  // ── STATE P/A/B 배너 ───────────────────────────────────────────

  /// STATE-specific 배너: STATE C(정상) → SizedBox.shrink()
  Widget _buildStateBanner(BuildContext context, double s, ThemeData theme, UserProvider up) {
    final accountPending = up.currentUser?.accountStatus == 'pending';

    // STATE P: 계정 확인 대기 (외국인)
    if (accountPending) {
      return _stateBannerCard(context, s,
          icon: Icons.access_time,
          iconColor: AppColors.warning,
          title: '계정 확인 중',
          subtitle: '신분증 확인이 완료되면 이용할 수 있어요',
          bgColor: AppColors.warning.withValues(alpha: 0.08),
          borderColor: AppColors.warning.withValues(alpha: 0.30));
    }

    if (_hasApprovedBusiness == null) {
      return const SizedBox.shrink(); // 로딩 중 — 배너 없음
    }

    // STATE A: 사업장 없음 (SUB_ADMIN은 사업장 등록 CTA 불필요 — 소유권 없음)
    if (_businesses.isEmpty) {
      // [DECIDE1 PM-1] 사업장 등록 CTA = 소유자만(슈퍼관리자·일반 사용자·미로드 = 닫힘).
      if (!AdminPermissions.fromUserProvider(up).isOwner) return const SizedBox.shrink();
      return _stateABanner(context, s, theme);
    }

    // [BUSINESS-ARCHIVE] STATE D: 모든 사업장이 운영 종료·중지
    if (!_hasApprovedBusiness! && _allBusinessesClosed) {
      return _stateBannerCard(context, s,
          icon: Icons.storefront_outlined,
          iconColor: AppColors.grey600,
          title: _businesses.every((b) => b.isClosedByOwner)
              ? '운영을 종료한 사업장이에요'
              : '운영이 중지된 사업장이에요',
          subtitle: _BusinessAdminHomeScreenState._closedBusinessGuide,
          bgColor: AppColors.grey100,
          borderColor: AppColors.grey300);
    }

    // STATE B: 사업장 승인 대기
    if (!_hasApprovedBusiness!) {
      return _stateBannerCard(context, s,
          icon: Icons.hourglass_top,
          iconColor: theme.primaryColor,
          title: '사업장 승인 대기',
          subtitle: '운영팀 검토 중 · 승인되면 이용 가능',
          bgColor: theme.primaryColor.withValues(alpha: 0.06),
          borderColor: theme.primaryColor.withValues(alpha: 0.20));
    }

    return const SizedBox.shrink(); // STATE C: 배너 없음
  }

  /// STATE A: 사업장 등록 CTA 배너
  Widget _stateABanner(BuildContext context, double s, ThemeData theme) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20 * s, 0, 20 * s, 20 * s),
      child: Container(
        padding: EdgeInsets.all(16 * s),
        decoration: BoxDecoration(
          color: theme.primaryColor.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: theme.primaryColor.withValues(alpha: 0.20)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Container(
                width: 36 * s, height: 36 * s,
                decoration: BoxDecoration(
                  color: theme.primaryColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.business_outlined,
                    color: theme.primaryColor, size: 20 * s),
              ),
              SizedBox(width: 10 * s),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  // 카드 제목 17/1.3/700 · 다음 단계 본문 16/1.5/400 textPrimary(역할표 §5 · :78 · J4).
                  Text('사업장 등록', style: AppTextStyles.roleCardTitle()),
                  const SizedBox(height: 2),
                  Text(TextLayout.keepWords(AdminCopyText.registerBusinessFirst),
                      semanticsLabel: AdminCopyText.registerBusinessFirst,
                      style: AppTextStyles.roleBody()),
                ]),
              ),
            ]),
            SizedBox(height: 12 * s),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: Icon(Icons.add_business, size: 16 * s),
                // 조작 16/1.3/700(roleAction) — ButtonStyle.textStyle 의 색은 쓰이지 않고 foregroundColor(흰색)가 글자색이다.
                label: const Text('사업장 등록'),
                style: ElevatedButton.styleFrom(
                  textStyle: AppTextStyles.roleAction(),
                  backgroundColor: theme.primaryColor,
                  foregroundColor: AppColors.textOnDark,
                  padding: EdgeInsets.symmetric(vertical: 10 * s),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => _safeNavigate(() async {
                  await Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const BusinessFormScreen()));
                  // [P2-01] 사업장/사용자 canonical 상태가 바뀌었으면
                  //   _firstPosting도 같은 복귀 안에서 다시 계산한다.
                  //   _reloadReadiness()가 _loadApprovedBusinessStatus()를
                  //   먼저 await하므로 중복 호출이 아니고 순서도 보장된다.
                  if (mounted) unawaited(_reloadReadiness());
                }),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 공통 배너 카드 (STATE P, STATE B)
  Widget _stateBannerCard(BuildContext context, double s, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required Color bgColor,
    required Color borderColor,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20 * s, 0, 20 * s, 20 * s),
      child: Container(
        padding: EdgeInsets.all(14 * s),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: borderColor),
        ),
        child: Row(children: [
          Icon(icon, color: iconColor, size: 22 * s),
          SizedBox(width: 10 * s),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // 카드 제목 17/1.3/700 · 제한 원인 · 다음 단계 본문 16/1.5/400 textPrimary(역할표 §5 · :78 · J4).
              Text(TextLayout.keepWords(title), semanticsLabel: title, style: AppTextStyles.roleCardTitle()),
              const SizedBox(height: 2),
              Text(TextLayout.keepWords(subtitle), semanticsLabel: subtitle, style: AppTextStyles.roleBody()),
            ]),
          ),
        ]),
      ),
    );
  }

  // ── 드릴다운 헬퍼 (클래스 메서드, 이전엔 _buildTodaySummary 내부 클로저) ──
  Future<String?> _pickBizFromSummary({
    required BuildContext context,
    required String sheetTitle,
    required int totalCount,
    required List<String> bizIds,
    required Map<String, int> countPerBiz,
    String? secondaryLabel,
    Map<String, int>? secondaryCountPerBiz,
  }) async {
    if (bizIds.isEmpty) return null;
    if (bizIds.length == 1) return bizIds.first;
    final businesses = await _getBusinesses();
    final nameMap = {for (final b in businesses) b.id: b.name};
    final items = bizIds.map((id) => BizDrillDownItem(
      businessId:     id,
      businessName:   nameMap[id] ?? id,
      count:          countPerBiz[id] ?? 0,
      secondaryCount: secondaryCountPerBiz?[id],
      secondaryLabel: secondaryLabel,
    )).toList();
    if (!context.mounted) return null;
    return BusinessActionDrillDownSheet.show(
      context, title: sheetTitle, totalCount: totalCount, items: items,
    );
  }

  Future<void> _toPayrollTabDrilldown({
    required BuildContext context,
    required int tab,
    required String sheetTitle,
    required List<String> bizIds,
    required Map<String, int> countPerBiz,
    bool showAllOutstanding = false,
    bool showPendingSettlementOnly = false,
    String? secondaryLabel,
    Map<String, int>? secondaryCountPerBiz,
  }) async {
    final up = context.read<UserProvider>();
    if (!_verified(up, Perm.manageWage)) {
      _permBlockedToast(up, Perm.manageWage, '급여 관리 권한이 없어요');
      return;
    }
    final now = Kst.today(); // [DECIDE1 DR-2] 이번 달 = KST
    final bizId = await _pickBizFromSummary(
      context:              context,
      sheetTitle:           sheetTitle,
      totalCount:           countPerBiz.values.fold(0, (a, b) => a + b),
      bizIds:               bizIds,
      countPerBiz:          countPerBiz,
      secondaryLabel:       secondaryLabel,
      secondaryCountPerBiz: secondaryCountPerBiz,
    );
    if (bizId == null || !context.mounted) return;
    final businesses = await _getBusinesses();
    final bizName = businesses.where((b) => b.id == bizId).firstOrNull?.name;
    if (!context.mounted) return;
    // Home Task → target domain tab context.
    // target tab popUntil(root) + switch bottom nav + push detail.
    // Back → PayrollOverviewScreen (정산 root). direct-push fallback 금지.
    // route local variable 추출 — popped listener용
    final route = MaterialPageRoute<void>(
      builder: (_) => PayrollPaymentDashboardScreen(
        businessId:                bizId,
        businessName:              bizName,
        year:                      now.year,
        month:                     now.month,
        initialTab:                tab,
        showAllOutstanding:        showAllOutstanding,
        showPendingSettlementOnly: showPendingSettlementOnly,
      ),
    );
    final pushed = AdminTabSwitcher.instance.switchToTabAndPush(
      AdminTabSwitcher.payrollTab,
      route,
    );
    if (!pushed) {
      debugPrint(
        '[HomeNav] _toPayrollTabDrilldown: switchToTabAndPush 실패'
        ' — shell 미등록 또는 정산 탭 비가시',
      );
      return;
    }
    // Dashboard pop 시 Home summary 갱신
    // route.popped: Dashboard가 Settlement Navigator에서 pop될 때 complete.
    // _safeNavigate lock과 독립 — navigation transaction 완료 후 즉시 해제.
    unawaited(
      route.popped.then((_) {
        if (!mounted) return;
        unawaited(_loadCanonicalSummary());
      }),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // 헤더 (white base)
  // ─────────────────────────────────────────────────────────────
  Widget _buildHeader(BuildContext context, double s, String name, UserProvider up) {
    final theme = Theme.of(context);
    final isSub = up.currentUser?.isSubAdmin == true;
    return Container(
      // [HOME-V2-08D.1] page header bar — grouped surface가 아니므로
      //   border/radius 없이 surface 토큰만 쓴다.
      color: AppColors.surface,
      // [CP04] 왼쪽 여백은 큰 운영 머리·섹션과 같은 gutter(<360 16, 그 외 20) — 같은 세로선에 맞춘다.
      // 아래 0. 마지막 머리 묶음(사업장 줄·권한 요약, SubAdmin 이면 뒤 역할 전환까지) → 큰 운영 머리 합계 8 은
      //   _buildOpsHead 의 위 여백 [_kHeadToHero] 하나가 맡는다(이전 아래 12*s + 16 = W 약 26.8 / B 26.2).
      //   위 8 → 0(배율 s 를 곱하지 않는다 — 지원자 홈과 같은 값). 로고 잉크 top = 머리 시작 + (행 높이 − 28)/2 + 2 —
      //   배너 숨김·행 48 이면 SafeArea top + 12.
      padding: EdgeInsets.fromLTRB(_gutter(context), 0, 16 * s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 상단: 로고 + 알림/프로필 버튼
          // 브랜드 표시를 지원자 홈과 같은 한 벌로 — 지원자는 그라데이션 원(32)+전경 아이콘·브랜드색 20/w900,
          //   관리자는 다른 asset(24, 배경 없음)·본문색 17/w800 이라 같은 앱의 두 홈이 다른 로고로 읽혔다.
          //   역할 구별은 아래 '관리자'/SubAdmin 배지와 사업장 줄이 맡는다(이름·배지·사업장 범위는 그대로).
          // [CP01] 로고 = 공용 글자 로고(고정 그림, 정본 DU_concept_precise_spec_audit §3) — 지원자 홈과 같은 한 벌.
          //   원형 앱 아이콘 장식·예전 파랑(infoDark) 글자를 대체한다.
          Row(children: [
            const AlfitWordmark(),
            const Spacer(),
            // 머리 위 여백 0 → 배지 위 끝도 버튼 위(0)에 둔다(기본 −4 는 SafeArea 위로 4 돌출). 지원자 홈과 같다.
            NotificationBadge(
              badgeTop: 0,
              child: _headerBtn(context, s, Icons.notifications_outlined,
                  label: '알림',
                  onTap: () => _safeNavigate(() async {
                    await Navigator.push(context,
                        MaterialPageRoute(builder: (_) => const NotificationScreen()));
                  })),
            ),
            // [U304b-B · 판정304b §8 K] 알림 옆 관리(settings_outlined) 버튼과 그 전용 간격을 뺐다(대표 확정).
            //   하단 '관리' 탭과 같은 목적지(AdminTabSwitcher.settingsTab)로 가는 중복 입구였다.
            //   관리 목적지·하단 탭 이름/선택·권한·SettingsScreen 도달은 그대로다. 관리 4 → 홈 0 의
            //   준비 상태 재조회 owner 는 이 버튼이 아니라 `_onHomeReactivated` 다(등록·해제·겹침 가드 유지).
            //   `_headerBtn` 은 알림이 계속 쓴다.
          ]),
          // 행동행(로고·알림 48) 아래 → 계정 메타(이름·역할) 위 8 — 지원자 홈과 같은 관계(이전 10*s).
          const SizedBox(height: 8),
          // [HOME-V2-08D.1] 이름 + 배지 + [PH1] 사업장/권한 컨텍스트
          //
          // `안녕하세요,`를 빼고 이름을 22px bold → 15px w700로 내렸다.
          // Header는 이 화면에서 **정체성**을 말하는 자리이지 주인공이 아니다.
          // 22px는 화면 전체 최대 텍스트라, 앞으로 들어올 Adaptive Hero(17px)가
          // 그보다 작아져 위계가 뒤집히는 구조였다. greeting 줄과 그 아래
          // 2px spacer도 함께 걷어내 header 높이가 실제로 줄어든다.
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // [CP01] 이름과 역할 배지가 한 줄에 다 들어가지 않으면(긴 이름·긴 사업장·큰 글자) 배지를 다음 줄로 내린다.
            //   예전 Row+Flexible 은 배지 폭만큼 이름을 한 줄 말줄임으로 잘랐다. 이름은 말줄임 없이 전문·자연 높이(글자 크기 그대로).
            // 메타 내부 4 — 이름↔역할 배지가 다음 줄로 내려갈 때의 줄 간격(이전 4*s).
            Wrap(
              spacing: 8 * s,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // [CP04 · CP01 인계] 표시만 낱말 묶음 — 긴 이름의 마지막 낱말과 `님`이 갈리지 않게(의미 이름 원문).
                // 이름 = 역할표 '사람 이름' 카드 · 목록 제목 17/1.3/700/0(이전 15/1.2/700/−0.2 · 음수 자간 없음).
                Text(TextLayout.keepWords('$name님'),
                    semanticsLabel: '$name님',
                    style: AppTextStyles.roleCardTitle()),
                isSub ? _subAdminBadge(context, s, up, theme) : _adminBadge(s, theme),
              ],
            ),
            // [PH1] Owner: 사업장 컨텍스트 (단일 이름 or "N개 사업장 관리")
            if (!isSub && _businesses.isNotEmpty) ...[
              const SizedBox(height: 4), // 메타 내부 4(이전 4*s)
              // [ADMIN-HOME.31] 392·2.0 에서 긴 사업장명이 한 줄 말줄임으로 사라졌다('…두 번째 물…').
              //   이 줄이 '어느 사업장의 홈인가'를 말한다 — 낱말 단위로 두 줄까지 보이고, 그래도 넘치면
              //   말줄임(세 줄 이상 늘려 header 가 화면을 밀지 않게). 원문은 접근성 이름.
              // [CP04] 중요한 범위 정보는 말줄임 없이 전문·자연 높이(정밀 §8 B 규칙 1). 낱말 단위로만 줄바꿈(identity 의
              //   긴 낱말 중간 분할을 쓰지 않는다). 메타 14/400.
              Text(
                _businesses.length == 1
                    ? TextLayout.keepWords(_businesses.first.name)
                    : '${_businesses.length}개 사업장 관리',
                semanticsLabel: _businesses.length == 1 ? _businesses.first.name : null,
                style: ConceptText.meta(),
              ),
            ],
            // [PH1] SubAdmin: 권한 요약 compact 1줄
            if (isSub && up.permissionsLoaded) ...[
              const SizedBox(height: 4), // 메타 내부 4(이전 4*s)
              _buildPermissionSummaryLine(s, up),
            ],
          ]),
          // SubAdmin 전용: 모드 토글 (반응형 라우팅 기반)
          // 메타 → 뒤 역할 전환 사이(10*s)·토글 자체 높이·내부 간격·48 receiver 는 그대로 —
          //   토글을 가로질러 8 을 강요하지 않는다. 토글 아래 → 큰 머리 합계 8 은 _kHeadToHero 가 맡는다.
          if (isSub) ...[
            SizedBox(height: 10 * s),
            Row(children: [
              const Spacer(),
              _buildSubAdminModeToggle(context, s, up, theme),
            ]),
          ],
        ],
      ),
    );
  }

  /// [CP04] 큰 운영 머리(정밀 §8·§9) — 헤더 →16→ `오늘 운영을 한눈에` 24/700 →4→ KST 오늘 날짜 14/400 + (허용 시) `+ 공고 등록`.
  ///   등록은 기존 `_canCreatePosting`·`_openCreatePosting`(승인 게이트·root 생성 경로·복귀 갱신) 그대로, 의미 이름 `공고 등록`,
  ///   receiver ≥48. 날짜와 한 줄에 들어가지 않으면 등록을 날짜 아래 오른쪽 줄로 내린다(말줄임·축소 없음).
  ///   날짜는 홈의 같은 시각 기준(주입 clock, 없으면 실제 now — production 동작 그대로).
  /// 마지막 머리 묶음 아래 → 큰 운영 머리 위 = 합계 8(머리 아래 여백 0 + 이 값).
  ///   지원자 홈이 같이 쓰던 ConceptSpace.headerToHero(16)는 바꾸지 않는다(다른 소비처 보존).
  static const double _kHeadToHero = 8;

  Widget _buildOpsHead(BuildContext context, UserProvider up) {
    final g = _gutter(context);
    final today = FormatHelper.toKstDate((_reads.clock ?? AppClock.now)());
    final dateText = '${today.month}월 ${today.day}일 ${Kst.weekdayKo(today)}요일';
    const title = '오늘 운영을 한눈에';
    final actionStyle = AppTextStyles.roleAction(); // [DU555] 조작 16/1.3/700 brand(이전 14/1.3)
    final actionDisplay = '+${String.fromCharCode(0xA0)}${TextLayout.keepWords('공고 등록')}';
    Widget? action;
    if (_canCreatePosting(up)) {
      void open() => _openCreatePosting(context);
      action = Semantics(
        container: true,
        button: true,
        label: '공고 등록',
        excludeSemantics: true,
        onTap: open,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: open,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: ConceptSpace.minTouch, minHeight: ConceptSpace.minTouch),
            child: Align(
              alignment: Alignment.topRight,
              widthFactor: 1,
              heightFactor: 1,
              child: Text(actionDisplay, semanticsLabel: '공고 등록', style: actionStyle),
            ),
          ),
        ),
      );
    }
    final date = Text(dateText, style: AppTextStyles.roleSupport()); // [DU555] 날짜 부연 = 보조 14/1.45 textSecondary(이전 14/1.4)
    final act = action;
    return Padding(
      padding: EdgeInsets.fromLTRB(g, _kHeadToHero, g, 0), // 머리 →8→ 큰 운영 머리
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(TextLayout.keepWords(title), semanticsLabel: title, style: AppTextStyles.roleHomeHero()), // [DU555] Home 대표 문구 26/1.25/700/−0.2(이전 24/1.3)
        const SizedBox(height: ConceptSpace.heroToDate),
        if (act == null)
          Align(alignment: Alignment.centerLeft, child: date)
        else
          LayoutBuilder(builder: (context, c) {
            final need = _oneLineWidth(context, dateText, AppTextStyles.roleSupport()) + 8 +
                _oneLineWidth(context, actionDisplay, actionStyle);
            if (need <= c.maxWidth) {
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: date), const SizedBox(width: 8), act]);
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              Align(alignment: Alignment.centerLeft, child: date),
              Align(alignment: Alignment.centerRight, child: act),
            ]);
          }),
      ]),
    );
  }

  // ── [U304b-B] Hero — 첫 준비 영역 하나만 ─────────────────────────────
  //
  // 판정304b §4: 첫 사업장·첫 공고 준비는 **기존 준비 영역 하나**가 맡고, 네 섹션의
  // 정상/문제 Hero 를 또 만들지 않는다. 예전 Hero 의 `N명 추가 필요`·`근태 N건`·
  // `오늘 첫 근무는 …`·`오늘 근무 현황이에요` 는 같은 사실을 오늘의 근무(상황)·
  // 처리할 일(행동)이 이미 말한다 — 중복이었다. 오류·부분 조회도 각 섹션이 자기 자리에서
  // 말한다(어느 지표가 실패했는지 구별). `공고 없음`·`작성 중` 은 공고 현황이 말한다.

  /// 첫 공고 준비 카드를 보이는가 — 소유자 · 준비 확인 완료 · 미완료 단계 있음 · 운영 중 사업장.
  bool _showSetupCard(UserProvider up) {
    if (!AdminPermissions.fromUserProvider(up).isOwner) return false; // [DECIDE1 PM-1] 소유자만
    if (!_readinessLoaded || _allBusinessesClosed) return false;
    final r = _firstPosting;
    return r != null && !r.allReady;
  }

  Widget _buildAdaptiveHero(
      BuildContext context, double s, ThemeData theme, UserProvider up) {
    if (!_showSetupCard(up)) return const SizedBox.shrink();
    return _buildPostingSetupCard(context, s, theme);
  }

  /// 공고 생성/편집 권한 — 기존 permission 계약 그대로.
  /// (서버 게이트 callableCreateTO canManageTo 검증과 같은 기준)
  /// [CROSS-DOMAIN-R5.1F.5] 선택 사업장 권한 — **확인된 허용**에서만 true.
  ///
  /// 예전에는 `!isSub || up.can(...)` 이었다. bool 하나라서 구독이 죽어
  /// 마지막 값만 남은 상태와 방금 확인한 허용이 구분되지 않았고, 그 값으로
  /// Task와 CTA가 계속 열려 있었다. 이제 네 상태 중 allowed만 통과시킨다 —
  /// error/unknown은 fail-closed다(값을 지우는 것이 아니라 쓰지 않는 것이다).
  /// 소유자는 `checkCurrentBusiness`가 먼저 allowed로 돌려주므로 영향이 없다.
  ///
  /// [R6 J20·J22·J25] 판정은 AdminPermissions.checkFocus 하나 — 서브관리자 = 선택 사업장(구독 오류·읽기 실패 =
  /// 확인 실패), 사장 = 관리 사업장 전체, 사용자 불러오기 전 = 모름(허용 아님).
  PermissionCheck _focusCheck(UserProvider up, Perm perm) => AdminPermissions.fromUserProvider(up).checkFocus(perm);

  bool _verified(UserProvider up, Perm perm) => _focusCheck(up, perm) == PermissionCheck.allowed;

  /// 실행 직전 막힘 안내 — 확인된 거부만 [deniedMessage], 모름/확인 실패는 '확인하지 못했어요'(J25).
  void _permBlockedToast(UserProvider up, Perm perm, String deniedMessage) {
    final m = _focusCheck(up, perm).blockedMessage(deniedMessage);
    if (m != null) ToastHelper.showWarning(m);
  }

  bool _canCreatePosting(UserProvider up) => _verified(up, Perm.manageTo);

  /// [HOME-V2-08D.2] 공고 등록 — Jobs 탭의 생성 버튼과 같은 경로다.
  void _openCreatePosting(BuildContext context) {
    unawaited(_safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!mounted) return;
          final up = context.read<UserProvider>();
          final initBizId = up.isSubAdmin ? up.effectiveBusinessId : null;
          await NavigationHelper.push<bool>(
            context,
            destination: AdminCreateTOScreen(initialBusinessId: initBizId),
            useRootNavigator: true,
            onChanged: () {
              if (!mounted) return;
              // 새 공고는 Home의 lifecycle signal과 인력 현황을 모두 바꾼다.
              unawaited(_loadStaffingReadiness());
              unawaited(_reloadReadiness());
              WorkforceController.notifyDataChanged(
                origin: AdminMutationOrigin.home,
              );
            },
          );
        })));
  }

  /// [U304b-D] 공고 현황 한 줄 → 공고 탭 **진행중 + 해당 게시 필터 + 정확 사업장 범위**.
  ///
  ///   홈이 센 집합(공유 목록의 진행중 탭 · 같은 범위)과 같은 목록에 착지하도록 필터를
  ///   명시적으로 덮어쓴다 — 이전 방문의 날짜·유형 필터 잔존 0, 전체 범위도 null 로 명시.
  ///   Shell 밖 단독 진입(탭 전환 거부)에서는 새 공고 화면 진입점을 만들지 않는다 —
  ///   standalone JobsRoot 생성 지점을 늘리지 않는 기존 계약(NAV-08). 공고 탭 위치만 안내한다.
  void _openPostingsFiltered(BuildContext context, String publishStatus) {
    final up = context.read<UserProvider>();
    _postingController.applyHomePostingIntent(
      businessId: _postingScopeBizId(up),
      publishStatus: publishStatus,
    );
    if (AdminTabSwitcher.instance.switchToTab(AdminTabSwitcher.jobsTab)) return;
    ToastHelper.showInfo('하단 공고 탭에서 확인할 수 있어요');
  }

  /// 공고 현황의 사업장 범위 — 하위관리자는 선택 사업장, 소유자는 전체(null).
  String? _postingScopeBizId(UserProvider up) =>
      up.currentUser?.isSubAdmin == true ? up.effectiveBusinessId : null;

  /// [PH1] SUB_ADMIN 권한 요약 한 줄 (compact)
  ///
  /// [R6 J26] 같은 focus 의 현재 네 상태 사실로 Perm 라벨을 쓴다(이체취소 = 급여 AND 이체취소 · 서버와 같은 식).
  /// 확인 실패·모름인 권한은 '지금 할 수 있다'고 적지 않는다(J20 실행 금지와 같은 판정).
  Widget _buildPermissionSummaryLine(double s, UserProvider up) {
    final perms = permissionSummaryLabels(AdminPermissions.fromUserProvider(up));
    if (perms.isEmpty) return const SizedBox.shrink();
    return Text(
      '권한: ${perms.join(' · ')}',
      style: TextStyle(fontSize: 12, color: AppColors.grey400),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  // ══════════════════════════════════════════════════════════════════
  // [U304b-B] 섹션 — 판정304b §4 고정 상대 순서
  //
  //   오늘의 근무 → 처리할 일 → 공고 현황 → 다가오는 근무(7일)
  //
  // 권한상 보여줄 정보가 없는 섹션만 건너뛴다(계약·급여 담당자는 처리할 일이 첫 섹션).
  // 섹션은 각자 로딩·실패·부분·권한·빈 상태를 자기 자리에서 말한다(ERROR ≠ ZERO).
  // 첫 공고 준비 카드가 보이는 동안에는, 정상 조회로 **비어 있다고 확인된** 섹션을
  // 그리지 않는다 — 준비 영역 하나가 첫 사용 여정을 맡는다(빈 섹션 반복 0).
  // ══════════════════════════════════════════════════════════════════

  /// 오늘의 근무를 볼 수 있는가 — 업무 현황(공고 관리) 또는 근무자 명단(인력 관리) 권한.
  bool _canSeeToday(UserProvider up) =>
      _verified(up, Perm.manageTo) || _verified(up, Perm.manageWorkers);

  /// 오늘 업무 현황이 성공적으로 **비었고**, 볼 수 있는 명단도 성공적으로 비었다.
  bool _todayKnownEmpty(UserProvider up) {
    final unitsEmpty = !_canSeeUnits(up) ||
        (!_todayUnitsLoading && _todayUnits != null && _todayUnits!.isEmpty && _todayUnitsFailedBiz == 0);
    final rosterEmpty = !_verified(up, Perm.manageWorkers) ||
        (!_attendanceLoading && _hasTodayRoster == false);
    return unitsEmpty && rosterEmpty;
  }

  bool _upcomingKnownEmpty() {
    final sr = _staffingReadiness;
    if (_staffingLoading || sr == null || !sr.hasUsableData || sr.partial) return false;
    return !sr.days.skip(1).any((d) => d.requiredCount > 0);
  }

  /// 처리할 일 — **공고 lifecycle 과 독립이다.** 공고가 없어도 급여·계약 일은 남는다.
  ///   비어 있으면 `지금 처리할 일이 없어요`. 확인하지 못한 것이 있으면 숨기지 않는다.
  bool _showTaskSection(UserProvider up, bool hasRows, bool hasHealthNotice) {
    if (_canonicalSummaryLoading) return true;
    if (hasRows || hasHealthNotice) return true;
    return !_showSetupCard(up);
  }

  List<Widget> _buildSections(
      BuildContext context, double s, ThemeData theme, UserProvider up) {
    final cs = _canonicalSummary;
    final hasRows = _makeActionRows(context, s, up, cs).isNotEmpty;
    // [HOME-V2-08D.5] 확인하지 못한 항목이 있다는 사실도 섹션의 존재 근거다.
    final hasHealthNotice = cs == null || _unknownTaskCount(up, cs) > 0;
    final setup = _showSetupCard(up);

    final sections = <Widget>[
      if (_canSeeToday(up) && !(setup && _todayKnownEmpty(up)))
        _buildTodayOps(context, s, theme, up),
      if (_showTaskSection(up, hasRows, hasHealthNotice))
        _buildActionDashboard(context, s, theme, up),
      if (_canSeePostings(up) && !(setup && _postingsKnownEmpty(up)))
        _buildPostingStatus(context, s, up),
      if (_canSeeToday(up) && !(setup && _upcomingKnownEmpty()))
        _buildFutureStaffing(context, s, theme, up),
    ];
    if (sections.isEmpty) return const [];

    // [§27] Hero 밑에 아무것도 없으면 여백을 만들지 않는다. [CP04] 섹션 끝→다음 제목 24.
    final out = <Widget>[const SizedBox(height: ConceptSpace.sectionGap)];
    for (var i = 0; i < sections.length; i++) {
      if (i > 0) out.add(const SizedBox(height: ConceptSpace.sectionGap));
      out.add(sections[i]);
    }
    return out;
  }

  /// [HOME-V2-08D.1] Home grouped surface 공통 데코레이션.
  ///
  /// surface · radius 16 · grey200 1px · shadow 없음 — 공고 카드(03S.1)와 같은
  /// admin card 언어다. 이전에는 섹션마다 `Colors.white`와 radius를 따로 적어
  /// 같은 값이 여러 벌 존재했고, 그중 하나(공고 등록 준비)만 radius가 `12 * s`,
  /// border가 0.8px로 달랐다. 한 곳에 두어 다시 갈라지지 않게 한다.
  static final BoxDecoration _groupSurface = BoxDecoration(
    color: AppColors.surface,
    borderRadius: BorderRadius.circular(16),
    border: Border.all(color: AppColors.grey200, width: 1),
  );

  // [.69] 화면 읽기에 이름·버튼 역할이 없었다(종은 배지 값 '읽지 않은 알림 N건'만) — SA 홈(.66)과 같은 방식으로 이름을 준다.
  Widget _headerBtn(BuildContext context, double s, IconData icon,
      {required VoidCallback onTap, required String label}) {
    // [CP01] 누름 영역 최소 48×48(이전 회색 타일 38*s 가 곧 영역). 보이는 회색 타일·아이콘은 그대로 두고
    //   그 바깥 투명 영역까지 누름으로 넓힌다. 물결은 Ink 로 타일 위에 그려 예전처럼 보인다.
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Align(
              widthFactor: 1,
              heightFactor: 1,
              child: Ink(
                decoration: BoxDecoration(
                  color: AppColors.grey100,
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: EdgeInsets.all(8 * s),
                child: Icon(icon, color: AppColors.textSecondary, size: 22 * s),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _adminBadge(double s, ThemeData theme) {
    // [SCALE-BALANCE.34] 큰 글자에서 테두리·채움 배지가 이름과 같은 무게로 커졌다(392·2.0 기기).
    //   역할은 본인이 아는 낮은 우선순위 정보 — 헤더 폭이 모자라는 배율이면 장식 없이 글자만 둔다.
    //   (하위관리자 배지는 사업장 이름을 말하므로 그대로 둔다.)
    // 상태 배지 14/1.3/700(역할표 §5 · 이전 12/w600) · 색 brand · 배지/글자만 분기 그대로.
    final label = Text('관리자', style: AppTextStyles.roleBadge(color: theme.primaryColor));
    if (!TextLayout.fits(context, MediaQuery.sizeOf(context).width, 360)) return label;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 4 * s),
      decoration: BoxDecoration(
        color: theme.primaryColor.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.primaryColor.withValues(alpha: 0.25), width: 1),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.business_outlined, color: theme.primaryColor, size: 12 * s),
        SizedBox(width: 4 * s),
        label,
      ]),
    );
  }

  // ── 하위관리자 배지 ────────────────────────────────────────────
  // [PH1C] context 파라미터 추가 — 멀티 사업장 탭 시 전환 다이얼로그 표시
  Widget _subAdminBadge(BuildContext context, double s, UserProvider up, ThemeData theme) {
    final bizIds = up.currentUser?.subAdminBusinessIds ?? [];
    final isMulti = bizIds.length > 1;
    final selId = up.effectiveBusinessId;
    final bizName = selId != null ? up.subAdminBusinessNames[selId] : null;

    final badge = Container(
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 4 * s),
      decoration: BoxDecoration(
        color: theme.primaryColor.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.primaryColor.withValues(alpha: 0.25), width: 1),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.admin_panel_settings_outlined, color: theme.primaryColor, size: 12 * s),
        SizedBox(width: 4 * s),
        // [CP01] 긴 사업장 이름은 배지 안에서 줄바꿈 — 말줄임 없이 전문·자연 높이(▼ 포함). 예전에는 폭 제한이 없어 머리 밖으로 넘칠 수 있었다.
        //   배지는 이제 Wrap 안에 있어 폭 상한을 받는다.
        // [CP04 · CP01 인계] 사업장명은 낱말 단위로만 줄을 바꾼다(B 에서 `제2물류/센터`·`창/고` 음절 분절 관측).
        //   `▼` 는 마지막 낱말에 줄바꿈 없는 공백으로 붙인다. 의미 이름은 원문 그대로.
        Flexible(
          child: Text(
            bizName != null
                ? (isMulti
                    ? '${TextLayout.keepWords(bizName)}${String.fromCharCode(0xA0)}▼'
                    : TextLayout.keepWords(bizName))
                : '하위관리자',
            semanticsLabel: bizName != null ? (isMulti ? '$bizName ▼' : bizName) : '하위관리자',
            style: TextStyle(
                color: theme.primaryColor, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ),
      ]),
    );

    // 단일 사업장: 탭 불필요
    if (!isMulti) return badge;

    // [PH1D] 멀티 사업장: 배지 탭 → 공유 BusinessSelectorSheet (DialogHelper.showSheet 패턴)
    // [CP01] 사업장 선택 배지의 누름 영역 최소 48 높이·48 폭 — 보이는 배지는 그대로, 위아래 투명 영역만 넓힌다.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () async {
        final selected = await DialogHelper.showSheet<String>(
          context,
          builder: (ctx) => BusinessSelectorSheet(
            businessIds: bizIds,
            businessNames: up.subAdminBusinessNames,
            selectedBusinessId: selId,
          ),
        );
        if (selected == null || selected == selId || !context.mounted) return;
        // switchToAdminMode → notifyListeners → _onBusinessSwitchCheck가 갱신 처리
        await up.switchToAdminMode(selected);
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Align(widthFactor: 1, heightFactor: 1, child: badge),
      ),
    );
  }

  // ── 하위관리자 전용 모드 토글 (지원자 ↔ 관리자) ────────────────
  Widget _buildSubAdminModeToggle(
      BuildContext context, double s, UserProvider up, ThemeData theme) {
    // [CP01] 선택지마다 누름 영역 48×48 이상(이전 글자 높이+8*s ≈ 24). 보이는 모양은 그대로 —
    //   테두리 띠는 선택 알약+위아래 3dp 를 감싸고, 남는 높이는 띠 바깥의 투명한 누름 영역이다.
    final pillH = _modeTogglePillHeight(context, s);
    final optH = pillH + 6 > 48 ? pillH + 6 : 48.0;
    final inset = (optH - (pillH + 6)) / 2;
    return Stack(children: [
      Positioned.fill(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: inset),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.grey100,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border, width: 1),
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _toggleOpt(s, theme, label: '지원자', selected: false, height: optH,
              // toggleAdminMode → notifyListeners → AuthWrapper 반응형 라우팅 → UserRootScreen
              onTap: () => up.toggleAdminMode()),
          _toggleOpt(s, theme, label: '관리자', selected: true, height: optH, onTap: () {}),
        ]),
      ),
    ]);
  }

  /// [CP01] 선택 알약 높이 = 글자 줄 높이(실제 글자 배율·번들 글꼴) + 위아래 4*s.
  double _modeTogglePillHeight(BuildContext context, double s) {
    final tp = TextPainter(
      text: TextSpan(
          text: '지원자',
          style: DefaultTextStyle.of(context).style.merge(
              const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    )..layout();
    final h = tp.height + 8 * s;
    tp.dispose();
    return h;
  }

  Widget _toggleOpt(double s, ThemeData theme,
      {required String label, required bool selected, required double height,
      required VoidCallback onTap}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: 48, minHeight: height),
        child: Align(
          widthFactor: 1,
          heightFactor: 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 4 * s),
            decoration: BoxDecoration(
              color: selected ? theme.primaryColor : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Text(
              label,
              style: TextStyle(
                // [CP01] 비선택 grey500(grey100 위 2.5:1 안팎) → textSecondary — 지원자 홈 토글과 같은 값.
                color: selected ? AppColors.textOnDark : AppColors.textSecondary,
                fontSize: 12,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── 섹션 헤더 ──────────────────────────────────────────────────
  /// [CP04] 섹션 머리(정밀 §8·§9) — 제목 20/700(표면 밖), 선택 부제(범위 등) 14/400, 행동 14/700 brand + 꺾쇠 18.
  ///   행동 receiver ≥48, 의미 node 1개(바깥 Semantics 에 같은 콜백). 실제 사용 폭에 제목 한 줄 + 행동이 안 들어가면
  ///   행동을 제목 아래 오른쪽 줄로 내린다(말줄임·축소 없음). 좌우 여백은 홈 gutter(<360 16, 그 밖 20).
  Widget _sectionHeader(BuildContext context, double s, String title,
      {String? action, VoidCallback? onAction, String? subtitle}) {
    // [DU555] 섹션 20/1.3/700/0(이전 자간 −0.2) · 부제 = 보조 14/1.45 textSecondary · 행동 = 조작 16/1.3/700 brand(이전 14).
    final titleText = Text(TextLayout.keepWords(title), style: AppTextStyles.roleSection(), semanticsLabel: title);
    final head = subtitle == null
        ? titleText
        : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            titleText,
            const SizedBox(height: 4),
            Text(TextLayout.keepWords(subtitle), style: AppTextStyles.roleSupport(), semanticsLabel: subtitle),
          ]);
    final gutter = ConceptSpace.gutter(MediaQuery.sizeOf(context).width);
    if (action == null || onAction == null) {
      return Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Align(alignment: Alignment.centerLeft, child: head));
    }
    Widget actionWidget({required bool wrap}) {
      final label = Text(TextLayout.keepWords(action), style: AppTextStyles.roleAction(), semanticsLabel: action);
      return Semantics(
        container: true,
        button: true,
        label: action,
        excludeSemantics: true,
        onTap: onAction,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onAction,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: ConceptSpace.minTouch, minHeight: ConceptSpace.minTouch),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (wrap) Flexible(child: label) else label,
              const Icon(Icons.chevron_right, size: 18, color: AppColors.brand),
            ]),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: LayoutBuilder(builder: (context, c) {
        final need = _oneLineWidth(context, title, AppTextStyles.roleSection()) + 8 +
            _oneLineWidth(context, action, AppTextStyles.roleAction()) + 18;
        if (need <= c.maxWidth) {
          return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(child: head),
            const SizedBox(width: 8),
            actionWidget(wrap: false),
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          head,
          Align(alignment: Alignment.centerRight, child: actionWidget(wrap: true)),
        ]);
      }),
    );
  }

  /// [CP04] 한 줄 필요 폭 — 실제 글자 배율·DefaultTextStyle·locale(번들 글꼴). 지원자 홈 CP03 과 같은 측정.
  double _oneLineWidth(BuildContext context, String text, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    )..layout();
    final w = tp.width;
    tp.dispose();
    return w;
  }

  // ── [FP-01] 공고 등록 준비 checklist ─────────────────────────────
  //
  // 이전에는 서버가 강제하는 2개(사업자등록증·업무)만 셌다. CreateTO는 5개를
  // 요구하므로, 홈에서 카드가 사라진 뒤에도 공고 등록에서 계약서 템플릿과
  // 인감 때문에 다시 막혔다 — 준비의 끝이 두 번 오는 구조였다.
  // 이제 CreateTO와 같은 canonical fact를 쓰되, 표시는 사용자 mental model
  // 기준 4개 task로 묶는다(사업자등록증은 사업장 등록 폼에서 함께 받는다).
  //
  // 표시 조건: BUSINESS_ADMIN + readiness 로드 완료 + 미완료 ≥ 1
  //   사업장이 0개여도 보여준다 — 신규 관리자에게 가장 필요한 정보다.
  /// [impl_21 · Q18 · 2026-11-26] 준비 상태 계산 실패 — 준비 칸만 '확인하지 못했어요 · 다시 시도'.
  ///   Hero 전체를 오류로 바꾸지 않는다(인력·근태는 정상일 수 있다). 준비 카드와 같은 대상에게만 보인다
  ///   (하위관리자·전 사업장 운영 종료에는 준비 카드 자체가 없다). 어떤 준비가 빠졌는지는 말하지 않는다 —
  ///   모르는 것을 '미완료'로 바꿔 말하지 않는다. 재시도는 같은 loader 를 그대로 쓴다(세대 가드가 겹침을 정리).
  Widget _buildReadinessFailedRow(double s, UserProvider up) {
    if (!_readinessLoaded || !_readinessFailed) return const SizedBox.shrink();
    if (!AdminPermissions.fromUserProvider(up).isOwner) return const SizedBox.shrink(); // [DECIDE1 PM-1]
    if (_allBusinessesClosed) return const SizedBox.shrink();
    return Padding(
      key: const ValueKey('admin-home-readiness-failed'),
      padding: const EdgeInsets.only(bottom: 8),
      child: _todayOpsErrorRow(s,
        message: '공고 준비 상태를 확인하지 못했어요',
        onRetry: () => unawaited(_loadPostingReadiness()),
        partial: true,
      ),
    );
  }

  Widget _buildPostingSetupCard(BuildContext context, double s, ThemeData theme) {
    // SUB_ADMIN은 사업장 소유 설정(등록증·인감)을 수행할 수 없다 — 기존 정책 유지
    // [DECIDE1 PM-1] '서브관리자 아님'이 아니라 소유자일 때만(슈퍼관리자·일반 사용자·미로드 = 닫힘).
    if (!AdminPermissions.of(context, listen: false).isOwner) {
      return const SizedBox.shrink();
    }
    if (!_readinessLoaded) return const SizedBox.shrink();
    // [SA-AUDIT.49] 모든 사업장이 운영 중지·종료면 준비 단계를 권하지 않는다 — 관리자가 할 수 있는
    //   일이 아니다(위 STATE D 배너가 상황을 말한다). 기기: SA 비활성 뒤 '사업장 등록 · 승인 진행 중'.
    if (_allBusinessesClosed) return const SizedBox.shrink();
    final r = _firstPosting;
    if (r == null || r.allReady) return const SizedBox.shrink();

    final done = r.completedCount;
    // [POSTING-V2-02C.1] CTA 대상은 task별 결핍 사업장 — 목록의 첫 번째가 아니다.
    final bizTarget = _businessCtaBusiness;
    final wtTarget = _workTypeCtaBusiness;
    final tplTarget = _templateCtaBusiness;

    return Padding(
      // [HOME-V2-08D.2] Hero 자리로 옮겼다 — 다른 Hero variant와 같은 gutter를
      //   쓰고, 아래 여백은 _buildSections가 소유한다(섹션이 없으면 여백도 없다).
      padding: EdgeInsets.symmetric(horizontal: 16 * s),
      child: Container(
        // [HOME-V2-08D.1] 이전에는 radius가 `12 * s`라 기기 폭에 따라 모서리가
        //   달라졌고 border도 혼자 0.8px였다. 다른 섹션과 같은 값을 쓴다.
        decoration: _groupSurface,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(14 * s, 12 * s, 14 * s, 10 * s),
              child: Row(
                children: [
                  Container(
                    width: 22 * s,
                    height: 22 * s,
                    decoration: BoxDecoration(
                      color: theme.primaryColor.withValues(alpha: 0.10),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.checklist_rounded,
                        size: 14 * s, color: theme.primaryColor),
                  ),
                  SizedBox(width: 10 * s),
                  // [HOME-V2-08D.2] Hero 문장 위계(17 bold)로 올린다 —
                  //   이 상태에서 화면이 말해야 하는 한 문장이다.
                  Expanded(
                    // [ADMIN-HOME.31] 큰 글자에서 '남았|어요' 로 끊겼다 — 낱말 단위(표시만).
                    child: Text(
                      TextLayout.keepWords('공고 등록까지 ${FirstPostingReadiness.totalTasks - done}단계 남았어요'),
                      semanticsLabel: '공고 등록까지 ${FirstPostingReadiness.totalTasks - done}단계 남았어요',
                      // 카드 제목 17/1.3/700/0(이전 17/1.35/bold/−0.2 · 판정147 R-5 Hero 상태 문장과 같은 역할).
                      style: AppTextStyles.roleCardTitle(),
                    ),
                  ),
                  // [R7-P4.4E.4] `2 / 4 완료` 를 뺐다.
                  //
                  //   제목이 이미 "2단계 남았어요" 라고 말한다. 같은 사실을
                  //   같은 무게로 한 번 더 두면, 읽는 사람이 둘을 대조하느라
                  //   정작 **지금 무엇을 하면 되는지**가 늦게 보인다.
                  //   이 카드는 진행률 KPI 가 아니라 다음 행동을 가리키는
                  //   자리다. 좁은 화면에서 제목을 밀어내던 요소이기도 하다.
                ],
              ),
            ),
            Divider(height: 1, thickness: 0.5, color: AppColors.grey100),

            // 4개 task — 강제 순서를 만들지 않는다.
            // 실제 의존성이 있는 항목만 잠그고 나머지는 바로 실행 가능.
            _setupTaskTile(
              context, s, r,
              task: FirstPostingTask.business,
              icon: Icons.store_outlined,
              label: '사업장 등록',
              // 등록됐지만 아직 승인 전이면 완료로 세지 않는다
              // [Q26 · 12-05] 승인·등록증이 끝났고 근태·급여 기준 확인만 남았으면 그 일을 말한다(같은 칸 · 같은 사업장 설정 목적지).
              pendingHint: r.hasAnyBusiness && !r.businessReady
                  ? (r.businessPolicyPending ? '근태·급여 기준 확인 필요' : '승인 진행 중')
                  : null,
              onTap: () => _safeNavigate(() async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => bizTarget == null
                        ? const BusinessFormScreen()
                        : BusinessFormScreen(business: bizTarget),
                  ),
                );
                await _reloadReadiness();
              }),
            ),
            Divider(height: 1, thickness: 0.5, color: AppColors.grey100),
            _setupTaskTile(
              context, s, r,
              task: FirstPostingTask.workType,
              icon: Icons.work_outline,
              label: '업무 등록',
              // [R8-P7.4] 못 읽었을 때는 "등록하세요"가 아니라 못 읽었다고 말한다.
              //   이동 대상(wtTarget)이 없어 locked로 떨어지는 경로도 같은 문장을
              //   써야 한다 — 그때 '사업장 등록 후 가능'은 사실이 아니다.
              lockedHint: r.workTypesUnknown
                  ? '상태를 확인하지 못했어요'
                  : '사업장 등록 후 가능',
              // 승인 전에는 업무를 등록해도 이 칸이 완료로
              //   바뀌지 않는다. `workTypesReady` 는 **승인된** 사업장만 담은
              //   readinessMap 에서 나오기 때문이다(`_loadPostingReadiness` 가
              //   `approvedBizs` 만 조회한다). 그래서 신규 관리자는 업무를
              //   등록하고 돌아와도 같은 줄이 미완료로 남아 있는 것을 보고,
              //   자기가 뭘 잘못했는지 몰라 같은 화면을 다시 연다.
              //   막힌 이유는 업무가 아니라 **승인**이라는 사실을 말해 준다.
              //   (아직 등록하지 않은 경우에도 참이다 — 완료 표시가 승인
              //    이후에 붙는다는 말이지, 이미 했다는 말이 아니다.)
              pendingHint: r.workTypesUnknown
                  ? '상태를 확인하지 못했어요'
                  : (r.hasAnyBusiness && !r.businessReady && !r.businessPolicyPending
                      ? '사업장 승인 후 반영돼요'
                      : null),
              onTap: wtTarget == null
                  ? null
                  : () => _safeNavigate(() async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => WorkTypeManagementScreen(
                              businessId: wtTarget.id,
                              businessName: wtTarget.name,
                            ),
                          ),
                        );
                        await _reloadReadiness();
                      }),
            ),
            Divider(height: 1, thickness: 0.5, color: AppColors.grey100),
            // [FP-03] 사업장 승인과 무관하다 — Rules도 isAdminOf만 요구한다.
            _setupTaskTile(
              context, s, r,
              task: FirstPostingTask.contractTemplate,
              icon: Icons.description_outlined,
              label: '계약서 템플릿',
              lockedHint: '사업장 등록 후 가능',
              // [R7-P4.4E.2] 이 안내는 원래 CreateTO 사전조건 카드에 있었다.
              //   그 체크리스트를 Home 으로 일원화하면서 문구까지 사라지면,
              //   "왜 지금 이걸 만들어야 하는가" 를 말해 주던 자리가 없어진다.
              //   소유자가 바뀐 것이지 안내가 필요 없어진 것이 아니다.
              purpose: '한 번 만들면 계속 써요',
              onTap: tplTarget == null
                  ? null
                  : () => _safeNavigate(() async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ContractTemplateListScreen(
                              businessId: tplTarget.id,
                            ),
                          ),
                        );
                        await _reloadReadiness();
                      }),
            ),
            Divider(height: 1, thickness: 0.5, color: AppColors.grey100),
            // [FP-03] users/{uid} 값이라 사업장과 무관 — 가입 직후부터 가능
            _setupTaskTile(
              context, s, r,
              task: FirstPostingTask.seal,
              icon: Icons.verified_outlined,
              label: '인감/서명',
              // [R7-P4.4E.3A] 고용주 날인 상태를 못 읽었으면(SubAdmin) 본인
              //   날인을 등록하라고 권하지 않는다. 계약서 사업주란에 들어가는
              //   것은 사업장 owner 의 날인이고, 여기서 등록되는 것은 호출자
              //   자신의 날인이다 — 눌러도 그 칸은 채워지지 않는다.
              pendingHint: r.sealUnknown ? '사업장 관리자에게 확인해 주세요' : null,
              onTap: r.sealUnknown
                  ? null
                  : () => _safeNavigate(() async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const SettingsScreen(
                      initialTarget: SettingsTarget.seal,
                    ),
                  ),
                );
                await _reloadReadiness();
              }),
            ),
          ],
        ),
      ),
    );
  }

  /// 준비 CTA에서 돌아온 뒤 상태 재조회 — 수동 새로고침을 요구하지 않는다.
  Future<void> _reloadReadiness() async {
    if (!mounted) return;
    await _loadApprovedBusinessStatus();
    if (!mounted) return;
    await _loadPostingReadiness();
  }

  /// 준비 항목 한 줄.
  /// 완료 / 지금 가능 / 선행 필요 세 상태만 구분한다 — STEP 번호를 붙이지 않는다.
  Widget _setupTaskTile(
    BuildContext context,
    double s,
    FirstPostingReadiness r, {
    required FirstPostingTask task,
    required IconData icon,
    required String label,
    String? lockedHint,
    String? pendingHint,
    /// 라벨 아래 줄에 붙는 목적 설명 (완료되면 숨긴다)
    String? purpose,
    VoidCallback? onTap,
  }) {
    final done = r.isDone(task);
    // [POSTING-V2-02C.1] 이동할 대상 사업장이 없으면 '지금 가능'으로 보이게
    //   두지 않는다 — 화살표만 뜨고 눌러도 아무 일이 없는 상태가 된다.
    //   (예: 승인된 사업장 전부가 업무는 있고 등록증만 없는 경우 —
    //    올바른 다음 행동은 업무가 아니라 사업자등록증이다)
    final actionable = r.isActionable(task) && (done || onTap != null);
    final hint = done ? null : (actionable ? pendingHint : lockedHint);
    // 누를 수 있는 행만 받는 자리 최소 48 — 보이는 글 · 아이콘 · 여백 · 콜백 조건 그대로.
    final tappable = !(done || !actionable);

    return InkWell(
      onTap: done || !actionable ? null : onTap,
      child: Container(
        constraints: BoxConstraints(minHeight: tappable ? 48 : 0),
        padding: EdgeInsets.symmetric(horizontal: 14 * s, vertical: 10 * s),
        child: Row(
          children: [
            // [R7-P4.4E.4] leading 영역을 고정 폭으로 둔다 — 체크(채움)와
            //   업무·문서(외곽선)는 글리프 폭이 달라서, 그냥 놓으면 라벨
            //   시작점이 행마다 미세하게 어긋난다.
            SizedBox(
              width: 18 * s,
              child: Center(
                child: Icon(
                  done ? Icons.check_circle : icon,
                  size: 15 * s,
                  color: done
                      ? AppColors.success
                      : (actionable
                          ? AppColors.textSecondary
                          : AppColors.grey300),
                ),
              ),
            ),
            SizedBox(width: 9 * s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    // 할 일 이름 = 카드 · 목록 제목 17/1.3/700(이전 12.5/500) · 상태색(완료 · 지금 가능 · 선행 필요)은 그대로.
                    style: AppTextStyles.roleCardTitle().copyWith(
                      color: done
                          ? AppColors.textSecondary
                          : (actionable
                              ? AppColors.textPrimary
                              : AppColors.grey400),
                    ),
                  ),
                  // [R7-P4.4E.2] 목적 설명은 **라벨 아래 줄**이다.
                  //   오른쪽 힌트 슬롯은 '사업장 등록 후 가능' 같은 짧은 상태
                  //   문구용이라 폭을 나눠 갖는다. 거기에 문장을 넣었더니
                  //   라벨이 '계약 / 서 템 / 플릿' 으로 쪼개졌다.
                  //   끝난 항목에는 보여주지 않는다 — 이미 한 일의 이유는 소음이다.
                  if (purpose != null && !done) ...[
                    SizedBox(height: 2 * s),
                    Text(
                      TextLayout.keepWords(purpose),
                      semanticsLabel: purpose,
                      // 보조 · 도움말 14/1.45/400 textSecondary(역할표 §5 · 이전 12/1.35 — 옛 12 하한 문구 폐기) · 표시만 낱말 묶음.
                      //
                      // [R7-P4.4E.4] 색을 한 단계 올렸다. grey400 은 이 화면에서
                      //   **비활성**을 뜻하는 톤이라, 읽으라고 쓴 설명이 꺼진
                      //   항목처럼 보였다. 설명문은 본문보다 약하되 분명히
                      //   읽히는 보조 텍스트다.
                      style: AppTextStyles.roleSupport(),
                    ),
                  ],
                  // 힌트(가용 여부 · 원인 · 확인 실패) = 본문 16/1.5/400 — 오른쪽 칸이 아니라 라벨 묶음 아래 줄이다(B 에서 라벨을
                  //   음절로 쪼개지 않게 · [R7-P4.4E.2] 목적 설명을 아래 줄로 옮긴 것과 같은 이유). 읽는 순서(라벨 → 목적 → 힌트).
                  // 힌트 색 = 판단 본문 textPrimary(이전 grey400 — 흰 면 위 1.88:1 비활성 톤). 가용 여부 · 원인 · 확인 실패는 읽어야 할 판단 정보다.
                  if (hint != null) ...[
                    SizedBox(height: 2 * s),
                    Text(TextLayout.keepWords(hint), semanticsLabel: hint,
                        style: AppTextStyles.roleBody(color: AppColors.textSecondary)), // 힌트 = roleBody textSecondary(16/1.5/400 · 문구 · 조건 그대로)
                  ],
                ],
              ),
            ),
            if (hint == null && !done && actionable)
              // [R7-P4.4E.4] 지금 할 수 있는 행동은 chevron **하나만** 파랗다.
              //
              //   완료는 초록 체크로 이미 분명한데, 미완료는 회색 아이콘 ·
              //   검은 글씨 · 회색 chevron 이라 "누를 수 있는 일" 로 읽히지
              //   않았다. 강조는 하나면 충분하다 — 제목을 파랗게 하거나
              //   버튼·배경을 더하면 네 줄이 서로 경쟁한다.
              //   완료 행에는 주지 않는다(§7) — 상태가 행동과 겨루면 안 된다.
              Icon(Icons.chevron_right, size: 16 * s, color: AppColors.info),
          ],
        ),
      ),
    );
  }
}
