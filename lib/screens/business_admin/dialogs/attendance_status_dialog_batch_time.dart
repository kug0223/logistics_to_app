part of 'attendance_status_dialog.dart';

// 당일 근태 창 — 시간 조정·일괄 출퇴근 입력 창(본 파일에서 옮김 · 동작 그대로)
extension _AttStatusBatchTime on _AttendanceStatusDialogState {
  /// 시간 선택 다이얼로그 (휠 피커 바텀시트)
  Future<String?> _showTimePickerDialog({
    required String title,
    String? initialTime,
  }) async {
    TimeOfDay initial = TimeOfDay.now();
    
    if (initialTime != null) {
      try {
        final parts = initialTime.split(':');
        initial = TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
      } catch (e) {
        // 파싱 실패 시 현재 시간 사용
      }
    }

    final picked = await TimePickerBottomSheet.show(
      context: context,
      initialTime: initial,
      title: title,
      minuteInterval: 5,
      use24HourFormat: true,
    );

    if (picked != null) {
      return FormatHelper.formatHourMinute(picked.hour, picked.minute);
    }
    return null;
  }

  /// 일괄 시간 조정 다이얼로그 (이미 출근/퇴근한 인원의 시간을 일괄 수정)
  Future<void> _showBatchAdjustTimeDialog() async {
    if (_isLoading) return;
    if (_selectedIds.isEmpty) return;

    // 선택된 인원 중 출근 기록이 있는 인원만 대상
    final targets = _selectedIds
        .map((id) => _workerIdMap[id])
        .whereType<ApplicationModel>()
        .where((app) {
          final s = _getAttendanceStatus(app)['status'] as String;
          // 'transferred'(wageTransferred)는 'final_confirmed'(wageConfirmed)와 별개 UI 상태 —
          // 두 상태 모두 시간 수정 불가
          return s != 'pending' && s != 'noshow' &&
              s != 'final_confirmed' && s != 'transferred';
        })
        .toList();

    if (targets.isEmpty) {
      ToastHelper.showWarning('시간 조정 가능한 인원이 없습니다\n(출근 처리된 인원만 조정 가능)');
      return;
    }

    // 대표 예정 시간 (첫 번째 대상자 기준)
    final sampleApp = targets.first;
    final defaultCheckIn  = sampleApp.startTime.isNotEmpty ? sampleApp.startTime : '09:00';
    final defaultCheckOut = sampleApp.endTime.isNotEmpty   ? sampleApp.endTime   : '18:00';

    String? adjustCheckIn;
    String? adjustCheckOut;
    bool dialogApplyRounding = false;

    // [NDB-1 · DU-O001 디자인·브랜드 판정(11-18)] 직접 Dialog(M3 기본 연보라 면 · 독자 머리/구분선 · 높이 상한/본문 스크롤 없는 Column)를
    //   공용 StyledDialog 로 옮긴다 — 흰 셸 · 공용 머리/부제(큰 글자 낱말 재배치) · 높이 상한 + 본문 스크롤 · 공용 취소/주행동(큰 글자 세로 전환).
    //   안내 문장 · 대상 수 · 혼합 기준 경고 · 근태 기준 토글/미리보기 · 활성 조건 · 반환(true/false · 닫기 null = 미조정)은 그대로다.
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) => StyledDialog(
          title: '일괄 시간 조정',
          subtitle: '${targets.length}명 대상',
          icon: Icons.tune,
          headerColor: AppColors.brand,
          showCloseButton: true,
          maxWidth: 340,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 안내 — 파랑 상자 대신 중립 본문 + 작은 공통 아이콘(문장 그대로)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: ResponsiveHelper.spacing(ctx, 1)),
                    child: Icon(Icons.info_outline, color: AppColors.textSecondary, size: ResponsiveHelper.iconSize(ctx, 16)),
                  ),
                  SizedBox(width: ResponsiveHelper.spacing(ctx, 8)),
                  Expanded(
                    child: Text(
                      _adjustKeepWords('입력한 시간으로만 조정됩니다.\n비워두면 해당 시간은 변경되지 않습니다.'),
                      semanticsLabel: '입력한 시간으로만 조정됩니다.\n비워두면 해당 시간은 변경되지 않습니다.',
                      style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.textSecondary),
                    ),
                  ),
                ],
              ),

              // [R7-PAYROLL-POLICY.4] 대상자마다 **약속된 기준이 다를 수
              //   있다** — 지원 시점 기준이 지원서에 고정되기 때문이다.
              //   사업장 현재 설정 하나로 안내하면 관리자가 착각한다.
              if (_batchTargetsHaveMixedPolicy(targets)) ...[
                SizedBox(height: ResponsiveHelper.spacing(ctx, 8)),
                Text(
                  _adjustKeepWords('대상자마다 적용되는 근태 기준이 다릅니다.\n'
                      '각 근무에 약속된 기준으로 처리됩니다.'),
                  semanticsLabel: '대상자마다 적용되는 근태 기준이 다릅니다.\n'
                      '각 근무에 약속된 기준으로 처리됩니다.',
                  style: ResponsiveHelper.tinyStyle(ctx,
                      color: AppColors.warningDark),
                ),
              ],

              // 반올림 정책 토글 (정책 설정된 사업장에서만 표시)
              //   [NDB-1] 켜짐 강조 info(파랑) → 공통 선택 강조 brand · 꺼짐은 중립(흰 면 · 옅은 선 · M3 연보라 기본 트랙 대신 회색).
              if (_attendanceRules != null) ...[
                SizedBox(height: ResponsiveHelper.spacing(ctx, 10)),
                InkWell(
                  onTap: () => setDialogState(() => dialogApplyRounding = !dialogApplyRounding),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(ctx, 12),
                      vertical: ResponsiveHelper.spacing(ctx, 6),
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: dialogApplyRounding ? AppColors.brand : AppColors.borderLight,
                        width: dialogApplyRounding ? 1.5 : 1,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.auto_fix_high,
                          size: ResponsiveHelper.iconSize(ctx, 16),
                          color: dialogApplyRounding ? AppColors.brand : AppColors.textSecondary,
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(ctx, 8)),
                        Expanded(
                          child: Text(
                            // [R7-PAYROLL-POLICY.4] 적용되는 것은 **이 근무에
                            //   약속된 기준**이다. 확정 뒤 설정을 바꾼
                            //   사업장에서 '사업장 정책' 은 틀린 말이 된다.
                            // [ROUNDING-PREVIEW.27] 짧게 — 확인 창 제목과 같은 말.
                            _adjustKeepWords('근태 기준 적용'),
                            semanticsLabel: '근태 기준 적용',
                            style: ResponsiveHelper.smallStyle(ctx).copyWith(
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        Switch(
                          value: dialogApplyRounding,
                          onChanged: (v) => setDialogState(() => dialogApplyRounding = v),
                          activeThumbColor: AppColors.surface,
                          activeTrackColor: AppColors.brand,
                          inactiveThumbColor: AppColors.grey500,
                          inactiveTrackColor: AppColors.grey200,
                          trackOutlineColor: WidgetStateProperty.resolveWith(
                            (s) => s.contains(WidgetState.selected) ? AppColors.brand : AppColors.border,
                          ),
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ],
                    ),
                  ),
                ),
                // [ROUNDING-PREVIEW.27] 켜면 무엇으로 기록되는지 조정 전에 보여 준다.
                if (dialogApplyRounding && (adjustCheckIn != null || adjustCheckOut != null))
                  Builder(builder: (_) {
                    final rows = _adjustPreviews(targets, adjustCheckIn, adjustCheckOut);
                    final changed = rows.where((r) => r.applied != r.raw).toList();
                    return Padding(
                      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(ctx, 6)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (changed.isEmpty)
                            Text(_adjustKeepWords('적용해도 입력한 시각 그대로예요'),
                                semanticsLabel: '적용해도 입력한 시각 그대로예요',
                                style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.textSecondary)),
                          for (final r in changed.take(3))
                            Text(_adjustKeepWords('${r.name} ${r.shift}: ${r.applied}'),
                                semanticsLabel: '${r.name} ${r.shift}: ${r.applied}',
                                style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.textPrimary)
                                    .copyWith(fontWeight: FontWeight.w600)),
                          if (changed.length > 3)
                            Text(_adjustKeepWords('외 ${changed.length - 3}명도 바뀌어요'),
                                semanticsLabel: '외 ${changed.length - 3}명도 바뀌어요',
                                style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.textPrimary)),
                          if (changed.isNotEmpty && rows.length > changed.length)
                            Text(_adjustKeepWords('나머지 ${rows.length - changed.length}명은 입력한 시각 그대로예요'),
                                semanticsLabel: '나머지 ${rows.length - changed.length}명은 입력한 시각 그대로예요',
                                style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.textSecondary)),
                        ],
                      ),
                    );
                  }),
              ],

              SizedBox(height: ResponsiveHelper.spacing(ctx, 16)),

              // 출근 시간 조정
              _buildAdjustRow(
                icon: Icons.login,
                label: '출근 시간',
                value: adjustCheckIn,
                quickLabel: '예정($defaultCheckIn)',
                onQuickTap: () => setDialogState(() => adjustCheckIn = defaultCheckIn),
                onTap: () async {
                  final t = await _showTimePickerDialog(
                    title: '출근 시간 조정',
                    initialTime: adjustCheckIn ?? defaultCheckIn,
                  );
                  if (t != null) setDialogState(() => adjustCheckIn = t);
                },
                onClear: adjustCheckIn != null ? () => setDialogState(() => adjustCheckIn = null) : null,
              ),

              SizedBox(height: ResponsiveHelper.spacing(ctx, 10)),

              // 퇴근 시간 조정
              _buildAdjustRow(
                icon: Icons.logout,
                label: '퇴근 시간',
                value: adjustCheckOut,
                quickLabel: '예정($defaultCheckOut)',
                onQuickTap: () => setDialogState(() => adjustCheckOut = defaultCheckOut),
                onTap: () async {
                  final t = await _showTimePickerDialog(
                    title: '퇴근 시간 조정',
                    initialTime: adjustCheckOut ?? defaultCheckOut,
                  );
                  if (t != null) setDialogState(() => adjustCheckOut = t);
                },
                onClear: adjustCheckOut != null ? () => setDialogState(() => adjustCheckOut = null) : null,
              ),
            ],
          ),
          actions: [
            StyledDialogButton.cancel(
              onPressed: () => Navigator.pop(dialogContext, false),
            ),
            // [DU505] 흰 글자 채움 brand(5.58) 유지 — 비활성은 공용 비활성(grey200 · textSecondary).
            StyledDialogButton.primary(
              text: '조정하기',
              backgroundColor: AppColors.brand,
              onPressed: (adjustCheckIn != null || adjustCheckOut != null)
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      if (!context.mounted) return;
      await _processBatchAdjustTime(targets, adjustCheckIn, adjustCheckOut, applyRounding: dialogApplyRounding);
    }
  }

  /// [NDB-1] 일괄 시간 조정 창 글 — 줄('\n')마다 낱말 단위로 묶는다(큰 글자 음절 끊김 방지). 읽기 이름은 호출부가 원문으로 준다.
  static String _adjustKeepWords(String s) => s.split('\n').map(TextLayout.keepWords).join('\n');

  /// 일괄 시간 조정 행 위젯
  ///   출근 초록 · 퇴근 보라가 아이콘 · 행 면/선 · 시간 글자 · 예정 칩까지 번지던 것을 같은 중립 계열로 —
  ///   출근/퇴근 구분은 라벨과 login/logout 아이콘. 값 있음 = 진한 시간 글자 + brand 선(공통 선택 강조) · 미설정 = 읽히는 보조 글자 + 옅은 선.
  ///   라벨/값 줄과 조작(예정 · 직접) 줄을 나눠 좁은 폭 · 큰 글자에서 한 줄로 밀어 넣지 않는다(Wrap). 조작 · 지우기 터치 48.
  ///   글자 축소 · 말줄임 · 배율 제한 없음. 콜백 · 값 · '필터 삭제' 읽기 이름은 그대로다.
  Widget _buildAdjustRow({
    required IconData icon,
    required String label,
    required String? value,
    required String quickLabel,
    required VoidCallback onQuickTap,
    required VoidCallback onTap,
    VoidCallback? onClear,
  }) {
    final has = value != null;
    Widget action(String text, VoidCallback onPressed) => InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Align(
              widthFactor: 1,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.border),
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 12),
                    vertical: ResponsiveHelper.spacing(context, 6),
                  ),
                  child: Text(
                    _adjustKeepWords(text),
                    semanticsLabel: text,
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.textPrimary).copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
          ),
        );
    return Container(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 12),
        ResponsiveHelper.spacing(context, 8),
        ResponsiveHelper.spacing(context, 4),
        ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: has ? AppColors.brand : AppColors.borderLight,
          width: has ? 1.5 : 1,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 8)),
                decoration: BoxDecoration(color: AppColors.grey100, borderRadius: BorderRadius.circular(8)),
                child: Icon(icon, color: AppColors.textSecondary, size: ResponsiveHelper.iconSize(context, 18)),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 10)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _adjustKeepWords(label),
                      semanticsLabel: label,
                      style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary),
                    ),
                    Text(
                      value ?? '미설정',
                      style: ResponsiveHelper.bodyStyle(context).copyWith(
                        fontWeight: has ? FontWeight.w700 : FontWeight.w400,
                        color: has ? AppColors.textPrimary : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (onClear != null)
                Semantics(
                  button: true,
                  label: '필터 삭제',
                  child: GestureDetector(
                    onTap: onClear,
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: Center(
                        child: Icon(Icons.close, color: AppColors.textSecondary, size: ResponsiveHelper.iconSize(context, 18)),
                      ),
                    ),
                  ),
                )
              else
                const SizedBox(height: 48),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Wrap(
            spacing: ResponsiveHelper.spacing(context, 8),
            children: [
              action(quickLabel, onQuickTap),
              action('직접', onTap),
            ],
          ),
        ],
      ),
    );
  }

  /// 일괄 시간 조정 처리 — CF callableBatchAdjustAttendanceTime 경유
  Future<void> _processBatchAdjustTime(
    List<ApplicationModel> targets,
    String? newCheckIn,
    String? newCheckOut, {
    bool applyRounding = false,
  }) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      // 로컬 검증 후 CF에 전달할 entries 빌드
      final entries = <Map<String, dynamic>>[];
      final lateChanges = <({ApplicationModel app, String oldCheckIn, bool wasLate, bool isNowLate})>[];
      int skipCount = 0;

      for (final app in targets) {
        final attendance = _attendanceMap[app.id];
        if (attendance == null) continue;

        // 클라이언트 사전 필터 (서버에서도 재검증)
        if (attendance.wageStatus == AttendanceModel.wageConfirmed ||
            attendance.wageStatus == AttendanceModel.wageTransferred) {
          skipCount++;
          continue;
        }

        // 반올림 적용 시 per-worker 유효 시간 결정
        final resolvedCheckIn = (applyRounding && newCheckIn != null)
            ? _roundedCheckIn(app, newCheckIn)
            : newCheckIn;

        final effectiveCheckIn = resolvedCheckIn ?? attendance.checkIn ?? WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);

        // 퇴근 반올림: 출근 기준 DateTime 먼저 결정
        final checkInDtForOut = resolvedCheckIn != null
            ? _hmToDateTime(_kstDay, resolvedCheckIn)
            : attendance.checkInAt ?? _hmToDateTime(_kstDay, effectiveCheckIn);

        final resolvedCheckOut = (applyRounding && newCheckOut != null)
            ? _roundedCheckOut(app, checkInDtForOut, newCheckOut)
            : newCheckOut;

        final effectiveCheckOut = resolvedCheckOut ?? attendance.checkOut;

        // 시간 역전 검사 (출퇴근 모두 있을 때만)
        if (effectiveCheckOut != null &&
            !AttendanceStatusHelper.isValidWorkPeriod(effectiveCheckIn, effectiveCheckOut)) {
          skipCount++;
          continue;
        }

        final entry = <String, dynamic>{
          'attendanceId': attendance.id,
          'status': _deriveStatus(app, effectiveCheckIn, effectiveCheckOut),
          'resetWageDetail': attendance.wageStatus == AttendanceModel.wageCalculated,
        };
        if (newCheckIn != null) {
          entry['checkInMs'] = _hmToKstEpochMs(_kstDay, effectiveCheckIn);
        }
        if (newCheckOut != null) {
          entry['checkOutMs'] = _hmCheckoutToKstEpochMs(_kstDay, checkInDtForOut, resolvedCheckOut!);
        }
        if (effectiveCheckOut != null) {
          entry['workHours'] = _calcWorkHoursCompat(effectiveCheckIn, effectiveCheckOut);
        }
        entries.add(entry);

        // 지각 변동 사전 계산 (CF 성공 후 처리) — 반올림 적용 시 resolvedCheckIn 기준
        if (newCheckIn != null) {
          final expectedStartTime = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
          final oldCheckIn = attendance.checkIn;
          final wasLate = oldCheckIn != null &&
              AttendanceStatusHelper.isLate(
                oldCheckIn, expectedStartTime,
                isNextDay: AttendanceStatusHelper.isNextDayCheckIn(oldCheckIn, expectedStartTime),
              );
          final isNowLate = AttendanceStatusHelper.isLate(
            effectiveCheckIn, expectedStartTime,
            isNextDay: AttendanceStatusHelper.isNextDayCheckIn(effectiveCheckIn, expectedStartTime),
          );
          if (wasLate != isNowLate) {
            lateChanges.add((app: app, oldCheckIn: oldCheckIn ?? '', wasLate: wasLate, isNowLate: isNowLate));
          }
        }
      }

      if (entries.isEmpty) {
        if (!mounted) return;
        if (skipCount > 0) ToastHelper.showWarning('$skipCount명은 급여 확정/이체 완료로 수정 불가');
        return;
      }

      // 근태 시간을 바꾸는 것은 곧 금액을 바꾸는 일이다.
      //   누가 언제 고쳤는지는 남지만 왜 고쳤는지가 없으면, 나중에 그 금액이
      //   맞았는지 아무도 되짚을 수 없다. 서버도 같은 이유로 사유 없는 시간
      //   변경을 거절하므로, 여기서 받지 않으면 저장 자체가 실패한다.
      //   실제로 시각이 달라지는 건이 하나라도 있을 때만 묻는다.
      if (!mounted) return;
      final reason = await DialogHelper.showTextInput(
        context,
        title: '근태 수정 사유',
        message: '왜 시간을 바꾸는지 적어주세요. 급여 확인에 사용됩니다.',
        hintText: '예: 실제 업무 시작 시각 확인',
        maxLines: 2,
        maxLength: 200,
        icon: Icons.edit_calendar_outlined,
        validator: (v) => (v ?? '').trim().isNotEmpty,
      );
      if (reason == null || reason.trim().isEmpty) {
        // 취소 — 아무것도 바꾸지 않는다.
        return;
      }
      for (final e in entries) {
        e['reason'] = reason.trim();
      }

      final result = await AlfitApi.instance.attendance.batchAdjustAttendanceTime({'businessId': _selectedBusinessId, 'entries': entries});

      final processed = result['processed'] as int? ?? 0;
      final skipped = (result['skipped'] as List?)?.length ?? 0;

      if (!mounted) return;
      if (processed > 0) ToastHelper.showSuccess('$processed명 시간 조정 완료');
      // 앱이 미리 거른 건(급여 확정/이체)과 서버가 건너뛴 건(급여 확정 · 근무일이 맞지 않는 시각 등 사유 여럿)을 나눈다.
      if (skipCount > 0) ToastHelper.showWarning('$skipCount명 처리 불가 (급여 확정/이체 완료)');
      if (skipped > 0) {
        ToastHelper.showWarning('$skipped명은 처리하지 않았어요(급여 확정 · 근무일과 맞지 않는 시각 등) · 목록을 새로 고친 뒤 확인해 주세요');
      }

      // CF 성공 후 지각 신뢰도 연동
      await Future.wait(lateChanges.map((change) async {
        final attendanceId = _attendanceMap[change.app.id]?.id;
        if (attendanceId == null) {
          debugPrint('⚠️ callableReportLate 건너뜀: attendanceId 없음 (appId=${change.app.id})');
          return;
        }
        try {
          await ApiTransport.instance.callRaw(ApiFns.callableReportLate, {
            'userId': change.app.uid,
            'businessId': change.app.businessId,
            'mode': change.wasLate && !change.isNowLate ? 'late_canceled' : 'late',
            'attendanceId': attendanceId,
          });
        } catch (cfErr) {
          debugPrint('⚠️ callableReportLate 실패 (무시): $cfErr');
        }
      }));

      _hasChanges = true;
      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (시간수정).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 일괄 시간 조정 실패: $e');
      if (mounted) ToastHelper.showError('일괄 시간 조정 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 일괄 출근 다이얼로그
  Future<void> _showBatchCheckInDialog() async {
    if (_isLoading || _selectedIds.isEmpty) return;

    // 파트별 그룹화
    final Map<String, List<ApplicationModel>> groups = {};
    for (final id in _selectedIds) {
      final app = _workerIdMap[id];
      if (app == null) continue;
      final key = '${app.selectedWorkType}_${app.startTime}_${app.endTime}';
      groups.putIfAbsent(key, () => []).add(app);
    }

    if (groups.length <= 1) {
      // 단일 파트 → 기존 시트
      final scheduledTimes = _selectedIds
          .map((id) {
            final app = _workerIdMap[id];
            if (app == null) return '';
            return WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
          })
          .where((t) => t.isNotEmpty)
          .toSet()
          .toList();
      final time = await AttendanceQuickTimeSheet.show(
        context: context,
        title: '일괄 출근 (${_selectedIds.length}명)',
        scheduledTimes: scheduledTimes.isEmpty ? null : scheduledTimes,
        isCheckIn: true,
      );
      if (time != null) {
        if (!mounted) return;
        // 반올림 정책 있을 때 — 달라지는 케이스 있으면 프리뷰 다이얼로그 표시
        bool applyRounding = false;
        if (_attendanceRules != null) {
          final pendingApps = _selectedIds
              .map((id) => _workerIdMap[id])
              .whereType<ApplicationModel>()
              .where((app) => _getAttendanceStatus(app)['status'] == 'pending')
              .toList();
          final wouldChange = pendingApps.any((app) => _roundedCheckIn(app, time) != time);
          if (wouldChange) {
            final choice = await _showRoundingPreviewDialog(
                isCheckIn: true, rows: _checkInPreviews(pendingApps, time));
            if (!mounted) return;
            if (choice == null) return;
            applyRounding = choice;
          }
        }
        await _processBatchCheckIn(time, applyRounding: applyRounding);
      }
    } else {
      // 복수 파트 → 파트별 다이얼로그
      final groupTimes = await _showBatchByGroupDialog(groups, isCheckIn: true);
      if (groupTimes != null) {
        if (!mounted) return;
        bool applyRounding = false;
        if (_attendanceRules != null) {
          final wouldChange = groupTimes.entries.any((e) =>
            (groups[e.key] ?? []).any((app) => _roundedCheckIn(app, e.value) != e.value)
          );
          if (wouldChange) {
            final choice = await _showRoundingPreviewDialog(isCheckIn: true, rows: [
              for (final e in groupTimes.entries)
                ..._checkInPreviews(
                    (groups[e.key] ?? const <ApplicationModel>[])
                        .where((a) => _selectedIds.contains(a.id)),
                    e.value),
            ]);
            if (!mounted) return;
            if (choice == null) return;
            applyRounding = choice;
          }
        }
        await _processBatchCheckInByGroup(groupTimes, applyRounding: applyRounding);
      }
    }
  }

  /// 일괄 퇴근 다이얼로그
  Future<void> _showBatchCheckOutDialog() async {
    if (_isLoading || _selectedIds.isEmpty) return;

    // 출근했으나 퇴근 미처리 인원만 필터 (checkin / late / missed_checkout)
    final checkedInIds = _selectedIds.where((id) {
      final app = _workerIdMap[id];
      if (app == null) return false;
      final s = _getAttendanceStatus(app)['status'] as String;
      return s == 'checkin' || s == 'late' || s == 'missed_checkout';
    }).toList();

    if (checkedInIds.isEmpty) {
      ToastHelper.showWarning('출근 처리된 인원만 퇴근 처리할 수 있습니다');
      return;
    }

    // 파트별 그룹화 (퇴근 가능 인원 기준)
    final Map<String, List<ApplicationModel>> groups = {};
    for (final id in checkedInIds) {
      final app = _workerIdMap[id];
      if (app == null) continue;
      final key = '${app.selectedWorkType}_${app.startTime}_${app.endTime}';
      groups.putIfAbsent(key, () => []).add(app);
    }

    if (groups.length <= 1) {
      // 단일 파트 → 기존 시트
      final scheduledTimes = checkedInIds
          .map((id) {
            final app = _workerIdMap[id];
            if (app == null) return '';
            return WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap);
          })
          .where((t) => t.isNotEmpty)
          .toSet()
          .toList();
      final time = await AttendanceQuickTimeSheet.show(
        context: context,
        title: '일괄 퇴근 (${checkedInIds.length}명)',
        scheduledTimes: scheduledTimes.isEmpty ? null : scheduledTimes,
        isCheckIn: false,
      );
      if (time != null) {
        if (!mounted) return;
        bool applyRounding = false;
        if (_attendanceRules != null) {
          final checkedInApps = checkedInIds
              .map((id) => _workerIdMap[id])
              .whereType<ApplicationModel>()
              .toList();
          final wouldChange = checkedInApps.any((app) {
            final attendance = _attendanceMap[app.id];
            if (attendance == null) return false;
            final checkInDt = attendance.checkInAt ??
                _hmToDateTime(_kstDay, attendance.checkIn ?? WorkDetailHelper.effectiveStart(app, _workDetailTimeMap));
            return _roundedCheckOut(app, checkInDt, time) != time;
          });
          if (wouldChange) {
            final choice = await _showRoundingPreviewDialog(
                isCheckIn: false, rows: _checkOutPreviews(checkedInApps, time));
            if (!mounted) return;
            if (choice == null) return;
            applyRounding = choice;
          }
        }
        await _processBatchCheckOut(time, checkedInIds, applyRounding: applyRounding);
      }
    } else {
      // 복수 파트 → 파트별 다이얼로그
      final groupTimes = await _showBatchByGroupDialog(groups, isCheckIn: false);
      if (groupTimes != null) {
        if (!mounted) return;
        bool applyRounding = false;
        if (_attendanceRules != null) {
          final wouldChange = groupTimes.entries.any((e) {
            final apps = groups[e.key] ?? [];
            return apps.any((app) {
              final attendance = _attendanceMap[app.id];
              if (attendance == null) return false;
              final checkInDt = attendance.checkInAt ??
                  _hmToDateTime(_kstDay, attendance.checkIn ?? WorkDetailHelper.effectiveStart(app, _workDetailTimeMap));
              return _roundedCheckOut(app, checkInDt, e.value) != e.value;
            });
          });
          if (wouldChange) {
            final choice = await _showRoundingPreviewDialog(isCheckIn: false, rows: [
              for (final e in groupTimes.entries)
                ..._checkOutPreviews(
                    (groups[e.key] ?? const <ApplicationModel>[])
                        .where((a) => checkedInIds.contains(a.id)),
                    e.value),
            ]);
            if (!mounted) return;
            if (choice == null) return;
            applyRounding = choice;
          }
        }
        await _processBatchCheckOutByGroup(groupTimes, checkedInIds, applyRounding: applyRounding);
      }
    }
  }

  /// 파트별 시간 설정 다이얼로그 (출근/퇴근 공용)
  /// Returns: groupKey → time 맵, 취소 시 null
  Future<Map<String, String>?> _showBatchByGroupDialog(
    Map<String, List<ApplicationModel>> groups, {
    required bool isCheckIn,
  }) async {
    // [UI-4] 기본 시각은 KST 벽시계 — 기기 시간대의 시·분이 아니다(단일 파트 시트와 같은 함수).
    final now = AttendanceQuickTimeSheet.roundedKstNow();
    final nowStr = FormatHelper.formatHourMinute(now.hour, now.minute);

    final Map<String, String> selectedTimes = {};
    for (final entry in groups.entries) {
      final firstApp = entry.value.first;
      final effT = isCheckIn
          ? WorkDetailHelper.effectiveStart(firstApp, _workDetailTimeMap)
          : WorkDetailHelper.effectiveEnd(firstApp, _workDetailTimeMap);
      selectedTimes[entry.key] = effT.isNotEmpty ? effT : nowStr;
    }

    final actionColor = isCheckIn ? AppColors.success : AppColors.purple;
    final actionLabel = isCheckIn ? '출근' : '퇴근';
    final actionIcon = isCheckIn ? Icons.login : Icons.logout;
    // [DU303] 출근/퇴근 의미는 머리 아이콘에만 둔다(자식 시트와 같은 짝) — 출근 success 전경 → successDark, 퇴근 purple 그대로.
    final actionIconColor = isCheckIn ? AppColors.successDark : AppColors.purple;
    final totalCount = groups.values.fold(0, (s, l) => s + l.length);

    // 시각 줄 필요폭 — 실제 렌더와 같은 상속 스타일(DefaultTextStyle 병합)·TextScaler·locale·방향으로 잰다.
    //   화면 폭·글자 배율 임계값으로 나누지 않는다. 비선형 배율도 TextPainter 가 그대로 받는다.
    double textWidthIn(BuildContext c, String text, TextStyle style) {
      final dts = DefaultTextStyle.of(c);
      final tp = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(c),
        textScaler: MediaQuery.textScalerOf(c),
        locale: Localizations.maybeLocaleOf(c),
        textWidthBasis: dts.textWidthBasis,
        textHeightBehavior: dts.textHeightBehavior,
      )..layout();
      final w = tp.maxIntrinsicWidth;
      tp.dispose();
      return w;
    }

    return showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final theme = Theme.of(ctx);
          return Dialog(
            // 본문 배경을 명시한다 — 미지정이면 M3 기본(colorScheme.surfaceContainerHigh)의
            //   옅은 보라 기운이 넓은 본문 전체에 깔렸다. 공용 확인창(StyledDialog)과 같은 흰 바탕.
            backgroundColor: AppColors.surface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * AppDialogSize.subSheetHeightRatio,
                maxWidth: 420,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // ── 헤더 ──
                  // 머리 전체 의미색 면(출근 success / 퇴근 purple α.10)을 걷는다 — 흰 바탕 그대로.
                  //   출근/퇴근 의미는 아래 작은 아이콘 타일(α.15)과 제목 글자가 계속 말한다(자식 시트와 같은 짝).
                  Container(
                    padding: ResponsiveHelper.cardPadding(ctx),
                    child: Row(
                      children: [
                        Container(
                          padding: EdgeInsets.all(ResponsiveHelper.spacing(ctx, 10)),
                          decoration: BoxDecoration(
                            color: actionColor.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(actionIcon, color: actionIconColor,
                              size: ResponsiveHelper.iconSize(ctx, 22)),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(ctx, 12)),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // B320/2.0 의 `일괄 출 / 근` — 표시만 낱말 사이에서 줄바꿈(의미 이름 원문).
                              Text(TextLayout.keepWords('파트별 일괄 $actionLabel'),
                                  semanticsLabel: '파트별 일괄 $actionLabel',
                                  style: ResponsiveHelper.subtitleStyle(ctx)
                                      .copyWith(fontWeight: FontWeight.bold)),
                              // [R7-P1-3] 일괄 처리 대상은 근무 건이다 —
                              //   한 사람이 하루에 두 파트를 가질 수 있고,
                              //   workDetailId 가 없는 구 문서는 한 파트로 합쳐진다.
                              // [DU308] 구분점 조각 사이에서만 줄바꿈(`3건 선택`·`2개 파트` 안을 끊지 않는다).
                              Text(TextLayout.phrases('$totalCount건 선택 · ${groups.length}개 파트'),
                                  semanticsLabel: '$totalCount건 선택 · ${groups.length}개 파트',
                                  style: ResponsiveHelper.smallStyle(ctx,
                                      color: AppColors.grey600)),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          // [DU303] 닫기 누름 48×48·중립 보조색(자식 시트와 같음)
                          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                          icon: const Icon(Icons.close, color: AppColors.textSecondary),
                          padding: EdgeInsets.zero,
                        ),
                      ],
                    ),
                  ),

                  // ── 바디 ──
                  Flexible(
                    child: SingleChildScrollView(
                      padding: ResponsiveHelper.cardPadding(ctx),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 현재 시간 전체 설정 버튼
                          OutlinedButton.icon(
                            onPressed: () {
                              final n = AttendanceQuickTimeSheet.roundedKstNow();
                              final t = FormatHelper.formatHourMinute(n.hour, n.minute);
                              setDialogState(() {
                                for (final k in selectedTimes.keys.toList()) {
                                  selectedTimes[k] = t;
                                }
                              });
                            },
                            icon: Icon(Icons.access_time,
                                size: ResponsiveHelper.iconSize(ctx, 16),
                                color: AppColors.grey700),
                            // `현재 시간으로 전 / 체 설정` — 낱말 사이에서만 줄바꿈(의미 이름 원문).
                            label: Text(TextLayout.keepWords('현재 시간으로 전체 설정'),
                                semanticsLabel: '현재 시간으로 전체 설정',
                                style: ResponsiveHelper.smallStyle(ctx,
                                    color: AppColors.grey700)),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: AppColors.border),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10)),
                              padding: EdgeInsets.symmetric(
                                  vertical: ResponsiveHelper.spacing(ctx, 10)),
                            ),
                          ),

                          SizedBox(height: ResponsiveHelper.spacing(ctx, 14)),

                          // 파트별 행
                          ...groups.entries.map((entry) {
                            final groupKey = entry.key;
                            final workers = entry.value;
                            // groups는 putIfAbsent(...).add() 로 생성 — 각 value 최소 1개 보장, .first 안전
                            final firstApp = workers.first;
                            final workTypeInfo = _workTypeMap[firstApp.selectedWorkType];
                            final dotColor = workTypeInfo?.color != null
                                ? FormatHelper.parseColor(workTypeInfo!.color!)
                                : theme.primaryColor;

                            return Container(
                              margin: EdgeInsets.only(
                                  bottom: ResponsiveHelper.spacing(ctx, 10)),
                              padding: ResponsiveHelper.cardPadding(ctx),
                              decoration: BoxDecoration(
                                color: AppColors.grey50,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: AppColors.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // 파트명 + 근무 건수
                                  Row(
                                    children: [
                                      Container(
                                        width: 10, height: 10,
                                        decoration: BoxDecoration(
                                            color: dotColor, shape: BoxShape.circle),
                                      ),
                                      SizedBox(width: ResponsiveHelper.spacing(ctx, 8)),
                                      Expanded(
                                        child: Text(
                                          // [R7-P1-3] 혼합 파트를 첫 업무로 말하지 않는다.
                                          _isMixedRelationGroup(workers)
                                              ? '여러 업무 ${workers.map((a) => a.selectedWorkType.trim()).where((t) => t.isNotEmpty).toSet().length}종'
                                              : firstApp.selectedWorkType,
                                          style: ResponsiveHelper.bodyStyle(ctx)
                                              .copyWith(fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                      Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: ResponsiveHelper.spacing(ctx, 8),
                                          vertical: ResponsiveHelper.spacing(ctx, 3),
                                        ),
                                        decoration: BoxDecoration(
                                          color: theme.primaryColor.withValues(alpha: 0.1),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: Text('${workers.length}건',
                                            style: ResponsiveHelper.tinyStyle(ctx,
                                                color: theme.primaryColor)),
                                      ),
                                    ],
                                  ),
                                  SizedBox(height: ResponsiveHelper.spacing(ctx, 4)),
                                  Text(
                                    '예정 ${firstApp.startTime} ~ ${firstApp.endTime}',
                                    style: ResponsiveHelper.smallStyle(ctx,
                                        color: AppColors.grey500),
                                  ),
                                  SizedBox(height: ResponsiveHelper.spacing(ctx, 10)),
                                  // 시간 표시 + 변경 버튼
                                  // 실제 필요폭이 이 줄의 가용폭을 넘을 때만 세로로 놓는다:
                                  //   위 전폭 시각 상자 → 기존 8 간격 → 끝쪽 정렬 변경(전폭으로 늘리지 않음).
                                  //   들어가면 기존 Expanded(시각 상자) + 간격 + 변경 Row 그대로다.
                                  LayoutBuilder(builder: (rowCtx, rowCons) {
                                    final timeText = selectedTimes[groupKey] ?? '--:--';
                                    final timeStyle = ResponsiveHelper.bodyStyle(ctx).copyWith(
                                      color: AppColors.textPrimary,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1,
                                    );
                                    final changeTextStyle = ResponsiveHelper.smallStyle(ctx,
                                            color: AppColors.brand)
                                        .copyWith(fontWeight: FontWeight.bold);
                                    final boxPadH = ResponsiveHelper.spacing(ctx, 14);
                                    final iconSize = ResponsiveHelper.iconSize(ctx, 15);
                                    final iconGap = ResponsiveHelper.spacing(ctx, 6);
                                    final rowGap = ResponsiveHelper.spacing(ctx, 8);
                                    final changePadH = ResponsiveHelper.spacing(ctx, 14);
                                    const changeMin = Size(64, 48);
                                    // [DU303] 의미색 면·선 → 중립 단색 면 + 본문색 숫자(자식 시트와 같은 표현). 크기·반경 그대로
                                    final timeBox = Container(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: boxPadH,
                                        vertical: ResponsiveHelper.spacing(ctx, 10),
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.grey100,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: AppColors.border),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(Icons.check_circle_outline,
                                              size: iconSize,
                                              color: AppColors.textSecondary),
                                          SizedBox(width: iconGap),
                                          Text(timeText, style: timeStyle),
                                        ],
                                      ),
                                    );
                                    final changeButton = OutlinedButton(
                                      onPressed: () async {
                                        final t = await AttendanceQuickTimeSheet.show(
                                          context: ctx,
                                          title:
                                              '${firstApp.selectedWorkType} $actionLabel 시간',
                                          scheduledTimes: (() {
                                            final t = isCheckIn
                                                ? WorkDetailHelper.effectiveStart(firstApp, _workDetailTimeMap)
                                                : WorkDetailHelper.effectiveEnd(firstApp, _workDetailTimeMap);
                                            return t.isNotEmpty ? [t] : null;
                                          })(),
                                          isCheckIn: isCheckIn,
                                        );
                                        if (t != null) {
                                          setDialogState(() => selectedTimes[groupKey] = t);
                                        }
                                      },
                                      // [DU303] 변경은 일반 진행 — brand 글자·외곽선, 누름 최소 64×48(테마 하한 유지)
                                      style: OutlinedButton.styleFrom(
                                        side: const BorderSide(color: AppColors.brand),
                                        foregroundColor: AppColors.brand,
                                        minimumSize: changeMin,
                                        shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(10)),
                                        padding: EdgeInsets.symmetric(
                                          horizontal: changePadH,
                                          vertical: ResponsiveHelper.spacing(ctx, 10),
                                        ),
                                      ),
                                      child: Text('변경', style: changeTextStyle),
                                    );
                                    // 필요폭: 상자(좌우 padding + 테두리 1×2 + 아이콘 + 간격 + 실제 시각 글자) + 줄 간격 + 변경 실제 폭.
                                    //   변경 글자는 버튼이 까는 글자 스타일(로컬 → 테마 → SDK 기본 labelLarge)에 병합해 잰다.
                                    //   변경 폭은 그 글자 + 좌우 padding(밀도 보정 포함)과 최소 폭(밀도 보정 포함) 중 큰 값이다.
                                    final rowDts = DefaultTextStyle.of(rowCtx).style;
                                    final timeW = textWidthIn(rowCtx, timeText, rowDts.merge(timeStyle));
                                    final buttonBase = OutlinedButtonTheme.of(rowCtx).style?.textStyle?.resolve(const <WidgetState>{}) ??
                                        Theme.of(rowCtx).textTheme.labelLarge ??
                                        const TextStyle();
                                    final changeW = textWidthIn(rowCtx, '변경', buttonBase.merge(changeTextStyle));
                                    final density = Theme.of(rowCtx).visualDensity.baseSizeAdjustment;
                                    final densityDx = density.dx > 0 ? density.dx : 0.0;
                                    final contentW = changeW + changePadH * 2 + densityDx * 2;
                                    final minW = changeMin.width + density.dx;
                                    final buttonW = contentW > minW ? contentW : minW;
                                    final boxNeed = boxPadH * 2 + 2 + iconSize + iconGap + timeW;
                                    final fits = boxNeed + rowGap + buttonW <= rowCons.maxWidth;
                                    if (fits) {
                                      return Row(
                                        children: [
                                          Expanded(child: timeBox),
                                          SizedBox(width: rowGap),
                                          changeButton,
                                        ],
                                      );
                                    }
                                    return Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        timeBox,
                                        SizedBox(height: rowGap),
                                        Align(
                                          alignment: AlignmentDirectional.centerEnd,
                                          child: changeButton,
                                        ),
                                      ],
                                    );
                                  }),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                  ),

                  // ── 푸터 ──
                  Padding(
                    padding: ResponsiveHelper.cardPadding(ctx),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(dialogContext),
                            style: OutlinedButton.styleFrom(
                              // [DU303] 취소 누름 최소 64×52(같은 줄 주 행동 높이)
                              minimumSize: const Size(64, 52),
                              side: BorderSide(color: AppColors.grey300),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              padding: EdgeInsets.symmetric(
                                  vertical: ResponsiveHelper.spacing(ctx, 14)),
                            ),
                            child: Text('취소',
                                style: ResponsiveHelper.bodyStyle(ctx,
                                    color: AppColors.grey700)
                                    .copyWith(fontWeight: FontWeight.w600)),
                          ),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(ctx, 12)),
                        Expanded(
                          flex: 2,
                          child: ElevatedButton(
                            onPressed: () => Navigator.pop(
                                dialogContext, Map<String, String>.from(selectedTimes)),
                            // [DU303] 최종 처리는 일반 진행 — brand 면·흰 글(자식 확정과 같음), 주 행동 최소 64×52
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.brand,
                              foregroundColor: AppColors.textOnDark,
                              minimumSize: const Size(64, 52),
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              padding: EdgeInsets.symmetric(
                                  vertical: ResponsiveHelper.spacing(ctx, 14)),
                            ),
                            // [DU308] 주 행동 이름도 낱말 사이에서만 줄바꿈(`처 / 리` 방지, 의미 이름 원문).
                            child: Text(TextLayout.keepWords('$actionLabel 처리 ($totalCount명)'),
                                semanticsLabel: '$actionLabel 처리 ($totalCount명)',
                                textAlign: TextAlign.center,
                                style: ResponsiveHelper.bodyStyle(ctx,
                                    color: AppColors.textOnDark)
                                    .copyWith(fontWeight: FontWeight.bold)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }


  // ═══════════════════════════════════════════════════════════
  // 출퇴근 처리 로직
  // ═══════════════════════════════════════════════════════════
}
