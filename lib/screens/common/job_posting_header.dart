part of 'job_posting_screen.dart';

// 공고 상세 — 갤러리 앱바 · 공고 헤더 · 배지 칩 · 날짜 선택
extension _JobPostingHeader on _JobPostingScreenState {
  // ── 1. 갤러리 앱바 ────────────────────────────

  Widget _buildGalleryAppBar(BuildContext context) {
    final images = _galleryImages;
    final hasImages = images.isNotEmpty;
    final hasMultiple = images.length > 1;

    // 이미지 없음: 흰색 일반 앱바만 표시 (대형 placeholder 금지)
    if (!hasImages) {
      return SliverAppBar(
        pinned: true,
        floating: false,
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 1,
        surfaceTintColor: AppColors.surface,
        // [CP05] 시안·Q6 화면 타이틀 — 대상 중심 명사형 `일자리 상세`(사진 없는 흰 앱바에만. 사진 갤러리 분기는 그대로).
        centerTitle: true,
        title: Text('일자리 상세',
            style: ConceptText.body().copyWith(fontWeight: FontWeight.w700)),
        // 원(40)·아이콘 모양은 그대로 두고 누르는 영역만 leading 슬롯 전체(56×56)로 넓힌다.
        //   이전에는 GestureDetector 가 Padding(8) 안 원 Container 에 붙어 원 안쪽(반지름 20)만 닿았다
        //   — 40 상자 모서리·중심 기준 48 상자 8점 미도달(구현112 실측). opaque 라 Padding 여백도 같은 receiver 가 받는다.
        //   사진 있는 갤러리 분기 뒤로도 같은 구조이나 이번 범위가 아니다(별도 후보).
        // 사진 없는 분기 custom 뒤로는 tap 동작만 있고 이름·역할이 없었다(구현116 semantics 실측: label ""·isButton false).
        //   기존 MaterialLocalizations 의 뒤로 이름(ko '뒤로')과 button 역할을 같은 노드에 단다. 크기·hit·Navigator.pop 은 그대로다.
        leading: Semantics(
          container: true,
          button: true,
          label: MaterialLocalizations.of(context).backButtonTooltip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.pop(context),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Container(
                decoration: const BoxDecoration(
                  color: AppColors.grey100,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.arrow_back,
                    color: AppColors.textPrimary, size: 20),
              ),
            ),
          ),
        ),
        actions: [
          if (widget.mode == TODetailMode.adminPreview)
            Container(
              margin: const EdgeInsets.only(right: 12, top: 8, bottom: 8),
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.visibility, size: 15, color: AppColors.textOnDark),
                  const SizedBox(width: 4),
                  Text('미리보기',
                      style: ResponsiveHelper.smallStyle(context).copyWith(
                          color: AppColors.textOnDark, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
        ],
      );
    }

    // 이미지 있음: 사업장 갤러리 앱바
    final double expandedHeight = hasMultiple ? 300 : 240;

    return SliverAppBar(
      expandedHeight: expandedHeight,
      pinned: true,
      // black87(불투명도 87%)이라 완전히 접힌 뒤 머리 아래로 스크롤된 본문 사업장명이 비쳐
      //   뒤로 원·화살표와 겹쳤다(구현113·114 관측, 구현115 A/B: 같은 RGB 의 불투명 black 에서 사라짐). 흰 본문 위 black87 의
      //   겉보기(#222222)와 같은 계열의 불투명 토큰으로 바꾼다. 펼친 상태는 사진이 이 바탕을 덮는다.
      backgroundColor: AppColors.grey900,
      foregroundColor: AppColors.textOnDark,
      elevation: 0,
      // 원(40)·아이콘 모양은 그대로 두고 누르는 영역만 leading 슬롯 전체(56×56)로 넓힌다.
      //   이전에는 원 안쪽(반지름 20)만 뒤로가 받고, 슬롯의 나머지 탭은 아래 배경 사진(PageView 항목 GestureDetector)으로 떨어져
      //   사진 미리보기가 열렸다 — 접힌 상태에서도 보이지 않는 배경이 받았다(구현113 실측). opaque 라 슬롯 안 탭은 뒤로가 받는다.
      //   사진 없는 분기(구현112)와 같은 방식이다. 툴바의 나머지 영역 탭이 배경 미리보기로 가는 것은 이번 범위가 아니다.
      // 사진 있는 분기 custom 뒤로는 tap 동작만 있고 이름·역할이 없었다(구현116 semantics 실측: label ""·isButton false).
      //   기존 MaterialLocalizations 의 뒤로 이름(ko '뒤로')과 button 역할을 같은 노드에 단다. 크기·hit·Navigator.pop 은 그대로다.
      leading: Semantics(
        container: true,
        button: true,
        label: MaterialLocalizations.of(context).backButtonTooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.pop(context),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Container(
              decoration: BoxDecoration(
                color: AppColors.scrim35,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.arrow_back, color: AppColors.textOnDark, size: 20),
            ),
          ),
        ),
      ),
      actions: [
        if (widget.mode == TODetailMode.adminPreview)
          Container(
            margin: const EdgeInsets.only(right: 12, top: 8, bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.visibility, size: 15, color: AppColors.textOnDark),
                const SizedBox(width: 4),
                Text('미리보기',
                    style: ResponsiveHelper.smallStyle(context).copyWith(
                        color: AppColors.textOnDark, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
      ],
      flexibleSpace: FlexibleSpaceBar(
        collapseMode: CollapseMode.pin,
        background: Stack(
          fit: StackFit.expand,
          children: [
            // 메인 이미지 (PageView) — 탭으로 전체화면 미리보기 가능
            // 완전히 접혀 배경이 보이지 않을 때만 사진이 탭·넘김을 받지 않는다(_GalleryHiddenInputGate).
            //   펼침·중간 접힘(배경이 보이는 동안)과 사진 미리보기 동작은 그대로다.
            _GalleryHiddenInputGate(
              child: PageView.builder(
                controller: _galleryController,
                itemCount: images.length,
                onPageChanged: (i) => setState(() => _galleryPage = i),
                // 사진 tap receiver 는 동작만 있고 이름·역할이 없었다(구현118 semantics 실측: label ""·isButton false).
                //   같은 노드에 '사업장 사진 미리보기' 이름과 button 역할을 단다. 동작(showImagePreview)·크기·hit 는 그대로다.
                itemBuilder: (_, i) => Semantics(
                  container: true,
                  button: true,
                  label: '사업장 사진 미리보기',
                  child: GestureDetector(
                    onTap: () => CommonWidgets.showImagePreview(
                      context, images,
                      initialIndex: i,
                    ),
                    child: ImageHelper.buildCachedImage(
                      images[i],
                      fit: BoxFit.cover,
                      memCacheWidth: _memCacheWidth,
                      fadeInDuration: const Duration(milliseconds: 150),
                    ),
                  ),
                ),
              ),
            ),
            // 그라데이션 오버레이 (상단/하단)
            // IgnorePointer 필수: decoration이 있는 Container는 기본적으로
            // HitTestBehavior.opaque → 아래 PageView 제스처(스와이프)를 차단함
            IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.25, 0.75, 1.0],
                    colors: [
                      AppColors.scrim40,
                      Colors.transparent,
                      Colors.transparent,
                      AppColors.scrim30, // [R6-B J38] 사진 위 덮개 검정 0.3 = 토큰
                    ],
                  ),
                ),
              ),
            ),
            // 우하단 페이지 인디케이터 "1/4"
            if (hasMultiple)
              Positioned(
                bottom: 12,
                right: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.scrim55,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${_galleryPage + 1}/${images.length}',
                    style: const TextStyle(
                      color: AppColors.textOnDark,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ── 2. 공고 헤더 ──────────────────────────────

  /// [CP05] 정밀 §8 — 화면 좌우 여백(gutter). 320 계열 16·그 외 20, 글자 배율을 다시 곱하지 않는다.
  double _gutter(BuildContext context) => ConceptSpace.gutter(MediaQuery.sizeOf(context).width);

  /// [CP05] 정밀 §8 — 표면 밖 섹션 제목 20/700(장식 아이콘 없음). 낱말 단위 줄바꿈, 의미 이름은 원문.
  Widget _sectionTitle(String text) =>
      Text(TextLayout.keepWords(text), semanticsLabel: text, style: ConceptText.section());

  Widget _buildPostingHeader(BuildContext context) {
    final g = _gutter(context);

    final isEffectivelyClosed = _isEffectivelyClosed;
    final isSoonDeadline = !isEffectivelyClosed && _isAnySoonDeadline();

    // [R7-P1-2] 모집중은 진행 상태다 — green 은 달성(충족·확정)에 남긴다.
    //   solid pill 이므로 CTA brand(#1565C0)와 구분되는 infoMedium(#1E88E5)을 쓴다.
    // [INVITE-CAPACITY] FULL ≠ DONE — 자리가 다 찬 것과 모집이 끝난 것을 다르게 말한다.
    final (statusLabel, statusColor) = isEffectivelyClosed
        ? (_closedByCapacityOnly ? ('인원 마감', AppColors.grey500) : ('모집 종료', AppColors.grey500))
        : isSoonDeadline
            ? (DeadlineText.imminentLabel, AppColors.warning)
            : ('모집중', AppColors.brand); // [R6 J36] 모집중 = 진행 → brand(대표 12-04 · 공고 표와 같은 토큰)

    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(g, 16, g, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // [CP05] 정밀 §4·§9 — 실제 분류(업종·세부 업종)·근무 유형·대표 지급 방식 필을 사업장명 위에 모은다(시안 순서).
          _buildWorkTypeBadgeChips(context),
          // ── 사업장 영역 ────────────────────────────
          if (_business != null) ...[
            // 사업장명 (공고 제목보다 크게, 명확하게)
            // [DU1] 큰 글씨에서 '사업|장'처럼 음절로 끊지 않는다 — 단어 단위 줄바꿈
            // [CP05] 정밀 §8 — 상세 사업장 28/700/1.25/−0.2, 길면 여러 줄. 의미 이름은 원문.
            Text(
              TextLayout.keepWords(_business!.name),
              semanticsLabel: _business!.name,
              style: ConceptText.detailBusiness(),
            ),
            // 핵심 시설/환경 배지 칩
            const SizedBox(height: 8),
            _buildFacilityBadgeChips(context),
            // 한줄 소개
            // [CP05] 정밀 §8 — 사업장이 쓴 소개는 말줄임 없이 메타 14 로 전문을 보인다.
            if (_business!.oneLineIntro != null &&
                _business!.oneLineIntro!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                _business!.oneLineIntro!,
                style: ConceptText.meta(),
              ),
            ],
            // 사업장과 공고는 한 머리말이다 — 구분선(+위아래 16)이 두 덩어리로 끊어 읽게 했다. 간격만 둔다.
            const SizedBox(height: ConceptSpace.infoGroupGap),
          ],

          // ── 공고 영역 ──────────────────────────────
          // 공고 제목 + 상태 배지 (사업장명보다 작은 위계)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                // 사업장명(bold 큰 글씨) 바로 아래라 같은 bold 로 경쟁했다 — 한 단계 가볍게(w600, 기존 결정: 사업장명이 위)
                // [CP05] 정밀 §8 — 본문 16(사업장 28 아래 한 단계), 굵기 700.
                child: Text(
                  _to!.title,
                  style: ConceptText.body().copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              // [DU1] 채운 알약(흰 글자) → 옅은 배경 + 진한 글자 배지(시안). 흰 글자/warning(#FF9800) 대비 2.2:1 해소.
              //   의미 구분은 그대로: 모집중=brand · 마감임박=warning · 종료/인원 마감=중립(FULL ≠ DONE 문구 유지).
              Builder(builder: (context) {
                final (bg, fg) = statusColor == AppColors.warning
                    ? (AppColors.warningBg, AppColors.warningDark)
                    : statusColor == AppColors.grey500
                        ? (AppColors.grey100, AppColors.textSecondary)
                        : (AppColors.brandSurface, AppColors.brand);
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    statusLabel,
                    // [CP05] 정밀 §8 상태 필 13/700(글자색은 위 쌍의 fg 그대로).
                    style: ConceptText.pill(fg).copyWith(color: fg),
                  ),
                );
              }),
            ],
          ),
          // 공고 설명
          // [CP05] 정밀 §8 — 공고 본문은 업무·본문 16 으로, 말줄임 없이 전문(중요 조건을 3줄로 자르지 않는다).
          if (_to!.description != null && _to!.description!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _to!.description!,
              style: ConceptText.body(color: AppColors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  /// 사업장 시설 배지 칩 (냉장물류, 주차가능, 중식제공 등)
  Widget _buildFacilityBadgeChips(BuildContext context) {
    final chips = <String>[];

    // 시설 목록
    if (_business!.facilities?.isNotEmpty == true) {
      chips.addAll(_business!.facilities!.take(2));
    }
    // 주차
    if (_business!.parkingAvailable) chips.add('주차 가능');
    // 식사
    if (_business!.mealsProvided?.isNotEmpty == true) {
      final meal = _business!.mealsProvided!.first;
      chips.add('$meal 제공');
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: chips.map((chip) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.grey100,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.grey200),
        ),
        child: Text(
          chip,
          style: ResponsiveHelper.tinyStyle(context)
              .copyWith(color: AppColors.grey700, fontWeight: FontWeight.w500),
        ),
      )).toList(),
    );
  }

  /// 근무유형 배지 칩 (단기, 익일지급, 장기가능 등)
  /// [CP05] 정밀 §4 상세 분류 필 — 실제 업종·세부 업종(사업장 문서 값 그대로)을 맨 앞에 두고,
  ///   근무 유형·대표 지급 방식(첫 업무 기준, 기존 제한 그대로)과 같은 분류 필(#E4ECFD/#25325B 13/700 H10/V4 r8)로 통일한다.
  ///   색으로 단기/장기·지급 방식을 구별하던 보라·초록은 쓰지 않는다(글자가 구별한다).
  Widget _buildWorkTypeBadgeChips(BuildContext context) {
    final chips = <String>[];

    // 실제 분류 — 비어 있으면 넣지 않는다(새 값 추정 0). 업종과 세부 업종이 같으면 한 번만.
    final biz = _business;
    if (biz != null) {
      final parts = <String>[
        for (final v in [biz.category.trim(), biz.subCategory.trim()])
          if (v.isNotEmpty) v,
      ];
      if (parts.length == 2 && parts[0] == parts[1]) parts.removeLast();
      if (parts.isNotEmpty) chips.add(parts.join(' · '));
    }

    // 근무 유형
    chips.add(_to!.jobTypeLabel);

    // 대표 급여 지급 방식 (첫 번째 workDetail 기준)
    if (_workDetails.isNotEmpty) {
      final payLabel = _workDetails.first.payScheduleTypeLabel;
      if (payLabel.isNotEmpty) {
        chips.add(payLabel);
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: ConceptSpace.promiseChipToBusiness),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: chips.map((c) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: ConceptSurface.category(),
          child: Text(
            TextLayout.keepWords(c),
            semanticsLabel: c,
            style: ConceptText.pill(AppColors.conceptNavy),
          ),
        )).toList(),
      ),
    );
  }

  // ── 3. 날짜 선택 (flex TO) ────────────────────

  /// 단기 공고인데 유효한 슬롯이 없을 때 — 날짜 선택기 대신 안내 메시지
  /// (슬롯 미생성 / 마감 초과 / visibleFrom 미도달 공통 처리)
  Widget _buildNoSlotsMessage(BuildContext context) {
    // [CP05] 정밀 §4·§8 — 선택할 날짜가 없는 것은 오류가 아니다(중립 보조 글자). 여백은 gutter·섹션 간격. 문구 그대로.
    final g = _gutter(context);
    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(g, ConceptSpace.sectionGap, g, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 3),
            child: Icon(Icons.event_busy_outlined,
                size: 18,
                color: AppColors.textSecondary),
          ),
          const SizedBox(width: 12),
          // 제약 없는 Text 가 Row 를 넘겼다 — 360dp 에서 30px.
          //   아래 `_buildSlotLoadErrorMessage` 는 같은 구조에 Expanded 를
          //   쓰고 있었다. 같은 컨테이너의 두 문장이 다른 규칙을 쓰고 있었다.
          Expanded(
            child: Text(
              '선택할 수 있는 날짜가 없어요',
              style: ConceptText.body(color: AppColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  /// [POSTING-V2-03C.1] 근무일 목록을 완전하게 불러오지 못했을 때.
  ///
  /// _buildNoSlotsMessage와 같은 컨테이너를 쓰되 **실패**임을 말한다.
  /// 근무일이 실제로 없는 것이 아니라 확인할 수 없는 상태다.
  Widget _buildSlotLoadErrorMessage(BuildContext context) {
    // [CP05] 정밀 §4 상세 — 조회 실패는 errorDark(선택 불가·날짜 없음과 다른 상태). 여백은 gutter·섹션 간격. 문구 그대로.
    final g = _gutter(context);
    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(g, ConceptSpace.sectionGap, g, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 3),
            child: Icon(Icons.cloud_off_rounded,
                size: 18,
                color: AppColors.errorDark),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '근무 일정을 불러오지 못했습니다.\n잠시 후 다시 시도해주세요.',
              style: ConceptText.body(color: AppColors.errorDark),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDatePicker(BuildContext context) {
    final s = _gutter(context);
    // [CP05] 정밀 §8·§9 — 섹션 제목 20/700 + 열람 문맥 한 줄(14). 날짜를 고르는 것은 **그날 업무를 보는 것**이고
    //   지원 선택(업무 `선택`)과 다르다 — 문구가 그 차이를 말한다(열람일 ≠ 지원 선택).
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.only(top: ConceptSpace.sectionGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sectionTitle('근무 날짜'),
                const SizedBox(height: 4),
                Text(
                  TextLayout.keepWords('날짜를 고르면 그날의 업무가 보여요'),
                  semanticsLabel: '날짜를 고르면 그날의 업무가 보여요',
                  style: ConceptText.meta(),
                ),
              ],
            ),
          ),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          // [R7-P2-2 후속 P22-D] 날짜 칩 줄은 높이 82·폭 62 로 고정돼 있었다.
          //   요일·날짜·가능한 업무 수 세 줄이 들어가는 칸이라 글자를 키우면
          //   **업무 수가 잘려 어느 날에 무엇이 열려 있는지 잃는다.**
          //   글자 배율을 따라간다(상한은 둬서 목록이 화면을 삼키지 않게).
          // [DU1] 고정 높이(배율 비례)는 번들 NotoSansKR·320dp·2.0 에서 35~47px 넘쳤다 — 칩 줄 높이를 내용에 맞춘다.
          //   가로 스크롤은 그대로, 같은 줄의 칩은 가장 긴 칩 높이로 맞춘다(IntrinsicHeight). 날짜 수는 공고 기간이라 많지 않다.
          // 전폭 유지 — 가로 스크롤 뷰는 내용 폭만 잡아 섹션 흰 바탕이 칩 너비에서 끊겼다(C8 기본 배율 회귀)
          SizedBox(
            width: double.infinity,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: s),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (final slot in _allSlots) _buildDateChip(context, slot)],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  double _dateChipWidth(BuildContext context) =>
      // [DU1] 320dp·2.0 에서 '업무 1개'가 두 줄로 꺾여 칩이 넘쳤다 — 폭 기준을 늘린다
      MediaQuery.textScalerOf(context).scale(76).clamp(76.0, 170.0);

  Widget _buildDateChip(BuildContext context, SlotModel slot) {
    final theme = Theme.of(context);
    // [R7-P2-2 후속 P22-D] **보이는 날짜**는 KST 달력일이다.
    //   슬롯의 `date` 는 기기 로컬 표현이라 비-KST 기기에서는 그 필드가
    //   하루 어긋난다 — 그대로 쓰면 "10월 11일 근무"가 "10월 10일"로 보인다.
    //   비교는 슬롯 표현끼리(자기 일관), 표시만 KST 로 바꾼다.
    final date = FormatHelper.toKstDate(slot.date);
    final isSelected = _selectedSlotDate != null &&
        FormatHelper.toKstDate(_selectedSlotDate!) == date;

    final weekDays = ['월', '화', '수', '목', '금', '토', '일'];
    final dayLabel = weekDays[date.weekday - 1];

    // 가능한 업무 수
    final availableCount = slot.workDetails
        .where((wd) => !wd.isTimeExpired)
        .length;
    final isClosed = slot.isEffectivelyClosed || availableCount == 0;
    // [CP05] 정밀 §4 — 주말은 다른 날과 같은 보조 글자색(빨강 0), 선택만 brand. 마감 칸은 흐린 중립.
    final weekdayColor = isClosed ? AppColors.grey400 : AppColors.textSecondary;

    // 선택은 **슬롯의 표현**으로 저장한다 — 나머지 비교가 그 기준이다.
    // [CP05] 의미 node 하나(날짜·요일·업무 수 원문, 선택·사용 가능 상태)에 물리 receiver 와 같은 콜백을 단다.
    void view() => setState(() => _selectedSlotDate = slot.date);
    final countLabel = isClosed ? '마감' : '업무 ${slot.workDetails.length}개';
    return Semantics(
      container: true,
      button: true,
      selected: isSelected,
      enabled: !isClosed,
      label: '${date.month}월 ${date.day}일 $dayLabel요일, $countLabel',
      excludeSemantics: true,
      onTap: isClosed ? null : view,
      child: GestureDetector(
      onTap: isClosed ? null : view,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: _dateChipWidth(context),
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? theme.primaryColor
              : isClosed
                  ? AppColors.grey100
                  : AppColors.textOnDark,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isSelected
                ? theme.primaryColor
                : isClosed
                    ? AppColors.grey200
                    : AppColors.grey300,
            width: 1,
          ),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: theme.primaryColor.withValues(alpha: 0.25),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  )
                ]
              : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              dayLabel,
              style: ResponsiveHelper.tinyStyle(context).copyWith(
                // [DU1-F2] 선택 칩 글자 — 흰 85%(4.50)·80%(4.18) → 불투명 흰(5.58)
                color: isSelected ? AppColors.textOnDark : weekdayColor,
                fontWeight: FontWeight.w500,
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 2)),
            Text(
              '${date.month}/${date.day}',
              style: ResponsiveHelper.bodyStyle(context).copyWith(
                fontWeight: FontWeight.bold,
                color: isSelected
                    ? AppColors.textOnDark
                    : isClosed
                        ? AppColors.grey400
                        : AppColors.textPrimary,
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 3)),
            Text(
              // [DU1-R2d] 표시 수 = 그날 전체 업무 수(헤더와 같은 범위). 마감 판정(isClosed)은 마감 전 수(availableCount) 그대로
              isClosed ? '마감' : '업무 ${slot.workDetails.length}\u2060개', // 숫자·단위를 떼지 않는다
              style: ResponsiveHelper.tinyStyle(context).copyWith(
                color: isSelected
                    ? AppColors.textOnDark
                    : isClosed
                        ? AppColors.grey400
                        : theme.primaryColor,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
