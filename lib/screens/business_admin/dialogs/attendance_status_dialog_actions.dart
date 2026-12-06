part of 'attendance_status_dialog.dart';

// 당일 근태 창 — 확인·하단 막대·노쇼/초기화 묶음 동작(본 파일에서 옮김 · 동작 그대로)
extension _AttStatusActions on _AttendanceStatusDialogState {
  // adminConfirmed는 관리자 내부 워크플로 전용 필드다.
  // 지원자 앱(schedule_card)은 wageStatus/checkIn/checkOut/status 기준으로만 상태를 표시하며
  // adminConfirmed를 참조하지 않는다 — 의도된 설계.
  // 알림도 발송하지 않는다: 1차 확인은 관리자 정산 준비 단계이고,
  // 지원자에게는 최종 마감(wageConfirmed) 시점에만 급여 알림이 전송된다.
  Future<void> _confirmWorker(ApplicationModel app) async {
    if (_isLoading) return;
    final attendance = _attendanceMap[app.id];
    if (attendance == null) return;
    setState(() => _isLoading = true);
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableBatchAdminConfirm, {'businessId': _selectedBusinessId, 'attendanceIds': [attendance.id], 'confirmed': true});
      if (!mounted) return;
      setState(() {
        _attendanceMap[app.id] = attendance.copyWith(adminConfirmed: true);
        _selectedIds.remove(app.id);
        _hasChanges = true;
        _rebuildStatusCache();
        _rebuildTabWorkers();
      });
    } catch (e) {
      debugPrint('❌ 확인 처리 실패: $e');
      if (mounted) ToastHelper.showError('확인 처리 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _unconfirmWorker(ApplicationModel app) async {
    if (_isLoading) return;
    final attendance = _attendanceMap[app.id];
    if (attendance == null) return;
    setState(() => _isLoading = true);
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableBatchAdminConfirm, {'businessId': _selectedBusinessId, 'attendanceIds': [attendance.id], 'confirmed': false});
      if (!mounted) return;
      setState(() {
        _attendanceMap[app.id] = attendance.copyWith(adminConfirmed: false);
        _hasChanges = true;
        _rebuildStatusCache();
        _rebuildTabWorkers();
      });
    } catch (e) {
      debugPrint('❌ 확인 취소 실패: $e');
      if (mounted) ToastHelper.showError('확인 취소 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 선택 인원 기반 확인/취소 고정 바 — 선택된 근무자 중 대상이 있을 때만 표시
  Widget _buildSelectionConfirmBar(ThemeData theme) {
    final tabWorkers = _tabWorkers[_currentTabIndex];
    final selectedWorkers = tabWorkers.where((a) => _selectedIds.contains(a.id)).toList();

    final confirmable = selectedWorkers.where((a) {
      final att = _attendanceMap[a.id];
      final isDone = att?.wageStatus == AttendanceModel.wageCalculated ||
                     att?.wageStatus == AttendanceModel.wageConfirmed ||
                     att?.wageStatus == AttendanceModel.wageTransferred ||
                     att?.status == AttendanceModel.statusNoShow;
      return !isDone &&
          att?.checkIn != null && att?.checkOut != null &&
          att?.adminConfirmed != true &&
          att?.status != AttendanceModel.statusNoShow;
    }).toList();

    final cancellable = selectedWorkers.where((a) {
      final att = _attendanceMap[a.id];
      final isDone = att?.wageStatus == AttendanceModel.wageCalculated ||
                     att?.wageStatus == AttendanceModel.wageConfirmed ||
                     att?.wageStatus == AttendanceModel.wageTransferred ||
                     att?.status == AttendanceModel.statusNoShow;
      return !isDone && att?.adminConfirmed == true;
    }).toList();

    if (confirmable.isEmpty && cancellable.isEmpty) return const SizedBox.shrink();

    return SafeArea(
      top: false,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: ResponsiveHelper.spacing(context, 10),
        ),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border(top: BorderSide(color: AppColors.border)),
          boxShadow: [
            BoxShadow(
              color: AppColors.shadow08,
              blurRadius: 8,
              offset: const Offset(0, -3),
            ),
          ],
        ),
        child: Row(
          children: [
            if (confirmable.isNotEmpty) Expanded(
              child: ElevatedButton.icon(
                onPressed: () => _batchGroupConfirm(confirmable),
                icon: Icon(Icons.check_circle_outline, size: ResponsiveHelper.iconSize(context, 16)),
                // [5B.2B] adminConfirmed action: "확인 N명" → "근태 확인 N명" (Application/급여 확정과 구분)
                label: Text('근태 확인 ${confirmable.length}건'),
                // [DU305] 행동색은 누른 결과를 말한다(Standards §9.1·§12.2) — 일반 확인 진행은 brand 채움.
                //   확정 상태의 녹색은 상태 표시(처리현황·배지)에만 둔다.
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.brand,
                  foregroundColor: AppColors.textOnDark,
                  // 주 CTA 시각 높이 최소 52(Standards §82) — 테마 최소 48 위에 이 바만 올린다. 내용이 크면 그대로 늘어난다.
                  minimumSize: const Size(64, 52),
                  padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 12)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  textStyle: ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            if (confirmable.isNotEmpty && cancellable.isNotEmpty)
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
            if (cancellable.isNotEmpty) Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _batchGroupCancelConfirm(cancellable),
                icon: Icon(Icons.undo_outlined, size: ResponsiveHelper.iconSize(context, 16)),
                label: Text('취소 ${cancellable.length}건'),
                // [DU305] 근태 확인 표시만 되돌린다(서버 confirmed:false, 급여 처리된 건은 대상 밖) — 손실·책임 행동이 아니므로
                //   경고색이 아닌 보조 외곽선(일괄 바 보조 행동과 같은 textPrimary·grey300)으로 둔다.
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.grey300),
                  // 같은 바의 근태 확인과 높이를 맞춘다(두 버튼이 한 줄에 함께 설 때 어긋나지 않게).
                  minimumSize: const Size(64, 52),
                  padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 12)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  textStyle: ResponsiveHelper.bodyStyle(context).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // WriteBatch 500 ops 제한 관련:
  // 그룹 확인/취소는 당일 한 사업장의 한 파트(업무유형+시간대) 단위로 실행된다.
  // 실제 서비스에서 단일 파트에 500명이 동시에 근무하는 경우는 현실적으로 불가능하다.
  // (일반 아르바이트 사업장 최대 규모 기준 파트당 50~100명 수준)
  // 따라서 단순 batch 1개 사용으로 충분하다. 분할 처리 불필요.
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_batchGroupConfirmLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _batchGroupConfirm(List<ApplicationModel> confirmable) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('attendanceStatus._isLoading', this), () => _batchGroupConfirmLocked(confirmable));

  Future<void> _batchGroupConfirmLocked(List<ApplicationModel> confirmable) async {
    if (_isLoading) return;
    final ok = await DialogHelper.showConfirm(
      context,
      title: '근태 일괄 확인',
      message: '${confirmable.length}명의 근태를 확인 완료 처리합니까?',
      confirmText: '근태 확인',
      icon: Icons.check_circle_outline,
      confirmColor: AppColors.brand, // [DU305] 일반 확인 진행 = brand(§9.1)
    );
    if (!ok || !mounted) return;
    setState(() => _isLoading = true);
    try {
      final attendanceIds = confirmable
          .map((a) => _attendanceMap[a.id]?.id)
          .whereType<String>()
          .toList();
      await ApiTransport.instance.callRaw(ApiFns.callableBatchAdminConfirm, {'businessId': _selectedBusinessId, 'attendanceIds': attendanceIds, 'confirmed': true});
      if (!mounted) return;
      setState(() {
        for (final a in confirmable) {
          final att = _attendanceMap[a.id];
          if (att != null) _attendanceMap[a.id] = att.copyWith(adminConfirmed: true);
          _selectedIds.remove(a.id);
        }
        _isLoading = false;
        _hasChanges = true;
        _rebuildStatusCache();
        _rebuildTabWorkers();
      });
    } catch (e) {
      debugPrint('❌ 그룹 전체 확인 실패: $e');
      if (!mounted) return;
      ToastHelper.showError('그룹 전체 확인 실패');
    } finally {
      if (mounted && _isLoading) setState(() => _isLoading = false);
    }
  }

  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_batchGroupCancelConfirmLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _batchGroupCancelConfirm(List<ApplicationModel> cancellable) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('attendanceStatus._isLoading', this), () => _batchGroupCancelConfirmLocked(cancellable));

  Future<void> _batchGroupCancelConfirmLocked(List<ApplicationModel> cancellable) async {
    if (_isLoading) return;
    final ok = await DialogHelper.showConfirm(
      context,
      title: '그룹 전체 취소',
      message: '${cancellable.length}명의 확인을 일괄 취소합니까?',
      confirmText: '취소 처리',
      icon: Icons.undo_outlined,
      confirmColor: AppColors.brand, // [DU305] 되돌릴 수 있는 확인 표시 해제 — 손실 행동이 아니므로 brand(§9.1)
    );
    if (!ok || !mounted) return;
    setState(() => _isLoading = true);
    try {
      final attendanceIds = cancellable
          .map((a) => _attendanceMap[a.id]?.id)
          .whereType<String>()
          .toList();
      await ApiTransport.instance.callRaw(ApiFns.callableBatchAdminConfirm, {'businessId': _selectedBusinessId, 'attendanceIds': attendanceIds, 'confirmed': false});
      if (!mounted) return;
      setState(() {
        for (final a in cancellable) {
          final att = _attendanceMap[a.id];
          if (att != null) _attendanceMap[a.id] = att.copyWith(adminConfirmed: false);
        }
        _isLoading = false;
        _hasChanges = true;
        _rebuildStatusCache();
        _rebuildTabWorkers();
      });
    } catch (e) {
      debugPrint('❌ 그룹 전체 취소 실패: $e');
      if (!mounted) return;
      ToastHelper.showError('그룹 전체 확인 취소 실패');
    } finally {
      if (mounted && _isLoading) setState(() => _isLoading = false);
    }
  }

  /// 하단 버튼 바
  /// footer 두 보조 행동(명단 출력·급여관리).
  ///   큰 글자에서 아이콘이 버튼 왼쪽 테두리에 붙었다(안쪽 가로 여백 0). 안쪽 가로 여백을 4(4/8 그리드)로 둔다.
  ///   두 버튼 모두 [아이콘 + 간격 + 한 줄 글자]가 실제 버튼 안쪽 폭에 들어가면 기존 가로 배치를 그대로 쓰고,
  ///   하나라도 안 들어가면 둘 다 아이콘 위·글자 아래로 바꾼다(두 행동의 위계를 같게, 글자 축소·말줄임 0).
  ///   판단은 실제 폭(LayoutBuilder)과 실제 글자 배율·버튼 글자 스타일(위젯 → 버튼 테마 → 기본값 순)로 한 줄 폭을 잰다.
  Widget _buildFooterActions(BuildContext context, ThemeData theme) {
    final enabled = _confirmedWorkers.isNotEmpty;
    final wageAllowed = enabled &&
        // [R6 J21·J20] 이 창이 고른 사업장(실제 대상)으로 묻고 네 상태를 구독한다.
        AdminPermissions.of(context).check(Perm.manageWage, _selectedBusinessId) == PermissionCheck.allowed;
    final between = ResponsiveHelper.spacing(context, 12);
    final iconSize = ResponsiveHelper.iconSize(context, 18);
    final scaler = MediaQuery.textScalerOf(context);
    final iconGap = scaler.scale(1) <= 1.0 ? 8.0 : 4.0;
    const hPad = 4.0;
    final printLabel = TextLayout.keepWords('명단 출력');
    const wageLabel = '급여관리';
    final labelStyle = OutlinedButtonTheme.of(context).style?.textStyle?.resolve(const <WidgetState>{}) ??
        const OutlinedButton(onPressed: null, child: SizedBox.shrink()).defaultStyleOf(context).textStyle?.resolve(const <WidgetState>{}) ??
        DefaultTextStyle.of(context).style;
    double oneLine(String s) {
      final tp = TextPainter(
        text: TextSpan(text: s, style: labelStyle),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        locale: Localizations.maybeLocaleOf(context),
        maxLines: 1,
      )..layout();
      final w = tp.width;
      tp.dispose();
      return w;
    }

    ButtonStyle style(Color fg, Color side) => OutlinedButton.styleFrom(
          foregroundColor: fg,
          side: BorderSide(color: side),
          padding: EdgeInsets.symmetric(horizontal: hPad, vertical: ResponsiveHelper.spacing(context, 12)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        );

    return LayoutBuilder(builder: (lctx, c) {
      final inner = (c.maxWidth - between) / 2 - 2 * hPad;
      final inRow = iconSize + iconGap + oneLine(printLabel) <= inner && iconSize + iconGap + oneLine(wageLabel) <= inner;
      Widget body(IconData icon, Widget label) => inRow
          ? Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: iconSize),
              SizedBox(width: iconGap),
              Flexible(child: label),
            ])
          : Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: iconSize),
              const SizedBox(height: 4),
              label,
            ]);
      return Row(
        children: [
          // 명단 출력 버튼 — [DU305] 줄은 낱말 사이에서만 바꾼다. 화면 읽기·검색·시험 기준은 원문 그대로다.
          Expanded(
            child: OutlinedButton(
              onPressed: enabled ? _showPrintPreview : null,
              style: style(enabled ? theme.primaryColor : AppColors.grey500, enabled ? theme.primaryColor : AppColors.grey300),
              child: body(Icons.print_outlined, Text(printLabel, semanticsLabel: '명단 출력', textAlign: TextAlign.center)),
            ),
          ),
          SizedBox(width: between),
          // 급여관리 버튼 — OutlinedButton (보조 액션)
          Expanded(
            child: OutlinedButton(
              onPressed: wageAllowed ? _showWageConfirmDialog : null,
              style: style(enabled ? theme.primaryColor : AppColors.grey400, enabled ? theme.primaryColor : AppColors.grey300),
              child: body(Icons.payments, const Text(wageLabel, textAlign: TextAlign.center)),
            ),
          ),
        ],
      );
    });
  }

  Widget _buildBottomBar(ThemeData theme) {
    return AppModalFooter(
      child: Builder(builder: (context) {
        final selectedFinal = _selectedFinalConfirmedApps;
        return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 처리현황 + 마감 버튼
          _buildProgressRow(theme),
          // 마감취소 버튼 (최종확정 근무자 선택 시 표시)
          if (selectedFinal.isNotEmpty) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _batchCancelFinal,
                icon: Icon(
                  Icons.lock_open_outlined,
                  size: ResponsiveHelper.iconSize(context, 18),
                ),
                label: Text('마감취소 (${selectedFinal.length}명)'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.brand,
                foregroundColor: AppColors.textOnDark,
                padding: EdgeInsets.symmetric(
                  vertical: ResponsiveHelper.spacing(context, 12),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
        SizedBox(height: ResponsiveHelper.spacing(context, 12)),
        // 기존 버튼들 — 배치·여백은 _buildFooterActions
        _buildFooterActions(context, theme),
        ],
        );
      }),
    );
  }

  /// 처리현황 Row
  Widget _buildProgressRow(ThemeData theme) {
    final processedCount = _processedCount;
    final isAllProcessed = _confirmedWorkers.isNotEmpty && processedCount == _confirmedWorkers.length;
    // Tab 2 (확인완료) 실제 인원
    // _tabWorkers[2] = adminConfirmed==true && !isDone — Tab 표시 인원과 항상 동일
    // raw adminConfirmed count 미사용:
    //   isDone 이동 후에도 attendanceMap의 adminConfirmed=true가 잔존할 수 있어
    //   처리완료 인원과 중복 집계될 위험을 차단
    final confirmedTabCount = _tabWorkers[2].length;

    // [COMMON-TEXT-LAYOUT.28] 큰 글자에서 한 줄을 넘쳤다(9px) — 두 묶음으로 나눠, 모자라면
    //   '· 확인완료 N건' 묶음이 통째로 다음 줄로 간다.
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 2,
      children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
        if (isAllProcessed) ...[
          const Icon(Icons.check_circle, size: 14, color: AppColors.success),
          const SizedBox(width: 4),
        ],
        const Text('처리 완료 ',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
        Text(
          '$processedCount/${_confirmedWorkers.length}건',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: isAllProcessed ? AppColors.success : theme.primaryColor,
          ),
        ),
        ]),
        if (confirmedTabCount > 0)
          Row(mainAxisSize: MainAxisSize.min, children: [
          const Text('  ·  ',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
          Text(
            '확인완료 $confirmedTabCount건',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.info,
            ),
          ),
          ]),
      ],
    );
  }

  /// 급여 확정 다이얼로그 열기
  Future<void> _showWageConfirmDialog() async {
    if (_isLoading) return;
    if (_confirmedWorkers.isEmpty) {
      ToastHelper.showWarning('급여 확정할 인원이 없습니다');
      return;
    }

    if (_selectedBusinessId == null) {
      ToastHelper.showWarning('사업장을 선택해주세요');
      return;
    }

    final businessName = _businessNameMap[_selectedBusinessId] ?? '사업장';

    // 최신 출퇴근 기록·workDetail을 Firestore에서 재조회
    setState(() => _isLoading = true);
    try {
      final appIds = _confirmedWorkers.map((w) => w.id).toList();
      final attendanceFuture = _getAttendanceRecords(appIds);
      final workDetailFuture = _getWorkDetailTimes();
      // [ROOT-FUTURE] 나중에 await 하는(또는 앞에서 return 하면 아예 await 하지 않는) future — 먼저 실패해도 '처리되지 않은 오류'(Crashlytics fatal)로 새지 않게. await 하는 곳은 그대로 같은 오류를 받는다.
      workDetailFuture.ignore();
      _attendanceMap = await attendanceFuture;
      if (!mounted) return;
      _workDetailTimeMap = await workDetailFuture;
      if (!mounted) return;
    } catch (e) {
      debugPrint('❌ 출퇴근 기록 재조회 실패: $e');
      if (mounted) ToastHelper.showError('출퇴근 기록을 불러오는 데 실패했습니다');
      return;
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
    _rebuildStatusCache();
    _rebuildTabWorkers();

    final hasChanges = await showDialog<bool>(
      context: context,
      barrierDismissible: false, // [M-3] 외부 탭으로 null 반환 시 부모 _hasChanges 미갱신 → 목록 UI 미반영 버그
      builder: (context) => WageConfirmDialog(
        date: _kstDay,
        businessId: _selectedBusinessId!,
        businessName: businessName,
        workers: _confirmedWorkers,
        attendanceMap: _attendanceMap,
        userMap: _userMap,
        workDetailTimeMap: _workDetailTimeMap,
        // onConfirmed/onClose에서 _loadData() 미호출
        // — 다이얼로그 열려 있는 동안은 부모 화면이 보이지 않으므로 갱신 불필요
        // — 다이얼로그 닫힌 후 hasChanges 반환값으로 아래에서 1회만 호출
      ),
    );

    // 변경사항 있으면 당일명단도 변경 표시
    if (hasChanges == true && mounted) {
      _hasChanges = true;
      await _loadData();
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 명단 출력
  // ═══════════════════════════════════════════════════════════

  /// PDF 명단 미리보기 표시
  Future<void> _showPrintPreview() async {
    if (_isLoading) return;
    if (_confirmedWorkers.isEmpty) {
      ToastHelper.showWarning('출력할 인원이 없습니다');
      return;
    }

    final rootNav = Navigator.of(context, rootNavigator: true);

    // 로딩 다이얼로그 표시
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (loadingContext) => PopScope(
        canPop: false,
        child: Center(
          child: Container(
            padding: ResponsiveHelper.cardPadding(loadingContext),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(ResponsiveHelper.spacing(loadingContext, 16)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const LoadingWidget(),
                SizedBox(height: ResponsiveHelper.spacing(loadingContext, 16)),
                Text(
                  '명단 생성 중...',
                  style: ResponsiveHelper.bodyStyle(loadingContext),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    AttendanceListData? data;
    Uint8List? pdfBytes;
    try {
      // 사업장 이름 가져오기
      final businessName = _businessNameMap[_selectedBusinessId] ?? '사업장';

      // 데이터 변환 (이미 로드된 _workDetailTimeMap 사용)
      data = AttendanceListPdf.convertFromDialogData(
        businessName: businessName,
        date: _kstDay,
        confirmedWorkers: _confirmedWorkers,
        userMap: _userMap,
        workTypeMap: _workDetailTimeMap,
      );

      // ✅ PDF 생성 (폰트는 generatePdf 내부에서 자동 로드)
      // [PERF impl_19] 문서 만들기는 별도 isolate(로딩 창이 도는 동안 화면이 멈칫하지 않게 · 실패 시 이 자리)
      pdfBytes = await AttendanceListPdf.generatePdf(data, offMain: true);
    } catch (e, stack) {
      debugPrint('❌ 명단 출력 실패: $e\n$stack');
      if (mounted) ToastHelper.showError('명단 출력 실패');
    } finally {
      if (rootNav.mounted && rootNav.canPop()) rootNav.pop();
    }

    if (data == null || pdfBytes == null) return;

    await Future<void>.delayed(Duration.zero);

    // ✅ 미리 생성된 PDF로 바로 미리보기 표시
    if (mounted) {
      await AttendanceListPdf.showPreviewWithBytes(
        context: context,
        data: data,
        pdfBytes: pdfBytes,
        confirmedWorkers: _confirmedWorkers,
        userMap: _userMap,
        businessName: data.businessName,
        date: _kstDay,
      );
    }
  }

  /// 슬롯별 workDetails에서 업무유형별 시간·급여 정보 조회
  ///
  /// TO 템플릿이 아닌 슬롯 문서를 우선 읽어 날짜별 수정 사항을 반영한다.
  /// workers를 넘기면 해당 근무자들의 slotId 기반으로 조회; null이면 _confirmedWorkers 사용.
  /// [AH-V2-04A.1] 실제 로딩은 WorkDetailTimeService가 담당한다.
  ///   관리자 Home도 같은 서비스를 써서 동일한 근무시간 기준을 갖는다.
  Future<Map<String, dynamic>> _getWorkDetailTimes([List<ApplicationModel>? workers]) =>
      _reads.workDetailTimes(workers ?? _confirmedWorkers);


  // ═══════════════════════════════════════════════════════════
  // 선택 관련 메서드
  // ═══════════════════════════════════════════════════════════

  /// 전체 선택/해제 — 검색 필터가 활성화된 경우 화면에 보이는 인원만 대상
  void _toggleSelectAll(bool value) {
    final before = Set<String>.of(_selectedIds); // [DU305] 선택이 늘 때만 맞춘다
    setState(() {
      _selectAll = value;
      if (value) {
        _selectedIds.clear();
        final tabWorkers = _tabWorkers[_currentTabIndex];
        final visibleWorkers = _nameFilter.isEmpty
            ? tabWorkers
            : tabWorkers.where((app) {
                final name = _userMap[app.uid]?.name ?? '';
                return name.contains(_nameFilter);
              }).toList();
        for (var app in visibleWorkers) {
          final status = _getAttendanceStatus(app);
          if (status['status'] != 'noshow') {
            _selectedIds.add(app.id);
          }
        }
      } else {
        _selectedIds.clear();
      }
    });
    if (value && _selectedIds.any((id) => !before.contains(id))) _revealAfterSelection(list: true); // [DU305]
  }

  /// [DU305] 선택 직후 맞춤 — 상단이 넘쳐 따로 스크롤되는 상태(상단 창의 maxScrollExtent > 0)에서만 움직인다.
  ///   상단이 다 보이는 배치(W BASE 등)에서는 아무것도 움직이지 않는다.
  ///   1) 상단 창: 일괄 버튼 첫 줄(출근·퇴근, 선택 건수 포함)이 다 보이게 최소 거리로 맞춘다.
  ///   2) [list] 이면 목록 창: 화면 순서상 첫 선택 카드의 위쪽 min(카드 높이, 창 높이) 구간이 다 보이게 최소 거리로 맞춘다.
  ///   이미 다 보이면 그 창은 움직이지 않는다. 다음 frame(선택 확인 바·건수 줄이 반영된 배치)에서 잰다.
  ///   선택·권한·근태 처리·서버 경로는 바꾸지 않는다 — 스크롤 위치만 바꾼다.
  void _revealAfterSelection({required bool list}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectedIds.isEmpty) return;
      final stepCtx = _batchStepRowKey.currentContext;
      if (stepCtx == null) return;
      final top = Scrollable.maybeOf(stepCtx)?.position;
      if (top == null || !top.hasContentDimensions || top.maxScrollExtent <= 0) return;
      _revealInScrollable(stepCtx);
      if (list) {
        final cardCtx = _firstSelectedCardKey.currentContext;
        if (cardCtx != null) _revealInScrollable(cardCtx);
      }
    });
  }

  /// [DU305] [target] 의 위쪽 min(높이, 창 높이) 구간이 가장 가까운 스크롤 창 안에 다 보이게 최소 거리로 움직인다.
  ///   아래에 있으면 그 구간 아래끝을 창 아래끝에, 위에 있으면 위끝을 창 위끝에 맞춘다. 이미 보이면 그대로다.
  void _revealInScrollable(BuildContext target) {
    final box = target.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final pos = Scrollable.maybeOf(target)?.position;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (pos == null || viewport == null || !pos.hasContentDimensions) return;
    final h = box.size.height < pos.viewportDimension ? box.size.height : pos.viewportDimension;
    final rect = Rect.fromLTWH(0, 0, box.size.width, h);
    final alignTop = viewport.getOffsetToReveal(box, 0.0, rect: rect).offset;
    final alignBottom = viewport.getOffsetToReveal(box, 1.0, rect: rect).offset;
    double? goal;
    if (pos.pixels < alignBottom - 0.5) {
      goal = alignBottom;
    } else if (pos.pixels > alignTop + 0.5) {
      goal = alignTop;
    }
    if (goal == null) return;
    final clamped = goal.clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    if ((clamped - pos.pixels).abs() <= 0.5) return;
    pos.animateTo(clamped, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  /// 상태 기반 스마트 선택
  // ─── 배치 노쇼 처리 ───────────────────────────────────────────

  // 노쇼 배치 WriteBatch 500 ops 제한:
  // 노쇼 대상은 당일 단일 사업장의 '미출근(pending)' 인원에 한정된다.
  // 레코드가 없는 경우 set(), 있는 경우 update() 1 op씩이므로 targets.length개의 op가 발생한다.
  // 현실적 최대 규모(하루 수백 명)는 단일 batch(500 ops)로 충분하다.
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_showBatchNoShowDialogLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _showBatchNoShowDialog(List<ApplicationModel> targets) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('attendanceStatus._isLoading', this), () => _showBatchNoShowDialogLocked(targets));

  Future<void> _showBatchNoShowDialogLocked(List<ApplicationModel> targets) async {
    if (_isLoading) return; // 중복 실행 방어
    final names = targets.map((a) => _getIdentifiedName(a.uid)).join(', ');
    final confirmed = await DialogHelper.showDangerConfirm(
      context,
      title: '일괄 노쇼 처리',
      message: '미출근 ${targets.length}명을 노쇼 처리합니다.\n'
          '노쇼 이력이 기록되며, 최근 90일 내 노쇼가 3회 발생하면\n'
          '24시간 동안 새로운 일자리 지원이 제한됩니다.\n\n$names',
      confirmText: '노쇼 처리',
    );
    if (!confirmed || !mounted) return;
    setState(() => _isLoading = true);

    // CF callableBatchSetNoShow 경유 — 서버에서 권한 재검증 후 배치 처리
    final entries = targets.map((app) {
      final att = _attendanceMap[app.id];
      return {
        'applicationId': app.id,
        'workDateMs': _kstDayStartMs,
        'userId': app.uid,
        'businessName': app.businessName,
        'workType': app.selectedWorkType,
        if (att != null) 'attendanceId': att.id,
      };
    }).toList();

    try {
      final result = await AlfitApi.instance.attendance.batchSetNoShow({'businessId': _selectedBusinessId, 'entries': entries});
      // TrustScore noShowCount/trustScore는 onAttendanceWageStatusChanged CF 트리거에서 서버 자동 처리
      if (!mounted) return;
      _hasChanges = true;
      // 서버가 건너뛴 건을 성공으로 말하지 않는다.
      //   서버는 근무 시작 전·급여 확정·이미 출근한 건을 skip으로 돌려준다.
      //   이전에는 응답을 읽지 않고 항상 `완료 (N명)`을 띄웠다 — 아무것도
      //   처리되지 않아도 같은 문구였다. 노쇼취소 쪽은 이미 skipped를 읽는다.
      final processed = result['processed'] as int? ?? targets.length;
      final skippedCount = (result['skipped'] as List?)?.length ?? 0;
      if (processed > 0) ToastHelper.showSuccess('노쇼 처리 완료 ($processed명)');
      // [12-06 FSM P11] 서버가 돌려준 이유로 말한다(추측 0) · 옛 응답이면 예전 문구.
      final why = noShowSkipSummary(result);
      if (why != null) {
        if (why.info != null) ToastHelper.showInfo(why.info!);
        if (why.warning != null) ToastHelper.showWarning(why.warning!);
      } else if (skippedCount > 0) {
        ToastHelper.showWarning('$skippedCount명 제외 — 아직 미출근으로 확정할 '
            '시각이 아니거나, 이미 출근·급여 처리된 건입니다');
      }
      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (노쇼).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 배치 노쇼 실패: $e');
      if (!mounted) return;
      // [12-06 FSM B4] 결과 모름 = 서버가 처리했을 수 있다 — 다시 읽고 '실패'로 단정하지 않는다.
      ToastHelper.showError(adminActionFailureMessage(e, fallback: '노쇼 처리 실패'));
      // [12-06 FSM 소급 C3] 결과 모름 — 부모 화면에도 '바뀌었을 수 있음'을 넘기고(_hasChanges), 다시 읽기 실패에
      //   '처리는 완료됐어요'를 말하는 _refreshAttendanceOnly 대신 완료를 단정하지 않는 재조회를 쓴다.
      if (actionOutcomeUnknown(e)) {
        _hasChanges = true;
        unawaited(_reloadAttendanceAfterReject());
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // 노쇼 취소 배치 WriteBatch 500 ops 제한:
  // 노쇼 취소 대상은 status == 'NO_SHOW'인 인원만이며, 1인당 1 op.
  // 현실적 규모(하루 수백 명)로 단일 batch 범위 내이다.
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_showBatchCancelNoShowDialogLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _showBatchCancelNoShowDialog(List<ApplicationModel> targets) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('attendanceStatus._isLoading', this), () => _showBatchCancelNoShowDialogLocked(targets));

  Future<void> _showBatchCancelNoShowDialogLocked(List<ApplicationModel> targets) async {
    if (_isLoading) return; // 중복 실행 방어
    final names = targets.map((a) => _getIdentifiedName(a.uid)).join(', ');
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '노쇼 취소',
      message: '잘못 처리된 노쇼를 취소합니다.\n'
          '해당 노쇼 기록은 최근 90일 집계에서 제외됩니다.\n\n$names',
      confirmText: '취소 확인',
    );
    if (!confirmed || !mounted) return;
    setState(() => _isLoading = true);

    // CF callableBatchCancelNoShow 경유 — 서버에서 wageTransferred 건 재차 방어
    final attendanceIds = targets
        .map((app) => _attendanceMap[app.id]?.id)
        .whereType<String>()
        .toList();

    try {
      final result = await AlfitApi.instance.attendance.batchCancelNoShow({'businessId': _selectedBusinessId, 'attendanceIds': attendanceIds});
      // TrustScore noShowCount/trustScore는 onAttendanceWageStatusChanged CF 트리거에서 서버 자동 처리
      if (!mounted) return;
      final processed = result['processed'] as int? ?? 0;
      final skippedCount = (result['skipped'] as List?)?.length ?? 0;
      _hasChanges = true;
      if (processed > 0) ToastHelper.showSuccess('노쇼 취소 완료 ($processed명)');
      // [12-06 FSM P11] 예전엔 모든 제외를 '이체 완료 건'이라 말했다 — 서버 이유로 말한다.
      final why = noShowSkipSummary(result);
      if (why != null) {
        if (why.info != null) ToastHelper.showInfo(why.info!);
        if (why.warning != null) ToastHelper.showWarning(why.warning!);
      } else if (skippedCount > 0) {
        ToastHelper.showWarning('$skippedCount명은 노쇼 취소에서 제외됐어요 · 상태를 확인해 주세요');
      }
      await _loadData();
    } catch (e) {
      debugPrint('❌ 노쇼 취소 실패: $e');
      if (!mounted) return;
      ToastHelper.showError(adminActionFailureMessage(e, fallback: '노쇼 취소 실패'));
      // [12-06 FSM 소급 C3] 결과 모름 — 부모 화면에도 '바뀌었을 수 있음'을 넘긴다(성공 안내 0).
      if (actionOutcomeUnknown(e)) {
        _hasChanges = true;
        unawaited(_loadData());
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ─── 배치 리셋 ───────────────────────────────────────────────

  // 리셋 배치 WriteBatch 500 ops 제한:
  // 당일 단일 사업장 전체 인원 대상이며, 리셋은 출근 기록이 있는 인원(checkIn != null)
  // 또는 결근(statusAbsent) 처리된 인원을 대상으로 한다. 일반 아르바이트 사업장
  // 최대 규모 기준 하루 수백 명 수준으로 단일 batch(500 ops) 내에서 충분히 처리 가능하다.
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_showBatchResetDialogLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _showBatchResetDialog() =>
      ActionGuard.runVoid(ActionGuard.ownerKey('attendanceStatus._isLoading', this), () => _showBatchResetDialogLocked());

  Future<void> _showBatchResetDialogLocked() async {
    if (_isLoading) return;
    final targets = _selectedIds
        .map((id) => _workerIdMap[id])
        .whereType<ApplicationModel>()
        .where((app) {
          final att = _attendanceMap[app.id];
          if (att == null) return false;
          // H-3: statusAbsent(결근)도 리셋 대상에 포함 — checkIn이 없어도 처리
          return att.checkIn != null ||
              att.status == AttendanceModel.statusAbsent ||
              // [ATTENDANCE-UNKNOWN-DEST.28] status 없음도 예전처럼 리셋 대상
              att.status == AttendanceModel.statusUnconfirmed;
        })
        .toList();
    if (targets.isEmpty) return;

    // [HIGH-04] 급여 1차확정(calculated) · 마감(confirmed) · 이체 완료(transferred) 건은 리셋 제외
    // calculated는 관리자가 계산 검토 중인 상태 — 리셋 시 급여 계산 결과 소실됨
    final wageFinalized = targets.where((app) {
      final s = _attendanceMap[app.id]?.wageStatus;
      return s == AttendanceModel.wageCalculated ||
          s == AttendanceModel.wageConfirmed ||
          s == AttendanceModel.wageTransferred;
    }).toList();

    final resetTargets = targets
        .where((app) => !wageFinalized.contains(app))
        .toList();

    if (resetTargets.isEmpty) {
      ToastHelper.showWarning('선택한 인원 모두 급여가 계산됐거나 확정/이체 완료 상태라 리셋할 수 없습니다.');
      return;
    }

    final skipMsg = wageFinalized.isNotEmpty
        ? '\n\n⚠️ 급여 확정·이체 완료 ${wageFinalized.length}명은 제외됩니다.'
        : '';
    final names = resetTargets.map((a) => _getIdentifiedName(a.uid)).join(', ');
    final confirmed = await DialogHelper.showDangerConfirm(
      context,
      title: '출퇴근 기록 리셋',
      message: '${resetTargets.length}명의 출퇴근 기록을 초기화합니다.\n'
          '출근·퇴근 시간, 급여 계산 결과가 모두 삭제됩니다.$skipMsg\n\n$names',
      confirmText: '리셋',
    );
    if (!confirmed || !mounted) return;
    setState(() => _isLoading = true);

    // CF callableBatchResetAttendance 경유 — 서버에서 급여확정 건 재차 방어
    final resetIds = resetTargets
        .map((app) => _attendanceMap[app.id]?.id)
        .whereType<String>()
        .toList();

    try {
      final result = await AlfitApi.instance.attendance.batchResetAttendance({'businessId': _selectedBusinessId, 'attendanceIds': resetIds});
      if (!mounted) return;
      final processed = result['processed'] as int? ?? 0;
      _hasChanges = true;
      ToastHelper.showSuccess('리셋 완료 ($processed명)');
      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (리셋).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 리셋 실패: $e');
      if (mounted) ToastHelper.showError('리셋 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 개별 선택/해제
  void _toggleSelection(String appId) {
    // [DU305] 이 근무를 새로 선택하면 처리 진입(일괄 버튼 첫 줄)만 맞춘다 — 목록은 사용자가 보고 있는 그 자리다.
    if (!_selectedIds.contains(appId)) _revealAfterSelection(list: false);
    setState(() {
      if (_selectedIds.contains(appId)) {
        _selectedIds.remove(appId);
        _selectAll = false;
      } else {
        _selectedIds.add(appId);
        // selectableCount는 _confirmedWorkers 전체가 아닌 현재 탭 기준으로 산정.
        //           _toggleSelectAll()과 동일한 기준을 써야 _selectAll 동기화가 정확함.
        final tabWorkers = _tabWorkers[_currentTabIndex];
        final selectableCount = tabWorkers.where((app) {
          final status = _getAttendanceStatus(app);
          return status['status'] != 'noshow';
        }).length;
        _selectAll = _selectedIds.length == selectableCount;
      }
    });
  }

  // ═══════════════════════════════════════════════════════════
  // 시간 입력 다이얼로그
  // ═══════════════════════════════════════════════════════════
}
