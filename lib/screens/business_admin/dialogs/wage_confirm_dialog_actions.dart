part of 'wage_confirm_dialog.dart';

// 급여 확정 대화상자 — 지급일 조회 · 8일차 소급 확인 · 저장 명세 다시 읽기 · 개별 확정 · 정정 · 취소 · 마감/마감 취소(서버 호출).
extension _WageConfirmActions on _WageConfirmDialogState {
  /// payScheduleType / payScheduleDay를 Firestore에서 조회 (캐시 미스 시 프리패치에서 호출)
  Future<(String?, int?)> _fetchPayScheduleType(ApplicationModel app) async {
    if (app.toId == null) return (null, null);
    try {
      final rawWd = (await readWageWorkDetails(toId: app.toId!, slotId: app.slotId)).raw;
      for (final wd in rawWd) {
        final wdMap = Map<String, dynamic>.from(wd as Map);
        final wdType = wdMap['workType'] as String? ?? '';
        if (wdType == app.selectedWorkType ||
            '${wdType}_${wdMap['startTime'] ?? ''}_${wdMap['endTime'] ?? ''}' ==
                app.workDetailId) {
          debugPrint('✅ payScheduleType Firestore 폴백: ${wdMap['payScheduleType']}');
          return (
            wdMap['payScheduleType'] as String?,
            (wdMap['payScheduleDay'] as num?)?.toInt(),
          );
        }
      }
    } catch (e) {
      debugPrint('⚠️ payScheduleType 조회 실패: $e');
    }
    return (null, null);
  }

  // ── 8일차 판정용 월 원장 — 한 번의 확인에서 한 번만 ─────────
  //   근무일수와 이전 세전 합계는 **같은 입력**(근무자·사업장·달)의 같은 조회
  //   (callableGetAdminAttendances yearMonth+userId)였는데 차례로 두 번 불렀다. 한 응답으로 둘 다 계산한다.
  //   판정291 §L50: 같은 입력·계산의 조회만 공유한다 — 다이얼로그를 열 때 미리 받아 두는 캐시는 두지 않는다.
  //   확정 금액은 서버가 트랜잭션 안에서 다시 계산한다 — 여기 값은 미리보기·경고용이다.
  Future<List<dynamic>> _day8MonthItems(
          String userId, String businessId, String yearMonth) =>
      TaxDeductionService.fetchMonthAttendanceItems(
        userId: userId,
        businessId: businessId,
        yearMonth: yearMonth,
      );

  /// daily_auto_8 타입 근무자의 당일 순서(N번째 근무일)를 확인해 소급 계산 적용
  Future<WageDetailModel> _checkAndApplyRetroactive(
    AttendanceModel attendance,
    WageDetailModel wage,
  ) async {
    final yearMonth = _toYearMonth(attendance.workDate);
    // 근무일수·이전 세전 합계를 한 번 받은 원장으로 계산한다.
    //   실패 의미는 예전 그대로 — 근무일수를 못 읽으면 0(소급 미적용), 합계 계산이 깨지면 확정 실패.
    List<dynamic>? monthItems;
    int prevDays;
    try {
      monthItems = await _day8MonthItems(
          attendance.userId, attendance.businessId, yearMonth);
      prevDays = TaxDeductionService.monthlyWorkDaysFromItems(monthItems,
          excludeAttendanceId: attendance.id);
    } catch (e) {
      // [R6 J14] 근무일수를 읽지 못했다 — '이번 달 첫 근무(0일)'로 단정하지 않는다. 미리보기는 소급 없이 두되
      //   그 사실을 알린다(확정 금액은 서버가 트랜잭션 안에서 다시 계산 · 8일차 소급도 서버 판정).
      debugPrint('⚠️ 월별 근무일수 CF 조회 실패: $e');
      prevDays = 0;
      if (mounted) {
        ToastHelper.showWarning('근무일수 확인 실패 · 미리보기에 8일차 소급 공제를 넣지 못했어요(급여 계산 때 서버가 반영)');
      }
    }

    if (prevDays + 1 == 8) {
      // 8일째: 1~7일 소급 공제
      final int prevGrossTotal;
      try {
        prevGrossTotal =
            TaxDeductionService.prevGrossTotalFromItems(monthItems!, attendance.id);
      } catch (e) {
        debugPrint('⚠️ 이전 세전 총액 계산 실패: $e');
        rethrow; // 0으로 폴백하면 소급 계산이 오계산됨 — 상위에서 급여 계산 실패로 처리
      }
      return TaxDeductionService.applyDay8Retroactive(
        day8Base: wage,
        prevGrossTotal: prevGrossTotal,
        workYear: TaxDeductionService.kstWorkYear(attendance.workDate), // [.60] 기기 시간대가 아니라 KST 연도
      );
    } else if (prevDays + 1 > 8) {
      // 9일 이상: 4대보험 + 일용근로소득세(서버 srvApplyDay9Plus 와 같은 식 · 공제 방식 표기는 daily_auto_8 유지).
      //   [12-05] 이전 미리보기는 소득세를 빼고 four_insurance_fixed 로 계산해 서버 확정액과 갈렸다.
      return TaxDeductionService.applyDay9Plus(
        base: wage,
        workYear: TaxDeductionService.kstWorkYear(attendance.workDate), // [.60] 기기 시간대가 아니라 KST 연도
      );
    }

    return wage; // 1~7일: 그대로 (고용보험만 공제)
  }

  // 이전 근무일 세전 총액 합계는 TaxDeductionService.prevGrossTotalFromItems 로 옮겼다
  //   (근무일수와 같은 원장 응답으로 계산 — 같은 조회를 두 번 부르지 않는다).

  // ═══════════════════════════════════════════════════════════
  // 8일차 소급 경고 다이얼로그
  // ═══════════════════════════════════════════════════════════

  Future<bool> _showDay8RetroactiveWarning(
    List<({String name, int retroactive, int gross, int net})> affected,
  ) async {
    if (!mounted) return false;
    return await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * AppDialogSize.subSheetHeightRatio,
        ),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: AppColors.warning, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text('8일차 소급 공제 안내', style: ResponsiveHelper.subtitleStyle(ctx)),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '이번 달 8번째 근무일입니다. 1~7일분 4대보험이 소급 공제됩니다.',
                  style: ResponsiveHelper.smallStyle(ctx, color: AppColors.grey700),
                ),
                const SizedBox(height: 12),
                ...affected.map((w) => _buildDay8WarningCard(ctx, w.name, w.retroactive, w.gross, w.net)),
                Text(
                  DeductionPolicy.day8ConfirmNote,
                  style: ResponsiveHelper.smallStyle(ctx, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.warningLight),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.info_outline, size: 14, color: AppColors.warningDark),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '계산하면 근로자에게 소급 공제 알림이 가요',
                          style: ResponsiveHelper.smallStyle(ctx, color: AppColors.warningDark),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('취소', style: TextStyle(color: AppColors.grey600)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.brand,
              foregroundColor: AppColors.textOnDark,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('확인 후 진행'),
          ),
        ],
      ),
    ) ?? false;
  }

  Widget _buildDay8WarningCard(BuildContext ctx, String name, int retroactive, int gross, int net) {
    // [12-05] 미리보기에도 하루 공제 상한을 적용한다(서버 deduction_carry 와 같은 식) — 넘는 금액은 다음 근무로.
    final due = gross - net;
    final cappedNet = DeductionPolicy.previewNetWithCap(gross: gross, totalDue: due);
    final deferred = cappedNet - net;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: ResponsiveHelper.smallStyle(ctx).copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          _buildWarningInfoRow(ctx, '소급 공제', '- ${FormatHelper.formatWage(retroactive)}', AppColors.errorDark),
          _buildWarningInfoRow(ctx, '세전 급여', FormatHelper.formatWage(gross), AppColors.grey700),
          if (deferred > 0)
            _buildWarningInfoRow(ctx, '다음 근무로 넘김', FormatHelper.formatWage(deferred), AppColors.grey700),
          _buildWarningInfoRow(ctx, '실수령액(예상)', FormatHelper.formatWage(cappedNet), AppColors.successDark),
        ],
      ),
    );
  }

  Widget _buildWarningInfoRow(BuildContext ctx, String label, String value, Color valueColor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 70,
            child: Text(label, style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.grey500)),
          ),
          Expanded(child: Text(value, style: ResponsiveHelper.tinyStyle(ctx, color: valueColor).copyWith(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 개별 급여 상세 다이얼로그
  // ═══════════════════════════════════════════════════════════

  /// [.82 F2] 근태 한 건의 저장본을 읽어 이 창의 모델을 바꾼다. 성공하면 차단을 푼다.
  ///   계산 writer 를 다시 부르지 않는다(이미 성공했다). 전체 다시 읽기·폴링 없음.
  ///   실패·권한 거절·계산 안 된 값(calculatedAt 없음)이면 false — 보호(_serverDiffers)를 유지한다.
  ///   [.82-4 F2] 관리자는 규칙상 근태 문서를 직접 읽을 수 없다(firestore.rules attendance get = 본인·SA).
  ///   권한을 서버가 확인하는 callableGetAdminAttendances 로 **그 근로자·그 KST 근무일**만 받아
  ///   id 가 정확히 같은 문서만 쓴다. 급여 권한이 없으면 금액이 빠진 명세가 와서 isCalculated 가 false → 보호 유지.
  Future<bool> _reloadSavedWage(ApplicationModel app) async {
    final cur = widget.attendanceMap[app.id];
    final attId = cur?.id;
    if (cur == null || attId == null) return false;
    try {
      // 그 근무일(KST)의 [자정, 다음 자정) — 저장 직후 다시 읽기라 묶음에 미리 받은 응답을 쓰지 않는다.
      final day = Kst.dayRange(cur.workDate);
      final r = await AlfitApi.instance.attendance.getAdminAttendances({
        'businessId': widget.businessId,
        'userId': cur.userId,
        'startMs': day.start.millisecondsSinceEpoch,
        'endMs': day.end.millisecondsSinceEpoch,
      }, const ApiCallOptions(viaBundle: false));
      AttendanceModel? att;
      for (final e in (r['items'] as List<dynamic>? ?? const [])) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        final id = m.remove('id') as String? ?? '';
        if (id != attId) continue;
        m['status'] = AttendanceModel.displayStatusOfRaw(m['status']);
        att = AttendanceModel.tryFromMap(m, id);
        break;
      }
      final found = att;
      final saved = found?.wageDetail;
      if (found == null || saved == null || !saved.isCalculated) return false;
      if (!mounted) return false;
      setState(() {
        widget.attendanceMap[app.id] = found;
        _calculatedWages[app.id] = saved;
        _serverDiffers.remove(app.id);
      });
      return true;
    } catch (e) { // err-ok: J14 false = '다시 읽기 실패' 신호 — 호출부가 경고 토스트를 내고 낡은 명세 보호를 유지(저장본으로 착각 0)
      debugPrint('⚠️ [F2] 저장 명세 다시 읽기 실패: $e');
      return false;
    }
  }

  Future<void> _showWageDetailDialog(ApplicationModel app, {bool isCalculated = false}) async {
    // [.59] 이 창에서 확정했는데 서버 금액이 미리보기와 달랐다 — 들고 있는 항목별 공제는 미리보기 값이다.
    //   그대로 열면 공제 합계와 실수령액이 맞지 않고(기기: 공제 1,003 / 실수령 9,226), '수정' 이 그 낡은 항목을 저장할 수 있다.
    // [.82 F2] 예전에는 '닫았다 다시 열라'고만 했다(같은 순액이어도 — 구 서버는 항목을 돌려주지 않는다).
    //   이제 그 근태 한 건의 **저장본**을 읽어 모델을 바꾸고 연다. 읽기 실패·불완전 값이면 보호를 유지한다.
    final differ = _serverDiffers[app.id];
    if (differ != null) {
      final reloaded = await _reloadSavedWage(app);
      if (!mounted) return;
      if (!reloaded) {
        ToastHelper.showWarning(TextLayout.keepWords('계산된 명세(실수령액 ${FormatHelper.formatWage(differ.server)})를 '
            '불러오지 못했습니다. 잠시 후 다시 눌러 주세요'));
        return;
      }
    }

    final wage = _calculatedWages[app.id];
    final user = widget.userMap[app.uid];
    final attendance = widget.attendanceMap[app.id];

    if (wage == null || attendance == null) {
      ToastHelper.showWarning('급여 정보를 계산할 수 없습니다');
      return;
    }

    // confirmed(최종확정) · transferred(이체완료) → 편집 불가
    final isReadOnly = attendance.isWageConfirmed || attendance.isWageTransferred;
    final mode = isReadOnly
        ? WageDialogMode.confirmed
        : (isCalculated ? WageDialogMode.calculated : WageDialogMode.pending);

    final detail = WorkDetailHelper.resolve(app, widget.workDetailTimeMap);
    final shiftType = WorkDetailHelper.shiftType(detail);
    final nightIncluded = WorkDetailHelper.nightIncluded(detail);
    final schedBreak = WorkDetailHelper.breakMinutes(detail);
    final baseHourlyWage = WorkDetailHelper.baseHourlyWage(detail);

    final result = await WageDetailDialog.show(
      context: context,
      app: app,
      user: user,
      attendance: attendance,
      wage: wage,
      mode: mode,
      businessName: widget.businessName,
      shiftType: shiftType,
      nightIncluded: nightIncluded,
      scheduledBreakMinutes: schedBreak,
      baseHourlyWage: baseHourlyWage,
      effStart: WorkDetailHelper.effectiveStart(app, widget.workDetailTimeMap),
      effEnd: WorkDetailHelper.effectiveEnd(app, widget.workDetailTimeMap),
    );
    
    if (result == null) return;
    
    switch (result.action) {
      case 'confirm':
        await _processIndividualConfirm(app, attendance, result.wage);
        break;
      case 'update':
        // [.60] 수정의 기준 = 이 창이 연 저장 버전(wage). 서버(후보 UPD)가 그 사이 바뀌었으면 거절한다.
        await _processWageUpdate(app, attendance, result.wage, base: wage);
        break;
      case 'cancel':
        await _processWageCancel(app, attendance);
        break;
    }
  }

  /// 개별 급여 확정
  Future<void> _processIndividualConfirm(ApplicationModel app, AttendanceModel attendance, WageDetailModel wage) async {
    // [Phase 3.1] break review gate — batch/all와 동일한 invariant
    if (!_breakReviewGatePassed(app.id) && mounted) {
      final name = PersonName.worker(widget.userMap[app.uid]?.name);
      await DialogHelper.showAlert(
        context,
        title: '휴게시간 확인 필요',
        message: '$name · 카드의 휴게 확인을 마친 뒤 다시 계산해 주세요.',
      );
      return;
    }
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final userProvider = Provider.of<UserProvider>(context, listen: false);
      final adminUid = userProvider.currentUser?.uid;
      final user = widget.userMap[app.uid];

      // 8일 소급 체크 및 경고
      var finalWage = wage;
      if (wage.taxDeductionType == InsuranceRateModel.typeDailyAuto8) {
        finalWage = await _checkAndApplyRetroactive(attendance, wage);
        if (finalWage.retroactiveDeduction > 0 && mounted) {
          final confirmed = await _showDay8RetroactiveWarning([
            (
              name: PersonName.worker(user?.name),
              retroactive: finalWage.retroactiveDeduction,
              gross: finalWage.totalAmount,
              net: finalWage.effectiveNetWage,
            ),
          ]);
          if (!confirmed || !mounted) {
            if (mounted) setState(() => _isProcessing = false);
            return;
          }
        }
      }

      // payScheduleType 조회 (_confirmWages와 동일한 경로)
      final detail = WorkDetailHelper.resolve(app, widget.workDetailTimeMap);
      String? payScheduleType = detail?['payScheduleType'] as String?;
      int?    payScheduleDay  = (detail?['payScheduleDay'] as num?)?.toInt();

      if (payScheduleType == null && app.toId != null) {
        try {
          final rawWd = (await readWageWorkDetails(toId: app.toId!, slotId: app.slotId)).raw;
          for (var wd in rawWd) {
            final wdMap = Map<String, dynamic>.from(wd as Map);
            final wdType = wdMap['workType'] as String? ?? '';
            if (wdType == app.selectedWorkType ||
                '${wdType}_${wdMap['startTime'] ?? ''}_${wdMap['endTime'] ?? ''}' == app.workDetailId) {
              payScheduleType = wdMap['payScheduleType'] as String?;
              payScheduleDay  = (wdMap['payScheduleDay'] as num?)?.toInt();
              break;
            }
          }
        } catch (e) {
          debugPrint('⚠️ payScheduleType 조회 실패: $e');
        }
      }

      final yearMonth = _toYearMonth(attendance.workDate);
      final calculatedWage = finalWage.copyWith(
        calculatedBy: adminUid,
        calculatedAt: AppClock.now(),
        payScheduleType: payScheduleType ?? finalWage.payScheduleType,
        payScheduleDay:  payScheduleDay  ?? finalWage.payScheduleDay,
      );

      // [Phase 2] 급여 확정 — CF callableCalculateAndConfirmWage 경유 (서버 재계산)
      var indivParams = _wageParams[app.id];
      if (indivParams == null) {
        // early return(isCalculated)으로 _wageParams 미설정된 경우 — 재계산으로 복원
        await _calculateWageForWorker(app, extraBreakMinutes: _workerExtraBreakMinutes[app.id] ?? 0, forceRecalculate: true);
        indivParams = _wageParams[app.id];
      }
      if (indivParams == null) throw StateError('계산 파라미터 없음: ${app.id}');
      final indivResult = await AlfitApi.instance.wage.calculateAndConfirmWage({
        ...indivParams,
        'attendanceId': attendance.id,
        'yearMonth': yearMonth,
        if (payScheduleType != null) 'payScheduleType': payScheduleType,
        if (payScheduleDay != null) 'payScheduleDay': payScheduleDay,
        'expectedBreakdown': _WageConfirmDialogState._expectedOf(calculatedWage),
      });
      final indivServerNetWage = (indivResult['effectiveNetWage'] as num?)?.toInt()
          ?? calculatedWage.effectiveNetWage;
      final indivBreakdown = indivResult['breakdown'];
      if (indivBreakdown is! Map) {
        // 구 서버 — 저장한 항목을 받지 못했다(순액만).
        _serverDiffers[app.id] = (preview: calculatedWage.effectiveNetWage, server: indivServerNetWage);
      }
      // 서버 재계산 결과로 UI 상태 보정 — SERVER RESULT IS AUTHORITATIVE
      final indivReconciledWage = (indivBreakdown is Map ? _WageConfirmDialogState._withBreakdown(calculatedWage, indivBreakdown) : calculatedWage.copyWith(
        netWage: indivServerNetWage,
        totalAmount: (indivResult['totalAmount'] as num?)?.toInt(),
      )).copyWith(
        nightMinutes: (indivResult['nightMinutes'] as num?)?.toInt(),
        nightAmount: (indivResult['nightAmount'] as num?)?.toInt(),
      );

      // [R8-P3B.2] 개별 계산 경로도 같다 — 안내는 CF 가 보낸다.

      _hasChanges = true;
      widget.onConfirmed?.call();

      if (mounted) {
        setState(() {
          _calculatedWages[app.id] = indivReconciledWage;
          _pendingWorkers.removeWhere((w) => w.id == app.id);
          _calculatedWorkers.add(app);
          _pendingSelectedIds.remove(app.id);
          // attendanceMap wageStatus 갱신 — 마감 버튼 활성화 필터(wageCalculated 체크)에 반영
          final attSnap = widget.attendanceMap[app.id];
          if (attSnap != null) {
            widget.attendanceMap[app.id] = attSnap.copyWith(wageStatus: AttendanceModel.wageCalculated);
          }
        });
      }
      
      final diff = _serverDiffers[app.id];
      if (mounted) {
        diff == null || diff.preview == diff.server
            ? ToastHelper.showSuccess('${PersonName.worker(user?.name)} 급여 계산 완료')
            : ToastHelper.showWarning(TextLayout.keepWords('${PersonName.worker(user?.name)} 급여 계산 완료 · 서버 계산 실수령액 ${FormatHelper.formatWage(diff.server)}'
                '(미리보기 ${FormatHelper.formatWage(diff.preview)}와 다름)'));
      }
    } catch (e) {
      // [12-06] 서버 문구(영문 상태 이름 섞임)를 붙이지 않는다 · 이미 처리됨/결과 모름은 실패라 단정하지 않고 부모 목록을 새로 고친다.
      debugPrint('❌ 개별 급여 확정 실패: $e');
      if (wageActionMayHaveApplied(e)) {
        _hasChanges = true;
        widget.onConfirmed?.call();
      }
      if (mounted) ToastHelper.showError(TextLayout.keepWords(wageActionErrorMessage(e, action: WageStageText.calculate)));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 급여 수정
  /// callableUpdateWageDetail CF로 이전 — calculatedAt serverTimestamp 강제 + assertBizAdmin 권한 검증
  /// 이전 이유: calculatedAt을 DateTime.now()로 설정 → 클라이언트 시계 조작으로 계산 시각 위조 가능
  Future<void> _processWageUpdate(ApplicationModel app, AttendanceModel attendance, WageDetailModel wage, {required WageDetailModel base}) async {
    if (_isProcessing) return;
    if (!mounted) return;
    setState(() => _isProcessing = true);
    try {
      final userProvider = Provider.of<UserProvider>(context, listen: false);
      final adminUid = userProvider.currentUser?.uid;
      final user = widget.userMap[app.uid];

      // [임금H-1] 음수 additionalAmount/deductionAmount 차단 (CF에서도 재검증)
      if (wage.additionalAmount < 0 || wage.deductionAmount < 0) {
        ToastHelper.showError(wage.additionalAmount < 0 ? '추가수당은 0 이상이어야 합니다' : '추가공제는 0 이상이어야 합니다');
        return; // finally 가 처리 중 표시를 푼다
      }

      // CF 호출 — calculatedAt은 CF가 serverTimestamp로 강제 설정
      // Timestamp 필드(calculatedAt, confirmedAt)를 사전 제거:
      // cloud_functions callable.call()은 Firestore Timestamp를 JSON 직렬화할 수 없어 TypeError 발생.
      // CF가 calculatedAt=serverTimestamp()로 덮어쓰므로 클라이언트에서 전달할 필요 없음.
      // instance(us-central1 기본값) → instanceFor(asia-northeast3)
      final wageMap = Map<String, dynamic>.from(wage.toMap())
        ..remove('calculatedAt')
        ..remove('confirmedAt');
      final updRes = await ApiTransport.instance.callRaw(ApiFns.callableUpdateWageDetail, {
        'attendanceId': attendance.id,
        'wageDetailMap': wageMap,
        // [.60] 이 수정의 기준이 된 저장 버전 — 지금 저장값과 다르면 서버(후보 UPD)가 덮지 않는다(구 서버는 무시).
        'expectedCurrent': {
          ..._WageConfirmDialogState._expectedOf(base),
          'netWage': base.netWage,
          'additionalAmount': base.additionalAmount,
          'deductionAmount': base.deductionAmount,
        },
      });

      _hasChanges = true;
      widget.onConfirmed?.call();

      // [.82 F1] 서버가 저장한 총액·공제·순액이 이긴다(새 서버는 공제를 다시 계산해 돌려준다).
      //   구 서버(응답에 saved 없음)는 보낸 값을 그대로 저장하므로 이 창의 값이 곧 저장값이다.
      final rawSaved = (updRes is Map) ? updRes['saved'] : null;
      int? savedInt(String k) => rawSaved is Map ? (rawSaved[k] as num?)?.toInt() : null;
      final serverWage = rawSaved is Map
          ? wage.copyWith(
              totalAmount: savedInt('totalAmount'),
              netWage: savedInt('netWage'),
              nationalPensionDeduction: savedInt('nationalPensionDeduction'),
              healthInsuranceDeduction: savedInt('healthInsuranceDeduction'),
              ltcInsuranceDeduction: savedInt('ltcInsuranceDeduction'),
              employmentInsuranceDeduction: savedInt('employmentInsuranceDeduction'),
              incomeTaxDeduction: savedInt('incomeTaxDeduction'),
              retroactiveDeduction: savedInt('retroactiveDeduction'),
              weeklyHolidayAmount: savedInt('weeklyHolidayAmount'),
            )
          : wage;

      if (mounted) {
        setState(() {
          // UI 로컬 반영: calculatedAt은 CF 서버 타임스탬프와 약간 다를 수 있으나 UI 표시 목적
          final updatedWage = serverWage.copyWith(
            calculatedBy: adminUid,
            calculatedAt: AppClock.now(),
          );
          _calculatedWages[app.id] = updatedWage;
          // attendanceMap.wageDetail 동기화 — 수정 후 WageDetailDialog 재오픈 시 stale wageDetail 방지
          final oldAtt = widget.attendanceMap[app.id];
          if (oldAtt != null) {
            widget.attendanceMap[app.id] = oldAtt.copyWith(wageDetail: updatedWage);
          }
        });
      }

      if (mounted) ToastHelper.showSuccess('${PersonName.worker(user?.name)} 급여 수정 완료');
    } catch (e) {
      debugPrint('❌ 급여 수정 실패: $e');
      final conflict = wageUpdateConflictOf(e);
      // [R6 J19] 서버 사유 이름 그대로 나눈다 — 바뀐 저장본(경쟁)과 이 창의 산식 불일치는 다른 일이다.
      //   WAGE_CHANGED = 그 사이 저장본이 바뀜 → 이 창 값을 믿지 않고 명세를 다시 열어 저장본을 확인(.60 · .82 F2).
      //   WAGE_TOTAL_MISMATCH·WAGE_NET_MISMATCH = 세전/공제/실수령 산식이 맞지 않음 → 다시 계산·입력 확인(경쟁이라 말하지 않음).
      //   어느 쪽도 저장 0 · 로컬 성공 반영 0 · 자동 재시도 0.
      //   D8_AMOUNT_LOCKED·D8_MONTH_DEPENDENCY·RATES_UNVERIFIED·TAX_TYPE_* 는 저장본이 맞고 이 정정이 막힌 것 — 서버 문구를 그대로 보인다.
      if (conflict == WageUpdateConflict.storedChanged) {
        if (mounted) setState(() => _serverDiffers[app.id] = (preview: wage.effectiveNetWage, server: base.effectiveNetWage));
        if (mounted) ToastHelper.showWarning(TextLayout.keepWords(wageStoredChangedText));
        return;
      }
      if (conflict == WageUpdateConflict.formulaMismatch) {
        if (mounted) ToastHelper.showWarning(TextLayout.keepWords(wageFormulaMismatchText));
        return;
      }
      // 약속 유형·단가·기본금 누락(WAGE_FIELD_MISSING) · 시급/일급 변경(WAGE_TYPE_CHANGED) ·
      //   금액 형식(WAGE_VALUE_INVALID) — 저장 0. 서버 문구(필드 이름이 섞인 문장) 대신 무엇이 막혔는지 말한다.
      if (wageUpdateRejectMessageOf(e) case final wageMsg?) {
        if (mounted) ToastHelper.showError(TextLayout.keepWords(wageMsg));
        return;
      }
      if (mounted) {
        ToastHelper.showError(TextLayout.keepWords(wageActionErrorMessage(e, action: '급여 수정')));
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      } else {
        _isProcessing = false;
      }
    }
  }


  /// 급여 취소 (calculated → pending)
  ///
  /// callableWageCancel CF 호출 — assertBizAdmin + Admin SDK 트랜잭션.
  /// CF 내부에서 wageStatus === "calculated" 확인 후에만 pending 복귀.
  /// wageConfirmed/wageTransferred 상태는 CF에서 failed-precondition throw.
  // [B-8] showToast: 개별 취소 시 true, 일괄 취소(_cancelSelectedWages) 시 false — 중복 토스트 방지
  Future<void> _processWageCancel(ApplicationModel app, AttendanceModel attendance, {bool showToast = true}) async {
    // _confirmWages 루프 진행 중 다른 경로로 취소 요청이 들어오면 UI 상태 불일치 발생
    // sibling 메서드(_processIndividualConfirm, _processWageUpdate)와 동일하게 가드 추가
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final user = widget.userMap[app.uid];

      // callableWageCancel CF 호출 — assertBizAdmin + wageStatus: pending CF 이전
      // 기존 클라이언트 트랜잭션에 assertBizAdmin 없었음 → CF Admin SDK로 서버 강제
      await ApiTransport.instance.callRaw(ApiFns.callableWageCancel, {
        'businessId': widget.businessId,
        'attendanceId': attendance.id,
      });

      if (!mounted) return;
      _hasChanges = true;
      widget.onConfirmed?.call();

      // [설계 의도] 확정 취소(wageCalculated→pending)는 관리자 내부 수정 작업이므로 근무자 알림 미발송.
      // 근무자에게 급여가 공개되는 시점은 마감(wageConfirmed)이며, 알림은 마감/마감취소 시에만 발송.

      // forceRecalculate: true — CF 취소 후 widget.attendanceMap에 isCalculated=true wageDetail이
      // 남아있을 경우 early return(line 281)으로 _wageParams 미설정 → 재확정 시 StateError 방지
      final extra = _workerExtraBreakMinutes[app.id] ?? 0;
      final newWage = await _calculateWageForWorker(app, extraBreakMinutes: extra, forceRecalculate: true);
      
      if (mounted) {
        setState(() {
          _calculatedWorkers.removeWhere((w) => w.id == app.id);
          _pendingWorkers.add(app);
          _calculatedSelectedIds.remove(app.id);
          if (newWage != null) {
            _calculatedWages[app.id] = newWage;
          }
          // attendanceMap.wageStatus 동기화 — 취소 후 stale wageCalculated 방지
          // (부모 _attendanceMap은 닫힌 후 _loadData()로 정정되지만, 세션 내 stale 참조 방지)
          final oldAtt = widget.attendanceMap[app.id];
          if (oldAtt != null) {
            widget.attendanceMap[app.id] = oldAtt.copyWith(wageStatus: AttendanceModel.wagePending);
          }
        });
      }

      if (showToast && mounted) ToastHelper.showSuccess('${PersonName.worker(user?.name)} ${WageStageText.cancelCalculate} 완료');
    } catch (e) {
      debugPrint('❌ 급여 취소 실패: $e');
      if (wageActionMayHaveApplied(e)) {
        _hasChanges = true;
        widget.onConfirmed?.call();
      }
      if (mounted) ToastHelper.showError(TextLayout.keepWords(wageActionErrorMessage(e, action: WageStageText.cancelCalculate)));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 선택된 인원 일괄 급여 확정 취소 (병렬)
  ///
  /// 개선: N 직렬 CF + 3N setState → N 병렬 CF + N 병렬 재계산 + 단일 setState
  Future<void> _cancelSelectedWages() async {
    if (_isProcessing) return;
    if (_calculatedSelectedIds.isEmpty) return;

    setState(() => _isProcessing = true);
    try {
      final count = _calculatedSelectedIds.length;
      final confirmed = await DialogHelper.showDangerConfirm(
        context,
        title: WageStageText.cancelCalculate,
        message: '$count명 급여 계산을 취소할까요?\n미계산으로 돌아가요.',
        confirmText: WageStageText.cancelCalculate,
      );
      if (!confirmed || !mounted) return;

      // Defense-in-depth: only wageCalculated IDs reach callableWageCancel.
      // Stale IDs (wageConfirmed after a concurrent action) are dropped here.
      final ids = _calculatedSelectedIds
          .where((id) => widget.attendanceMap[id]?.wageStatus == AttendanceModel.wageCalculated)
          .toList();
      if (ids.isEmpty) {
        ToastHelper.showWarning('계산 취소할 수 있는 급여가 없어요');
        return;
      }
      final appSnapshots = <String, ApplicationModel>{};
      for (final id in ids) {
        final matches = _calculatedWorkers.where((a) => a.id == id);
        if (matches.isNotEmpty) appSnapshots[id] = matches.first;
      }

      // ── CF 취소 병렬 실행 ─────────────────────────────────────
      // [12-07 B4] 건별 실패는 '이름 · 사유'(공용 wageActionErrorMessage) — 예전엔 catch 가 사유를 버려
      //   '급여 확정 취소에 실패했습니다'·'n명 실패'만 보였다(D4-1 과 같은 꼴 · 형제 함수).
      final outcome = BatchOutcome();
      String nameOf(String appId) => PersonName.worker(widget.userMap[appSnapshots[appId]?.uid]?.name);
      await Future.wait(ids.map((appId) async {
        final attendance = widget.attendanceMap[appId];
        if (appSnapshots[appId] == null || attendance == null) {
          outcome.fail(appId, name: nameOf(appId), reason: '근무 기록을 찾지 못했어요 · 창을 닫았다 다시 열어 주세요');
          return;
        }
        try {
          await ApiTransport.instance.callRaw(ApiFns.callableWageCancel, {
            'businessId': widget.businessId,
            'attendanceId': attendance.id,
          });
          outcome.done(appId);
        } catch (e) {
          debugPrint('❌ 급여 취소 실패 ($appId): $e');
          outcome.failWith(appId,
              name: nameOf(appId),
              error: e,
              message: (e) => wageActionErrorMessage(e, action: WageStageText.cancelCalculate),
              mayHaveAppliedOf: wageActionMayHaveApplied);
        }
      }));

      if (!mounted) return;

      final successIds = outcome.doneIds;
      if (successIds.isEmpty) {
        // 이미 처리됨 · 결과 모름 — 저장본이 바뀌었을 수 있으니 부모 목록을 다시 읽게 한다.
        if (outcome.mayHaveApplied) {
          _hasChanges = true;
          widget.onConfirmed?.call();
        }
        await _showBatchFailureDialog('${WageStageText.cancelCalculate} 실패', outcome);
        return;
      }

      // ── 재계산 병렬 실행 ──────────────────────────────────────
      final recalcResults = await Future.wait(successIds.map((appId) async {
        final app = appSnapshots[appId]!;
        final extra = _workerExtraBreakMinutes[app.id] ?? 0;
        final newWage = await _calculateWageForWorker(
            app, extraBreakMinutes: extra, forceRecalculate: true);
        return (appId: appId, app: app, newWage: newWage);
      }));

      if (!mounted) return;
      _hasChanges = true;
      widget.onConfirmed?.call();

      // ── 단일 setState로 UI 일괄 갱신 ─────────────────────────
      setState(() {
        for (final r in recalcResults) {
          _calculatedWorkers.removeWhere((w) => w.id == r.appId);
          _pendingWorkers.add(r.app);
          _calculatedSelectedIds.remove(r.appId);
          if (r.newWage != null) _calculatedWages[r.appId] = r.newWage!;
          final oldAtt = widget.attendanceMap[r.appId];
          if (oldAtt != null) {
            widget.attendanceMap[r.appId] =
                oldAtt.copyWith(wageStatus: AttendanceModel.wagePending);
          }
        }
      });

      final failCount = outcome.failCount;
      if (failCount > 0) {
        ToastHelper.showWarning('${successIds.length}명 취소 완료, $failCount명 실패');
        await _showBatchFailureDialog('일부 취소 실패', outcome);
      } else {
        ToastHelper.showSuccess('${successIds.length}명 ${WageStageText.cancelCalculate} 완료');
      }
    } catch (e) {
      debugPrint('❌ 일괄 급여 취소 실패: $e');
      if (wageActionMayHaveApplied(e)) {
        _hasChanges = true;
        widget.onConfirmed?.call();
      }
      if (mounted) ToastHelper.showError(wageActionErrorMessage(e, action: WageStageText.cancelCalculate));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 선택된 wageCalculated 항목 → wageConfirmed 마감 처리
  Future<void> _closeWages() async {
    if (_isProcessing) return;
    // attendanceMap은 appId를 키로 사용하지만 CF에는 실제 attendance Firestore 문서 ID(att.id)가 필요
    final targetPairs = _calculatedSelectedIds
        .where((appId) {
          final att = widget.attendanceMap[appId];
          return att?.wageStatus == AttendanceModel.wageCalculated;
        })
        .map((appId) => MapEntry(appId, widget.attendanceMap[appId]!.id))
        .toList();

    if (targetPairs.isEmpty) {
      ToastHelper.showWarning('마감할 항목이 없습니다 (이미 마감됐거나 선택 없음)');
      return;
    }

    setState(() => _isProcessing = true);

    // CF에 전달할 attendance 문서 ID 목록
    final attendanceDocIds = targetPairs.map((e) => e.value).toList();

    int successCount = 0;
    int failCount = 0;
    // try 블록 밖에 선언 — setState 내부(try 외부)에서 참조해야 하므로 스코프를 확장.
    // 마감 시 서버 측 wageStatus를 트랜잭션으로 재확인하여
    // 두 관리자가 동시에 같은 날짜를 마감할 때 totalWorkDays 이중 증가를 방지한다.
    // 이미 wageConfirmed/wageTransferred이면 skip하여 멱등성 보장.
    final processedApps = <ApplicationModel>[];
    final skipReasons = <String, String>{};
    Object? callError;
    try {
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: WageStageText.close,
        message: '선택한 ${targetPairs.length}명을 마감할까요?\n${WageStageText.closeDisclosure}.\n이체·중간정산 승인 전에는 마감 취소로 되돌릴 수 있어요.',
        confirmText: WageStageText.close,
      );
      if (confirmed != true || !mounted) {
        // 확인 다이얼로그 취소 시 _isProcessing 고착 방지
        if (mounted) setState(() => _isProcessing = false);
        return;
      }

      // callableConfirmFinalWage CF 호출 — confirmedAt serverTimestamp·confirmedBy 서버 강제
      // 클라이언트 트랜잭션에서 DateTime.now() 기반 confirmedAt 위조 가능 → CF Admin SDK로 이전.
      // paymentDueDate 계산도 서버에서 처리 (PaymentDueDateCalculator 클라이언트 계산 제거).
      final cfResult = await AlfitApi.instance.wage.confirmFinalWage({
        'businessId': widget.businessId,
        'attendanceIds': attendanceDocIds,
      });
      // [12-06 감사8 F2] 이미 마감된 건(재시도)은 성공 · 건너뛴 건은 서버 사유를 그대로 보인다.
      final outcome = WageBatchOutcome.fromResult(cfResult, attendanceDocIds);
      skipReasons.addAll(outcome.skippedReasons);
      successCount = outcome.doneIds.length;
      failCount = outcome.skippedReasons.length;
      // totalWorkDays는 onAttendanceWageStatusChanged CF 트리거에서 서버 자동 처리
      for (final e in targetPairs) {
        final appId = e.key;
        final attId = e.value;
        if (outcome.doneIds.contains(attId)) {
          final app = _calculatedWorkers.where((a) => a.id == appId).firstOrNull;
          if (app != null) processedApps.add(app);
        }
      }

      // [R8-P3B.2] 급여 정산 완료 알림은 callableConfirmFinalWage 가 보낸다.
      //   여기서는 마감된 건 수만큼 알림 callable 을 **다시** 불렀다.
      //   20명을 마감하면 왕복이 20번 더 붙었고 화면이 그걸 await 했다.
      //   CF 는 마감 트랜잭션에서 읽은 값으로 한 번에 처리한다.
      //   (TrustScore 는 onAttendanceWageStatusChanged 트리거가 그대로 처리)
    } catch (e) {
      debugPrint('❌ 마감 처리 실패: $e');
      callError = e;
    }

    if (!mounted) {
      // dispose 이후에도 _isProcessing 플래그 반드시 복원
      _isProcessing = false;
      return;
    }
    // [12-06 감사8 F2] 호출 자체가 실패 — 결과 모름(시간 초과 등)이면 실제로 마감됐을 수 있다 → 부모 다시 읽기.
    if (callError != null) {
      if (wageActionMayHaveApplied(callError)) {
        _hasChanges = true;
        widget.onClose?.call();
      }
      setState(() => _isProcessing = false);
      ToastHelper.showError(wageActionErrorMessage(callError, action: '급여 마감'));
      return;
    }
    if (successCount > 0) {
      _hasChanges = true;
      widget.onClose?.call();
    }

    // UI 상태 업데이트: 실제 마감 성공된 항목만 확정내역 → 마감내역으로 이동
    setState(() {
      final processed = processedApps.map((a) => a.id).toSet();
      final moved = _calculatedWorkers.where((a) => processed.contains(a.id)).toList();
      _calculatedWorkers.removeWhere((a) => processed.contains(a.id));
      _transferredWorkers.addAll(moved);
      _calculatedSelectedIds.removeAll(processed);
      _isProcessing = false;
      // attendanceMap 동기화 — 미갱신 시 마감내역 체크박스·마감취소 기능 오동작
      for (final id in processed) {
        final att = widget.attendanceMap[id];
        if (att != null) {
          widget.attendanceMap[id] = att.copyWith(wageStatus: AttendanceModel.wageConfirmed);
        }
      }
    });

    if (failCount == 0) {
      ToastHelper.showSuccess('$successCount명 마감 완료');
    } else {
      ToastHelper.showWarning('$successCount명 마감 완료 ($failCount명 실패)');
      final processedIds = processedApps.map((a) => a.id).toSet();
      final failedNames = targetPairs
          .where((e) => !processedIds.contains(e.key))
          .map((e) {
            final app = _calculatedWorkers.where((a) => a.id == e.key).firstOrNull;
            final name = PersonName.worker(widget.userMap[app?.uid]?.name);
            return '$name · ${wageBatchSkipReasonLabel(skipReasons[e.value] ?? 'error')}';
          })
          .toList();
      if (mounted) {
        await DialogHelper.showCustom<void>(
          context,
          title: '일부 마감 실패',
          icon: Icons.warning_amber_rounded,
          iconColor: AppColors.warning,
          content: _buildFailureContent(
            failCount: failCount,
            failedNames: failedNames,
            message: '사유를 확인한 뒤 필요한 근무자만 다시 시도해 주세요.',
          ),
          actions: [_buildConfirmButton(context, '확인', AppColors.brand)],
        );
      }
    }
  }

  /// 선택된 wageConfirmed 항목 → wageCalculated 마감 취소 처리
  /// WriteBatch → runTransaction 전환 — 서버 상태 재확인으로 transferred 경합 차단
  Future<void> _reverseCloseWages() async {
    if (_isProcessing) return;
    final targetIds = _transferredSelectedIds.where((id) {
      final att = widget.attendanceMap[id];
      return att?.wageStatus == AttendanceModel.wageConfirmed;
    }).toList();

    if (targetIds.isEmpty) {
      ToastHelper.showWarning('취소할 항목이 없습니다 (이미 송금 완료된 항목은 취소 불가)');
      return;
    }

    setState(() => _isProcessing = true);

    int successCount = 0;
    int failCount = 0;
    final List<String> committedAppIds = [];
    final skipReasons = <String, String>{};
    final attIdToAppId = <String, String>{};
    Object? callError;
    try {
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: WageStageText.cancelClose,
        message: '${targetIds.length}명을 계산 완료 탭으로 되돌릴까요?\n근로자에게 더 이상 보이지 않아요.',
        confirmText: WageStageText.cancelClose,
        confirmColor: AppColors.errorDark,
      );
      if (confirmed != true || !mounted) {
        // 확인 다이얼로그 취소 시 _isProcessing 고착 방지
        if (mounted) setState(() => _isProcessing = false);
        return;
      }

      // callableCancelFinalConfirmation CF 호출 — 클라이언트 트랜잭션 루프 제거
      // businessId 교차검증·transferred 경합 방어는 CF Admin SDK에서 처리.
      // wageStatus: calculated 클라이언트 직접 write 차단 (firestore.rules 참고).
      // appId → attendanceId 매핑 (CF는 attendance 문서 ID를 입력으로 받음)
      for (final appId in targetIds) {
        final attId = widget.attendanceMap[appId]?.id;
        if (attId != null) {
          attIdToAppId[attId] = appId;
        } else {
          failCount++;
        }
      }
      if (attIdToAppId.isNotEmpty) {
        final cfResult = await AlfitApi.instance.wage.cancelFinalConfirmation({
          'businessId': widget.businessId,
          'attendanceIds': attIdToAppId.keys.toList(),
        });
        // [12-06 감사8 F3] 이미 마감 취소된 건(재시도)은 성공 · 건너뛴 건은 서버 사유.
        final outcome = WageBatchOutcome.fromResult(cfResult, attIdToAppId.keys.toList());
        skipReasons.addAll(outcome.skippedReasons);
        successCount = outcome.doneIds.length;
        failCount += outcome.skippedReasons.length;
        for (final entry in attIdToAppId.entries) {
          if (outcome.doneIds.contains(entry.key)) committedAppIds.add(entry.value);
        }
        // totalWorkDays -1은 onAttendanceWageStatusChanged CF 트리거에서 서버 자동 처리
      }

      // [R8-P3B.2] 마감취소 알림은 callableCancelFinalConfirmation 가 보낸다.
      //   같은 이벤트를 이 화면과 근태 화면이 **각각** 만들고 있었다 —
      //   문구 생성 로직이 두 벌이었고, 둘 다 취소 CF 가 끝난 뒤 인원수만큼
      //   알림 callable 을 다시 불렀다. 이제 CF 한 곳에서 처리한다.
      //   (TrustScore 는 onAttendanceWageStatusChanged 트리거가 그대로 처리)
    } catch (e) {
      debugPrint('❌ 마감 취소 실패: $e');
      callError = e;
    }

    if (!mounted) {
      _isProcessing = false;
      return;
    }
    if (callError != null) {
      if (wageActionMayHaveApplied(callError)) {
        _hasChanges = true;
        widget.onClose?.call();
      }
      setState(() => _isProcessing = false);
      ToastHelper.showError(wageActionErrorMessage(callError, action: '마감 취소'));
      return;
    }
    if (successCount > 0) {
      _hasChanges = true;
      widget.onClose?.call();
    }

    // 실제 트랜잭션 성공 항목만 UI 이동
    final processed = committedAppIds.toSet();
    setState(() {
      final moved = _transferredWorkers.where((a) => processed.contains(a.id)).toList();
      _transferredWorkers.removeWhere((a) => processed.contains(a.id));
      _calculatedWorkers.addAll(moved);
      _transferredSelectedIds.removeAll(processed);
      _isProcessing = false;
      // attendanceMap 로컬 상태 갱신 — 마감 취소 후 재마감 시 wageCalculated로 인식하도록
      // wageDetail.confirmedBy/confirmedAt도 초기화 (copyWith는 ?? 패턴으로 null 초기화 불가)
      for (final id in processed) {
        final att = widget.attendanceMap[id];
        if (att != null) {
          widget.attendanceMap[id] = att.copyWith(
            wageStatus: AttendanceModel.wageCalculated,
            wageDetail: att.wageDetail?.clearConfirmInfo(),
          );
        }
      }
    });

    if (failCount == 0) {
      ToastHelper.showSuccess('$successCount명 마감 취소 완료');
    } else {
      final reasons = skipReasons.values.map(wageBatchSkipReasonLabel).toSet().join(' · ');
      ToastHelper.showWarning(reasons.isEmpty
          ? '$successCount명 완료, $failCount명 실패'
          : '$successCount명 완료, $failCount명 제외 ($reasons)');
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 합계 계산
  // ═══════════════════════════════════════════════════════════

  // ═══════════════════════════════════════════════════════════
  // 실패 다이얼로그 공통 빌더
  // ═══════════════════════════════════════════════════════════

  Widget _buildFailureContent({
    required int failCount,
    required List<String> failedNames,
    required String message,
  }) =>
      BatchFailureList(failCount: failCount, failedLines: failedNames, message: message);

  /// [12-07 B4] 일괄 처리 일부 실패 — 마감 실패 창과 같은 모양('이름 · 사유' 목록).
  Future<void> _showBatchFailureDialog(String title, BatchOutcome outcome) async {
    if (!mounted || !outcome.hasFailures) return;
    await DialogHelper.showCustom<void>(
      context,
      title: title,
      icon: Icons.warning_amber_rounded,
      iconColor: AppColors.warning,
      content: _buildFailureContent(
        failCount: outcome.failCount,
        failedNames: outcome.failedLines,
        message: '사유를 확인한 뒤 필요한 근무자만 다시 시도해 주세요.',
      ),
      actions: [_buildConfirmButton(context, '확인', AppColors.brand)],
    );
  }
}
