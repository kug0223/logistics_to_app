part of 'my_applications_screen.dart';

// 내 지원 화면 — 목록 상태 화면(조회 실패 · 더 보기 실패 · 자동 불러오기 멈춤 · 오래된 정보 안내 · 지원 없음 · 필터 결과 없음).
// my_applications_screen.dart 에서 나눔(④b 12-05 · 1,500줄 기준 · 동작 동일).
extension _MyApplicationsStates on _MyApplicationsScreenState {
  // ─── [U1 · 판정302 §3 · 12-05] 빈 지원 → 일자리 찾기 ──────────────────────────
  //   일자리 탭 안(TabBarView)이면 onBack = 안쪽 탭 0. push 로 열렸으면(홈·알림·설정) 이 화면을 닫고
  //   일자리 탭(1)으로 — 셸 안이면 가장 가까운 범위, 앱 최상위 Navigator 면 등록된 root 가 바꾼다.
  Future<void> _goToJobSearch() async {
    final back = widget.onBack;
    if (back != null) {
      back();
      return;
    }
    final switchTab = UserTabScope.switcherFor(context);
    await Navigator.of(context).maybePop();
    switchTab?.call(1);
  }

  // ─── [DU547] 목록 조회 실패 ─────────────────────────────────────────────────
  //   공용 빈 상태 위젯 — 관리자 지원 검토 · 고정근무자 관리 조회 실패와 같은 아이콘 · 색 · 버튼.
  //   '다시 시도' = 같은 읽기(_loadApplications) — 누르면 곧 로딩으로 바뀌어 버튼이 빠진다(중복 탭 방지).
  //   당겨 새로고침은 보조로 그대로 둔다(내용이 짧아도 끌 수 있는 스크롤).
  Widget _buildLoadErrorState() {
    return RefreshIndicator(
      onRefresh: _refreshByUser,
      color: AppColors.brand,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          AppEmptyState(
            icon: Icons.error_outline,
            iconColor: AppColors.error,
            title: '지원 내역을 불러오지 못했어요',
            action: TextButton(
              onPressed: _refreshByUser,
              // [DU610b] '다시 시도' = 조작 16/700(판정149 :47 ⑦ retry16 · 같은 화면 카드 조작 글과 같은 역할) — 누를 때 동작 그대로.
              child: Text('다시 시도', style: AppTextStyles.roleAction()),
            ),
            asSliver: true,
          ),
        ],
      ),
    );
  }

  // ─── [DU553] 다음 페이지 조회 실패 — 목록 끝 행 ──────────────────────────────
  //   받은 목록 · 더 있음(필터 빈 상태로 가지 않음)은 그대로 두고 그 페이지만 다시 읽는다(_loadMore · 같은 커서).
  //   누르면 곧 로딩 표시로 바뀌어 버튼이 빠진다(중복 탭 방지). 실패 뒤에는 스크롤 끝 자동 재호출을 멈춘다(_onScroll).
  Widget _buildLoadMoreErrorRow() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          KeepWordsText(
            '지원 내역을 더 불러오지 못했어요',
            textAlign: TextAlign.center,
            // [DU610b] 목록 끝 실패 안내 = 판단 본문 16 · 중립 textSecondary 그대로(판정149 :47 ⑦ · 끝 행 중립 유지).
            style: AppTextStyles.roleBody(color: AppColors.textSecondary),
          ),
          TextButton(
            onPressed: _loadMore,
            child: Text('다시 시도', style: AppTextStyles.roleAction()),
          ),
        ],
      ),
    );
  }

  // ─── 자동 이어읽기 예산이 다 됐다 — 끝이 아니다 ───────────────────
  //   목록 끝 실패 행(DU553)과 같은 배치·글 위계. "없다"·"0건"이라고 하지 않는다.
  Widget _buildAutoLoadStoppedRow() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          KeepWordsText(
            '여기까지 확인했어요 · 더 찾아볼 수 있어요',
            textAlign: TextAlign.center,
            style: AppTextStyles.roleBody(color: AppColors.textSecondary),
          ),
          TextButton(
            onPressed: _loadMoreByUser,
            child: Text('더 찾아보기', style: AppTextStyles.roleAction()),
          ),
        ],
      ),
    );
  }

  // ─── [DU554] 다시 읽기 실패 — 이전에 받은 목록 위 안내 ───────────────────────────
  //   글 · 면 · 아이콘 · 적응 행(좁으면 버튼 아래) = 고정근무자 관리 재조회 실패 띠(DU543). '다시 시도' = 같은 읽기(_loadApplications) —
  //   누르면 읽는 동안 안내가 내려가 버튼이 빠진다(중복 탭 방지). 칩 아래 고정 자리라 필터 빈 문구 위에도 그대로 보인다.
  Widget _buildStaleNotice() {
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 12), vertical: ResponsiveHelper.spacing(context, 8)),
      decoration: BoxDecoration(color: AppColors.warningBg, borderRadius: BorderRadius.circular(8)),
      child: AdaptiveActionRow(
        minRowWidth: 260,
        gap: ResponsiveHelper.spacing(context, 8),
        leading: Row(children: [
          const Icon(Icons.sync_problem, size: 16, color: AppColors.warningDark),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: KeepWordsText('최신 정보를 불러오지 못했어요. 아래는 이전에 받은 내용입니다.',
                // [DU610b] 이전 자료 안내 = 판단 본문 16 · warningDark 그대로(판정149 :47 ⑦ · stale 의미색 유지).
                style: AppTextStyles.roleBody(color: AppColors.warningDark)),
          ),
        ]),
        actions: [TextButton(onPressed: _refreshByUser, child: Text('다시 시도', style: AppTextStyles.roleAction()))],
      ),
    );
  }

  // ─── 빈 상태 (CASE A) — 전체 지원 0건 ──────────────────────────────────────
  //
  // SizedBox(width: double.infinity) 필수:
  // SingleChildScrollView → SizedBox 에 LOOSE 폭 전달 → width 미지정 시
  // Column 이 intrinsic width(~220dp)로 축소되어 좌측으로 쏠리는 현상 방지.

  Widget _buildNoApplicationEmptyState() {
    return RefreshIndicator(
      onRefresh: _refreshByUser,
      color: AppColors.brand,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: SizedBox(
          width: double.infinity,  // ← 폭을 available max로 고정
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 130, 24, 60),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Icon(
                  Icons.work_outline,
                  size: 52,
                  color: AppColors.grey300,
                ),
                const SizedBox(height: 22),
                // [DU462] B(320 · 2.0)에서 '일자 / 리가'로 음절이 끊겼다 — 낱말 사이에서만 줄바꿈(읽기는 원문).
                Text(
                  TextLayout.keepWords('아직 지원한 일자리가 없어요'),
                  semanticsLabel: '아직 지원한 일자리가 없어요',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: AppColors.grey700,
                  ),
                ),
                const SizedBox(height: 10),
                // [DU462] B 에서 '선 / 택하고'로 끊겼다 — 줄바꿈 문자는 두고 낱말 사이에서만(TextLayout.phrases).
                Text(
                  TextLayout.phrases('일하고 싶은 날짜를 선택하고\n나에게 맞는 일자리를 찾아보세요.'),
                  semanticsLabel: '일하고 싶은 날짜를 선택하고\n나에게 맞는 일자리를 찾아보세요.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    height: 1.4,
                    // [DU461] 빈 상태 부제 grey500(2.68) → textTertiary(AppEmptyState 기본 부제 · DU248).
                    color: AppColors.textTertiary,
                  ),
                ),
                const SizedBox(height: 32),
                SizedBox(
                  height: 52,
                  width: 220,
                  child: FilledButton(
                    // [U1 · 판정302 §3 · 12-05] 홈·알림·설정에서 push 로 열리면 onBack 이 없어 눌러도 반응이 없었다.
                    onPressed: _goToJobSearch,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.brand,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                    child: const Text(
                      '날짜 선택하기',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ─── 빈 상태 (CASE C) — 필터 결과 0건 (전체 > 0) ───────────────────────────

  Widget _buildFilterEmptyState() {
    final group = _UiGroup.values[_selectedGroupIdx];
    final String title = switch (group) {
      _UiGroup.inProgress => '진행 중인 지원이 없어요',
      _UiGroup.confirmed  => '확정된 일자리가 없어요',
      _UiGroup.ended      => '종료된 지원 내역이 없어요',
      _UiGroup.invited    => '받은 초대가 없어요',
      _UiGroup.all        => '일치하는 지원 내역이 없어요',
    };
    final IconData icon = group == _UiGroup.invited
        ? Icons.mail_outline
        : Icons.search_off_outlined;

    return RefreshIndicator(
      onRefresh: _refreshByUser,
      color: AppColors.brand,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: SizedBox(
          width: double.infinity,  // ← 동일 이유로 width 고정
          child: Padding(
            padding: const EdgeInsets.only(top: 100),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(icon, size: 44, color: AppColors.grey300),
                const SizedBox(height: 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    color: AppColors.grey600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
