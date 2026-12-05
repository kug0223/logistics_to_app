part of 'business_admin_home_screen.dart';

// 관리자 홈 — 오늘의 근무 · 공고 현황 · 다가오는 근무 카드와 오늘 범위 시트.
extension _HomeBoards on _BusinessAdminHomeScreenState {
  // ── 오늘의 근무 — 예정 흐름과 출퇴근 기록의 상황판 ─────────────
  //
  // 판정304b §4.2 · home_contract §4 원문 순서:
  //   범위(날짜 · 기준 시각 · 사업장) → 업무 {J}건 · 배정 {C}건 → 예정 시간 기준 →
  //   예정 종료 {Jend}건 → 현재 시간대 {Jnow}건 → {HH:mm} 시작 · 업무 {Jnext}건 · 배정 {Cnext}건 →
  //   (이후 예정 {Jlater}건) → 누적 출퇴근 기록 · 출근 {I}건 · 퇴근 {O}건 → [업무별 현황] [근무자 명단]
  //
  // 숫자 줄은 누르지 않는다(상황). 문제의 **수량·행동**(배정 공백 자리·근태 건·충원)은 처리할 일이
  // 한 번만 소유한다 — 이 카드는 그 줄에 `배정 공백 있음`·`출근 미기록 있음`·`퇴근 미기록 있음`
  // **징후**만 붙인다(글자로 말한다 — 색만으로 구별하지 않는다).
  // J·C·시간 분할은 `업무별 현황` 다이얼로그와 같은 응답(callableGetDayStaffingDetail)·같은 거름
  // (DayStaffingRow.countsAsDayUnit)·같은 D 에서 나온다(U304b-A). 예정 종료는 실제 완료가 아니고,
  // 누적 기록은 현재 재실 인원이 아니다.

  /// 기준·마지막 확인 시각 — [F317-HOME-KST] **KST** HH:mm(기기 시간대 성분이 아니다 · 기존 FormatHelper).
  static String _hhmm(DateTime t) => FormatHelper.formatTime(t);

  /// 지금 시각으로 다시 나눈 오늘 상황판. 업무 현황을 모르면 null.
  HomeTodayBoard? _currentBoard() {
    final units = _todayUnits;
    if (units == null) return null;
    final now = (_reads.clock ?? AppClock.now)();
    final day = _todayLoadedDay ?? FormatHelper.toKstDate(now);
    return HomeTodayBoard.build(units: units, day: day, now: now);
  }

  /// 회차 맥락 한 줄 — `업무명 · 시작~종료`(+ 다사업장이면 `· 사업장`).
  String _unitContext(HomeDayUnit u) {
    final parts = <String>[
      if (u.workName.isNotEmpty) u.workName,
      '${u.row.startTime.trim()}~${u.row.endTime.trim()}',
      if (_isMultiBusinessScope && u.businessName.isNotEmpty) u.businessName,
    ];
    return parts.join(' · ');
  }

  /// 현재·다음 행 아래 맥락 원문(기본 상한 2회차, 나머지는 `외 n건`).
  List<String> _unitContextTexts(List<HomeDayUnit> units) {
    if (units.isEmpty) return const [];
    final shown = units.take(2).map(_unitContext).toList();
    final rest = units.length - shown.length;
    return [...shown, if (rest > 0) '외 $rest건'];
  }

  /// 현재·다음 행 아래 맥락 — [D316 §2.1] 업무명·시작~종료·사업장 16/1.5 textPrimary(이전 14 보조).
  List<Widget> _unitContextLines(List<HomeDayUnit> units) => [
        for (final t in _unitContextTexts(units))
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(TextLayout.phrases(t), semanticsLabel: t, style: AppTextStyles.roleBody()),
          ),
      ];

  /// 징후 — 아이콘 + 글자(색만으로 말하지 않는다). 숫자·행동 없음.
  ///   [D316 §2.1] 기존 error_outline 16 을 20dp 칸에 · 아이콘·문구 warningDark 그대로.
  Widget _symptom(String text) => Row(mainAxisSize: MainAxisSize.min, children: [
        const ExcludeSemantics(
            child: SizedBox.square(
                dimension: 20,
                child: Center(child: Icon(Icons.error_outline, size: 16, color: AppColors.warningDark)))),
        const SizedBox(width: 4),
        Flexible(
          child: Text(TextLayout.keepWords(text),
              semanticsLabel: text, style: AppTextStyles.roleBadge(color: AppColors.warningDark)),
        ),
      ]);

  /// 상황 한 줄 — 본문 + 징후들. 줄 전체가 하나의 읽기 단위(누르지 않는다).
  ///   [D316] 오늘 카드의 시간 행은 [_timeRow] 로 옮겼다 — 여기는 권한 설명 한 줄만 쓴다.
  Widget _statusLine(String text, {List<String> symptoms = const [], List<Widget> below = const [], Key? key}) {
    return Semantics(
      key: key,
      container: true,
      label: [text, ...symptoms].join(', '),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(TextLayout.phrases(text), style: AppTextStyles.roleBody()),
              for (final sm in symptoms) _symptom(sm),
            ],
          ),
          ...below,
        ]),
      ),
    );
  }

  // ── 아이콘 행 부품(이 화면 안에서만 · 공용 helper 기본값 변경 0) ─────────

  /// AppColors → [WorkTypeIcon.buildWithBackground] 의 색 문자열(6자리). 팔레트 hex 를 호출부에 복사하지 않는다.
  static String _hex6(Color c) =>
      (c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  /// 장식 아이콘 — catalog 정적 glyph 의 codePoint 로 그린다(runtime IconData 생성 0).
  ///   프레임 색 = 그 행의 실제 바탕(별도 타일처럼 보이지 않게). 화면 읽기에서는 건너뛴다.
  Widget _d316Icon(IconData icon, {required Color color, Color frame = AppColors.surface, double box = 24}) =>
      ExcludeSemantics(
        child: WorkTypeIcon.buildWithBackground(
          iconString: 'material:${icon.codePoint}',
          iconColor: _hex6(color),
          backgroundColor: _hex6(frame),
          size: 20,
          containerSize: box,
        ),
      );

  /// 아이콘 칸 + 본문(Expanded). 아이콘은 본문 **첫 줄**에 맞춘다(여러 줄 본문의 가운데 0) ·
  ///   본문 첫 줄이 칸보다 낮으면 본문을 칸 가운데로 내린다. [icon] 이 없으면 같은 칸을 비워 본문 시작선을 맞춘다.
  Widget _iconRow(BuildContext context,
      {Widget? icon, double box = 24, required TextStyle firstLine, required Widget child}) {
    final lineH = MediaQuery.textScalerOf(context).scale(firstLine.fontSize ?? 16) * (firstLine.height ?? 1.0);
    final iconTop = lineH > box ? (lineH - box) / 2 : 0.0;
    final textTop = box > lineH ? (box - lineH) / 2 : 0.0;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: box, child: icon == null ? null : Padding(padding: EdgeInsets.only(top: iconTop), child: icon)),
      const SizedBox(width: 8),
      Expanded(child: Padding(padding: EdgeInsets.only(top: textTop), child: child)),
    ]);
  }

  /// 수치 문장 하나 — 하나의 Text.rich. 조각(`업무 3건`) 사이 ` · ` 에서만 줄을 바꾸고 조각 안은 묶는다
  ///   (`{수}건` · `{시각} 시작` 이 갈리지 않게). 조각 글의 [breakable] 이 true 면 그 글의 공백에서는 바꿀 수 있다(긴 머리말).
  ///   접근성 원문은 [semanticsLabel] 한 번.
  Widget _richLine(List<List<(String, TextStyle, bool)>> parts,
      {required TextStyle base, String? semanticsLabel, Key? key}) {
    final spans = <InlineSpan>[];
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) spans.add(const TextSpan(text: '\u2060\u00A0\u2060· '));
      for (final (text, style, breakable) in parts[i]) {
        spans.add(TextSpan(text: breakable ? TextLayout.keepWords(text) : TextLayout.unit(text), style: style));
      }
    }
    return Text.rich(TextSpan(children: spans), key: key, style: base, semanticsLabel: semanticsLabel);
  }

  /// 오늘 카드 시간 행 — 아이콘(20/24) + 수치 문장 → 징후(아래 줄) → 업무 맥락 → 외 n건.
  ///   읽기 = 행 하나(문장 → 징후 → 맥락 원문 순 · 중복 0). 누르지 않는다(InkWell·꺾쇠·툴팁 0).
  ///   [wash] = 현재 시간대 > 0 — 이 행만 brandSurface 옅은 바탕(반경 8 · 본문 시작선은 그대로).
  Widget _timeRow(
    BuildContext context, {
    Key? key,
    required String text,
    required Widget line,
    required TextStyle firstLine,
    IconData? icon,
    Color iconColor = AppColors.textSecondary,
    bool wash = false,
    List<String> symptoms = const [],
    List<HomeDayUnit> units = const [],
  }) {
    final ctx = _unitContextTexts(units);
    final frame = wash ? AppColors.brandSurface : AppColors.surface;
    Widget row = _iconRow(
      context,
      icon: icon == null ? null : _d316Icon(icon, color: iconColor, frame: frame),
      firstLine: firstLine,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        line,
        if (symptoms.isNotEmpty) ...[
          const SizedBox(height: 4),
          Wrap(spacing: 8, runSpacing: 4, children: [for (final sm in symptoms) _symptom(sm)]),
        ],
        if (ctx.isNotEmpty) ...[
          const SizedBox(height: 2),
          ..._unitContextLines(units),
        ],
      ]),
    );
    if (wash) row = CustomPaint(painter: const _D316WashPainter(AppColors.brandSurface), child: row);
    return Semantics(
      key: key,
      container: true,
      label: [text, ...symptoms, ...ctx].join(', '),
      excludeSemantics: true,
      child: Padding(padding: const EdgeInsets.only(top: 12), child: row),
    );
  }

  Widget _cardMessage(String text, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(TextLayout.keepWords(text), semanticsLabel: text, style: AppTextStyles.roleBody()),
      );

  Widget _loadingLine(String text, ThemeData theme, {Key? key}) => Semantics(
        key: key,
        liveRegion: true,
        label: text,
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            SizedBox(width: 16, height: 16,
                child: CircularProgressIndicator(strokeWidth: 1.5, color: theme.primaryColor)),
            const SizedBox(width: 10),
            Expanded(child: Text(TextLayout.keepWords(text), style: AppTextStyles.roleSupport())),
          ]),
        ),
      );

  Widget _buildTodayOps(BuildContext context, double s, ThemeData theme, UserProvider up) {
    final canUnits = _canSeeUnits(up);
    final canAtt = _verified(up, Perm.manageWorkers);
    final now = (_reads.clock ?? AppClock.now)();
    final body = <Widget>[];

    // 범위 머리 — `{M월 D일} · {HH:mm} 기준`(+ 다사업장 범위). 자정을 넘긴 낡은 값은 오늘로 재명명하지 않는다.
    final loadedAt = _todayLoadedAt;
    final day = _todayLoadedDay ?? FormatHelper.toKstDate(now);
    if (_dayChangedSinceLoad && loadedAt != null) {
      // [F317-HOME-KST] 날짜·시각 모두 KST(기존 FormatHelper.formatDateShort = 'M/D').
      final msg = '마지막 확인 ${FormatHelper.formatDateShort(loadedAt)} ${_hhmm(loadedAt)} · 새로고침 필요';
      body.add(KeyedSubtree(
        key: const ValueKey('admin-home-today-stale'),
        child: _todayOpsErrorRow(s, message: msg, onRetry: () => unawaited(_refresh()), partial: true),
      ));
    } else {
      final scope = <String>[
        '${day.month}월 ${day.day}일',
        if (loadedAt != null) '${_hhmm(loadedAt)} 기준',
        if (!(_todayUnitsFailedBiz > 0) && _scopeCaption(up) != null) _scopeCaption(up)!,
      ].join(' · ');
      body.add(Text(TextLayout.phrases(scope), semanticsLabel: scope, style: AppTextStyles.roleSupport()));
    }

    final loading = (canUnits && _todayUnitsLoading) || (canAtt && _attendanceLoading);
    if (loading) {
      body.add(_loadingLine('오늘 근무를 불러오는 중이에요', theme, key: const ValueKey('admin-home-today-loading')));
      return _todayCard(context, s, body);
    }

    final board = canUnits ? _currentBoard() : null;
    final unitsFailed = canUnits && board == null;
    final rosterEmpty = !canAtt || _hasTodayRoster == false;
    final knownEmpty = canUnits && board != null && board.j == 0 && _todayUnitsFailedBiz == 0 && rosterEmpty;

    if (knownEmpty) {
      // 정상 빈 상태 — event 20 · textSecondary(오류·초록 정상 배지 0).
      body.add(Padding(
        padding: const EdgeInsets.only(top: 12),
        child: _iconRow(context,
            icon: _d316Icon(Icons.event, color: AppColors.textSecondary),
            firstLine: AppTextStyles.roleBody(),
            child: Text(TextLayout.keepWords('오늘 예정된 근무가 없어요'),
                key: const ValueKey('admin-home-today-empty'),
                semanticsLabel: '오늘 예정된 근무가 없어요',
                style: AppTextStyles.roleBody())),
      ));
      return _todayCard(context, s, body);
    }

    // [D316 §2.1] 수치 문장 글 — 라벨 16/400 · `{수}건`·`{시각}` 강조(역할 스타일 재사용 · 화면 폭 축소 0).
    final lbl = AppTextStyles.roleBody();
    final val = AppTextStyles.roleListValue();
    var hasTimeArea = false;

    if (unitsFailed) {
      body.add(_todayOpsErrorRow(s,
          message: '오늘 업무 현황을 불러오지 못했어요',
          onRetry: () => unawaited(_loadTodayUnits())));
      hasTimeArea = true;
    } else if (board != null) {
      hasTimeArea = true;
      // 규모 — 하나의 Text.rich(분리 타일·별도 카운터 0) · assignment 20/32 · 남색 그림 + brandSurface 칸.
      body.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _iconRow(context,
            box: 32,
            icon: _d316Icon(Icons.assignment, color: AppColors.conceptNavy, frame: AppColors.brandSurface, box: 32),
            firstLine: lbl,
            child: _richLine([
              [('업무 ', lbl, false), ('${board.j}건', val, false)],
              [('배정 ', lbl, false), ('${board.c}건', val, false)],
            ],
                key: const ValueKey('admin-home-today-scale'),
                base: lbl,
                semanticsLabel: '업무 ${board.j}건, 배정 ${board.c}건')),
      ));
      body.add(Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text('예정 시간 기준', style: AppTextStyles.roleSupport()),
      ));
      // 지난 시간대 — history · textSecondary(녹색 완료 표시 0).
      final endText = '예정 종료 ${board.jEnd}건';
      body.add(_timeRow(context,
          key: const ValueKey('admin-home-today-ended'),
          text: endText,
          icon: Icons.history,
          firstLine: lbl,
          line: Text(TextLayout.phrases(endText), style: lbl),
          symptoms: [if (canAtt && _todayEndedNoCheckOut) '퇴근 미기록 있음']));
      // 현재 시간대 — >0 이면 brand 그림 · 700 · 이 행만 옅은 brandSurface. 0 이면 강조 0.
      final nowText = '현재 시간대 ${board.jNow}건';
      final nowOn = board.jNow > 0;
      final nowStyle = nowOn ? lbl.copyWith(fontWeight: FontWeight.w700) : lbl;
      body.add(_timeRow(context,
          key: const ValueKey('admin-home-today-now'),
          text: nowText,
          icon: Icons.schedule,
          iconColor: nowOn ? AppColors.brand : AppColors.textSecondary,
          wash: nowOn,
          firstLine: nowStyle,
          line: Text(TextLayout.phrases(nowText), style: nowStyle),
          symptoms: [
            if (board.currentHasGap) '배정 공백 있음',
            if (canAtt && _todayNowNoCheckIn) '출근 미기록 있음',
          ],
          units: board.current));
      // 다음 시작
      if (board.jPre > 0) {
        final prefix = board.jUnknown > 0 ? '확인된 다음 시작 ' : '';
        final gapNote = !board.nextHasGap
            ? null
            : board.nextGapAllClosed
                ? '배정 공백 있음 · 현재 충원 경로 없음'
                : board.nextGapMixed
                    ? '배정 공백 있음 · 충원 경로가 닫힌 자리 포함'
                    : '배정 공백 있음';
        final nextText = '$prefix${board.nextStart} 시작 · 업무 ${board.jNext}건 · 배정 ${board.cNext}건';
        final time = AppTextStyles.roleCardTime();
        body.add(_timeRow(context,
            key: const ValueKey('admin-home-today-next'),
            text: nextText,
            icon: Icons.event,
            iconColor: AppColors.conceptNavy,
            firstLine: time,
            line: _richLine([
              [
                if (prefix.isNotEmpty) (prefix, lbl, true),
                ('${board.nextStart}', time, false),
                (' 시작', lbl, false),
              ],
              [('업무 ${board.jNext}건', lbl, false)],
              [('배정 ${board.cNext}건', lbl, false)],
            ], base: lbl),
            symptoms: [if (gapNote != null) gapNote],
            units: board.nextUnits));
        if (board.jLater > 0) {
          final laterText = '이후 예정 ${board.jLater}건';
          body.add(_timeRow(context,
              key: const ValueKey('admin-home-today-later'),
              text: laterText,
              firstLine: lbl,
              line: Text(TextLayout.phrases(laterText), style: lbl)));
        }
      } else if (board.allScheduledPassed) {
        const t = '예정된 근무시간이 모두 지났어요';
        body.add(_timeRow(context,
            key: const ValueKey('admin-home-today-all-passed'),
            text: t,
            icon: Icons.history,
            firstLine: lbl,
            line: Text(TextLayout.keepWords(t), style: lbl)));
      } else if (board.jUnknown > 0) {
        const t = '다음 근무 시각 확인이 필요해요';
        body.add(_timeRow(context,
            key: const ValueKey('admin-home-today-next-unknown'),
            text: t,
            icon: Icons.info,
            iconColor: AppColors.warningDark,
            firstLine: lbl,
            line: Text(TextLayout.keepWords(t), style: lbl)));
      } else {
        const t = '오늘 남은 시작 예정 근무가 없어요';
        body.add(_timeRow(context,
            key: const ValueKey('admin-home-today-no-next'),
            text: t,
            icon: Icons.event,
            firstLine: lbl,
            line: Text(TextLayout.keepWords(t), style: lbl)));
      }
      if (board.jUnknown > 0) {
        final t = '시간 확인 필요 ${board.jUnknown}건';
        body.add(_timeRow(context,
            key: const ValueKey('admin-home-today-time-unknown'),
            text: t,
            icon: Icons.info,
            iconColor: AppColors.warningDark,
            firstLine: lbl,
            line: Text(TextLayout.phrases(t), style: lbl)));
      }
      // 부분 조회 — 성공한 사업장 기준임을 숨기지 않는다.
      if (_todayUnitsFailedBiz > 0) {
        body.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _todayOpsErrorRow(s,
              message: '조회된 $_todayUnitsOkBiz곳 기준 · $_todayUnitsFailedBiz곳은 확인하지 못했어요',
              onRetry: () => unawaited(_loadTodayUnits()),
              partial: true),
        ));
      }
    } else if (!_verified(up, Perm.manageTo) && canAtt && _todayRosterCount != null) {
      // 인력 권한만 — 업무 회차는 볼 수 없다(서버가 공고 관리 권한을 요구). 명단의 배정 건수만.
      hasTimeArea = true;
      body.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _iconRow(context,
            box: 32,
            icon: _d316Icon(Icons.assignment, color: AppColors.conceptNavy, frame: AppColors.brandSurface, box: 32),
            firstLine: lbl,
            child: _richLine([
              [('배정 ', lbl, false), ('$_todayRosterCount건', val, false)],
            ],
                key: const ValueKey('admin-home-today-scale-roster'),
                base: lbl,
                semanticsLabel: '배정 $_todayRosterCount건')),
      ));
      body.add(_statusLine('업무별 시간 현황은 공고 관리 권한이 있어야 볼 수 있어요'));
    }

    // 실제 기록 — 근태 권한이 있을 때만. 실패는 0 으로 말하지 않는다.
    //   시간 영역 → 기록 사이 앞뒤 12 안에 구분선 1개(1dp · conceptDivider)만.
    if (canAtt) {
      if (hasTimeArea) {
        body.add(const SizedBox(height: 12));
        body.add(Container(key: const ValueKey('admin-home-today-divider'), height: 1, color: AppColors.conceptDivider));
      }
      if (_todayCheckedIn == null || _todayCheckedOut == null) {
        body.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _todayOpsErrorRow(s,
              message: '출퇴근 기록을 불러오지 못했어요',
              onRetry: () => unawaited(_loadTodayAttendance())),
        ));
      } else {
        final i = _todayCheckedIn!, o = _todayCheckedOut!;
        body.add(Semantics(
          key: const ValueKey('admin-home-today-records'),
          container: true,
          label: '누적 출퇴근 기록, 배정 건수 기준, 출근 기록 $i건, 퇴근 기록 $o건',
          excludeSemantics: true,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            // 한 Text.rich — 수+단위 700 · 라벨 400(라이브 인원 타일·진행률·비율 0).
            child: _iconRow(context,
                icon: _d316Icon(Icons.list_alt, color: AppColors.conceptNavy),
                firstLine: lbl,
                child: _richLine([
                  [('누적 출퇴근 기록', lbl, true)],
                  [('출근 ', lbl, false), ('$i건', lbl.copyWith(fontWeight: FontWeight.w700), false)],
                  [('퇴근 ', lbl, false), ('$o건', lbl.copyWith(fontWeight: FontWeight.w700), false)],
                ], base: lbl)),
          ),
        ));
      }
    }

    // 일반 탐색 — 전체 맥락(문제 필터 아님). 빈자리 0 이어도 열린다.
    // 업무별 현황 = brand 글자 · 근무자 명단 = textPrimary 글자(같은 중립 경계 · 흰 바탕 · 채움 격상 0).
    final buttons = <(String, VoidCallback, Color)>[
      // [BUNDLE1 · 다중 사업장] 카드 숫자는 전체 합계다 — 여러 사업장이면 먼저 같은 범위(전체)의 사업장별 시트를 보이고
      //   (합계 = 카드), 고른 사업장으로 연다(직전 사용 사업장으로 다른 범위가 열리지 않게). 한 곳이면 바로 연다.
      if (canUnits)
        ('업무별 현황', () => unawaited(_safeNavigate(() => _requireApprovedBusiness(
            context, () => _openTodayScoped(context, units: true, day: day)))), AppColors.brand),
      if (canAtt)
        ('근무자 명단', () => unawaited(_safeNavigate(() => _requireApprovedBusiness(
            context, () => _openTodayScoped(context, units: false, day: day)))), AppColors.textPrimary),
    ];
    if (buttons.isNotEmpty) {
      body.add(const SizedBox(height: 16));
      body.add(_todayButtons(context, buttons));
    }
    return _todayCard(context, s, body);
  }

  /// 하단 버튼 두 개 — 한 줄에 들어가면 나란히, 아니면(작은 폭·큰 글자) 위아래로(업무별 현황 → 근무자 명단).
  ///   판정 = 실제 TextScaler · **버튼이 실제로 쓰는 글 스타일**로 잰 `max(라벨 폭)+32 <= (폭−8)/2`.
  Widget _todayButtons(BuildContext context, List<(String, VoidCallback, Color)> buttons) {
    Widget btn((String, VoidCallback, Color) b) => CommonWidgets.outlineButton(
        context: context, text: b.$1, onPressed: b.$2, color: b.$3);
    if (buttons.length == 1) return btn(buttons.first);
    return LayoutBuilder(builder: (context, c) {
      // CommonWidgets.outlineButton 안 글 스타일과 같다(bodyStyle + bold).
      final style = ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.bold);
      final widest = buttons
          .map((b) => _oneLineWidth(context, b.$1, style))
          .fold<double>(0, (a, w) => w > a ? w : a);
      final half = (c.maxWidth - 8) / 2;
      if (widest + 32 <= half) {
        return Row(children: [
          Expanded(child: btn(buttons[0])),
          const SizedBox(width: 8),
          Expanded(child: btn(buttons[1])),
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        btn(buttons[0]),
        const SizedBox(height: 8),
        btn(buttons[1]),
      ]);
    });
  }

  Widget _todayCard(BuildContext context, double s, List<Widget> body) {
    return Column(key: const ValueKey('admin-home-today-section'), children: [
      _sectionHeader(context, s, '오늘의 근무'),
      const SizedBox(height: ConceptSpace.sectionTitleToCard),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
        child: Container(
          // [CP04] 최상위 그룹만 conceptRaised 한 겹(정밀 §6).
          decoration: ConceptSurface.raised(),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
        ),
      ),
    ]);
  }

  // ── [U304b-D] 공고 현황 — 공개 / 공개 예약 / 미공개 ─────────────────────
  //
  // home_contract §6: 공고 한 건 = 관리자 목록의 toId. 분모 G = 같은 범위의 삭제되지 않은
  // **진행중 목록 집합**(공고 탭과 같은 controller · 같은 마감 판정). UNKNOWN 은 3분류에 합치지
  // 않는다. 지원·미충원·근태·계약 숫자를 여기 반복하지 않는다. 예약 공개 중단 건수는 처리할 일 소유 —
  // 여기는 `예약 공개 확인 필요` 징후만.

  bool _isKnownPublishBlock(String? code) =>
      PostingNotReady.fromCode(code) != null || publishSlotBlockNotice(code) != null;

  /// 공고 현황 집계 — 목록 필터와 같은 기준 시각(지금)으로 센다. 아직 한 번도 읽지 못했으면 null.
  HomePostingSummary? _postingSummary(UserProvider up) {
    final c = _postingController;
    if (!c.hasLoadedOnce) return null;
    final scopeId = _postingScopeBizId(up);
    final active = c.items.where((g) => !g.isClosed && (scopeId == null || g.businessId == scopeId));
    return HomePostingSummary.build(active,
        now: AppClock.now(), isKnownBlockCode: _isKnownPublishBlock);
  }

  bool _postingsKnownEmpty(UserProvider up) {
    final c = _postingController;
    if (c.loadError != null) return false;
    final sum = _postingSummary(up);
    return sum != null && sum.total == 0;
  }

  Widget _buildPostingStatus(BuildContext context, double s, UserProvider up) {
    final c = _postingController;
    final theme = Theme.of(context);
    final body = <Widget>[];
    final sum = _postingSummary(up);
    if (sum == null) {
      if (c.loadError != null && !c.isLoading) {
        body.add(_todayOpsErrorRow(s,
            message: '공고 현황을 불러오지 못했어요', onRetry: () => _loadPostings()));
      } else {
        body.add(_loadingLine('공고 현황을 불러오는 중이에요', theme,
            key: const ValueKey('admin-home-postings-loading')));
      }
    } else if (c.scopeDenied) {
      body.add(_cardMessage('공고를 볼 수 있는 권한이 없어요'));
    } else {
      if (c.loadError != null) {
        final at = _postingsLoadedAt;
        body.add(_todayOpsErrorRow(s,
            message: at == null
                ? '공고 현황을 새로 불러오지 못했어요 · 이전 확인 기준'
                : '공고 현황을 새로 불러오지 못했어요 · ${_hhmm(at)} 확인 기준',
            onRetry: () => _loadPostings(),
            partial: true));
      }
      if (c.unresolvedScopeIds.isNotEmpty) {
        body.add(_todayOpsErrorRow(s,
            message: '일부 사업장의 공고를 확인하지 못했어요',
            onRetry: () => _loadPostings(),
            partial: true));
      }
      if (sum.total == 0) {
        body.add(_cardMessage('진행 중인 공고가 없어요', key: const ValueKey('admin-home-postings-empty')));
      } else {
        body.add(Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text('진행 중 공고 기준', style: AppTextStyles.roleSupport()),
        ));
        final canAct = _verified(up, Perm.manageTo);
        // 공개=visibility · 공개 예약=schedule · 미공개=visibility_off — 세 줄 모두 중립(conceptNavy 그림).
        body.add(_postingRow(context, '공개', sum.published, 'published', Icons.visibility,
            key: const ValueKey('admin-home-postings-published')));
        body.add(_postingRow(context, '공개 예약', sum.scheduled, 'pending', Icons.schedule,
            key: const ValueKey('admin-home-postings-scheduled')));
        body.add(_postingRow(context, '미공개', sum.unpublished, 'unpublished', Icons.visibility_off,
            key: const ValueKey('admin-home-postings-unpublished'),
            symptom: canAct && sum.blocked.isNotEmpty ? '예약 공개 확인 필요' : null));
        if (sum.unknown > 0) {
          body.add(Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _todayOpsErrorRow(s,
                message: '일부 공고의 공개 상태를 확인하지 못했어요',
                onRetry: () => _loadPostings(),
                partial: true),
          ));
        }
      }
    }
    return Column(key: const ValueKey('admin-home-postings-section'), children: [
      _sectionHeader(context, s, '공고 현황', subtitle: _scopeCaption(up)),
      const SizedBox(height: ConceptSpace.sectionTitleToCard),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
        child: Container(
          decoration: ConceptSurface.raised(),
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
        ),
      ),
    ]);
  }

  /// 공고 현황 한 줄 — 누르면 공고 탭의 같은 게시 필터 목록(진행중 · 같은 범위).
  ///   앞 아이콘 20/24 conceptNavy · 원문 라벨 16 + `{n}건` 18/700 textPrimary(한 Text.rich) · 꺾쇠 18.
  Widget _postingRow(BuildContext context, String label, int count, String publishStatus, IconData icon,
      {String? symptom, Key? key}) {
    final text = '$label $count건';
    void open() => _openPostingsFiltered(context, publishStatus);
    return Semantics(
      key: key,
      container: true,
      button: true,
      label: [text, if (symptom != null) symptom, '공고 탭에서 보기'].join(', '),
      excludeSemantics: true,
      onTap: open,
      child: InkWell(
        onTap: open,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: ConceptSpace.minTouch),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              Expanded(
                child: _iconRow(context,
                    icon: _d316Icon(icon, color: AppColors.conceptNavy),
                    firstLine: AppTextStyles.roleBody(),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _richLine([
                          [('$label ', AppTextStyles.roleBody(), false), ('$count건', AppTextStyles.roleListValue(), false)],
                        ], base: AppTextStyles.roleBody()),
                        if (symptom != null) _symptom(symptom),
                      ],
                    )),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right, size: 18, color: AppColors.conceptChevron),
            ]),
          ),
        ),
      ),
    );
  }

  /// [AH-V2-04B] 관리 사업장이 2곳 이상인지 — staffing 집계 범위 기준.
  ///
  /// _getBusinesses()가 CF와 같은 scope를 쓴다 (SubAdmin: effectiveBusinessId 1곳,
  /// OWNER: managedBusinessIds). 따라서 SubAdmin은 자연히 false가 된다.
  bool get _isMultiBusinessScope => _businesses.length > 1;

  /// [BUNDLE1 · 다중 사업장] 섹션 범위 한 줄 — 여러 사업장을 합친 숫자인지, 선택한 사업장 숫자인지 말한다.
  ///   소유자 2곳 이상 = `전체 {n}개 사업장` · 하위 관리자(배정 2곳 이상) = `{선택 사업장} 기준` · 그 밖(한 곳) = null.
  String? _scopeCaption(UserProvider up) {
    final user = up.currentUser;
    if (user == null) return null;
    if (user.isSubAdmin) {
      if (user.subAdminBusinessIds.length < 2) return null;
      final id = up.effectiveBusinessId;
      if (id == null) return null;
      final name = up.subAdminBusinessNames[id] ??
          _businesses.where((b) => b.id == id).map((b) => b.name).firstOrNull;
      return name == null || name.isEmpty ? '선택한 사업장 기준' : '$name 기준';
    }
    return _isMultiBusinessScope ? '전체 ${_businesses.length}개 사업장' : null;
  }

  /// 부분 실패 표시 — 작은 주의 아이콘 하나(상태색은 이 면적에만). 의미는 옆 문장이 말한다.
  static const double _kPartialMarkSize = 16;
  Widget _partialMark() => const ExcludeSemantics(
        child: Icon(Icons.cloud_off_outlined, size: _kPartialMarkSize, color: AppColors.warningDark),
      );

  /// [AH-V2-03] 일부 사업장 조회 실패 고지(다가오는 근무).
  ///
  /// 정상 사업장 데이터는 그대로 보여주되, 표시된 숫자가 전체 합계가
  /// 아니라는 사실을 숨기지 않는다. 실패를 0으로 합산하지 않으므로
  /// 수치 자체는 "성공한 사업장의 정확한 합"이다.
  Widget _partialStaffingNotice(double s) {
    final sr = _staffingReadiness;
    if (sr == null || !sr.partial) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: _todayOpsErrorRow(s,
          message: '사업장 ${sr.failedBusinessCount}곳의 정보를 불러오지 못해 나머지 사업장 기준으로 표시했어요',
          onRetry: () => unawaited(_loadStaffingReadiness()),
          partial: true),
    );
  }

  /// 오늘 운영 영역별 에러 행 — 재시도 버튼 포함
  /// 영역별 실패 행 — 실패 문구(정상0과 다른 상태) + 같은 영역 로더 `다시 시도`.
  ///   [CP04] 정밀 §4 조회 실패: 실패 안내 errorDark, 재시도 brand. 재시도 receiver ≥48·의미 node(같은 콜백).
  ///   좁으면 `다시 시도`를 아래 오른쪽 줄로(_rowWithTrailing). 문구 전문·자연 높이.
  ///   [partial] = 일부만 확인하지 못함 — errorDark 문장 대신 작은 주의 아이콘 + 중립 메타(부분합 고지와 같은 표현).
  ///   완전 실패(기본)는 정밀 §4 그대로 errorDark. 문구·로더·receiver·배치 규칙은 그대로다.
  Widget _todayOpsErrorRow(double s, {
    required String message,
    required VoidCallback onRetry,
    bool partial = false,
  }) {
    // [DU555] 오류 · 다음 단계 = 본문 16/1.5/400(이전 14/1.4) · 완전 실패 errorDark 그대로 · 일부 실패 = R-6 textPrimary(이전 textSecondary) · 다시 시도 = 조작 16/1.3/700.
    final msgStyle = AppTextStyles.roleBody(color: partial ? AppColors.textPrimary : AppColors.errorDark);
    final retryStyle = AppTextStyles.roleAction();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Builder(builder: (context) {
        return _rowWithTrailing(
          context,
          // body 의 세로 8 패딩을 앞 표시에도 맞춘다. 아래행 분기에서 아이콘만 8 위로 뜨지 않게 한다.
          //   양쪽 대칭 패딩이라 같은행 중앙 정렬과 가로 leading 폭 16 은 그대로다.
          leading: partial
              ? Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: _partialMark())
              : null,
          leadingWidth: partial ? _kPartialMarkSize : 0,
          leadingGap: partial ? 6 : 0,
          body: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(TextLayout.keepWords(message), semanticsLabel: message, style: msgStyle),
          ),
          bodyTexts: [(TextLayout.keepWords(message), msgStyle)],
          trailingWidth: _oneLineWidth(context, '다시 시도', retryStyle) < ConceptSpace.minTouch
              ? ConceptSpace.minTouch
              : _oneLineWidth(context, '다시 시도', retryStyle),
          trailing: Semantics(
            container: true,
            button: true,
            label: '다시 시도',
            excludeSemantics: true,
            onTap: onRetry,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onRetry,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: ConceptSpace.minTouch, minHeight: ConceptSpace.minTouch),
                child: Center(widthFactor: 1, heightFactor: 1, child: Text('다시 시도', style: retryStyle)),
              ),
            ),
          ),
        );
      }),
    );
  }

  // ── [U304b-B] 다가오는 근무(D+1…D+7) ─────────────────────────────────
  // [SOURCE] _staffingReadiness.days[1..7] 재사용 — 추가 fetch 없음.
  //
  // 날짜별 근무 규모와 배정 준비만 보여준다. `지원 대기 N건`·`N명 추가 필요`·충원 버튼은
  // 없앴다 — 지원 검토와 시작 전 충원은 처리할 일이 소유한다(판정304b §4.3). 공백은 징후만.
  // 서버 readiness 는 날짜별 필요 자리(R)·확정 배정(C)·부족(종료 단위 제외)만 준다 — 회차 수 Jd 와
  // 정원 안 배정 Bd 는 응답에 없어 쓰지 않는다(명수·자리 혼용 0). 정렬은 날짜순.
  Widget _buildFutureStaffing(
      BuildContext context, double s, ThemeData theme, UserProvider up) {
    Widget shell(List<Widget> children) => Column(
          key: const ValueKey('admin-home-upcoming-section'),
          children: [
            _sectionHeader(context, s, '다가오는 근무',
                subtitle: ['앞으로 7일', if (_scopeCaption(up) != null) _scopeCaption(up)!].join(' · ')),
            const SizedBox(height: ConceptSpace.sectionTitleToCard),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
              child: Container(
                decoration: ConceptSurface.raised(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
              ),
            ),
          ],
        );

    if (_staffingLoading) {
      return shell([
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: _loadingLine('다가오는 근무를 불러오는 중이에요', theme),
        ),
      ]);
    }
    final sr = _staffingReadiness;
    if (sr == null || !sr.hasUsableData) {
      return shell([
        _todayOpsErrorRow(s,
            message: '다가오는 근무를 불러오지 못했어요',
            onRetry: () => unawaited(_loadStaffingReadiness())),
      ]);
    }
    final futureDays = sr.days.skip(1).where((d) => d.requiredCount > 0).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    if (futureDays.isEmpty) {
      return shell([
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: _cardMessage('앞으로 7일 예정된 근무가 없어요',
              key: const ValueKey('admin-home-upcoming-empty')),
        ),
        _partialStaffingNotice(s),
      ]);
    }
    return shell([
      for (var i = 0; i < futureDays.length; i++)
        _buildFutureDayRow(context, s, up, futureDays[i], isLast: i == futureDays.length - 1),
      _partialStaffingNotice(s),
    ]);
  }

  /// 다가오는 근무 한 날짜 — 주어는 날짜, 그 아래 규모·배정 준비. 공백은 징후만.
  ///   누르면 그날·같은 범위의 전체 업무 현황(공고 관리 권한일 때만).
  Widget _buildFutureDayRow(
    BuildContext context,
    double s,
    UserProvider up,
    StaffingDayData day, {
    required bool isLast,
  }) {
    final canNavigate = _verified(up, Perm.manageTo);
    final dateLabel = _futureDateLabel(day.date);
    final loc = _isMultiBusinessScope ? day.targetLocationLabel() : null;
    final detailParts = <String>[
      '필요 ${day.requiredCount}자리 · 배정 ${day.confirmedCount}건',
      if (loc != null) loc,
    ];
    final detail = detailParts.join(' · ');
    // 필요/배정 수+단위 18/700 · 라벨 16(원문 `필요 {R}자리 · 배정 {C}건` 그대로) · 사업장 맥락은 다음 조각.
    final lbl = AppTextStyles.roleBody();
    final val = AppTextStyles.roleListValue();
    final detailLine = _richLine([
      [('필요 ', lbl, false), ('${day.requiredCount}자리', val, false)],
      [('배정 ', lbl, false), ('${day.confirmedCount}건', val, false)],
      if (loc != null) [(loc, lbl, true)],
    ], base: lbl, semanticsLabel: detail);
    final gap = day.shortageCount > 0 ? '배정 공백 있음' : null;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: ConceptSpace.minTouch),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(children: [
          Expanded(
            // 날짜 앞 calendar_today 20/24 conceptNavy(날짜 첫 줄에 맞춤).
            child: _iconRow(context,
                icon: _d316Icon(Icons.calendar_today, color: AppColors.conceptNavy),
                firstLine: AppTextStyles.roleCardTitle(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(TextLayout.keepWords(dateLabel), semanticsLabel: dateLabel, style: AppTextStyles.roleCardTitle()),
                  const SizedBox(height: 4),
                  detailLine,
                  if (gap != null) ...[
                    const SizedBox(height: 4),
                    _symptom(gap),
                  ],
                ])),
          ),
          if (canNavigate) ...[
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, size: 18, color: AppColors.conceptChevron),
          ],
        ]),
      ),
    );
    final label = [dateLabel, detail, if (gap != null) gap, if (canNavigate) '업무 현황 보기'].join(', ');
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (canNavigate)
        Semantics(
          container: true,
          button: true,
          label: label,
          excludeSemantics: true,
          onTap: () => _openFutureDay(context, day),
          child: InkWell(onTap: () => _openFutureDay(context, day), child: row),
        )
      else
        Semantics(container: true, label: label, excludeSemantics: true, child: row),
      if (!isLast)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Container(height: 1 / MediaQuery.devicePixelRatioOf(context), color: AppColors.conceptDivider),
        ),
    ]);
  }

  void _openFutureDay(BuildContext context, StaffingDayData day) {
    final date = _parseYmd(day.date);
    if (date == null) return;
    final ids = day.byBusiness.where((b) => b.requiredCount > 0).map((b) => b.businessId).toList();
    unawaited(_safeNavigate(() => _requireApprovedBusiness(
        context, () => _openDayApplicants(context, date, ids))));
  }

  /// civil 연월일 키(`DateTime.utc(y, m, d)` — 오늘 근무일 `_todayLoadedDay` 와 같은 꼴).
  ///   예전 `DateTime(y, m, d)`(local 자정)는 일자별 명단이 instant 로 다시 읽으며 UTC+10 이상 기기에서 D−1 이 됐다.
  static DateTime? _parseYmd(String ymd) => homeCivilDayOfYmd(ymd);

  /// [CP04] 행 = (선택) 앞 아이콘 · 본문 · 뒤(숫자 알약·부족 글자·꺾쇠).
  ///   같은 줄 조건은 지원자 홈 C1 r3 에서 수용된 식과 같다: 본문에 남는 폭 ≥ 본문 표시 조각(공백으로 나눈 낱말) 중
  ///   가장 넓은 것의 한 줄 폭, 그리고 ≥ 안쪽 전체 폭의 절반. 아니면 뒤를 본문 아래 오른쪽 줄로 내린다(정밀 §5 행 기하·§8 B 규칙 5).
  ///   [pairWords] 를 켠 소비처(할 일 행)만 하나 더 본다 — 같은 글의 이웃한 두 낱말이 남는 폭에
  ///   한 줄로 들지 않으면(낱말이 한 줄에 하나씩 쌓이면) 뒤를 아래 오른쪽 줄로 내려 본문 폭을 확보한다. 끈 소비처(다가오는 근무 · 다시 시도)는 조건 그대로.
  ///   말줄임·축소·고정 높이 없음. 행 탭·목적지는 호출부 그대로다.
  Widget _rowWithTrailing(
    BuildContext context, {
    Widget? leading,
    double leadingWidth = 0,
    double leadingGap = 0,
    required Widget body,
    required List<(String, TextStyle)> bodyTexts,
    Widget? trailing,
    double trailingWidth = 0,
    double trailingGap = 8,
    bool pairWords = false,
  }) {
    if (trailing == null) {
      return Row(children: [
        if (leading != null) ...[leading, SizedBox(width: leadingGap)],
        Expanded(child: body),
      ]);
    }
    return LayoutBuilder(builder: (context, c) {
      var need = 0.0;
      for (final (text, style) in bodyTexts) {
        for (final unit in text.split(' ')) {
          if (unit.isEmpty) continue;
          final w = _oneLineWidth(context, unit, style);
          if (w > need) need = w;
        }
      }
      // [DU585b] 이웃한 두 낱말(같은 글 안)의 한 줄 폭 — pairWords 소비처만 잰다. 끈 곳은 0 이라 아래 같은 줄 조건이 그대로다.
      var needPair = 0.0;
      if (pairWords) {
        for (final (text, style) in bodyTexts) {
          final units = text.split(' ').where((u) => u.isNotEmpty).toList();
          for (var i = 1; i < units.length; i++) {
            final w = _oneLineWidth(context, '${units[i - 1]} ${units[i]}', style);
            if (w > needPair) needPair = w;
          }
        }
      }
      final inlineBody = c.maxWidth - leadingWidth - leadingGap - trailingGap - trailingWidth;
      if (inlineBody >= need && inlineBody >= c.maxWidth * 0.5 && inlineBody >= needPair) {
        return Row(children: [
          if (leading != null) ...[leading, SizedBox(width: leadingGap)],
          Expanded(child: body),
          SizedBox(width: trailingGap),
          trailing,
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (leading != null) ...[leading, SizedBox(width: leadingGap)],
          Expanded(child: body),
        ]),
        const SizedBox(height: 8),
        Align(alignment: Alignment.centerRight, child: trailing),
      ]);
    });
  }

  /// [CP04] 화면 좌우 여백 — 폭 360 미만 16, 그 외 20(정밀 §8, 다시 s 를 곱하지 않는다).
  double _gutter(BuildContext context) => ConceptSpace.gutter(MediaQuery.sizeOf(context).width);

  /// 날짜 레이블 — 내일이면 '내일', 그 외 'M/D (요일)' 포맷
  ///   'M/D (요일)' 은 기기 local 자정이 아니라 그 근무일의 KST 자정을 포맷한다(UTC+10 이상 기기 D−1 밀림 교정)
  ///   — 눌러 여는 일자별 명단과 같은 instant([homeDialogDay]).
  String _futureDateLabel(String dateStr) =>
      // [CP04] 지시 §3 — 같은 홈의 다른 로더와 같은 시각 기준(주입 clock, 없으면 실제 now — production 동작 그대로).
      homeFutureDateLabel(dateStr, (_reads.clock ?? AppClock.now)());

  // ── [BUNDLE1 · 다중 사업장] 오늘의 근무 → 같은 범위(전체)의 사업장별 시트 → 고른 사업장 상세 ─────────
  //
  //   카드 숫자(업무·배정 / 출근·퇴근 기록)는 전체 사업장 합계다. 상세 다이얼로그는 한 번에 한 사업장을 보이므로
  //   여러 사업장이면 먼저 시트에서 **같은 D·같은 원천의 사업장별 숫자와 합계(= 카드)** 를 보이고, 고른 사업장으로
  //   연다(initialBusinessId — 직전 사용 사업장 저장값으로 바꾸지 않는다). 다이얼로그 안에서 다른 사업장으로 바꿀 수 있다.
  Future<void> _openTodayScoped(BuildContext context, {required bool units, required DateTime day}) async {
    final businesses = await _getBusinesses();
    if (!context.mounted) return;
    if (businesses.length <= 1) {
      if (units) {
        await _openDayApplicants(context, day, null);
      } else {
        await _openTodayAttendanceDialog(context);
      }
      return;
    }
    final rows = <TodayScopeRow>[];
    final now = (_reads.clock ?? AppClock.now)();
    final unitsAll = _todayUnits;
    for (final b in businesses) {
      if (units) {
        final mine = _todayUnitsFailedIds.contains(b.id)
            ? null
            : unitsAll?.where((u) => u.businessId == b.id).toList();
        final board = mine == null ? null : HomeTodayBoard.build(units: mine, day: day, now: now);
        rows.add(TodayScopeRow(
          businessId: b.id,
          name: b.name,
          detail: board == null ? null : '업무 ${board.j}건 · 배정 ${board.c}건',
        ));
      } else {
        final a = _todayAttByBiz[b.id];
        final known = _todayRosterCount != null;
        rows.add(TodayScopeRow(
          businessId: b.id,
          name: b.name,
          detail: !known
              ? null
              : '배정 ${a?.roster ?? 0}건 · 출근 ${a?.checkedIn ?? 0}건 · 퇴근 ${a?.checkedOut ?? 0}건',
        ));
      }
    }
    final board = units ? _currentBoard() : null;
    final total = units
        ? (board == null ? null : '업무 ${board.j}건 · 배정 ${board.c}건')
        : (_todayRosterCount == null || _todayCheckedIn == null || _todayCheckedOut == null
            ? null
            : '배정 $_todayRosterCount건 · 출근 $_todayCheckedIn건 · 퇴근 $_todayCheckedOut건');
    final at = _todayLoadedAt;
    final scope = [
      '${day.month}월 ${day.day}일',
      if (at != null) '${_hhmm(at)} 기준',
      '전체 ${businesses.length}개 사업장',
    ].join(' · ');
    final picked = await DialogHelper.showSheet<String>(
      context,
      isScrollControlled: true,
      builder: (ctx) => TodayScopeSheet(
        title: units ? '업무별 현황' : '근무자 명단',
        scope: scope,
        total: total,
        partial: units && _todayUnitsFailedBiz > 0,
        rows: rows,
      ),
    );
    if (picked == null || !context.mounted || !mounted) return;
    if (units) {
      await _openDayApplicants(context, day, null, initialBusinessId: picked);
    } else {
      await _openTodayAttendanceDialog(context, initialBusinessId: picked);
    }
  }
}
