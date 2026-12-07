part of 'payroll_payment_dashboard_screen.dart';

// 급여 지급 현황 — 계좌 확인·명세 새로고침·필터·지급일 계산·이체 처리·내보내기·정산/변경 요청 처리(본 파일에서 옮김 · 동작 그대로)

/// [DECIDE1 W7 · SCAN_wage_dates_weekly_audit_1 §7] 중간정산 이체 예정일 선택기의 오늘·마지막 날(오늘+90일).
///   오늘 = **KST** 달력일을 기기 local 날짜(civil)로 — 선택기는 local 날짜로 다룬다. 고른 값은 달력일 그대로 보낸다.
@visibleForTesting
({DateTime today, DateTime last}) interimTransferPickerRange({DateTime? now}) {
  final k = Kst.today(now: now);
  // clock-ok: 달력 선택기용 local 달력일(civil) — 성분은 KST 오늘 · 시각 계산 아님
  return (today: DateTime(k.year, k.month, k.day), last: DateTime(k.year, k.month, k.day + 90));
}

/// [W2 12-07] 묶음 키(`uid::YYYY-MM-DD` · 날짜 = 지급 예정일의 KST 달력일) → 지급 예정일 **근무일 키**
///   (`DateTime.utc(y,m,d)` — `FormatHelper.toKstDate(now)`(= 오늘 키)와 같은 축이라 `==`·isBefore·difference 가 맞다).
///   `no_date`·형식 오류 = null.
@visibleForTesting
DateTime? dueDateFromGroupKey(String key) {
  final part = key.split('::').last;
  if (part == 'no_date') return null;
  return Kst.parseDayKey(part);
}

extension _PayDashActions on _PayrollPaymentDashboardScreenState {
  /// [DOC-P2] 통장사본을 볼 수 있는가 — 예외 상태가 아니라 **지급 사유**로.
  ///
  ///   예전에는 자동 판정이 실패한 경우(`_needsManualReview`)에만 버튼이
  ///   났다. 그래서 정상적으로 지급을 준비하는 담당자는 통장사본을 확인할
  ///   길이 없었고, 예외 상태에서만 열 수 있었다. 예외는 접근 자격이
  ///   아니라 주의 표시다.
  ///
  ///   지원서가 취소·종료됐는지는 보지 않는다. 지급할 돈이 남아 있으면
  ///   이유는 여전히 있다.
  bool _bankViewEligible(List<AttendanceModel> recs) {
    if (recs.isEmpty) return false;
    final uid = recs.first.userId;
    // 조회 실패는 "없음"이 아니다 — 모르는 상태로 원본을 열지 않는다.
    if (_readinessUnknown.contains(uid)) return false;
    if (_readiness[uid] == null) return false;
    return _payablePurposeRow(recs) != null;
  }

  /// [§9·§11] 관리자가 명시적으로 눌렀을 때만 원본을 열고 판정을 받는다.
  Future<void> _reviewBankDocument(List<AttendanceModel> recs) async {
    if (_blockStaleWrite()) return; //
    if (_reviewingBank || recs.isEmpty) return;
    // [PAYROLL-V3-CONNECTED] 열람·결정이 끝날 때까지 다시 들어오지 않는다(아래 finally 에서 푼다).
    _reviewingBank = true;
    try {
      final uid = recs.first.userId;
      final info = _readiness[uid];
      if (info == null) return;
      final name = _confirmLabelOf(uid);
      // [PII-DOC-R1.6.1B] 지금 보고 있는 **미지급** 건을 목적으로 지목한다.
      //   이미 이체된 건만 남았으면 서버가 원본을 열어주지 않는다.
      // [DOC-P2] 0원으로 마감된 노쇼·결근은 지급 사유가 아니다.
      final target = _payablePurposeRow(recs);
      if (target == null) return;

      String? url;
      try {
        url = await PayrollReadinessService.bankbookUrl(
          businessId: widget.businessId,
          targetUid: uid,
          expectedBankbookVersion: info.bankbookVersion,
          attendanceId: target.id,
        );
      } catch (e) {
        debugPrint('❌ 통장사본 열람 실패: $e');
        if (mounted) ToastHelper.showError('통장사본을 열지 못했습니다');
        return;
      }
      if (!mounted || url.isEmpty) return;

      final decision = await DialogHelper.showSheet<String>(
        context,
        isScrollControlled: true,
        builder: (ctx) => _PayrollBankReviewSheet(
          workerName: name,
          imageUrl: url!,
          readiness: info,
        ),
      );
      if (decision == null || !mounted) return;
      // [PAYROLL-V3-CONNECTED] 시트를 보는 사이 이 목록이 이전 조회가 됐으면 결정을 기록하지 않는다.
      if (_blockStaleWrite()) return;

      try {
        final r = await PayrollReadinessService.reviewBankDocument(
          businessId: widget.businessId,
          targetUid: uid,
          decision: decision,
          expectedBankbookVersion: info.bankbookVersion,
          expectedAccountVersion: info.accountVersion,
          attendanceId: target.id,
        );
        if (!mounted) return;
        // 화면 안내 호칭 = 확정 뒤 '근무자'(급여 서식 · 문서 원문 아님 · 문구만 · 분기 그대로).
        ToastHelper.showSuccess(r.correctionOpened
            ? '근무자에게 통장사본 재등록을 요청했습니다'
            : '확인 완료 · 지급정보를 갱신하면 이체할 수 있어요');
        // [R8-P2.1] 이 검토가 바꾸는 것은 지급 준비 판정뿐이다 —
        //   attendance 도 지원서도 쓰지 않는다. 그러니 판정만 다시 읽는다.
        //   (예전에는 급여 목록을 다시 읽으면서 정작 판정은 캐시에 막혀
        //    갱신되지 않았고, 방금 안내한 '지급정보 갱신' 버튼이 뜨지 않았다.)
        await _reloadReadiness();
      } catch (e) {
        if (!mounted) return;
        // 화면을 연 뒤 근로자가 서류를 바꾼 경우 — 낡은 판정은 기록되지 않는다.
        final msg = e is FirebaseFunctionsException && e.code == ApiCode.aborted
            ? (e.message ?? '서류가 변경되었습니다. 다시 확인해주세요.')
            : '검토 결과를 저장하지 못했습니다';
        ToastHelper.showError(msg);
        debugPrint('❌ 통장사본 검토 실패: $e');
      }
    } finally {
      _reviewingBank = false;
    }
  }

  /// [§6] 스냅샷만 갱신한다. 금액·근태는 그대로다.
  Future<void> _refreshSnapshots(List<AttendanceModel> recs) async {
    if (_blockStaleWrite()) return; //
    if (_isTransferring || recs.isEmpty) return;
    final ids = recs
        .where((r) => _readiness[r.userId]?.snapshotNeedsRefresh(r) == true)
        .map((r) => r.id)
        .toList();
    if (ids.isEmpty) return;
    // [PAYROLL-V3-CONNECTED] 진행 중 표시를 확인 창 **전에** 켠다 — 창이 뜨기 전 연타가 두 번 들어오지 않는다.
    setState(() => _isTransferring = true);
    try {
      final ok = await DialogHelper.showConfirm(
        context,
        title: '지급정보 갱신',
        message: '${_addresseeOf(recs.first.userId, possessive: true)} 지급 계좌를 지금 등록된 계좌로 바꿔요.\n'
            '금액·근무 기록은 그대로예요.',
        confirmText: '갱신',
      );
      if (ok != true || !mounted) return;
      // [PAYROLL-V3-CONNECTED] 확인 창을 보는 사이 이 목록이 이전 조회가 됐으면 갱신하지 않는다.
      if (_blockStaleWrite()) return;
      final res = await PayrollReadinessService.refreshSnapshots(
          businessId: widget.businessId, attendanceIds: ids);
      if (!mounted) return;
      if (res.refreshed.isNotEmpty) {
        ToastHelper.showSuccess('${res.refreshed.length}건 지급정보를 갱신했습니다');
      }
      // [PARTIAL ≠ SUCCESS] 갱신하지 못한 건을 성공에 묻지 않는다.
      if (res.skipped.isNotEmpty) {
        // 건별 거래에서 급여 권한이 회수된 건(permissionRevoked)은 '급여계좌 확인 필요'로 뭉개지 않고
        //   '권한이 바뀌어 처리하지 않은 n건'으로 따로 말한다. 나머지 사유는 예전처럼 이름만 중복 없이.
        final lines = refreshSkippedLines(res.skipped, PayrollReadinessReason.refreshSkipLabelOf).join('\n');
        await DialogHelper.showAlert(
          context,
          title: '갱신하지 못한 건이 있습니다',
          message: '${res.refreshed.length}건 갱신했습니다.\n'
              '아래 ${res.skipped.length}건은 처리하지 않았습니다.\n\n$lines',
        );
      }
      // [R8-P2.1] 스냅샷 갱신이 쓰는 것은 attendance 다 — 지급 준비 판정은
      //   그대로다(users·검토 문서 미변경). 그래서 판정은 다시 읽지 않고
      //   급여 행만 다시 읽는다. 두 탭 모두에서 이 버튼을 쓸 수 있으므로
      //   양쪽 목록을 함께 되살린다 — 한쪽만 읽으면 갱신이 끝난 행에
      //   '지급정보 갱신' 버튼이 그대로 남는다.
      await _loadAllOutstanding();
      if (mounted) _load(withRequestTabs: false);
    } catch (e) {
      if (mounted) ToastHelper.showError('지급정보 갱신에 실패했습니다');
      debugPrint('❌ 스냅샷 갱신 실패: $e');
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  /// [PII-DOC-R0.2] 이체에서 제외된 건을 **사유별로** 설명한다.
  ///
  ///   예전에는 제외 전부가 "계좌 정보 미확인"이라는 한 문장이었다.
  ///   이전 방식 급여와 낡은 계좌 검토와 중간정산 lock은 관리자가 할 일이
  ///   각각 다른데 같은 말을 듣고 있었다. CF 오류 문자열을 그대로 붙이지도
  ///   않는다 — 기술문은 복구 방법을 말해주지 않는다.
  Future<void> _explainTransferBlocks(MarkTransferResult result) async {
    final counts = result.reasonCounts;
    if (counts.isEmpty) {
      // 구버전 서버 응답 — 사유를 모른다. 모른다는 사실을 말하지, 추측하지 않는다.
      if (result.allSkipped.isNotEmpty && mounted) {
        ToastHelper.showWarning(
            '${result.allSkipped.length}건 이체 제외 · 목록에서 상태 확인');
      }
      return;
    }
    if (!mounted) return;

    final lines = counts.entries
        .map((e) => '• ${TransferBlockCode.labelOf(e.key)} ${e.value}건\n'
            '  ${TransferBlockCode.actionOf(e.key)}')
        .join('\n\n');

    await DialogHelper.showAlert(
      context,
      title: '이체에서 제외된 건이 있습니다',
      message: '${result.transferredNow}건은 이체 완료로 처리했습니다.\n'
          '아래 ${result.allSkipped.length}건은 처리하지 않았습니다.\n\n$lines',
      icon: Icons.info_outline,
      iconColor: AppColors.warning,
    );
  }

  /// 단건 이체가 거절됐을 때 — 같은 어휘로 설명한다.
  Future<void> _explainSingleBlock(TransferBlockedException e) async {
    if (!mounted) return;
    final code = e.code;
    await DialogHelper.showAlert(
      context,
      title: '이체 완료 처리를 하지 않았습니다',
      message: code == null
          ? '이체할 수 없는 상태예요 · 목록에서 상태 확인'
          : '${TransferBlockCode.labelOf(code)}\n\n${TransferBlockCode.actionOf(code)}',
      icon: Icons.info_outline,
      iconColor: AppColors.warning,
    );
  }

  /// [12-06 감사8 F1] 지급 준비 조회로 받은 근로자별 **현재** 계좌 버전 — 이체 판정(엑셀·카드)이 서버 이체와 같은
  ///   낡음 판정(stalePaymentSnapshot)을 하게 한다. 조회하지 못한 근로자는 맵에 없다 → '현재 계좌 확인 불가'.
  Map<String, CurrentAccountVersions> _currentAccountVersions() => {
        for (final e in _readiness.entries)
          e.key: (account: e.value.accountVersion, bankbook: e.value.bankbookVersion),
      };

  /// 카드에 표시할 계좌 한 줄 — 출처는 확정 시점 스냅샷이다.
  ///
  /// 스냅샷이 없으면 계좌를 지어내지 않고 **왜 없는지**를 말한다.
  /// 여러 계좌로 나뉜 경우(확정 사이에 계좌가 바뀐 경우)도 그대로 드러낸다.
  String _bankLineFor(List<AttendanceModel> recs) {
    final plan = buildTransferExportPlan(
      records: recs,
      names: const {},
      currentVersions: _currentAccountVersions(), // [12-06 감사8 F1] 카드 계좌 줄도 엑셀·서버와 같은 판정
      decrypt: EncryptionHelper.decrypt,
      formatDate: FormatHelper.formatDateDot,
    );
    if (plan.rows.length == 1) {
      final r = plan.rows.first;
      return '${r.bankName} ${EncryptionHelper.maskAccountNumber(r.accountNumber)}';
    }
    if (plan.rows.length > 1) {
      return '확정 시점 계좌 ${plan.rows.length}개 — 분리 이체 필요';
    }
    if (plan.blocked.isNotEmpty) return plan.blocked.first.reason.label;
    if (plan.notApplicable.isNotEmpty) return kNotApplicableLabel;
    return '계좌 정보 없음';
  }

  // ══════════════════════════════════════════════════════════
  // 연/월 네비게이션
  // ══════════════════════════════════════════════════════════

  void _changeYear(int delta) {
    // M3: _isLoading=true를 여기서 세팅 → _load() 내 중복 setState 방지
    setState(() { _selectedYear += delta; _resetFilters(); _isLoading = true; });
    _load();
  }

  void _changeMonth(int delta) {
    setState(() {
      var m = _selectedMonth + delta;
      if (m > 12) { m = 1;  _selectedYear++; }
      if (m < 1)  { m = 12; _selectedYear--; }
      _selectedMonth = m;
      _resetFilters();
      _isLoading = true; // M3
    });
    _load();
  }

  void _setPayType(String? type) {
    setState(() {
      _selectedPayType = (_selectedPayType == type) ? null : type;
      _selectedWeek = null;
      _selectedDay  = null;
      _selectedIds.clear();
      _recomputeDerived(); // H1
    });
  }

  void _resetFilters() {
    _selectedPayType = null;
    _selectedWeek    = null;
    _selectedDay     = null;
    _selectedIds.clear();
    _batchMode = false;
  }

  // ══════════════════════════════════════════════════════════
  // 주차 계산 (월~일 기준)
  // ══════════════════════════════════════════════════════════

  // ══════════════════════════════════════════════════════════
  // 주차 계산 — PayslipPeriodHelper.weeksOfMonth와 반드시 동일 기준 유지
  // ══════════════════════════════════════════════════════════
  //
  // 귀속 원칙: 월요일이 속한 달의 주차로 계산한다.
  //   예) 6/29(월)~7/5(일) → 6월 5주차  (7월 1주차 ❌)
  //       7/7(월)~7/13(일) → 7월 1주차
  //
  // ❌ 절대 금지: firstDay.subtract(...) 방식 — 이전 달 월요일까지 역산하면
  //   해당 달에 속하지 않는 주가 1주차로 잘못 표기된다.
  static List<DateTimeRange> _calcWeekRanges(int year, int month) {
    return PayslipPeriodHelper.weeksOfMonth(year, month)
        .map((w) => DateTimeRange(start: w.start, end: w.end))
        .toList();
  }

  static String _weekRangeLabel(DateTimeRange range, int baseMonth) {
    final s = range.start;
    final e = range.end;
    final startLabel = s.month != baseMonth ? '${s.month}/${s.day}' : '${s.day}';
    final endLabel   = e.month != baseMonth ? '${e.month}/${e.day}' : '${e.day}';
    return '$startLabel~$endLabel';
  }

  // ══════════════════════════════════════════════════════════
  // 필터링 + 그룹핑
  // ══════════════════════════════════════════════════════════

  List<MapEntry<String, List<AttendanceModel>>> _getFilteredGroups() {
    // [W1 12-07] 주급 보기만 주차 구간(첫 주 월요일 ~ 마지막 주 일요일 · 다음 달로 넘어감)을 본다.
    //   그 밖(전체·월급·일급)은 달력 월 그대로 — 다음 달 날짜가 월 보기·엑셀 월 내보내기에 섞이지 않는다.
    var recs = (_selectedPayType == 'weekly' ? _weekWindowRecords : _allRecords).toList();

    // 1. 급여형태 필터
    if (_selectedPayType != null) {
      recs = recs.where((r) {
        final t = r.wageDetail?.payScheduleType;
        if (t == null) return false;
        return switch (_selectedPayType!) {
          'monthly' => t == 'monthly',
          'weekly'  => t == 'weekly',
          'daily'   => t == 'same_day' || t == 'next_day',
          _         => true,
        };
      }).toList();
    }

    // 2. 서브필터 (workDate 기준 — 실제 근무한 날짜로 필터)
    if (_selectedPayType == 'weekly' && _selectedWeek != null) {
      final weeks = _calcWeekRanges(_selectedYear, _selectedMonth);
      final idx = _selectedWeek! - 1;
      if (idx >= 0 && idx < weeks.length) {
        final range = weeks[idx];
        recs = recs.where((r) {
          final wd = r.workDate;
          final d = FormatHelper.toKstDate(wd);
          return !d.isBefore(DateTime.utc(range.start.year, range.start.month, range.start.day))
              && !d.isAfter(DateTime.utc(range.end.year, range.end.month, range.end.day));
        }).toList();
      }
    } else if (_selectedPayType == 'daily' && _selectedDay != null) {
      final day = _selectedDay!;
      recs = recs.where((r) {
        final wd = r.workDate;
        return FormatHelper.toKstDate(wd) == day;
      }).toList();
    }

    // 3. 그룹핑 (uid::YYYY-MM-DD)
    // [W2 12-07] 묶음 키 = 지급 예정일의 KST 달력일(Kst.dayKey) — 기기 시간대 성분으로 만들지 않는다.
    final map = <String, List<AttendanceModel>>{};
    for (final r in recs) {
      final duePart = _dueKeyPart(r.paymentDueDate);
      (map['${r.userId}::$duePart'] ??= []).add(r);
    }

    // 4. 검색 필터
    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      map.removeWhere((key, _) {
        final uid  = key.split('::').first;
        final name = (_userBankCache[uid]?['name'] ?? uid).toLowerCase();
        return !name.contains(q);
      });
    }

    // 5. 정렬: 미이체(연체→오늘→예정) → 이체완료
    // M1: sort 비교자 내 _earliestDue() O(m) 중복 호출 제거 — 사전 계산
    final entries = map.entries.toList();
    final today = _today; // M2: DateTime.now() 반복 호출 방지
    final dueCache     = {for (final e in entries) e.key: _earliestDue(e.value)};
    final overdueMap   = {for (final e in entries) e.key: (dueCache[e.key]?.isBefore(today) ?? false)};
    final dueTodayMap  = {for (final e in entries) e.key: (dueCache[e.key] == today)};
    return entries
      ..sort((a, b) {
        final aXfer = a.value.every((r) => r.wageStatus == AttendanceModel.wageTransferred);
        final bXfer = b.value.every((r) => r.wageStatus == AttendanceModel.wageTransferred);
        if (!aXfer &&  bXfer) return -1;
        if ( aXfer && !bXfer) return 1;
        if (!aXfer) {
          // overdueMap/dueTodayMap은 entries와 동일 키 집합으로 생성되므로 이론상 항상 존재하나
          // setState 타이밍 경쟁 방어용 null 안전 폴백 적용
          final aOver  = overdueMap[a.key]  ?? false;
          final bOver  = overdueMap[b.key]  ?? false;
          final aToday = dueTodayMap[a.key] ?? false;
          final bToday = dueTodayMap[b.key] ?? false;
          if ( aOver && !bOver)  return -1;
          if (!aOver &&  bOver)  return 1;
          if ( aToday && !bToday) return -1;
          if (!aToday &&  bToday) return 1;
        }
        return 0;
      });
  }

  // ── 미이체 날짜별 인원 수 계산 ────────────────────────────
  Map<DateTime, int> _buildPendingCountByDate() {
    final usersByDate = <DateTime, Set<String>>{};
    for (final r in _allRecords) {
      if (!r.isPayableForTransfer) continue; // [.6-P1]
      final due = r.paymentDueDate;
      if (due == null) continue;
      final key = FormatHelper.toKstDate(due);
      (usersByDate[key] ??= {}).add(r.userId);
    }
    return usersByDate.map((k, v) => MapEntry(k, v.length));
  }

  // 이체현황 탭 일급 날짜 필터 — CarrotStyleCalendar 바텀시트
  Future<void> _showDayCalendar() async {
    // [R6 J27 D11] 선택 달 범위 = 근무일 키(KST 달력일). 달력 칸(연·월·일 성분)을 키로 바꿔 비교한다 —
    //   칸의 시간대 표현(local 자정 · UTC 키)과 무관하게 그 달만 고를 수 있다(예전 minDate/maxDate 시각 비교와 같은 KST 답).
    final firstDay = DateTime.utc(_selectedYear, _selectedMonth, 1);
    final lastDay  = DateTime.utc(_selectedYear, _selectedMonth + 1, 0);
    final picked = await DialogHelper.showSheet<DateTime>(
      context,
      isScrollControlled: true,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36, height: 4,
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: AppColors.grey300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            CarrotStyleCalendar(
              mode: CalendarMode.single,
              focusedMonth: firstDay,
              selectedDate: _selectedDay,
              enabledDayPredicate: (d) {
                final k = Kst.dayOfCivil(d);
                return !k.isBefore(firstDay) && !k.isAfter(lastDay);
              },
              allowPastDates: true,
              onDateSelected: (date) => Navigator.pop(ctx, date),
            ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() { _selectedDay = DateTime.utc(picked.year, picked.month, picked.day); _recomputeDerived(); }); // H1
    }
  }

  Future<void> _showPendingCalendar() async {
    final countByDate = _buildPendingCountByDate();
    final picked = await DialogHelper.showSheet<DateTime>(
      context,
      isScrollControlled: true,
      builder: (ctx) => _PendingCalendarSheet(
        initialDate: _selectedTransferDate,
        countByDate: countByDate,
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedTransferDate = DateTime.utc(picked.year, picked.month, picked.day);
        _recomputeDerived(); // H1: 날짜 변경 → pendingGroups 재계산
      });
    }
  }

  // ── 미이체 탭: paymentDueDate 기준 필터 ──────────────────
  List<MapEntry<String, List<AttendanceModel>>> _getPendingGroups() {
    final target = _selectedTransferDate;
    final recs = _allRecords.where((r) {
      // [.6-P1] 지급 대상 + [12-06 감사8 F1] 승인된 중간정산이 잡은 근무일은 그 정산 카드로 지급한다 — 미이체 목록·합계에 두 번 세지 않는다(서버 settlementLocked).
      //   [B7] 공용 대상 계약 AttendanceModel.isPayableNow 하나(서버 홈 미이체 srvHomeUnpaidWage 와 같은 대상).
      if (!r.isPayableNow) return false;
      // [.81] 월 범위 진입 — 날짜로 거르지 않는다(지급 예정일이 없는 건도 이 달 미이체다).
      if (widget.pendingWholeMonth) return true;
      final due = r.paymentDueDate;
      if (due == null) return false;
      return FormatHelper.toKstDate(due) == target;
    }).toList();

    final map = <String, List<AttendanceModel>>{};
    for (final r in recs) {
      // [12-06 감사8 F10] 묶음 키도 위 필터와 같은 KST 달력일(기기 시간대 성분 X) — 공용 [_dueKeyPart].
      final duePart = _dueKeyPart(r.paymentDueDate);
      (map['${r.userId}::$duePart'] ??= []).add(r);
    }

    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      map.removeWhere((key, _) {
        final uid  = key.split('::').first;
        final name = (_userBankCache[uid]?['name'] ?? uid).toLowerCase();
        return !name.contains(q);
      });
    }

    return map.entries.toList();
  }

  // ── 그룹 헬퍼 ────────────────────────────────────────────
  static DateTime get _today => FormatHelper.toKstDate(AppClock.now());

  String _uidFromKey(String key) => key.split('::').first;

  /// [W2 12-07] 묶음 키의 날짜 부분 — 지급 예정일의 KST 달력일 `YYYY-MM-DD`(없으면 `no_date`).
  static String _dueKeyPart(DateTime? due) => due == null ? 'no_date' : Kst.dayKey(due);

  /// [W2 12-07] 묶음 키 → 지급 예정일 **근무일 키**(`DateTime.utc` · [_today] 와 같은 축).
  ///   예전 `DateTime.tryParse('YYYY-MM-DD')` 는 기기 local 자정을 만들어 UTC 키인 `_today` 와
  ///   `==` 가 늘 거짓(오늘 표시 불가), isBefore·difference 는 시차만큼 어긋났다(당일 '초과' · D-n 하루 차이).
  DateTime? _dueDateFromKey(String key) => dueDateFromGroupKey(key);

  DateTime? _earliestDue(List<AttendanceModel> recs) {
    final dates = recs
        .map((r) => r.paymentDueDate)
        .whereType<DateTime>()
        .map(FormatHelper.toKstDate)
        .toList()
      ..sort();
    return dates.isEmpty ? null : dates.first;
  }

  bool _groupIsOverdue(List<AttendanceModel> recs) {
    final due = _earliestDue(recs);
    return due != null && due.isBefore(_today);
  }

  bool _groupIsDueToday(List<AttendanceModel> recs) {
    final due = _earliestDue(recs);
    return due != null && due == _today;
  }

  String? _scheduleLabel(List<AttendanceModel> recs) {
    for (final r in recs) {
      final t = r.wageDetail?.payScheduleType;
      if (t != null) return PaymentDueDateCalculator.label(t);
    }
    return null;
  }

  // [B7 실행 경계] 이체·선택·확인창·알림 실행값 전용(wageDetail 만) — 화면 표시 합계는 SettledNetSum(전역 교체 금지).
  int _sumNet(List<AttendanceModel> recs) => recs.fold(0, (acc, r) {
    final wd = r.wageDetail;
    return wd == null ? acc : acc + wd.effectiveNetWage;
  });

  int get _selectedNet =>
      _sumNet(_allRecords.where((r) => _selectedIds.contains(r.id)).toList());

  // ══════════════════════════════════════════════════════════
  // 이체 처리
  // ══════════════════════════════════════════════════════════

  Future<void> _markWorker(List<AttendanceModel> recs) async {
    if (_blockStaleWrite()) return; //
    if (_isTransferring || recs.isEmpty) return;
    setState(() => _isTransferring = true);
    try {
      final uid = context.read<UserProvider>().currentUser?.uid ?? '';
      if (uid.isEmpty) { ToastHelper.showError('로그인 정보를 확인해주세요'); return; }

      // 서버로 가는 값은 사람 이름 그대로다 — 번호를 섞으면 기록이 오염된다.
      // 모르면 null — '이름 없음'을 사람 이름처럼 서버에 넘기지 않는다.
      final workerName = _knownNotifyName(recs.first.userId);
      // 확인 문구에만 번호를 붙인다 — 이체는 되돌리기 어렵다.
      final workerLabel = _addresseeOf(recs.first.userId);
      final net = _sumNet(recs);
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: '이체 완료 처리', // [5C.2-P2] ACTION 용어 통일
        message: '$workerLabel\n${FormatHelper.formatWage(net)} (${recs.length}건)을\n이체 완료 처리할까요?\n은행 이체를 마친 건만 처리해 주세요.',
        confirmText: '이체 완료 처리',
        cancelText: '취소',
        icon: Icons.payment_outlined,
      );
      if (confirmed != true || !mounted) return;

      final tnResult = await _showTransferNoteDialog();
      if (tnResult.cancelled || !mounted) return; // back = cancel, finally resets _isTransferring
      // [PAYROLL-V3-CONNECTED] 확인·메모 창을 보는 사이 이 목록이 이전 조회가 됐으면 이체 처리하지 않는다.
      if (_blockStaleWrite()) return;
      final note = tnResult.note;

      // skippedCount 추적 후 실제 처리 건수만 성공으로 표시
      // skip 원인별 메시지 구분 (계좌 미확인 vs 중간정산 lock)
      final MarkTransferResult result;
      if (recs.length == 1) {
        // [PII-DOC-R0.2] 거절은 예외로 올라온다 — 아래 catch에서 사유별로 설명한다.
        final r  = recs.first;
        final wd = r.wageDetail;
        result = await _payService.markTransferred(
          attendanceId:  r.id,
          businessId:    r.businessId,
          transferNote:  note,
          workerUserId:  r.userId,
          workerName:    workerName,
          businessName:  r.businessName,
          finalWage:     wd?.effectiveNetWage ?? 0,
          applicationId: r.applicationId,
        );
      } else {
        final nameByUid = _notifyNameByUid;
        result = await _payService.markTransferredBatch(
          attendanceIds:     recs.map((r) => r.id).toList(),
          businessId:        recs.first.businessId,
          transferNote:      note,
          notificationInfos: buildTransferNotificationInfos(
            records: recs, workerNameByUid: nameByUid),
        );
        if (mounted && result.allSkipped.isNotEmpty) {
          await _explainTransferBlocks(result);
        }
      }
      if (mounted) {
        final outcome =
            workerTransferOutcome(requested: recs.length, result: result);
        final processedCount = outcome.processed;
        if (processedCount > 0) {
          ToastHelper.showSuccess('$processedCount건 이체 완료 처리되었습니다');
        }
        if (outcome.already > 0) {
          ToastHelper.showInfo('${outcome.already}건은 이미 이체 완료된 항목이에요');
        }
        // [R8-P1D] 서버가 바꾼 것은 attendance 뿐이다 — 요청 목록은 그대로다.
        _refreshAfterMutation(base: true);
      }
    } on TransferBlockedException catch (e) {
      // [PII-DOC-R0.2] 실패가 아니라 **하지 않은 것**이다. 기술문 대신 할 일을 말한다.
      debugPrint('ℹ️ 이체 제외: $e');
      await _explainSingleBlock(e);
      if (mounted) _refreshAfterMutation(base: true);
    } catch (e) {
      debugPrint('❌ 이체 완료 처리 실패: $e');
      // [impl_59] 예외 문자열 0 — 보여도 되는 서버 문구, 아니면 다시 읽은 상태를 보라는 안내.
      // [P567-COPY] 서버 결과 모름은 '하지 못했어요'로 단정하지 않는다 — 알려진 거절은 기존 사유.
      if (mounted) {
        if (e is FirebaseFunctionsException && actionOutcomeUnknown(e)) {
          ToastHelper.showWarning(transferMarkOutcomeUnknownMessage);
        } else {
          ToastHelper.showError(adminActionErrorMessage(e, fallback: transferMarkFailedMessage));
        }
      }
      // 실패해도 서버가 일부를 바꿨을 수 있다 — 추측하지 않고 서버에서 다시 읽는다.
      if (mounted) _load(withRequestTabs: false);
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  Future<void> _markBatch() async {
    // 단건(_markWorker)과 같은 기준 — 입구와 두 확인 창 뒤 쓰기 직전에 본다.
    if (_blockStaleWrite()) return;
    if (_isTransferring || _selectedIds.isEmpty) return;
    setState(() => _isTransferring = true);
    // 확인 창에 보인 대상 = 실제로 보낼 대상. 창을 보는 사이 목록·선택이 바뀌면 쓰지 않는다.
    final ids = _selectedIds.toList(growable: false);
    final idSet = ids.toSet();
    final gen0 = _recordsGen;
    final selectedRecords = _allRecords.where((r) => idSet.contains(r.id)).toList();
    final selectedNet = _sumNet(selectedRecords);
    try {
      final ok = await DialogHelper.showConfirm(
        context,
        title: '일괄 이체 완료 처리', // [5C.2-P2] ACTION 용어 통일
        message: '선택된 ${ids.length}건 (${FormatHelper.formatWage(selectedNet)})을\n이체 완료 처리할까요?\n은행 이체를 마친 건만 처리해 주세요.',
        confirmText: '이체 완료 처리',
        cancelText: '취소',
      );
      if (ok != true || !mounted) return;
      final uid = context.read<UserProvider>().currentUser?.uid ?? '';
      if (uid.isEmpty) { ToastHelper.showError('로그인 정보를 확인해주세요'); return; }

      final tnResult = await _showTransferNoteDialog();
      if (tnResult.cancelled || !mounted) return; // back = cancel, finally resets _isTransferring
      // [F291-C11] 쓰기 직전 — 이전 조회 결과가 됐거나, 확인 창을 보는 사이 목록·선택이 바뀌었으면 쓰지 않는다.
      if (_blockStaleWrite()) return;
      if (gen0 != _recordsGen || !setEquals(_selectedIds, idSet)) {
        ToastHelper.showWarning('목록이 새로 바뀌었어요. 다시 확인하고 선택해 주세요.');
        return;
      }
      final note = tnResult.note;

      if (selectedRecords.isEmpty || selectedRecords.length != ids.length) {
        if (mounted) ToastHelper.showError('이체할 항목을 찾을 수 없습니다. 화면을 새로고침하세요');
        return;
      }
      final nameByUid = _notifyNameByUid;

      final batchResult = await _payService.markTransferredBatch(
        attendanceIds:     ids,
        businessId:        selectedRecords.first.businessId,
        transferNote:      note,
        notificationInfos: buildTransferNotificationInfos(
          records: selectedRecords, workerNameByUid: nameByUid),
      );
      if (mounted && batchResult.allSkipped.isNotEmpty) {
        await _explainTransferBlocks(batchResult);
      }
      if (mounted) {
        // 서버가 이번에 실제로 바꾼 건수만 말한다.
        //   선택 수에서 skip을 빼면 이미 이체돼 있던 건이 새로 처리된 것처럼
        //   섞인다 — 같은 목록을 다시 보내도 늘 성공 건수가 나왔다.
        final processedCount = batchResult.transferredNow;
        if (processedCount > 0) {
          ToastHelper.showSuccess('$processedCount건 이체 완료 처리되었습니다');
        }
        if (batchResult.alreadyTransferred.isNotEmpty) {
          ToastHelper.showInfo(
              '${batchResult.alreadyTransferred.length}건은 이미 이체 완료된 항목이에요');
        }
        // [R8-P1D] processed id 를 서버가 돌려주지 않는다 — 성공 행을 추측해
        //   패치하지 않고 base 를 서버에서 다시 읽는다. skip 된 행은 서버의
        //   원래 값 그대로 돌아온다.
        _refreshAfterMutation(base: true);
      }
    } catch (e) {
      debugPrint('❌ 일괄 이체 실패: $e');
      if (mounted) {
        // 부분 성공 구분:
        // 이전 청크가 서버에서 확인 완료된 경우 → 확인된 건수와 함께 안내
        // 첫 청크부터 실패(confirmedProcessedCount == 0) → 기존 에러 표시
        if (e is PartialBatchException && e.confirmedProcessedCount > 0) {
          ToastHelper.showWarning(
            '일부 이체 처리가 완료되었습니다.\n'
            '확인된 완료 ${e.confirmedProcessedCount}건 · 나머지는 목록에서 확인해 주세요.',
          );
        } else {
          // [impl_59] 예외 문자열(청크 오류 목록) 0 — 첫 실패 원인으로 안내를 고른다.
          final cause = e is PartialBatchException ? (e.firstError ?? e) : e;
          if (cause is FirebaseFunctionsException && actionOutcomeUnknown(cause)) {
            ToastHelper.showWarning(transferBatchOutcomeUnknownMessage); // [P567-COPY] 결과 모름
          } else {
            ToastHelper.showError(adminActionErrorMessage(cause, fallback: transferBatchFailedMessage));
          }
        }
        _load(withRequestTabs: false);
      }
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  // PATCH-8.1 (ADMIN-DESIGN-11.1): GAP-TRANSFER-NOTE-BACK-01 closure
  // 기존 String? 반환은 null(back)과 ''(skip)을 동일하게 collapse →
  // system back이 implicit skip처럼 금융 mutation을 진행시키는 문제 해소.
  // Dart record 사용: file-private, 서비스/모델 확장 없음.
  //   cancelled=true  → system back → financial mutation 차단
  //   cancelled=false → 건너뛰기(note:null) 또는 입력(note:text) → mutation 진행
  Future<({bool cancelled, String? note})> _showTransferNoteDialog() async {
    // _TransferNoteDialog(StatefulWidget)이 ctrl을
    // 직접 소유하고 State.dispose()에서 해제한다.
    // addPostFrameCallback dispose 패턴 제거.
    final raw = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _TransferNoteDialog(initialNote: _lastTransferNote),
    );
    // null = system back = 취소 → caller에서 financial mutation 차단
    if (raw == null) return (cancelled: true, note: null);
    // '' / whitespace = 건너뛰기 or empty 확인 = explicit proceed without note
    final trimmed = raw.trim().isEmpty ? null : raw.trim();
    if (trimmed != null) _lastTransferNote = trimmed;
    return (cancelled: false, note: trimmed);
  }

  // ── 엑셀 내보내기 ─────────────────────────────────────────
  // 이체현황 탭 — 회계/세무용 건별 상세 시트
  Future<void> _exportCsv(
      List<AttendanceModel> pendingRecs,
      List<AttendanceModel> allFilteredRecs,
  ) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final bizName   = widget.businessName ?? widget.businessId;
      final typeLabel = _payTypeDisplayLabel(_selectedPayType);
      final suffix    = typeLabel != null ? '_$typeLabel' : '';
      await PayrollExcelHelper.exportPayrollDetail(
        context:    context,
        records:    allFilteredRecs,
        knownProfiles: _cachedProfilesFor(allFilteredRecs),
        title:      '$bizName $_selectedYear년 $_selectedMonth월 급여현황$suffix',
        filename:   '${bizName}_$_selectedYear년$_selectedMonth월_급여현황$suffix.xlsx',
        businessId: widget.businessId,
      );
    } catch (e) {
      debugPrint('❌ 엑셀 내보내기 실패: $e');
      if (mounted) ToastHelper.showError('엑셀 내보내기에 실패했습니다');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  /// 엑셀용 이름·번호를 이 화면 캐시(`_userBankCache` — 같은 사업장 · 같은 purposeWorkerDirectory
  ///   `getUsersBatch` 결과)에서 만든다. 기록의 근로자 **모두**의 이름이 캐시에 있을 때만 — 하나라도 없으면 null 을
  ///   돌려 헬퍼가 예전처럼 서버에서 읽는다(빠진 이름을 빈 칸으로 내보내지 않는다).
  WorkerProfiles? _cachedProfilesFor(List<AttendanceModel> recs) {
    final names = <String, String>{};
    final personNos = <String, String>{};
    for (final uid in recs.map((r) => r.userId).toSet()) {
      final c = _userBankCache[uid];
      final name = c?['name'];
      if (c == null || name == null) return null;
      names[uid] = name;
      final no = c['personNo'];
      if (no != null) personNos[uid] = no;
    }
    return (names: names, personNos: personNos);
  }

  // 미이체 탭 — 은행 이체 전용 단순 시트
  //
  // 조용히 파일을 만들지 않는다.
  //   먼저 무엇이 나가고 무엇이 왜 빠지는지 보여준 뒤, 사용자가 그 숫자를
  //   보고 누른다. 버튼에 적힌 행 수와 파일의 행 수는 같다.
  Future<void> _exportPendingCsv(List<AttendanceModel> pendingRecs) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    TransferExportPlan? plan;
    try {
      plan = await PayrollExcelHelper.prepareTransferPlan(
        records:    pendingRecs,
        businessId: widget.businessId,
        profiles:   _cachedProfilesFor(pendingRecs),
        currentVersions: _currentAccountVersions(),
      );
    } catch (e) {
      debugPrint('❌ 이체 목록 준비 실패: $e');
      if (mounted) ToastHelper.showError('이체 목록을 준비하지 못했습니다');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
    if (plan == null || !mounted) return;

    final confirmed = await _showTransferPlanSheet(plan);
    if (confirmed != true || !mounted) return;

    setState(() => _isExporting = true);
    try {
      final d       = _selectedTransferDate;
      final bizName = widget.businessName ?? widget.businessId;
      await PayrollExcelHelper.exportTransferList(
        context:  context,
        plan:     plan,
        title:    '$bizName ${d.year}년 ${d.month}월 ${d.day}일 미이체 목록',
        filename: '${bizName}_${d.year}년${d.month}월${d.day}일_미이체목록.xlsx',
      );
    } catch (e) {
      debugPrint('❌ 미이체 엑셀 내보내기 실패: $e');
      if (mounted) ToastHelper.showError('엑셀 내보내기에 실패했습니다');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  /// 이체자료 준비 시트 — 대상 / 포함 / 확인 필요 / 지급 대상 아님.
  ///
  /// 확인 필요한 사람은 여기서 **이름과 사유**로 보인다. 그냥 버리지 않는다.
  Future<bool?> _showTransferPlanSheet(TransferExportPlan plan) {
    return DialogHelper.showSheet<bool>(
      context,
      isScrollControlled: true,
      builder: (ctx) {
        final s = ResponsiveHelper.bodyStyle(ctx);
        // [UI-INTEGRATION.33] 대량 사업장 건수·금액 — 천 단위 구분, 값은 남는 폭 안에서 공백·구분점 뒤로 줄바꿈
        //   ('12,345건' 안에서는 끊지 않는다).
        String n(int v) => FormatHelper.formatNumber(v);
        Widget line(String label, String value, {Color? color}) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Expanded(child: Text(label, style: s.copyWith(color: AppColors.grey600))),
                const SizedBox(width: 8),
                Flexible(
                  flex: 2,
                  child: Text(TextLayout.phrases(value),
                      semanticsLabel: value,
                      textAlign: TextAlign.end,
                      style: s.copyWith(
                          fontWeight: FontWeight.w700,
                          color: color ?? AppColors.textPrimary)),
                ),
              ]),
            );

        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.8),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('이체자료 준비',
                      style: ResponsiveHelper.titleStyle(ctx)
                          .copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 14),
                  line('전체 대상',
                      '${n(plan.totalWorkers)}명 · ${n(plan.totalRecords)}건'),
                  line('엑셀 포함',
                      '${n(plan.exportedWorkers)}명 · ${n(plan.exportedRecords)}건'
                      ' (${n(plan.rowCount)}행)',
                      color: AppColors.infoDark),
                  if (plan.blockedRecords > 0)
                    line('확인 필요',
                        '${n(plan.blockedWorkers)}명 · ${n(plan.blockedRecords)}건',
                        color: AppColors.error),
                  if (plan.notApplicableRecords > 0)
                    line(kNotApplicableLabel,
                        '${n(plan.notApplicableWorkers)}명 · '
                        '${n(plan.notApplicableRecords)}건',
                        color: AppColors.grey500),
                  const Divider(height: 22),
                  line('이체 금액 합계',
                      FormatHelper.formatWage(plan.exportedTotal)),
                  if (plan.partialWorkers > 0) ...[
                    const SizedBox(height: 6),
                    // 시트 안내 호칭 = '근무자'(인원 수 표현 그대로 · 엑셀 머리글 아님) ·
                    //   낱말 사이에서만 줄을 바꾸고(keepWords) 읽는 이름은 제어문자 없는 원문(semanticsLabel). 값 · 문장 · 색 · 크기 · 분기 그대로.
                    Text(
                      TextLayout.keepWords(
                          '일부 건만 포함된 근무자 ${plan.partialWorkers}명 — '
                          '같은 사람이 포함과 확인 필요 양쪽에 있습니다.'),
                      semanticsLabel:
                          '일부 건만 포함된 근무자 ${plan.partialWorkers}명 — '
                          '같은 사람이 포함과 확인 필요 양쪽에 있습니다.',
                      style: ResponsiveHelper.tinyStyle(ctx,
                          color: AppColors.grey600),
                    ),
                  ],
                  if (plan.blocked.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text('확인 필요',
                        style: s.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    ...plan.blocked.map((b) => Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 9),
                          decoration: BoxDecoration(
                            color: AppColors.errorBg,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Expanded(
                                  child: Text(b.workerName,
                                      style: s.copyWith(
                                          fontWeight: FontWeight.w700)),
                                ),
                                Text('${b.recordCount}건',
                                    style: ResponsiveHelper.tinyStyle(ctx,
                                        color: AppColors.grey600)),
                              ]),
                              const SizedBox(height: 2),
                              Text(b.reason.label,
                                  style: ResponsiveHelper.smallStyle(ctx,
                                      color: AppColors.error)),
                              Text(b.reason.action,
                                  style: ResponsiveHelper.tinyStyle(ctx,
                                      color: AppColors.grey600)),
                            ],
                          ),
                        )),
                  ],
                  const SizedBox(height: 18),
                  ElevatedButton(
                    onPressed: plan.hasAnything
                        ? () => Navigator.of(ctx).pop(true)
                        : null,
                    child: Text(plan.hasAnything
                        ? '${plan.rowCount}행 엑셀 다운로드'
                        : '다운로드할 대상이 없습니다'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text('닫기'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static String? _payTypeDisplayLabel(String? type) => PayScheduleGroupText.of(type);

  // ── 중간정산 ──────────────────────────────────────────────

  /// APPROVED → CANCELED — attendance lock 해제 공식 경로
  Future<void> _cancelApprovedSettlement(InterimSettlementRequestModel req) async {
    if (_isTransferring) return;
    // [P12] 첫 await(사유 창) 전에 잠근다 — 창이 뜨기 전 연타가 두 번 들어오지 않는다. 창을 닫으면 finally 가 푼다.
    setState(() => _isTransferring = true);
    try {
    // 취소 사유 입력 (선택)
    final reason = await DialogHelper.showTextInput(
      context,
      title: '중간정산 승인 취소',
      message: '은행 이체 전에만 승인을 취소해 주세요.\n\n'
          '앱의 승인·급여 잠금만 풀려요.\n은행 이체는 취소되지 않아요.',
      hintText: '취소 사유 (선택)',
      maxLength: 200,
      maxLines: 2,
      confirmText: '승인 취소',
      cancelText: '닫기',
      confirmColor: AppColors.error,
      icon: Icons.cancel_outlined,
      iconColor: AppColors.error,
    );
    if (!mounted) return; // dialog dismissed
    // reason == null 이면 사용자가 닫기 선택 → 중단
    if (reason == null) return;

      await _payService.cancelApprovedSettlement(
        req: req,
        cancelReason: reason.trim().isEmpty ? null : reason.trim(),
      );
      if (!mounted) return;
      ToastHelper.showSuccess('중간정산 승인이 취소되었습니다.');
      // [R8-P1D] callableCancelApprovedInterimSettlement 는 요청 문서와
      //   attendance lock 을 함께 바꾼다 — 둘 다 읽는다.
      _refreshAfterMutation(base: true, settlements: true);
    } catch (e) {
      if (!mounted) return;
      debugPrint('❌ 중간정산 승인 취소 실패: $e');
      ToastHelper.showError(adminActionErrorMessage(e, fallback: interimApprovalCancelFailedMessage)); // [impl_59] 예외 문자열 0
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  /// PENDING → APPROVED (이체예정일 지정 + 근로자 FCM)
  Future<void> _approveSettlement(InterimSettlementRequestModel req) async {
    if (_isTransferring) return;
    setState(() => _isTransferring = true);
    try {
      // 1단계: 이체예정일 선택
      // [DECIDE1 W7 · SCAN_wage_dates_weekly_audit_1 §7] 오늘 = **KST** 달력일(기기 시간대 무관).
      //   달력 선택기는 기기 local 날짜(civil)로 다루므로 KST 성분으로 local 날짜를 만든다. 고른 값(picked)은
      //   사용자가 고른 달력일 그대로 보낸다(서비스의 civil 성분 → YYYY-MM-DD 계약 · Kst.dayOf 로 재해석하지 않음).
      final range = interimTransferPickerRange();
      final picked = await showDatePicker(
        context: context,
        initialDate: range.today,
        firstDate: range.today,
        lastDate: range.last,
        helpText: '이체 예정일 선택',
        confirmText: '확인',
        cancelText: '취소',
      );
      if (picked == null || !mounted) return;

      // 2단계: 확인 다이얼로그
      // 확인창 안내 호칭 = '근무자'(알림 받는 사람 · 첫 줄 이름 호칭 그대로).
      final ok = await DialogHelper.showConfirm(
        context,
        title: '중간정산 승인',
        message: '${req.workerName}님의 중간정산을 승인합니다.\n'
            '기간: ${req.periodLabel} (${req.recordCount}건)\n'
            '금액: ${FormatHelper.formatWage(req.netAmount)}\n'
            '이체 예정일: ${DateFormat('yyyy년 MM월 dd일').format(picked)}\n\n'
            '승인 시 근무자에게 알림이 전송됩니다.',
        confirmText: '승인',
        cancelText: '취소',
      );
      if (ok != true || !mounted) return;

      await _payService.approveInterimSettlementWithDate(
        req: req,
        scheduledTransferDate: picked,
      );
      if (mounted) {
        ToastHelper.showSuccess('중간정산 승인 완료 — 이체 예정일: ${DateFormat('MM/dd').format(picked)}');
        // [R8-P1D] 승인은 attendance 에 lock(activeInterimSettlementId)을 건다.
        //   요청 목록만 읽으면 잠긴 급여가 잠기지 않은 것처럼 남는다.
        _refreshAfterMutation(base: true, settlements: true);
      }
    } catch (e) {
      // [impl_58] 예외 문자열을 붙이지 않는다 — 처리와 같은 안내(금액 형식 WAGE_VALUE_INVALID · 계좌 스냅샷 · 서버 문구 · 일반).
      if (mounted) ToastHelper.showError(interimProcessErrorMessage(e));
      // [12-06 감사8 F4] 결과 모름이면 승인됐을 수 있다 — 잠금·요청 상태를 다시 읽는다.
      if (mounted && wageActionMayHaveApplied(e)) _refreshAfterMutation(base: true, settlements: true);
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  /// APPROVED → PROCESSED (출근기록 wageTransferred 원자 처리)
  Future<void> _processSettlement(InterimSettlementRequestModel req) async {
    if (_isTransferring) return;
    setState(() => _isTransferring = true);
    try {
      final ok = await DialogHelper.showConfirm(
        context,
        title: '중간정산 이체 처리',
        message: '${req.workerName}님의 중간정산을 이체 완료 처리합니다.\n'
            '기간: ${req.periodLabel} (${req.recordCount}건)\n'
            '금액: ${FormatHelper.formatWage(req.netAmount)}\n\n'
            '처리 시 해당 출근기록이 모두 이체완료 상태로 변경됩니다.',
        confirmText: '이체 처리',
        cancelText: '취소',
      );
      if (ok != true || !mounted) return;
      final tnResult = await _showTransferNoteDialog();
      if (tnResult.cancelled || !mounted) return; // back = cancel, finally resets _isTransferring
      await _payService.processInterimSettlement(req: req, transferNote: tnResult.note);
      if (mounted) {
        ToastHelper.showSuccess('이체 처리 완료');
        // 요청은 PROCESSED, 급여는 이체완료 — 한 화면에서 둘이
        //   함께 맞아야 한다. 한쪽만 갱신하지 않는다.
        _refreshAfterMutation(base: true, settlements: true);
      }
    } catch (e) {
      // [AUD-3 M4] 승인 뒤 계좌 변경 등 서버 거절은 다음 할 일('승인 취소' → 계좌 갱신 → 다시 승인)로 말한다 — 예외 문자열 0.
      if (mounted) ToastHelper.showError(interimProcessErrorMessage(e));
      // [12-06 감사8 F4] 결과 모름이면 이체 처리됐을 수 있다 — 다시 처리하지 않게 상태를 다시 읽는다.
      if (mounted && wageActionMayHaveApplied(e)) _refreshAfterMutation(base: true, settlements: true);
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  Future<void> _rejectSettlement(InterimSettlementRequestModel req) async {
    if (_isTransferring) return;
    // _RejectReasonDialog(StatefulWidget)이 ctrl을
    // 직접 소유하고 State.dispose()에서 해제한다.
    // addPostFrameCallback dispose 패턴 제거.
    // [P12] 첫 await(사유 창) 전에 잠근다 — 예전 는 창이 떠 있는 동안 다른 버튼이 비활성으로 보이는 것을
    //   피하려고 늦게 잠갔지만, 창은 모달이라 다른 버튼을 누를 수 없고, 늦게 잠그면 창이 뜨기 전 연타로 사유 창이
    //   두 번 열려 거절이 두 번 나갈 수 있다. 다른 처리(변경요청 거절 등)와 같은 순서로 맞춘다.
    setState(() => _isTransferring = true);
    try {
      final reason = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => const _RejectReasonDialog(
          title: '중간정산 거절',
          hintText: '거절 사유를 입력하세요',
        ),
      );
      if (reason == null || reason.isEmpty || !mounted) return;
      await _payService.rejectInterimSettlement(
          req: req, rejectReason: reason);
      if (mounted) {
        ToastHelper.showSuccess('거절 처리되었습니다');
        // [R8-P1D] PENDING 요청만 REJECTED 로 바뀐다. lock 이 걸리기 전 상태라
        //   attendance 는 건드리지 않는다 — 급여 목록을 다시 읽지 않는다.
        _refreshAfterMutation(settlements: true);
      }
    } catch (e) {
      debugPrint('❌ 중간정산 거절 실패: $e');
      if (mounted) ToastHelper.showError(adminActionErrorMessage(e, fallback: interimRejectFailedMessage)); // [impl_59] 예외 문자열 0
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  // ── 변경요청 ──────────────────────────────────────────────
  Future<void> _approveChangeRequest(PaymentChangeRequestModel req) async {
    if (_isTransferring) return;
    setState(() => _isTransferring = true);
    try {
      final ok = await DialogHelper.showConfirm(
        context,
        title: '지급방식 변경 승인',
        message: '${req.workerName}님의 변경 요청을 승인하시겠습니까?\n'
            '${req.changeDescription}\n'
            '효력: ${req.effectiveFrom}부터 (다음 지급 주기)',
        confirmText: '승인',
        cancelText: '취소',
      );
      if (ok != true || !mounted) return;
      await _payService.approveChangeRequest(requestId: req.id, businessId: req.businessId);
      if (mounted) {
        ToastHelper.showSuccess('변경 요청이 승인되었습니다');
        // [R8-P1D] 승인은 요청 문서만 바꾼다. 이미 확정된 급여의 지급방식은
        //   그대로다 — R6.4 대로 효력은 다음 계산에서 서버가 적용한다.
        _refreshAfterMutation(changeRequests: true);
      }
    } catch (e) {
      // [impl_42] PCR_RELATION_MISMATCH(PENDING 보류)는 일반 실패가 아니다 · 그 밖은 서버 문구(예외 문자열 0)
      if (mounted) {
        final held = requestHeldMessageOf(e);
        held != null
            ? ToastHelper.showWarning(held)
            : ToastHelper.showError(requestFailureMessageOf(e, fallback: '처리에 실패했습니다. 잠시 뒤 다시 시도해 주세요.'));
      }
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }

  Future<void> _rejectChangeRequest(PaymentChangeRequestModel req) async {
    if (_isTransferring) return;
    // _RejectReasonDialog(StatefulWidget)이 ctrl을
    // 직접 소유하고 State.dispose()에서 해제한다.
    // addPostFrameCallback dispose 패턴 제거.
    setState(() => _isTransferring = true);
    try {
      final reason = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => const _RejectReasonDialog(
          title: '지급방식 변경 거절',
          hintText: '거절 사유',
        ),
      );
      if (reason == null || reason.isEmpty || !mounted) return;
      await _payService.rejectChangeRequest(
          requestId: req.id, businessId: req.businessId, rejectReason: reason);
      if (mounted) {
        ToastHelper.showSuccess('거절 처리되었습니다');
        _refreshAfterMutation(changeRequests: true);
      }
    } catch (e) {
      // [impl_42] PCR_RELATION_MISMATCH(PENDING 보류)는 일반 실패가 아니다 · 그 밖은 서버 문구(예외 문자열 0)
      if (mounted) {
        final held = requestHeldMessageOf(e);
        held != null
            ? ToastHelper.showWarning(held)
            : ToastHelper.showError(requestFailureMessageOf(e, fallback: '처리에 실패했습니다. 잠시 뒤 다시 시도해 주세요.'));
      }
    } finally {
      if (mounted) setState(() => _isTransferring = false);
    }
  }
}
