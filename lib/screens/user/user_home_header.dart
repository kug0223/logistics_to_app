part of 'user_home_screen.dart';

// 근로자 홈 — 머리·모드 전환·본문 배치·상단 과제 카드·오늘 상태 줄.
extension _UserHomeHeader on _UserHomeScreenState {
  /// 구역 하단·약속 앞의 상태 줄 — '확인 중'(약속 자리 뼈대가 아닐 때만) · '확인 실패'(신분증·연장 현재 ERROR).
  ///   출처·사업장·건수·요청 존재를 말하지 않는다. 퇴근·해지·보완은 자기 실패 카드가 말하므로 여기서 다시 말하지 않는다.
  Widget _buildRequiredStatusRows(BuildContext context, double s) {
    if (!_zoneRevealed) return const SizedBox.shrink();
    final rows = <Widget>[];
    final infoStyle = ConceptText.body(color: AppColors.textSecondary);
    if (!_promisePlaceholder && !_allRequiredTerminal) {
      rows.add(Semantics(
        key: const ValueKey('worker-home-required-pending'),
        container: true,
        label: '일부 정보를 확인하고 있어요',
        excludeSemantics: true,
        // 움직이지 않는 표지 — 출처 하나가 오래 걸려도 끝없는 애니메이션(매 프레임 다시 그리기)을 만들지 않는다.
        child: Row(children: [
          Icon(Icons.hourglass_empty_rounded, size: 16 * s, color: AppColors.textSecondary),
          SizedBox(width: 10 * s),
          Expanded(child: Text(TextLayout.keepWords('일부 정보를 확인하고 있어요'), style: infoStyle)),
        ]),
      ));
    }
    if (_idRequestsFailed || _renewalProposalsFailed) {
      final busy = _retryingFailedSources || _isLoadingData;
      if (rows.isNotEmpty) rows.add(SizedBox(height: 8 * s));
      rows.add(Semantics(
        key: const ValueKey('worker-home-required-error'),
        container: true,
        button: true,
        enabled: !busy,
        label: busy ? '일부 정보를 다시 확인하고 있어요' : '일부 정보를 확인하지 못했어요 · 다시 시도',
        onTap: busy ? null : _retryFailedSources,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: busy ? null : _retryFailedSources,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.borderLight),
            ),
            child: Row(children: [
              Icon(Icons.cloud_off_outlined, size: 20 * s, color: AppColors.textSecondary),
              SizedBox(width: 10 * s),
              Expanded(
                child: Text(
                  TextLayout.keepWords('일부 정보를 확인하지 못했어요'),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
                ),
              ),
              SizedBox(width: 8 * s),
              if (busy)
                Icon(Icons.hourglass_empty_rounded, size: 16 * s, color: AppColors.textSecondary)
              else
                const Text('다시 시도',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.brand)),
            ]),
          ),
        ),
      ));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: rows),
    );
  }

  // [R6-T1b J51] 옛 PASS 재인증 배너('인증하기') 삭제 — 닫힌 기능(LEGACY_PASS_FLOW_CLOSED)을 광고하던 막다른 버튼.
  //   지원 요건·서버 gate·모델 데이터(needsPassAuthRecovery)·새 KG 흐름은 그대로다.

  // ─────────────────────────────────────────────────────────────
  // 흰 앱바 헤더 (시안 .ah)
  // ─────────────────────────────────────────────────────────────
  Widget _buildHeader(BuildContext context, double s, UserModel? user,
      UserProvider up) {
    return Container(
      // [DU306 Standards §12.1] 머리 관계 — 왼쪽은 본문과 같은 gutter(<360:16 / 그 밖 20), 아래 0. 행동행(알림 48, 역할 전환이
      //   다음 줄이면 그 줄까지) → 계정 메타 합계 8 은 본문 첫 블록의 위 여백 [_kHeaderToMeta] 하나가 맡는다(중복 없음).
      //   [DU306 L2] 위 8 → 0(배율 s 를 곱하지 않는다). 로고 잉크 top = 머리 시작 + (행 높이 − 28)/2 + 2 — 배너 숨김·행 48 이면
      //   SafeArea top + 12. 오른쪽 12*s·로고(잉크 24/slot 84×28)·알림 48 receiver·역할 전환 배치 규칙은 그대로다.
      padding: EdgeInsets.fromLTRB(_gutter(context), 0, 12 * s, 0),
      // [DU1 구현69 VQ-01] 시안은 헤더와 본문을 선이 아니라 여백으로 나눈다 — 아래 구분선 제거
      decoration: const BoxDecoration(color: AppColors.surface),
      // [CP01] 로고 = 공용 글자 로고(고정 그림, 정본 DU_concept_precise_spec_audit §3). 원형 앱 아이콘 장식은 뺀다.
      //   SubAdmin 역할 전환이 로고·알림과 한 줄에 다 들어가지 않는 폭·글자 배율이면 다음 줄 오른쪽으로 내린다
      //   (글자를 줄이지 않는다). 필요한 폭은 실제 글자 배율·번들 글꼴로 잰다.
      child: LayoutBuilder(builder: (context, c) {
        // 알림 버튼
        // [DU306 L2] 머리 위 여백 0 → 배지 위 끝도 버튼 위(0)에 둔다(기본 −4 는 SafeArea 위로 4 돌출).
        final bell = NotificationBadge(
          badgeTop: 0,
          child: _headerIconBtn(
              context, s, Icons.notifications_outlined, '알림',
              () => Navigator.push(context,
                  MaterialPageRoute(
                      builder: (_) => const NotificationScreen()))),
        );
        // 내 정보 버튼 제거 — 하단 MY 탭이 공식 진입점으로 통일됨
        if (!up.isSubAdmin) {
          return Row(children: [const AlfitWordmark(), const Spacer(), bell]);
        }
        // SubAdmin 모드 토글 (서브어드민 전용) — 구현 계획서 주의사항
        final toggle = _buildModeToggle(context, s, up);
        final need = AlfitWordmark.slotWidth + 8 * s + _modeToggleWidth(context, s) + 8 * s + 48;
        if (c.maxWidth >= need) {
          return Row(children: [
            const AlfitWordmark(),
            const Spacer(),
            toggle,
            SizedBox(width: 8 * s),
            bell,
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [const AlfitWordmark(), const Spacer(), bell]),
          Align(alignment: Alignment.centerRight, child: toggle),
        ]);
      }),
    );
  }

  /// 흰 헤더용 아이콘 버튼 (dark icon on white bg)
  /// [CP01] 누름 영역 최소 48×48 — 보이는 아이콘(22*s)·여백은 그대로 두고 영역만 넓힌다(이전 38*s).
  Widget _headerIconBtn(BuildContext context, double s, IconData icon,
      String label, VoidCallback onTap) {
    return Semantics(
      label: label,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Align(
            widthFactor: 1,
            heightFactor: 1,
            child: Padding(
              padding: EdgeInsets.all(8 * s),
              child: Icon(icon, color: AppColors.textSecondary, size: 22 * s),
            ),
          ),
        ),
      ),
    );
  }

  // ── 모드 토글 (서브어드민 전용) — 흰 배경용 색상 ──────────────
  // [CP01] 선택지마다 누름 영역 48×48 이상(이전 글자 높이+8*s ≈ 24). 보이는 모양은 그대로 —
  //   테두리 띠는 선택 알약+위아래 3dp 를 감싸고, 남는 높이는 띠 바깥의 투명한 누름 영역이다.
  //   선택 색은 예전 파랑(infoDark) → 브랜드(brand): 같은 머리의 글자 로고와 한 색.
  Widget _buildModeToggle(BuildContext context, double s, UserProvider up) {
    final isAdmin = up.isAdminMode;
    final pillH = _modeTogglePillHeight(context, s);
    final optH = pillH + 6 > 48 ? pillH + 6 : 48.0;
    final inset = (optH - (pillH + 6)) / 2;
    return Stack(children: [
      Positioned.fill(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: inset),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.borderLight),
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _toggleOpt(context, s, label: '지원자', selected: !isAdmin, height: optH,
              onTap: () { if (isAdmin) up.toggleAdminMode(); }),
          _toggleOpt(context, s, label: '관리자', selected: isAdmin, height: optH,
              onTap: () { if (!isAdmin) _switchToAdminMode(context, up); }),
        ]),
      ),
    ]);
  }

  /// [CP01] 역할 전환 글자 한 줄을 실제 글자 배율·번들 글꼴로 잰다(굵게 = 넓은 쪽).
  TextPainter _modeToggleLabel(BuildContext context, String label) => TextPainter(
        text: TextSpan(
            text: label,
            style: DefaultTextStyle.of(context).style.merge(
                const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
        maxLines: 1,
      )..layout();

  /// [CP01] 선택 알약 높이 = 글자 줄 높이 + 위아래 4*s.
  double _modeTogglePillHeight(BuildContext context, double s) {
    final tp = _modeToggleLabel(context, '지원자');
    final h = tp.height + 8 * s;
    tp.dispose();
    return h;
  }

  /// [CP01] 역할 전환 토글 전체 폭 — 선택지 = 글자 + 좌우 10*s(최소 48), 바깥 좌우 3.
  double _modeToggleWidth(BuildContext context, double s) {
    double opt(String label) {
      final tp = _modeToggleLabel(context, label);
      final w = tp.width + 20 * s;
      tp.dispose();
      return w < 48 ? 48 : w;
    }
    return opt('지원자') + opt('관리자') + 6;
  }

  Widget _toggleOpt(BuildContext context, double s,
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
              color: selected ? AppColors.brand : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Text(
              label,
              style: TextStyle(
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

  // ─────────────────────────────────────────────────────────────
  // ─────────────────────────────────────────────────────────────
  // 지원자 바디 — 시안 섹션 순서 그대로
  // ─────────────────────────────────────────────────────────────
  Widget _buildUserBody(BuildContext context, double s, UserProvider up) {
    final theme = Theme.of(context);
    // [CP03] 순서·리듬 = 구성 확정 Q2·Q9(requests/DU_concept_CP03_composition_decision_2026-11-11.md).
    //   보이는(높이>0) 블록 사이에만 간격을 둔다 — 같은 수준 카드끼리 12, 그 밖 24. 숨은 카드는 간격도 남기지 않는다.
    //   각 블록의 표시 조건·목적지·복귀 갱신은 그대로다(순서만 바뀐다).
    return Padding(
      padding: const EdgeInsets.only(bottom: ConceptSpace.sectionGap),
      child: _RhythmColumn(children: [
        // [판정285 §2 · 대표 지시 2026-11-26] 순서 = 머리(인사·KST 날짜) → 독립 필수응답 → 실제 약속(B>A) →
        //   필요한 시작 준비 → 통합 날짜 영역(띠·선택일 내 일정·그날 일자리) → 지원 현황 → 초대 → 추천 2 → 수입 → 근무 기록.
        //   날짜띠는 머리 바로 아래(CP03 Q2)에서 내려왔다 — 응답 기한·출퇴근이 탐색보다 먼저 온다.
        //   `이번 주 일정` 섹션은 지웠다(같은 7칸 줄이 두 번 · 과거/전체는 하단 내 일정 탭).
        // ① 계정 이름 · 큰 머리 · KST 날짜
        _RhythmSlot(kind: _Rhythm.block, child: _buildGreeting(context, s, up)),
        // [P-제한A · 판정302 §2-1] 유한 이용 제한 중 — 로그인은 되므로 KST 끝 시각 · 막히는 일 · 그대로 되는 일을 홈 한 곳에서.
        //   제한이 없거나 끝났으면 높이 0(간격도 0). 판정 = RestrictionPolicy(로그인 관문과 같은 함수).
        _RhythmSlot(
            kind: _Rhythm.card,
            child: RestrictionNoticeCard(
                restrictedUntil: up.currentUser?.restrictedUntil, scale: s, horizontalPadding: _gutter(context))),
        // ② 독립 필수응답 — 약속보다 앞(Q2). 각자 표시 조건으로 스스로 숨는다.
        // [R7-P2-1 잔여] 자정을 넘긴 근무의 **퇴근**은 이미 시작된 일이다 — 응답하지 않으면
        //   `missed_checkout` 으로 자동 처리돼 임금이 다퉈진다. 오늘 약속이 함께 있으면 **둘 다** 보인다.
        _RhythmSlot(kind: _Rhythm.card, child: _buildOvernightCheckoutCard(context, s)),
        // [DS-03] 신분증 열람 요청 — 상대방이 기다리는 요청. Hero 우선순위 계산에 참여하지 않는다.
        _RhythmSlot(kind: _Rhythm.card, child: _buildIdRequestCard(context, s, up)),
        // 계약해지 응답 — 신분증 요청과 **별도** 표면(의미가 다르다)
        _RhythmSlot(kind: _Rhythm.card, child: _buildTerminationRequestCard(context, s, up)),
        // [RENEWAL-PROPOSAL-COMMITMENT] 연장 제안 — 사업장이 대답을 기다린다.
        _RhythmSlot(kind: _Rhythm.card, child: _buildRenewalProposalCard(context, s)),
        // [PII-DOC-R1.6.1] 서류 보완 할 일 — 이미 일한 급여가 막혀 있을 수 있다.
        _RhythmSlot(kind: _Rhythm.card, child: _buildCorrectionTaskCard(context, s)),
        // [R7-LEGAL.1B.1] 약관 재동의 — 해당 없으면 스스로 사라진다(공용 카드, 안쪽 여백은 범위 밖).
        // [PERF-P1] 첫 표시 전에도 마운트는 유지한다(자기 조회·복귀 갱신 그대로) — 보이지만 않게(높이 0 · 간격 0).
        _RhythmSlot(
            kind: _Rhythm.card,
            child: Offstage(
                offstage: !_zoneRevealed,
                child: LegalTaskCard(
                    scale: s,
                    loadReadiness: _reads.homeBundle != null ? _legalLoader : _reads.legalReadiness,
                    onReadiness: _onLegalReadiness))),
        // [PERF-P1 · 판정290 D290-01] 구역 하단·약속 앞 — '확인 중'(끝나지 않은 출처) · '확인 실패'(신분증·연장) 각 최대 1행.
        _RhythmSlot(kind: _Rhythm.card, child: _buildRequiredStatusRows(context, s)),
        // ③ 실제 약속 — B(오늘) > A(새 확정). 로딩 중 skeleton. [판정285 §2] 정상 0 의 큰 카드는 없앴다 —
        //   그 사실은 통합 날짜 영역의 짧은 안내가 말한다(지원 조회 실패·로딩은 0 으로 말하지 않는다).
        _RhythmSlot(kind: _Rhythm.section, child: _buildPriorityCard(context, s, theme)),
        // [판정290 D290-02] 구역 아래끝 표지(높이 0 · 간격 0) — 위쪽 변화의 실제 순높이를 이 표지의 이동으로 잰다.
        _RhythmSlot(kind: _Rhythm.card, child: SizedBox(key: _zoneEndKey, height: 0)),
        // ④ [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 대표 결정 2026-11-25 · 판정285 §2-4] 「시작 준비」(지역 · 신분 · 급여) —
        //   실제 약속 바로 뒤 한 자리(약속이 없으면 필수응답 바로 뒤). 자기 준비 안내다(필수응답으로 재분류하지 않는다).
        _RhythmSlot(kind: _Rhythm.card, child: _buildReadinessCard(context, s, up)),
        // ⑤ 통합 날짜 영역 — 내 일정만: 띠(확정/지원 중 두 점) → 범례·날짜 해제/선택 → 오늘 정상0 안내 | 선택일 내 일정.
        _RhythmSlot(kind: _Rhythm.section, child: KeyedSubtree(key: _anchorKey, child: _buildDateExplorer(context, s, theme))),
        // ⑥ [판정286] 일자리 섹션 하나 — 날짜 영역 바로 아래. 미선택 「추천 일자리」 ↔ 선택 「M월 D일 일자리」 ·
        //   카드 최대 2 · 상태 안내와 맨 아래 탐색 행동 하나(일자리 관련 안내·버튼은 여기 한 곳뿐).
        _RhythmSlot(kind: _Rhythm.section, child: _buildRecommendSection(context, s, up)),
        // ⑦ 내 지원 현황 → 초대 → 이번 달 수입 → 내 근무 기록
        _RhythmSlot(kind: _Rhythm.section, child: _buildApplicationStatus(context, s)),
        _RhythmSlot(kind: _Rhythm.card, child: _buildInviteBanner(context, s, theme)),
        _RhythmSlot(kind: _Rhythm.section, child: _buildIncomeSection(context, s, theme)),
        _RhythmSlot(kind: _Rhythm.section, child: _buildCareerSection(context, s, up)),
      ]),
    );
  }

  /// [CP03] 화면 좌우 여백 — 폭 360 미만 16, 그 외 20(다시 s 를 곱하지 않는다).
  double _gutter(BuildContext context) => ConceptSpace.gutter(MediaQuery.sizeOf(context).width);

  /// [DU306 Standards §12.1] 머리 행동행 묶음 아래 → 계정 메타 위 = 합계 8(머리 아래 여백 0 + 이 값).
  ///   관리자 홈이 같이 쓰는 ConceptSpace.headerToHero(16)는 바꾸지 않는다(관리자 홈은 다음 묶음).
  static const double _kHeaderToMeta = 8;

  /// [CP03] 홈 섹션 머리 — 제목 20/700, 행동 14/700 brand + 꺾쇠 아이콘 1개(문자열에 `›` 없음), receiver ≥48.
  ///   실제 사용 폭에 제목(한 줄 필요 폭) + 행동이 들어가지 않으면 행동을 제목 아래 오른쪽 줄로 내린다(정밀 §8 B 규칙 2).
  ///   [actionText] 는 보이는 글자(줄바꿈 제어문자 포함 가능), [actionLabel] 은 의미 이름(없으면 actionText).
  Widget _sectionHeader(BuildContext context,
      {required String title, String? subtitle, String? actionText, String? actionLabel, VoidCallback? onAction}) {
    final titleText = Text(TextLayout.keepWords(title), style: ConceptText.section(), semanticsLabel: title);
    final head = subtitle == null
        ? titleText
        : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            titleText,
            const SizedBox(height: 4),
            Text(subtitle, style: ConceptText.meta()),
          ]);
    if (actionText == null || onAction == null) return head;
    // [wrap] 은 제목 아래 줄에 놓일 때만 — 그때는 폭이 정해져 있어 목적지 문구가 좁으면 줄을 바꾼다(말줄임·축소 없음).
    //   한 줄 배치(측정상 들어감)에서는 글자를 고정 폭으로 둔다(바깥 Row 의 비유연 자식).
    Widget action({required bool wrap}) {
      final label = Text(actionText, style: ConceptText.count().copyWith(height: 1.3));
      // [CP03 C1] excludeSemantics 가 아래 GestureDetector 의 tap 의미를 지운다 — 같은 콜백을 이 의미 노드에 둔다(독립 노드).
      return Semantics(
        container: true,
        button: true,
        label: actionLabel ?? actionText,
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
    return LayoutBuilder(builder: (context, c) {
      final need = _oneLineWidth(context, title, ConceptText.section()) + 8 + _actionWidth(context, actionText);
      if (need <= c.maxWidth) {
        return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(child: head),
          const SizedBox(width: 8),
          action(wrap: false),
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        head,
        Align(alignment: Alignment.centerRight, child: action(wrap: true)),
      ]);
    });
  }

  /// [CP03] 한 줄 필요 폭 — 실제 글자 배율·DefaultTextStyle·locale 로 잰다(번들 글꼴).
  double _oneLineWidth(BuildContext context, String text, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    )..layout();
    final w = tp.width;
    tp.dispose();
    return w;
  }

  /// [CP03] 행동(글자 + 꺾쇠 18) 필요 폭 — 최소 receiver 48.
  double _actionWidth(BuildContext context, String text) {
    final w = _oneLineWidth(context, text, ConceptText.count().copyWith(height: 1.3)) + 18;
    return w < ConceptSpace.minTouch ? ConceptSpace.minTouch : w;
  }

  // ── 인사말 (시안 .greeting) ──────────────────────────────────
  Widget _buildGreeting(BuildContext context, double s, UserProvider up) {
    final user = up.currentUser;
    // [DU-VQ-01] 인사는 맥락일 뿐 다음 행동이 아니다 — 22sp 두 줄 + 구분선이 확정 카드보다 먼저 시선을 잡았다.
    //   한 줄(인사 보조색 + 이름 굵게)로 낮추고 구분선을 없앤다. 이름은 그대로 보인다(말줄임 없음, 길면 줄바꿈).
    // [DU1 구현69 VQ-01] 시안 '오늘도, 내 일정에 맞게 / 11월 5일 목요일' — 인사 아래 오늘 날짜(KST)로 화면 맥락을 준다.
    //   인사 크기는 후속14 결정대로 확정 카드보다 낮게 둔다(날짜는 보조색).
    final today = FormatHelper.toKstDate(_now());
    const wd = ['월', '화', '수', '목', '금', '토', '일'];
    // [CP03 Q1] 헤더 →16→ 계정 이름(14/400, 계정 메타) →4→ 큰 머리 `오늘도, 내 일정에 맞게`(24/700) →4→ KST 날짜(14/400).
    //   인사 조각은 큰 머리로 바꾸고 이름은 지우지 않고 메타로 옮긴다. 이름은 전문 그대로 자연 줄바꿈(말줄임 없음).
    //   큰 머리는 고정 문구라 낱말 사이에서만 줄을 바꾼다(의미 이름은 원문).
    final g = _gutter(context);
    return Padding(
      // [DU306 §12.1] 머리 →8→ 계정 메타(이전 머리 아래 10*s + 16 = W 25.2 / B 24.2).
      padding: EdgeInsets.fromLTRB(g, _kHeaderToMeta, g, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // [CP03 C1] 표시만 낱말 단위로 묶는다 — 긴 이름의 마지막 낱말과 `님`이 갈리지 않게(의미 이름·계정 원문 그대로).
        Text(TextLayout.keepWords('${user?.name ?? '사용자'}님'),
            style: ConceptText.meta(), semanticsLabel: '${user?.name ?? '사용자'}님'),
        const SizedBox(height: 4),
        Text(TextLayout.keepWords('오늘도, 내 일정에 맞게'),
            style: ConceptText.hero(), semanticsLabel: '오늘도, 내 일정에 맞게'),
        const SizedBox(height: ConceptSpace.heroToDate),
        Text('${today.month}월 ${today.day}일 ${wd[today.weekday - 1]}요일', style: ConceptText.meta()),
      ]),
    );
  }

  // ── 초대 배너 (INVITED 있을 때만 표시) ─────────────────────────
  Widget _buildInviteBanner(BuildContext context, double s, ThemeData theme) {
    final count = _invitedCount;
    if (count == 0) return const SizedBox.shrink();

    return Padding(
      // [CP03 Q9] 좌우 화면 여백만 — 위아래 간격은 본문 리듬(_RhythmColumn)이 맡는다.
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
      child: GestureDetector(
        onTap: () => Navigator.of(context, rootNavigator: true).push(
          MaterialPageRoute(
            // 초대 탭(index 6) 바로 오픈
            builder: (_) => const MyApplicationsScreen(initialTabIndex: 6),
          ),
        ).then((_) { if (mounted) _loadHomeData(); }),
        // [DU306 Standards §12.2] 초대는 확정 상태가 아니다 — 넓은 녹색 gradient·녹색 그림자를 걷고,
        //   같은 홈의 '기다리는 요청' 카드(신분증 열람 요청)와 같은 brand 한 겹(바탕 .07·테두리 .32·채운 원 아이콘)으로 낮춘다.
        //   건수·문구·마감 안내·목적지(초대 탭 6)·복귀 갱신·0건 숨김은 그대로다.
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: 16 * s, vertical: 12 * s),
          decoration: BoxDecoration(
            color: AppColors.brand.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.brand.withValues(alpha: 0.32)),
          ),
          child: Row(children: [
            Container(
              width: 38 * s,
              height: 38 * s,
              decoration: const BoxDecoration(
                color: AppColors.brand,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.mail_outlined,
                  color: AppColors.textOnDark, size: 20 * s),
            ),
            SizedBox(width: 12 * s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '업무 초대가 $count건 있어요',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 3 * s),
                  // [ISG2] 마감은 둘 중 **더 이른 쪽**이다 — 초대 후
                  //   24시간, 그리고 근무 시작. 어느 한쪽만 말하면 다른
                  //   쪽이 먼저 끝나는 경우를 숨긴다: 근무가 오늘 밤이면
                  //   24시간은 틀린 말이고, 다음 주 근무면 24시간이 먼저
                  //   끝난다. 건별 정확한 시각은 목록 카드가 말한다.
                  Text(
                    '초대 후 24시간과 근무 시작 중 빠른 때까지 수락할 수 있어요',
                    // 부제는 읽히는 보조색(textSecondary 5.92:1) — 흰 85% 글자를 녹색 위에 두던 것을 대신한다.
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: 8 * s),
            Icon(Icons.chevron_right, color: AppColors.brand, size: 20 * s),
          ]),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // Priority Hero — 3-state 카드 (시안 .hero-wrap)
  // STATE 우선순위: B(오늘 출퇴근) > A(새 확정 미확인) > C(기본)
  // ─────────────────────────────────────────────────────────────
  // ── Priority Card: State B(오늘 출근) / State A(새 확정) / 없으면 숨김 ──
  // 날짜 탐색(_buildDateExplorer)과 독립 — 확정이 있어도 날짜 탐색은 항상 노출
  // ── 자정을 넘겨 아직 퇴근하지 않은 근무 ────────────────────────
  //
  // [R7-P2-1 잔여 · UHR-18] 출퇴근 화면은 **어제 날짜의 진행 중 기록**을
  //   목록에 남긴다(자정 넘겨 퇴근하는 근무). 홈 Hero 는 오늘만 보므로,
  //   퇴근만 남은 사람에게 홈에서 갈 길이 없었다.
  //
  //   자격은 "어제 날짜 확정 근무"가 아니라 **실제로 출근했고 퇴근이 남은
  //   진행 중인 기록**이다. 목적지(`attendance_check_screen`)가 어제 기록을
  //   숨기는 조건과 같은 술어를 쓴다 — 두 화면이 다른 대상을 말하지 않는다:
  //     · `checkOut != null`            → 이미 퇴근
  //     · `missed_checkout`             → 자동 처리됨
  //     · `NO_SHOW` / `absent`          → 출근 자체가 없다
  //   여기에 홈 쪽 조건을 더한다:
  //     · `checkIn == null`             → 미출근이면 퇴근 CTA 를 만들지 않는다
  //     · 지원서가 `confirmedStatuses` 가 아니면 제외(취소·해지)
  //     · `userId` 재확인 — self-uid 계약을 화면에서도 깨지 않는다
  // ── 오늘 근무의 실제 근태 기록 ────────────────────────────────
  //
  // [E1-HACI] Hero(STATE B)는 진행 라벨·진행 바·CTA 를 **시계만 보고** 정했다.
  //   그래서 출근 기록이 없는 근무도 종료 시각이 지나면 `근무 완료` + 100% 로
  //   그려지고, 그 아래에 `출근하기` 버튼이 함께 떴다 — 한 카드가 서로
  //   모순되는 두 사실을 말했다(DEV 실측: 2026-10-13 10:00~11:00 확정 근무,
  //   근태 문서 0건).
  //
  //   매칭 술어는 새로 만들지 않는다 — `_openOvernightAttendance` 와
  //   `_rebuildCaches` 가 이미 쓰는 `userId` + `applicationId` 한 벌이고,
  //   목적지(`attendance_check_screen`)도 같은 `applicationId` 로 조회한다.
  //   읽기도 추가하지 않는다: `_attendances` 가 이번 달(KST) 전체 근태이므로
  //   오늘 건은 이미 메모리에 있다.
  //
  //   날짜는 `att.workDate` 로 본다(`app.workDate` 아님) — 장기 근무의
  //   `app.workDate` 는 계약 시작일 고정값이다.
  AttendanceModel? _todayAttendanceFor(ApplicationModel app) {
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) return null;
    final today = FormatHelper.toKstDate(_now());
    for (final att in _attendances) {
      if (att.userId != uid) continue;
      if (att.applicationId != app.id) continue;
      if (FormatHelper.toKstDate(att.workDate) != today) continue;
      return att;
    }
    return null;
  }

  AttendanceModel? _openOvernightAttendance() {
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) return null;
    // 지원 내역을 못 읽었으면 확정 여부를 확인할 수 없다 — 거짓 CTA 금지.
    if (_homeLoadFailed) return null;
    final yesterday =
        FormatHelper.toKstDate(_now()).subtract(const Duration(days: 1));

    for (final att in [..._attendances, ..._prevMonthTail]) {
      if (att.userId != uid) continue;
      if (FormatHelper.toKstDate(att.workDate) != yesterday) continue;
      if (att.checkInAt == null) continue;   // 출근하지 않았다
      if (att.checkOutAt != null) continue;  // 이미 퇴근했다
      if (att.status == 'missed_checkout' ||
          att.status == AttendanceModel.statusNoShow ||
          att.status == AttendanceModel.statusAbsent) {
        continue;
      }
      final app = _applications
          .where((a) => a.id == att.applicationId)
          .firstOrNull;
      if (app == null) continue;
      if (!AppStatus.confirmedStatuses.contains(app.status)) continue;
      return att;
    }
    return null;
  }

  Widget _buildOvernightCheckoutCard(BuildContext context, double s) {
    // [PERF-P1] 첫 1라운드 전·구역 첫 표시 전에는 그리지 않는다. 재조회 중에는 마지막 값을 그대로 둔다.
    if (!_zoneRevealed || !_mainRoundDone) return const SizedBox.shrink();

    // [ERROR ≠ EMPTY] 못 읽었으면 "퇴근이 남지 않았다"고 말하지 않는다.
    if (_overnightUnknown) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9]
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
                  '어제 근무의 퇴근 여부를 확인하지 못했어요',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              SizedBox(width: 8 * s),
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

    final att = _openOvernightAttendance();
    if (att == null) return const SizedBox.shrink();

    final wd = FormatHelper.toKstDate(att.workDate);
    final started = att.checkIn; // HH:mm — 반올림 적용 후 최종 출근 시각
    const accent = AppColors.warning;
    final subtitle = [
      '${wd.month}/${wd.day} 근무',
      if (att.businessName.isNotEmpty) att.businessName,
      if (started != null) '$started 출근',
    ].join(' · ');

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)), // [CP03 Q9]
      child: GestureDetector(
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute<void>(
                builder: (_) => const AttendanceCheckScreen()),
          );
          if (mounted) _loadHomeData();
        },
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 12 * s),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.32)),
          ),
          // [CP03] 정밀 §8 B 규칙 1 — 필수 행동 문구는 말줄임 없이 전문(자연 줄바꿈).
          // [CP03 C1] 제목·부제는 낱말(부제는 구분점 조각) 사이에서만 줄을 바꾸고, 본문 폭이 모자라면 `퇴근하기`를 아래 오른쪽 줄로.
          child: _taskCardRow(
            context,
            s,
            icon: Container(
              width: 38 * s,
              height: 38 * s,
              decoration:
                  const BoxDecoration(color: accent, shape: BoxShape.circle),
              child: Icon(Icons.logout_rounded,
                  size: 20 * s, color: AppColors.textOnDark),
            ),
            iconWidth: 38 * s,
            title: '퇴근 기록이 필요해요',
            titleDisplay: TextLayout.keepWords('퇴근 기록이 필요해요'),
            titleStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
            subtitle: subtitle,
            subtitleDisplay: TextLayout.phrases(subtitle),
            subtitleStyle: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
            actionText: '퇴근하기',
            actionStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: accent),
          ),
        ),
      ),
    );
  }

  /// [CP03 C1] 필수응답 카드(미퇴근·신분증 열람 요청) 안쪽 — 아이콘 · 본문(제목·부제 전문, 자연 높이) · 행동 글자.
  ///   필요 폭 = 제목·부제 표시 문자열의 가장 긴 낱말 단위(공백으로 나눈 조각) 한 줄 폭(실제 배율·DefaultTextStyle·locale).
  ///   행동을 같은 줄에 둘 때 본문에 남는 폭이 그보다 좁으면 행동을 본문 아래 오른쪽 줄로 내린다(말줄임·축소 없음).
  ///   [CP03 C1 r3] 같은 줄은 본문에 남는 폭이 **아이콘을 포함한 안쪽 전체 가용 폭(c.maxWidth)의 절반 이상**일 때만이다.
  ///   낱말 하나만 겨우 들어가는 좁은 기둥(B 미퇴근 115.5px, 제목 3줄·부제 6줄)을 막는다
  ///   (records/requests/DU_concept_CP03_c1_r3_resume_2026-11-12.md §2).
  ///   행동 글자는 따로 누르는 곳이 아니다 — 카드 전체 탭·목적지·표시 조건은 호출부 그대로다.
  Widget _taskCardRow(
    BuildContext context,
    double s, {
    required Widget icon,
    required double iconWidth,
    required String title,
    required String titleDisplay,
    required TextStyle titleStyle,
    required String subtitle,
    required String subtitleDisplay,
    required TextStyle subtitleStyle,
    required String actionText,
    required TextStyle actionStyle,
    Widget? actionTrailing,
    double actionTrailingWidth = 0,
    String? note,
    TextStyle noteStyle = const TextStyle(),
  }) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(titleDisplay, style: titleStyle, semanticsLabel: title),
        SizedBox(height: 3 * s),
        Text(subtitleDisplay, style: subtitleStyle, semanticsLabel: subtitle),
        // [DU595c · 판정177 §6] 셋째 줄(서류 보완 카드의 급여 안내) — 있을 때만 · 같은 낱말 조판 · 원문 이름. 다른 호출부는 넘기지 않는다(그대로).
        if (note != null) ...[
          SizedBox(height: 3 * s),
          Text(TextLayout.keepWords(note), style: noteStyle, semanticsLabel: note),
        ],
      ],
    );
    // [wrap] 은 아래 줄에 놓일 때만 — 그때는 폭이 정해져 있다(바깥 Row 의 비유연 자식일 때는 고정 폭 글자).
    Widget action({required bool wrap}) {
      final label = Text(actionText, style: actionStyle);
      return Row(mainAxisSize: MainAxisSize.min, children: [
        if (wrap) Flexible(child: label) else label,
        if (actionTrailing != null) actionTrailing,
      ]);
    }

    return LayoutBuilder(builder: (context, c) {
      double widest(String display, TextStyle style) {
        var w = 0.0;
        for (final unit in display.split(' ')) {
          if (unit.isEmpty) continue;
          final uw = _oneLineWidth(context, unit, style);
          if (uw > w) w = uw;
        }
        return w;
      }

      final tw = widest(titleDisplay, titleStyle);
      final sw = widest(subtitleDisplay, subtitleStyle);
      // [DU595c] 셋째 줄이 있으면 그 낱말 폭도 본다(없으면 0 — 다른 카드의 판정 그대로).
      final nw = note == null ? 0.0 : widest(TextLayout.keepWords(note), noteStyle);
      final need = [tw, sw, nw].reduce((a, b) => a > b ? a : b);
      final actionW = _oneLineWidth(context, actionText, actionStyle) + actionTrailingWidth;
      final inlineBody = c.maxWidth - iconWidth - 12 * s - 8 * s - actionW;
      if (inlineBody >= need && inlineBody >= c.maxWidth * 0.5) {
        return Row(children: [
          icon,
          SizedBox(width: 12 * s),
          Expanded(child: body),
          SizedBox(width: 8 * s),
          action(wrap: false),
        ]);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            icon,
            SizedBox(width: 12 * s),
            Expanded(child: body),
          ]),
          SizedBox(height: 8 * s),
          Align(alignment: Alignment.centerRight, child: action(wrap: true)),
        ],
      );
    });
  }

  Widget _buildPriorityCard(BuildContext context, double s, ThemeData theme) {
    final g = _gutter(context);
    // 로딩 중: skeleton (State B/A 여부 미확정이므로 자리 유지)
    // [PERF-P1] 구역 첫 표시 전 · 첫 1라운드 전 · (오늘 약속이 없는데) 확인한 새 확정 목록 복원 전 = 구역 전체의 '확인 중' 자리.
    //   재조회 중(_mainRoundDone)에는 뼈대로 돌아가지 않고 마지막 약속을 그대로 둔다.
    if (_promisePlaceholder) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: g),
        child: Semantics(
          key: const ValueKey('worker-home-required-pending'),
          container: true,
          label: '오늘 할 일을 확인하고 있어요',
          child: Container(
            height: 90 * s,
            decoration: BoxDecoration(
              color: AppColors.grey100,
              borderRadius: BorderRadius.circular(16),
            ),
          ),
        ),
      );
    }
    // [CP03 Q3·Q4·Q7] 섹션 제목은 카드 밖(20/700, 장식 점 없음) →12→ 카드.
    Widget section(String title, Widget card) => Padding(
          padding: EdgeInsets.symmetric(horizontal: g),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _sectionHeader(context, title: title),
            const SizedBox(height: ConceptSpace.sectionTitleToCard),
            card,
          ]),
        );
    // State B: 오늘 출근 (최우선)
    if (_heroTodayApp != null) {
      return section('오늘의 약속', _buildHeroStateB(context, s, _heroTodayApp!));
    }
    // State A: 새 확정 미확인
    if (_heroNewConfirmApp != null) {
      return section('새로 확정된 근무', _buildHeroStateA(context, s, _heroNewConfirmApp!));
    }
    // [판정285 §2 — CP03 Q7 대체] 정상 약속 0 의 큰 「오늘의 약속」 카드와 그 안의 `일자리 찾기` 는 없앴다.
    //   "오늘 확정된 근무가 없어요" 는 통합 날짜 영역이 한 번 말한다([_todayZeroNotice] — 같은 조건:
    //   로딩 끝·지원 조회 성공·B/A 없음). 지원 조회 실패·이전 값 유지(stale)는 여전히 0 으로 말하지 않는다.
    return const SizedBox.shrink();
  }

  /// [판정285 §2] 오늘 정상 0 — 미선택·로딩 끝·지원 조회 성공·실제 약속(B/A) 없음일 때만.
  ///   옛 큰 카드의 조건(`!_homeLoadFailed`)과 같다. 날짜를 고르면 선택일 상태로 바뀐다.
  bool get _todayZeroNotice =>
      _selectedDateChip == null && _mainRoundDone && !_homeLoadFailed && !_hasPromiseHero &&
      !_applicationsMaybePartial; // [판정287 C287-01] 200 건 상한으로 일부만 읽었으면 오늘 0 을 단정하지 않는다

  /// [판정287 C287-01] 오늘 0 을 단정할 수 없는 경우 — 일부만 읽음(200 건 상한)인데 읽은 목록에 오늘 약속이 없다.
  ///   정상 0 대신 미확인 안내를 한 번 말한다(새 전량 조회 0).
  bool get _todayPartialNotice =>
      _selectedDateChip == null && _mainRoundDone && !_homeLoadFailed && !_hasPromiseHero &&
      _applicationsMaybePartial;

  /// [CP03 Q4] 큰 시간 — `HH:mm` 과 `–HH:mm` 두 토큰 사이에서만 줄을 바꾼다(시각 안 숫자는 나누지 않는다). 의미는 원문 한 줄.
  Widget _promiseTime(String start, String end) {
    return Semantics(
      label: '$start–$end',
      excludeSemantics: true,
      child: Wrap(children: [
        Text(start, style: ConceptText.promiseTime()),
        Text('–$end', style: ConceptText.promiseTime()),
      ]),
    );
  }

  // ── 날짜 기반 일자리 탐색 — 상시 노출 (Priority Card와 독립) ──
  // 확정/출근 유무와 무관하게 항상 표시. ALfit의 핵심 탐색 기능.
  Widget _buildDateExplorer(BuildContext context, double s, ThemeData theme) {
    // [판정285 §2] 시작 준비 아래 한 섹션(섹션 사이는 본문 리듬) — 좌우 화면 여백만. 안쪽 카드·테두리 없음.
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
      child: _buildHeroStateC(context, s, theme),
    );
  }

  /// [DEVICE-MISMATCH-FIX] Hero 제목 — 진행 라벨·CTA 와 **같은 판정 순서**
  ///   (조회 실패 → 노쇼·결근 → 퇴근 → 출근 → 종료 → 출근 전).
  ///   근태를 못 읽었으면 출근 전이라고도, 끝났다고도 단정하지 않는다.
  String _heroTitle(
    ApplicationModel app, {
    required bool hasTime,
    required bool attUnknown,
    required bool isNoShow,
    required bool isAbsent,
    required bool hasCheckedIn,
    required bool hasCheckedOut,
  }) {
    final at = hasTime ? '${app.startTime} ' : '';
    if (attUnknown) return hasTime ? '오늘 ${app.startTime} 근무가 있어요' : '오늘 근무가 있어요';
    if (isNoShow) return '오늘 근무가 노쇼 처리됐어요';
    if (isAbsent) return '오늘 근무가 결근 처리됐어요';
    if (hasCheckedOut) return '오늘 근무를 마쳤어요';
    // [B2 · 2026-12-02] 출근만 하고 예정 종료가 지났으면 `근무 중` 이 아니다 — 아래 진행 라벨(`퇴근 기록이 필요해요`)과 같은 사실.
    //   장기는 이 카드가 그리는 오늘(KST)의 시각으로 본다(진행 라벨과 같은 날짜).
    if (hasCheckedIn) {
      return app.hasShiftEndedOn(_now(), _now()) ? '오늘 퇴근 기록이 없어요' : '오늘 근무 중이에요';
    }
    if (app.hasShiftEndedAt(_now())) return '오늘 $at근무 시간이 지났어요';
    return hasTime ? '오늘 ${app.startTime} 출근이에요' : '오늘 근무가 있어요';
  }
}
