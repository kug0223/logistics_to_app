part of 'job_posting_screen.dart';

// 공고 상세 — 근태 기준 고지 · 준비사항 · 시설 · 교통
extension _JobPostingInfo on _JobPostingScreenState {
  // ── 5. 준비사항 (칩 형태) ─────────────────────

  /// 근태·급여 처리 기준 고지.
  ///
  ///   근로자 화면에 숫자 7개를 모두 펼치지 않는다 — 한 줄로 **존재와 영향**을
  ///   말하고, 실제 숫자는 상세에서 본다.
  ///
  ///   여기 표시하는 값은 이 사업장의 **현재 기준**이다. 지원하면 그 시점의
  ///   기준이 지원서에 고정되고(서버가 `attendancePolicySnapshot` 으로 적는다),
  ///   사업장이 그 뒤에 기준을 바꿔도 이미 한 지원에는 소급되지 않는다.
  ///   읽기를 새로 하지 않는다 — 이미 불러온 사업장 문서를 쓴다.
  Widget _buildAttendancePolicyDisclosure(BuildContext context) {
    // [ATTENDANCE-RULE-GUIDE.29-A1] 핵심 기준을 처음부터 보인다(예전에는 한 줄 + '상세 기준' 시트 안에만
    //   숫자가 있었다). 사례는 '시간 예시 보기' 로 편다.
    //   값의 출처: 내 지원(초대·지원·확정)에서 들어오면 **그 지원서에 고정된 기준(snapshot)**과 그 근무 시각,
    //   일자리 찾기에서 들어오면 이 사업장의 **현재 기준**과 지금 보이는 근무 정의의 첫 근무 시각.
    //   기기 대조: 사업장 기준을 바꾼 뒤 초대 상세가 현재 기준(10분)을 보여 수락 확인창(snapshot 5분)과 달랐다.
    //   snapshot 이 없는 지원서면 현재 기준으로 채우지 않는다(기록 없음 안내). 새 조회 없음.
    final mine = widget.myApplication;
    final rules = mine != null ? mine.attendancePolicySnapshot : _business!.attendanceRules;
    final s = _gutter(context);
    final wd = _currentWorkDetails.firstOrNull;
    final start = mine?.startTime ?? wd?.startTime;
    final end = mine?.endTime ?? wd?.endTime;
    // [CP05] 정밀 §8 — 섹션 제목 20/700(장식 아이콘 없음), 기준 고지 문장은 정책 고지 원문 그대로(문구 변경 제외)이고
    //   글자만 메타 14(중요 조건을 13 이하로 줄이지 않는다).
    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(s, ConceptSpace.sectionGap, s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(kAttendanceRuleGuideTitle),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          if (rules != null) ...[
            AttendanceRuleGuideView(
              guide: attendanceRuleGuide(rules, startHHmm: start, endHHmm: end),
              collapsibleExamples: true,
              workTimeLabel: mine != null ? '근무시간' : '예시 기준 근무',
            ),
            const SizedBox(height: 8),
            Text(kAttendancePolicyEffectNote,
                style: ConceptText.meta().copyWith(color: AppColors.grey700)),
            const SizedBox(height: 4),
            Text(
              mine != null
                  ? kAttendancePolicyFrozenNote
                  : '지원하면 이 기준이 지원 시점 조건으로 고정됩니다. '
                      '사업장이 이후에 기준을 바꿔도 이미 한 지원에는 적용되지 않습니다.',
              style: ConceptText.meta(),
            ),
          ] else
            Text(
                mine != null
                    ? kAttendancePolicyUnknownNote
                    : '출퇴근 시각은 사업장의 처리 기준에 따라 계산됩니다.',
                style: ConceptText.meta().copyWith(color: AppColors.grey700)),
        ],
      ),
    );
  }

  Widget _buildPrecautionsSection(BuildContext context) {
    final s = _gutter(context);
    final raw = _business!.precautions!;

    // 줄바꿈 기준으로 split → 칩 목록
    final items = raw
        .split(RegExp(r'[\n]'))
        .map((e) => e.trim().replaceAll(RegExp(r'^[·•\-\*]\s*'), ''))
        .where((e) => e.isNotEmpty)
        .toList();

    // [CP05] 정밀 §8 상세 정보행 — 준비사항의 실제 값을 행으로 보인다(아이콘 18 #25325B, 뒤 12, 값 16, 수직 12).
    //   필수 항목(필수/필히/반드시/꼭)은 기존처럼 경고 진한 글자·굵게·느낌표 아이콘으로 구별한다(빨강 아님). 내용 삭제·축약 0.
    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(s, ConceptSpace.sectionGap, s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 헤더
          _sectionTitle('준비사항'),
          const SizedBox(height: 4),

          // 필수 항목(필수/필히/반드시/꼭) warningDark, 일반 항목 본문색
          if (items.length <= 6)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) _infoDivider(context),
                  Builder(builder: (context) {
                    final item = items[i];
                    final isRequired = item.contains('필수') ||
                        item.contains('필히') ||
                        item.contains('반드시') ||
                        item.contains('꼭');
                    return _buildInfoRow(
                      context,
                      icon: isRequired
                          ? Icons.priority_high_rounded
                          : Icons.check_circle_outline,
                      iconColor: isRequired ? AppColors.warningDark : AppColors.conceptNavy,
                      value: item,
                      valueStyle: isRequired
                          ? ConceptText.infoValue().copyWith(
                              color: AppColors.warningDark, fontWeight: FontWeight.w700)
                          : null,
                    );
                  }),
                ],
              ],
            )
          else
            // 항목이 많으면 텍스트로
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                raw,
                style: ConceptText.body(),
              ),
            ),
        ],
      ),
    );
  }

  /// [CP05] 정밀 §8 상세 정보행 사이 구분선 — #F1F3F5, 1 physical px.
  Widget _infoDivider(BuildContext context) {
    final px = 1 / MediaQuery.devicePixelRatioOf(context);
    return Divider(height: px, thickness: px, color: AppColors.conceptDivider);
  }

  /// [CP05] 정밀 §8 상세 정보행 — 아이콘 18(outlined, 기본 #25325B) · 뒤 12 · 라벨 14/400 · 값 16/400 · 수직 padding 12.
  ///   값은 실제 값 그대로(미상값을 '없음'으로 바꾸지 않는다). 이동·복사·전화 같은 행동이 있으면 오른쪽에 receiver 48 하나.
  ///   breakAtSpaces = 값 · 보조 글을 낱말 사이에서만 줄바꿈(TextLayout.keepWords · 읽는 이름 = 원문) — 주소 행만 켠다.
  Widget _buildInfoRow(
    BuildContext context, {
    required IconData icon,
    String? label,
    required String value,
    String? sub,
    Color? iconColor,
    TextStyle? valueStyle,
    Widget? trailing,
    bool breakAtSpaces = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 18, color: iconColor ?? AppColors.conceptNavy),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (label != null) ...[
                  Text(TextLayout.keepWords(label), semanticsLabel: label, style: ConceptText.infoLabel()),
                  const SizedBox(height: 2),
                ],
                Text(breakAtSpaces ? TextLayout.keepWords(value) : value,
                    semanticsLabel: breakAtSpaces ? value : null, style: valueStyle ?? ConceptText.infoValue()),
                if (sub != null) ...[
                  const SizedBox(height: 2),
                  Text(breakAtSpaces ? TextLayout.keepWords(sub) : sub,
                      semanticsLabel: breakAtSpaces ? sub : null, style: ConceptText.meta()),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing,
          ],
        ],
      ),
    );
  }

  // ── 6. 시설 및 환경 ───────────────────────────

  Widget _buildFacilitiesSection(BuildContext context) {
    final hasFacilities = _business!.parkingAvailable ||
        (_business!.mealsProvided?.isNotEmpty == true) ||
        _business!.uniformProvided != null ||
        (_business!.facilities?.isNotEmpty == true);
    if (!hasFacilities) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final s = _gutter(context);

    // 칩 데이터 생성
    final chips = <({IconData icon, String label, bool positive})>[];
    chips.add((
      icon: Icons.local_parking,
      label: _business!.parkingAvailable ? '주차 가능' : '주차 불가',
      positive: _business!.parkingAvailable,
    ));
    if (_business!.mealsProvided?.isNotEmpty == true) {
      chips.add((
        icon: Icons.restaurant,
        label: '${_business!.mealsProvided!.join(', ')} 제공',
        positive: true,
      ));
    }
    if (_business!.uniformProvided != null) {
      chips.add((
        icon: Icons.checkroom,
        label: '유니폼 ${_business!.uniformProvided}',
        positive: _business!.uniformProvided != '없음',
      ));
    }
    if (_business!.facilities?.isNotEmpty == true) {
      chips.add((
        icon: Icons.weekend,
        label: '편의 ${_business!.facilities!.join('/')}',
        positive: true,
      ));
    }
    if (chips.isEmpty) return const SizedBox.shrink();

    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(s, ConceptSpace.sectionGap, s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('시설 및 환경'),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: chips.map((c) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: c.positive
                    ? theme.primaryColor.withValues(alpha: 0.07)
                    : AppColors.grey100,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: c.positive
                      ? theme.primaryColor.withValues(alpha: 0.2)
                      : AppColors.grey200,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(c.icon,
                      size: 14,
                      color: c.positive ? theme.primaryColor : AppColors.grey400),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      c.label,
                      style: ConceptText.meta().copyWith(
                        color: c.positive ? AppColors.grey800 : AppColors.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            )).toList(),
          ),
        ],
      ),
    );
  }

  // ── 7. 찾아오는 길 ────────────────────────────

  Widget _buildTransportSection(BuildContext context) {
    final theme = Theme.of(context);
    final s = _gutter(context);
    // [CP05] 정밀 §8·§9 — 기존 주소·연락처·교통·사진·지도를 그대로 두고 표시만 상세 정보행(라벨 14·값 16·아이콘 18)과
    //   #F1F3F5 구분선으로 바꾼다. 복사·전화·큰 지도 행동과 지도 생성 조건은 그대로다.
    final rows = <Widget>[
      _buildInfoRow(
        context,
        icon: Icons.place_outlined,
        label: '근무 장소',
        value: _business!.address,
        sub: _business!.detailAddress,
        // 주소는 낱말 사이에서만 줄을 바꾼다(B 에서 시 · 구 이름 안 음절 끊김) — 원주소 데이터 · 복사 글 · 지도는 그대로.
        breakAtSpaces: true,
        trailing: IconButton(
          onPressed: () {
            final addr = _business!.detailAddress != null
                ? '${_business!.address} ${_business!.detailAddress}'
                : _business!.address;
            Clipboard.setData(ClipboardData(text: addr));
            ToastHelper.showSuccess('주소가 복사되었습니다');
          },
          icon: Icon(Icons.copy, size: 18, color: theme.primaryColor),
          tooltip: '주소 복사',
        ),
      ),
      if (_business!.phone != null)
        _buildInfoRow(
          context,
          icon: Icons.phone_outlined,
          label: '연락처',
          value: FormatHelper.formatPhone(_business!.phone!),
          trailing: IconButton(
            onPressed: () => _callPhone(_business!.phone!),
            icon: Icon(Icons.call, size: 18, color: theme.primaryColor),
            tooltip: '전화 걸기',
          ),
        ),
      if (_business!.transportDescription != null)
        _buildInfoRow(context,
            icon: Icons.directions_outlined,
            label: '오시는 길',
            value: _business!.transportDescription!)
      else ...[
        if (_business!.nearestStation != null)
          _buildInfoRow(context,
              icon: Icons.subway_outlined,
              label: '가까운 역',
              value: _business!.nearestStation!,
              sub: _business!.walkingMinutes != null
                  ? '도보 ${_business!.walkingMinutes}분' : null),
        if (_business!.busInfo != null)
          _buildInfoRow(context,
              icon: Icons.directions_bus_outlined,
              label: '버스',
              value: _business!.busInfo!),
      ],
    ];
    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(s, ConceptSpace.sectionGap, s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionTitle('찾아오는 길'),
          const SizedBox(height: 4),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) _infoDivider(context),
            rows[i],
          ],
          if (_business!.transportImageUrls != null &&
              _business!.transportImageUrls!.isNotEmpty) ...[
            const SizedBox(height: ConceptSpace.infoGroupGap),
            LayoutBuilder(builder: (ctx2, constraints) {
              final urls = _business!.transportImageUrls!;
              const gap = 8.0;
              // 3장 이상이면 2.4장이 보이도록 너비 계산 → 마지막 이미지가 살짝 잘려 스크롤 가능 암시
              // 1~2장이면 고정 100으로 그냥 표시
              final itemW = urls.length >= 3
                  ? (constraints.maxWidth - gap * 2) / 2.4
                  : 100.0;
              return SizedBox(
                height: itemW,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  itemCount: urls.length,
                  itemBuilder: (ctx, i) => GestureDetector(
                    onTap: () => CommonWidgets.showImagePreview(
                      context, urls, initialIndex: i),
                    child: Container(
                      width: itemW, height: itemW,
                      margin: const EdgeInsets.only(right: gap),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: ImageHelper.buildCachedImage(
                          urls[i],
                          width: itemW, height: itemW,
                          fit: BoxFit.cover, memCacheWidth: 300,
                          fadeInDuration: const Duration(milliseconds: 150),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ],
          if (_business!.latitude != null && _business!.longitude != null) ...[
            const SizedBox(height: ConceptSpace.infoGroupGap),
            RepaintBoundary(
              child: GestureDetector(
                onTap: () => _showFullMap(context),
                child: SizedBox(
                  height: 180,
                  // [.20 PERCEIVED-PERFORMANCE] 지도는 화면 맨 아래다. 진입 즉시 WebView 를
                  //   만들면 첫 생성이 상세 진입을 1~2초 멈췄다 — 스크롤로 다가올 때 만든다.
                  child: DeferUntilOnScreen(
                    placeholder: Container(
                      decoration: BoxDecoration(
                        color: AppColors.grey100,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      alignment: Alignment.center,
                      child: Icon(Icons.map_outlined, color: AppColors.grey400, size: 32),
                    ),
                    child: KakaoMapWidget(
                      latitude: _business!.latitude!,
                      longitude: _business!.longitude!,
                      placeName: _business!.name,
                      showControls: false,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                onPressed: () => _showFullMap(context),
                icon: const Icon(Icons.zoom_out_map, size: 18),
                label: Text('큰 지도 보기',
                    style: ResponsiveHelper.bodyStyle(context)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 이용 제한 안내를 그리는가 — 하단 바가 이용 제한 갈래로 가는 조건과 같다
  ///   (마감 아님 · 내 지원 진입 아님 · 관리자 미리보기와 로그인 전은 안내 글 자체가 없다). 판정식 · 사유 · 안내 문장은 그대로.
  bool get _showApplyBlockNotice =>
      _applyBlockNotice != null && !_isEffectivelyClosed && widget.myApplication == null;
}
