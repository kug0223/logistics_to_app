part of 'user_to_card.dart';

// 공고 카드 — 컴팩트 카드(탐색 전용)
extension _UserTOCardCompact on _UserTOCardState {
  // ── 컴팩트 카드 (탐색 전용, compact=true) ─────────────────────────────

  Widget _buildCompactCard(BuildContext context) {
    final to = widget.to;
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);

    // 위치·사업장명
    final loc = _location.isNotEmpty ? _location : '위치 미정';
    final biz = to.businessName;
    final locationBiz = biz.isNotEmpty ? '$loc · $biz' : loc;

    // compact 모드 전용 — 모집현황·급여(제목·유형·날짜 줄은 _compactTitleRows)
    final recruitText = _compactRecruitText;

    // 사업장·위치 14/1.45 textSecondary · 상대 게시시각 메타 14 textSecondary(역할 스타일 재사용 · 폭 축소 0).
    final meta = AppTextStyles.roleSupport();

    // ── 위치·사업장명 줄(전폭 · 말줄임 0 · 구분점/낱말에서 줄바꿈) ──
    final pinSize = ResponsiveHelper.iconSize(context, 14);
    final pinTop = ((scaler.scale(14) * 1.45 - pinSize) / 2).clamp(0.0, 40.0);
    final locationRow = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsets.only(top: pinTop),
        child: Icon(Icons.location_on, size: pinSize, color: theme.primaryColor),
      ),
      SizedBox(width: ResponsiveHelper.spacing(context, 3)),
      Expanded(
        child: Text(TextLayout.phrases(locationBiz), semanticsLabel: locationBiz, style: meta),
      ),
    ]);

    // ── 상태행 — [D316 §4.2] 위치 줄 바로 아래 왼쪽: 지원완료(개인 지원관계) · 마감임박(기존 판정) · 게시시각.
    //   항상 위치 줄과 다른 행이라 긴 위치와 같은 줄에서 경쟁하지 않는다. 없음이면 빈칸 예약 0(배지만 빠진다).
    final statusChunks = <Widget>[
      if (_hasApplied) _compactStatusPill(context, StatusPresentations.applied.short, StatusPresentations.applied.bg, StatusPresentations.applied.fg), // [12-07 U5]
      if (_isUrgent) _compactStatusPill(context, DeadlineText.imminentLabel, AppColors.warningDark, AppColors.textOnDark),
      Text(_timeAgo, style: meta),
    ];
    final statusRow = Wrap(
      spacing: ResponsiveHelper.spacing(context, 6),
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: statusChunks,
    );
    // 상태행 조각 중 가장 넓은 것(옆 영역에 들어가는지 판정 · 실제 글자 배율).
    double widestStatus() {
      var w = _oneLine(context, _timeAgo, meta);
      for (final label in [if (_hasApplied) StatusPresentations.applied.short, if (_isUrgent) DeadlineText.imminentLabel]) {
        final pw = _oneLine(context, label, AppTextStyles.roleBadge(color: AppColors.textPrimary)) + 16;
        if (pw > w) w = pw;
      }
      return w;
    }

    const heartBox = 48.0;
    final heart = _buildFavoriteButton(context, receiver: heartBox);
    final headerGap = ResponsiveHelper.spacing(context, 6);

    // ── 머리(왼쪽 사진형 · 사진 없음): [위치 줄 / 상태행] + 찜(상단 오른쪽 · 48×48) ──
    final header = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          locationRow,
          const SizedBox(height: 4),
          statusRow,
        ]),
      ),
      SizedBox(width: ResponsiveHelper.spacing(context, 4)),
      heart,
    ]);

    Widget titleBlock(JobCardImageMode? mode) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: _compactTitleRows(context, mode),
        );

    return Card(
      // 카드 사이 8–12dp(이전 7·s).
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      color: AppColors.surface,
      elevation: 0,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.borderLight, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _goToDetailCompact,
        child: Padding(
          padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 사업장 대표사진 정사각 한 장(서버 썸네일 · 없음/실패 = 선명한 업무 아이콘).
              //   배치 = JobCardImageLayout.plan(카드 · 스켈레톤 공용): 72·s 왼쪽 → 56·s 왼쪽 → 72·s 상단형.
              //   고정 정사각이라 사진 도착 전후 배치 같음 · 사진 위 글자/배지 overlay 0.
              if (widget.showBusinessImage)
                LayoutBuilder(builder: (context, c) {
                  final plan = JobCardImageLayout.plan(context, c.maxWidth);
                  final gap = JobCardImageLayout.gap(context);
                  final image = CompactJobImage(
                    imageUrl: to.businessImageThumbnailUrl,
                    workTypeIcon: to.workDetails.firstOrNull?.workTypeIcon,
                    size: plan.size,
                  );
                  if (!plan.isTop) {
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      header,
                      SizedBox(height: headerGap),
                      Row(
                        key: const ValueKey('compact-card-image-left'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          image,
                          SizedBox(width: gap),
                          Expanded(child: titleBlock(plan.mode)),
                        ],
                      ),
                    ]);
                  }
                  // 상단형 — 위치 줄 전폭 → [사진 | 상태행 · 찜] → 제목부터 전폭. 상태행이 옆에 못 들면 사진 아래로.
                  final side = c.maxWidth - plan.size - gap - heartBox - ResponsiveHelper.spacing(context, 4);
                  final statusBeside = side >= widestStatus();
                  return Column(
                    key: const ValueKey('compact-card-image-top'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      locationRow,
                      SizedBox(height: headerGap),
                      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        image,
                        SizedBox(width: gap),
                        Expanded(child: statusBeside ? statusRow : const SizedBox.shrink()),
                        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                        heart,
                      ]),
                      if (!statusBeside) ...[
                        SizedBox(height: headerGap),
                        statusRow,
                      ],
                      SizedBox(height: headerGap),
                      titleBlock(plan.mode),
                    ],
                  );
                })
              else ...[
                header,
                SizedBox(height: headerGap),
                titleBlock(null),
              ],

              SizedBox(height: ResponsiveHelper.spacing(context, 10)),
              Container(height: 1, color: AppColors.grey100),
              SizedBox(height: ResponsiveHelper.spacing(context, 10)),

              // ── 급여 · 모집현황 ──
              // 기존 구분선 뒤 전폭 · 금액(18/1.3/700 brand) → 예상·세전 → 모집 상태 순서 · 모자라면 조각째 다음 줄.
              //   금액·조건을 오른쪽 모집 문구 때문에 압축하지 않는다(말줄임 0 · 쉼표 뒤에서만 줄바꿈).
              Wrap(
                spacing: ResponsiveHelper.spacing(context, 8),
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text.rich(
                    TextSpan(children: [
                      // [D316] 낱말(`하루 예상` · `48,000원`) 사이에서 줄을 바꾼다. 짧은 금액 낱말(10자 이하)은 한 덩어리로
                      //   묶어 `48,` / `000원` 으로 갈리지 않게 하고, 긴 범위 금액만 기존대로 쉼표 뒤 줄바꿈을 허용한다.
                      TextSpan(
                          text: _compactWageAmount
                              .split(' ')
                              .map((w) => w.characters.length <= 10 ? TextLayout.unit(w) : TextLayout.amount(w))
                              .join(' ')),
                      // [F293-WAGE-01] 하루 예상 금액이면 카드의 짧은 말(예상·세전).
                      if (_expected.complete)
                        TextSpan(
                          text: '  ${TextLayout.unit(ExpectedWageText.shortNote)}', // [D316] '예상·세전' 한 덩어리
                          style: AppTextStyles.roleSupport(),
                        ),
                    ]),
                    semanticsLabel: _expected.complete
                        ? '$_compactWageAmount ${ExpectedWageText.shortNote}'
                        : _compactWageAmount,
                    // [DU577b] 공고 목록 카드 급여 금액 = brand — 금액 계산 · 단위 · 줄바꿈 그대로.
                    style: AppTextStyles.roleListValue().copyWith(color: AppColors.brand),
                  ),
                  if (recruitText != null && recruitText != '모집 마감')
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.people_outline,
                          size: ResponsiveHelper.iconSize(context, 14), color: AppColors.textSecondary),
                      SizedBox(width: ResponsiveHelper.spacing(context, 2)),
                      Flexible(child: Text(TextLayout.keepWords(recruitText), semanticsLabel: recruitText, style: meta)),
                    ]),
                ],
              ),
              // [D316 §4.2] 모집 마감 = 정원/모집축 — 급여 아래 독립 줄 왼쪽 · 중립 grey100/textSecondary · 14/700.
              //   전체 카드 흐림 0 · 지원완료와 동시 표시 가능 · 상세 탭·찜 그대로.
              if (recruitText == '모집 마감') ...[
                SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                _compactStatusPill(context, '모집 마감', AppColors.grey100, AppColors.textSecondary,
                    key: const ValueKey('compact-card-recruit-closed')),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// [D316 §4.2] compact 카드 상태 배지 — 14/700 · 반경 8 · 좌우 8/상하 4(지원완료 · 마감임박 · 모집 마감 공용 모양).
  Widget _compactStatusPill(BuildContext context, String label, Color bg, Color fg, {Key? key}) => Container(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
        child: Text(label, style: AppTextStyles.roleBadge(color: fg)),
      );

  /// 실제 글자 배율·글꼴로 잰 한 줄 폭.
  double _oneLine(BuildContext context, String text, TextStyle style) {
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

  /// compact 날짜·시간 한 덩어리 — 아이콘 + 글(덩어리 안 줄바꿈 0 · 범위는 `~` 뒤에서만).
  Widget _compactChunk(BuildContext context, IconData? icon, String text, TextStyle style) {
    final parts = text.split(' ~ ');
    final shown = parts.length == 2 ? TextLayout.range(parts[0], parts[1]) : TextLayout.unit(text);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[
        ExcludeSemantics(
            child: Icon(icon, size: ResponsiveHelper.iconSize(context, 14), color: AppColors.textSecondary)),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
      ],
      Flexible(child: Text(shown, semanticsLabel: text, style: style)),
    ]);
  }

  /// compact 카드의 제목 · 근무유형·급여유형/단가 · 날짜/시간 줄.
  ///   [mode] = 사진 칸 배치(null = 사진 없음). 제목은 표준(왼쪽 사진형 · 글자 배율 1.0)에서만 최대 2줄,
  ///   큰 글자 · 상단형에서는 줄 수 제한 0. 날짜·시간·임금 조건은 말줄임 0(덩어리째 다음 줄).
  List<Widget> _compactTitleRows(BuildContext context, JobCardImageMode? mode) {
    final to = widget.to;
    final typeStr = to.isLongTerm ? '장기' : '단기';
    final compactTime = _compactTimeText;
    final workSuffix = _compactWorkSuffix;
    final bigText = MediaQuery.textScalerOf(context).scale(16) / 16 > 1.0;
    final limitTitle = mode != JobCardImageMode.top72 && !bigText;
    final body = AppTextStyles.roleBody();
    return [
      // ── 공고 제목 17/1.3/700 ──
      Text(
        to.title,
        style: AppTextStyles.roleCardTitle(),
        maxLines: limitTitle ? 2 : null,
        overflow: limitTitle ? TextOverflow.ellipsis : null,
      ),

      SizedBox(height: ResponsiveHelper.spacing(context, 3)),

      // ── 근무유형 · 급여유형/단가 16/1.5(실제 _wageLabel 단위) ──
      Text(TextLayout.phrases('$typeStr · $_wageLabel'), semanticsLabel: '$typeStr · $_wageLabel', style: body),

      SizedBox(height: ResponsiveHelper.spacing(context, 6)),

      // ── 날짜 · 시간/업무종류 16/1.5 ──
      // flex TO 복수 날짜: "8/12(수) 외 9일" · 시간이 다른 업무: 시간 대신 "업무 N종"(기존 요약 그대로).
      _chunkWrap(context, [
        _compactChunk(context, Icons.calendar_today, _compactDateText, body),
        if (compactTime != null)
          _compactChunk(context, Icons.schedule, compactTime, body)
        else if (workSuffix != null)
          _compactChunk(context, null, workSuffix, body),
      ]),
    ];
  }

  /// 컴팩트 카드 탭 → 공고 상세 화면
  Future<void> _goToDetailCompact() async {
    final result = await NavigationHelper.push<bool>(
      context,
      destination: JobPostingScreen(
        to: widget.to,
        workDetails: widget.to.workDetails,
        // 목록에서 보고 있던 하루를 상세까지 들고 간다.
        slotDate: widget.selectedDate,
      ),
    );
    if (result == true && mounted) widget.onApplySuccess();
  }
}
