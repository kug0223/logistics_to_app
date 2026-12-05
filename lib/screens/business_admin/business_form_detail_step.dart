part of 'business_form_screen.dart';

// 3단계(상세 정보) — 근태·급여 처리 기준 · 출퇴근 방식 · 시설 · 추가 사진 · 교통편.
extension _BusinessFormDetailStep on _BusinessFormScreenState {
  /// 근태/급여 처리 기준 고지 — 문구 원문(표시 · 낭독 두 곳에서 같은 글을 쓴다).
  static const String _kRuleDisclosure = 'GPS/비콘 체크 시각에 자동 적용됩니다. '
      '이 기준은 근태 판정과 급여 계산에 사용됩니다.\n'
      '기준을 바꾸면 이후의 새 지원·초대부터 적용되고, '
      '이미 확정된 근무는 그 당시 기준으로 계산됩니다.';

  // ============================================================
  // 📍 Step 3: 상세 정보
  // ============================================================

  Widget _buildDetailStep(BuildContext context, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 한 줄 소개
        CommonWidgets.sectionHeader(
          context: context,
          title: '사업장 소개',
          icon: Icons.description_outlined,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),

        TextFormField(
          controller: _oneLineIntroController,
          maxLength: 50,
          style: ResponsiveHelper.bodyStyle(context),
          decoration: InputDecoration(
            labelText: '한 줄 소개',
            hintText: '예: 깔끔하고 체계적인 물류센터',
            prefixIcon: Icon(Icons.format_quote, color: theme.primaryColor),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),

        SizedBox(height: ResponsiveHelper.spacing(context, 16)),

        // 상세 소개
        TextFormField(
          controller: _detailedDescriptionController,
          maxLines: 4,
          maxLength: 500,
          style: ResponsiveHelper.bodyStyle(context),
          decoration: InputDecoration(
            labelText: '상세 소개 (선택)',
            hintText: '사업장에 대한 자세한 설명',
            alignLabelWithHint: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),

        SizedBox(height: ResponsiveHelper.spacing(context, 24)),

        // 시설 및 환경
        CommonWidgets.sectionHeader(
          context: context,
          title: '시설 및 환경',
          icon: Icons.check_circle_outline,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),

        _buildFacilitiesSection(context, theme),

        SizedBox(height: ResponsiveHelper.spacing(context, 24)),

        // 추가 사진
        // 보조 제한문구 '(최대 5장)' 은 한 덩어리 — 그 안 · 낱말 안 음절 사이로 끊기지 않게 한다(표시만 · 읽기 도구는 원문 · 공용 제목 일괄 변경 0).
        Semantics(
          label: '사업장 사진 (최대 5장)',
          excludeSemantics: true,
          child: CommonWidgets.sectionHeader(
            context: context,
            title: '${TextLayout.keepWords('사업장 사진')} ${TextLayout.unit('(최대 5장)')}',
            icon: Icons.photo_library_outlined,
          ),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),

        _buildAdditionalImagesSection(context, theme),

        SizedBox(height: ResponsiveHelper.spacing(context, 24)),

        // 교통편
        CommonWidgets.sectionHeader(
          context: context,
          title: '교통편 안내',
          icon: Icons.directions_transit,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),

        _buildTransportSection(context, theme),

        SizedBox(height: ResponsiveHelper.spacing(context, 24)),

        // 준비사항
        CommonWidgets.sectionHeader(
          context: context,
          title: '준비사항 / 주의사항',
          icon: Icons.warning_amber_outlined,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),

        TextFormField(
          controller: _precautionsController,
          maxLines: 3,
          maxLength: 300,
          style: ResponsiveHelper.bodyStyle(context),
          decoration: InputDecoration(
            labelText: '준비사항 (선택)',
            hintText: '예: 신분증 필수 지참, 편한 복장 권장',
            alignLabelWithHint: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),

        SizedBox(height: ResponsiveHelper.spacing(context, 24)),

        // 출퇴근 설정
        CommonWidgets.sectionHeader(
          context: context,
          title: '출퇴근 방식',
          icon: Icons.location_on_outlined,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        Text(
          '근로자가 출퇴근 체크 시 사용할 방식을 선택하세요.',
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        _buildAttendanceSection(context, theme),

        SizedBox(height: ResponsiveHelper.spacing(context, 24)),

        // 이름이 급여 영향을 숨기고 있었다.
        //   '근태 반올림 규칙' 은 운영 설정처럼 들리지만, 이 숫자들은 인정
        //   근로시간을 바꾸고 그대로 지급액이 된다. 그래서 '급여' 를 이름에
        //   넣는다 — 관리자가 무엇을 정하는지 알고 정해야 한다.
        CommonWidgets.sectionHeader(
          context: context,
          title: '근태 및 급여 처리 기준',
          icon: Icons.tune_outlined,
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        // 관리자가 가장 먼저 묻는 것을 적는다 —
        //   "바꾸면 지난 근무도 다시 계산되나?" 답은 아니다. 지원·초대 시점의
        //   기준이 그 근무에 고정되므로(Application snapshot) 기준을 바꿔도
        //   이미 확정된 근무의 계산은 바뀌지 않는다. 이 사실이 어디에도
        //   적혀 있지 않아, 관리자는 과거 급여가 흔들릴까 두려워 기준을
        //   고치지 못하거나 반대로 소급된다고 오해할 수 있었다.
        // 320·2.0 에서 '자 / 동 적용됩니다' 로 끊겼다 — 문구 그대로, 줄바꿈 문자 유지 · 낱말 단위(원문은 낭독용)
        Text(
          TextLayout.phrases(_kRuleDisclosure),
          semanticsLabel: _kRuleDisclosure,
          style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        _buildAttendanceRulesSection(context, theme),

        SizedBox(height: ResponsiveHelper.spacing(context, 16)),
      ],
    );
  }

  /// 근태 반올림 규칙 섹션
  Widget _buildAttendanceRulesSection(BuildContext context, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 출근 규칙 카드
        Container(
          padding: ResponsiveHelper.cardPadding(context),
          decoration: CommonWidgets.cardDecoration(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.login, size: ResponsiveHelper.iconSize(context, 18), color: AppColors.infoDark),
                  SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                  Text('출근 처리 규칙',
                      style: ResponsiveHelper.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.bold, color: AppColors.infoDark)),
                ],
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              // 경계를 한 칸 틀리게 말하고 있었다.
              //   코드는 `offset < -earlyWindow` — **정확히 N분 일찍**은 아직
              //   조출이 아니고 정시로 처리된다. "N분 이상 일찍" 은 그 한 칸을
              //   반대로 말한다. 근로자 고지 문구("시작 N분 전까지는 정시
              //   처리")와도 같은 말이 되게 맞춘다.
              _buildRuleSlider(context, theme,
                label: '조출 인정 범위',
                description: '정시 N분 전까지는 정시 처리, 넘겨서 도착하면 조출 인정',
                value: _attendanceRules.earlyWindow,
                min: 0, max: 120, divisions: 24, unit: '분',
                onChanged: (v) => _attendanceRules = _attendanceRules.copyWith(earlyWindow: v),
              ),
              // 다른 단위 항목은 모두 **시간** 기준
              //   으로 적혀 있는데 이것만 **시각** 기준이었다("도착 시각을
              //   올림"). 같은 연산이지만 관리자가 읽는 효과가 뒤집혀 보인다 —
              //   47분 일찍 도착하면 조출로 인정되는 시간은 30분으로 줄어든다.
              _buildRuleSlider(context, theme,
                label: '조출 반올림 단위',
                description: '조출 시간을 N분 단위로 내림 처리',
                value: _attendanceRules.earlyArrivalUnit,
                min: 5, max: 60, divisions: 11, unit: '분',
                onChanged: (v) => _attendanceRules = _attendanceRules.copyWith(earlyArrivalUnit: v),
              ),
              _buildRuleSlider(context, theme,
                label: '지각 유예 시간',
                description: '정시 후 N분 이내 도착은 지각 없이 정시 처리',
                value: _attendanceRules.lateGrace,
                min: 0, max: 30, divisions: 30, unit: '분',
                onChanged: (v) => _attendanceRules = _attendanceRules.copyWith(lateGrace: v),
              ),
              _buildRuleSlider(context, theme,
                label: '지각 반올림 단위',
                description: '지각 시간을 N분 단위로 올림 처리',
                value: _attendanceRules.lateUnit,
                min: 5, max: 60, divisions: 11, unit: '분',
                onChanged: (v) => _attendanceRules = _attendanceRules.copyWith(lateUnit: v),
              ),
            ],
          ),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        // 퇴근 규칙 카드
        Container(
          padding: ResponsiveHelper.cardPadding(context),
          decoration: CommonWidgets.cardDecoration(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.logout, size: ResponsiveHelper.iconSize(context, 18), color: AppColors.successDark),
                  SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                  Text('퇴근 처리 규칙',
                      style: ResponsiveHelper.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.bold, color: AppColors.successDark)),
                ],
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              _buildRuleSlider(context, theme,
                label: '정시 퇴근 인정 범위',
                description: '퇴근 예정 후 N분 이내 퇴근도 정시로 처리',
                value: _attendanceRules.lateWindow,
                min: 0, max: 60, divisions: 12, unit: '분',
                onChanged: (v) => _attendanceRules = _attendanceRules.copyWith(lateWindow: v),
              ),
              _buildRuleSlider(context, theme,
                label: '연장 반올림 단위',
                description: '연장 근무 시간을 N분 단위로 내림 처리',
                value: _attendanceRules.overtimeUnit,
                min: 5, max: 30, divisions: 5, unit: '분',
                onChanged: (v) => _attendanceRules = _attendanceRules.copyWith(overtimeUnit: v),
              ),
              // 방향이 반대로 적혀 있었다.
              //   코드는 조퇴 시간을 ceil 한다 — 30분 단위에서 10분 조퇴는
              //   **30분 조퇴**로 인정된다(근로자에게 불리한 방향). "내림"
              //   이라고 읽은 관리자는 10분만 깎인다고 생각하게 된다.
              _buildRuleSlider(context, theme,
                label: '조퇴 반올림 단위',
                description: '조퇴 시간을 N분 단위로 올림 처리',
                value: _attendanceRules.earlyLeaveUnit,
                min: 5, max: 60, divisions: 11, unit: '분',
                onChanged: (v) => _attendanceRules = _attendanceRules.copyWith(earlyLeaveUnit: v),
              ),
            ],
          ),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        // 요약 프리뷰
        Container(
          padding: ResponsiveHelper.cardPadding(context),
          decoration: BoxDecoration(
            color: AppColors.infoBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.info.withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              Icon(Icons.info_outline,
                  size: ResponsiveHelper.iconSize(context, 16), color: AppColors.infoDark),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: Text(
                  _attendanceRules.summary,
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.infoDark),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        _buildPolicyImpactPreview(context),
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        _buildPolicyConfirmationCard(context),
      ],
    );
  }

  /// 이 기준이 **실제로 무엇을 바꾸는가**.
  ///
  ///   예시를 손으로 적지 않는다 — 서버가 쓰는 것과 같은 계산 helper
  ///   (`processCheckin`/`processCheckout`)에 현재 슬라이더 값을 넣어
  ///   결과를 만든다. 문구와 알고리즘이 갈라질 수 없다.
  Widget _buildPolicyImpactPreview(BuildContext context) {
    // 09:00~18:00 을 기준 예시로 쓴다. 날짜는 결과에 영향을 주지 않는다.
    // 줄 생성도 계산 모듈에 있다. 화면 안에
    //   있던 동안에는 한 줄을 손으로 적은 값으로 바꿔도 아무 테스트가
    //   깨지지 않았다(변이 D4).
    final day = DateTime(2026, 1, 1); // clock-ok: 고정 예시 날짜 — 오늘·업무 판정 아님(같은 local 표현 안에서 계산·표시)
    final start = contractStartAt(day, '09:00');
    final end = contractEndAt(day, '09:00', '18:00');
    final lines = attendancePolicyPreviewLines(
      _attendanceRules,
      start: start,
      end: end,
    );

    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: CommonWidgets.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '예시 — 09:00~18:00 근무',
            style: ResponsiveHelper.smallStyle(context)
                .copyWith(fontWeight: FontWeight.bold),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 6)),
          for (final line in lines)
            Padding(
              padding: EdgeInsets.only(
                  bottom: ResponsiveHelper.spacing(context, 3)),
              child: Text(
                line,
                style:
                    ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
              ),
            ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Text(
            '인정 시간이 급여 계산의 기준이 됩니다.',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
          ),
        ],
      ),
    );
  }

  /// 사업장이 이 기준을 **확인했다**는 증거.
  ///
  ///   면책 문구를 쓰지 않는다 — 목적은 정책 확인이고 책임 전가가 아니다.
  ///   세 상태를 구별한다:
  ///     · 이미 확인됨          → 상태만 보여준다
  ///     · 값을 바꿨다          → 저장이 곧 채택이다(체크를 반복하지 않는다)
  ///     · 값을 안 바꿨고 미확인 → 명시적 확인을 요청한다
  Widget _buildPolicyConfirmationCard(BuildContext context) {
    final changed = !_attendanceRules.sameRulesAs(_initialAttendanceRules);
    final confirmed = _policyAlreadyConfirmed && !changed;

    if (confirmed) {
      final at = widget.business?.attendancePolicyConfirmation?.confirmedAt;
      return Container(
        padding: ResponsiveHelper.cardPadding(context),
        decoration: BoxDecoration(
          color: AppColors.successBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.success.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Icon(Icons.verified_outlined,
                size: ResponsiveHelper.iconSize(context, 16),
                color: AppColors.successDark),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              child: Text(
                at != null
                    ? '${FormatHelper.formatDate(at)}에 사업장 기준으로 확인됨'
                    : '사업장 기준으로 확인됨',
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.successDark),
              ),
            ),
          ],
        ),
      );
    }

    if (changed) {
      return Container(
        padding: ResponsiveHelper.cardPadding(context),
        decoration: BoxDecoration(
          color: AppColors.infoBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.info.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Icon(Icons.save_outlined,
                size: ResponsiveHelper.iconSize(context, 16),
                color: AppColors.infoDark),
            SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            Expanded(
              child: Text(
                '저장하면 이 기준을 사업장의 근태·급여 처리 기준으로 '
                '확인한 것으로 기록됩니다.',
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.infoDark),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '공고를 등록하기 전에 이 기준 확인이 필요합니다.',
            style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.warningDark)
                .copyWith(fontWeight: FontWeight.bold),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 6)),
          Text(
            '사업장은 근로계약·취업규칙 및 관련 법령에 맞는 기준을 설정해야 합니다.',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey700),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          InkWell(
            onTap: () => setState(() => _confirmPolicyNow = !_confirmPolicyNow),
            borderRadius: BorderRadius.circular(8),
            child: Row(
              children: [
                Checkbox(
                  value: _confirmPolicyNow,
                  onChanged: (v) =>
                      setState(() => _confirmPolicyNow = v ?? false),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                Expanded(
                  child: Text(
                    '위 기준을 우리 사업장의 근태·급여 처리 기준으로 확인합니다',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.warningDark),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 규칙 슬라이더 행 (근태 반올림 규칙 공용)
  Widget _buildRuleSlider(
    BuildContext context,
    ThemeData theme, {
    required String label,
    required String description,
    required int value,
    required double min,
    required double max,
    required int divisions,
    required String unit,
    required void Function(int) onChanged,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // B(320 · 2.0)에서 값 칩이 오른쪽 폭을 차지해 설명이 5–6줄로 늘었다 — 옆 칸이 모자라면 값 칩을 아래 줄로(이름 → 설명 → 값 → 슬라이더).
          LayoutBuilder(builder: (_, box) {
            final texts = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 이름 · 설명이 음절에서 끊겼다(W '… 조출 인 / 정') — 낱말 사이에서만 줄바꿈(읽기는 원문).
                //   설명 grey500(흰 위 2.68) → textTertiary(5.25 · DU322 GPS 안내와 같다).
                Text(TextLayout.keepWords(label),
                    semanticsLabel: label,
                    style: ResponsiveHelper.smallStyle(context)
                        .copyWith(fontWeight: FontWeight.w600)),
                Text(TextLayout.keepWords(description),
                    semanticsLabel: description,
                    style: ResponsiveHelper.tinyStyle(context,
                        color: AppColors.textTertiary)),
              ],
            );
            final chip = Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 10),
                vertical: ResponsiveHelper.spacing(context, 3),
              ),
              decoration: BoxDecoration(
                color: theme.primaryColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text('$value$unit',
                  style: ResponsiveHelper.smallStyle(context,
                          color: theme.primaryColor)
                      .copyWith(fontWeight: FontWeight.bold)),
            );
            if (TextLayout.fits(context, box.maxWidth, 220)) {
              return Row(children: [
                Expanded(child: texts),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                chip,
              ]);
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [texts, SizedBox(height: ResponsiveHelper.spacing(context, 4)), chip],
            );
          }),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: value.toDouble().clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              activeColor: theme.primaryColor,
              onChanged: (v) => setState(() => onChanged(v.round())),
            ),
          ),
        ],
      ),
    );
  }

  /// 출퇴근 방식 섹션
  Widget _buildAttendanceSection(BuildContext context, ThemeData theme) {
    return Column(
      children: [
        // ── 방식 선택 카드들 ───────────────────────────────────────
        Row(
          children: [
            _attendanceTypeCard(
              context, theme,
              type: 'gps',
              icon: Icons.gps_fixed,
              label: 'GPS',
              desc: '반경 내 위치 확인',
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 10)),
            _attendanceTypeCard(
              context, theme,
              type: 'beacon',
              icon: Icons.bluetooth,
              label: '비콘',
              desc: 'BLE 기기 신호 감지',
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 10)),
            _attendanceTypeCard(
              context, theme,
              type: 'both',
              icon: Icons.tune,
              label: '병행',
              desc: 'GPS + 비콘',
            ),
          ],
        ),

        SizedBox(height: ResponsiveHelper.spacing(context, 16)),

        // ── GPS 반경 설정 ──────────────────────────────────────────
        if (_attendanceType == 'gps' || _attendanceType == 'both') ...[
          Container(
            padding: ResponsiveHelper.cardPadding(context),
            decoration: CommonWidgets.cardDecoration(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.radar,
                        size: ResponsiveHelper.iconSize(context, 18),
                        color: theme.primaryColor),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    // [R7-PREDEVICE-STABILIZATION.1] `Spacer` 는 **남는** 공간을
                    //   나눌 뿐 **모자란** 공간을 만들지 못한다. 배율 2.0 에서
                    //   제목과 값 칩이 가용폭을 넘겨 오른쪽으로 넘쳤다.
                    //   제목에 남은 폭을 주면 긴 제목은 줄바꿈하고, 값 칩은
                    //   Spacer 없이도 오른쪽 끝에 남는다.
                    Expanded(
                      child: Text('GPS 허용 반경',
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.bold)),
                    ),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 10),
                        vertical: ResponsiveHelper.spacing(context, 4),
                      ),
                      decoration: BoxDecoration(
                        color: theme.primaryColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '${_gpsRadius.toInt()}m',
                        style: ResponsiveHelper.bodyStyle(context,
                            color: theme.primaryColor)
                            .copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                // '가능합 / 니다' 해소 · grey500(2.68) → textTertiary(5.25)
                Text(
                  TextLayout.keepWords('사업장 위치에서 이 거리 이내여야 출퇴근 가능합니다.'),
                  semanticsLabel: '사업장 위치에서 이 거리 이내여야 출퇴근 가능합니다.',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary),
                ),
                Slider(
                  value: _gpsRadius,
                  min: 30,
                  max: 500,
                  divisions: 47,
                  activeColor: theme.primaryColor,
                  label: '${_gpsRadius.toInt()}m',
                  onChanged: (v) => setState(() => _gpsRadius = v),
                ),
                // 눈금 힌트
                Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 8)),
                  // [R7-PREDEVICE-STABILIZATION.1] `spaceBetween` 은 남는
                  //   공간을 나눌 뿐 모자란 공간을 만들지 못한다 — 배율 2.0
                  //   에서 세 눈금이 15px 넘쳤다. 세 칸이 폭을 나눠 갖고
                  //   양끝·가운데로 정렬하면 간격 모양은 그대로다.
                  child: Row(
                    children: [
                      // 눈금 grey400(흰 위 1.88) → textTertiary(5.25).
                      Expanded(
                        child: Text('30m',
                            textAlign: TextAlign.start,
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.textTertiary)),
                      ),
                      Expanded(
                        child: Text('100m',
                            textAlign: TextAlign.center,
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.textTertiary)),
                      ),
                      Expanded(
                        child: Text('500m',
                            textAlign: TextAlign.end,
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.textTertiary)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        ],

        // ── 비콘 설정 ──────────────────────────────────────────────
        if (_attendanceType == 'beacon' || _attendanceType == 'both') ...[
          Container(
            padding: ResponsiveHelper.cardPadding(context),
            decoration: CommonWidgets.cardDecoration(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.bluetooth,
                        size: ResponsiveHelper.iconSize(context, 18),
                        color: AppColors.info),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Text('비콘 정보',
                        style: ResponsiveHelper.bodyStyle(context)
                            .copyWith(fontWeight: FontWeight.bold)),
                  ],
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                // grey500(2.68) → textTertiary · 낱말 사이 줄바꿈(읽기는 원문).
                Text(
                  TextLayout.keepWords('사업장에 설치된 iBeacon/Eddystone 기기 정보를 입력하세요.'),
                  semanticsLabel: '사업장에 설치된 iBeacon/Eddystone 기기 정보를 입력하세요.',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary),
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                // UUID
                TextFormField(
                  controller: _beaconUUIDController,
                  style: ResponsiveHelper.bodyStyle(context),
                  decoration: InputDecoration(
                    labelText: 'Beacon UUID *',
                    hintText: 'E2C56DB5-DFFB-48D2-B060-D0F5A71096E0',
                    prefixIcon: Icon(Icons.vpn_key_outlined, color: AppColors.info),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    helperText: '비콘 기기의 UUID를 대문자로 입력하세요.',
                  ),
                  textCapitalization: TextCapitalization.characters,
                  validator: (_attendanceType == 'beacon' || _attendanceType == 'both')
                      ? (v) {
                          if (v == null || v.isEmpty) return 'UUID를 입력해주세요';
                          final uuidRegex = RegExp(
                            r'^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$',
                          );
                          if (!uuidRegex.hasMatch(v.toUpperCase())) {
                            return 'UUID 형식이 올바르지 않습니다\n(예: XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX)';
                          }
                          return null;
                        }
                      : null,
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 12)),

                // Major / Minor (선택)
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _beaconMajorController,
                        style: ResponsiveHelper.bodyStyle(context),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: 'Major (선택)',
                          hintText: '0~65535',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                    Expanded(
                      child: TextFormField(
                        controller: _beaconMinorController,
                        style: ResponsiveHelper.bodyStyle(context),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: 'Minor (선택)',
                          hintText: '0~65535',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                Container(
                  padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
                  decoration: BoxDecoration(
                    color: AppColors.infoBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline,
                          size: ResponsiveHelper.iconSize(context, 16),
                          color: AppColors.infoDark),
                      SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                      Expanded(
                        child: Text(
                          'Major/Minor를 설정하면 해당 비콘만 인식합니다. '
                          '비워두면 UUID만으로 매칭합니다.',
                          style: ResponsiveHelper.tinyStyle(context,
                              color: AppColors.infoDark),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                // 인식 거리 (RSSI 임계값)
                // 제목 + Spacer + 값 칩은 큰 글자(320 · 2.0)에서 가용폭을 넘겼다(Spacer 는 모자란 폭을 만들지 못한다).
                //   GPS 머리와 같이 제목에 남은 폭을 주고, 옆 칸이 값 칩 + 제목 최소 폭보다 좁으면 값 칩을 아래 줄로 내린다.
                LayoutBuilder(builder: (_, box) {
                  final icon = ResponsiveHelper.iconSize(context, 18);
                  final gap = ResponsiveHelper.spacing(context, 8);
                  final title = Text(TextLayout.keepWords('인식 거리'),
                      semanticsLabel: '인식 거리',
                      style: ResponsiveHelper.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.bold));
                  final chip = Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 10),
                      vertical: ResponsiveHelper.spacing(context, 4),
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.info.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      TextLayout.keepWords(BeaconHelper.proximityLabel(_beaconRssiThreshold)),
                      semanticsLabel: BeaconHelper.proximityLabel(_beaconRssiThreshold),
                      style: ResponsiveHelper.smallStyle(context,
                          color: AppColors.infoDark,
                          fontWeight: FontWeight.bold),
                    ),
                  );
                  final head = [
                    Icon(Icons.signal_wifi_4_bar, size: icon, color: AppColors.info),
                    SizedBox(width: gap),
                  ];
                  if (TextLayout.fits(context, box.maxWidth - icon - gap, 210)) {
                    return Row(children: [...head, Expanded(child: title), chip]);
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [...head, Expanded(child: title)]),
                      SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                      chip,
                    ],
                  );
                }),
                Slider(
                  value: _beaconRssiThreshold.toDouble(),
                  min: -90,
                  max: -50,
                  divisions: 8,
                  activeColor: AppColors.info,
                  label: '${_beaconRssiThreshold}dBm',
                  onChanged: (v) =>
                      setState(() => _beaconRssiThreshold = v.toInt()),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 8)),
                  // spaceBetween 세 글은 큰 글자에서 가용폭을 넘겼다 — GPS 눈금처럼 세 칸이 폭을 나눠 갖는다(시작 · 가운데 · 끝).
                  //   칸보다 길면 낱말과 괄호 사이에서만 줄을 바꾼다(keepWords · 화면 읽기는 원문). grey400(1.88) → textTertiary(5.25).
                  // 가운데 눈금(−70 dBm)은 위 값 칩과 같은 기준(BeaconHelper.proximityLabel(−70) = '가까움 (1~3m)')으로 적는다 — 인식 판정 · 근태 정책 변경 0.
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final (label, align) in const [
                        ('멀리(~10m)', TextAlign.start),
                        ('가까움(1~3m)', TextAlign.center),
                        ('가까이(~1m)', TextAlign.end),
                      ])
                        Expanded(
                          child: Text(TextLayout.keepWords(label.replaceFirst('(', ' (')),
                              semanticsLabel: label,
                              textAlign: align,
                              style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary)),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// 출퇴근 방식 선택 카드
  Widget _attendanceTypeCard(
    BuildContext context,
    ThemeData theme, {
    required String type,
    required IconData icon,
    required String label,
    required String desc,
  }) {
    final isSelected = _attendanceType == type;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _attendanceType = type),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 8),
            vertical: ResponsiveHelper.spacing(context, 12),
          ),
          decoration: BoxDecoration(
            color: isSelected
                ? theme.primaryColor.withValues(alpha: 0.08)
                : AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? theme.primaryColor : AppColors.grey300,
              width: isSelected ? 2.0 : 1.0,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: theme.primaryColor.withValues(alpha: 0.12),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    )
                  ]
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: ResponsiveHelper.iconSize(context, 24),
                color: isSelected ? theme.primaryColor : AppColors.grey500,
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 6)),
              Text(
                label,
                style: ResponsiveHelper.smallStyle(context,
                    color: isSelected ? theme.primaryColor : AppColors.grey700,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal),
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 2)),
              Text(
                desc,
                style: ResponsiveHelper.tinyStyle(context,
                    color: isSelected ? theme.primaryColor : AppColors.grey400),
                textAlign: TextAlign.center,
                maxLines: 2,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 시설 및 환경 섹션
  Widget _buildFacilitiesSection(BuildContext context, ThemeData theme) {
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: CommonWidgets.cardDecoration(),
      child: Column(
        children: [
          // 주차
          CheckboxListTile(
            value: _parkingAvailable,
            onChanged: (value) {
              setState(() => _parkingAvailable = value ?? false);
            },
            title: Text('주차 가능', style: ResponsiveHelper.bodyStyle(context)),
            secondary: Icon(Icons.local_parking, color: theme.primaryColor),
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: theme.primaryColor,
          ),

          Divider(height: ResponsiveHelper.spacing(context, 16)),

          // 식사 제공
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.restaurant, color: Theme.of(context).primaryColor),
                  SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                  Text(
                    '식사 제공',
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              Wrap(
                spacing: ResponsiveHelper.spacing(context, 8),
                runSpacing: ResponsiveHelper.spacing(context, 8),
                children: _mealOptions.map((meal) {
                final isSelected = _selectedMeals.contains(meal);
                final theme = Theme.of(context);
                
                return FilterChip(
                  label: Text(meal),
                  selected: isSelected,
                  onSelected: (selected) {
                    setState(() {
                      if (selected) {
                        _selectedMeals.add(meal);
                      } else {
                        _selectedMeals.remove(meal);
                      }
                    });
                  },
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,  // 선택 안 된 것
                  selectedColor: theme.primaryColor,  // 선택된 것
                  checkmarkColor: theme.colorScheme.onPrimary,  // 체크마크 (흰색)
                  labelStyle: ResponsiveHelper.bodyStyle(context).copyWith(
                    color: isSelected 
                        ? theme.colorScheme.onPrimary  // 선택 시 흰색
                        : theme.textTheme.bodyMedium?.color,  // 기본 텍스트 색
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  ),
                  side: BorderSide(
                    color: isSelected 
                        ? theme.primaryColor 
                        : theme.dividerColor,
                    width: isSelected ? 2 : 1,
                  ),
                  elevation: isSelected ? 2 : 0,
                  shadowColor: theme.primaryColor.withValues(alpha: 0.3),
                );
              }).toList(),
              ),
            ],
          ),

          Divider(height: ResponsiveHelper.spacing(context, 16)),

          // 복장
          Row(
            children: [
              Icon(Icons.checkroom, color: Theme.of(context).primaryColor),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
              Text(
                '복장',
                style: ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          AppSelectField<String>(
            value: _uniformProvided,
            hintText: '복장을 선택하세요',
            sheetTitle: '복장 선택',
            items: _uniformOptions,
            labelOf: (v) => v,
            onChanged: (value) => setState(() => _uniformProvided = value),
          ),

          Divider(height: ResponsiveHelper.spacing(context, 16)),

          // 편의시설
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.star_outline, color: Theme.of(context).primaryColor),
                  SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                  Text(
                    '편의시설',
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              Wrap(
                spacing: ResponsiveHelper.spacing(context, 8),
                runSpacing: ResponsiveHelper.spacing(context, 8),
                children: _facilityOptions.map((facility) {
                  final isSelected = _selectedFacilities.contains(facility);
                  final theme = Theme.of(context);
                  
                  return FilterChip(
                    label: Text(facility),
                    selected: isSelected,
                    onSelected: (selected) {
                      setState(() {
                        if (selected) {
                          _selectedFacilities.add(facility);
                        } else {
                          _selectedFacilities.remove(facility);
                        }
                      });
                    },
                      backgroundColor: theme.colorScheme.surfaceContainerHighest,  // 선택 안 된 것
                    selectedColor: theme.primaryColor,  // 선택된 것
                    checkmarkColor: theme.colorScheme.onPrimary,  // 체크마크 (흰색)
                    labelStyle: ResponsiveHelper.bodyStyle(context).copyWith(
                      color: isSelected 
                          ? theme.colorScheme.onPrimary  // 선택 시 흰색
                          : theme.textTheme.bodyMedium?.color,  // 기본 텍스트 색
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                    side: BorderSide(
                      color: isSelected 
                          ? theme.primaryColor 
                          : theme.dividerColor,
                      width: isSelected ? 2 : 1,
                    ),
                    elevation: isSelected ? 2 : 0,
                    shadowColor: theme.primaryColor.withValues(alpha: 0.3),
                  );
                }).toList(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 추가 사진 섹션
  Widget _buildAdditionalImagesSection(BuildContext context, ThemeData theme) {
    final totalImages = _additionalImages.length + _additionalImageUrls.length;

    // [R7-PREDEVICE-STABILIZATION.1] 고정 높이 봉투를 없앴다.
    //
    //   `SizedBox(height: 100)` + 수평 `ListView` 였다. '사진 추가' 타일의
    //   아이콘·캡션은 접근성 배율과 함께 커지는데 봉투는 100 에 고정이어서
    //   배율 2.0 에서 바닥으로 70px 넘쳤다. 이제 **내용이 높이를 정한다** —
    //   썸네일은 자기 정사각(100)을 갖고, 추가 타일은 하한 100 에서 늘어난다.
    //
    //   `ListView.builder` 는 높이가 묶여 있어야 하므로 수평
    //   `SingleChildScrollView` + `Row` 로 바꿨다. 최대 6칸이라 lazy 빌드가
    //   필요하지 않다. 제거 콜백이 쓰는 인덱스는 각 리스트 안의 위치
    //   그대로여서 의미가 바뀌지 않는다.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var index = 0; index < _additionalImageUrls.length; index++)
            _buildImageThumbnail(
              context,
              networkUrl: _additionalImageUrls[index],
              onRemove: () {
                setState(() {
                  _imagesToDelete.add(_additionalImageUrls[index]);
                  _additionalImageUrls.removeAt(index);
                });
              },
            ),
          for (var fileIndex = 0;
              fileIndex < _additionalImages.length;
              fileIndex++)
            _buildImageThumbnail(
              context,
              file: _additionalImages[fileIndex],
              onRemove: () {
                // TMP-01: 선택 취소된 임시 압축 파일 즉시 정리 (fire-and-forget)
                _additionalImages[fileIndex].delete().ignore();
                setState(() => _additionalImages.removeAt(fileIndex));
              },
            ),
          if (totalImages < 5) _buildAddImageButton(context),
        ],
      ),
    );
  }

  Widget _buildImageThumbnail(
    BuildContext context, {
    File? file,
    String? networkUrl,
    required VoidCallback onRemove,
  }) {
    return Container(
      width: 100,
      // [R7-PREDEVICE-STABILIZATION.1] 예전에는 높이가 없었고 바깥
      //   `SizedBox(height: 100)` 에 의존했다. 그 봉투를 없애면서(배율에서
      //   넘쳤다) 썸네일이 자기 크기를 직접 갖는다. 사진에는 글자가 없으므로
      //   접근성 배율과 함께 커질 이유가 없다 — 정사각을 유지한다.
      height: 100,
      margin: EdgeInsets.only(right: ResponsiveHelper.spacing(context, 12)),
      child: Stack(
        children: [
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              image: DecorationImage(
                image: file != null
                    ? (kIsWeb ? NetworkImage(file.path) as ImageProvider : FileImage(file))
                    : CachedNetworkImageProvider(networkUrl!),
                fit: BoxFit.cover,
              ),
            ),
          ),
          Positioned(
            top: 4,
            right: 4,
            child: GestureDetector(
              onTap: onRemove,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: const BoxDecoration(
                  color: AppColors.error,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.close, size: 16, color: AppColors.textOnDark),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAddImageButton(BuildContext context) {
    return GestureDetector(
      onTap: () => _pickAdditionalImages(),
      child: Container(
        width: 100,
        // [R7-PREDEVICE-STABILIZATION.1] 아이콘 + 캡션 2줄이 배율 2.0 에서
        //   170px 가 되어 고정 100 봉투 바닥으로 70px 넘쳤다. 100 은 하한이고
        //   내용이 더 필요하면 세로로 늘어난다.
        constraints: const BoxConstraints(minHeight: 100),
        decoration: BoxDecoration(
          color: AppColors.grey200,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.grey400),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add_photo_alternate,
              size: ResponsiveHelper.iconSize(context, 28),
              color: AppColors.grey600,
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            // grey200 면 위 '사진 추가' grey600(3.97) → textSecondary(5.11) · '(복수선택)' grey500 → textTertiary(4.52).
            Text(
              '사진 추가',
              style: ResponsiveHelper.tinyStyle(context).copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            Text(
              '(복수선택)',
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
            ),
          ],
        ),
      ),
    );
  }

  /// 교통편 섹션
  Widget _buildTransportSection(BuildContext context, ThemeData theme) {
    final totalImages = _transportImages.length + _transportImageUrls.length;

    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: CommonWidgets.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 사진 (최대 5장)
          // [R7-PREDEVICE-STABILIZATION.1] 추가사진 섹션과 같은 고정 높이
          //   봉투였다 — 같은 방식으로 내용이 높이를 정하게 바꾼다.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var index = 0;
                    index < _transportImageUrls.length;
                    index++)
                  _buildImageThumbnail(
                    context,
                    networkUrl: _transportImageUrls[index],
                    onRemove: () {
                      setState(() {
                        _imagesToDelete.add(_transportImageUrls[index]);
                        _transportImageUrls.removeAt(index);
                      });
                    },
                  ),
                for (var fileIndex = 0;
                    fileIndex < _transportImages.length;
                    fileIndex++)
                  _buildImageThumbnail(
                    context,
                    file: _transportImages[fileIndex],
                    onRemove: () {
                      _transportImages[fileIndex].delete().ignore();
                      setState(() => _transportImages.removeAt(fileIndex));
                    },
                  ),
                if (totalImages < 5) GestureDetector(
                  onTap: _pickTransportImages,
                  child: Container(
                    width: 100,
                    // [R7-PREDEVICE-STABILIZATION.1] 추가사진 타일과 같은
                    //   고정 높이 넘침 — 같은 방식으로 하한만 둔다.
                    constraints: const BoxConstraints(minHeight: 100),
                    decoration: BoxDecoration(
                      color: AppColors.grey200,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.grey400),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.add_photo_alternate,
                          size: ResponsiveHelper.iconSize(context, 28),
                          color: AppColors.grey600,
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                        // 사업장 사진 타일과 같다(textSecondary · textTertiary).
                        Text(
                          '사진 추가',
                          style: ResponsiveHelper.tinyStyle(context).copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        Text(
                          '(복수선택)',
                          style: ResponsiveHelper.tinyStyle(context, color: AppColors.textTertiary),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          // 상세설명 (선택)
          TextFormField(
            controller: _transportDescriptionController,
            maxLines: 3,
            maxLength: 300,
            style: ResponsiveHelper.bodyStyle(context),
            decoration: InputDecoration(
              labelText: '상세설명 (선택)',
              hintText: '예: 1번 출구에서 나와 직진 후 편의점 옆 골목으로 진입',
              alignLabelWithHint: true,
              prefixIcon: Icon(Icons.directions, color: theme.primaryColor),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickTransportImages() async {
    final totalImages = _transportImages.length + _transportImageUrls.length;

    if (totalImages >= 5) {
      ToastHelper.showError('최대 5장까지 추가할 수 있습니다');
      return;
    }

    final images = await ImageHelper.pickAndCompressMultipleImages(
      context,
      maxImages: 5,
      currentCount: totalImages,
      type: ImageType.general,
    );

    if (!mounted || images.isEmpty) return;
    setState(() => _transportImages.addAll(images));
  }
}
