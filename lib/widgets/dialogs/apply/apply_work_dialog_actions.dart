part of 'apply_work_dialog.dart';

// 지원 대화상자 — 날짜 키·지원 캐시 도우미·지원·지원 취소·확정 취소·새로고침·안내 창(행동). apply_work_dialog.dart 에서 나눔(동작 동일).
extension _ApplyWorkActions on _ApplyWorkDialogState {
  /// `_scopedAppsByDate` 의 **유일한** 키 생성자.
  ///
  ///   기존 `_applicationsByDate` 는 같은 날짜를 두 가지로 만들고 있었다 —
  ///   적재는 `DateTime.utc(...)`(= `toKstDate` 와 같은 꼴), 메인 TO 카드는
  ///   **로컬** `DateTime(...)`. Dart 의 `DateTime ==` 는 `isUtc` 까지 보므로
  ///   그 둘은 **같은 날짜여도 다른 키**다. 그래서 메인 TO 카드의 관계 조회가
  ///   늘 빗나갔고, 이미 지원한 업무에도 `지원` 버튼이 떴다.
  ///   새 맵은 쓰는 곳과 읽는 곳이 이 함수 하나를 지난다. 식을 새로 고르지
  ///   않고 `_loadDateApplications` 가 쓰던 식을 **그대로** 옮겼다.
  DateTime _appsDateKey(DateTime date) => _isLongTerm
      ? FormatHelper.toKstDate(widget.mainTO.date)
      : DateTime.utc(date.year, date.month, date.day);

  /// 관계 → 카드 표현. 낱말을 새로 만들지 않는다.
  WorkApplicationStatus _statusOfRelation(WorkApplyRelation r) => switch (r) {
        WorkApplyRelation.none => WorkApplicationStatus.notApplied,
        WorkApplyRelation.pending => WorkApplicationStatus.pending,
        WorkApplyRelation.invited => WorkApplicationStatus.invited,
        WorkApplyRelation.contractPending ||
        WorkApplyRelation.confirmed =>
          WorkApplicationStatus.confirmed,
      };

  String _dateKey(DateTime date) {
    return _ApplyWorkDialogState._isoFmt.format(date);
  }

  String _makeWorkKey(String workType, String startTime, String endTime) {
    return '${workType}_${startTime}_$endTime';
  }

  /// 날짜/슬롯 기준으로 지원서를 필터링한다.
  /// 그룹 TO는 같은 toId를 여러 날짜가 공유하므로, 다른 날짜의 지원서가
  /// 현재 dateKey 캐시에 섞여드는 것을 방지하기 위해 사용한다.
  List<ApplicationModel> _filterApplicationsByDateOrSlot(
      List<ApplicationModel> apps, DateTime dateKey) {
    // 슬롯 ID 결정: 그룹 TO는 날짜별 슬롯, 단일 flex TO는 widget.slotId
    final String? expectedSlotId;
    if (_isGroupTO) {
      expectedSlotId = widget.groupSlotIdsByDate?[dateKey];
    } else {
      expectedSlotId = widget.slotId;
    }

    if (expectedSlotId != null) {
      // slotId 기준 필터 (가장 정확)
      final bySlot = apps.where((a) => a.slotId == expectedSlotId).toList();
      if (bySlot.isNotEmpty) return bySlot;
      // slotId 미부여 기존 데이터 호환: workDate 기준으로 fallback
    }

    // workDate 기준 필터 (비 flex TO 또는 slotId 없는 기존 데이터)
    return apps.where((a) {
      // [R6-B J27] 저장 시각 → KST 근무일 키 — dateKey(DateTime.utc 키)와 같은 공간(기기 local 값은 utc 키와 == 가 될 수 없었다).
      final d = Kst.dayOf(a.workDate);
      return d == dateKey;
    }).toList();
  }

  /// Firestore에서 받아온 지원서 목록을 _applicationsByDate에 저장할 형태로 변환한다.
  ///
  /// - 단기/그룹: _filterApplicationsByDateOrSlot으로 해당 날짜/슬롯의 지원서만 추출
  /// - 장기공고: 날짜 필터 없이 전체 사용 (dateKey = TO 시작일 고정)
  /// - 공통: 퇴사/해지 완료된 장기공고 지원서 제거
  /// 그 날짜/슬롯 범위로만 좁힌다 — **상태로는 거르지 않는다.**
  ///
  ///   상태 판정은 `ApplicationRelationResolver` 의 몫이다. 여기서 미리
  ///   걸러 버리면 INVITED 처럼 서버가 막는 상태가 "없는 것" 이 된다.
  List<ApplicationModel> _scopeApps(
          List<ApplicationModel> applications, DateTime dateKey) =>
      _isLongTerm
          ? applications
          : _filterApplicationsByDateOrSlot(applications, dateKey);

  Map<String, ApplicationModel> _buildActiveDateCache(
      List<ApplicationModel> applications, DateTime dateKey) {
    final scoped = _scopeApps(applications, dateKey);

    final active = scoped.where((app) {
      // 단기 TO도 CANCELED/REJECTED 제외
      // 동일 workKey에 CANCELED→PENDING 순으로 존재 시 CANCELED가 마지막에 Map에 기록되어 PENDING을 덮어쓰는 버그
      // 장기/단기 모두 pending/confirmed 계열만 캐시에 포함
      return app.status == AppStatus.pending || AppStatus.confirmedStatuses.contains(app.status);
    }).toList();

    return {
      for (final app in active)
        _makeWorkKey(app.selectedWorkType, app.startTime, app.endTime): app
    };
  }

  // ═══════════════════════════════════════════════════════════
  // 액션 메서드
  // ═══════════════════════════════════════════════════════════

  /// 지원하기
  Future<void> _applyForWork(TOModel to, WorkDetailModel work, {DateTime? date}) async {
    // 중복 동시 지원 방지 — 다른 카드의 지원이 처리 중이면 즉시 차단
    if (_isSubmitting) return;
    // async gap(선결조건 화면) 진입 전 즉시 lock — 대기 중 이중 지원 차단
    setState(() => _isSubmitting = true);

    // 지원 선결조건 게이트 (job_posting_screen 경로와 동일하게 유지)
    final user = context.read<UserProvider>().currentUser;
    if (user == null) {
      if (mounted) setState(() => _isSubmitting = false);
      return;
    }
    // job_posting_screen 경로와 같은 축을 본다.
    //   시트를 열 때 미리 출발한 조회를 쓴다(60초 안·성공일 때만).
    final applyTax = await _takeTaxStatus();
    if (!mounted) {
      return;
    }
    if (!meetsApplyPrerequisites(user,
        isFlexType: to.isFlexType, taxStatus: applyTax)) {
      final ok = await ApplyPrerequisitesScreen.show(context, isFlexType: to.isFlexType, taxStatus: applyTax);
      if (ok != true || !mounted) {
        if (mounted) setState(() => _isSubmitting = false);
        return;
      }
    }

    // [R7-APPLICATION-LIFECYCLE.1C] 확정 일정 겹침 — 제출 직전 마지막 확인.
    //
    //   카드 렌더는 `_conflictCache` 를 보고 `불가` 로 바꾼다. 그런데 여러
    //   날짜가 한 번에 보이는 경로(그룹 TO 목록)에서는 그 날짜의 충돌을 아직
    //   읽지 않았을 수 있고, 캐시가 비면 렌더가 `ConflictInfo.ok` 로 떨어진다
    //   — 못 읽은 것이 "겹치지 않는다"가 되어 사용자는 누르고 **서버 오류로**
    //   알게 된다. 그래서 눌린 그 날짜만 여기서 확인한다(이미 읽은 날짜는
    //   추가 호출이 없다).
    if (!_isLongTerm) {
      final targetDate = date ?? widget.mainTO.date;
      final cacheKey = _dateKey(targetDate);
      if (!_conflictCache.containsKey(cacheKey)) {
        await _loadConflictsForDate(targetDate);
        if (!mounted) return;
      }
      final info = _conflictCache[cacheKey]?[work.id];
      if (info != null && info.level == ConflictLevel.blocked) {
        if (mounted) setState(() => _isSubmitting = false);
        ToastHelper.showWarning(
            info.message ?? '확정된 일정과 시간이 겹쳐 지원할 수 없어요');
        return;
      }
    }

    // 🔥 장기공고: 희망 시작일 유효성 검사
    if (_isLongTerm) {
      // 1. 희망 시작일이 선택되지 않은 경우
      if (_desiredStartDate == null) {
        if (mounted) setState(() => _isSubmitting = false);
        ToastHelper.showWarning('희망 시작일을 선택해주세요');
        return;
      }

      // 2. 선택된 날짜가 선택 가능한 날짜인지 확인
      final today = AppClock.now();
      final todayOnly = Kst.startOf(today); // [R6-B J27] 오늘 KST 00:00 시각
      final startDate = to.date;
      final endDate = _calendarLastDay;
      final workDays = to.workDays;
      final selectableStartDate = todayOnly.isAfter(startDate) ? todayOnly : startDate;

      // [R6-B J27] 고른 날(달력 utc 키) 또는 저장된 시작일(시각) → 그 KST 날의 00:00 시각.
      final selectedDayOnly = Kst.startOf(_desiredStartDate!);

      // 과거 날짜인지
      if (selectedDayOnly.isBefore(selectableStartDate)) {
        if (mounted) setState(() => _isSubmitting = false);
        ToastHelper.showWarning('선택한 날짜는 지원할 수 없습니다.\n캘린더에서 희망 시작일을 다시 선택해주세요.');
        return;
      }

      // 종료일 이후인지 (preset 타입이면 미래 제한 없음)
      if (!to.hasPresetPeriod && selectedDayOnly.isAfter(endDate)) {
        if (mounted) setState(() => _isSubmitting = false);
        ToastHelper.showWarning('선택한 날짜가 근무 종료일 이후입니다.');
        return;
      }

      // 근무 요일인지
      if (workDays.isNotEmpty) {
        if (!workDays.contains(FormatHelper.weekday(selectedDayOnly))) {
          if (mounted) setState(() => _isSubmitting = false);
          ToastHelper.showWarning('선택한 날짜는 근무 요일이 아닙니다.');
          return;
        }
      }

      // 충돌 날짜인지 (이 날짜 이후에 확정 근무가 있으면 불가)
      for (final conflictDate in _confirmedDatesInRange) {
        if (!conflictDate.isBefore(selectedDayOnly)) {
          if (mounted) setState(() => _isSubmitting = false);
          ToastHelper.showWarning('선택한 시작일 이후에 확정된 근무가 있습니다.\n다른 날짜를 선택해주세요.');
          return;
        }
      }
    }
    // 기준이 **없으면** 지원 자체를 보내지 않는다.
    //   서버가 거부할 요청을 왕복시키지 않는다. 다만 무결성은 서버 gate 가
    //   가진다 — 여기 차단은 사전 안내일 뿐이다(§17).
    //   읽기 실패(ERROR)와 기준 없음(ABSENT)을 구별해 다른 말을 한다.
    if (!_policyLoaded) {
      setState(() => _isSubmitting = false);
      ToastHelper.showWarning(kAttendancePolicyLoadFailedNote);
      return;
    }
    if (!canApplyWithAttendancePolicy(_policyRules)) {
      setState(() => _isSubmitting = false);
      ToastHelper.showWarning(kAttendancePolicyUnavailableNote);
      return;
    }
    // (H-01-FIX: _isSubmitting은 이미 메서드 진입 시 true로 설정됨)

    // ✅ 지원 확인 팝업
    final confirmed = await ApplyConfirmDialog.show(
      context: context,
      businessName: widget.businessName,
      work: work,
      isLongTerm: _isLongTerm,
      workDate: date ?? to.date,
      desiredStartDate: _isLongTerm ? _desiredStartDate : null,
      endDate: _isLongTerm ? _effectiveEndDate : null,
      workDays: _isLongTerm ? to.workDays : null,
      policyRules: _policyRules,
      policyLoaded: _policyLoaded,
    );

    if (!confirmed || !mounted) {
      if (mounted) setState(() => _isSubmitting = false);
      return;  // 취소 시 종료
    }

    final loadingKey = date != null
        ? '${date.millisecondsSinceEpoch}_${work.id}'
        : work.id;

    setState(() => _loadingWorkIds.add(loadingKey));

    // slotId: 단일 슬롯이면 widget.slotId, 다중 슬롯이면 날짜 맵에서 조회
    final resolvedSlotId = widget.slotId ?? (date == null
        ? null
        : widget.groupSlotIdsByDate?[DateTime.utc(date.year, date.month, date.day)]);

    try {
      final result = await _submit.apply(
        uid: _currentUserId!,
        to: to,
        work: work,
        workDate: date ?? to.date,
        slotId: resolvedSlotId,
        workEndDate: _isLongTerm ? _effectiveEndDate : to.endDate,
        desiredStartDate: _isLongTerm ? _desiredStartDate : null,
        // [R7-PAYROLL-POLICY.4C] 방금 확인 화면에 **보여준 기준**의 토큰이다.
        //   읽지 못했으면 빈 문자열을 보내 서버가 fail-closed 하게 한다 —
        //   확인하지 못한 조건으로 지원을 만들지 않는다.
        expectedAttendancePolicy:
            _policyLoaded ? attendancePolicyFingerprint(_policyRules) : '',
      );
      // [R8-P3A.1] 서비스는 더 이상 Toast 를 띄우지 않는다 — 결과만 돌려준다.
      //   여기서 세 가지를 구분해서 말한다: 됐다 / 안 된 이유가 있다 / 모른다.
      var applied = result;
      if (applied.isUnknown) {
        // 대답을 못 들었을 뿐 기록됐을 수 있다 — canonical 상태를 다시 본다.
        try {
          final mine = await _reads.myApplicationsForTOFresh(to.id);
          if (_firestoreService.hasLandedApplication(mine,
              toId: to.id,
              slotId: resolvedSlotId,
              workType: work.workType)) {
            applied = applied.reconciledAsApplied();
          }
        } catch (e) {
          debugPrint('⚠️ 지원 결과 재확인 실패: $e'); // UNKNOWN 유지
        }
      }
      if (!mounted) return;
      if (!applied.isApplied) {
        // UNKNOWN 은 실패가 아니다 — 확인이 필요하다고 말한다.
        if (applied.isUnknown) {
          ToastHelper.showWarning('${applied.message} 내 지원 목록에서 확인해주세요.');
        } else if (applied.isPolicyUnavailable) {
          // [R7-PAYROLL-POLICY.4D] 기준이 **없다** — 다시 읽어도 해결되지
          //   않는다. 근로자 잘못이 아니고 영구 거부도 아니므로 "준비 중"
          //   으로 말한다. 자동 재지원도, 자동 재조회도 하지 않는다.
          ToastHelper.showWarning(kAttendancePolicyUnavailableNote);
        } else if (applied.isPolicyChanged) {
          // [R7-PAYROLL-POLICY.4C] 기준이 바뀌었다 — 지원은 만들어지지 않았다.
          //   **자동으로 새 기준으로 다시 보내지 않는다.** 최신 기준을 다시
          //   읽어 확인 화면에 보여주고, 근로자가 다시 누르게 한다.
          //   시트를 닫지 않으므로 날짜·업무 선택과 동의 상태는 유지된다.
          _policyChangedDuringSubmit = true;
          await _loadPolicyRules();
          if (!mounted) return;
          ToastHelper.showWarning(kAttendancePolicyChangedNote);
        } else {
          ToastHelper.showError(applied.message);
        }
        return;
      }

      // 상태 새로고침
      await _refreshApplicationStatus(date ?? to.date, work.workType);

      if (!mounted) return;
      _hasChanges = true;
      ToastHelper.showSuccess(applied.outcome == ApplyOutcome.alreadyApplied
          ? '이미 지원한 업무예요'
          : '지원이 완료되었습니다');
      AnalyticsService.logApply(
        toId: to.id,
        businessName: to.businessName,
        workType: work.workType,
        appType: _isLongTerm ? 'long_term' : 'short',
      );
      
      // 🆕 첫 지원 툴팁
      if (mounted) {
        TooltipContents.showFirstApplication(context);
      }
    } catch (e) {
      debugPrint('❌ 지원 실패: $e');
      if (mounted) {
        ToastHelper.showError(
          e is NetworkOfflineException ? e.message : '지원에 실패했습니다',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _loadingWorkIds.remove(loadingKey);
        });
      }
    }
  }

  /// 지원 취소
  Future<void> _cancelApplication(ApplicationModel application) async {
    // 다이얼로그 await 이전 이중 진입 방지 — 연속 탭 시 두 번째 취소 요청 차단
    if (_isSubmitting) return;
    // AUTO_CANCELED 상태면 이미 취소된 것
    if (application.status == AppStatus.autoCanceled) {
      ToastHelper.showInfo('이미 자동취소된 지원입니다 (시간 충돌)');
      return;
    }
    setState(() => _isSubmitting = true);

    final confirmed = await DialogHelper.showCancelConfirm(
      context,
      title: '지원 취소',
      message: '${application.selectedWorkType} 지원을 취소하시겠습니까?',
    );

    if (!confirmed || !mounted) {
      if (mounted) setState(() => _isSubmitting = false);
      return;
    }

    // ✅ 로딩 키 통일 (applyForWork와 동일한 방식)
    final loadingKey = _makeWorkKey(
      application.selectedWorkType,
      application.startTime,
      application.endTime,
    );
    setState(() {
      _loadingWorkIds.add(loadingKey);
    });

    try {
      final success = await _firestoreService.cancelApplication(application.id, _currentUserId!);
      if (!success) return; // 서비스에서 이미 에러 토스트 표시 — finally에서 로딩 해제

      // 상태 새로고침
      await _refreshApplicationStatus(application.workDate, application.selectedWorkType);

      if (!mounted) return;
      _hasChanges = true;
      // 성공 토스트 생략 — cancelApplication 서비스에서 이미 "지원이 취소되었습니다." 표시
    } catch (e) {
      debugPrint('❌ 지원 취소 후 상태 갱신 실패: $e');
      if (mounted) ToastHelper.showError('지원 취소 후 상태 갱신에 실패했습니다');
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _loadingWorkIds.remove(loadingKey);
        });
      }
    }
  }

  /// 확정 취소
  Future<void> _cancelConfirm(
    ApplicationModel application,
    WorkDetailModel work, {
    DateTime? date,
  }) async {
    // 다이얼로그 await 이전 이중 진입 방지
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);
    final result = await ConfirmCancelDialog.show(
      context: context,
      workDate: date ?? application.workDate,
      workType: work.workType,
      timeRange: work.timeRange,
      businessName: widget.businessName,
      currentNoShowCount: _userNoShowCount,
      scheduledStartTime: work.startTime, // [GAP-1] 5분 전 cutoff 계산용
    );

    if (result != ConfirmCancelResult.proceed || !mounted) {
      if (mounted) setState(() => _isSubmitting = false);
      return;
    }

    final loadingKey = date != null
        ? '${date.millisecondsSinceEpoch}_${work.id}'
        : work.id;

    setState(() {
      _loadingWorkIds.add(loadingKey); // _isSubmitting은 이미 true
    });

    try {
      // [GAP-1] 5분 전 cutoff 기준 패널티 예측 (낙관적 UI 업데이트용)
      // 서버가 canonical 판정을 독립적으로 수행하므로 이 값은 UI 미리보기용임
      final workDateForPenalty = date ?? application.workDate;
      // [E1-CUTOFF] 서버(`callableCancelConfirmedApplication`)와 같은 식을
      //   쓴다. 예전에는 `toKstDate()` 가 돌려준 **UTC 자정**에 근무 시각을
      //   더해, 근무 시작이 실제보다 9시간 늦게 잡혔다(기기 시간대 무관).
      //   그 구간에 취소하면 서버는 노쇼로 기록하는데 화면은 "확정이
      //   취소되었습니다"라고만 말했다.
      final hasPenalty = _conflictService.isNoShowEquivalentCancel(
            workDate: workDateForPenalty,
            startTime: work.startTime,
          ) ??
          _conflictService.shouldApplyPenalty(workDateForPenalty);

      bool? serverNoShow;
      final canceled = await _firestoreService.cancelConfirmedApplication(
        application.id,
        applyNoShowPenalty: hasPenalty, // [GAP-2] 서버가 무시하고 직접 판정 후 처리
        onSucceeded: (v) => serverNoShow = v,
      );
      // [12-06 감사9 A9-02] 안내·노쇼 수는 서버 판정으로(예: 기기 시계가 틀리면 추정과 서버가 갈린다). 옛 서버(값 없음)만 추정값.
      final penalized = serverNoShow ?? hasPenalty;

      // 서비스는 실패를 토스트 + false 로 알린다. 예전에는 이 값을 버려, 실패(거절·시간 초과·탈퇴 중)에도
      //   마지막에 '확정이 취소되었습니다' (· 노쇼 1회) 가 실패 토스트를 덮었다 — 확정이 남았는데 취소된 줄 알고 안 나가면
      //   실제 노쇼가 된다. 실패면 성공 안내 · 노쇼 수 증가 없이, 서버의 실제 상태만 다시 읽는다(시간 초과 뒤 실제로는
      //   취소됐을 수도 있다 — 화면은 다시 읽은 상태를 말한다).
      if (!canceled) {
        final d = date ?? application.workDate;
        await Future.wait([
          _refreshApplicationStatus(d, application.selectedWorkType),
          _loadMyConfirmedSchedules(d),
        ]);
        return;
      }

      if (penalized) {
        _userNoShowCount++;
      }
      
      final targetDate = date ?? application.workDate;
      
      // ✅ 전체 상태 새로고침 (지원상태 + 확정스케줄 + 충돌정보)
      //   서로 독립인 세 읽기(각자 실패를 붙잡고 자기 상태만 바꾼다)를 **동시에** — 예전: 차례로 3 왕복.
      await Future.wait([
        _refreshApplicationStatus(targetDate, application.selectedWorkType),
        _loadMyConfirmedSchedules(targetDate),
        _loadConflictsForDate(targetDate),
      ]);
      // 장기공고: 확정 취소 후 기간 내 충돌 날짜 재계산 — **지원 상태 갱신 뒤**에 한다
      //   (`_hasActiveApplication` 이 갱신된 지원 상태를 보고 건너뛸지 정한다 · 동시에 돌리면 옛 상태로 건너뛴다).
      if (_isLongTerm) await _loadConfirmedDatesInRange();

      if (!mounted) return;
      _hasChanges = true;

      if (penalized) {
        ToastHelper.showWarning('확정이 취소되었습니다. 노쇼 1회가 기록되었습니다.');
      } else {
        ToastHelper.showSuccess('확정이 취소되었습니다');
      }
    } catch (e) {
      debugPrint('❌ 확정 취소 실패: $e');
      if (mounted) ToastHelper.showError('확정 취소에 실패했습니다');
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _loadingWorkIds.remove(loadingKey);
        });
      }
    }
  }

  Future<void> _refreshApplicationStatus(DateTime date, String workType) async {
    if (_currentUserId == null) return;

    try {
      TOModel? to;
      // 장기공고는 _loadDateApplications와 동일한 고정 키 사용
      // (_desiredStartDate ≠ mainTO.date인 경우 getter들이 stale 데이터를 보는 불일치 방지)
      final dateKey = _isLongTerm
          ? FormatHelper.toKstDate(widget.mainTO.date)
          : DateTime.utc(date.year, date.month, date.day);

      if (_isGroupTO) {
        to = widget.groupTOsByDate?[dateKey];
      } else {
        to = widget.mainTO;
      }

      if (to == null) return;

      final g = (_refreshStatusGen[dateKey] ?? 0) + 1;
      _refreshStatusGen[dateKey] = g;
      final applications = await _reads.applicationsForTO(
        toId: to.id,
        uid: _currentUserId!,
      );

      if (mounted && _refreshStatusGen[dateKey] == g) {
        setState(() {
          _applicationsByDate[dateKey] = _buildActiveDateCache(applications, dateKey);
          _scopedAppsByDate[_appsDateKey(date)] =
              _scopeApps(applications, dateKey);
        });
      }
      _markSide('apps', date, failed: false);
    } catch (e) { // err-ok: J14 선택 정보(내 지원·확정 일정·겹침)만 '확인 불가 · 다시 시도' 띠 — 공고 본문·지원 버튼 그대로 · 지원 가능 여부는 서버가 다시 판정
      debugPrint('❌ 상태 새로고침 실패: $e');
      _markSide('apps', date, failed: true);
    }
  }
  /// 상세보기 화면 이동
  void _goToJobPosting(TOModel to, List<WorkDetailModel> workDetails) {
    // pop 전에 context를 캡처 — pop 이후 nav.context는 dispose된 subtree를 참조할 수 있음
    final navigatorContext = context;
    Navigator.of(context).pop();
    NavigationHelper.push(
      navigatorContext,
      destination: JobPostingScreen(
        to: to,
        workDetails: workDetails,
        // flex TO 그룹 슬롯 → rangeStart에 슬롯 날짜 복사됨 → slotDate로 전달
        slotDate: to.isFlexType ? to.date : null,
      ),
    );
  }
  // ═══════════════════════════════════════════════════════════
  // ✅ 날짜 선택 시 상황별 알림 다이얼로그
  // ═══════════════════════════════════════════════════════════

  /// 그룹 TO 날짜 선택 시 특이사항 체크 및 알림 표시
  Future<void> _checkAndShowDateAlert(DateTime selectedDay) async {
    final dateKey = DateTime.utc(selectedDay.year, selectedDay.month, selectedDay.day);

    // 이미 알림 표시한 날짜면 스킵
    if (_shownAlertDates.contains(dateKey)) return;

    // 해당 날짜의 TO 정보
    final to = widget.groupTOsByDate?[dateKey];
    final workDetails = widget.groupWorkDetailsByDate?[dateKey] ?? [];
    
    // 1. 예약 대기 체크
    if (to?.isPendingPublish == true) {
      _shownAlertDates.add(dateKey);
      await _showScheduledAlert(selectedDay, to!);
      return;
    }

    final nowDay = AppClock.now();
    final isDatePast = dateKey.isBefore(FormatHelper.toKstDate(nowDay));
    bool isWorkClosed(WorkDetailData d) => d.isClosed || d.isTimeExpired || d.isFull;

    // 2. 전체 마감 체크 (날짜 경과 포함)
    final allClosed = isDatePast ||
        (workDetails.isNotEmpty && workDetails.every(isWorkClosed));
    if (allClosed) {
      _shownAlertDates.add(dateKey);
      await _showClosedAlert(selectedDay);
      return;
    }

    // 3. 확정 근무 있음 체크 (로드 후)
    await _loadMyConfirmedSchedules(selectedDay);
    if (_myConfirmedSchedules.isNotEmpty && !_shownAlertDates.contains(dateKey)) {
      _shownAlertDates.add(dateKey);
      await _showConfirmedScheduleAlert(selectedDay, _myConfirmedSchedules);
      return;
    }

    // 4. 부분 마감 체크
    final hasClosed = workDetails.any(isWorkClosed);
    final hasOpen = workDetails.any((w) => !isWorkClosed(w));
    if (hasClosed && hasOpen) {
      _shownAlertDates.add(dateKey);
      await _showPartialClosedAlert(selectedDay);
      return;
    }
  }

  /// 장기공고 초기 알림 체크
  Future<void> _checkAndShowLongTermAlert() async {
    // 🔥 FIX: 이미 지원한 상태면 충돌 알림 표시 안 함
    final dateKey = Kst.dayOf(widget.mainTO.date); // [R6-B J27] 캐시 키 = toKstDate(mainTO.date)(기기 local 값은 키와 맞지 않았다)
    final apps = _applicationsByDate[dateKey];
    if (apps != null && apps.values.any((app) => app.status == AppStatus.pending || AppStatus.confirmedStatuses.contains(app.status))) {
      debugPrint('🔍 [장기공고] 이미 지원 중 - 충돌 알림 스킵');
      return;  // 이미 지원했으면 알림 표시 안 함
    }
    
    // 1. 확정 근무로 인한 충돌 날짜가 있으면 알림
    if (_confirmedDatesInRange.isNotEmpty) {
      await _showLongTermConflictAlert();
      return;
    }
    
    // 2. 전체 마감 체크
    final workDetails = widget.workDetails;
    bool isWClosed(WorkDetailData d) => d.isClosed || d.isTimeExpired || d.isFull;
    final allClosed = workDetails.isNotEmpty && workDetails.every(isWClosed);
    if (allClosed) {
      await _showClosedAlert(widget.mainTO.date);
      return;
    }

    // 3. 부분 마감 체크
    final hasClosed = workDetails.any(isWClosed);
    final hasOpen = workDetails.any((w) => !isWClosed(w));
    if (hasClosed && hasOpen) {
      await _showPartialClosedAlert(widget.mainTO.date);
      return;
    }
  }

  /// 단일 단기공고 초기 알림 체크
  Future<void> _checkAndShowSingleTOAlert() async {
    final workDate = widget.mainTO.date;
    final workDetails = widget.workDetails;
    final nowDay = AppClock.now();
    final isWorkDatePast = FormatHelper.toKstDate(workDate)
        .isBefore(FormatHelper.toKstDate(nowDay));
    bool isSClosed(WorkDetailData d) => d.isClosed || d.isTimeExpired || d.isFull;

    // 1. 전체 마감 체크 (날짜 경과 포함)
    final allClosed = isWorkDatePast ||
        (workDetails.isNotEmpty && workDetails.every(isSClosed));
    if (allClosed) {
      await _showClosedAlert(workDate);
      return;
    }

    // 2. 확정 근무 있음 체크
    if (_myConfirmedSchedules.isNotEmpty) {
      await _showConfirmedScheduleAlert(workDate, _myConfirmedSchedules);
      return;
    }

    // 3. 부분 마감 체크
    final hasClosed = workDetails.any(isSClosed);
    final hasOpen = workDetails.any((w) => !isSClosed(w));
    if (hasClosed && hasOpen) {
      await _showPartialClosedAlert(workDate);
      return;
    }
  }

  /// 예약 대기 알림
  Future<void> _showScheduledAlert(DateTime date, TOModel to) async {
    final dateStr = FormatHelper.formatDateCompact(date);
    final publishAt = to.publishAt;
    final publishStr = publishAt != null
        ? FormatHelper.formatDateTime(publishAt)
        : '예정된 시간';

    await _showAlertDialog(
      icon: Icons.schedule,
      iconColor: AppColors.textSecondary,
      title: '$dateStr 안내',
      message: '이 날짜의 공고는 아직 오픈되지 않았습니다.',
      detail: '$publishStr에 오픈 예정입니다.',
    );
  }

  /// 전체 마감 알림
  Future<void> _showClosedAlert(DateTime date) async {
    final dateStr = FormatHelper.formatDateCompact(date);

    await _showAlertDialog(
      icon: Icons.lock,
      // 마감은 위험이 아니다 — 빨강 대신 종료 중립(RS-H2·DU245)
      iconColor: AppColors.textSecondary,
      title: '$dateStr 안내',
      message: '이 날짜의 모든 업무가 마감되었습니다.',
      detail: '다른 날짜를 선택해주세요.',
    );
  }

  /// 확정 근무 있음 알림
  Future<void> _showConfirmedScheduleAlert(
    DateTime date, 
    List<ApplicationModel> confirmedSchedules,
  ) async {
    final dateStr = FormatHelper.formatDateCompact(date);
    
    final scheduleInfo = confirmedSchedules.map((app) {
      return '${app.businessName} ${app.startTime}~${app.endTime}';
    }).join('\n');

    await _showAlertDialog(
      icon: Icons.event_busy,
      iconColor: AppColors.warningDark,
      title: '$dateStr 안내',
      message: '이 날짜에 확정된 근무가 있습니다.',
      detail: scheduleInfo,
      subMessage: '시간이 겹치는 업무는 지원할 수 없습니다.',
    );
  }

  /// 부분 마감 알림
  Future<void> _showPartialClosedAlert(DateTime date) async {
    final dateStr = FormatHelper.formatDateCompact(date);

    await _showAlertDialog(
      icon: Icons.info_outline,
      iconColor: AppColors.warningDark,
      title: '$dateStr 안내',
      message: '일부 업무가 마감되었습니다.',
      detail: '지원 가능한 업무를 확인해주세요.',
    );
  }

  /// 장기공고 충돌 날짜 알림
  Future<void> _showLongTermConflictAlert() async {
    final sortedConflicts = _confirmedDatesInRange.toList()..sort();
    final conflictDatesStr = sortedConflicts.take(3).map((d) {
      final app = _conflictInfoByDate[d];
      final timeInfo = app != null ? ' ${app.startTime}~${app.endTime}' : '';
      // [R7-CROSSCUT-TIME.1A] 숫자·요일 한 축.
      return '${FormatHelper.formatDateCompact(d)}$timeInfo';
    }).join('\n');
    
    final extraCount = sortedConflicts.length > 3 ? '\n외 ${sortedConflicts.length - 3}일' : '';

    await _showAlertDialog(
      icon: Icons.event_busy,
      iconColor: AppColors.warningDark,
      title: '장기공고 안내',
      message: '근무 기간 내 확정된 일정이 있습니다.',
      detail: '$conflictDatesStr$extraCount',
      subMessage: '충돌 날짜 이전까지만 지원 가능합니다.\n희망 시작일을 선택해주세요.',
    );
  }

  /// 공통 알림 다이얼로그
  ///
  /// 앱 공용 대화 셸(DialogHelper.showCustom)로 옮겼다.
  ///   이전: 자체 AlertDialog 내용이 스크롤 없는 Column 이라 320·2.0 에서 아래로 60~245px 넘쳤고
  ///   (끝줄이 보이지 않았다), 제목이 의미색 글자(주황 1.98·빨강 3.25), '확인'이 의미색 채움 위 흰 글자(2.16)였다.
  ///   공용 셸은 흰 머리·옅은 아이콘 상자·본문 스크롤·큰 글자 제목 배치를 갖는다.
  ///   [AL3] 본문 셋은 낱말 안에서 끊지 않는다('마감되었습니/다'·'확정/된') — 읽기 이름은 원문.
  ///   [AL4] 행동은 '확인' 하나 — 확인 대화의 주 행동이라 대표색 채움, 공용 확인 버튼과 같은 높이 52.
  Future<void> _showAlertDialog({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String message,
    String? detail,
    String? subMessage,
  }) async {
    if (!mounted) return;
    Text words(String s, TextStyle style) =>
        Text(TextLayout.keepWords(s), style: style, semanticsLabel: s);
    await DialogHelper.showCustom<void>(
      context,
      // 공용 셸의 한 줄 판정(_fitsLine)은 locale 없이 재서 ko_KR 실제 폭보다 좁다 — 320·2.0 에서 '안/내' 로
      //   끊겼다. 제목도 낱말 단위로만 줄을 바꾸게 넘긴다(공용 판정 교정은 별도 후보).
      title: TextLayout.keepWords(title),
      icon: icon,
      iconColor: iconColor,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          words(
            message,
            ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary, fontWeight: FontWeight.w600),
          ),
          if (detail != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(12),
              ),
              child: words(detail, ResponsiveHelper.smallStyle(context, color: AppColors.textPrimary)),
            ),
          ],
          if (subMessage != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            words(subMessage, ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary)),
          ],
        ],
      ),
      actions: [
        Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.brand,
              foregroundColor: AppColors.textOnDark,
              elevation: 0,
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              textStyle: ResponsiveHelper.bodyStyle(ctx, fontWeight: FontWeight.bold),
            ),
            child: const Text('확인'),
          ),
        ),
      ],
    );
  }
}
