part of 'apply_work_dialog.dart';

// 지원 대화상자 — 날짜 달력·날짜 칸·내 일정 경고·날짜별 업무 구역·하단 버튼. apply_work_dialog.dart 에서 나눔(동작 동일).
extension _ApplyWorkCalendar on _ApplyWorkDialogState {
  /// 캘린더 섹션 (그룹 TO용)
  Widget _buildCalendarSection(
    BuildContext context,
    ThemeData theme,
    List<DateTime> availableDates,
  ) {
    // 캘린더 범위 설정 (등록된 날짜 기준)
    final firstDate = availableDates.first;
    final lastDate = availableDates.last;
    final todayOnly = Kst.today(); // [R6-B J27] 오늘 = KST 근무일 키(달력 day 도 utc 키)
    
    // radius 12×배율·그림자 → 흰 r16·grey200 선(시안·DU272 장기 시트 달력과 같다)
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        children: [
          // 캘린더
          TableCalendar(
            locale: 'ko_KR',
            firstDay: Kst.monthStartDay(firstDate), // [R6-B J27] KST 그 달 1일 키
            // [R6-B J27] KST 그 달 말일 키 · [DECIDE1 SAME(b)] 말일 사본 → 공용 Kst.lastDayOfMonth(같은 값).
            lastDay: Kst.monthStartDay(lastDate)
                .copyWith(day: Kst.lastDayOfMonth(Kst.dayOf(lastDate).year, Kst.dayOf(lastDate).month)),
            focusedDay: _focusedDay,
            calendarFormat: CalendarFormat.month,
            
            // 컴팩트한 사이즈
            daysOfWeekHeight: AppCalendar.scaledHeight(context, ResponsiveHelper.spacing(context, 28), fontSize: 13),
            rowHeight: AppCalendar.scaledHeight(context, ResponsiveHelper.spacing(context, 40)),
            
            // 선택된 날짜
            selectedDayPredicate: (day) {
              if (_selectedDate == null) return false;
              return DateUtils.isSameDay(_selectedDate, day);
            },
            
            // 활성화된 날짜 (등록된 날짜만 - 예약 포함)
            enabledDayPredicate: (day) {
              // 등록된 날짜인지 확인 (파라미터 사용)
              return availableDates.any((d) => DateUtils.isSameDay(d, day));
            },
            
            // 날짜 선택
            onDaySelected: (selectedDay, focusedDay) {
              // 등록된 날짜인지 확인 (파라미터 사용)
              final isAvailable = availableDates.any(
                (d) => DateUtils.isSameDay(d, selectedDay),
              );
              
              if (!isAvailable) return;
              
              setState(() {
                _selectedDate = selectedDay;
                _focusedDay = focusedDay;
                _myConfirmedSchedules = [];
              });
              
              // 해당 날짜 데이터 로드
              _loadDateApplications(selectedDay);
              _loadConflictsForDate(selectedDay);
              // _checkAndShowDateAlert 내부에서 _loadMyConfirmedSchedules를
              // await하므로 여기서 중복 호출하지 않음 (race condition 방지)

              // ✅ 상황별 알림 다이얼로그 표시
              _checkAndShowDateAlert(selectedDay);
            },
            
            onPageChanged: (focusedDay) {
              setState(() {
                _focusedDay = focusedDay;
              });
            },
            
            // 이벤트 마커 (지원/확정 상태)
            eventLoader: (day) {
              final dateKey = DateTime.utc(day.year, day.month, day.day);
              final apps = _applicationsByDate[dateKey];
              if (apps == null || apps.isEmpty) return [];
              
              // 마커용 이벤트 리스트 반환
              final events = <String>[];
              for (final app in apps.values) {
                if (AppStatus.confirmedStatuses.contains(app.status)) {
                  events.add('confirmed');
                } else if (app.status == AppStatus.pending) {
                  events.add('pending');
                }
              }
              return events;
            },
            
            // 헤더 스타일
            headerStyle: HeaderStyle(
              formatButtonVisible: false,
              titleCentered: true,
              // 월 제목 본문색·낱말 단위(B320 '2026년 11/월'), 꺾쇠 보조색(DU272 장기 달력과 같다)
              titleTextFormatter: (date, locale) =>
                  TextLayout.keepWords(DateFormat.yMMMM(locale).format(date)),
              titleTextStyle: ResponsiveHelper.subtitleStyle(context).copyWith(
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
              leftChevronIcon: Icon(
                Icons.chevron_left,
                size: ResponsiveHelper.iconSize(context, 24),
                color: AppColors.textSecondary,
              ),
              rightChevronIcon: Icon(
                Icons.chevron_right,
                size: ResponsiveHelper.iconSize(context, 24),
                color: AppColors.textSecondary,
              ),
              headerPadding: EdgeInsets.symmetric(
                vertical: ResponsiveHelper.spacing(context, 8),
              ),
            ),
            
            // 요일 스타일
            daysOfWeekStyle: DaysOfWeekStyle(
              // 요일 grey600·주말 빨강 → 둘 다 보조색(시안 달력 머리는 중립, DU272)
              weekdayStyle: ResponsiveHelper.smallStyle(
                context,
                color: AppColors.textSecondary,
              ),
              weekendStyle: ResponsiveHelper.smallStyle(
                context,
                color: AppColors.textSecondary,
              ),
            ),
            
            // 날짜 셀 빌더
            calendarBuilders: CalendarBuilders(
              // 기본 날짜
              defaultBuilder: (context, day, focusedDay) {
                final isAvailable = availableDates.any(
                  (d) => DateUtils.isSameDay(d, day),
                );
                final dateKey = DateTime.utc(day.year, day.month, day.day);
                final to = widget.groupTOsByDate?[dateKey];
                final isPending = to?.isPendingPublish ?? false;

                return _buildDayCell(
                  context,
                  day,
                  isAvailable: isAvailable,
                  isSelected: false,
                  isToday: false,
                  isPendingPublish: isPending,
                  publishAt: to?.publishAt,
                  isClosed: isAvailable && _isDateAllClosed(dateKey),
                );
              },

              // 선택된 날짜
              selectedBuilder: (context, day, focusedDay) {
                return _buildDayCell(
                  context,
                  day,
                  isAvailable: true,
                  isSelected: true,
                  isToday: DateUtils.isSameDay(day, todayOnly),
                );
              },

              // 오늘
              todayBuilder: (context, day, focusedDay) {
                final isAvailable = availableDates.any(
                  (d) => DateUtils.isSameDay(d, day),
                );
                final isSelected = _selectedDate != null &&
                    DateUtils.isSameDay(_selectedDate, day);
                final dateKey = DateTime.utc(day.year, day.month, day.day);

                return _buildDayCell(
                  context,
                  day,
                  isAvailable: isAvailable,
                  isSelected: isSelected,
                  isToday: true,
                  isClosed: isAvailable && !isSelected && _isDateAllClosed(dateKey),
                );
              },
              
              // 비활성 날짜
              disabledBuilder: (context, day, focusedDay) {
                return _buildDayCell(
                  context,
                  day,
                  isAvailable: false,
                  isSelected: false,
                  isToday: false,
                );
              },
              
              // 마커 빌더
              markerBuilder: (context, day, events) {
                if (events.isEmpty) return null;
                
                final hasConfirmed = events.contains('confirmed');
                final hasPending = events.contains('pending');
                
                return Positioned(
                  bottom: ResponsiveHelper.spacing(context, 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasConfirmed)
                        Container(
                          width: ResponsiveHelper.spacing(context, 6),
                          height: ResponsiveHelper.spacing(context, 6),
                          decoration: const BoxDecoration(
                            color: AppColors.successDark, // success 약 2.8 → 진한 토큰
                            shape: BoxShape.circle,
                          ),
                        ),
                      if (hasConfirmed && hasPending)
                        SizedBox(width: ResponsiveHelper.spacing(context, 2)),
                      if (hasPending)
                        Container(
                          width: ResponsiveHelper.spacing(context, 6),
                          height: ResponsiveHelper.spacing(context, 6),
                          decoration: const BoxDecoration(
                            color: AppColors.warningDark, // warning 약 2.2 → 진한 토큰
                            shape: BoxShape.circle,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          
          // 범례 — grey50 띠·Row(flex 없음) → 흰 면·가운데 Wrap(DU272). 점은 표식·날짜 칸과 같은 색.
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 12),
              vertical: ResponsiveHelper.spacing(context, 8),
            ),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: ResponsiveHelper.spacing(context, 16),
              runSpacing: ResponsiveHelper.spacing(context, 4),
              children: [
                _buildLegendItem(context, AppColors.successDark, '확정'),
                _buildLegendItem(context, AppColors.warningDark, '대기'),
                _buildLegendItem(context, AppColors.brandSurface, '지원가능', bordered: true),
              ],
            ),
          ),
          
          // ✅ 안내 메시지
          Container(
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 10)),
            margin: EdgeInsets.fromLTRB(
              ResponsiveHelper.spacing(context, 12),
              0,
              ResponsiveHelper.spacing(context, 12),
              ResponsiveHelper.spacing(context, 12),
            ),
            // 선 제거·radius 12, infoDark 4.03 → infoDeep, 낱말 단위(B320 '지원/은')
            decoration: BoxDecoration(
              color: AppColors.infoBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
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
          ),
        ],
      ),
    );
  }

  /// 날짜 셀 빌드
  Widget _buildDayCell(
    BuildContext context,
    DateTime day, {
    required bool isAvailable,
    required bool isSelected,
    required bool isToday,
    bool isPendingPublish = false,
    DateTime? publishAt,
    bool isClosed = false,
  }) {
    Color backgroundColor;
    Color textColor;
    BoxBorder? border;

    // 마감 날짜: 회색 배경 + 취소선
    if (isAvailable && isClosed && !isSelected) {
      return Container(
        margin: EdgeInsets.all(ResponsiveHelper.spacing(context, 2)),
        decoration: BoxDecoration(
          color: AppColors.grey100,
          shape: BoxShape.circle,
        ),
        child: Center(
          child: Text(
            '${day.day}',
            // grey400 1.72 → textTertiary(취소선 그대로)
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.textTertiary).copyWith(
              decoration: TextDecoration.lineThrough,
              decorationColor: AppColors.textTertiary,
            ),
          ),
        ),
      );
    }

    // DU272 장기 달력과 같은 규칙 — 선택 = 대표색, 지원 가능 = brandSurface 위 brand(이전 대표색 5% 위 grey800),
    //   오늘 = 같은 면 + 대표색 선, 불가 grey300(1.32) → textTertiary.
    if (isSelected) {
      backgroundColor = AppColors.brand;
      textColor = AppColors.textOnDark;
    } else if (isToday && isAvailable) {
      backgroundColor = AppColors.brandSurface;
      textColor = AppColors.brand;
      border = Border.all(color: AppColors.brand, width: 1.5);
    } else if (isAvailable) {
      backgroundColor = AppColors.brandSurface;
      textColor = AppColors.brand;
    } else {
      backgroundColor = Colors.transparent;
      textColor = AppColors.textTertiary;
    }
    // ✅ 예약 중이면 주황색 배경 (동그란 모양)
    if (isPendingPublish && isAvailable) {
      return Container(
        margin: EdgeInsets.all(ResponsiveHelper.spacing(context, 2)),
        decoration: BoxDecoration(
          color: AppColors.warningBg, // 선 제거
          shape: BoxShape.circle,
        ),
        child: Center(
          child: Text(
            '${day.day}',
            style: ResponsiveHelper.bodyStyle(context, color: AppColors.warningDark).copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      );
    }

    return Container(
      margin: EdgeInsets.all(ResponsiveHelper.spacing(context, 2)),
      decoration: BoxDecoration(
        color: backgroundColor,
        shape: BoxShape.circle,
        border: border,
      ),
      child: Center(
        child: Text(
          '${day.day}',
          style: ResponsiveHelper.bodyStyle(context, color: textColor).copyWith(
            fontWeight: isSelected || isToday ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  /// 날짜의 모든 업무가 마감됐는지 (isTimeExpired 포함)
  bool _isDateAllClosed(DateTime dateKey) {
    final now = AppClock.now();
    if (dateKey.isBefore(FormatHelper.toKstDate(now))) return true;
    final workDetails = widget.groupWorkDetailsByDate?[dateKey] ?? [];
    if (workDetails.isEmpty) return false;
    return workDetails.every((d) => d.isClosed || d.isTimeExpired || d.isFull);
  }

  /// 내 확정 스케줄 경고
  Widget _buildMyScheduleWarning(BuildContext context, ThemeData theme) {
    const dateFormat = FormatHelper.formatDateCompact;
    final targetDate = _isGroupTO ? _selectedDate : widget.mainTO.date;
    // 그룹TO에서 날짜 미선택(_selectedDate=null) 상태이면 경고 표시 대상이 없음
    if (targetDate == null) return const SizedBox.shrink();

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 12)),
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      // [DU273] 선 제거·radius 12(다른 안내 면과 같음)
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // [R7-P4.4E.6D] 이 Row 의 제목 Text 는 flex 를 받지 못하는
          //   child 였다. 그래서 부모 폭이 아니라 **자기 자연 폭**으로
          //   자리를 요구했고, 날짜 문자열이 한 글자 길어지는 것만으로
          //   넘쳤다.
          //
          //     390dp(scale 0.9) 가용 337.6
          //     icon 16.2 + gap 7.2 + text 320.3 = 343.7  → 6.1 초과
          //
          //   `10/9(금)` 에서 `10/10(토)` 로 넘어가는 날 깨진다 —
          //   날짜 길이는 정상적인 제품 데이터 변화이고, layout 이 그것을
          //   흡수해야 한다. 그래서 폭의 소유권을 Text 에게 준다.
          //   줄바꿈으로 흡수하므로 문구를 자르거나(ellipsis) 글자를
          //   줄이거나 가리지 않는다.
          //
          //   여러 줄이 되면 아이콘은 **첫 줄 옆**에 있어야 한다 —
          //   center 는 2~3줄 블록의 가운데로 아이콘을 내려보낸다.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.warningDark,
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: Text(
                  '${dateFormat(targetDate)} 확정된 근무가 있습니다',
                  style: ResponsiveHelper.bodyStyle(context, color: AppColors.warningDark).copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          
          // 확정된 스케줄 목록
          ..._myConfirmedSchedules.map((schedule) => Padding(
            padding: EdgeInsets.only(
              left: ResponsiveHelper.spacing(context, 26),
              bottom: ResponsiveHelper.spacing(context, 4),
            ),
            child: Row(
              children: [
                Container(
                  width: ResponsiveHelper.spacing(context, 6),
                  height: ResponsiveHelper.spacing(context, 6),
                  decoration: const BoxDecoration(
                    color: AppColors.warningDark,
                    shape: BoxShape.circle,
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: Text(
                    '${schedule.businessName} ${schedule.startTime}~${schedule.endTime}',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark),
                  ),
                ),
              ],
            ),
          )),
          
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Padding(
            padding: EdgeInsets.only(left: ResponsiveHelper.spacing(context, 26)),
            child: Text(
              '시간이 겹치는 업무는 지원할 수 없습니다',
              style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary), // [DU273] grey600 4.23
            ),
          ),
        ],
      ),
    );
  }

  /// 날짜별 업무 섹션
  Widget _buildDateWorkSection(
    BuildContext context,
    ThemeData theme,
    DateTime date,
  ) {
    final dateKey = DateTime.utc(date.year, date.month, date.day);
    final to = widget.groupTOsByDate![dateKey];
    final workDetails = widget.groupWorkDetailsByDate?[dateKey] ?? [];

    if (to == null || workDetails.isEmpty) {
      // grey500(2.68) → 공용 빈 상태 값(AppEmptyState 와 같은 아이콘·글자 토큰).
      //   AppEmptyState 는 높이가 정해진 자리용이라(안쪽 스크롤 + minHeight = 부모 높이) 이 스크롤 안에서 무한 높이로 깨진다.
      return _inlineEmpty(context, Icons.event_busy, '해당 날짜에 등록된 업무가 없습니다');
    }

    // ✅ 예약 공개 체크
    final isPending = to.isPendingPublish;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 날짜 헤더 —
        _buildDateHeader(context, to, workDetails, date),
        
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        
        // ✅ 예약 공개 대기 중이면 오픈 예정 메시지
        if (isPending) ...[
          _buildPendingPublishNotice(context, to),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
        ],
        
        // 업무 목록 — 예약 중 Opacity 0.4 제거: 카드가 '예약' 배지·'불가' 표시·바탕색 면으로
        //   고를 수 없음을 말한다(DU274). 흐림은 글자 대비를 통째로 낮췄다.
        Column(
            children: workDetails.map((work) {
              // 그룹 TO 경로도 같은 resolver 를 지난다.
              final match = _relationAt(
                toId: to.id,
                dateKey: _appsDateKey(date),
                slotId: widget.slotId ?? widget.groupSlotIdsByDate?[dateKey],
                work: work,
              );
              final application = match.application;
              final conflictInfo = _conflictCache[_dateKey(date)]?[work.id]
                  ?? ConflictInfo.ok;

              return WorkSelectionCard(
                workDetail: work,
                status: isPending
                    ? WorkApplicationStatus.closed
                    : _statusOfRelation(match.relation),
                conflictInfo: isPending
                    ? const ConflictInfo(
                        level: ConflictLevel.blocked,
                        message: '예약',
                      )
                    : conflictInfo,
                isLoading: _loadingWorkIds.contains('${date.millisecondsSinceEpoch}_${work.id}'),
                slotDate: date,
                // 관계가 있으면 지원 CTA 를 주지 않는다 — 서버도 막는다.
                onApply: (isPending ||
                        _isSubmitting ||
                        match.relation.blocksNewApplication)
                    ? null
                    : () => _applyForWork(to, work, date: date),
                onCancelApplication: application != null
                    ? () => _cancelApplication(application)
                    : null,
                onCancelConfirm: application != null
                    ? () => _cancelConfirm(application, work, date: date)
                    : null,
              );
            }).toList(),
        ),
      ],
    );
  }

  /// 선택한 날짜 머리 — 대표색 10% 면·대표색 글자·Spacer(flex 아님)·'상세보기' 칩(터치 약 28)
  ///   → brandSurface r12, 날짜 본문색 굵게·건수 보조색, '상세보기' 글자 버튼 48(DU273 과 같은 코드).
  ///   큰 글자: B320 에서 이 줄이 오른쪽으로 112px 넘쳐 '상세보기'가 화면 밖이었다 → '아이콘·날짜' / '건수 … 상세보기' 두 줄.
  Widget _buildDateHeader(
    BuildContext context,
    TOModel to,
    List<WorkDetailModel> workDetails,
    DateTime date,
  ) {
    final icon = Icon(
      Icons.calendar_today,
      size: ResponsiveHelper.iconSize(context, 16),
      color: AppColors.brand,
    );
    final dateText = Text(
      FormatHelper.formatDateCompact(date),
      style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary, fontWeight: FontWeight.bold),
    );
    final count = Text(
      '${workDetails.length}개 업무',
      style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
    );
    final more = TextButton.icon(
      onPressed: () => _goToJobPosting(to, workDetails),
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        textStyle: ResponsiveHelper.smallStyle(context, fontWeight: FontWeight.w600),
      ),
      icon: Icon(Icons.visibility_outlined, size: ResponsiveHelper.iconSize(context, 14)),
      label: const Text('상세보기'),
    );
    final gap = SizedBox(width: ResponsiveHelper.spacing(context, 8));
    final large = MediaQuery.textScalerOf(context).scale(10) >= 13;
    return Container(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 12),
        ResponsiveHelper.spacing(context, 4),
        ResponsiveHelper.spacing(context, 4),
        ResponsiveHelper.spacing(context, 4),
      ),
      decoration: BoxDecoration(
        color: AppColors.brandSurface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: large
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 8)),
                  child: Row(children: [icon, gap, Expanded(child: dateText)]),
                ),
                Row(children: [Expanded(child: count), more]),
              ],
            )
          : Row(children: [icon, gap, Expanded(child: dateText), count, more]),
    );
  }

  /// ✅ 예약 공개 대기 메시지
  Widget _buildPendingPublishNotice(BuildContext context, TOModel to) {
    final publishAt = to.publishAt;
    final displayText = publishAt != null
        ? '${FormatHelper.formatDateTime(publishAt)}에 오픈됩니다'
        : '곧 오픈 예정입니다';
    
    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(12), // 선 제거·radius 12
      ),
      child: Row(
        children: [
          Icon(
            Icons.schedule,
            size: ResponsiveHelper.iconSize(context, 18),
            color: AppColors.warningDark,
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 10)),
          Expanded(
            child: Text(
              TextLayout.keepWords(displayText), // 낱말 단위(B320 '오/픈됩니다')
              semanticsLabel: displayText,
              style: ResponsiveHelper.bodyStyle(context, color: AppColors.warningDark).copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 직접 그린 빈 상태(grey400 아이콘·grey500/grey400 글자 1.9~2.68) → 공용 빈 상태 값(r1: _inlineEmpty).
  ///   부제는 따를 안내라 보조색. (그룹 공고는 열 때 날짜를 자동 선택하므로 보통 보이지 않는다.)
  Widget _buildEmptyDateSelection(BuildContext context) {
    return _inlineEmpty(
      context,
      Icons.touch_app_outlined,
      '캘린더에서 날짜를 선택하세요',
      subtitle: '색이 있는 날짜만 지원 가능합니다',
    );
  }

  /// 스크롤 안 빈 상태 — 공용 AppEmptyState 와 같은 값(아이콘 grey300 56·제목 subtitle w600 보조색·부제 보조색,
  ///   낱말 단위·읽기 이름 원문). AppEmptyState 는 높이가 정해진 자리용이라 여기서 쓸 수 없다(후보: 공용 inline 변형).
  Widget _inlineEmpty(BuildContext context, IconData icon, String title, {String? subtitle}) {
    return Padding(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 24)),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: ResponsiveHelper.iconSize(context, 56), color: AppColors.grey300),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            Text(
              TextLayout.keepWords(title),
              semanticsLabel: title,
              style: ResponsiveHelper.subtitleStyle(context).copyWith(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            if (subtitle != null) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              Text(
                TextLayout.keepWords(subtitle),
                semanticsLabel: subtitle,
                style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 공통 위젯
  // ═══════════════════════════════════════════════════════════

  /// [DU273] 구역 제목 — 시안·O017/O022/O030 과 같은 16 bold 본문색(이전 17). 문구는 원문(시험 계약).
  Widget _buildSectionTitle(BuildContext context, String title) {
    return Text(
      title,
      style: ResponsiveHelper.subtitleStyle(context).copyWith(
        fontSize: 16,
        fontWeight: FontWeight.bold,
        color: AppColors.textPrimary,
      ),
    );
  }

  Widget _buildBottomButton(BuildContext context, ThemeData theme) {
    return SafeArea(
      top: false,
      child: Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      // [DU273] 위 그림자 → 위 grey200 선(시안 하단 바·DU257 공용 바와 같음)
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.grey200)),
      ),
      child: SizedBox(
        width: double.infinity,
        // [DU273] 화면 폭 배율로 44~47 이 됐다 — 최소 48
        height: ResponsiveHelper.spacing(context, 52).clamp(48.0, 80.0).toDouble(),
        // [DU273] '닫기'는 주 행동이 아니다(주 행동은 업무 카드의 '지원') — 대표색 채움 → 중립 테두리(UI-1)
        child: OutlinedButton(
            onPressed: () => Navigator.pop(
              context,
              ApplyDialogResult(hasChanges: _hasChanges,
                  policyChanged: _policyChangedDuringSubmit),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.textSecondary,
              side: const BorderSide(color: AppColors.grey300),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  ResponsiveHelper.spacing(context, 12),
                ),
              ),
            ),
            child: Text(
              '닫기',
              style: ResponsiveHelper.bodyStyle(context, color: AppColors.textSecondary).copyWith(
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 헬퍼 메서드
  // ═══════════════════════════════════════════════════════════

  /// 이 근무의 관계와 그 관계를 만든 지원서.
  ///
  ///   예전에는 `_makeWorkKey(workType, start, end)` 로 캐시를 뒤졌다. 그 키는
  ///   wdId 를 보지 않아 같은 업무명·같은 시간의 다른 wdId 가 한 칸에서
  ///   덮어쓰였고, 캐시가 INVITED 를 걸러 "미지원" 으로 보였다.
  ///   판정은 공고 상세·확인 시트와 **같은** resolver 가 한다.
  ({WorkApplyRelation relation, ApplicationModel? application}) _relationAt({
    required String toId,
    required DateTime dateKey,
    required String? slotId,
    required WorkDetailData work,
  }) =>
      ApplicationRelationResolver.match(
        myApplications: _scopedAppsByDate[dateKey] ?? const <ApplicationModel>[],
        toId: toId,
        slotId: slotId,
        work: work,
      );
}
