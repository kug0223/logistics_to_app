part of 'edit_to_screen.dart';

// 공고 수정 — 업무 변경 사전 확인 · 임금 변경 경고 · 여러 날짜 일괄 저장
extension _EditTOWorkChangeGuard on _AdminEditTOScreenState {
  // ============================================================
  // [POSTING-V2-03G.1] 업무 변경 사전 확인
  // ============================================================

  /// 이 공고의 지원 현황 원본 조회. 캐시 정책은 [EditApplicationRelations]가 정한다.
  ///
  /// 화면을 닫으면 함께 사라진다 — 전역 캐시로 승격하지 않는다.
  Future<List<Map<String, dynamic>>> _fetchApplications() async {
    // callableGetApplicationsByBiz (Admin SDK, businessId+toId)
    // [R8-P7.1] cap 에서 잘린 것을 전부로 오해하지 않도록 페이징 헬퍼 경유.
    // [R7-P1-2.3] 업무 변경의 영향 범위를 세는 조회다. 쓰는 값은 status ·
    //   workDetailId/wdId · slotId · 시간뿐이라 정원 projection 으로 충분하다.
    //   사람 이름·연락처를 받지 않는다.
    return fetchApplicationsByBizPaged({
      'businessId': widget.to.businessId,
      'toId': widget.to.id,
      'purpose': FirestoreService.purposeCapacity,
      'limit': 2000,
    }, timeout: const Duration(seconds: 15));
  }

  /// 서버가 지원서를 업무에 매칭하는 세 가지 방식을 그대로 따른다.
  ///   · 신규: workDetailId == '업무_시작_종료'
  ///   · 레거시: workDetailId == 업무명 (시간대 구분 없음 — 보수적으로 일치로 본다)
  ///   · wdId 직접 매칭
  bool _appMatchesWork(Map<String, dynamic> app, WorkDetailData work) {
    final workDetailId = app['workDetailId'];
    if (workDetailId == work.id) return true;
    if (workDetailId == work.workType) return true;
    final wdId = work.wdId;
    if (wdId != null && app['wdId'] == wdId) return true;
    return false;
  }

  bool _isForSlot(Map<String, dynamic> app, String slotId) =>
      app['slotId'] == slotId;

  /// 슬롯 경로 identity guard가 보는 상태 — 확정까지 포함한다.
  static const _slotIdentityStatuses = [
    AppStatus.pending,
    AppStatus.invited,
    AppStatus.contractPending,
    AppStatus.confirmed,
  ];

  /// 마스터(TO) 경로 identity guard가 보는 상태.
  ///
  /// [POSTING-V2-03J.1] CONFIRMED 추가 — 서버 ACTIVE_STATUSES와 같은 집합이다.
  /// 이전에는 확정자를 blanket이 따로 막았지만, blanket이 좁아지면서
  /// 이 판정이 확정 근무자의 업무·시간 약속을 지키는 자리가 됐다.
  static const _toIdentityStatuses = [
    AppStatus.pending,
    AppStatus.invited,
    AppStatus.contractPending,
    AppStatus.confirmed,
  ];

  /// 정원을 차지한 상태 — requiredCount 하한.
  static const _occupancyStatuses = [
    AppStatus.confirmed,
    AppStatus.contractPending,
  ];

  /// [next]로 바꾸려 할 때 서버가 거부할 이유. 막을 이유가 없으면 null.
  ///
  /// 스냅샷이 없으면(아직 못 읽었거나 실패) null을 돌려준다 — 사전 안내를
  /// 포기하는 것이지 허가가 아니다. 서버가 최종 판정을 그대로 한다.
  String? _workChangeBlockReason(
    List<Map<String, dynamic>> apps,
    List<WorkDetailData> next,
  ) {
    final nextIds = next.map((w) => w.id).toSet();
    final removed =
        _originalWorkDetails.where((w) => !nextIds.contains(w.id)).toList();

    if (widget.isSlotMode) {
      // 슬롯 경로 — 날짜별로 독립이다. 다른 날짜의 지원자는 이 날짜를 묶지 않는다.
      final slotIds = widget.isBatchMode
          ? widget.batchSlots!.map((s) => s.id).toList()
          : [widget.slot!.id];

      for (final work in removed) {
        final blocked = apps.any((app) =>
            _slotIdentityStatuses.contains(app['status']) &&
            slotIds.any((id) => _isForSlot(app, id)) &&
            _appMatchesWork(app, work));
        if (blocked) {
          return '해당 업무 시간대에 활성 지원자가 있어 업무 구성을 변경할 수 없습니다. '
              '해당 지원을 먼저 처리해주세요.';
        }
      }

      // 필요 인원은 "지원자 존재"가 아니라 **확정 인원 미만**일 때만 막힌다.
      for (final work in next) {
        final occupied = apps
            .where((app) =>
                _occupancyStatuses.contains(app['status']) &&
                slotIds.any((id) => _isForSlot(app, id)) &&
                _appMatchesWork(app, work))
            .length;
        if (occupied > 0 && work.requiredCount < occupied) {
          return "'${work.workType}' 업무의 필요 인원(${work.requiredCount})은 "
              '현재 확정 인원($occupied)보다 작게 설정할 수 없습니다.';
        }
      }
      return null;
    }

    // 마스터(TO) 경로.
    //
    // [POSTING-V2-03J.1] 서버가 "확정자가 있으면 근무 조건 전체 금지"에서
    //   필드별 판정으로 바뀌었다. 여기서도 같은 기준을 쓴다 — 서버는 허용하는데
    //   클라이언트가 먼저 막으면 관리자는 이유를 알 수 없다.

    // 사라지거나 identity가 바뀐 업무 — 확정자도 보호 대상이다.
    //
    // [POSTING-V2-03J.3] 업무명이 아니라 **그 업무**에 걸린 지원서만 본다.
    //   removed의 원소는 _originalWorkDetails에서 왔으므로 work.id는
    //   변경 전 compositeId다 — 시간·업무명 변경도 옛 identity로 판정된다.
    //   레거시(workDetailId == 업무명)는 _appMatchesWork가 보수적으로 잡는다.
    for (final work in removed) {
      final blocked = apps.any((app) =>
          _toIdentityStatuses.contains(app['status']) &&
          _appMatchesWork(app, work));
      if (blocked) {
        return "'${work.workType}' 업무에 활성 지원자가 있어 업무 구성을 변경할 수 없습니다. "
            '해당 지원을 먼저 처리해주세요.';
      }
    }

    // 남아 있는 업무의 필드별 판정.
    for (final work in next) {
      final orig = _originalWorkDetails.where((o) => o.id == work.id).firstOrNull;
      if (orig == null) continue; // 새로 추가한 업무 — 기존 약속과 무관하다

      // wdId 교체는 기존 지원서와의 연결을 끊는다 — identity 파괴다.
      //
      // [POSTING-V2-03J.3] 판정 기준은 **교체 전** identity(orig)다. 서버와
      //   마찬가지로 CONTRACT에서는 wdId 자체가 없어 사실상 도달하지 않는다.
      if (orig.wdId != null && work.wdId != orig.wdId) {
        final blocked = apps.any((app) =>
            _toIdentityStatuses.contains(app['status']) &&
            _appMatchesWork(app, orig));
        if (blocked) {
          return "'${work.workType}' 업무에 활성 지원자가 있어 업무 구성을 변경할 수 없습니다. "
              '해당 지원을 먼저 처리해주세요.';
        }
      }

      // 필요 인원은 이미 자리를 차지한 인원 아래로 내릴 수 없다.
      //
      // [POSTING-V2-03J.2] 업무명이 아니라 **그 업무**에 걸린 사람만 센다.
      //   같은 '포장'이어도 09-18과 18-22는 다른 자리다. 서버와 같은 매칭을
      //   쓴다(_appMatchesWork: compositeId · 레거시 업무명 · wdId).
      if (work.requiredCount < orig.requiredCount) {
        final occupied = apps
            .where((app) =>
                _occupancyStatuses.contains(app['status']) &&
                _appMatchesWork(app, work))
            .length;
        if (work.requiredCount < occupied) {
          return "'${work.workType}' 업무의 필요 인원(${work.requiredCount})은 "
              '현재 확정 인원($occupied)보다 작게 설정할 수 없습니다.';
        }
      }
    }
    return null;
  }

  /// 업무를 [next]로 바꾸는 것이 허용되는지 확인하고, 아니면 안내 후 false.
  ///
  /// **form에 반영하기 전에** 호출한다 — 다 고쳐 놓고 돌려받는 것이 원래 문제였다.
  Future<bool> _canApplyWorkChange(List<WorkDetailData> next) async {
    // 안내용 — 세션 캐시를 쓴다. 낡아도 저장에서 서버가 최종 판정한다.
    final apps = await _applicationRelations.advisory();
    if (!mounted) return false;
    if (apps == null) return true; // 사전 확인 불가 — 서버가 최종 판정한다
    final reason = _workChangeBlockReason(apps, next);
    if (reason == null) return true;
    ToastHelper.showError(reason);
    return false;
  }

  /// 저장 payload에 workDetails를 실을지 결정한다.
  ///
  /// 서버의 확정자 guard는 **값이 바뀌었는지가 아니라 키가 실렸는지**를 본다.
  /// 그래서 제목만 고쳐도 workDetails를 늘 함께 보내면, 서버가 허용하는
  /// 수정까지 '근무 조건 수정'으로 거부됐다.
  bool _hasWorkDetailsChanged() {
    final before = WorkDetailData.listToCFPayload(_originalWorkDetails);
    final after = WorkDetailData.listToCFPayload(_workDetails);
    if (before.length != after.length) return true;
    for (var i = 0; i < before.length; i++) {
      final a = before[i];
      final b = after[i];
      if (a.length != b.length) return true;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key) || b[entry.key] != entry.value) return true;
      }
    }
    return false;
  }

  // [WAGE-GUARD] TO workDetails 변경 전 미확정 근무자 경고 다이얼로그
  // wageType·breakMinutes·야간설정은 저장 시점 TO값 재참조 — 확정 전 근무자 급여에 영향
  /// [POSTING-V2-03I.3] 급여 산정에 실제로 쓰이는 조건이 바뀌었는가.
  ///
  /// 이전에는 `requiredCount`와 업무 개수 변화까지 이 판정에 들어 있었다.
  /// 필요 인원은 급여 계산식 어디에도 쓰이지 않는데, 인원만 고쳐도 임금 경고가
  /// 떴다. 업무 추가·삭제도 마찬가지다 — 그쪽은 03G.1 preflight의 책임이고,
  /// 남은 업무의 임금 조건이 그대로면 경고할 것이 없다.
  ///
  /// `startTime`/`endTime`도 뺀다. 시간 변경은 업무 identity 변경이라
  /// 활성 지원자가 있으면 03G.1 preflight가 form 반영 전에 막고, 지원자가
  /// 없으면 이 경고 자체가 뜨지 않는다 — 실질적으로 도달할 수 없는 중복이었다.
  bool _hasWageFieldsChanged() {
    // 업무 개수가 다르면 같은 업무끼리 비교할 수 없다. 남아 있는 업무 중
    // identity가 같은 것만 짝지어 임금 조건 변화를 본다.
    for (final cur in _workDetails) {
      final orig =
          _originalWorkDetails.where((o) => o.id == cur.id).firstOrNull;
      if (orig == null) continue; // 새로 추가된 업무 — 기존 약속과 무관
      if (cur.wage != orig.wage ||
          cur.wageType != orig.wageType ||
          cur.breakMinutes != orig.breakMinutes ||
          cur.nightAllowanceApplied != orig.nightAllowanceApplied ||
          cur.nightIncluded != orig.nightIncluded ||
          cur.baseHourlyWage != orig.baseHourlyWage ||
          cur.taxDeductionType != orig.taxDeductionType) {
        return true;
      }
    }
    return false;
  }

  /// [POSTING-V2-03I.4] 레거시 지원서가 스냅샷하지 못한 조건이 바뀐 업무.
  ///
  /// 금액·급여유형은 레거시 지원서도 지원 시점 값을 갖고 있으므로 여기 없다 —
  /// 그 둘은 활성 레거시가 있어도 바꿀 수 있다.
  ///
  /// [POSTING-V2-03K.1] "바뀌었는가"(bool)에서 "어느 업무가 바뀌었는가"로
  /// 바꿨다. 서버는 03K에서 그 업무에 걸린 레거시만 보는데, 클라이언트가
  /// 공고 전체를 하나로 보면 관계 없는 업무 수정까지 먼저 막는다.
  ///
  /// 매칭 기준은 **변경 전** 업무다 — 서버가 슬롯에 저장된 old WD에서
  /// wdId를 가져오는 것과 같은 이유다.
  List<WorkDetailData> _legacyProtectedChangedWorks() {
    final changed = <WorkDetailData>[];
    for (final cur in _workDetails) {
      final orig =
          _originalWorkDetails.where((o) => o.id == cur.id).firstOrNull;
      if (orig == null) continue;
      if (cur.breakMinutes != orig.breakMinutes ||
          cur.nightAllowanceApplied != orig.nightAllowanceApplied ||
          cur.nightIncluded != orig.nightIncluded ||
          cur.baseHourlyWage != orig.baseHourlyWage ||
          cur.taxDeductionType != orig.taxDeductionType) {
        changed.add(orig);
      }
    }
    return changed;
  }

  /// [POSTING-V2-03K.1] 이 지원서가 [work]의 급여 조건에 묶여 있는가.
  ///
  /// 서버 03K와 같은 의미다. 식별 키(workDetailId·wdId)가 하나라도 있으면
  /// 기존 [_appMatchesWork]가 그대로 판정한다. 둘 다 없으면 어느 업무인지
  /// 복원할 근거가 없으므로 보수적으로 걸린 것으로 본다 —
  /// 슬롯 경로는 슬롯 범위 전체, 마스터 경로는 서버 쿼리가 업무명으로
  /// 좁혀지므로 업무명 범위까지다.
  bool _appBoundToWork(Map<String, dynamic> app, WorkDetailData work) {
    final hasKey = app['workDetailId'] is String || app['wdId'] is String;
    if (!hasKey) {
      return widget.isSlotMode || app['selectedWorkType'] == work.workType;
    }
    return _appMatchesWork(app, work);
  }

  Future<bool> _showWageGuardWarning() async {
    // **매번 다시 읽는다.** 안내용 세션 캐시를 쓰지 않는다.
    //   FLEX 슬롯 임금에는 서버 가드가 없어 이 경고가 마지막 방어선인데,
    //   업무를 고치던 몇 분 전 스냅샷으로 '확정자 없음'이라 판단하면
    //   그 사이 확정된 근무자의 급여 조건이 경고 없이 바뀐다.
    //   읽기 한 번을 아끼는 것보다 확정 관계의 최신성이 우선이다.
    final appsRaw = await _applicationRelations.fresh();
    if (!mounted) return false;
    if (appsRaw == null) {
      // [4H.0B-WAGE-01] FAIL CLOSE — 조회 실패 시 저장 차단 (SINGLE/BATCH 서버 가드 없으므로)
      //   실패를 기억하지 않으므로 다시 저장을 누르면 다시 조회한다.
      debugPrint('⚠️ WAGE-GUARD 쿼리 실패 (저장 차단)');
      ToastHelper.showError('지원자 상태를 확인하지 못했습니다. 잠시 후 다시 시도해주세요.');
      return false;
    }
    // [POSTING-V2-03I.1] 경고 대상은 '확정자'가 아니라 **이미 임금을 약속받은 사람 전체**다.
    //   지원·초대 시점에 서버가 application.wage로 스냅샷을 남기므로,
    //   PENDING·INVITED도 이번 변경의 영향을 받지 않는다. 같은 안내가 필요하다.
    //   같은 fresh 응답을 그대로 쓴다 — 추가 조회 없음.
    const cohortStatuses = [
      AppStatus.pending,
      AppStatus.invited,
      AppStatus.contractPending,
      AppStatus.confirmed,
    ];
    const confirmedStatuses = [AppStatus.confirmed, AppStatus.contractPending];
    final hasCohort = appsRaw.any((m) => cohortStatuses.contains(m['status']));
    if (!hasCohort) return true; // 약속된 사람이 없다 — 경고할 것이 없다
    final hasConfirmed =
        appsRaw.any((m) => confirmedStatuses.contains(m['status']));

    // [POSTING-V2-03I.4] 스냅샷 이전 지원서는 일부 조건을 지원 시점 값으로
    //   갖고 있지 않다. 그 조건을 바꾸면 서버가 거부하므로, "기존 지원자의
    //   조건은 유지됩니다"라고 안내한 뒤 저장을 시도하게 두면 모순이다.
    //   같은 응답에서 판별한다 — 추가 조회 없음.
    //
    // [POSTING-V2-03K.1] **바뀐 업무에 실제로 걸린** 레거시만 본다.
    //   이전에는 공고 어딘가에 레거시가 있고 어딘가의 조건이 바뀌었으면
    //   막았다. 서버(03K)는 그 업무의 관계만 보므로, 관계 없는 다른 업무의
    //   조건 변경을 클라이언트가 먼저 막는 일이 생겼다.
    final legacyChangedWorks = _legacyProtectedChangedWorks();
    if (legacyChangedWorks.isNotEmpty) {
      // 슬롯 경로는 그 날짜의 지원서만 본다 — 서버도 slotId로 좁힌다.
      final slotIds = widget.isSlotMode
          ? (widget.isBatchMode
              ? widget.batchSlots!.map((s) => s.id).toList()
              : [widget.slot!.id])
          : const <String>[];
      final activeLegacy = appsRaw
          .where((m) =>
              cohortStatuses.contains(m['status']) &&
              m['nightAllowanceApplied'] == null &&
              (!widget.isSlotMode ||
                  slotIds.any((id) => _isForSlot(m, id))))
          .toList();
      final blocked = legacyChangedWorks
          .any((w) => activeLegacy.any((m) => _appBoundToWork(m, w)));
      if (blocked) {
        ToastHelper.showError(
          '이 공고에는 이전 버전의 지원 기록이 있어 일부 급여 산정 조건을 변경할 수 없습니다. '
          '해당 지원 관계가 종료된 후 변경해 주세요.',
        );
        return false;
      }
    }

    if (!mounted) return false;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StyledDialog(
        title: '임금 및 급여 산정 조건 변경',
        subtitle: hasConfirmed ? '이 공고에 확정된 근무자가 있습니다' : '이 공고에 기존 지원자가 있습니다',
        icon: Icons.warning_amber_rounded,
        headerColor: AppColors.warning,
        content: Text(
          // [POSTING-V2-03I.3] 금액뿐 아니라 휴게시간·야간·연장 단가·공제까지
          //   지원 시점 조건이 지원서에 저장되므로, 변경은 이후 지원자에게만 적용된다.
          '임금이나 급여 산정 조건을 변경해도 기존 지원자의 지원 당시 조건은 유지됩니다. '
          '변경된 조건은 이후 새로 지원하는 사람부터 적용됩니다.'
          '${hasConfirmed ? '\n이미 확정된 근무자의 약속된 임금과 지급 기준도 변경되지 않습니다.' : ''}'
          '\n\n계속 저장하시겠습니까?',
          style: ResponsiveHelper.bodyStyle(ctx, color: AppColors.grey700),
        ),
        actions: [
          StyledDialogButton.cancel(
            onPressed: () => Navigator.pop(ctx, false),
          ),
          StyledDialogButton.primary(
            text: '계속 저장',
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<void> _saveBatchSlotChanges() async {
    try {
      final slots = widget.batchSlots!;

      // [4H.0B-BATCH-01] 배치 저장 전 명시적 확인 — 기존 업무 구성이 교체됨을 고지
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StyledDialog(
          title: '${slots.length}개 날짜 일괄 적용',
          icon: Icons.edit_calendar_outlined,
          headerColor: AppColors.brand,
          content: Text(
            '선택한 ${slots.length}개 날짜의 기존 업무 설정이 현재 설정으로 교체됩니다.\n\n'
            '날짜별로 다르게 설정된 업무·시간·급여도 동일하게 변경됩니다.',
            style: ResponsiveHelper.bodyStyle(ctx, color: AppColors.grey700),
          ),
          actions: [
            StyledDialogButton.cancel(
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            StyledDialogButton.primary(
              text: '일괄 적용',
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;

      // 공개 설정을 명시적으로 변경했을 때만 draft TO 자동 전환 (이중 호출 방지를 위해 결과 캐싱)
      if (_slotPublishChanged && widget.to.publishMode == 'draft') {
        final visibleFroms = slots.map((s) => _calcSlotVisibleFrom(s.date).$1).toList();
        final anyImmediate = visibleFroms.any((vf) => vf == null);
        final earliestVisibleFrom = visibleFroms
            .whereType<DateTime>()
            .fold<DateTime?>(null, (e, vf) => e == null || vf.isBefore(e) ? vf : e);
        if (!await _applyTODraftTransition(anyImmediate ? null : earliestVisibleFrom)) return;
      }

      // [4H.0C-BATCH-GUARD] WriteBatch → callableUpdateSlotWorkDetails (서버 identity guard)
      // 서버에서 isClosed / duplicate ID / ACTIVE 지원자 검증 후 원자적으로 저장.
      final batchPayload = <Map<String, dynamic>>[];
      for (final slot in slots) {
        final updatedWorkDetails = _workDetails.map((work) {
          final parts = work.startTime.split(':');
          if (parts.length != 2) return work;
          // startTime은 항상 KST — DateTime.utc()로 생성 후 KST→UTC(-9h) 변환
          // [D296-DL-01] 근무일은 KST 달력일로 정한다 — slot.date 는 KST 자정 instant 를 기기 시간대로 읽은 값이라
          //   UTC·미국 기기에서 .day 가 하루 앞선다(마감이 하루 일찍). FormatHelper.toKstDate 는 기기 시간대와 무관하다.
          final kstDay = FormatHelper.toKstDate(slot.date);
          final deadline = Kst.midnightOf(kstDay.year, kstDay.month, kstDay.day)
              .add(Duration(hours: int.tryParse(parts[0]) ?? 0, minutes: int.tryParse(parts[1]) ?? 0))
              .subtract(Duration(hours: _hoursBeforeStart));
          return work.copyWith(applicationDeadline: deadline);
        }).toList();

        DateTime? slotDeadline;
        if (updatedWorkDetails.isNotEmpty) {
          slotDeadline = updatedWorkDetails
              .where((d) => d.applicationDeadline != null)
              .map((d) => d.applicationDeadline!)
              .fold<DateTime?>(null, (earliest, dt) =>
                  earliest == null || dt.isBefore(earliest) ? dt : earliest);
        }
        final (visibleFrom, clearVisibleFrom) = _calcSlotVisibleFrom(slot.date);

        batchPayload.add({
          'slotId': slot.id,
          // 편집 폼은 **첫 날짜**의 업무 사본에서 시작한다. 예전에는 그 사본의
          //   마감·긴급 모집 상태까지 모든 날짜에 그대로 보내, 첫 날짜에서 마감한 업무가 다른 날짜에서도 마감되고
          //   다른 날짜에서만 마감·긴급이던 업무는 그 상태가 지워졌다(서버는 받은 배열을 그대로 쓴다).
          //   이제 날짜마다 **그 날짜 슬롯의 현재 업무**와 짝지어(같은 업무·시작·끝) 상태 필드만 그 날짜 것으로 둔다.
          'workDetails': WorkDetailData.listToCFPayload(
              WorkDetailData.withStatusFrom(updatedWorkDetails, slot.workDetails)),
          'applicationDeadlineMs': slotDeadline?.millisecondsSinceEpoch,
          'visibleFromMs': visibleFrom?.millisecondsSinceEpoch,
          'clearVisibleFrom': clearVisibleFrom,
          'expectedEditRevision': slot.editRevision, // [STALE-EDIT]
        });
      }

      await AlfitApi.instance.posting.updateSlotWorkDetails({
        'toId': widget.to.id,
        'batchUpdates': batchPayload,
      });

      _firestoreService.clearCache(toId: widget.to.id);
      if (!mounted) return;
      ToastHelper.showSuccess('${slots.length}개 날짜가 수정되었습니다');
      NavigationHelper.popWithChange(context);
    } catch (e) {
      debugPrint('❌ 일괄 슬롯 수정 실패: $e');
      if (mounted) {
        if (_isStaleEditConflict(e)) {
          setState(() => _isSaving = false);
          await _showStaleEditDialog();
          return;
        }
        ToastHelper.showError(_cfErrorMessage(e) ?? '수정에 실패했습니다');
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }
}
