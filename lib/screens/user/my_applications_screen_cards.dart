part of 'my_applications_screen.dart';

// 내 지원 화면 — 지원 카드·삭제 카드·날짜/D-day/급여 행·상태 배지. my_applications_screen.dart 에서 나눔(동작 동일).
extension _MyApplicationsCards on _MyApplicationsScreenState {
  Widget _buildApplicationCard(_ApplicationWithTO item) {
    final app = item.application;
    final to  = item.to;

    // TO 소프트 삭제 / 하드 삭제 카드
    // 확정·계약 진행 중이면 공고를 못 읽어도(비공개·삭제·권한 거절·네트워크 실패) **본인 약속 카드**로 남긴다 —
    //   약속값은 지원서·연결 계약(이미 읽은 것)에서 온다. 대기·거절·취소는 예전 삭제 카드 그대로.
    final toUnavailable = to == null || to.isSoftDeleted;
    if (toUnavailable && !AppStatus.confirmedStatuses.contains(app.status)) {
      return _buildDeletedCard(app, to);
    }
    final toLoadFailed = to == null && app.toId != null && _toLoadFailedIds.contains(app.toId);
    // 권한 거절 — 지금 볼 수 없다는 사실만(복구 약속 · 영구 단정 0).
    final toDenied = to == null && app.toId != null && _toDeniedIds.contains(app.toId);

    final contract   = _contractMap[app.id];
    // [DEVICE-MISMATCH-FIX] 근태가 노쇼·결근으로 마감된 근무는 지원서 상태
    //   (계약 진행 중·확정)보다 그 결말을 먼저 말한다.
    final statusInfo = _attendanceStatusInfo(app) ??
        _statusInfo(app.status, app: app);
    final now        = _now();

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          // [N5] 공고를 못 읽으면 공고 상세로 가지 않는다(빈 상세 · 다른 공고 값으로 채우기 0) — 카드 안 계약·근태 행동은 그대로.
          onTap: toUnavailable
              ? null
              : () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => JobPostingScreen(
                to: to,
                workDetails: to.workDetails,
                myApplication: app,
                myContract: contract,
              ),
            ),
          ).then((changed) {
            if (changed == true && mounted) _loadApplications();
          }),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.grey200),
              boxShadow: [
                BoxShadow(
                  color: AppColors.grey300.withValues(alpha: 0.3),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
              color: AppColors.textOnDark,
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── 1행: 사업장명 + 상태 배지 ──────────────────────
                // 사업장 이름 = 필수 식별(보조 14) — 말줄임 없이 낱말 사이에서만 줄바꿈 · 한 줄에 둘이 안 들어가면 배지가 이름 아래로(Wrap).
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    KeepWordsText(app.businessName, style: AppTextStyles.roleSupport()),
                    _buildStatusBadge(statusInfo),
                  ],
                ),
                const SizedBox(height: 4),

                // ── 2행: 업무명 (TO 제목) ────────────────────────────
                // [DU556] 카드 제목 17/1.3/700 — 일자리 이름도 식별이라 말줄임 없이 낱말 단위로.
                KeepWordsText(
                    toUnavailable
                        ? (app.toTitle.trim().isNotEmpty ? app.toTitle : '공고 제목 확인 필요')
                        : to.title,
                    style: AppTextStyles.roleCardTitle()),
                if (toUnavailable) ...[
                  const SizedBox(height: 4),
                  KeepWordsText(
                    toDenied
                        ? '현재 이 공고를 볼 수 없어요 · 내 근무 약속은 그대로예요'
                        : toLoadFailed
                            ? '공고 정보를 불러오지 못했어요(연결 문제 등) · 새로고침하면 다시 시도해요 · 내 근무 약속은 그대로예요'
                            : '공고가 삭제되어 공고 상세는 볼 수 없어요 · 내 근무 약속은 그대로예요',
                    style: AppTextStyles.roleSupport(color: AppColors.textSecondary),
                  ),
                ],
                const SizedBox(height: 8),

                // ── 3행: 날짜·시간 ────────────────────────────────────
                _buildDateTimeRow(app, toUnavailable ? null : to, now: now),
                const SizedBox(height: 4),

                // ── 4행: 급여 ─────────────────────────────────────────
                _buildWageRow(app),

                // [CROSS-DOMAIN-R5.3E.2] 이 확정에 근무 변경 제안이 와 있는가.
                //   확정 표시는 그대로 둔다 — 아직 바뀐 것이 없기 때문이다.
                //   제안은 카드 아래에 별도 줄로 붙는다.
                _buildReassignmentBanner(app),

                // [R7-CONTRACT-PERIOD-DISCLOSURE] 지원 당시 본 종료일과
                //   적용된 종료일이 다르면 그 사실을 당사자에게 말한다.
                //
                //   서버는 확정할 때 이미 이것을 알고 저장했고, 관리자에게는
                //   알려 주면서 "지원자에게 안내가 필요할 수 있습니다" 라고
                //   적어 뒀다. 그런데 지원자 쪽 reader 가 하나도 없었다 —
                //   날짜가 바뀐 당사자만 그 사실을 몰랐다.
                //
                //   공고의 **현재** 종료일을 쓰지 않는다. 지원서에 남은
                //   snapshot 만 본다 — 공고가 나중에 수정돼도 그 사람의
                //   약속은 그때 그대로다.
                PeriodRevisionNoticeCard(
                  disclosure: PeriodRevisionDisclosure.of(app),
                ),

                // ── 장기 공고 전용 섹션 ───────────────────────────────
                if (app.isLongTermApplication &&
                    AppStatus.confirmedStatuses.contains(app.status)) ...[
                  _buildLongTermStatusSection(app),
                  _buildInterimSettlementButton(app),
                  // [DEFERRED-RESIGN] 퇴사 신청이 없거나 거절된 상태 + CANCELED 아직 아닌 경우만 버튼 표시
                  // APPROVED 상태여도 status!=CANCELED이면 D+1까지 고용 유지 → 버튼 숨김
                  if ((app.resignStatus == null ||
                       app.resignStatus == AppStatus.rejected) &&
                      app.status != AppStatus.canceled)
                    _buildResignButton(app),
                ],

                // ── 구분선 + 컨텍스트 행 ─────────────────────────────
                // [DU556] 묶음 사이 12(§5 출발값).
                // [12-06 N3] 할 말이 없는 맥락 줄(빈 위젯)이면 구분선도 그리지 않는다 — 빈 줄 위 선만 남지 않게.
                ...() {
                  final ctxRow = _buildContextRow(app, contract, now: now);
                  if (ctxRow is SizedBox && ctxRow.width == 0 && ctxRow.height == 0) return const <Widget>[];
                  return <Widget>[
                    const SizedBox(height: 12),
                    Container(height: 1, color: AppColors.grey100),
                    const SizedBox(height: 12),
                    ctxRow,
                  ];
                }(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ─── 삭제된 공고 카드 (간소화) ─────────────────────────────────────────────

  Widget _buildDeletedCard(ApplicationModel app, TOModel? to) {
    // 못 읽은 것과 없어진 것을 가른다.
    final loadFailed =
        to == null && app.toId != null && _toLoadFailedIds.contains(app.toId);
    // 권한 거절 — 지원서에 남은 값(제목 · 근무일 · 시간 · 사업장 · 상태)으로 이력을 보이고,
    //   '지금 볼 수 없다'는 사실만 말한다(새로고침 약속 · 영구 단정 0).
    final denied =
        to == null && app.toId != null && !loadFailed && _toDeniedIds.contains(app.toId);
    final isDeleted = to == null && !loadFailed && !denied;
    final statusInfo = _statusInfo(app.status, app: app);
    // [DU462] B(320 · 2.0)에서 제목이 '공고 정보를 불…'로 잘리고 부제가 '지원 검 / 토 중'으로 끊겼다 —
    //   말줄임 대신 낱말 사이에서만 줄바꿈(제목 keepWords · 부제 phrases · 읽기는 원문).
    final titleText = denied
        ? (app.toTitle.trim().isNotEmpty ? app.toTitle : '공고 제목 확인 필요')
        : loadFailed
            ? '공고 정보를 불러오지 못했어요'
            : (to == null ? '삭제된 공고' : to.title);
    final dateText = denied ? _dateTextOf(app, null) : null;
    final subText = '${app.businessName} · ${statusInfo.label}'
        '${isDeleted ? ' · 공고 삭제됨' : ''}'
        '${loadFailed ? ' · 새로고침하면 다시 보여요' : ''}'
        '${denied ? ' · 현재 이 공고를 볼 수 없어요' : ''}';

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.grey50,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.grey200),
        ),
        child: Row(children: [
          Icon(Icons.info_outline, color: AppColors.grey400, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                TextLayout.keepWords(titleText),
                semanticsLabel: titleText,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  // [DU462] grey600(grey50 위 4.41) → textSecondary — 제목 textSecondary · 부제 textTertiary 위계.
                  color: AppColors.textSecondary,
                ),
              ),
              if (dateText != null) ...[
                const SizedBox(height: 2),
                Text(
                  TextLayout.phrases(dateText),
                  semanticsLabel: dateText,
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ],
              const SizedBox(height: 2),
              Text(
                TextLayout.phrases(subText),
                semanticsLabel: subText,
                // [DU461] 부제 grey400(grey50 위 1.79) → textTertiary(같은 화면 카드 보조 줄 · DU459).
                style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  // ─── 날짜·시간 행 ────────────────────────────────────────────────────────────

  /// 날짜·시간 글 — 카드 날짜 줄과 [F318] 권한 거절 간소 카드가 같은 식을 쓴다([to] 가 null 이면 지원서 값만).
  static String _dateTextOf(ApplicationModel app, TOModel? to) {
    if (app.isLongTermApplication) {
      // [N5] 공고를 못 읽으면 지원서 값만(공고 현재 기간으로 보충하지 않는다).
      final start = app.desiredStartDate ?? to?.startDate ?? app.workDate;
      final end   = app.actualResignDate ?? app.workEndDate ?? to?.endDate;
      return end != null
          ? '${FormatHelper.formatDateCompact(start)} ~ ${FormatHelper.formatDateCompact(end)}'
          : FormatHelper.formatDateLong(start);
    }
    // [R1.2] workDate = 사업장 운영 날짜(KST calendar date).
    //   _mdFmt/weekday는 기기 timezone을 따라 UTC 기기에서 하루 전으로 표시됐다.
    final dt  = app.workDate;
    final time = (app.startTime.isNotEmpty && app.endTime.isNotEmpty)
        ? ' · ${app.startTime}~${app.endTime}'
        : '';
    return '${FormatHelper.formatDateKorean(dt)}$time';
  }

  Widget _buildDateTimeRow(ApplicationModel app, TOModel? to, {required DateTime now}) {
    final dateText = _dateTextOf(app, to);

    // D-day 배지 (장기 공고 + 확정)
    final effectiveEnd = app.isLongTermApplication
        ? (app.actualResignDate ?? app.workEndDate ?? to?.endDate)
        : null;

    return Row(
      children: [
        const Icon(Icons.calendar_today_outlined,
            size: 13, color: AppColors.grey500),
        const SizedBox(width: 4),
        // [E2-NARROW] 근무 시각은 사실이라 자르지 않는다 — 320dp × 1.3 에서
        //   `14:00~1…` 로 종료 시각이 사라졌다. 좁으면 다음 줄로 흐른다
        //   (`14:00~15:00` 은 공백이 없어 한 덩어리로 넘어간다).
        Flexible(
          child: Text(
            dateText,
            style: AppTextStyles.roleBody(),
          ),
        ),
        if (app.isLongTermApplication &&
            AppStatus.confirmedStatuses.contains(app.status) &&
            effectiveEnd != null) ...[
          const SizedBox(width: 6),
          _buildDdayBadge(effectiveEnd, now: now),
        ],
      ],
    );
  }

  Widget _buildDdayBadge(DateTime endDate, {required DateTime now}) {
    final end       = FormatHelper.toKstDate(endDate);
    final todayOnly = FormatHelper.toKstDate(now);
    final remaining = end.difference(todayOnly).inDays;

    final String label;
    final Color  color;
    // [DU477] 글자는 진한 짝(면 · 테두리는 color 그대로). 이전에는 글자도 color 라 10% 면 위 1.99–3.23 이었다.
    final Color  ink;
    // [F318 D-2 · 감사318 §4] 숫자는 **종료일까지** 남은 날이다(시작일 아님) — 글에 '종료'를 붙여 뜻을 밝힌다.
    //   계산 · 분기 · 색 · 기준일(종료 KST 날짜 − 오늘 KST 날짜)은 그대로다. 만료 글도 그대로.
    if (remaining < 0)       { label = '만료';        color = AppColors.grey500; ink = AppColors.textSecondary; }
    else if (remaining == 0) { label = '오늘 종료';    color = AppColors.error;   ink = AppColors.errorDark; }
    else if (remaining <= 7) { label = '종료 D-$remaining'; color = AppColors.error;   ink = AppColors.errorDark; }
    else if (remaining <= 14){ label = '종료 D-$remaining'; color = AppColors.warning; ink = AppColors.warningDark; }
    // [DU575] 정상 남은 기간(>14일)은 중립 grey500 10% 면(= grey100) · textSecondary 글(판정139 §4 544-4) — 임박 · 오늘 · 만료 분기와 숫자 · 기준일 그대로.
    else                     { label = '종료 D-$remaining'; color = AppColors.grey500; ink = AppColors.textSecondary; }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(label, style: AppTextStyles.roleBadge(color: ink)),
    );
  }

  // ─── 급여 행 ──────────────────────────────────────────────────────────────────

  Widget _buildWageRow(ApplicationModel app) {
    final wageLabel = _expectedLine(app) ??
        // 누락 단가(모델 0)는 '급여 확인 필요'(큰 '0원' 금지).
        (app.wageTypeLabel.isNotEmpty
            ? '${app.wageTypeLabel} ${ExpectedWageText.rawWage(app.wage)}'
            : ExpectedWageText.rawWage(app.wage));
    // [DU556] 목록 급여 18/1.3/700/0(음수 자간 없음) — 색은 이 화면 급여 강조 brand 그대로(판정 필요 · R-6 textPrimary 대안).
    return Text(wageLabel, style: AppTextStyles.roleListValue().copyWith(color: AppColors.brand));
  }

  // ─── 상태 배지 ───────────────────────────────────────────────────────────────

  Widget _buildStatusBadge(_StatusInfo info) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: info.bgColor,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(info.label, style: AppTextStyles.roleBadge(color: info.color)),
    );
  }

  // ─── 컨텍스트 행 ─────────────────────────────────────────────────────────────
  // 현재 상태에서 사용자가 다음에 알아야 할 정보 1가지 + 필요 시 액션
}

/// [F293-WAGE-01] 지원 약속(금액·유형·휴게) + 이 카드가 보여 주는 지원서 시각으로 하루 예상 한 줄. 시급이 아니면 null.
///   약속 휴게 null 은 모름 → '예상 금액 확인 필요'(임의 0 금지).
String? _expectedLine(ApplicationModel a) =>
    ExpectedWageText.combined(ExpectedDailyWage.forPromise(
        wageType: a.wageType,
        rate: a.wage,
        startTime: a.startTime,
        endTime: a.endTime,
        breakMinutes: a.breakMinutes));
