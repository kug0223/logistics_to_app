part of 'user_to_card.dart';

// 공고 카드 — 상세 이동 · 지원 대화상자 열기
extension _UserTOCardNavigation on _UserTOCardState {
  // ── Navigation ────────────────────────────────────────

  Future<void> _goToDetail() async {
    // flex TO는 슬롯 데이터 기반이지만 상세 화면은 마스터 workDetails 사용
    var details = _workDetails;
    if (details.isEmpty && !widget.to.isFlexType) {
      // [impl_21 · 2026-11-26] 같은 카드의 지원 경로(`_openApplyDialogLocked`)와 같은 꼴로 맞춘다.
      //   예전에는 try 없이 `await _fetch()` 를 불러 조회가 던지면 `_isApplyLoading` 이 true 로 남아
      //   '지원하기' 자리가 끝없는 진행 표시가 됐고(오류도 처리되지 않음), 성공해도 반환값 대신
      //   부모가 다시 그려 주기 전의 `widget.workDetails`(빈 목록)를 다시 읽어 상세로 가지 못했다.
      setState(() => _isApplyLoading = true);
      try {
        details = await _fetch();
      } catch (e) {
        debugPrint('❌ [UserTOCard] 상세 이동 전 근무 정보 조회 실패: $e');
        if (mounted) ToastHelper.showError('근무 정보를 불러오는데 실패했습니다.');
        return;
      } finally {
        if (mounted) setState(() => _isApplyLoading = false);
      }
      if (!mounted) return;
      if (details.isEmpty) return;
    } else if (details.isEmpty && widget.to.isFlexType) {
      // flex TO: 마스터 TO workDetails (슬롯 없어도 이동 가능)
      details = widget.to.workDetails;
    }
    if (!mounted) return;
    final result = await NavigationHelper.push<bool>(
      context,
      destination: JobPostingScreen(
          to: widget.to, workDetails: details, slotDate: widget.selectedDate),
    );
    if (result == true && mounted) widget.onApplySuccess();
  }

  /// 하단 "지원하기" 버튼 — flex TO면 전체 슬롯 다이얼로그, contract TO면 단일 다이얼로그
  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_openApplyDialogLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _openApplyDialog() =>
      ActionGuard.runVoid(ActionGuard.ownerKey('userToCard.openApply', this), () => _openApplyDialogLocked());

  Future<void> _openApplyDialogLocked() async {
    if (_isApplyLoading) return; // 연타 방지
    if (widget.to.isFlexType) {
      await _openApplyDialogAllSlots();
      return;
    }
    // contract / single-date TO
    final List<WorkDetailModel> workDetails;
    if (_workDetails.isEmpty) {
      setState(() => _isApplyLoading = true);
      try {
        workDetails = await _fetch();
      } catch (e) {
        if (mounted) {
          setState(() => _isApplyLoading = false);
          ToastHelper.showError('근무 정보를 불러오는데 실패했습니다.');
        }
        return;
      } finally {
        // mounted 체크 없이 조기 리턴하면 _isApplyLoading이 true로 고착됨 — finally로 항상 리셋
        if (mounted) setState(() => _isApplyLoading = false);
      }
      if (!mounted) return;
      if (workDetails.isEmpty) return;
    } else {
      workDetails = _workDetails;
    }
    if (!mounted) return;

    final result = await ApplyWorkDialog.show(
      context: context,
      to: widget.to,
      workDetails: workDetails,
      businessName: widget.to.businessName,
      myApplications: widget.myApplications,
    );
    // result == null: 스와이프 닫기 → 변경 여부 불명이므로 안전하게 갱신
    // result.hasChanges == false: 닫기 버튼으로 닫고 변경 없음 → 갱신 생략
    if (result?.hasChanges != false && mounted) {
      widget.onApplySuccess();
    }
  }

  /// flex TO: 모든 오픈 슬롯을 GroupTO 형식으로 다이얼로그 오픈
  Future<void> _openApplyDialogAllSlots() async {
    // 슬롯 미로드 시 먼저 fetch — 반환값을 직접 사용(widget rebuild 대기 불필요)
    final List<SlotModel> slots;
    if (widget.slots == null) {
      setState(() => _isApplyLoading = true);
      try {
        slots = await _fetchSlots();
      } catch (e) {
        if (mounted) {
          setState(() => _isApplyLoading = false);
          ToastHelper.showError('슬롯 정보를 불러오는데 실패했습니다.');
        }
        return;
      } finally {
        if (mounted) setState(() => _isApplyLoading = false);
      }
      if (!mounted) return;
    } else {
      slots = widget.slots!;
    }
    if (slots.isEmpty) return;

    final now = AppClock.now();
    final groupTOsByDate = <DateTime, TOModel>{};
    final groupWorkDetailsByDate = <DateTime, List<WorkDetailData>>{};
    final groupSlotIdsByDate = <DateTime, String>{};

    for (final slot in slots) {
      if (slot.isEffectivelyClosed) continue;
      if (slot.visibleFrom != null && slot.visibleFrom!.isAfter(now)) continue;
      // 모든 업무의 지원 마감이 경과한 슬롯 제외
      if (slot.workDetails.isNotEmpty &&
          slot.workDetails.every((wd) => wd.isTimeExpired)) { continue; }
      final dateKey = FormatHelper.toKstDate(slot.date);
      groupTOsByDate[dateKey] = widget.to.copyWith(rangeStart: slot.date);
      // [8.1E.4] runtimeFull: workDetail 단위 정원 충족 여부 주입
      // (wdId 우선 → legacy fallback, 동일 workType 다른 시간대는 독립 판정)
      groupWorkDetailsByDate[dateKey] = slot.workDetails.map((wd) =>
          slot.isWorkDetailFull(wd)
              ? wd.copyWith(runtimeFull: true)
              : wd).toList();
      groupSlotIdsByDate[dateKey] = slot.id;
    }

    if (!mounted) return;
    if (groupTOsByDate.isEmpty) {
      ToastHelper.showInfo('지원 가능한 날짜가 모두 마감되었습니다.');
      return;
    }

    final result = await ApplyWorkDialog.show(
      context: context,
      to: widget.to,
      workDetails: widget.to.workDetails,
      groupTOsByDate: groupTOsByDate,
      groupWorkDetailsByDate: groupWorkDetailsByDate,
      groupSlotIdsByDate: groupSlotIdsByDate,
      businessName: widget.to.businessName,
      myApplications: widget.myApplications,
    );
    if (result?.hasChanges != false && mounted) {
      widget.onApplySuccess();
    }
  }

  /// 슬롯 행 탭 → 해당 날짜 공고 상세 화면
  Future<void> _goToDetailForSlot(SlotModel slot) async {
    final slotTO = widget.to.copyWith(rangeStart: slot.date);
    final required = slot.workDetails.fold(0, (sum, wd) => sum + wd.requiredCount);
    final result = await NavigationHelper.push<bool>(
      context,
      destination: JobPostingScreen(
        to: slotTO,
        workDetails: slot.workDetails,
        slotDate: slot.date,
        slotTotalRequired: required,
        slotConfirmedCount: slot.confirmedCount,
        slotPendingCount: slot.pendingCount,
      ),
    );
    // 공고 상세에서 지원한 경우 부모 화면 지원 목록 갱신
    if (result == true && mounted) widget.onApplySuccess();
  }

  /// 슬롯 행의 "지원하기" → 해당 날짜 단일 슬롯 다이얼로그
  Future<void> _openApplyDialogForSlot(SlotModel slot) async {
    if (_isApplyLoading || !mounted) return;
    final slotTO = widget.to.copyWith(rangeStart: slot.date);
    // [8.1E.4] 동일 workType 다른 시간대도 독립 판정
    final annotatedDetails = slot.workDetails.map((wd) =>
        slot.isWorkDetailFull(wd)
            ? wd.copyWith(runtimeFull: true)
            : wd).toList();
    final result = await ApplyWorkDialog.show(
      context: context,
      to: slotTO,
      workDetails: annotatedDetails,
      slotId: slot.id,
      businessName: widget.to.businessName,
      myApplications: widget.myApplications,
    );
    // result == null: 스와이프 닫기 → 변경 여부 불명이므로 안전하게 갱신 (1127 조건과 통일)
    if (result?.hasChanges != false && mounted) {
      widget.onApplySuccess();
    }
  }
}
