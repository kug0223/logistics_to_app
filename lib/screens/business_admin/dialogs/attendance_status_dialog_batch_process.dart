part of 'attendance_status_dialog.dart';

// 당일 근태 창 — 반올림 미리보기·일괄 처리 실행(본 파일에서 옮김 · 동작 그대로)
extension _AttStatusBatchProcess on _AttendanceStatusDialogState {
  /// 근무 시간 계산 (HH:mm(:ss) → 시간 단위 double)
  double _calcWorkHoursCompat(String checkIn, String checkOut) =>
      AttendanceStatusHelper.workMinutes(checkIn, checkOut) / 60.0;

  /// workDate + "HH:mm" → 시각(KST 근무일 + HH:mm · 반올림 차이 계산 전용) — [R6 J27 D5]
  DateTime _hmToDateTime(DateTime workDate, String hhmm) {
    final parts = hhmm.split(':');
    return Kst.atMinutes(workDate, int.parse(parts[0]) * 60 + int.parse(parts[1]));
  }

  /// workDate + checkIn DateTime + checkOut "HH:mm" → DateTime (야간 자동 처리, 반올림 전용)
  DateTime _hmToDateTimeCheckout(
      DateTime workDate, DateTime checkInDt, String checkOutHHmm) {
    var dt = _hmToDateTime(workDate, checkOutHHmm);
    if (!dt.isAfter(checkInDt)) dt = dt.add(const Duration(days: 1));
    return dt;
  }

  /// HH:mm → KST 기준 UTC epoch (CF 전송용)
  /// 기기 시간대(UTC 시뮬레이터 등)와 무관하게 항상 KST 기준으로 epoch 계산
  int _hmToKstEpochMs(DateTime workDate, String hhmm) {
    final parts = hhmm.split(':');
    return Kst.midnightOf(workDate.year, workDate.month, workDate.day)
        .add(Duration(hours: int.parse(parts[0]), minutes: int.parse(parts[1])))
        .millisecondsSinceEpoch;
  }

  /// 퇴근 시간 → KST 기준 UTC epoch (CF 전송용, 야간교대 자동처리)
  int _hmCheckoutToKstEpochMs(
      DateTime workDate, DateTime checkInDt, String checkOutHHmm) {
    final checkoutLocal = _hmToDateTime(workDate, checkOutHHmm);
    final isNextDay = !checkoutLocal.isAfter(checkInDt);
    var ms = _hmToKstEpochMs(workDate, checkOutHHmm);
    if (isNextDay) ms += const Duration(days: 1).inMilliseconds;
    return ms;
  }

  /// [R7-PAYROLL-POLICY.4] 일괄 대상자들의 적용 기준이 서로 다른가.
  ///
  ///   지원 시점 기준이 지원서에 고정되므로, 사업장이 그 사이 기준을 바꿨다면
  ///   같은 날 같은 사업장 안에서도 근무마다 기준이 다를 수 있다.
  ///   읽기를 추가하지 않는다 — 이미 들고 있는 지원서와 사업장 설정만 쓴다.
  bool _batchTargetsHaveMixedPolicy(List<ApplicationModel> targets) {
    if (targets.length < 2) return false;
    final first = targets.first.effectiveAttendanceRules(_attendanceRules);
    if (first == null) return false;
    return targets.skip(1).any((app) {
      final r = app.effectiveAttendanceRules(_attendanceRules);
      return r == null || !r.sameRulesAs(first);
    });
  }

  /// 지금 이 근무를 '미출근'으로 확정할 수 있는가 — 서버와 같은 경계.
  ///
  /// [R7-NOSHOW-ADMIN-ELIGIBILITY] 서버 `srvNoShowJudgeableFromMs` 와 같은 식:
  ///   예정 시작 + 지각 유예. 유예 안에 도착하면 지각조차 아니므로 그 시간
  ///   안에서는 "오지 않았다"가 아직 성립하지 않는다. 근로자의 직전 취소
  ///   정책(시작 5분 **전**)과는 다른 사건이라 그 값을 빌려 쓰지 않는다.
  ///   규칙이 없으면 서버가 메우는 기본값(5분)과 같은 값을 쓴다.
  bool _noShowJudgeable(ApplicationModel app) {
    final rules = app.effectiveAttendanceRules(_attendanceRules);
    final startTime = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
    final judgeableFrom = contractStartAt(_kstDay, startTime)
        .add(Duration(minutes: rules?.lateGrace ?? 5));
    return !AppClock.now().isBefore(judgeableFrom);
  }

  /// 출근 반올림 — 정책 미설정 시 입력값 그대로 반환
  ///
  /// [R7-PAYROLL-POLICY.4] 기준은 **이 근무의 약속**에서 온다.
  ///   사업장 현재 설정으로 미리보기를 만들면, 확정 뒤 설정이 바뀐 근무에서
  ///   화면이 말하는 처리 시각과 서버가 실제로 적용하는 시각이 달라진다
  ///   (서버는 `srvEffectiveAttendanceRules` — snapshot 우선).
  String _roundedCheckIn(ApplicationModel app, String rawTime) {
    final rules = app.effectiveAttendanceRules(_attendanceRules);
    if (rules == null) return rawTime;
    final startTime = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
    final contractStart = contractStartAt(_kstDay, startTime);
    final punchAt = _hmToDateTime(_kstDay, rawTime);
    final offsetMin = punchAt.difference(contractStart).inMinutes;
    return processCheckin(
      offsetMinutes: offsetMin,
      referenceAt: contractStart,
      rules: rules,
    ).rounded;
  }

  /// 퇴근 반올림 — 정책 미설정 시 입력값 그대로 반환
  ///
  /// [R7-PAYROLL-POLICY.4] 출근과 같은 출처를 쓴다 — 한 근무에 두 기준이
  ///   생기면 안 된다.
  String _roundedCheckOut(ApplicationModel app, DateTime checkInDt, String rawCheckOutTime) {
    final rules = app.effectiveAttendanceRules(_attendanceRules);
    if (rules == null) return rawCheckOutTime;
    final startTime = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
    final endTimeStr = app.endTime.isNotEmpty ? app.endTime : rawCheckOutTime;
    final contractEnd = contractEndAt(_kstDay, startTime, endTimeStr);
    final punchAt = _hmToDateTimeCheckout(_kstDay, checkInDt, rawCheckOutTime);
    final offsetMin = punchAt.difference(contractEnd).inMinutes;
    return processCheckout(
      offsetMinutes: offsetMin,
      referenceAt: contractEnd,
      rules: rules,
    ).rounded;
  }

  /// [ROUNDING-PREVIEW.27] 확인 창에 보여 줄 근로자별 결과 — 실제 처리(`_process*`)와 **같은 함수**로 만든다.
  /// 파트별 창 머리말과 같은 시간대(지원서의 근무 시간) — 비어 있으면 업무 정의의 시간.
  String _previewShift(ApplicationModel app) {
    final s = app.startTime.isNotEmpty ? app.startTime : WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
    final e = app.endTime.isNotEmpty ? app.endTime : WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap);
    return '$s~$e';
  }

  String _previewName(ApplicationModel app) {
    final u = _userMap[app.uid];
    final name = u?.name ?? '근무자';
    final p = u?.personLabel;
    return p == null ? name : '$name ($p)';
  }

  /// 출근 처리 대상(미출근)의 [time] → 기준 적용 결과.
  List<RoundingPreviewRow> _checkInPreviews(Iterable<ApplicationModel> apps, String time) => [
        for (final app in apps)
          if (_getAttendanceStatus(app)['status'] == 'pending')
            (name: _previewName(app), shift: _previewShift(app), raw: time, applied: _roundedCheckIn(app, time)),
      ];

  /// 퇴근 처리 대상의 [time] → 기준 적용 결과. 처리에서 건너뛰는 건(급여 확정·출근 기록 없음)은 빼고,
  ///   출근 시각도 처리와 같은 식(`checkInAt ?? checkIn`)으로 잡는다.
  List<RoundingPreviewRow> _checkOutPreviews(Iterable<ApplicationModel> apps, String time) => [
        for (final app in apps)
          if (_attendanceMap[app.id] case final att?
              when att.checkIn != null &&
                  att.wageStatus != AttendanceModel.wageConfirmed &&
                  att.wageStatus != AttendanceModel.wageTransferred)
            (
              name: _previewName(app),
              shift: _previewShift(app),
              raw: time,
              applied: _roundedCheckOut(app, att.checkInAt ?? _hmToDateTime(_kstDay, att.checkIn!), time),
            ),
      ];

  /// 일괄 시간 조정의 기준 적용 결과 — `_processBatchAdjustTime` 과 같은 식(출근 먼저, 그 결과로 퇴근).
  List<RoundingPreviewRow> _adjustPreviews(
      List<ApplicationModel> targets, String? newIn, String? newOut) {
    String span(String? i, String? o) => [
          if (i != null) '출근 $i',
          if (o != null) '퇴근 $o',
        ].join(' · ');
    return [
      for (final app in targets)
        if (_attendanceMap[app.id] case final att?
            when att.wageStatus != AttendanceModel.wageConfirmed &&
                att.wageStatus != AttendanceModel.wageTransferred)
          () {
            final rIn = newIn != null ? _roundedCheckIn(app, newIn) : null;
            final effIn = rIn ?? att.checkIn ?? WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
            final inDt = rIn != null
                ? _hmToDateTime(_kstDay, rIn)
                : att.checkInAt ?? _hmToDateTime(_kstDay, effIn);
            final rOut = newOut != null ? _roundedCheckOut(app, inDt, newOut) : null;
            return (name: _previewName(app), shift: _previewShift(app), raw: span(newIn, newOut), applied: span(rIn, rOut));
          }(),
    ];
  }

  /// 근태 기준 적용 여부 선택 — 적용 시 true, 그대로 시 false, 취소 시 null.
  ///
  ///   [ROUNDING-PREVIEW.27] 예전 창은 "일부 근로자에게 다르게 적용될 수 있습니다" 만 말해서,
  ///   적용을 눌러 처리가 끝난 뒤에야 몇 시로 기록됐는지 알 수 있었다. 이제 근로자별로
  ///   `입력 → 적용 시` 를 먼저 보여 주고, 결과가 하나면 버튼에 그 시각을 적는다.
  ///   기준은 이 근무에 약속된 근태 기준이다(설정 화면 '근태 및 급여 처리 기준') — '사업장 정책' 이라
  ///   부르지 않는다(확정 뒤 설정이 바뀐 사업장에서 틀린 말이 된다).
  Future<bool?> _showRoundingPreviewDialog({
    required bool isCheckIn,
    required List<RoundingPreviewRow> rows,
  }) {
    final label = isCheckIn ? '출근' : '퇴근';
    final changed = rows.where((r) => r.applied != r.raw).toList();
    final unchanged = rows.length - changed.length;
    final raws = rows.map((r) => r.raw).toSet();
    final applieds = rows.map((r) => r.applied).toSet();
    const maxRows = 5;
    final keepLabel = raws.length == 1 ? '${raws.first} 그대로' : '입력한 시각 그대로';
    final applyLabel = applieds.length == 1 ? '${applieds.first}으로 기록' : '기준 적용';
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.auto_fix_high, color: AppColors.brand, size: 20),
            SizedBox(width: 8),
            Flexible(
              child: Text('근태 기준 적용',
                  style: ResponsiveHelper.subtitleStyle(ctx).copyWith(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('이 근무의 근태 기준을 적용하면 $label 시각이 이렇게 기록돼요.',
                style: ResponsiveHelper.smallStyle(ctx, color: AppColors.grey700)),
            SizedBox(height: ResponsiveHelper.spacing(ctx, 10)),
            Container(
              padding: EdgeInsets.all(ResponsiveHelper.spacing(ctx, 10)),
              decoration: BoxDecoration(
                color: AppColors.brandSurface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.brand.withValues(alpha: 0.2)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final r in changed.take(maxRows))
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(ctx, 3)),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(r.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ResponsiveHelper.smallStyle(ctx, color: AppColors.textPrimary)),
                                Text(r.shift,
                                    style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.grey500)),
                              ],
                            ),
                          ),
                          SizedBox(width: ResponsiveHelper.spacing(ctx, 8)),
                          Text(r.raw,
                              style: ResponsiveHelper.smallStyle(ctx, color: AppColors.grey500)),
                          Icon(Icons.arrow_right_alt,
                              size: ResponsiveHelper.iconSize(ctx, 16), color: AppColors.grey500),
                          Text(r.applied,
                              style: ResponsiveHelper.smallStyle(ctx, color: AppColors.brandDark)
                                  .copyWith(fontWeight: FontWeight.w700)),
                        ],
                      ),
                    ),
                  if (changed.length > maxRows)
                    Text('외 ${changed.length - maxRows}명도 바뀌어요',
                        style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.brandDark)),
                  if (unchanged > 0)
                    Padding(
                      padding: EdgeInsets.only(top: ResponsiveHelper.spacing(ctx, 4)),
                      child: Text('나머지 $unchanged명은 입력한 시각 그대로예요',
                          style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.grey600)),
                    ),
                ],
              ),
            ),
          ],
          ),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        actions: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  style: OutlinedButton.styleFrom(
                    padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(ctx, 12)),
                    side: BorderSide(color: AppColors.grey300),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: Text(keepLabel,
                      textAlign: TextAlign.center,
                      style: ResponsiveHelper.bodyStyle(ctx, color: AppColors.grey600)),
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(ctx, 10)),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: ElevatedButton.styleFrom(
                    // 주 행동 채움 info → brand(흰 글 대비) — 두 글 갈래 같은 단추. 선택 시각 · 반올림 · 반환값 · 콜백 그대로.
                    backgroundColor: AppColors.brand,
                    foregroundColor: AppColors.textOnDark,
                    padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(ctx, 12)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: Text(
                    applyLabel,
                    textAlign: TextAlign.center,
                    style: ResponsiveHelper.bodyStyle(ctx, color: AppColors.textOnDark).copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 출근/퇴근 시간으로 DB status 결정 — effectiveStart/End 우선 적용
  String _deriveStatus(ApplicationModel app, String checkIn, String? checkOut) =>
      AttendanceStatusHelper.deriveStatus(
        app, checkIn, checkOut,
        effStart: WorkDetailHelper.effectiveStart(app, _workDetailTimeMap),
        effEnd:   WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap),
      );

  /// 일괄 출근 처리 — CF callableBatchCheckIn 경유
  Future<void> _processBatchCheckIn(String time, {bool applyRounding = false}) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final entries = <Map<String, dynamic>>[];
      final lateApps = <ApplicationModel>[];

      for (var appId in _selectedIds) {
        final idx = _confirmedWorkers.indexWhere((a) => a.id == appId);
        if (idx == -1) continue;
        final app = _confirmedWorkers[idx];
        final status = _getAttendanceStatus(app);
        if (status['status'] != 'pending') continue;

        // 반올림 정책 적용 여부에 따라 유효 시간 결정
        final effectiveTime = applyRounding ? _roundedCheckIn(app, time) : time;
        final existing = _attendanceMap[app.id];
        final checkInMs = _hmToKstEpochMs(_kstDay, effectiveTime);
        final entry = <String, dynamic>{
          'applicationId': app.id,
          'workDateMs': _kstDayStartMs,
          'userId': app.uid,
          'businessId': app.businessId,
          'businessName': app.businessName,
          'workType': app.selectedWorkType,
          'status': _deriveStatus(app, effectiveTime, null),
          'checkInMs': checkInMs,
        };
        if (existing != null) entry['attendanceId'] = existing.id;
        entries.add(entry);

        final expectedStartTime = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
        if (AttendanceStatusHelper.isLate(
          effectiveTime, expectedStartTime,
          isNextDay: AttendanceStatusHelper.isNextDayCheckIn(effectiveTime, expectedStartTime),
        )) {
          lateApps.add(app);
        }
      }

      if (entries.isEmpty) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final result = await AlfitApi.instance.attendance.batchCheckIn({'businessId': _selectedBusinessId, 'entries': entries});

      final processed = result['processed'] as int? ?? 0;
      // 처리하지 못한 건을 성공 옆에 묻지 않는다.
      final failed = result['failed'] as int? ?? 0;

      // 지각 신뢰도 연동 — CF 성공 후, 단건 실패는 무시
      await Future.wait(lateApps.map((app) async {
        final attendanceId = _attendanceMap[app.id]?.id;
        if (attendanceId == null) {
          debugPrint('⚠️ callableReportLate 건너뜀: attendanceId 없음 (appId=${app.id})');
          return;
        }
        try {
          await ApiTransport.instance.callRaw(ApiFns.callableReportLate, {
            'userId': app.uid,
            'businessId': app.businessId,
            'mode': 'late',
            'attendanceId': attendanceId,
          });
        } catch (cfErr) {
          debugPrint('⚠️ callableReportLate 실패 (무시): $cfErr');
        }
      }));

      if (!mounted) return;
      // 처리하지 못한 건이 있으면 그 사실을 함께 말한다.
      if (failed > 0) {
        ToastHelper.showWarning(
            '$processed명 출근 처리 · $failed명 처리하지 못했습니다');
        _warnDayMismatch(result); // 근무일 불일치 건은 따로 말한다
      } else if (processed > 0) {
        ToastHelper.showSuccess('$processed명 출근 처리 완료');
      }
      if (processed > 0) {
        _hasChanges = true;
      }
      if (entries.length - processed > 0) {
        ToastHelper.showWarning('${entries.length - processed}명 처리 실패');
      }

      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (일괄출근).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 일괄 출근 처리 실패: $e');
      if (!mounted) return;
      // 같은 근태에 내용이 다른 두 항목 → 서버가 요청 전체를 거절(처리 0). 이유를 말하고 최신 근태를 다시 읽는다.
      if (batchCheckInRejectMessageOf(e) case final conflictMsg?) {
        ToastHelper.showError(conflictMsg);
        await _reloadAttendanceAfterReject();
        return;
      }
      ToastHelper.showError('일괄 출근 처리 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  static String _checkoutFailureNote(Object? data) =>
      AttendanceStatusDialog.checkoutFailureNote(data);

  /// 일괄 출근 결과의 근무일 불일치(attendanceDayMismatch) 건 — 부분 실패 문구와 별도 한 줄.
  static void _warnDayMismatch(Object? data) {
    final note = attendanceDayMismatchNote(data).trim();
    if (note.isNotEmpty) ToastHelper.showWarning(note);
  }

  /// 일괄 퇴근 처리 — CF callableBatchCheckOut 경유
  Future<void> _processBatchCheckOut(String time, List<String> targetIds, {bool applyRounding = false}) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final entries = <Map<String, dynamic>>[];
      int skipCount = 0;
      int noCheckInCount = 0;

      for (var appId in targetIds) {
        final idx = _confirmedWorkers.indexWhere((a) => a.id == appId);
        if (idx == -1) continue;
        final app = _confirmedWorkers[idx];
        final attendance = _attendanceMap[app.id];
        if (attendance == null) continue;

        if (attendance.wageStatus == AttendanceModel.wageConfirmed ||
            attendance.wageStatus == AttendanceModel.wageTransferred) {
          skipCount++;
          continue;
        }
        // 출근 기록이 없으면 퇴근을 만들지 않는다 — 예정 시작으로 메우면
        //   일하지 않은 사람에게 근무시간이 생긴다(서버도 notCheckedIn 으로 거절한다).
        if (attendance.checkIn == null) {
          noCheckInCount++;
          continue;
        }

        final checkIn = attendance.checkIn!;
        final checkInDtForOut = attendance.checkInAt ?? _hmToDateTime(_kstDay, checkIn);
        final effectiveTime = applyRounding ? _roundedCheckOut(app, checkInDtForOut, time) : time;
        final minutes = AttendanceStatusHelper.workMinutes(checkIn, effectiveTime);
        if (minutes <= 0) {
          skipCount++;
          continue;
        }
        if (minutes > 16 * 60) {
          skipCount++;
          continue;
        }

        entries.add({
          'attendanceId': attendance.id,
          'checkOutMs': _hmCheckoutToKstEpochMs(_kstDay, checkInDtForOut, effectiveTime),
          'workHours': _calcWorkHoursCompat(checkIn, effectiveTime),
          'status': _deriveStatus(app, checkIn, effectiveTime),
          'resetWageDetail': attendance.wageStatus == AttendanceModel.wageCalculated,
        });
      }

      if (entries.isEmpty) {
        if (!mounted) return;
        if (noCheckInCount > 0) ToastHelper.showWarning('출근 기록이 없는 근무 $noCheckInCount건은 퇴근을 처리할 수 없어요');
        if (skipCount > 0) ToastHelper.showWarning('$skipCount명은 처리 불가 (시간 역전 또는 16시간 초과)');
        return;
      }

      final result = await AlfitApi.instance.attendance.batchCheckOut({'businessId': _selectedBusinessId, 'entries': entries});

      if (noCheckInCount > 0 && mounted) {
        ToastHelper.showWarning('출근 기록이 없는 근무 $noCheckInCount건은 퇴근을 처리하지 않았어요');
      }
      final processed = result['processed'] as int? ?? 0;
      // 서버가 분류한 실패 건수를 그대로 쓴다.
      //   클라이언트가 미리 센 skipCount는 "급여 확정/이체" 하나만 알고,
      //   나머지 사유(근태 없음·다른 사업장·미래 날짜 등)는 몰랐다.
      final failed = result['failed'] as int? ?? 0;

      if (!mounted) return;
      if (failed > 0) {
        // 전부 실패한 경우도 성공처럼 말하지 않는다.
        ToastHelper.showWarning((processed > 0
                ? '$processed명 퇴근 처리 · $failed명 처리하지 못했습니다'
                : '$failed명 모두 처리하지 못했습니다') +
            _checkoutFailureNote(result));
      } else if (processed > 0) {
        ToastHelper.showSuccess('$processed명 퇴근 처리 완료');
      }
      if (processed > 0) _hasChanges = true;

      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (일괄퇴근).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 일괄 퇴근 처리 실패: $e');
      if (!mounted) return;
      ToastHelper.showError('일괄 퇴근 처리 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 파트별 일괄 출근 처리 — CF callableBatchCheckIn 경유
  Future<void> _processBatchCheckInByGroup(Map<String, String> groupTimes, {bool applyRounding = false}) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final entries = <Map<String, dynamic>>[];
      final lateApps = <ApplicationModel>[];

      for (final appId in _selectedIds) {
        final idx = _confirmedWorkers.indexWhere((a) => a.id == appId);
        if (idx == -1) continue;
        final app = _confirmedWorkers[idx];
        final groupKey = '${app.selectedWorkType}_${app.startTime}_${app.endTime}';
        final time = groupTimes[groupKey];
        if (time == null) continue;

        final status = _getAttendanceStatus(app);
        if (status['status'] != 'pending') continue;

        final effectiveTime = applyRounding ? _roundedCheckIn(app, time) : time;
        final existing = _attendanceMap[app.id];
        final entry = <String, dynamic>{
          'applicationId': app.id,
          'workDateMs': _kstDayStartMs,
          'userId': app.uid,
          'businessId': app.businessId,
          'businessName': app.businessName,
          'workType': app.selectedWorkType,
          'status': _deriveStatus(app, effectiveTime, null),
          'checkInMs': _hmToKstEpochMs(_kstDay, effectiveTime),
        };
        if (existing != null) entry['attendanceId'] = existing.id;
        entries.add(entry);

        final expectedStartTime = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
        if (AttendanceStatusHelper.isLate(
          effectiveTime, expectedStartTime,
          isNextDay: AttendanceStatusHelper.isNextDayCheckIn(effectiveTime, expectedStartTime),
        )) {
          lateApps.add(app);
        }
      }

      if (entries.isNotEmpty) {
        final result = await AlfitApi.instance.attendance.batchCheckIn({'businessId': _selectedBusinessId, 'entries': entries});

        final processed = result['processed'] as int? ?? 0;
        // 처리하지 못한 건을 성공 옆에 묻지 않는다.
        final failed = result['failed'] as int? ?? 0;

        await Future.wait(lateApps.map((app) async {
          final attendanceId = _attendanceMap[app.id]?.id;
          if (attendanceId == null) {
            debugPrint('⚠️ callableReportLate 건너뜀: attendanceId 없음 (appId=${app.id})');
            return;
          }
          try {
            await ApiTransport.instance.callRaw(ApiFns.callableReportLate, {
              'userId': app.uid,
              'businessId': app.businessId,
              'mode': 'late',
              'attendanceId': attendanceId,
            });
          } catch (cfErr) {
            debugPrint('⚠️ callableReportLate 실패 (무시): $cfErr');
          }
        }));

        if (!mounted) return;
        if (processed > 0) {
          if (failed > 0) {
            ToastHelper.showWarning('$processed명 출근 처리 · $failed명 처리하지 못했습니다');
            _warnDayMismatch(result); //
          } else {
            ToastHelper.showSuccess('$processed명 출근 처리 완료');
          }
          _hasChanges = true;
        }
        if (entries.length - processed > 0) ToastHelper.showWarning('${entries.length - processed}명 처리 실패');
      }

      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (파트별출근).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 파트별 일괄 출근 처리 실패: $e');
      if (!mounted) return;
      // 위 일괄 출근과 같은 거절 처리.
      if (batchCheckInRejectMessageOf(e) case final conflictMsg?) {
        ToastHelper.showError(conflictMsg);
        await _reloadAttendanceAfterReject();
        return;
      }
      ToastHelper.showError('일괄 출근 처리 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 파트별 일괄 퇴근 처리 — CF callableBatchCheckOut 경유
  Future<void> _processBatchCheckOutByGroup(
      Map<String, String> groupTimes, List<String> targetIds, {bool applyRounding = false}) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final entries = <Map<String, dynamic>>[];
      // [W-3] 실패 이유를 이름과 함께 수집 — 시간 역전 vs 16시간 초과 구별
      final List<String> failMessages = [];

      for (final appId in targetIds) {
        final idx = _confirmedWorkers.indexWhere((a) => a.id == appId);
        if (idx == -1) continue;
        final app = _confirmedWorkers[idx];
        final groupKey = '${app.selectedWorkType}_${app.startTime}_${app.endTime}';
        final time = groupTimes[groupKey];
        if (time == null) continue;

        final attendance = _attendanceMap[app.id];
        if (attendance == null) continue;

        final workerName = _userMap[app.uid]?.name ?? '근무자';
        if (attendance.wageStatus == AttendanceModel.wageConfirmed || // presentation-ok: 수정 불가 업무 규칙(확정·이체 건 차단) — 표시 갈래 아님
            attendance.wageStatus == AttendanceModel.wageTransferred) {
          failMessages.add('$workerName: 급여 확정/이체 완료 건은 수정 불가');
          continue;
        }
        // 출근 기록 없음 — 예정 시작으로 메우지 않는다.
        if (attendance.checkIn == null) {
          failMessages.add('$workerName: 출근 기록이 없어 퇴근을 처리할 수 없어요');
          continue;
        }

        final checkIn = attendance.checkIn!;
        final checkInDtForOut = attendance.checkInAt ?? _hmToDateTime(_kstDay, checkIn);
        final effectiveTime = applyRounding ? _roundedCheckOut(app, checkInDtForOut, time) : time;
        final minutes = AttendanceStatusHelper.workMinutes(checkIn, effectiveTime);
        if (minutes <= 0) {
          failMessages.add('$workerName: 퇴근 시간이 출근 시간보다 앞서 있습니다');
          continue;
        }
        if (minutes > 16 * 60) {
          failMessages.add('$workerName: 16시간 초과 (${minutes ~/ 60}시간 ${minutes % 60}분)');
          continue;
        }

        entries.add({
          'attendanceId': attendance.id,
          'checkOutMs': _hmCheckoutToKstEpochMs(_kstDay, checkInDtForOut, effectiveTime),
          'workHours': _calcWorkHoursCompat(checkIn, effectiveTime),
          'status': _deriveStatus(app, checkIn, effectiveTime),
          'resetWageDetail': attendance.wageStatus == AttendanceModel.wageCalculated,
        });
      }

      if (entries.isNotEmpty) {
        final result = await AlfitApi.instance.attendance.batchCheckOut({'businessId': _selectedBusinessId, 'entries': entries});

        final processed = result['processed'] as int? ?? 0;
        // 그룹 경로도 같은 분기를 쓴다.
        final failed = result['failed'] as int? ?? 0;

        if (!mounted) return;
        if (failed > 0) {
          ToastHelper.showWarning((processed > 0
                  ? '$processed명 퇴근 처리 · $failed명 처리하지 못했습니다'
                  : '$failed명 모두 처리하지 못했습니다') +
              _checkoutFailureNote(result));
        } else if (processed > 0) {
          ToastHelper.showSuccess('$processed명 퇴근 처리 완료');
        }
        if (processed > 0) _hasChanges = true;
      }

      if (!mounted) return;
      if (failMessages.isNotEmpty) {
        ToastHelper.showWarning('${failMessages.length}명 처리 실패\n${failMessages.join('\n')}');
      }

      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (파트별퇴근).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 파트별 일괄 퇴근 처리 실패: $e');
      if (mounted) ToastHelper.showError('일괄 퇴근 처리 실패');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }






  // ═══════════════════════════════════════════════════════════
  // 노쇼 처리
  // ═══════════════════════════════════════════════════════════





  /// 일괄 마감 취소 (선택된 최종확정 근무자 전체)
  // [설계] WriteBatch 500 ops 제한 검토:
  // 1인당 attendance + users 2 ops → 249명까지 단일 batch로 처리 가능.
  // 마감 취소는 선택된 wageConfirmed 근무자 대상으로 관리자가 수동 선택 후 실행하므로
  // 한 번에 수백 명을 선택하는 경우는 현실적으로 없다.
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_batchCancelFinalLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _batchCancelFinal() =>
      ActionGuard.runVoid(ActionGuard.ownerKey('attendanceStatus._isLoading', this), () => _batchCancelFinalLocked());

  /// 마감취소 실행 가능? — 확인된 거부만 '권한 없음', 모름/확인 실패는 '확인하지 못함'(J25).
  bool _wageAllowedOrToast(String? businessId) {
    final m = AdminPermissions.of(context, listen: false)
        .check(Perm.manageWage, businessId)
        .blockedMessage('마감취소 권한이 없습니다.');
    if (m != null) ToastHelper.showWarning(m);
    return m == null;
  }

  Future<void> _batchCancelFinalLocked() async {
    // PERM-02: 마감취소 권한 확인 — 급여 관련이므로 canManageWage
    // [R6 J21·J20] 이 창이 고른 사업장(실제 대상)으로 · 확인 창 뒤 쓰기 직전에 같은 대상으로 다시 확인.
    if (!_wageAllowedOrToast(_selectedBusinessId)) return;
    if (_isLoading) return;
    final targets = _selectedFinalConfirmedApps;
    if (targets.isEmpty) return;

    final names = targets
        .map((a) => _userMap[a.uid]?.name ?? '알수없음')
        .join(', ');
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '마감취소 (${targets.length}명)',
      message: '$names\n\n위 근무자들의 마감을 취소하시겠습니까?\n급여확정 상태로 되돌아가며, 지원자에게 급여가 숨겨집니다.',
      confirmText: '마감취소', confirmColor: AppColors.errorDark,
    );
    if (!confirmed || !mounted) return;
    if (!_wageAllowedOrToast(_selectedBusinessId)) return;
    setState(() => _isLoading = true);

    // CF callableCancelFinalConfirmation 경유 — 서버에서 wageTransferred 건 재차 방어
    final attendanceIds = targets
        .map((app) => _attendanceMap[app.id]?.id)
        .whereType<String>()
        .toList();

    try {
      final result = await AlfitApi.instance.wage.cancelFinalConfirmation({'businessId': _selectedBusinessId, 'attendanceIds': attendanceIds});
      if (!mounted) return;
      // [12-06 감사8 F3] 이미 마감 취소된 건(재시도)은 성공 · 건너뛴 건(이체 완료·정산 잠금 등)은 사유를 보인다.
      final outcome = WageBatchOutcome.fromResult(result, attendanceIds);
      final processed = outcome.doneIds.length;

      // [R8-P3B.2] 마감취소 알림은 callableCancelFinalConfirmation 가 보낸다.
      //   취소 CF 가 끝난 뒤 인원수만큼 알림 callable 을 다시 불렀다 —
      //   화면이 그걸 await 했고, 같은 이벤트의 문구를 급여 화면도 따로
      //   만들고 있었다. 이제 CF 한 곳에서 처리한다.
      //   (TrustScore 는 onAttendanceWageStatusChanged 트리거가 그대로 처리)

      if (!mounted) return;
      _hasChanges = true;
      if (outcome.skippedReasons.isEmpty) {
        ToastHelper.showSuccess('$processed명 마감취소 완료');
      } else {
        final reasons = outcome.skippedReasons.values.map(wageBatchSkipReasonLabel).toSet().join(' · ');
        ToastHelper.showWarning('$processed명 마감취소 · ${outcome.skippedReasons.length}명 제외 ($reasons)');
      }
      // [R8-P1C] 서버가 바꾼 것은 근태 문서뿐이다 (마감취소).
      await _refreshAttendanceOnly();
    } catch (e) {
      debugPrint('❌ 마감 취소 실패: $e');
      if (!mounted) return;
      ToastHelper.showError(wageActionErrorMessage(e, action: '마감 취소'));
      // 결과 모름이면 실제로 취소됐을 수 있다 — 근태를 다시 읽는다.
      if (wageActionMayHaveApplied(e)) {
        _hasChanges = true;
        await _refreshAttendanceOnly();
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}
