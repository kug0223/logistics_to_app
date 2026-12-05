part of 'user_home_screen.dart';

// 근로자 홈 — 추천 일자리·경력 구역·관리자 모드 전환.
extension _UserHomeRecommend on _UserHomeScreenState {
  /// [PERF-P6] 추천 카드 사진 디코드 폭(px) — 표시 폭 × 화면 배율 × cover 여유 2.
  ///   사진은 `BoxFit.cover` 로 그린다. 칸 높이(IntrinsicHeight = 글자 덩이 높이)가 폭보다 크고
  ///   사진은 대개 가로형이라, 실제로 그려지는 사진 폭은 칸 폭의 1.3~2배가 된다. 칸 폭 그대로
  ///   디코드하면 그만큼 늘려 그려 흐려진다. 원본(최대 1920px) 디코드보다는 여전히 훨씬 작다.
  ///   화면 위젯과 미리 불러오기가 **같은 값**을 써야 이미지 캐시 키가 같아 한 번만 받는다.
  static int _recommendImageDecodeW(double displayW, double dpr) =>
      (displayW * dpr * 2).round();

  /// [PERF-P6] 보이는 추천 카드 사진(최대 2장)을 화면 위젯과 같은 키·크기로 미리 불러온다.
  ///   기다리지 않는다(첫 프레임·홈 읽기와 무관) · 실패는 삼킨다(카드가 자리표시를 그린다).
  ///   사진 칸이 숨겨졌거나 아직 잰 적이 없으면 아무것도 하지 않는다.
  /// [impl_12 · P2] 지금 보이는(날짜 미선택) 추천 두 장을 표시 DTO 로 만들어 저장한다. 날짜를 골라 둔 상태면 저장하지 않는다.
  void _saveRecommendCache(UserModel user, {required bool complete}) {
    if (!complete) return;
    final picks = _homeRecommendPick(user, _getRecommendedTos(user)).tos.take(HomeRecommendCache.maxCards);
    final cards = [
      for (final to in picks)
        HomeRecommendCard(
          toId: to.id,
          title: to.title.isNotEmpty ? to.title : to.businessName,
          businessName: to.businessName,
          regionLabel: _recommendLocationText(to),
          dateLabel: _recommendDateTextUnselected(
              to, to.workDetails.where((d) => !d.isClosed && !d.isTimeExpired).toList()),
          wageLabel: _recommendWageText(
              to.workDetails.where((d) => !d.isClosed && !d.isTimeExpired).toList()),
          workTypeIcon: to.workDetails.firstOrNull?.workTypeIcon,
          imageUrl: _businessCache[to.businessId]?.mainImageUrl, // 생성자가 공개 대표사진 출처·경로만 남긴다
        ),
    ];
    unawaited(_recCache.saveSuccess(
        uid: user.uid, scope: _recScope(user), cards: cards, fromCompleteSuccess: true));
  }

  void _precacheRecommendImages(UserModel user, Map<String, BusinessModel> cache) {
    final w = _recommendImageW;
    if (!mounted || w == null || w <= 0) return;
    final memW = _recommendImageDecodeW(w, MediaQuery.devicePixelRatioOf(context));
    final picks = _homeRecommendPick(user, _getRecommendedTos(user)).tos.take(2);
    for (final to in picks) {
      final url = cache[to.businessId]?.mainImageUrl;
      if (url == null || url.isEmpty) continue;
      unawaited(precacheImage(
        ResizeImage.resizeIfNeeded(memW, null, CachedNetworkImageProvider(url)),
        context,
        onError: (Object e, StackTrace? st) =>
            debugPrint('⚠️ 추천 사진 미리 불러오기 실패(무시)'),
      ));
    }
  }

  /// [impl_12 · P2] 캐시 추천 묶음 — 표시 문구·공개 대표사진만. 누르면 아무 일도 없다(live 상세는 확인 뒤 카드가 맡는다).
  Widget _cachedRecommendBlock(BuildContext context, double s, HomeRecommendSnapshot snap) {
    final k = Kst.wall(snap.savedAt);
    final hhmm = '${k.hour.toString().padLeft(2, '0')}:${k.minute.toString().padLeft(2, '0')}';
    final note = '마지막 확인 $hhmm · 확인 중';
    return Column(
      key: const ValueKey('worker-home-recommend-cached'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: '추천 일자리 마지막 확인 $hhmm, 지금 다시 확인하고 있어요',
          excludeSemantics: true,
          child: Padding(
            padding: EdgeInsets.only(bottom: 8 * s),
            child: Text(TextLayout.keepWords(note), style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ),
        ),
        for (var i = 0; i < snap.cards.length; i++) ...[
          if (i > 0) SizedBox(height: 8 * s),
          _cachedRecommendCard(context, s, snap.cards[i]),
        ],
      ],
    );
  }

  Widget _cachedRecommendCard(BuildContext context, double s, HomeRecommendCard c) {
    return Container(
      padding: EdgeInsets.all(12 * s),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14 * s),
        border: Border.all(color: AppColors.borderLight, width: 1.5),
      ),
      child: LayoutBuilder(builder: (context, box) {
        // 이미지 칸 규칙은 live 카드와 같다(글자 영역 ≥ 160 × 글자 배율 · 96→72→숨김).
        final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
        var imageW = 0.0;
        for (final w in [96 * s, 72 * s]) {
          if (box.maxWidth - w - 10 * s >= 160.0 * textScale) {
            imageW = w;
            break;
          }
        }
        final placeholder = JobImagePlaceholder(workTypeIcon: c.workTypeIcon);
        return IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (imageW > 0) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(12 * s),
                child: SizedBox(
                  width: imageW,
                  child: c.imageUrl != null
                      ? CachedNetworkImage(
                          imageUrl: c.imageUrl!,
                          fit: BoxFit.cover,
                          memCacheWidth: _recommendImageDecodeW(imageW, MediaQuery.devicePixelRatioOf(context)),
                          placeholder: (_, __) => placeholder,
                          errorWidget: (_, __, ___) => placeholder,
                        )
                      : placeholder,
                ),
              ),
              SizedBox(width: 10 * s),
            ],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(c.title, style: AppTextStyles.jobTitle(), maxLines: 2, overflow: TextOverflow.ellipsis),
                SizedBox(height: 2 * s),
                Text(c.businessName, style: AppTextStyles.businessName(), maxLines: 2, overflow: TextOverflow.ellipsis),
                SizedBox(height: 6 * s),
                if (c.dateLabel.isNotEmpty) _iconRow(icon: Icons.calendar_today_outlined, text: c.dateLabel, s: s),
                if (c.dateLabel.isNotEmpty) SizedBox(height: 3 * s),
                if (c.regionLabel.isNotEmpty) _iconRow(icon: Icons.location_on_outlined, text: c.regionLabel, s: s),
                if (c.wageLabel.isNotEmpty) ...[
                  SizedBox(height: 6 * s),
                  Text(c.wageLabel, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                ],
              ]),
            ),
          ]),
        );
      }),
    );
  }

  Widget _buildRecommendSection(BuildContext context, double s, UserProvider up) {
    final user = up.currentUser;
    if (user == null) return const SizedBox.shrink();

    // 전체 정렬 목록 → 홈에는 상위 2개만 표시. [판정286] 후보 총수는 더 이상 보이지 않는다(도착 수량과 같다는 보장 없음).
    final allRecommended = _getRecommendedTos(user);
    final homeRegion = user.homeRegion;

    // ── STATE A/B/C/D 분류 — homeRegion 기반 표시 전략 ──────────────
    // STATE A: 내 city TO 2건 이상 → city TO 2건만 표시, city 부제목
    // STATE B: 내 city TO 1건     → city TO 1건 + 타지역 TO 1건 혼합 표시, 부제목 없음
    // STATE C: 내 city TO 0건     → 타지역 TO 2건 표시 + 지역 안내 배너
    // STATE D: 전체 TO 0건        → 빈 상태 안내 메시지
    // STATE 0 (homeRegion 없음 또는 로딩 중): 기존 동작 유지 (상위 2건)
    // [PERF-P6] 분류는 `_homeRecommendPick` 하나 — 사진 미리 불러오기가 **실제로 보이는 두 장**을 고르는 데 같은 답을 쓴다.
    final pick = _homeRecommendPick(user, allRecommended);
    final List<TOModel> displayedTos = pick.tos;
    final int recState = pick.recState; // 0=no_home, 1=A, 2=B, 3=C, 4=D

    // ── [판정286] 섹션 제목 — 미선택 「추천 일자리」(신규·경험·지역 무관) ↔ 선택 「M월 D일 일자리」 ──
    //   경험별 `추천/둘러볼` 분기·후보 수 부제·머리 `전체 보기`는 대체했다. 탐색 행동은 섹션 맨 아래 하나뿐.
    final selected = _selectedDateChip;
    final String sectionTitle =
        selected != null ? '${selected.month}월 ${selected.day}일 일자리' : '추천 일자리';
    // 지역 우선 안내 — 행정구역(시·군·구) 우선이라는 사실만 말한다(거리 계산 없음 · `근처`/`가까운 순` 0).
    //   날짜를 고르면 제목에 날짜가 있으므로 부제를 두지 않는다(기존 규칙).
    final String? sectionSubtitle =
        (selected == null && recState == 1) ? '${homeRegion!.city} 일자리를 먼저 보여드려요' : null;
    // 탐색 행동 하나 — 미선택은 일반 일자리 탭(새 날짜 만들지 않음), 선택은 같은 KST 하루 날짜 필터.
    //   정상0·로딩·실패에도 유지한다(수량 없음 · 도착 수량·지원 가능을 약속하지 않음). 재시도는 별개 복구 행동.
    final String ctaLabel = selected != null ? '${selected.month}월 ${selected.day}일 일자리 보기' : '일자리 더 보기';
    void onCta() {
      final scope = UserTabScope.of(context);
      if (selected != null) {
        scope?.switchToTabWithDate(1, selected);
      } else {
        scope?.switchToTab(1);
      }
    }

    final infoStrong = TextStyle(fontSize: 13, color: AppColors.textPrimary, fontWeight: FontWeight.w600);
    final infoSub = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    // [BL287-01] 겹침으로 빠진 공고 수(확인된 사유만) · 한 줄 안내.
    final conflictExcluded = _conflictExcludedOn(user);
    Widget conflictNote(String text) => Padding(
          padding: EdgeInsets.only(top: 8 * s),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: EdgeInsets.only(top: 2 * s),
              child: Icon(Icons.info_outline, size: 14 * s, color: AppColors.textSecondary),
            ),
            SizedBox(width: 6 * s),
            Expanded(
              child: Text(TextLayout.keepWords(text), semanticsLabel: text,
                  style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ),
          ]),
        );
    Widget emptyNotice(String head, String sub) => Container(
          padding: EdgeInsets.symmetric(vertical: 8 * s),
          alignment: Alignment.center,
          child: Column(children: [
            Text(TextLayout.keepWords(head), semanticsLabel: head, style: infoStrong, textAlign: TextAlign.center),
            SizedBox(height: 4 * s),
            Text(TextLayout.keepWords(sub), semanticsLabel: sub, style: infoSub, textAlign: TextAlign.center),
          ]),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          key: const ValueKey('worker-home-jobs-section'), // 영역 키 — 시험·캡처가 이 섹션만 잰다(동작 없음)
          color: AppColors.surface,
          // [CP03 Q9] 좌우 화면 여백만 — 섹션 사이 24 는 본문 리듬이 맡는다.
          padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          _sectionHeader(context, title: sectionTitle, subtitle: sectionSubtitle),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          // 상태 — 로딩 → 공고 조회 실패 → 정상 표시 0 → 카드(285 우선순위 그대로). 안내는 이 섹션에서 한 번만.
          if (!_mainRoundDone && selected == null && _recSnapshot != null)
            // [impl_12 · P2] 마지막 성공 추천 — live 확인 전까지만 · '확인 중' 표지 · 누름 0
            _cachedRecommendBlock(context, s, _recSnapshot!)
          else if (_isLoadingData)
            Column(children: [
              _recommendSkeletonCard(s),
              SizedBox(height: 8 * s),
              _recommendSkeletonCard(s),
            ])
          // [R8-P7.4] 못 읽은 것을 "공고 없음"으로 말하지 않는다.
          //   두 빈 화면 문구보다 먼저 온다 — 목록이 빈 이유가 실패라면
          //   날짜별 문구든 전체 문구든 모두 사실이 아니다.
          else if (_postingsFailed)
            _postingsFailedCard(s)
          else if (selected != null && displayedTos.isEmpty)
            // 날짜 선택 + 그날 표시할 공고 0 — 다른 날 안내도 여기서 한 번(날짜 변경은 바로 위 띠).
            //   [BL287-01] 확정 근무와 겹쳐 빠진 공고가 확인되면 그 수를 함께 말한다(단정 0 · 사유 불명이면 기존 문구만).
            Column(children: [
              emptyNotice('이 날짜에 표시할 일자리가 없어요', '다른 날짜도 골라 보세요'),
              if (conflictExcluded > 0) conflictNote('확정된 근무 시간과 겹치는 일자리 $conflictExcluded개는 뺐어요'),
            ])
          // [판정285 C285-02] 정상 조회 뒤 표시 목록 0 — 지역 유무와 무관(recState 4 는 지역 분류 결과일 뿐 빈 조건이 아니다).
          else if (displayedTos.isEmpty)
            // STATE D: 전체 TO 없음 — [DU1 구현98 S080 V8·V9] 위아래 8 · 설명 textSecondary.
            emptyNotice('지금 표시할 일자리가 없어요', '새 일자리가 등록되면 여기에서 확인할 수 있어요')
          else ...[
            // STATE C: 내 city TO 없음 → 타지역 공고 표시 + 안내 배너
            if (recState == 3 && homeRegion != null) ...[
              Container(
                margin: EdgeInsets.only(bottom: 10 * s),
                padding: EdgeInsets.symmetric(
                    horizontal: 12 * s, vertical: 10 * s),
                decoration: BoxDecoration(
                  color: AppColors.grey50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.grey200),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline,
                        size: 14 * s, color: AppColors.textSecondary),
                    SizedBox(width: 6 * s),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${homeRegion.city}에 표시할 일자리가 없어요',
                            style: TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                                fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: 2 * s),
                          Text(
                            '다른 지역 일자리를 보여드려요',
                            // [DU474] textHint(grey400 · grey50 위 약 1.8) → textTertiary(5.03 · 보조 안내 · DU470 실패 안내와 같다).
                            style: TextStyle(
                                fontSize: 12,
                                color: AppColors.textTertiary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
            // 카드 목록 (STATE A/B/C/0 공통) — 최대 2(선택일이면 그날 공고만 · 다른 날로 채우지 않는다)
            Column(
              children: displayedTos.asMap().entries.map((entry) {
                final i = entry.key;
                final to = entry.value;
                return Padding(
                  padding: EdgeInsets.only(
                      bottom: i < displayedTos.length - 1 ? 8 * s : 0),
                  child: _recommendToCard(context, s, to, homeRegion),
                );
              }).toList(),
            ),
            // [BL287-01] 카드가 있어도 겹쳐서 빠진 공고가 확인되면 카드 아래 한 줄.
            if (conflictExcluded > 0) conflictNote('확정된 근무 시간과 겹치는 일자리 $conflictExcluded개는 빼고 보여 드려요'),
          ],
          // [판정286] 섹션 맨 아래 탐색 행동 하나 — 보조 위계(아웃라인 · brand · 최소 48). 큰 채움 CTA 를 쓰지 않는다.
          const SizedBox(height: ConceptSpace.infoGroupGap),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: onCta,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.brand,
                side: const BorderSide(color: AppColors.brand),
                minimumSize: const Size(ConceptSpace.minTouch, ConceptSpace.minTouch),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: Text(
                TextLayout.keepWords(ctaLabel),
                semanticsLabel: ctaLabel,
                textAlign: TextAlign.center,
                style: ConceptText.button().copyWith(color: AppColors.brand),
              ),
            ),
          ),
            ],
          ),
        ),  // 내부 Container 닫기
      ],  // 외부 Column.children 닫기
    );  // 외부 Column 닫기
  }

  // ── [impl_12 · P2] 추천 카드 문구 — 카드와 추천 표시 캐시(DTO)가 **같은 함수**를 쓴다(어긋남 0) ──────────
  /// 지역 줄(시·군·구).
  static String _recommendLocationText(TOModel to) {
    final city = to.businessCity;
    final district = to.businessDistrict;
    return [
      if (city != null && city.isNotEmpty) city,
      if (district != null && district.isNotEmpty) district,
    ].join(' ');
  }

  /// 날짜 미선택 모드의 날짜 줄 — 그룹 전체 기간 + 시간대 요약.
  static String _recommendDateTextUnselected(TOModel to, List<WorkDetailData> activeDetails) {
    String dateText;
    // 날짜 미선택 모드: Group 전체 기간 요약
    if (to.isFlexType) {
      final rs = to.rangeStart;
      if (rs != null) {
        // [TZ-FIX] KST calendar date 기준 표시 — device timezone 무관
        dateText = FormatHelper.formatDateShort(rs);
        if (to.totalSlots > 1) dateText += ' 외 ${to.totalSlots - 1}일';
      } else {
        dateText = '${to.totalSlots}일';
      }
    } else {
      // 신규 preset: workStartAvailableFrom ~ Until / custom·legacy: rangeStart ~ rangeEnd
      final DateTime? rs = to.hasWorkStartAvailableRange
          ? to.workStartAvailableFrom
          : to.rangeStart;
      final DateTime? endDt = to.hasWorkStartAvailableRange
          ? to.workStartAvailableUntil
          : to.rangeEnd;
      if (rs != null) {
        // [TZ-FIX] KST calendar date 기준 표시 — device timezone 무관
        dateText = FormatHelper.formatDateShort(rs);
        if (endDt != null) dateText += ' ~ ${FormatHelper.formatDateShort(endDt)}';
      } else {
        dateText = '';
      }
    }
    // 시간대 요약 — 모든 Work Slot이 같은 시간이면 표시, 다르면 "다양한 시간대"
    final times = activeDetails
        .map((d) => '${d.startTime}~${d.endTime}')
        .toSet();
    if (times.length == 1) {
      if (dateText.isNotEmpty) {
        dateText += ' · ${times.first}';
      } else {
        dateText = times.first;
      }
    } else if (times.length > 1) {
      if (dateText.isNotEmpty) {
        dateText += ' · 다양한 시간대';
      } else {
        dateText = '다양한 시간대';
      }
    }
    return dateText;
  }

  /// 급여 줄 — [details] 중 급여가 있는 것의 최저(범위면 `~`).
  static String _recommendWageText(List<WorkDetailData> details) {
    // [F293-WAGE-01] 시급 업무가 있으면 이 카드가 대표하는 업무 각각을 환산한 하루 예상 범위 + 시급 범위(보조) + 짧은 말.
    //   시급과 다른 유형이 섞이면 '업무별 급여 확인' · 일부 계산 불가면 '업무별 예상 금액 확인'(0원 합성 없음).
    final er = ExpectedWageRange.ofWorkDetails(details);
    final daily = ExpectedWageText.dailyRange(er);
    if (daily != null) {
      final rate = ExpectedWageText.rateRange(er);
      return [daily, if (rate != null) rate, if (er.complete) ExpectedWageText.shortNote].join(' · ');
    }
    final wageSources =
        details.where((d) => d.wage > 0).toList();
    String wageText = '';
    if (wageSources.isNotEmpty) {
      wageSources.sort((a, b) => a.wage.compareTo(b.wage));
      final minW = wageSources.first;
      final maxW = wageSources.last;
      if (maxW.wage > minW.wage) {
        // 범위 표시: "일급 40,000원~" (최저만, 물결로 범위 암시)
        wageText =
            '${FormatHelper.formatWageWithType(minW.wage, minW.wageType)}~';
      } else {
        wageText =
            FormatHelper.formatWageWithType(minW.wage, minW.wageType);
      }
    }
    return wageText;
  }

  /// 추천 TO 카드 — Group → Date Slot → Work Slot 구조 기반 요약 카드
  ///
  /// 구조:
  ///   ┌────────┐  공고제목            [상태배지] [♡]
  ///   │  사업장 │  사업장명
  ///   │  이미지 │  📅 날짜 요약 (날짜 미선택: 기간·시간대 / 선택: 날짜·가능업무수)
  ///   └────────┘  📍 지역
  ///               ─────────────────────────────────
  ///               급여 범위    [추천사유 1개]       ›
  ///
  /// - 날짜 미선택: Group 전체 요약 (기간 + 시간대 요약 + 최저~최고 급여)
  /// - 날짜 선택: 해당 Date Slot 기준 (가능한 Work Slot 수 + 기존 일정 충돌 제거)
  Widget _recommendToCard(BuildContext context, double s, TOModel to,
      UserRegion? homeRegion) {
    // ── 사업장 정보 (캐시) ─────────────────────────────────────
    final biz = _businessCache[to.businessId];
    final imageUrl = biz?.mainImageUrl;

    // ── 지역 정보 ─────────────────────────────────────────────
    final city = to.businessCity;
    final isNearby =
        homeRegion != null && city != null && city == homeRegion.city;
    final locationText = _recommendLocationText(to); // [impl_12] 카드·캐시 공용

    // ── 마감되지 않은 활성 Work Slot ─────────────────────────
    final activeDetails =
        to.workDetails.where((d) => !d.isClosed && !d.isTimeExpired).toList();

    // 업무 경험 매칭 (가장 많이 한 업무 유형 기준)
    final leadWorkType =
        activeDetails.isNotEmpty ? activeDetails.first.workType : '';
    final expCount = _cachedWorkTypeStats[leadWorkType];

    // ── 날짜 선택 시: 기존 확정 일정과 충돌 검사 ──────────────
    // ApplicationModel.startTime/endTime (HH:mm) vs WorkDetailData.startTime/endTime
    final List<ApplicationModel> confirmedOnDate;
    if (_selectedDateChip != null) {
      confirmedOnDate = _applications.where((a) {
        if (!AppStatus.confirmedStatuses.contains(a.status)) return false;
        final wd = FormatHelper.toKstDate(a.workDate);
        return wd == _selectedDateChip;
      }).toList();
    } else {
      confirmedOnDate = const [];
    }
    final hasExistingSchedule = confirmedOnDate.isNotEmpty;

    // 시간 겹침 여부 (분 단위 비교)
    int toMin(String hhmm) {
      final parts = hhmm.split(':');
      if (parts.length != 2) return 0;
      return (int.tryParse(parts[0]) ?? 0) * 60 +
          (int.tryParse(parts[1]) ?? 0);
    }

    bool overlaps(String sA, String eA, String sB, String eB) {
      final a0 = toMin(sA), a1 = toMin(eA);
      final b0 = toMin(sB), b1 = toMin(eB);
      // 야간 교대(종료<시작)는 단순 처리 — 일반 시간대만 비교
      return a0 < b1 && a1 > b0;
    }

    // 기존 확정 일정과 겹치지 않는 Work Slot만 추출
    final availableDetails = _selectedDateChip == null
        ? activeDetails
        : activeDetails.where((d) {
            return !confirmedOnDate.any(
                (a) => overlaps(d.startTime, d.endTime, a.startTime, a.endTime));
          }).toList();

    // ── 날짜 텍스트 ──────────────────────────────────────────────
    const wd = ['', '월', '화', '수', '목', '금', '토', '일'];
    String dateText;
    if (_selectedDateChip != null) {
      // 날짜 선택 모드: "8/12(수) · 가능한 업무 N개"
      final sd = _selectedDateChip!;
      final dayStr = '${sd.month}/${sd.day}(${wd[sd.weekday]})';
      final count = availableDetails.length;
      dateText = count > 0
          ? '$dayStr · 업무 $count개'
          : '$dayStr · 표시할 업무 없음';
    } else {
      dateText = _recommendDateTextUnselected(to, activeDetails); // [impl_12] 카드·캐시 공용
    }

    // ── 급여 범위 ─────────────────────────────────────────────
    // 날짜 선택 시: 가능한 Work Slot(충돌 제외) 기준
    // 날짜 미선택 시: 전체 활성 Work Slot 기준 (최저~최고 범위)
    final wageText = _recommendWageText(availableDetails); // [impl_12] 카드·캐시 공용

    // [CP03] 상태 배지(`마감임박` = 남은 인원≤2, `모집중` = 그 밖)는 삭제했다 — 실제 마감 기한·공개모집 상태의
    //   근거가 아니었다(문구 감사 U:4023–4038). 후보 필터·정렬·reader 는 그대로다.

    // ── 추천 사유 — 우선순위 1개만 표시 ─────────────────────────
    // 우선순위:
    //   1. 날짜 선택 + 기존 일정 있음 + 가능 업무 존재 → "내 일정과 일치"
    //   2. 업무 경험 있음 → "내 업무 경험과 일치"
    //   3. 내 지역 → "내 지역 일자리"
    //   없음 → 추천사유 미표시 (억지 chip 금지)
    // "선택한 날짜와 일치"는 섹션 제목 자체가 날짜를 나타내므로 중복 — 제거
    String? reasonLabel;
    IconData? reasonIcon;
    if (_selectedDateChip != null &&
        hasExistingSchedule && availableDetails.isNotEmpty) {
      // 기존 일정이 있는 날임에도 추가로 지원 가능한 업무가 있음
      reasonLabel = '함께 살펴볼 업무';
      reasonIcon = Icons.event_available_outlined;
    } else if (expCount != null && expCount > 0) {
      reasonLabel = '경험 있는 업무';
      reasonIcon = Icons.thumb_up_alt_outlined;
    } else if (isNearby) {
      reasonLabel = '내 지역 일자리';
      reasonIcon = Icons.location_on_outlined;
    }

    // ── 찜 상태 ─────────────────────────────────────────────────
    final isFav = context.watch<UserProvider>().isFavoriteTo(to.id);

    return GestureDetector(
      onTap: () async {
        final result = await NavigationHelper.push<bool>(
          context,
          destination: JobPostingScreen(
            to: to,
            workDetails: to.workDetails,
          ),
        );
        if (result == true && mounted) _loadHomeData();
      },
      child: Container(
        padding: EdgeInsets.all(12 * s),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14 * s),
          border: Border.all(color: AppColors.borderLight, width: 1.5),
        ),
        // [CARD-TWO-BLOCK] 카드를 **두 덩이**로 나눈다.
        //
        //   위: 이미지 + (제목·사업장명·날짜·지역)  — 이미지 높이는 지역 줄까지
        //   아래: 급여 + 추천사유 + 화살표          — 카드 **전폭**
        //
        //   예전에는 급여 줄까지 정보 컬럼 안에 있어서 이미지가 그 높이까지
        //   늘어났고(세로로 길쭉), 급여 줄은 이미지 폭(96s)과 간격(10s)을
        //   빼고 남은 폭만 썼다. 전폭으로 내리면 가용 폭이
        //     360dp 204.0 → 299.4 · 390dp 234.0 → 329.4 · 411dp 238.0 → 344.0
        //   이 되어 급여와 추천사유가 다시 한 줄에 들어간다
        //   (320dp 는 262.6 — 가장 긴 조합만 다음 줄).
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // [COMMON-TEXT-LAYOUT.28] 이미지 칸(96)이 고정이라 큰 글자에서 제목이 '[합성] …', 시간이 '09:00~1…' 로
            //   잘렸다. 카드 폭이 모자라면(글자 배율 반영) 장식 이미지 칸을 내리고 글자에 폭을 준다.
            // [대표 지적 2026-11-26 · 판정286 묶음] 옛 문턱 `카드 안쪽 ≥ 300 × 글자 배율`은 360dp 폰의 안쪽(≈295)에서도
            //   늘 이미지를 숨겼다. 문턱을 **이미지 뒤 남는 글자 영역**으로 바꾼다: 글자 영역 ≥ 160 × 글자 배율
            //   (제목 17/700 약 9자 + 찜 아이콘이 한 줄에 드는 폭). 96*s 가 안 되면 72*s 로 한 번 줄이고, 그래도 안 되면 숨긴다.
            //   360/1.0 · 320/1.0 = 96 표시 · 320/1.3 이상 큰 글자 = 숨김(글자 우선). 이미지 없는 사업장은 JobImagePlaceholder 그대로.
            LayoutBuilder(builder: (context, c) {
            final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
            const kTextMinBase = 160.0;
            var imageW = 0.0;
            for (final w in [96 * s, 72 * s]) {
              if (c.maxWidth - w - 10 * s >= kTextMinBase * textScale) {
                imageW = w;
                break;
              }
            }
            final showImage = imageW > 0;
            // [PERF-P6] 미리 불러오기가 같은 크기·같은 숨김 판정을 쓰도록 마지막으로 잰 칸 폭을 남긴다(상태 아님 · 다시 그리지 않음).
            _recommendImageW = imageW;
            final imageDecodeW = _recommendImageDecodeW(
                imageW, MediaQuery.devicePixelRatioOf(context));
            return IntrinsicHeight(
              child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── 사업장 이미지 (너비 고정·높이=지역 줄까지) ─────────
            if (showImage) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(12 * s),
              child: SizedBox(
                width: imageW,
                child: imageUrl != null
                    ? CachedNetworkImage(
                        imageUrl: imageUrl,
                        fit: BoxFit.cover,
                        // [PERF-P6] 원본 해상도(최대 1920px) 대신 표시 크기로 디코드 — 미리 불러오기와 같은 값.
                        memCacheWidth: imageDecodeW,
                        placeholder: (_, __) => JobImagePlaceholder(
                          workTypeIcon:
                              to.workDetails.firstOrNull?.workTypeIcon,
                        ),
                        errorWidget: (_, __, ___) => JobImagePlaceholder(
                          workTypeIcon:
                              to.workDetails.firstOrNull?.workTypeIcon,
                        ),
                      )
                    : JobImagePlaceholder(
                        workTypeIcon:
                            to.workDetails.firstOrNull?.workTypeIcon,
                      ),
              ),
            ),
            SizedBox(width: 10 * s),
            ],
            // ── 정보 영역 ───────────────────────────────────────
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 공고 제목 + 상태배지 + 찜
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        // 공고 제목은 식별 정보 — 두 줄까지(아주 길 때만 말줄임).
                        child: Text(
                          to.title.isNotEmpty ? to.title : to.businessName,
                          style: AppTextStyles.jobTitle(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      // [CP03] `모집중`/`마감임박` 배지와 그 간격 삭제(UH167·168) — 실제 기한·공개모집 근거가 없다.
                      SizedBox(width: 6 * s),
                      // 찜 버튼
                      GestureDetector(
                        onTap: () async {
                          // ignore: use_build_context_synchronously
                          await context
                              .read<UserProvider>()
                              .toggleFavoriteTo(to.id);
                        },
                        child: Icon(
                          isFav
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          size: 18 * s,
                          // [DU470] 비활성 하트 grey400(1.88) → textSecondary(공고 카드 DU458 · 일자리 탭 DU310 과 같다).
                          color: isFav ? AppColors.error : AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 2 * s),
                  // 사업장명 (서브타이틀)
                  Text(
                    to.businessName,
                    style: AppTextStyles.businessName(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  SizedBox(height: 6 * s),
                  // 날짜·업무수 요약 행
                  if (dateText.isNotEmpty)
                    _iconRow(
                        icon: Icons.calendar_today_outlined,
                        text: dateText,
                        s: s),
                  if (dateText.isNotEmpty) SizedBox(height: 3 * s),
                  // 지역 행 — 위 덩이의 마지막. 이미지 높이가 여기까지다.
                  if (locationText.isNotEmpty)
                    _iconRow(
                        icon: Icons.location_on_outlined,
                        text: locationText,
                        s: s),
                ],
              ),
            ),
          ],
              ),
            );
            }),
            SizedBox(height: 8 * s),
            // 구분선
            Divider(
                height: 1,
                thickness: 0.5,
                color: AppColors.borderLight),
            SizedBox(height: 8 * s),
            // 급여 범위 + 추천사유(1개) + 화살표 — 카드 전폭
            //
            // [RECRUITABLE-CARD-OVERFLOW] 이 행의 세 조각에 **flex 가 하나도
            //   없었다.** `Spacer` 는 남는 공간을 먹는 역할이라, 공간이
            //   모자라면 0 으로 줄고 그 뒤로는 그대로 넘쳤다. 그때는 이 행이
            //   정보 컬럼 안에 있어 이미지 폭(96s)과 간격(10s)까지 빼고 남은
            //   폭만 썼다 — 실측(번들 NotoSansKR):
            //
            //     옛 가용  320dp 172.5 · 360dp 204.0 · 390dp 234.0 · 411dp 238.0
            //     360dp  시급 12,000원 + 내 업무 경험과 일치 = 237.5 → 33.5px 넘침
            //     390dp  일급 150,000원~ + 내 업무 경험과 일치 = 257.7 → 23.7px
            //            (기기에서 본 `RIGHT OVERFLOWED BY 24 PIXELS`)
            //
            //   [CARD-TWO-BLOCK] 이 행을 카드 전폭으로 내린 뒤 가용 폭은
            //     320dp 262.6 · 360dp 299.4 · 390dp 329.4 · 411dp 344.0
            //   이다. 360dp 이상에서는 모든 급여·사유 조합이 **한 줄**이고,
            //   320dp 만 가장 긴 조합(월급 3,000,000원~ + 내 업무 경험과 일치
            //   = 257.8 vs 243.9)에서 다음 줄로 내려간다.
            //
            //   금액은 끝자리가 잘리면 **다른 금액으로 읽힌다** — 줄이지
            //   않는다. 추천 사유도 줄이면 뜻이 사라진다. 그래서 둘을
            //   `Wrap` 에 넣어 자리가 모자라면 **다음 줄로 내려가게** 한다.
            //   화살표는 바깥에 고정해 오른쪽 끝을 지킨다.
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                      Expanded(
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 6 * s,
                          runSpacing: 4 * s,
                          children: [
                            if (wageText.isNotEmpty)
                              Text(
                                wageText,
                                style: AppTextStyles.pay(),
                              ),
                            // 추천 사유 1개 (없으면 미표시)
                            if (reasonLabel != null)
                              Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(reasonIcon,
                                    size: 12 * s, color: AppColors.infoDark),
                                SizedBox(width: 3 * s),
                                // 큰 배율에서는 이 칩 하나가 줄 폭을 넘을 수
                                //   있다. 그때는 문구가 **다음 줄로 흐른다** —
                                //   줄이거나 자르지 않는다.
                                Flexible(
                                  child: Text(
                                    reasonLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.infoDark,
                                    ),
                                  ),
                                ),
                              ]),
                          ],
                        ),
                      ),
                      SizedBox(width: 4 * s),
                      Icon(Icons.chevron_right_rounded,
                          size: 18 * s, color: AppColors.grey400),
                    ],
                  ),
          ], // 바깥 Column.children
        ),
      ),
    );
  }

  /// 수입 섹션 한 행 — 레이블(좌) + 금액(우)
  Widget _incomeRow({
    required double s,
    required String label,
    required Color labelColor,
    required String? value,   // null → 로딩 placeholder
    required Color valueColor,
    required bool valueBold,
  }) {
    // [R7-P2-1 P21-H] 라벨·금액 어느 쪽에도 flex 가 없어서 320dp·배율 1.3 에
    //   `1,250,000원` 이 17px, 배율 2.0 에 36px 넘쳤다. **금액은 끝자리가
    //   잘리면 다른 금액으로 읽힌다** — 줄이지 않는다. 대신 자리가 모자라면
    //   금액이 다음 줄로 내려가게 한다(`Wrap`). 들어갈 때의 모양은
    //   이전과 같다(라벨 왼쪽 · 금액 오른쪽).
    //   (부모 Column 이 가운데 정렬이라 폭을 명시해야 좌·우가 갈린다)
    return SizedBox(
      width: double.infinity,
      child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 4 * s,
      children: [
        Text(label,
            style: TextStyle(
              fontSize: 13,
              color: labelColor,
              fontWeight: valueBold ? FontWeight.w700 : FontWeight.w500,
            )),
        value == null
            ? SizedBox(
                width: 80 * s,
                height: 16 * s,
                child: LinearProgressIndicator(
                  borderRadius: BorderRadius.circular(4),
                  color: AppColors.border,
                  backgroundColor: AppColors.borderLight,
                ))
            : Text(value,
                style: TextStyle(
                  fontSize: valueBold ? 15 : 13,
                  fontWeight: valueBold ? FontWeight.w900 : FontWeight.w600,
                  color: valueColor,
                  letterSpacing: -0.3,
                )),
        ],
      ),
    );
  }

  /// 아이콘 + 텍스트 한 줄 행 (날짜/지역 공통)
  Widget _iconRow(
      {required IconData icon, required String text, required double s}) {
    return Row(
      children: [
        Icon(icon, size: 13 * s, color: AppColors.textTertiary),
        SizedBox(width: 4 * s),
        // [COMMON-TEXT-LAYOUT.28] 날짜·시간·지역은 말줄임하지 않는다('09:00~1…') — 모자라면 줄을 바꾼다.
        Expanded(
          child: Text(
            text,
            style: AppTextStyles.jobMeta(),
          ),
        ),
      ],
    );
  }

  /// 스켈레톤 카드 — 시안 카드 구조와 동일한 placeholder
  /// [R8-P7.4] 공고를 못 읽었을 때의 자리.
  ///
  /// "없어요"가 아니라 "못 불러왔어요"라고 말하고, 다시 시도할 길을 준다.
  /// 빈 상태와 같은 여백·정렬을 쓴다 — 새 표현을 만들지 않는다.
  Widget _postingsFailedCard(double s) {
    return Container(
      padding: EdgeInsets.symmetric(vertical: 20 * s),
      alignment: Alignment.center,
      child: Column(
        children: [
          Text(
            '공고를 불러오지 못했어요',
            style: TextStyle(
                fontSize: 13,
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w600),
          ),
          SizedBox(height: 4 * s),
          Text(
            // [DU472] 지원 현황 실패 안내와 같은 방식(낱말 사이 줄바꿈 · 읽기는 원문).
            TextLayout.keepWords('잠시 후 다시 시도해 주세요'),
            semanticsLabel: '잠시 후 다시 시도해 주세요',
            // [DU470] textHint(grey400) → textTertiary(지원 현황 실패 안내와 같다).
            style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
          ),
          SizedBox(height: 10 * s),
          TextButton(
            onPressed: _isLoadingData ? null : () => _loadHomeData(),
            child: const Text('다시 시도'),
          ),
        ],
      ),
    );
  }

  Widget _recommendSkeletonCard(double s) {
    final radius12 = BorderRadius.circular(12 * s);
    final radius20 = BorderRadius.circular(20 * s);
    return Container(
      padding: EdgeInsets.all(12 * s),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14 * s),
        border: Border.all(color: AppColors.borderLight, width: 1.5),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 이미지 placeholder (96×96, radius 12)
          Container(
            width: 96 * s,
            height: 96 * s,
            decoration: BoxDecoration(
                color: AppColors.grey100, borderRadius: radius12),
          ),
          SizedBox(width: 10 * s),
          // 내용 placeholder
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 업무명 + 배지 행
                Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  Container(height: 14 * s, width: 110 * s, color: AppColors.grey100),
                  const Spacer(),
                  Container(
                      height: 16 * s, width: 44 * s,
                      decoration: BoxDecoration(
                          color: AppColors.grey100, borderRadius: radius20)),
                  SizedBox(width: 4 * s),
                  Container(width: 18 * s, height: 18 * s, color: AppColors.grey100),
                ]),
                SizedBox(height: 5 * s),
                // 사업장명
                Container(height: 11 * s, width: 90 * s, color: AppColors.grey100),
                SizedBox(height: 8 * s),
                // 날짜 행
                Container(height: 11 * s, width: 140 * s, color: AppColors.grey100),
                SizedBox(height: 5 * s),
                // 지역 행
                Container(height: 11 * s, width: 80 * s, color: AppColors.grey100),
                SizedBox(height: 10 * s),
                // 구분선
                Container(height: 0.5, color: AppColors.borderLight),
                SizedBox(height: 10 * s),
                // 급여 + 추천이유 행
                Row(children: [
                  Container(height: 13 * s, width: 80 * s, color: AppColors.grey100),
                  const Spacer(),
                  Container(height: 11 * s, width: 70 * s, color: AppColors.grey100),
                ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 추천 TO 목록 — Group → Date Slot → Work Slot 구조 기반
  ///
  /// 반환: 정렬된 전체 목록 (개수 제한 없음, 호출자가 slice)
  ///
  /// 필터링:
  ///   1. 마감·만원·예약공개·소프트삭제 제외
  ///   2. 이미 지원한 TO 제외
  ///   3. 날짜 선택 시: 해당 날짜에 슬롯이 있는 TO만
  ///      - contract: rangeStart~rangeEnd + workDays 검사
  ///      - flex: rangeStart~rangeEnd 내 (SlotModel 미로드 — 근사치)
  ///
  /// 정렬 우선순위:
  ///   1. 시간 충돌 없는 Work Slot 수 (내림차순)
  ///   2. 지역 일치 점수
  ///   3. 업무 경험 일치 여부
  ///   4. 마감임박 (남은 자리 적을수록 우선)
  ///   5. 최신 등록 (Firebase auto-id 역순)
  List<TOModel> _getRecommendedTos(UserModel user, {HomeRecruitableProjection? projection}) {
    // [R7-P4.4E.8A] 여기 있던 `appliedToIds.contains(to.id)` 를 지웠다.
    //   지원서 하나가 공고 전체를 지웠고, 그래서 flex 의 다른 날짜 모집이
    //   사라졌다. 판정은 날짜칩과 **같은** projection 이 한다.
    // [BL287-01] [projection] 을 주면 그것으로 같은 필터를 돌린다(겹침 제외 수 비교용 · 기본은 실제 후보).
    final proj = projection ?? _recruitable;

    // ── 날짜 선택 시: 해당 날짜의 확정 일정 캐시 (충돌 검사용) ──
    final List<ApplicationModel> confirmedOnDate;
    if (_selectedDateChip != null) {
      confirmedOnDate = _applications.where((a) {
        if (!AppStatus.confirmedStatuses.contains(a.status)) return false;
        final wd = FormatHelper.toKstDate(a.workDate);
        return wd == _selectedDateChip;
      }).toList();
    } else {
      confirmedOnDate = const [];
    }

    // 시간 겹침 (분 단위)
    int toMin(String hhmm) {
      final p = hhmm.split(':');
      if (p.length != 2) return 0;
      return (int.tryParse(p[0]) ?? 0) * 60 + (int.tryParse(p[1]) ?? 0);
    }

    bool timesOverlap(String sA, String eA, String sB, String eB) =>
        toMin(sA) < toMin(eB) && toMin(eA) > toMin(sB);

    // TO별 충돌 없는 가용 Work Slot 수
    int availCount(TOModel to) {
      final active = to.workDetails
          .where((d) => !d.isClosed && !d.isTimeExpired)
          .toList();
      if (confirmedOnDate.isEmpty) return active.length;
      return active
          .where((d) => !confirmedOnDate.any((a) =>
              timesOverlap(d.startTime, d.endTime, a.startTime, a.endTime)))
          .length;
    }

    // ── 기본 후보 필터 ──────────────────────────────────────────
    var candidates = _publishedTos.where((to) {
      if (to.status == TOStatus.closed ||
          to.status == TOStatus.expired ||
          to.status == TOStatus.scheduled) { return false; }
      if (to.isDeleted) return false;
      // [R8-P9D] 위 집계와 같은 기준 — flex 는 공고 전체 정원으로 닫지 않는다.
      if (!to.isFlexType &&
          (to.status == TOStatus.full ||
              (to.totalRequired > 0 &&
                  to.totalConfirmed >= to.totalRequired))) {
        return false;
      }
      // 지원 여부로 공고를 버리지 않는다 — 어느 하루라도 신규 지원 가능한
      //   근무가 남아 있으면 후보다. projection 이 아직 없으면(첫 프레임)
      //   남긴다 — 모르는 것을 "없다" 로 바꾸지 않는다.
      if (proj != null && !proj.hasAnyDate(to.id)) return false;
      return true;
    }).toList();

    // ── 날짜 선택 시: 해당 날짜에 슬롯이 있는 TO만 ───────────────
    if (_selectedDateChip != null) {
      final sd = _selectedDateChip!;
      const dowLabels = ['월', '화', '수', '목', '금', '토', '일'];
      final dowLabel = dowLabels[sd.weekday - 1];

      final sdKey = FormatHelper.toKstDateKey(sd);

      candidates = candidates.where((to) {
        // [R7-P4.4E.8A] flex 는 **그 날짜에 신규 지원 가능한 근무가 남아
        //   있는지**로 본다. 날짜칩과 같은 projection 을 쓴다 — 칩은 1인데
        //   목록은 0 같은 어긋남을 만들지 않는다.
        //   날짜를 확실히 알 때만 걸러내고, 모르면 남긴다 — 서버가 판정한다.
        if (to.isFlexType) {
          if (proj != null) return proj.isRecruitable(to.id, sd);
          if (to.slotDateKeys.isEmpty || !to.slotDatesLookComplete) return true;
          return to.slotDateKeys.contains(sdKey);
        }

        // 신규 preset: workStartAvailableFrom ~ Until / custom·legacy: rangeStart ~ rangeEnd
        final rs = to.hasWorkStartAvailableRange
            ? to.workStartAvailableFrom
            : to.rangeStart;
        final re = to.hasWorkStartAvailableRange
            ? to.workStartAvailableUntil
            : to.rangeEnd;
        if (rs == null) return false;
        // 날짜 범위 검사
        final sdDate = DateTime.utc(sd.year, sd.month, sd.day);
        final rsDate = FormatHelper.toKstDate(rs);
        if (sdDate.isBefore(rsDate)) return false;
        if (re != null) {
          final reDate = FormatHelper.toKstDate(re);
          if (sdDate.isAfter(reDate)) return false;
        }
        // contract: 요일 검사
        if (to.isContractType) {
          return to.workDays.isEmpty || to.workDays.contains(dowLabel);
        }
        // flex: rangeStart~rangeEnd 내에 있으면 포함 (SlotModel 없이 근사)
        return true;
      }).toList();
    }

    // ── 정렬 ────────────────────────────────────────────────────
    candidates.sort((a, b) {
      // 1. 가용 Work Slot 수 (충돌 제거 후, 내림차순)
      final aAvail = availCount(a), bAvail = availCount(b);
      if (aAvail != bAvail) return bAvail.compareTo(aAvail);

      // 2. 지역 점수
      final rA = _regionScore(a, user), rB = _regionScore(b, user);
      if (rA != rB) return rB.compareTo(rA);

      // 3. 업무 경험 일치 (TO workDetails 중 경험 있는 타입 존재 여부)
      final expA = a.workDetails
              .any((d) => (_cachedWorkTypeStats[d.workType] ?? 0) > 0)
          ? 1
          : 0;
      final expB = b.workDetails
              .any((d) => (_cachedWorkTypeStats[d.workType] ?? 0) > 0)
          ? 1
          : 0;
      if (expA != expB) return expB.compareTo(expA);

      // 4. 마감임박 우선 (남은 자리 적을수록 긴박)
      //    [INVITE-CAPACITY] 슬롯 공고는 합계로 남은 자리를 셀 수 없다 — 순위를 주지 않는다.
      final remA = (!a.isFlexType && a.totalRequired > 0)
          ? a.totalRequired - a.totalConfirmed : 999;
      final remB = (!b.isFlexType && b.totalRequired > 0)
          ? b.totalRequired - b.totalConfirmed : 999;
      if (remA != remB) return remA.compareTo(remB);

      // 5. 최신 등록 (Firebase auto-id 역순 — 시간순 생성이므로 근사치)
      return b.id.compareTo(a.id);
    });

    return candidates;
  }

  /// TO ↔ 사용자 지역 점수 (높을수록 우선)
  int _regionScore(TOModel to, UserModel user) {
    int score = 0;
    final toCity = to.businessCity;
    final toDistrict = to.businessDistrict;
    if (toCity == null) return 0;

    // preferredJobRegions 매칭 (가장 높은 가중치)
    for (final region in user.preferredJobRegions) {
      if (toCity == region.city) {
        score += 3;
        if (toDistrict != null &&
            region.district != null &&
            toDistrict == region.district) {
          score += 2;
        }
        break;
      }
    }

    // homeRegion 매칭
    final home = user.homeRegion;
    if (home != null && toCity == home.city) {
      score += 2;
      if (toDistrict != null &&
          home.district != null &&
          toDistrict == home.district) {
        score += 1;
      }
    }

    return score;
  }

  // ── 나의 ALfit — 경력 프로필 (시안 .sec 나의 ALfit) ─────────────
  Widget _buildCareerSection(BuildContext context, double s, UserProvider up) {
    final user = up.currentUser;
    final totalDays = user?.totalWorkDays ?? 0;
    final totalHours = user?.totalWorkHours ?? 0;
    final noShowCount = user?.noShowCount ?? 0;
    final attendanceRate = () {
      final total = totalDays + noShowCount;
      if (total == 0) return 100;
      return ((totalDays / total) * 100).round();
    }();

    // 업무 경험 칩 (최대 5개) — UserModel.workTypeStats 사용 (CF 누적 전체, 이번 달 한정 아님)
    final sortedStats = (user?.workTypeStats ?? {}).entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Container(
      color: AppColors.surface,
      // [CP03 Q9] 좌우 화면 여백만 — 섹션 사이 24 는 본문 리듬이 맡는다.
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 섹션 헤더 — `내 근무 기록`(실제 누적 근무·시간·출근율·업무 경험의 요약, UH182)
          _sectionHeader(context, title: '내 근무 기록'),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          // ── 신규 사용자 Empty State (근무 이력 없음) ──
          if (!_isLoadingData && totalDays == 0) ...[
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('아직 완료한 근무가 없어요',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textSecondary,
                    )),
                SizedBox(height: 4 * s),
                // [DU306] 같은 홈 지원 현황 빈 안내(DU1 구현98)와 같은 처리 — 설명 textHint(1.88:1) → textSecondary,
                //   탐색 링크 infoDark → brand, 링크 receiver 높이 48(글자 밖 빈 곳도 탭). 늘어난 receiver 위 여유가
                //   보이는 간격을 대신하도록 위 간격 16*s → 4*s. 문구·목적지(일자리 탭)는 그대로다.
                Text('근무를 마치면 기록이 쌓여요',
                    style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                SizedBox(height: 4 * s),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => UserTabScope.of(context)?.switchToTab(1),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: ConceptSpace.minTouch),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Text('일자리 찾기',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.brand,
                          )),
                      SizedBox(width: 3 * s),
                      Icon(Icons.arrow_forward_rounded,
                          size: 15 * s, color: AppColors.brand),
                    ]),
                  ),
                ),
              ],
            ),
          ] else ...[
          // ── 근무 이력 있는 사용자 — 한 줄 요약 ──
          // [DU194 C5] RichText 는 테마 글꼴(DefaultTextStyle)을 물려받지 않았다 → Text.rich(같은 글자·스타일, 배율은 MediaQuery 그대로)
          Text.rich(
            textScaler: MediaQuery.textScalerOf(context),
            TextSpan(
              style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary),
              children: [
                const TextSpan(text: '근무 완료 '),
                TextSpan(
                    text: '$totalDays회',
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
                // 출근율: 3회 이상 근무 시에만 표시
                if (totalDays >= 3) ...[
                  const TextSpan(text: '  ·  출근율 '),
                  TextSpan(
                      text: '$attendanceRate%',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: attendanceRate >= 90
                              ? AppColors.successDark
                              : AppColors.textPrimary)),
                ],
                const TextSpan(text: '  ·  총 '),
                TextSpan(
                    text: '$totalHours시간',
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
              ],
            ),
          ),
          SizedBox(height: 14 * s),
          // 업무 경험 레이블
          // [DU1 구현99 C99-1] 라벨·빈 안내 textHint(흰 바탕 1.879:1 실측) → textSecondary. 라벨(굵게)·안내(보통) 위계는 그대로.
          Text('업무 경험',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary,
                letterSpacing: 0.5,
              )),
          SizedBox(height: 8 * s),
          // 경험 칩 — 업무 유형별 완료 횟수
          if (sortedStats.isEmpty)
            Text('업무 유형 기록이 없어요',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary))
          else
            Wrap(
              spacing: 6 * s,
              runSpacing: 5 * s,
              children: sortedStats.take(5).map((e) => Container(
                padding: EdgeInsets.symmetric(horizontal: 13 * s, vertical: 6 * s),
                decoration: BoxDecoration(
                  color: AppColors.grey100,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text('${e.key} ${e.value}회',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    )),
              )).toList(),
            ),
          SizedBox(height: 4 * s),
          // "근무 기록 보기 →" 링크 — 일정 탭 현재 달로 이동
          // [DU191 C2-a] 위 간격 14→4, 터치 영역 최소 높이 48(고정 높이 아님)·글자 밖 빈 곳도 탭(opaque). 글자·아이콘·색·동작 그대로.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => UserTabScope.of(context)?.switchToScheduleNow(),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                // [DU306 §12.2] 탐색 링크 = brand(같은 홈의 `날짜 더보기`·`전체보기`·`일자리 찾기`와 한 색, infoDark 대신).
                Text('근무 기록 보기',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.brand,
                    )),
                SizedBox(width: 4 * s),
                Icon(Icons.arrow_forward_rounded, size: 16 * s, color: AppColors.brand),
              ]),
            ),
          ),
          ],  // else 닫힘
        ],
      ),
    );
  }

  // ── 네비게이션 헬퍼 ─────────────────────────────────────────
  Future<void> _switchToAdminMode(BuildContext context, UserProvider up) async {
    final bizIds = up.currentUser?.subAdminBusinessIds ?? [];
    if (bizIds.isEmpty) return;
    String? selected;
    if (bizIds.length == 1) {
      selected = bizIds.first;
    } else {
      selected = await DialogHelper.showSheet<String>(
        context,
        builder: (ctx) => BusinessSelectorSheet(
          businessIds: bizIds,
          businessNames: up.subAdminBusinessNames,
          selectedBusinessId: up.effectiveBusinessId,
        ),
      );
    }
    if (selected == null || !context.mounted) return;
    // [PD-01] switchToAdminMode → notifyListeners() → AuthWrapper 반응형 라우팅 → BusinessAdminShell
    await up.switchToAdminMode(selected);
  }
}
