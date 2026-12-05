part of 'my_schedule_screen.dart';

// [R4-T2] my_schedule_screen.dart 에서 옮긴 화면 조각(초대 지역 줄 · 가능일 배너·수정 안내 · 범례 · 날짜 헤더·목록 · 정렬 순서).
//   본문은 옮기기만 했다(동작·표시 같음 · 파일 1,500줄 상한). setState 를 부르는 메서드는 본 파일에 남겼다.
extension _MyScheduleSections on _MyScheduleScreenState {
  /// [SYSTEM-INTEGRATION-R2.3] 초대 받을 지역 진입점.
  ///
  ///   상태를 그대로 말한다:
  ///     UNSET   설정하지 않음  — 안내 (§28 — 여기서만, 반복 압박 없음)
  ///     OFF     받지 않음
  ///     ON      선택한 지역 요약
  ///     UNKNOWN 확인하지 못함  — OFF로 표시하지 않는다
  Widget _buildInviteRegionRow() {
    final pref = _invitePref;
    final (label, color) = switch (pref?.state) {
      // [DU311 C8→Q3] 상태 값은 읽혀야 한다 — grey500(흰 바탕 약 2.68:1) 대신 textSecondary.
      null => ('불러오는 중…', AppColors.textSecondary),
      InvitePreferenceState.unknown => ('확인하지 못함', AppColors.textSecondary),
      InvitePreferenceState.unset => ('설정하기', AppColors.infoDark),
      InvitePreferenceState.off => ('받지 않음', AppColors.grey600),
      InvitePreferenceState.on => (
          pref!.regions.length <= 2
              ? pref.regions.map((r) => r.city).join(' · ')
              : '${pref.regions.first.city} 외 ${pref.regions.length - 1}곳',
          AppColors.infoDark,
        ),
    };

    // [DU311 A5] 행 전체가 누름 영역(최소 48). 물결이 보이도록 행 자체를 Material(흰 바탕 + 둥근 테두리)로 둔다 —
    //   Ink 는 Scaffold 의 ink 층(흰 구역 Container 아래)에 그려져 가려지므로 쓰지 않는다.
    //   상태 값은 최대 45% 폭에서 줄바꿈해 큰 글자·긴 지역명에서도 넘치지 않는다. 바깥 여백은 누름 영역 밖이다.
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      child: Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: const BorderSide(color: AppColors.borderLight),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const InviteRegionSettingsScreen()),
            );
            if (mounted) _loadInvitePref();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 12),
                vertical: ResponsiveHelper.spacing(context, 10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.place_outlined, size: 16, color: AppColors.grey600),
                  SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                  // [DU311 r7 자체검토] 2.0/320 에서 라벨 `초대 받 / 을 지역`·값 `강남구 · 송 / 파구` 처럼 낱말 가운데서 끊겼다 —
                  //   라벨은 낱말 사이에서만(keepWords), 값은 ` · ` 구분점에서만(phrases) 줄을 바꾼다. 의미 이름은 원문.
                  Expanded(
                    child: Text(
                      TextLayout.keepWords('초대 받을 지역'),
                      semanticsLabel: '초대 받을 지역',
                      style: ResponsiveHelper.smallStyle(context)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
                    child: Text(
                      TextLayout.phrases(label),
                      semanticsLabel: label,
                      textAlign: TextAlign.end,
                      style: ResponsiveHelper.smallStyle(context, color: color)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 16, color: AppColors.grey400),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 근무 가능일 배너 — 평상시에 가능일 현황 표시
  ///
  /// count == 0 : 가능일 미등록 → 근무 제안 안내 타일 표시
  /// count > 0  : 등록된 일 수 표시 + 근무 제안 설명 부제목
  Widget _buildAvailabilityBanner() {
    // [E1-AVAIL] 읽기 전·읽기 실패를 0 일로 말하지 않는다.
    //   아래 등록 유도 타일은 **등록이 없다는 사실을 확인했을 때만** 쓴다.
    if (_availLoad == _AvailLoad.loading) {
      return _availabilityNotice(
        '근무 가능일을 확인하고 있어요',
        icon: Icons.hourglass_empty_rounded,
      );
    }
    if (_availLoad == _AvailLoad.failed) {
      return _availabilityNotice(
        '등록한 근무 가능일을 불러오지 못했어요',
        icon: Icons.error_outline_rounded,
        isError: true,
        onRetry: _loadAvailability,
      );
    }

    final count = _validAvailabilityDates.length;

    // [R7-P2-3] 가능일만으로는 제안이 오지 않는다.
    //
    //   서버가 초대를 허용하는 조건은 세 가지다(`callableInviteWorker`):
    //     ① 그 날짜가 `dates` 에 있다        ← 이 화면의 가능일
    //     ② `inviteEnabled == true`          ← 아래 '초대 받을 지역'
    //     ③ 사업장 근무지역이 `inviteRegionKeys` 에 있다  ← 같은 곳
    //   ②③ 가 없으면 `callableSetAvailability` 가 `inviteKeys` 를 **빈 배열**로
    //   만들어, 관리자 후보 조회에 아예 잡히지 않는다.
    //
    //   그런데 이 배너는 등록을 마친 사람에게도 "제안을 받을 수 있어요"라고
    //   조건 없이 말했다 — **하지 않은 설정을 한 것처럼 확인해 주는 문구**다.
    //   그래서 나머지 절반의 상태를 함께 본다. 모르면 모른다고 말한다.
    // [R7-P2-3 후속 정정] 앞 단계에서 OFF/UNSET 을 "제안이 오지 않아요"로만
    //   말했는데, 그러면 **저장한 날짜가 아무 일도 안 한다**고 읽힌다.
    //   실제로는 `_dispatchToMatchNotifications` 가 초대 설정과 무관하게
    //   `dates` + 거주 도시로 공고 알림을 보낸다(active consumer, 호출부 4곳).
    //   날짜를 지우면 그 알림까지 잃는다 — 두 효과를 갈라서 말한다.
    final inviteState = _invitePref?.state;
    const kMatchAlert = '등록한 날 내 지역에 새 공고가 열리면 알림을 받아요.';
    final String descText;
    if (count == 0) {
      // 아직 등록 전 — 두 이득을 함께 말한다(약속이 아니라 안내다).
      descText = '가능일을 등록하면 그 날 새 공고 알림을 받고, '
          '\'초대 받을 지역\'까지 설정하면 사업장의 근무 제안도 받을 수 있어요.';
    } else {
      descText = switch (inviteState) {
        InvitePreferenceState.on =>
          '$kMatchAlert 조건이 맞는 사업장이 먼저 제안할 수도 있어요.',
        InvitePreferenceState.unset =>
          '$kMatchAlert 사업장이 먼저 제안하게 하려면 아래 \'초대 받을 지역\'을 설정하세요.',
        InvitePreferenceState.off =>
          '$kMatchAlert 지금은 초대를 받지 않도록 설정돼 있어 사업장의 제안은 오지 않아요.',
        _ => '$kMatchAlert 초대 설정은 확인하지 못했어요.',
      };
    }

    if (count == 0) {
      // 미등록 상태 — 등록 유도 타일
      return Container(
        margin: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 12),
          vertical: ResponsiveHelper.spacing(context, 6),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 12),
          vertical: ResponsiveHelper.spacing(context, 8),
        ),
        decoration: BoxDecoration(
          color: AppColors.grey100,
          borderRadius: BorderRadius.circular(8),
        ),
        // [SCALE-BALANCE.34] 큰 글자에서 안내가 5줄이 되면 아이콘·'등록'이 세로 가운데에 떴다 — 첫 줄에 맞춘다.
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(top: ((MediaQuery.textScalerOf(context).scale(13) * 1.4 - 16) / 2).clamp(0.0, 30.0)),
              child: const Icon(Icons.info_outline, size: 16, color: AppColors.textSecondary),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Expanded(
              // [DU311 B5] '근무 제/안도' 처럼 낱말 가운데서 끊기지 않게 낱말 단위로 줄바꿈. 읽기는 원문.
              child: Text(
                TextLayout.keepWords(descText),
                semanticsLabel: descText,
                style: ResponsiveHelper.smallStyle(
                    context, color: AppColors.textPrimary),
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            // [DU311 A3] 보이는 '등록' 은 그대로, 누름 영역만 최소 48×48 + 버튼 의미(글자는 첫 줄 위·오른쪽 끝 그대로).
            _tapReceiver(
              alignment: Alignment.topRight,
              onTap: _enterEditMode,
              child: Text(
                '등록',
                style: ResponsiveHelper.smallStyle(
                  context,
                  color: AppColors.brand,
                ).copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }

    // 등록 상태 — 현황 + 부제목
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.event_available_outlined,
              size: 16, color: AppColors.textSecondary),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  // [E1-AVAIL] 다시 읽는 중이면 지금 숫자가 방금 확인한
                  //   값이라고 말하지 않는다(stale ≠ 최신).
                  _availRefreshing
                      ? '근무 가능일 $count일 등록됨 · 확인 중'
                      : '근무 가능일 $count일 등록됨',
                  // [DU311 A2] '..copyWith' 는 결과를 버려 w600 이 적용되지 않았다 → '.copyWith'.
                  style: ResponsiveHelper.smallStyle(
                      context, color: AppColors.textPrimary)
                    .copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                // [DU311 B5] 낱말 단위 줄바꿈, 읽기는 원문.
                Text(
                  TextLayout.keepWords(descText),
                  semanticsLabel: descText,
                  style: ResponsiveHelper.tinyStyle(
                      context, color: AppColors.textPrimary),
                ),
              ],
            ),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          // [DU311 A3] 보이는 '수정' 은 그대로, 누름 영역만 최소 48×48 + 버튼 의미(글자는 위·오른쪽 끝 그대로).
          _tapReceiver(
            alignment: Alignment.topRight,
            onTap: _enterEditMode,
            child: Text(
              '수정',
              style: ResponsiveHelper.smallStyle(
                context,
                color: AppColors.brand,
              ).copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  /// 에디트 모드 안내 문구
  Widget _buildEditModeHint() {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      // [R7-P2-3 후속] 첫 날짜를 고르기 **전** 에 왜 고르는지 말한다.
      //
      //   저장된 날짜에는 **두 개의 서로 다른 효과**가 있다(CF 실측):
      //     · `_dispatchToMatchNotifications` — 내 지역에 그 날 공고가 열리면
      //       알림. **초대 설정과 무관하게** 동작한다.
      //     · `callableGetAvailableWorkers`/`callableInviteWorker` — 사업장이
      //       먼저 제안. 이쪽은 초대 ON + 초대 받을 지역이 **함께** 있어야 한다.
      //   그리고 어느 쪽도 근무 확정이 아니다 — 제안은 수락해야 성립한다.
      //   저장한 뒤 배너로 뒤늦게 정정하지 않고 여기서 먼저 말한다.
      child: Column(
        children: [
          Text(
            '등록한 날 내 지역에 새 공고가 열리면 알림을 받아요.\n'
            "사업장이 먼저 제안하게 하려면 '초대 받을 지역'도 설정하세요.",
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Text(
            '제안을 수락해야 근무가 확정돼요 · 최대 60일, 오늘~90일 이내',
            // [DU463] grey500(2.68) → grey600 — 바로 위 첫 줄 · 같은 화면 작은 중립 글자와 같은 짝(4.61).
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildLegendRow() {
    final primaryColor = Theme.of(context).primaryColor;
    // 에디트 모드: 파란 원(선택) 안내만 표시
    if (_isEditMode) {
      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 12),
          vertical: ResponsiveHelper.spacing(context, 8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: primaryColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '선택됨',
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      // [R7-P2-3] 범례 다섯 항목이 한 줄 고정이라 배율 2.0 에서 넘쳤다
      //   (320dp 41px · 360dp 4.1px). 어느 표시가 무슨 뜻인지 알려 주는
      //   줄이라 항목을 지우지 않고 줄바꿈을 허용한다.
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: ResponsiveHelper.spacing(context, 10),
        runSpacing: ResponsiveHelper.spacing(context, 6),
        children: [
          // [DU1 구현100 셀B] 달력 단기 확정 점과 같은 successDark(홈과 같은 '확정' 색)
          _legendDot(AppColors.successDark, '확정', star: false),
          // [DU1 후속102 C102-1] 달력 장기 근무 별과 같은 색 #946200(흰 5.24)
          _legendDot(AppColors.warningDark, '장기', star: true),
          // [DU1 후속101 C101-3] 달력 셀과 같은 색: 대기 #E65100(흰 3.79) · 휴무 #757575(흰 4.61)
          _legendDot(AppColors.warningDarkest, '대기', star: false),
          _legendDot(AppColors.grey600, '휴무', star: true),
          // [E1-AVAIL] 가능일은 점이 아니라 **날짜 테두리**다 — 범례도 셀과
          //   같은 형태로 보여야 서로를 가리킨다는 것이 읽힌다.
          //   `가능` 한 글자는 무엇이 가능한지 모호해 이름을 그대로 쓴다.
          _legendOutline('근무 가능일'),
        ],
      ),
    );
  }

  /// [E1-AVAIL] 캘린더 셀의 가능일 윤곽선과 **같은 모양**의 범례 항목.
  Widget _legendOutline(String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.info, width: 1.5),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
        ),
      ],
    );
  }

  Widget _legendDot(Color color, String label, {required bool star}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        star
            ? Icon(Icons.star, size: 10, color: color)
            : Container(
                // [DU311 A8] 달력 표식 점(schedule_calendar _dot 7×7)과 같은 크기.
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
        const SizedBox(width: 4),
        Text(
          label,
          style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey600),
        ),
      ],
    );
  }

  Widget _buildDayHeader() {
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 4),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.calendar_today_outlined,
            color: AppColors.grey600,
            size: ResponsiveHelper.iconSize(context, 16),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Text(
            FormatHelper.formatDateKorean(_selectedDay!),
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          _buildDayEventCount(),
        ],
      ),
    );
  }

  Widget _buildDayEventCount() {
    // H1: 캐시된 _selectedDayEvents 사용 — getEventsForDayFromIndex 중복 호출 제거
    if (_selectedDayEvents.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).primaryColor.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '${_selectedDayEvents.length}건',
        style: ResponsiveHelper.tinyStyle(
          context,
          // [DU1 구현125 C124-1] brand 글자는 이 알약 바탕(brand 15% · 날짜 칩 #F5F6F8 위 = #D9DEF6)에서 4.18:1 —
          //   작은 글 4.5 미만(구현124 관측). 같은 brand 계열의 진한 토큰으로 글자만 바꾼다(5.73:1). 바탕·크기는 그대로.
          color: AppColors.brandDark,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  // ─── 일정 리스트 ─────────────────────────────────────────────

  Widget _buildSliverScheduleList() {
    // [DU213 C19] 조회 상태(실패·조회 중)가 선택일·이벤트 유무보다 먼저다 — 이전 카드가 오류를 가리지 않는다.
    if (!_monthComplete) return _buildEmptyState();
    if (_selectedDay == null) return const SliverToBoxAdapter(child: SizedBox.shrink());
    // H1: 캐시된 _selectedDayEvents 사용 — 중복 조회·정렬 제거
    if (_selectedDayEvents.isEmpty) return _buildEmptyState();

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 4),
        ResponsiveHelper.spacing(context, 16),
        ResponsiveHelper.spacing(context, 4), // 하단은 마지막 SliverToBoxAdapter에서 일괄 처리
      ),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final app = _selectedDayEvents[index];
            final key =
                '${app.id}_${_selectedDay!.year}-${_selectedDay!.month}-${_selectedDay!.day}';
            final attendance = _attendanceMap[key];
            return RepaintBoundary( // L1: 카드별 GPU 재래스터 방지
              child: ScheduleCard(
                application: app,
                attendance: attendance,
                onChanged: _refreshSchedule, // [PERF-L20] 카드 변경 뒤에도 달력 유지
                selectedDay: _selectedDay,
              ),
            );
          },
          childCount: _selectedDayEvents.length,
        ),
      ),
    );
  }

  int _statusOrder(String status) {
    switch (status) {
      case AppStatus.confirmed:
      case AppStatus.contractPending:
        return 1;
      case AppStatus.pending:
        return 2;
      case AppStatus.rejected:
        return 3;
      case AppStatus.canceled:
        return 4;
      case AppStatus.autoCanceled:
        return 5;
      default:
        return 6;
    }
  }
}
