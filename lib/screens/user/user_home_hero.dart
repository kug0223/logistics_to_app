part of 'user_home_screen.dart';

// 근로자 홈 — 오늘 약속(Hero A/B/C)·날짜 띠·고른 날 패널·지원 현황.
extension _UserHomeHero on _UserHomeScreenState {
  // ── STATE B: 오늘 출퇴근 (시안 .hB) ──────────────────────────
  Widget _buildHeroStateB(BuildContext context, double s, ApplicationModel app) {
    final hasTime = app.startTime.isNotEmpty && app.endTime.isNotEmpty;

    // [E1-HACI] 상태의 주인은 근태 기록이다. 시계는 **아직 하지 않은 일**의
    //   남은 시간만 말한다 — 시간이 지났다는 이유로 출근·퇴근·완료를
    //   확정하지 않는다. 근태를 못 읽었으면(UNKNOWN) 완료도 미출근도
    //   단정하지 않는다(ERROR ≠ ZERO).
    final attUnknown = _attendancesFailed;
    final att = attUnknown ? null : _todayAttendanceFor(app);
    final isNoShow = att?.status == AttendanceModel.statusNoShow;
    final isAbsent = att?.status == AttendanceModel.statusAbsent;
    final hasCheckedIn = att?.hasCheckedIn ?? false;
    final hasCheckedOut = att?.hasCheckedOut ?? false;

    // 카운트다운 진행 상태 계산
    String progressLabel = '출근 준비 중';
    double progressValue = 0.0;
    // 사실을 말하는 라벨(완료·노쇼·결근·조회 실패)은 진행 안내와 색을 달리한다.
    // [DU306 §12.2] 일반 진행(출근 준비·출근까지·퇴근까지)은 brand — 같은 카드의 출근/퇴근 CTA 와 한 색.
    //   아래 사실 분기(조회 실패 grey600·노쇼/결근 errorDark·기록 없음 warningDark·완료 successDark)는 그대로다.
    Color progressColor = AppColors.brand;
    if (attUnknown) {
      // 근태를 못 읽었다 — `근무 완료`도 `출근 기록 없음`도 말할 수 없다.
      progressLabel = '근태 기록을 불러오지 못했어요';
      progressColor = AppColors.grey600;
    } else if (isNoShow || isAbsent) {
      // 목적지 화면과 같은 문구 — 노쇼·결근을 근무 완료로 바꿔 말하지 않는다.
      progressLabel = StatusPresentations.attendanceOutcome(isNoShow ? AttendanceModel.statusNoShow : AttendanceModel.statusAbsent); // [12-07 U4]
      // [DU595b · 판정139 §3 :44 PP-STATUS-PAIR] 명시 결근 결과 = 노쇼와 같은 error 짝(진한 글 errorDark) — 출근 기록 없음 · 퇴근 필요는 warning 그대로.
      progressColor = AppColors.errorDark;
    } else if (hasCheckedOut) {
      // 퇴근 기록이 있을 때만 완료다. 근태 확정(급여) 여부는 별개이므로
      // 여기서 `근태 확정`이라고 말하지 않는다.
      progressLabel = '출퇴근 완료';
      progressValue = 1.0;
      progressColor = AppColors.successDark;
    } else if (hasTime) {
      // [E1-TZ] 근무 시각의 기준은 기기 시간대가 아니라 canonical KST 다.
      //   예전에는 KST 벽시계 문자열(`startTime`)을 **기기 local 자정**에
      //   더했다. 그래서 GMT 기기에서 10:00 근무가 19:00 로 해석돼
      //   "출근까지 9시간" 같은 잘못된 안내가 나왔다(DEV 에뮬레이터 실측).
      //   날짜도 '오늘'이 아니라 **그 근무의 KST 날짜**에서 출발한다.
      final now = _now();
      // [N7 · D296-HOME-01] 장기 근무의 `app.workDate` 는 **계약 시작일 고정값**이다(같은 파일 R7-P2-1 P21-H 주석).
      //   이 카드는 `isWorkingOnDate(오늘)` 로 고른 **오늘 근무**만 그리므로 시각의 날짜도 오늘(KST)이다.
      //   예전에는 시작일 날짜로 시각을 만들어, 시작일 다음 날부터는 17:00 전에도 '근무 시간이 지났어요'가 나왔다(12-01 실기기).
      //   단기는 그대로 그 근무의 날짜(어제 시작 야간은 별도 경로 _openOvernightAttendance).
      //   [B5] 날짜 고르기(장기 = 오늘 · 단기 = 근무일)와 자정을 넘기는 근무(23:00~01:00 → 종료 다음 날)는 공용 shiftSpanOn 한 곳.
      final span = app.shiftSpanOn(now);
      if (span == null && app.hasInvalidSchedule) {
        // [B5 invalid] 시작 == 종료 약속 — 근무 중·종료·퇴근 필요를 시간으로 만들지 않는다.
        progressLabel = WorkerCopyText.shiftTimeInvalid;
        progressColor = AppColors.warningDark;
      } else if (span == null) {
        // 시각을 못 읽었다 — 남은 시간을 지어내지 않는다.
        progressLabel = '출근 준비 중';
      } else {
        final startDt = span.start, endDt = span.end;
        if (now.isBefore(startDt) && hasCheckedIn) {
          // [UI-4] 일찍 출근한 경우 — 제목은 `근무 중`인데 `출근까지 N분`(0%)이
          //   함께 나와 서로 다른 말을 했다(LOCAL 실측). 출근 사실을 말한다.
          progressLabel = '출근했어요 · ${app.startTime} 시작';
          progressColor = AppColors.successDark;
        } else if (now.isBefore(startDt)) {
          final rem = startDt.difference(now);
          final h = rem.inHours;
          final m = rem.inMinutes % 60;
          progressLabel = h > 0 ? '출근까지 $h시간 $m분' : '출근까지 $m분';
        } else if (!hasCheckedIn) {
          // 시작 시각이 지났는데 출근 기록이 없다 — 완료가 아니다.
          // [DEVICE-MISMATCH-FIX] 종료까지 지났으면 그 사실을 말한다.
          progressLabel = now.isBefore(endDt)
              ? '출근 기록이 없어요'
              : WorkerCopyText.shiftEndedNoCheckIn;
          progressColor = AppColors.warningDark;
        } else if (now.isAfter(endDt)) {
          // 출근은 했고 퇴근만 남았다. 시간 경과로 퇴근을 기록하지 않는다.
          progressValue = 1.0;
          progressLabel = '퇴근 기록이 필요해요';
          progressColor = AppColors.warningDark;
        } else {
          final total = endDt.difference(startDt).inMinutes;
          final elapsed = now.difference(startDt).inMinutes;
          progressValue = total > 0 ? (elapsed / total).clamp(0.0, 1.0) : 0;
          final rem = endDt.difference(now);
          final h = rem.inHours;
          final m = rem.inMinutes % 60;
          progressLabel = h > 0 ? '퇴근까지 $h시간 $m분' : '퇴근까지 $m분';
        }
      }
    }

    // CTA — 목적지(`attendance_check_screen`)의 4분기와 같은 순서·같은 술어.
    //   목적지는 바꾸지 않는다(그 화면이 출퇴근 canonical writer). 여기서는
    //   **무엇을 할 차례인지**만 같은 사실로 말한다.
    final String ctaLabel;
    final IconData ctaIcon;
    final Color ctaColor;
    // [CONTRACT-DISPATCH-B4] 출근 전에는 출퇴근 화면과 **같은 계약 판정**을 쓴다(그 화면이 버튼을 닫는 조건).
    //   이미 출근했으면 보지 않는다 — 퇴근 입구를 계약으로 막지 않는다.
    final contractGate = CheckInContractGate.evaluate(
        work: app,
        uid: context.read<UserProvider>().currentUser?.uid ?? '',
        contracts: _contracts);
    final EmploymentContractModel? signContract = contractGate.signable;
    if (attUnknown) {
      ctaLabel = '출퇴근 화면에서 확인';
      ctaIcon = Icons.help_outline_rounded;
      ctaColor = AppColors.grey600;
    } else if (isNoShow || isAbsent) {
      // 출근을 요구하지 않는다 — 이미 처리된 상태다.
      ctaLabel = '근태 기록 확인';
      ctaIcon = Icons.info_outline_rounded;
      ctaColor = AppColors.grey600;
    } else if (!hasCheckedIn && app.hasInvalidSchedule) {
      // [B5 invalid] 서버 출근이 SHIFT_TIME_INVALID 로 거절하는 약속 — `출근하기`를 권하지 않는다(목적지 화면도 안내만).
      ctaLabel = '출퇴근 화면에서 확인';
      ctaIcon = Icons.help_outline_rounded;
      ctaColor = AppColors.grey600;
    } else if (!hasCheckedIn && app.hasShiftEndedAt(_now())) {
      // [DEVICE-MISMATCH-FIX] 예정 시간이 끝난 근무에 `출근하기`를 권하지
      //   않는다. 목적지 화면도 이 경우 버튼을 닫는다.
      ctaLabel = '근태 기록 확인';
      ctaIcon = Icons.info_outline_rounded;
      ctaColor = AppColors.grey600;
    } else if (!hasCheckedIn &&
        contractGate.state == CheckInContractState.workerPending) {
      // 근로자가 지금 할 수 있는 일 — 그 계약으로 바로 간다.
      ctaLabel = '계약서 확인하고 동의하기';
      ctaIcon = Icons.draw_outlined;
      ctaColor = AppColors.brand;
    } else if (!hasCheckedIn &&
        (contractGate.state == CheckInContractState.missing ||
            contractGate.state == CheckInContractState.employerPending)) {
      // 근로자가 할 수 없는 일(사업장 발송·서명)을 요구하지 않는다 — 기다림을 말한다.
      ctaLabel = '계약서를 기다리고 있어요';
      ctaIcon = Icons.hourglass_top_rounded;
      ctaColor = AppColors.grey600;
    } else if (!hasCheckedIn &&
        contractGate.state == CheckInContractState.unknown) {
      ctaLabel = '출퇴근 화면에서 확인';
      ctaIcon = Icons.help_outline_rounded;
      ctaColor = AppColors.grey600;
    } else if (!hasCheckedIn) {
      ctaLabel = '출근하기';
      ctaIcon = Icons.login_rounded;
      ctaColor = AppColors.brand;
    } else if (!hasCheckedOut) {
      ctaLabel = '퇴근하기';
      ctaIcon = Icons.logout_rounded;
      ctaColor = AppColors.brand;
    } else {
      ctaLabel = '출퇴근 기록 보기';
      ctaIcon = Icons.check_circle_outline_rounded;
      // [DU306 §12.2·§9.1] 상태색이 버튼색을 정하지 않는다 — 완료 사실은 위 진행 라벨 `출퇴근 완료`(successDark)가 말한다.
      //   기록 보기는 같은 자리의 다른 확인 입구(`근태 기록 확인`)와 같은 중립 테두리·grey600 글자.
      ctaColor = AppColors.grey600;
    }

    // [CP03 Q3] 오늘 약속 카드 — conceptPromise 한 겹. 섹션 제목 `오늘의 약속` 은 카드 밖(_buildPriorityCard).
    //   기존 7종 상태 제목 16/700 →12→ 사업장 20/700 →4→ 업무 16/400(있을 때) →8→ 시간 28/700(hasTime) →4→
    //   요율 14/400(app.wage > 0 일 때만, A 와 같은 formatter) → [12 → 약한 구분선 → 12 → 진행 라벨 13/700 →8→ 막대 6](hasTime)
    //   →16→ 기존 CTA(전폭·최소 52·반경 12). 별도 `근무 확정` 필은 두지 않는다(노쇼·결근 포함 B 전체).
    //   글자는 전부 실제 배율·자연 줄바꿈(말줄임·축소·고정 높이 없음). 진행 표시 조건·라벨·값·색은 그대로다.
    final heroTitle = _heroTitle(app,
        hasTime: hasTime,
        attUnknown: attUnknown,
        isNoShow: isNoShow,
        isAbsent: isAbsent,
        hasCheckedIn: hasCheckedIn,
        hasCheckedOut: hasCheckedOut);
    final wageType = app.wageType; // 없으면 라벨을 지어내지 않는다
    final showWage = app.wage > 0; // 모델이 누락 wage 를 0 으로 읽는다 — 0 이하이면 줄과 간격을 두지 않는다
    // [F293-WAGE-01] 예상 단계(퇴근 전)의 시급 약속은 하루 예상 + 시급 — 이 카드가 보여 주는 app 시각으로 계산.
    //   퇴근 뒤는 예전 표시(산정 금액 미공개 HB3 를 예상액으로 대신하지 않는다).
    final expectedLine = hasCheckedOut
        ? null
        : ExpectedWageText.combined(ExpectedDailyWage.forPromise(
            wageType: wageType, rate: app.wage, startTime: app.startTime,
            endTime: app.endTime, breakMinutes: app.breakMinutes));
    final wageStr = expectedLine ??
        (wageType != null
            ? FormatHelper.formatWageWithType(app.wage, wageType)
            : FormatHelper.formatWage(app.wage));
    return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(ConceptSpace.cardPadding),
        decoration: ConceptSurface.promise(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 상태 제목 — 진행 라벨·CTA 와 같은 근태 사실(7종 그대로).
            // [DEVICE-MISMATCH-FIX] DEVICE(10-20): 출퇴근을 마친 RUBE 에 `출퇴근 완료` 바로 위 제목이
            //   여전히 `오늘 13:00 출근이에요`(앞으로 출근할 것처럼)였다.
            // [CP03 C1] 표시만 낱말 사이에서 줄바꿈(7종 문구·분기·색 그대로), 의미 이름은 원문.
            Text(
              TextLayout.keepWords(heroTitle),
              semanticsLabel: heroTitle,
              style: ConceptText.taskTitle().copyWith(fontSize: 16, height: 1.3),
            ),
            const SizedBox(height: ConceptSpace.promiseChipToBusiness),
            Text(TextLayout.keepWords(app.businessName),
                style: ConceptText.promiseBusiness(), semanticsLabel: app.businessName),
            if (app.selectedWorkType.isNotEmpty) ...[
              const SizedBox(height: ConceptSpace.promiseBusinessToWork),
              Text(TextLayout.keepWords(app.selectedWorkType),
                  style: ConceptText.body(color: AppColors.textSecondary), semanticsLabel: app.selectedWorkType),
            ],
            if (hasTime) ...[
              const SizedBox(height: ConceptSpace.promiseWorkToTime),
              _promiseTime(app.startTime, app.endTime),
            ],
            if (showWage) ...[
              const SizedBox(height: ConceptSpace.promiseTimeToRate),
              Text(wageStr, style: ConceptText.meta()),
            ],
            // 진행 — 중첩 흰 상자 없이 약한 구분선 아래 행으로(정밀 §6 conceptPromise).
            if (hasTime) ...[
              const SizedBox(height: ConceptSpace.infoGroupGap),
              Container(height: 1, color: AppColors.conceptCardBorder),
              const SizedBox(height: ConceptSpace.infoGroupGap),
              Text(progressLabel,
                  style: ConceptText.pill(progressColor)),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progressValue,
                  minHeight: 6,
                  // [DU306 §12.2] 막대 바탕 = brand 계열 옅은 면(brandSurface) — 예전 파랑 바탕(infoBg) 대신.
                  backgroundColor: AppColors.brandSurface,
                  color: progressColor,
                ),
              ),
            ],
            const SizedBox(height: ConceptSpace.infoToCta),
            // 출퇴근 CTA — 문구·색·분기·목적지·복귀 갱신은 그대로. 최소 52·반경 12·내용만큼 자연 높이.
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                // [ATTENDANCE-SCREEN-REFRESH] 출퇴근은 목적지 화면에서 일어난다 — 돌아오면
                //   다시 읽는다. 예전에는 복귀 뒤에도 출근 전 Hero('출근까지 N분·출근하기')가
                //   앱 복귀·새로고침 전까지 남았다(DEVICE 10/20 12:37). 같은 파일의 다른
                //   push 복귀와 같은 패턴이고, 근태 캐시는 출퇴근 성공 시 서비스가 이미 비운다.
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(
                        builder: (_) => (!hasCheckedIn && signContract != null)
                            ? ContractSignScreen(
                                contract: signContract, role: 'worker')
                            : const AttendanceCheckScreen()))
                    .then((_) { if (mounted) _loadHomeData(); }),
                icon: Icon(ctaIcon, size: 18),
                // [CP03 C1] 표시만 낱말 사이에서 줄바꿈(문구·분기 그대로), 의미 이름은 원문.
                label: Text(TextLayout.keepWords(ctaLabel),
                    semanticsLabel: ctaLabel,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700, height: 1.3)),
                // [UI-4] 지금 근로자가 할 행동(계약 동의·출근·퇴근)만 브랜드 채움.
                //   기다림·확인 입구(계약 대기·근태 확인·기록 보기)는 진한 회색
                //   채움이 비활성 버튼처럼 보였다 — 중립 테두리로 낮춘다(눌리는 건 같다).
                // [CP03 Q3] 최소 52·반경 12·글자 16/700(정밀 §8 상태필/버튼), 높이는 내용만큼 자연 확장.
                style: ctaColor == AppColors.brand
                    ? ElevatedButton.styleFrom(
                        backgroundColor: ctaColor,
                        foregroundColor: AppColors.textOnDark,
                        minimumSize: const Size.fromHeight(ConceptSpace.primaryCtaMinHeight),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      )
                    : ElevatedButton.styleFrom(
                        backgroundColor: AppColors.surface,
                        foregroundColor: ctaColor,
                        minimumSize: const Size.fromHeight(ConceptSpace.primaryCtaMinHeight),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: const BorderSide(color: AppColors.border)),
                        elevation: 0,
                      ),
              ),
            ),
          ],
        ),
      );
  }

  // ── STATE A: 새 확정 미확인 (시안 .hA — 연초록 카드) ───────────
  Widget _buildHeroStateA(BuildContext context, double s, ApplicationModel app) {
    // [R1.2] workDate는 KST calendar date — 기기 timezone으로 읽으면 하루 밀린다.
    final kstDate = FormatHelper.toKstDate(app.workDate);
    final dateStr = '${kstDate.month}월 ${kstDate.day}일';
    final hasTime = app.startTime.isNotEmpty && app.endTime.isNotEmpty;
    // [DU1-F2] 금액 단위 — 저장 wageType 의 기존 라벨(시급/일급). 실수령 새 계산은 하지 않는다.
    // [F293-WAGE-01] 시급 약속은 하루 예상(세전 · 무급 휴게 차감) + 시급 — 이 카드가 보여 주는 app 시각으로 계산.
    final wageType = app.wageType; // 없으면 라벨을 지어내지 않는다
    final wageStr = ExpectedWageText.combined(ExpectedDailyWage.forPromise(
            wageType: wageType, rate: app.wage, startTime: app.startTime,
            endTime: app.endTime, breakMinutes: app.breakMinutes)) ??
        (wageType != null
            ? FormatHelper.formatWageWithType(app.wage, wageType)
            : FormatHelper.formatWage(app.wage));

    return GestureDetector(
      onTap: () async {
        // rootNavigator: true — 탭0 스택 오염 없이 루트 Navigator로 push
        final nav = Navigator.of(context, rootNavigator: true);
        await _markConfirmSeen(app.id);
        if (!mounted) return;
        await nav.push(
            MaterialPageRoute(builder: (_) => const MyApplicationsScreen()));
        if (!mounted) return;
        _rebuildCaches();
        _partSetState(() {});
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(ConceptSpace.cardPadding),
        // [CP03 Q4] 새 확정 약속 — conceptPromise 한 겹. 섹션 제목 `새로 확정된 근무` 는 카드 밖(_buildPriorityCard).
        decoration: ConceptSurface.promise(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 상태 묶음 — `근무 확정` 필(conceptConfirmed, 13/700 #166534) + `근무가 확정됐어요`(13/400). 넘치면 다음 줄·자연 높이.
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: ConceptSurface.confirmed(),
                  child: Text('근무 확정', style: ConceptText.pill(AppColors.successDark)), // #166534
                ),
                Text('근무가 확정됐어요',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w400, height: 1.3, color: AppColors.textSecondary)),
              ],
            ),
            const SizedBox(height: ConceptSpace.promiseChipToBusiness),
            // [CP03 Q5] A 는 모든 폭에서 기존 날짜·시간 선행을 유지한다(DU1 구현69: 320·2.0 에서 긴 사업장명이 시간을 밀었다).
            //   상태 →12→ KST 날짜 14/400 →4→ 시간 28/700 →12→ 사업장 20/700 →4→ 업무 16/400 →4→ 요율 →16→ CTA. 없는 필드는 간격도 없다.
            Text(
                '$dateStr(${const ['월', '화', '수', '목', '금', '토', '일'][kstDate.weekday - 1]})',
                style: ConceptText.meta()),
            if (hasTime) ...[
              const SizedBox(height: 4),
              _promiseTime(app.startTime, app.endTime),
            ],
            const SizedBox(height: ConceptSpace.infoGroupGap),
            // 낱말 단위 줄바꿈(음절 끊김 금지) — '2|공장'·'검|수'(H35-B after r1). 의미 이름은 원문.
            Text(TextLayout.keepWords(app.businessName),
                style: ConceptText.promiseBusiness(), semanticsLabel: app.businessName),
            if (app.selectedWorkType.isNotEmpty) ...[
              const SizedBox(height: ConceptSpace.promiseBusinessToWork),
              Text(TextLayout.keepWords(app.selectedWorkType),
                  style: ConceptText.body(color: AppColors.textSecondary), semanticsLabel: app.selectedWorkType),
            ],
            const SizedBox(height: 4),
            _heroInfoRow(s, Icons.payments_outlined, wageStr),
            const SizedBox(height: ConceptSpace.infoToCta),
            // 주 행동 — 카드 전체가 같은 탭 대상이라 별도 버튼 위젯이 아니라 모양만 준다. 최소 52·반경 12.
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(minHeight: ConceptSpace.primaryCtaMinHeight),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.brand,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text('근무 확인하기', style: ConceptText.button()),
            ),
          ],
        ),
      ),
    );
  }

  /// [DU-VQ-01] 확정 카드 정보 행 — 아이콘 + 글자(넘치면 줄바꿈, 말줄임 없음).
  Widget _heroInfoRow(double s, IconData icon, String text, {bool strong = false}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: 2 * s),
          child: Icon(icon, size: 15 * s, color: AppColors.textSecondary),
        ),
        SizedBox(width: 6 * s),
        Expanded(
          child: Text(text,
              style: TextStyle(
                fontSize: strong ? 14 : 13,
                fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
                color: strong ? AppColors.textPrimary : AppColors.textSecondary,
                height: 1.35,
              )),
        ),
      ],
    );
  }

  // ── 날짜 더보기 — 월간 캘린더 BottomSheet ─────────────────────────
  // 현재 7일 범위 밖의 날짜를 선택할 수 있게 한다.
  // 선택 시: _stripStart = 선택일, _selectedDateChip = 선택일, 캐시 재계산
  Future<void> _showDatePickerSheet(BuildContext context, double s) async {
    final now = _now();
    final today = FormatHelper.toKstDate(now);
    DateTime focusedDay = _selectedDateChip ?? _stripStart;

    await DialogHelper.showSheet<void>(
      context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx2, setSheet) => SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16 * s, 8 * s, 16 * s, 16 * s),
            // [DU191] 큰 글자·좁은 화면에서 시트 내용이 높이를 넘으면 시트 안에서만 세로 스크롤한다(내용·순서·여백·SafeArea 그대로).
            child: SingleChildScrollView(
              child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 핸들 바
                Container(
                  width: 36,
                  height: 4,
                  margin: EdgeInsets.only(bottom: 14 * s),
                  decoration: BoxDecoration(
                    color: AppColors.borderLight,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Text('날짜 선택',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    )),
                SizedBox(height: 8 * s),
                AppCalendar(
                  focusedDay: focusedDay,
                  selectedDay: _selectedDateChip,
                  // [DU193] 시트 세로 스크롤과 겹치지 않게 이 달력은 가로 월 이동만 받는다(세로 drag 는 시트 스크롤로 간다).
                  availableGestures: AvailableGestures.horizontalSwipe,
                  // [DU194 C1] 큰 글자에서 두 자리 날짜가 칸 여백 때문에 줄바뀜·잘리지 않게 이 시트만 칸 여백을 좁힌다(글자 크기 그대로, 보통 배율은 기본 여백).
                  cellMargin: MediaQuery.textScalerOf(ctx2).scale(10) > 15 ? const EdgeInsets.all(1) : null,
                  onDaySelected: (sel, foc) {
                    final selDate = DateTime.utc(sel.year, sel.month, sel.day);
                    if (selDate.isBefore(today)) return; // 과거 선택 불가
                    Navigator.pop(ctx2);
                    // 캘린더에서 선택 → 항상 해당 날짜부터 7일로 범위 이동
                    // (Hero 스트립 직접 탭과 달리 범위 조건 없음)
                    _partSetState(() {
                      _stripStart = selDate;
                      _selectedDateChip = selDate;
                    });
                    _rebuildCaches();
                  },
                  onPageChanged: (foc) => setSheet(() => focusedDay = foc),
                  // [판정286] 공고 점(eventLoader·markerBuilder)을 뺐다 — 날짜를 고르는 시트다(일정 달력 기능은 배정 0).
                  eventLoader: (_) => const [],
                  enabledDayPredicate: (day) =>
                      !DateTime.utc(day.year, day.month, day.day).isBefore(today),
                ),
                // [판정286] `공고 있음` 범례도 함께 뺐다.
                SizedBox(height: 4 * s),
              ],
            ),
            ),
          ),
        ),
      ),
    );
  }

  // ── STATE C: 통합 날짜 영역 (판정285 §3·§4) ───────────────────────
  //   띠(오늘~+6 · 날짜 선택 시트로 옮김) → 범례·날짜 선택/해제 → (미선택) 오늘 정상0 안내 | (선택) 그날 내 일정 → 그날 일자리.
  //   모든 날짜를 고를 수 있다(공고·일정·조회 결과와 무관 — C285-01). 오늘은 외곽선, 자동 선택 0.
  //   같은 날 재탭 = 선택 유지 · `날짜 해제` 로만 해제. 날짜 탭은 쓰기 0(출퇴근·지원 실행 없음) · 자동 스크롤/포커스 이동 0.
  Widget _buildHeroStateC(BuildContext context, double s, ThemeData theme) {
    final stripDays = List.generate(7, (i) => _stripStart.add(Duration(days: i)));
    final selected = _selectedDateChip;
    // [C285-03] 표시 중인 일곱 날 각각의 내 일정 — 점·범례·의미 이름이 같은 결과를 읽는다(선택일 본문도 같은 함수).
    final schedules = {
      for (final d in stripDays) DateTime.utc(d.year, d.month, d.day): _scheduleOn(DateTime.utc(d.year, d.month, d.day)),
    };
    final hasConfirmedInStrip = schedules.values.any((v) => v.confirmed.isNotEmpty);
    final hasPendingInStrip = schedules.values.any((v) => v.pending.isNotEmpty);
    // [판정286] 띠의 공고 수(`N개`) 줄·의미 이름·폭 계산을 뺐다 — 날짜 영역은 내 일정만. 공고는 바로 아래 일자리 섹션.
    const wd = ['월', '화', '수', '목', '금', '토', '일'];
    // [S080 T1 · 판정59] 오늘(KST · 주입 시계) — 오늘 칸은 미선택이면 brand 외곽선 · brand 숫자, 선택이면 기존 채움이 우선한다.
    //   범위(7일) 밖이면 표시하지 않는다(억지 노출 0). 오늘을 자동 선택하지 않는다.
    final todayKst = FormatHelper.toKstDate(_now());
    final todayKey = DateTime.utc(todayKst.year, todayKst.month, todayKst.day);

    // [CP03 Q6] 요일 12/400·숫자 15/700, 주말도 중립색. 선택 = brand 채움 + 흰 숫자, 점·조건부 `N개` 유지.
    //   각 칸 폭 ≥48 이고 실제 배율의 필요 폭만큼 늘린다. 일곱 칸이 들어가면 균등 분배, 넘치면 가로 스크롤.
    final dowStyle = const TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: AppColors.textSecondary);
    const numStyle = TextStyle(fontSize: 15, fontWeight: FontWeight.w700);
    final circleD = 36.0 * s;
    // [판정285 §3] 확정 = successDark · 지원 중 = warningDarkest — 옛 `이번 주 일정`·일정 달력과 같은 범례 색(새 색 0).
    Widget dot(Color c) => Container(
          width: 5 * s,
          height: 5 * s,
          decoration: BoxDecoration(color: c, shape: BoxShape.circle),
        );

    void selectDay(DateTime dayKey) {
      // [판정285 §4] 같은 날을 다시 눌러도 선택을 유지한다(해제는 `날짜 해제`).
      if (_selectedDateChip == dayKey) return;
      _partSetState(() => _selectedDateChip = dayKey);
    }

    Widget cell(DateTime day) {
      final dayKey = DateTime.utc(day.year, day.month, day.day);
      final sch = schedules[dayKey]!;
      final hasConfirmed = sch.confirmed.isNotEmpty;
      final hasPending = sch.pending.isNotEmpty;
      final isSelected = selected == dayKey;
      final isToday = dayKey == todayKey;
      // [판정285 C285-01] 모든 날짜가 선택 가능 — 흐린 숫자(옛 비활성 술어)를 두지 않는다.
      final numColor = isSelected ? AppColors.textOnDark : (isToday ? AppColors.brand : AppColors.textPrimary);
      final dowLabel = wd[day.weekday - 1];
      // 의미 — 전체 날짜·오늘·선택(플래그)·확정/지원 중 존재. [판정286] 공고 수는 날짜 의미에서 뺐다.
      final semLabel = [
        '${day.month}월 ${day.day}일 $dowLabel요일',
        if (isToday) '오늘', // [S080 T1] 날짜 의미에서 한 번만 구별 — 선택 플래그와 합치지 않는다
        if (hasConfirmed) '확정 근무 있음',
        if (hasPending) '지원 중 있음',
      ].join(', ');
      // [CP03 C1] 콜백 하나를 의미 노드(excludeSemantics 바깥)와 GestureDetector 가 함께 쓴다 — 모든 날짜.
      void onCellTap() => selectDay(dayKey);
      return Semantics(
        container: true,
        button: true,
        enabled: true, // [C285-01] 모든 날짜가 선택 가능 — 활성 상태를 의미에도 밝힌다
        selected: isSelected,
        label: semLabel,
        excludeSemantics: true,
        onTap: onCellTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onCellTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: ConceptSpace.minTouch, minHeight: ConceptSpace.minTouch),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(dowLabel, style: dowStyle),
                SizedBox(height: 5 * s),
                // 숫자 상자 = 최소 36*s + 내용(구현100 C100-1). 점은 상자 아래 겹쳐 그린다 — 확정·지원 중이 같은 날이면 둘 다.
                Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.topCenter,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOut,
                      constraints: BoxConstraints(minWidth: circleD, minHeight: circleD),
                      padding: EdgeInsets.symmetric(horizontal: 2 * s),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: isSelected ? AppColors.brand : Colors.transparent,
                      ),
                      // [S080 T1] 미선택 오늘 = brand 외곽선(앞면 장식 — 상자 크기 · 숫자 위치 불변)
                      foregroundDecoration: (isToday && !isSelected)
                          ? BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.brand, width: 1.5))
                          : null,
                      child: Center(
                        widthFactor: 1.0,
                        heightFactor: 1.0,
                        child: Text('${day.day}', style: numStyle.copyWith(color: numColor)),
                      ),
                    ),
                    if (hasConfirmed || hasPending)
                      Positioned(
                        bottom: -8 * s,
                        left: 0,
                        right: 0,
                        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          if (hasConfirmed) dot(AppColors.successDark),
                          if (hasConfirmed && hasPending) SizedBox(width: 3 * s),
                          if (hasPending) dot(AppColors.warningDarkest),
                        ]),
                      ),
                  ],
                ),
                // [판정286] 점이 상자 아래로 8*s 내려온다 — 그 자리만 남긴다(공고 수 줄 없음).
                SizedBox(height: 10 * s),
              ],
            ),
          ),
        ),
      );
    }

    // 칸 필요 폭 — 실제 배율의 숫자(두 자리)·요일·숫자 상자 중 가장 넓은 것, 최소 48.
    double cellNeed() {
      var w = ConceptSpace.minTouch;
      for (final d in stripDays) {
        final candidates = <double>[
          circleD,
          _oneLineWidth(context, '${d.day}', numStyle) + 4 * s,
          _oneLineWidth(context, wd[d.weekday - 1], dowStyle),
        ];
        for (final c in candidates) {
          if (c > w) w = c;
        }
      }
      return w;
    }

    final strip = LayoutBuilder(builder: (context, c) {
      final need = cellNeed();
      if (need * 7 <= c.maxWidth) {
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final d in stripDays) Expanded(child: cell(d)),
        ]);
      }
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final d in stripDays) SizedBox(width: need, child: cell(d)),
        ]),
      );
    });

    // 범례(표시 중인 일곱 날에 실제로 있을 때만) · `날짜 선택`(시트) · `날짜 해제`(선택 중일 때만).
    //   들어가면 한 줄(양 끝), 아니면 자연 줄바꿈 — 글자 축소·말줄임 0.
    const legendStyle = TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: AppColors.textSecondary);
    Widget legendItem(Color c, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
          dot(c),
          const SizedBox(width: 4),
          Text(label, style: legendStyle),
        ]);
    Widget action(String label, VoidCallback onTap) => Semantics(
          // [CP03 C1] 같은 콜백을 의미 노드(독립)와 GestureDetector 에 둔다.
          container: true,
          button: true,
          label: label,
          excludeSemantics: true,
          onTap: onTap,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: ConceptSpace.minTouch, minHeight: ConceptSpace.minTouch),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(label, style: ConceptText.count().copyWith(height: 1.3)),
                if (label == '날짜 선택') const Icon(Icons.chevron_right, size: 18, color: AppColors.brand),
              ]),
            ),
          ),
        );
    final legends = <Widget>[
      if (hasConfirmedInStrip) legendItem(AppColors.successDark, '확정 근무'),
      if (hasPendingInStrip) legendItem(AppColors.warningDarkest, '지원 중'),
    ];
    final actions = <Widget>[
      if (selected != null) action('날짜 해제', () => _partSetState(() => _selectedDateChip = null)),
      action('날짜 선택', () => _showDatePickerSheet(context, s)),
    ];
    // 범례가 없으면 행동만 오른쪽(옛 `날짜 선택` 자리 그대로).
    final belowStrip = legends.isEmpty
        ? Align(alignment: Alignment.centerRight, child: Wrap(spacing: 8, alignment: WrapAlignment.end, children: actions))
        : Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(spacing: 12, runSpacing: 4, children: legends),
              Wrap(spacing: 8, children: actions),
            ],
          );

    // 띠가 오늘에서 옮겨 갔으면(날짜 선택 시트) 범위를 글로 밝힌다 — 월이 바뀌어도 어느 날들인지 알 수 있게.
    final stripEnd = stripDays.last;
    final moved = DateTime.utc(_stripStart.year, _stripStart.month, _stripStart.day) != todayKey;

    // 영역 키 — 시험·캡처가 이 영역만 잰다(동작 없음).
    return Column(
      key: const ValueKey('worker-home-date-area'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader(context, title: '날짜별 일정 · 일자리'),
        const SizedBox(height: ConceptSpace.sectionTitleToCard),
        if (moved) ...[
          Text(
            TextLayout.keepWords('${_stripStart.month}월 ${_stripStart.day}일 – ${stripEnd.month}월 ${stripEnd.day}일'),
            style: ConceptText.meta(),
          ),
          const SizedBox(height: 8),
        ],
        // 그룹 의미 — 각 날짜는 따로 읽힌다(전체 날짜·오늘·선택·확정/지원 중·일자리 수).
        Semantics(
          container: true,
          explicitChildNodes: true,
          label: '날짜별 일정과 일자리',
          child: strip,
        ),
        const SizedBox(height: 8),
        belowStrip,
        if (selected == null && _todayZeroNotice)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(TextLayout.keepWords('오늘 확정된 근무가 없어요'),
                semanticsLabel: '오늘 확정된 근무가 없어요', style: ConceptText.body(color: AppColors.textSecondary)),
          ),
        if (selected == null && _todayPartialNotice)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(TextLayout.keepWords('오늘 일정을 모두 불러오지 못했어요 · 내 일정에서 확인'),
                semanticsLabel: '오늘 일정을 모두 불러오지 못했어요 · 내 일정에서 확인',
                style: ConceptText.body(color: AppColors.textSecondary)),
          ),
        // 선택일 — 그날 내 일정(최대 2) → 그날 일자리 안내 → 「M월 D일 일자리 보기」(항상).
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          child: selected != null ? _selectedDayPanel(context, s, selected) : const SizedBox.shrink(),
        ),
      ],
    );
  }

  /// [판정285 §4 B(a)] 선택일 인라인 — 「M월 D일 내 일정」 최대 2건(확정 먼저 · 시각순 · 상태/시간/사업장) ·
  ///   더 있으면 `외 N건` + 「내 일정에서 보기」. [판정286] 그날 일자리 안내·버튼은 일자리 섹션으로 옮겼다.
  ///   로딩/실패/일부만 읽음은 0 으로 말하지 않는다 — 일정 조회 상태만 말한다(공고 상태는 일자리 섹션).
  Widget _selectedDayPanel(BuildContext context, double s, DateTime day) {
    final md = '${day.month}월 ${day.day}일';
    final sch = _scheduleOn(day);
    final entries = [...sch.confirmed, ...sch.pending];
    // [PERF-P1] '불러오는 중'은 첫 1라운드 전뿐이다 — 재조회 중에는 마지막 성공 값으로 그대로 말한다.
    final appsUnknown = !_mainRoundDone || (_homeLoadFailed && _applications.isEmpty);
    final appsStale = _mainRoundDone && _homeLoadFailed && _applications.isNotEmpty;
    final appsPartial = _mainRoundDone && !_homeLoadFailed && _applicationsMaybePartial;
    final infoStyle = ConceptText.body(color: AppColors.textSecondary);

    void openSchedule() {
      final scope = UserTabScope.of(context);
      // [판정285 §4] 선택일의 월·날짜·당일 목록 + 상태 필터 ALL 로 — 홈 Navigator 에 일정 화면을 쌓지 않는다(탭 전환).
      final go = scope?.switchToScheduleDate;
      if (go != null) {
        go(day);
      } else {
        scope?.switchToTab(2);
      }
    }

    Widget link(String label) => Semantics(
          container: true,
          button: true,
          label: label,
          excludeSemantics: true,
          onTap: openSchedule,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: openSchedule,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: ConceptSpace.minTouch, minHeight: ConceptSpace.minTouch),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: Text(TextLayout.keepWords(label), style: ConceptText.count().copyWith(height: 1.3))),
                const Icon(Icons.chevron_right, size: 18, color: AppColors.brand),
              ]),
            ),
          ),
        );

    String statusOf(ApplicationModel a) => switch (a.status) {
          AppStatus.confirmed || AppStatus.contractPending =>
          StatusPresentations.ofApplication(a.status, audience: StatusAudience.worker).label,
          _ => '지원 중',
        };
    Widget entry(ApplicationModel a) {
      final isPending = a.status == AppStatus.pending;
      final time = (a.startTime.isNotEmpty && a.endTime.isNotEmpty) ? '${a.startTime}–${a.endTime}' : null;
      final place = [
        if (a.businessName.isNotEmpty) a.businessName,
        if (a.selectedWorkType.isNotEmpty) a.selectedWorkType,
      ].join(' · ');
      final status = statusOf(a);
      return Semantics(
        container: true,
        label: [status, if (time != null) time, if (place.isNotEmpty) place].join(', '),
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: EdgeInsets.only(top: 7 * s, right: 8),
              child: Container(
                width: 6 * s,
                height: 6 * s,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  // presentation-ok: 일정 목록 점 색(대기=주의 · 확정=성공) — 이름은 바로 옆 statusOf 가 표에서 가져온다
                  color: isPending ? AppColors.warningDarkest : AppColors.successDark,
                ),
              ),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  TextLayout.keepWords([status, if (time != null) time].join(' · ')),
                  style: ConceptText.body().copyWith(fontWeight: FontWeight.w700),
                ),
                if (place.isNotEmpty)
                  Text(TextLayout.keepWords(place), style: ConceptText.body(color: AppColors.textSecondary)),
              ]),
            ),
          ]),
        ),
      );
    }

    final children = <Widget>[
      Text(TextLayout.keepWords('$md 내 일정'), semanticsLabel: '$md 내 일정', style: ConceptText.taskTitle()),
    ];
    if (appsUnknown) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          TextLayout.keepWords(!_mainRoundDone ? '일정을 불러오고 있어요' : '일정을 불러오지 못했어요'),
          style: infoStyle,
        ),
      ));
      if (_mainRoundDone) children.add(link('내 일정에서 보기'));
    } else {
      if (entries.isEmpty && (appsStale || appsPartial)) {
        // [판정287 C287-01] 일부만 읽음(200 건 상한) · 이전 목록 잔존(재조회 실패)에서 그날 0 은 '없다'가 아니라 '모른다'.
        children.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(TextLayout.keepWords('이 날짜 일정을 모두 불러오지 못했어요'), style: infoStyle),
        ));
      } else if (entries.isEmpty) {
        // 정상 조회 · 전량(상한 미만)일 때만 정상 0 을 말한다.
        children.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(TextLayout.keepWords('이 날짜 일정이 없어요'), style: infoStyle),
        ));
      } else {
        for (final a in entries.take(2)) {
          children.add(entry(a));
        }
        if (entries.length > 2) {
          children.add(Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('외 ${entries.length - 2}건', style: infoStyle),
          ));
        }
      }
      // 읽은 일정이 있을 때만 최신/일부 고지를 덧붙인다(그날 0 이면 위 미확인 안내가 이미 말했다).
      if (entries.isNotEmpty && (appsStale || appsPartial)) {
        children.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            TextLayout.keepWords(appsStale
                ? '최신 일정이 아닐 수 있어요'
                : '일정을 일부만 불러왔어요'),
            style: infoStyle,
          ),
        ));
      }
      if (entries.isNotEmpty || appsStale || appsPartial) children.add(link('내 일정에서 보기'));
    }

    // [판정286] 그날 일자리 안내·「M월 D일 일자리 보기」는 바로 아래 일자리 섹션 한 곳으로 옮겼다(날짜 영역 = 내 일정만).
    return Padding(
      padding: const EdgeInsets.only(top: ConceptSpace.infoGroupGap),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }

  // ── 지원 현황 (시안 .sec 지원현황) ──────────────────────────────
  /// [PREDEVICE-WORKER-ERROR-NOT-ZERO] ERROR — 0건이 아니라 모르는 상태.
  /// [E1-HOME-FIRST-ENTRY] 아직 읽지 않았다 — 자리를 지키되 숫자를 말하지 않는다.
  ///
  ///   `_buildPriorityCard` 의 로딩 skeleton 과 같은 관용구다(회색 블록).
  ///   문구를 쓰지 않는 이유: "불러오는 중" 도 하나의 주장인데, 이 창은
  ///   보통 1 초 미만이라 깜빡임만 남는다.
  Widget _applicationStatusSkeleton(double s) {
    return Container(
      width: double.infinity,
      height: 92 * s,
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(12),
      ),
    );
  }

  Widget _applicationStatusErrorCard(double s) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(vertical: 24 * s, horizontal: 16 * s),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Icon(Icons.cloud_off_rounded, color: AppColors.textHint, size: 32 * s),
          SizedBox(height: 8 * s),
          Text(
            '지원 현황을 불러오지 못했어요',
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 4 * s),
          Text(
            // [DU472] B(320 · 2.0)에서 '주세 / 요'로 끊겼다 — 낱말 사이에서만 줄바꿈(읽기는 원문).
            TextLayout.keepWords('잠시 후 다시 시도해 주세요'),
            semanticsLabel: '잠시 후 다시 시도해 주세요',
            // [DU470] textHint(grey400 · 1.88) → textTertiary(보조 안내 · 화면 바탕 위 4.90).
            style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 4 * s),
          // [CP03] 실제 재조회 행동 — receiver 최소 48(정밀 §8). 문구·목적지(_loadHomeData) 그대로.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _loadHomeData,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: ConceptSpace.minTouch, minHeight: ConceptSpace.minTouch),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                // [DU306 §12.2] 재시도 = 일반 진행 행동 → brand(infoDark 대신). receiver 48·목적지 그대로.
                Text(
                  '다시 시도',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.brand,
                  ),
                ),
                SizedBox(width: 3 * s),
                Icon(Icons.refresh_rounded,
                    size: 15 * s, color: AppColors.brand),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  /// [PREDEVICE-WORKER-ERROR-NOT-ZERO] PARTIAL — 보여 주는 값이 최신이 아니다.
  // [DU306 Standards §12.2] 부분 실패(이전 값 표시) = 작은 주의 표시 + 중립 설명 + brand 재시도.
  //   주황 바탕(warning .10)·주황 `다시 시도`(흰 바탕 대비 낮음)를 걷고 중립 바탕(background)으로 낮춘다.
  //   주의 아이콘(warning)은 작은 상태 표시로 남긴다. 띠 전체 탭 receiver 최소 48(글자 확대 시 자연 높이).
  Widget _staleNotice(double s) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _loadHomeData,
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: ConceptSpace.minTouch),
        padding: EdgeInsets.symmetric(vertical: 9 * s, horizontal: 12 * s),
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(children: [
          Icon(Icons.cloud_off_rounded, size: 15 * s, color: AppColors.warning),
          SizedBox(width: 7 * s),
          const Expanded(
            child: Text(
              WorkerCopyText.staleShown,
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          ),
          SizedBox(width: 6 * s),
          Text(
            '다시 시도',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.brand,
            ),
          ),
        ]),
      ),
    );
  }

  Widget _buildApplicationStatus(BuildContext context, double s) {
    // 3-column 통계
    final pendingCount = _cachedPendingCount;
    final confirmedCount = _cachedConfirmedCount;
    final resultWaitCount = _cachedContractPendingCount;
    // 최근 2건 지원서
    final recent = _cachedRecentApplications.take(2).toList();

    return Container(
      color: AppColors.surface,
      // [CP03 Q9] 좌우 화면 여백만 — 섹션 사이 24 는 본문 리듬이 맡는다.
      padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 섹션 헤더 — `내 지원 현황` + `전체 보기`(꺾쇠 아이콘 1개, receiver 48). 목적지 그대로.
          _sectionHeader(
            context,
            title: '내 지원 현황',
            actionText: '전체 보기',
            onAction: () => Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute(builder: (_) => const MyApplicationsScreen())),
          ),
          const SizedBox(height: ConceptSpace.sectionTitleToCard),
          // [PREDEVICE-WORKER-ERROR-NOT-ZERO] ERROR를 먼저 가른다.
          //   조회에 실패하고 보여 줄 것이 하나도 없을 때 "아직 지원한 일자리가
          //   없어요"라고 말하면 거짓말이 된다. 0건이 아니라 모르는 상태다.
          // [E1-HOME-FIRST-ENTRY] LOADING 을 **먼저** 가른다.
          //   예전에는 `_isLoadingData` 가 true 여도 들고 있는 지원서가
          //   없으면 아래 `else` 로 떨어져 `검토중 0 · 확정 0` 을 자신 있게
          //   그렸다. 아직 읽지 않은 것은 0 건이 아니다.
          if (_isLoadingData && _applications.isEmpty) ...[
            _applicationStatusSkeleton(s),
          ] else if (_homeLoadFailed && _applications.isEmpty && !_isLoadingData) ...[
            _applicationStatusErrorCard(s),
          ] else if (_applications.isEmpty && !_isLoadingData) ...[
            Container(
              width: double.infinity,
              // [DU1 구현98] 아래 여백 24 → 10: 링크 receiver(48)의 아래 여유가 시각 여백을 대신한다(위 주석).
              padding: EdgeInsets.fromLTRB(16 * s, 24 * s, 16 * s, 10 * s),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  Icon(Icons.search_rounded,
                      color: AppColors.textHint, size: 32 * s),
                  SizedBox(height: 8 * s),
                  Text('아직 지원한 일자리가 없어요',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textSecondary,
                      ),
                      textAlign: TextAlign.center),
                  SizedBox(height: 4 * s),
                  // [DU1 구현98 S080 V6·V9] 설명 textHint(#BDBDBD, 화면 바탕 1.75:1 — 실측) → textSecondary.
                  //   탐색 링크 infoDark(#1976D2, 4.30:1) → 같은 홈의 다른 링크(`날짜 더보기`·`전체보기`)와 같은 brand.
                  //   링크 문구·목적지(일자리 탭)·행동 있는 빈 안내라는 역할은 그대로다.
                  Text('원하는 날짜의 일자리를 찾아보세요',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                      textAlign: TextAlign.center),
                  // [DU1 구현98 S080 R] 링크의 실제 receiver 가 글자 높이뿐이었다(실측 105.2×19.0) → 바깥 receiver 높이 48.
                  //   보이는 글자 위치가 거의 그대로이도록 위 간격 14 → 4, 카드 아래 안쪽 여백 24 → 10 으로 receiver 의
                  //   위아래 여유(각 ~14.5)를 흡수한다. 목적지·문구·누르는 동작은 그대로다.
                  SizedBox(height: 4 * s),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => UserTabScope.of(context)?.switchToTab(1),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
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
            ),
          ] else ...[
          // PARTIAL — 직전 데이터는 있으나 마지막 조회가 실패했다.
          //   숫자를 지우면 실수입/지원이 사라진 것처럼 보이므로 그대로 두되,
          //   지금 보는 것이 최신이 아닐 수 있다는 사실을 함께 말한다.
          if (_homeLoadFailed) ...[
            _staleNotice(s),
            SizedBox(height: 10 * s),
          ],
          // 3열 통계 (시안 .app-summary) — [CP03 Q9] 지원 현황 3칸 요약만 conceptRaised(한 겹). 집계·분기 그대로.
          Container(
            decoration: ConceptSurface.raised(),
            padding: EdgeInsets.symmetric(vertical: 12 * s),
            // [DU424 V-c] 세 칸 숫자의 윗선을 맞춘다 — 기본 가운데 정렬이면 라벨이 두 줄인 칸(계약 대기 · 큰 글자)만
            //   숫자가 위로 밀렸다(B 320×640@2.0 에서 17px). 라벨 · 숫자 · 집계 · 구분선 크기는 그대로다.
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _statCell(s, '$pendingCount', '검토 중', null),
              Container(width: 1, height: 36 * s, color: AppColors.borderLight),
              _statCell(s, '$confirmedCount', '확정', AppColors.successDark),
              Container(width: 1, height: 36 * s, color: AppColors.borderLight),
              _statCell(s, '$resultWaitCount', '계약 대기', AppColors.warningDark),
            ]),
          ),
          if (recent.isNotEmpty) ...[
            SizedBox(height: 12 * s),
            // 최근 2건 앱 행 (시안 .app-rows)
            Column(
              children: recent.asMap().entries.map((entry) {
                final i = entry.key;
                final app = entry.value;
                // [12-06 N3 · 실기기2] 상태 이름·색 = 내 지원 목록과 같은 근로자 표(맥락 이름 포함). 예전 자체 3분기는
                //   확정·대기 밖을 전부 '기타'로 접어 취소된 지원이 '기타'로 보였다. 가드: test/home_recent_status_table_test.dart.
                final st = StatusPresentations.ofWorkerApplication(app, _now());
                final badgeText = st.short;
                final badgeBg = st.bg;
                final badgeFg = st.fg;
                final hasTime = app.startTime.isNotEmpty && app.endTime.isNotEmpty;

                return Padding(
                  padding: EdgeInsets.only(bottom: i < recent.length - 1 ? 8 * s : 0),
                  child: Container(
                    padding: EdgeInsets.all(11 * s),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Row(children: [
                      // 아이콘 (시안 .ar-ico)
                      Container(
                        width: 36 * s, height: 36 * s,
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Icon(Icons.work_outline_rounded,
                            color: AppColors.textSecondary, size: 18 * s),
                      ),
                      SizedBox(width: 10 * s),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              app.selectedWorkType.isNotEmpty
                                  ? '${app.businessName} · ${app.selectedWorkType}'
                                  : app.businessName,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            SizedBox(height: 1 * s),
                            // [DU194 C4] 날짜·시작/종료 시각 전문 — 말줄임 없이 날짜 뒤와 '–' 뒤에서만 줄바꿈(보이는 글자는 같다)
                            Text(
                              hasTime
                                  ? '${TextLayout.keepWords(FormatHelper.formatDateCompact(app.workDate))}  ${TextLayout.unit('${app.startTime} –')} ${TextLayout.unit(app.endTime)}'
                                  : TextLayout.keepWords(FormatHelper.formatDateCompact(app.workDate)),
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: 8 * s),
                      // 배지 (시안 .badge)
                      Container(
                        padding: EdgeInsets.symmetric(
                            horizontal: 9 * s, vertical: 3 * s),
                        decoration: BoxDecoration(
                          color: badgeBg,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(badgeText,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: badgeFg,
                            )),
                      ),
                    ]),
                  ),
                );
              }).toList(),
            ),
          ],
          ],  // else ...[] 닫힘
        ],
      ),
    );
  }

  // 3열 통계 셀
  Widget _statCell(double s, String value, String label, Color? color) {
    return Expanded(
      child: Column(children: [
        Text(value,
            style: AppTextStyles.statNumber(color: color)),
        SizedBox(height: 2 * s),
        Text(TextLayout.keepWords(label),
            semanticsLabel: label,
            textAlign: TextAlign.center,
            style: AppTextStyles.statLabel()),
      ]),
    );
  }
}
