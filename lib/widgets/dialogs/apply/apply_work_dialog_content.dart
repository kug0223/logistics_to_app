part of 'apply_work_dialog.dart';

// 지원 대화상자 — 본문·단일 공고·날짜 정보·겹침 경고·장기 달력 구역·범례·묶음 공고 본문. apply_work_dialog.dart 에서 나눔(동작 동일).
extension _ApplyWorkContent on _ApplyWorkDialogState {
  Widget _buildContent(BuildContext context, ThemeData theme) {
    if (_isGroupTO) {
      return _buildGroupTOContent(context, theme);
    } else {
      return _buildSingleTOContent(context, theme);
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 단일/장기 TO 내용
  // ═══════════════════════════════════════════════════════════

  Widget _buildSingleTOContent(BuildContext context, ThemeData theme) {
    return SingleChildScrollView(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 캘린더(장기) / 날짜 카드(단기)
          if (_isLongTerm) ...[
            _buildLongTermCalendarSection(context, theme),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          ] else ...[
            _buildSingleDateInfo(context, theme),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          ],

          // 내 확정 스케줄 경고 - 캘린더 아래로 (장기공고는 ConflictWarningBox에서 표시하므로 제외)
          if (_myConfirmedSchedules.isNotEmpty && !_isLongTerm)
            _buildMyScheduleWarning(context, theme),

          // 업무 선택 섹션 + 상세보기 버튼
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: _buildSectionTitle(context, '업무 선택')),
              // ✅ 상세보기 버튼 추가
              // [DU273] 대표색 10% 면·선 칩(터치 약 28) → 공용 TextButton.icon(대표색 글자·48)
              TextButton.icon(
                onPressed: () => _goToJobPosting(widget.mainTO, widget.workDetails),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  textStyle: ResponsiveHelper.smallStyle(context, fontWeight: FontWeight.w600),
                ),
                icon: Icon(Icons.visibility_outlined, size: ResponsiveHelper.iconSize(context, 14)),
                label: const Text('상세보기'),
              ),
            ],
          ),
          
          // ✅ 장기공고 + 출퇴근 기록 있으면 안내
          if (_isLongTerm && _hasAttendanceIds.isNotEmpty) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
              // [DU273] 선 제거·radius 12, 글자 infoDark(4.03) → infoDeep
              decoration: BoxDecoration(
                color: AppColors.infoBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: ResponsiveHelper.iconSize(context, 16),
                    color: AppColors.infoDark,
                  ),
                  SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                  Expanded(
                    child: Text(
                      '출퇴근 기록이 있어 취소할 수 없어요.\n퇴사는 내 스케줄 > 고정근무 관리에서 요청해 주세요.',
                      style: ResponsiveHelper.smallStyle(context, color: AppColors.infoDeep),
                    ),
                  ),
                ],
              ),
            ),
          ],
          
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          
          ...widget.workDetails.map((work) {
            // 관계 판정은 공용 resolver 한 곳이 한다.
            //   예전에는 `_makeWorkKey` 로 캐시를 뒤졌고, 그 dateKey 가
            //   **로컬** `DateTime(...)` 이라 적재 키(utc)와 달라 조회가 늘
            //   빗나갔다 — 이미 지원한 업무에도 `지원` 버튼이 떴다.
            final match = _relationAt(
              toId: widget.mainTO.id,
              dateKey: _appsDateKey(widget.mainTO.date),
              slotId: widget.slotId,
              work: work,
            );
            final application = match.application;

            // [DU280] 희망 시작일 미선택은 '시간 충돌'이 아니다 — 고르면 풀리는 준비 단계다(사용자 2026-11-10 결정).
            //   충돌 유무와 상관없이 같은 모양: 배지는 업무 상태 그대로, '지원'은 누를 수 없고 중립 안내(applyGuidance).
            //   '시간충돌'(blocked)은 피할 수 없는 겹침 — 기간 안에 고를 수 있는 시작일이 하나도 없을 때만 남긴다.
            //   (이전: 충돌 있음 + 미선택이면 blocked '희망 시작일을 먼저 선택해주세요' → 카드가 '시간충돌'·'불가'를 붙였고,
            //    충돌 없음 + 미선택이면 '지원'이 살아 있다가 누르면 토스트였다.)
            final noStartPossible = _isLongTerm &&
                _desiredStartDate == null &&
                _confirmedDatesInRange.isNotEmpty &&
                _firstSelectableDate == null;
            final needsStartDate = _isLongTerm && _desiredStartDate == null && !noStartPossible;
            // [R7-APPLICATION-LIFECYCLE.1C] 단기는 **그 날짜의 업무별 판정**을
            //   쓴다. 예전에는 이 자리가 `ConflictInfo.ok` 로 고정이라, 같은
            //   시간에 확정된 근무가 있어도 카드가 `지원` 을 그렸다 — 위쪽
            //   경고 박스는 "있다" 고 말하면서 버튼은 살아 있었고, 누르면
            //   서버가 거부했다. 그룹 TO 목록 경로는 이미 이 캐시를 본다.
            final cachedConflict = _isLongTerm
                ? null
                : _conflictCache[_dateKey(widget.mainTO.date)]?[work.id];
            final conflictInfo = noStartPossible
                ? const ConflictInfo(
                    level: ConflictLevel.blocked,
                    message: '선택 가능한 시작일이 없어요',
                  )
                : (cachedConflict ?? ConflictInfo.ok);
            final blockedByConflict =
                conflictInfo.level == ConflictLevel.blocked;

            // ✅ 장기공고 + 출퇴근 기록 있으면 확정취소 불가
            final canCancelConfirm = application != null && 
                !(_isLongTerm && _hasAttendanceIds.contains(application.id));

            return WorkSelectionCard(
              workDetail: work,
              status: _statusOfRelation(match.relation),
              conflictInfo: conflictInfo,
              isLoading: _loadingWorkIds.contains(work.id),
              slotDate: widget.mainTO.date,
              isLongTerm: _isLongTerm,
              applyGuidance: needsStartDate ? '희망 시작일을 먼저 선택해주세요' : null,
              // 관계가 있으면 지원 CTA 를 주지 않는다 — 서버도 막는다.
              // [DU280] 희망 시작일을 고르기 전에는 누를 수 없다(카드 안내가 이유를 말한다).
              onApply: (blockedByConflict ||
                      needsStartDate ||
                      _isSubmitting ||
                      match.relation.blocksNewApplication)
                  ? null
                  : () => _applyForWork(widget.mainTO, work),
              onCancelApplication: application != null
                  ? () => _cancelApplication(application)
                  : null,
              // [R6 J15] 출근 기록 확인 실패면 취소(쓰기) 대신 다시 확인 — 성공 false 가 와야 취소가 열린다.
              onCancelConfirm: canCancelConfirm
                  ? (_attendanceCheckFailedIds.contains(application.id)
                      ? () => _recheckAttendance(application.id)
                      : () => _cancelConfirm(application, work))
                  : null,
            );
          }),
          
        ],
      ),
    );
  }
  // ═══════════════════════════════════════════════════════════
  // 단기 TO 날짜 정보 카드 (캘린더 대체)
  // ═══════════════════════════════════════════════════════════

  Widget _buildSingleDateInfo(BuildContext context, ThemeData theme) {
    final to = widget.mainTO;
    const dateFormat = FormatHelper.formatDateKorean;

    // 모든 업무 시간이 동일하면 시간 표시, 다르면 업무 수 표시
    String timeText;
    if (widget.workDetails.isEmpty) {
      timeText = '';
    } else if (widget.workDetails.length == 1 ||
        widget.workDetails.every((w) =>
            w.startTime == widget.workDetails.first.startTime &&
            w.endTime == widget.workDetails.first.endTime)) {
      timeText = widget.workDetails.first.timeRange;
    } else {
      timeText = '${widget.workDetails.length}개 업무 (시간 상이)';
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 14),
      ),
      // [DU273] 대표색 5% 면·15% 선 → brandSurface 면(선 없음)·radius 16, 아이콘 상자 흰 면
      decoration: BoxDecoration(
        color: AppColors.brandSurface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Container(
            width: ResponsiveHelper.spacing(context, 44),
            height: ResponsiveHelper.spacing(context, 44),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.event,
              size: ResponsiveHelper.iconSize(context, 24),
              color: theme.primaryColor,
            ),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 14)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '근무 날짜',
                  style: ResponsiveHelper.smallStyle(context, // [DU273] tiny grey500 2.5
                      color: AppColors.textSecondary, fontWeight: FontWeight.w500),
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 3)),
                Text(
                  dateFormat(to.date),
                  style: ResponsiveHelper.subtitleStyle(context).copyWith(
                    fontWeight: FontWeight.bold,
                    color: AppColors.textPrimary, // [DU273] grey800
                  ),
                ),
                if (timeText.isNotEmpty) ...[
                  SizedBox(height: ResponsiveHelper.spacing(context, 3)),
                  // [R7-P4.4E.6E] 시간 Text 가 flex 를 받지 못하는 child 였다.
                  //   E6D 의 경고 Row 와 **같은 패턴, 다른 자리**다 — 부모가
                  //   준 폭이 아니라 자기 자연 폭으로 자리를 요구했다.
                  //
                  //     320dp(scale 0.85) 가용 214.3
                  //     icon 11.1 + gap 3.4 + '09:00 ~ 18:00'
                  //     textScale 1.3 → 글자 16.9 × 13자 = 219.7 → 23 초과
                  //     textScale 2.0 → 글자 26.0 × 13자 = 338.0 → 141 초과
                  //
                  //   큰 글자는 예외 상황이 아니라 정상적인 접근성 환경이다.
                  //   그래서 폭의 소유권을 Text 에게 주고 줄바꿈으로 흡수한다 —
                  //   시간은 지원 판단의 핵심 사실이므로 자르지 않는다.
                  //   여러 줄이 되면 시계 아이콘은 첫 줄 옆에 있어야 한다.
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(
                          top: ResponsiveHelper.spacing(context, 2),
                        ),
                        child: Icon(Icons.access_time,
                            size: ResponsiveHelper.iconSize(context, 13),
                            color: AppColors.textSecondary), // [DU273] grey500
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                      Expanded(
                        child: Text(timeText,
                            style: ResponsiveHelper.smallStyle(context,
                                color: AppColors.textSecondary)), // [DU273] grey600 4.3
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 장기공고 캘린더 섹션 (읽기전용)
  // ═══════════════════════════════════════════════════════════
  /// ✅ 충돌 경고 박스
  Widget _buildConflictWarningBox(BuildContext context) {
    if (_conflictInfoByDate.isEmpty) return const SizedBox.shrink();
    
    // 🔥 FIX: 이미 지원한 상태면 경고 박스 숨김
    final dateKey = Kst.dayOf(widget.mainTO.date); // [R6-B J27] 캐시 키 = toKstDate(mainTO.date)
    final apps = _applicationsByDate[dateKey];
    if (apps != null && apps.values.any((app) => app.status == AppStatus.pending || AppStatus.confirmedStatuses.contains(app.status))) {
      return const SizedBox.shrink();
    }
    
    final sortedDates = _conflictInfoByDate.keys.toList()..sort();
    // 선택 가능 날짜 텍스트
    String selectableText = '';
    if (_firstSelectableDate != null) {
      // [R7-CROSSCUT-TIME.1A] 숫자와 요일을 한 값에서 만든다.
      //   예전에는 요일만 `FormatHelper.weekday`(KST 정규화)를 쓰고 숫자는
      //   `.month/.day` 를 그대로 읽었다. 근무일은 KST 자정 instant 로
      //   저장되므로 KST 서쪽 기기에서는 두 값이 다른 날을 말했다 —
      //   `10/4(월)` 같은 자기모순 라벨이 된다(2026-10-04 는 일요일).
      //   `formatDateCompact` 가 이미 같은 `M/D(요일)` 모양을 KST 한 축에서
      //   만든다. 화면 전용 helper 를 새로 만들지 않는다.
      selectableText =
          '${FormatHelper.formatDateCompact(_firstSelectableDate!)}부터 선택 가능';
    } else {
      selectableText = '선택 가능한 날짜가 없습니다';
    }
    
    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      // 선 제거·radius 12(다른 안내 면과 같다)
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.warningDark,
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: Text(
                  TextLayout.keepWords('기간 내 확정된 근무가 있습니다'), // B320 '근/무가'
                  style: ResponsiveHelper.bodyStyle(context, color: AppColors.warningDark).copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          
          // 충돌 날짜 목록 (최대 3개)
          ...sortedDates.take(3).map((date) {
            // sortedDates = _conflictInfoByDate.keys — 모든 date가 맵에 존재 보장, ! 안전
            final app = _conflictInfoByDate[date]!;
            return Padding(
              padding: EdgeInsets.only(
                left: ResponsiveHelper.spacing(context, 26),
                bottom: ResponsiveHelper.spacing(context, 4),
              ),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: AppColors.warningDark,
                      shape: BoxShape.circle,
                    ),
                  ),
                  SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                  Expanded(
                    child: Text(
                      // [R7-CROSSCUT-TIME.1A] 숫자·요일 한 축. 시간은
                      //   사업장 wall-clock snapshot 이므로 그대로 쓴다.
                      '${FormatHelper.formatDateCompact(date)} ${app.startTime}~${app.endTime} (${app.businessName})',
                      style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark),
                    ),
                  ),
                ],
              ),
            );
          }),
          
          if (sortedDates.length > 3)
            Padding(
              padding: EdgeInsets.only(left: ResponsiveHelper.spacing(context, 26)),
              child: Text(
                '외 ${sortedDates.length - 3}개 날짜',
                style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary), // grey600 4.3
              ),
            ),
          
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          
          // 선택 가능 날짜 안내
          Container(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 8)),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline,
                  size: ResponsiveHelper.iconSize(context, 16),
                  color: AppColors.infoDeep, // info 3.1 → infoDeep
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                Expanded(
                  child: Text(
                    TextLayout.keepWords(selectableText),
                    semanticsLabel: selectableText,
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.infoDeep).copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 장기공고용 캘린더 (희망 시작일 선택 가능)
  Widget _buildLongTermCalendarSection(BuildContext context, ThemeData theme) {
    final startDate = widget.mainTO.date;
    final endDate = _calendarLastDay;
    final workDays = widget.mainTO.workDays;
    
    // 오늘 날짜
    final today = AppClock.now();
    final todayOnly = Kst.startOf(today); // [R6-B J27] 오늘 KST 00:00 시각
    
    // 선택 가능한 시작일: 오늘 또는 공고시작일 중 늦은 날짜부터
    final selectableStartDate = todayOnly.isAfter(startDate) ? todayOnly : startDate;
    
    // 🔥 성능 최적화: 지원 상태 한 번만 계산
    final isApplied = _hasActiveApplication;
    final appliedStart = _appliedDesiredStartDate;
    
    return Column(
      children: [        
        // infoLight 선·그림자·infoBg 위 띠(infoDark 4.03) → 흰 r16·grey200 선, 흰 면 위 구역 제목 줄.
        //   제목은 16 bold 본문색(O027-1 '업무 선택'과 같다), 낱말 단위(B320 '선택/하세요'). 문구 원문.
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.grey200),
          ),
      child: Column(
        children: [
          // 헤더: 희망 시작일 선택 안내
          Padding(
            padding: EdgeInsets.fromLTRB(
              ResponsiveHelper.spacing(context, 12),
              ResponsiveHelper.spacing(context, 12),
              ResponsiveHelper.spacing(context, 12),
              0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 1)),
                  child: Icon(
                    Icons.touch_app,
                    size: ResponsiveHelper.iconSize(context, 18),
                    color: AppColors.brand,
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: Text(
                    TextLayout.keepWords('희망 시작일을 선택하세요'),
                    semanticsLabel: '희망 시작일을 선택하세요',
                    style: ResponsiveHelper.subtitleStyle(context).copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 캘린더
          TableCalendar(
            locale: 'ko_KR',
            firstDay: Kst.monthStartDay(startDate), // [R6-B J27] KST 그 달 1일 키
            // [R6-B J27] KST 그 달 말일 키 · [DECIDE1 SAME(b)] 말일 사본 → 공용 Kst.lastDayOfMonth(같은 값).
            lastDay: Kst.monthStartDay(endDate)
                .copyWith(day: Kst.lastDayOfMonth(Kst.dayOf(endDate).year, Kst.dayOf(endDate).month)),
            focusedDay: _longTermFocusedDay ?? _desiredStartDate ?? selectableStartDate,
            calendarFormat: CalendarFormat.month,
            
            // 컴팩트한 사이즈
            daysOfWeekHeight: AppCalendar.scaledHeight(context, ResponsiveHelper.spacing(context, 28), fontSize: 13),
            rowHeight: AppCalendar.scaledHeight(context, ResponsiveHelper.spacing(context, 40)),
            
            // ✅ 선택된 날짜 (희망 시작일)
            selectedDayPredicate: (day) {
              if (_desiredStartDate == null) return false;
              return DateUtils.isSameDay(_desiredStartDate, day);
            },
            
            // ✅ 선택 가능한 날짜: 오늘 이후 + 근무기간 내 + 근무요일 + 확정 근무 없음
            enabledDayPredicate: (day) {
              // 🔥 FIX: 이미 지원한 상태면 모든 날짜 선택 불가
              if (_hasActiveApplication) return false;
              
              // 과거 날짜 불가
              if (day.isBefore(selectableStartDate)) return false;
              // 종료일 이후 불가
              if (day.isAfter(endDate)) return false;
              // 근무 요일 체크
              if (workDays.isNotEmpty) {
                if (!workDays.contains(FormatHelper.weekday(day))) return false;
              }
              
              // ✅ 이 날짜 선택 시, 이후 충돌 있으면 선택 불가
              final dayOnly = Kst.dayOfCivil(day); // [R6-B J27] 달력 칸(성분) → 근무일 키(충돌 키와 같은 공간)
              for (final conflictDate in _confirmedDatesInRange) {
                if (!conflictDate.isBefore(dayOnly)) {
                  // dayOnly 이후에 충돌 날짜 있으면 선택 불가
                  return false;
                }
              }
              
              return true;
            },
            
            // ✅ 날짜 선택 시 희망 시작일 업데이트
            onDaySelected: (selectedDay, focusedDay) {
              // 🔥 FIX: 이미 지원한 상태면 선택 무시
              if (_hasActiveApplication) return;

              setState(() {
                _desiredStartDate = selectedDay;
                _longTermFocusedDay = selectedDay;
              });
            },

            // onPageChanged에서 _longTermFocusedDay 업데이트 — 누락 시 setState 후 원래 달로 스냅백
            onPageChanged: (focusedDay) {
              setState(() { _longTermFocusedDay = focusedDay; });
            },
            
            // 헤더 스타일
            headerStyle: HeaderStyle(
              formatButtonVisible: false,
              titleCentered: true,
              // 월 제목 본문색·낱말 단위, 꺾쇠 보조색(DU276 그룹 달력과 같다)
              titleTextFormatter: (date, locale) =>
                  TextLayout.keepWords(DateFormat.yMMMM(locale).format(date)),
              titleTextStyle: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
              leftChevronIcon: Icon(
                Icons.chevron_left,
                color: AppColors.textSecondary,
                size: ResponsiveHelper.iconSize(context, 20),
              ),
              rightChevronIcon: Icon(
                Icons.chevron_right,
                color: AppColors.textSecondary,
                size: ResponsiveHelper.iconSize(context, 20),
              ),
            ),
            
            // 요일 헤더 스타일
            daysOfWeekStyle: DaysOfWeekStyle(
              // 요일 grey600·주말 빨강(3.68) → 둘 다 보조색(시안·DU272)
              weekdayStyle: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
              weekendStyle: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
            ),
            
            // 커스텀 빌더
            calendarBuilders: CalendarBuilders(
              defaultBuilder: (context, day, focusedDay) {
                return _buildLongTermDayCell(context, day, startDate, endDate, workDays, selectableStartDate, false, isApplied: isApplied, appliedStart: appliedStart);
              },
              outsideBuilder: (context, day, focusedDay) {
                return _buildLongTermDayCell(context, day, startDate, endDate, workDays, selectableStartDate, true, isApplied: isApplied, appliedStart: appliedStart);
              },
              todayBuilder: (context, day, focusedDay) {
                return _buildLongTermDayCell(context, day, startDate, endDate, workDays, selectableStartDate, false, isToday: true, isApplied: isApplied, appliedStart: appliedStart);
              },
              selectedBuilder: (context, day, focusedDay) {
                return _buildLongTermDayCell(context, day, startDate, endDate, workDays, selectableStartDate, false, isSelected: true, isApplied: isApplied, appliedStart: appliedStart);
              },
              disabledBuilder: (context, day, focusedDay) {
                return _buildLongTermDayCell(context, day, startDate, endDate, workDays, selectableStartDate, false, isApplied: isApplied, appliedStart: appliedStart);
              },
            ),
          ),
          
          // 범례 — '확정'·'대기'는 장기 달력 칸에 없는 상태였다(표식 없음). 화면 칸과 맞는 세 이름으로
          //   (DU272 장기 시트와 같다). Row(flex 없음) → 가운데 Wrap.
          Padding(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 8)),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: ResponsiveHelper.spacing(context, 12),
              runSpacing: ResponsiveHelper.spacing(context, 4),
              children: [
                _buildLegendItem(context, AppColors.brand, '선택됨'),
                _buildLegendItem(context, AppColors.brandSurface, '선택가능', bordered: true),
                _buildLegendItem(context, AppColors.grey200, '선택불가'),
              ],
            ),
          ),
          
          // ✅ 동적 안내 메시지
          Container(
            margin: EdgeInsets.fromLTRB(
              ResponsiveHelper.spacing(context, 12),
              0,
              ResponsiveHelper.spacing(context, 12),
              ResponsiveHelper.spacing(context, 12),
            ),
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
            // 선 제거·radius 12, infoDark 4.03 → infoDeep, 두 문구 낱말 단위(B320 '지원됩니/다'·'지원/은')
            decoration: BoxDecoration(
              color: AppColors.infoBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                // 일괄 지원 안내 (동적)
                Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: ResponsiveHelper.iconSize(context, 16),
                      color: AppColors.infoDeep,
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Expanded(
                      child: Text(
                        TextLayout.keepWords(_desiredStartDate != null
                            ? '${FormatHelper.formatDateCompact(_desiredStartDate!)}부터 ${FormatHelper.formatDateShort(_effectiveEndDate)}까지 일괄 지원돼요.\n${widget.mainTO.workDaysLabel}'
                            : '시작일을 고르면 그날부터 ${widget.mainTO.hasPresetPeriod ? widget.mainTO.contractPeriodLabel : "종료일"}까지 일괄 지원돼요.\n${widget.mainTO.workDaysLabel}'),
                        style: ResponsiveHelper.smallStyle(context, color: AppColors.infoDeep),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                // 여러 업무 지원 안내
                Row(
                  children: [
                    Icon(
                      Icons.lightbulb_outline,
                      size: ResponsiveHelper.iconSize(context, 16),
                      color: AppColors.infoDeep,
                    ),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Expanded(
                      child: Text(
                        TextLayout.keepWords('같은 시간대 여러 업무에 지원할 수 있어요.\n확정되면 겹치는 지원은 자동 취소돼요.'),
                        style: ResponsiveHelper.smallStyle(context, color: AppColors.infoDeep),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
        ),
        // ✅ 충돌 경고 메시지 (캘린더 아래)
        if (_conflictInfoByDate.isNotEmpty) 
          Padding(
            padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 12)),
            child: _buildConflictWarningBox(context),
          ),
      ],
      
    );
  }

  Widget _buildLongTermDayCell(
    BuildContext context,
    DateTime day,
    DateTime startDate,
    DateTime endDate,
    List<String> workDays,
    DateTime selectableStartDate,
    bool isOutside, {
    bool isToday = false,
    bool isSelected = false,
    // 🔥 성능 최적화: 파라미터로 전달
    bool isApplied = false,
    DateTime? appliedStart,
  }) {
    // 근무 기간 내인지 확인
    final isInRange = !day.isBefore(startDate) && !day.isAfter(endDate);
    
    // 🔥 지원 완료 상태 - 파라미터로 전달받음 (성능 최적화)
    // (isApplied, appliedStart는 파라미터로 받음)
    
    // 🔥 지원 완료 시: 희망시작일 ~ 종료일 범위 체크
    final dayOnly = Kst.dayOfCivil(day); // [R6-B J27] 달력 칸(성분) → 근무일 키(충돌 키와 같은 공간)
    bool isInAppliedRange = false;
    if (isApplied && appliedStart != null) {
      final appliedStartOnly = Kst.dayOf(appliedStart); // [R6-B J27] 저장 시각 → KST 근무일 키
      isInAppliedRange = !dayOnly.isBefore(appliedStartOnly) && !dayOnly.isAfter(endDate);
    }
    
    // 선택 가능한지 확인 (과거 아니고, 근무요일이면)
    // 🔥 지원 완료 시 선택 불가
    bool isSelectable = !isApplied && isInRange && !day.isBefore(selectableStartDate);
    
    // 근무 요일인지 확인
    bool isWorkDay = false;
    if (isInRange) {
      if (workDays.isEmpty) {
        isWorkDay = true;
      } else {
        isWorkDay = workDays.contains(FormatHelper.weekday(day));
      }
    }
    
    // 선택 가능 여부 최종 결정
    isSelectable = isSelectable && isWorkDay;
    
    // ✅ 충돌로 인해 선택 불가 체크 (이 날짜 이후에 충돌 있으면 불가)
    if (isSelectable && _confirmedDatesInRange.isNotEmpty) {
      for (final conflictDate in _confirmedDatesInRange) {
        if (!conflictDate.isBefore(dayOnly)) {
          isSelectable = false;
          break;
        }
      }
    }
    
    // 배경색/텍스트색 결정
    Color bgColor;
    Color textColor;
    
    // 🔥 지원 완료 상태일 때 스타일
    // DU272 장기 시트와 같은 규칙 — 선택 = 대표색, 선택 가능·지원한 근무 기간 = brandSurface 위 brand
    //   (이전 infoBg 위 infoDark 4.03), 선택 불가 grey400(1.6~1.9) → textTertiary. 다른 달 날짜는 그대로.
    if (isApplied && isInAppliedRange && isWorkDay) {
      // 지원된 근무 기간 (희망시작일 ~ 종료일)
      bgColor = AppColors.brandSurface;
      textColor = AppColors.brand;
    } else if (isApplied && isInAppliedRange) {
      // 지원된 기간 내 휴무일
      bgColor = AppColors.grey100;
      textColor = AppColors.textTertiary;
    } else if (isSelected) {
      // 선택된 날짜 (희망 시작일)
      bgColor = AppColors.brand;
      textColor = AppColors.textOnDark;
    } else if (isOutside) {
      bgColor = Colors.transparent;
      textColor = AppColors.grey300;
    } else if (isSelectable) {
      // 선택 가능한 날짜
      bgColor = AppColors.brandSurface;
      textColor = AppColors.brand;
    } else if (isInRange && isWorkDay) {
      // 근무일이지만 과거 (선택 불가)
      bgColor = AppColors.grey200;
      textColor = AppColors.textTertiary;
    } else if (isInRange) {
      // 휴무일
      bgColor = AppColors.grey100;
      textColor = AppColors.textTertiary;
    } else {
      bgColor = Colors.transparent;
      textColor = AppColors.textTertiary;
    }
    
    return Container(
      margin: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: bgColor,
        shape: BoxShape.circle,
        border: isToday 
            ? Border.all(color: AppColors.brand, width: 2)
            : isSelected
                ? Border.all(color: AppColors.brand, width: 2)
                : null,
      ),
      child: Center(
        child: Text(
          '${day.day}',
          style: ResponsiveHelper.smallStyle(context, color: textColor).copyWith(
            fontWeight: (isSelected || isToday) ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  /// 범례 아이템
  /// 글자 grey600(grey50 띠 위 4.41) → 보조색. bordered: 옅은 면 점(날짜 칸과 같은 모양)에 대표색 테두리.
  Widget _buildLegendItem(BuildContext context, Color color, String label, {bool bordered = false}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: ResponsiveHelper.spacing(context, 12),
          height: ResponsiveHelper.spacing(context, 12),
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: bordered ? Border.all(color: AppColors.brand) : null,
          ),
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 4)),
        Text(
          label,
          style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 그룹 TO 내용 (캘린더 UI)
  // ═══════════════════════════════════════════════════════════

  Widget _buildGroupTOContent(BuildContext context, ThemeData theme) {
    final sortedDates = widget.groupTOsByDate!.keys.toList()..sort();

    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 캘린더 섹션
          _buildCalendarSection(context, theme, sortedDates),
          
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          
          // 선택된 날짜가 있으면 상세 표시
          if (_selectedDate != null) ...[
            // 확정 근무 경고 (있으면) - 장기공고는 상단 ConflictWarningBox에서 이미 표시하므로 제외
          if (_myConfirmedSchedules.isNotEmpty && !_isLongTerm)
            _buildMyScheduleWarning(context, theme),
            
            // 업무 목록
            _buildDateWorkSection(context, theme, _selectedDate!),
          ] else
            _buildEmptyDateSelection(context),
          
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
        ],
      ),
    );
  }
}
