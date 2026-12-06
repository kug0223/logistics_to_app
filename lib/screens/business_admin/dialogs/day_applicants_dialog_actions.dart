part of 'day_applicants_dialog.dart';

// 당일 명단 대화상자 — 계약 일괄 작성·확정 취소·좌석 반납·확정/거절·일괄 확정·도우미(행동). day_applicants_dialog.dart 에서 나눔(동작 동일).
extension _DayApplicantsActions on _DayApplicantsDialogState {
  Future<void> _batchCreateContracts(_GroupData g) async {
    // BATCH-CONTRACT-01: 계약서 일괄작성 권한 확인
    final up = Provider.of<UserProvider>(context, listen: false);
    if (!_canForSelectedBiz(Perm.manageContract)) {
      ToastHelper.showWarning('계약서 관리 권한이 없습니다.');
      return;
    }
    if (_contractBatchGroupKey != null) return;
    if (!_businessesReadyOrHint()) return;
    final bizId = _selectedBusinessId ?? '';
    if (bizId.isEmpty || _businesses.isEmpty) {
      ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
      return;
    }
    // [특이사항] orElse 폴백 제거 — 잘못된 bizId 시 첫 번째 사업장 명의로 계약서가 생성되는 것을 방지.
    final bizIdx = _businesses.indexWhere((b) => b.id == bizId);
    if (bizIdx < 0) return;
    final business = _businesses[bizIdx];

    // 계약서 미작성 또는 무효 확정자 수집
    final toProcess = g.confirmedApps.where((app) {
    // [REISSUE-RECOVERY] 발송 대상 판정은 한 곳(_needsContractIssue)만 쓴다.
      return _needsContractIssue(app);
    }).toList();
    if (toProcess.isEmpty) return;

    setState(() => _contractBatchGroupKey = g.groupKey);
    try {
      List<ContractArticle>? articles;
      String? templateId; // [DEFECT1-TEMPLATE]
      const String? sealBase64 = null;
      const String sealType = 'stamp';
      WorkDetailData? workDetail;

      // 1. 템플릿 선택
      final templatePick =
          await ContractTemplateSelectorDialog.pick(context, businessId: bizId);
      articles = templatePick?.articles;
      templateId = templatePick?.templateId;
      if (articles == null || !mounted) return;

      // 2. 인감 확인 — SubAdmin은 사업주(ownerId) 문서에서 날인 조회
      // [P4.4C-SIGNER-01] 계약의 날인은 **이 사업장의 사업주(owner)** 것이다.
      //   누가 버튼을 눌렀는지가 아니라 근로계약의 사용자(고용주) identity 가
      //   정한다. 예전에는 SubAdmin 일 때만 owner 를 썼고, 그 밖에는 호출자의
      //   날인을 썼다 — owner 가 아닌 co-admin 이 발송하면 그 사람 개인 날인이
      //   고용주 날인 자리에 찍힌다.
      // [CONTRACT-DISPATCH-B1] 앱은 owner 문서를 읽을 수 없다(목록에 ownerId 없음·users 는 본인만).
      //   서버에 있는지만 묻고, 날인은 서명 writer 가 서버에서 찍는다. 모름은 미등록이 아니다.
      final sealReady = await BusinessPostingReadiness.employerSealReady(business.id);
      if (!mounted) return;
      if (sealReady == null) {
        ToastHelper.showError('사업주 날인 상태를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.');
        return;
      }
      if (!sealReady) {
        if (!mounted) return;
        final goSettings = await DialogHelper.showConfirm(
          context,
          title: '사업주 날인 미등록',
          message: up.isSubAdmin
              ? '일괄 계약 발송에는 사업주 날인이 필요합니다.\n사업주에게 날인 등록을 요청해주세요.'
              : '일괄 계약 발송에는 사업주 날인이 필요합니다.\n설정 > 사업주 날인에서 도장 또는 서명을 먼저 등록해주세요.',
          confirmText: up.isSubAdmin ? '확인' : '설정으로 이동',
          cancelText: '취소',
        );
        if (!mounted) return;
        if (goSettings && !up.isSubAdmin) {
          Navigator.of(context, rootNavigator: true)
              .push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
        }
        return;
      }

      // 3. TO에서 WorkDetailData 조회
      if (g.toId != null) {
        final to = await _reads.to(g.toId!);
        if (to != null && to.workDetails.isNotEmpty) {
          workDetail = to.workDetails
              .where((w) =>
                  w.workType == g.workType &&
                  w.startTime == g.startTime &&
                  w.endTime == g.endTime)
              .firstOrNull;
        }
      }
      if (!mounted) return;

      if (workDetail == null) {
        ToastHelper.showError('근무 정보를 찾을 수 없습니다. 공고를 확인해 주세요.');
        return;
      }

      // 4. 첫 번째 대상으로 미리보기 생성
      final firstApp = toProcess.first;
      final firstUser = _userMap[firstApp.uid];
      if (firstUser == null) {
        ToastHelper.showError('지원자 정보를 불러올 수 없습니다');
        return;
      }

      late EmploymentContractModel previewContract;
      try {
        previewContract = await ContractService().buildPreviewContract(
          application: firstApp,
          business: business,
          worker: firstUser,
          workDetail: workDetail,
          articles: articles,
        );
      } catch (e) {
        if (mounted) ToastHelper.showError('계약서 미리보기 생성에 실패했습니다');
        return;
      }
      if (!mounted) return;

      // 5. 미리보기 다이얼로그
      final confirmed = await _showBatchContractPreview(
        contract: previewContract,
        sealBase64: sealBase64,
        sealType: sealType,
        count: toProcess.length,
      );
      if (confirmed != true || !mounted) return;

      // 6. 일괄 계약서 생성 + 날인(서버가 owner 날인을 찍는다)
      final finalWorkDetail = workDetail;

      // 'sent'  = 이번에 발송됨
      // 'already' = 서버가 이미 발송된 근무라고 답함 — 다시 시도할 일이 아니다
      // 'failed'  = 실제 실패
      Future<String> processOne(ApplicationModel app) async {
        final user = _userMap[app.uid];
        if (user == null) return 'failed';
        try {
          final contract = await ContractService().findOrCreateContract(
            application: app,
            business: business,
            worker: user,
            workDetail: finalWorkDetail,
            articles: articles!,
            templateId: templateId,
          );
          await ContractService().saveEmployerSignature(contract: contract);
          return 'sent';
        } on FirebaseFunctionsException catch (e) {
          if (e.code == ApiCode.alreadyExists) {
            debugPrint('ℹ️ [${app.id}] 이미 발송된 근무 — 중복 발송 차단됨');
            return 'already';
          }
          debugPrint('❌ [${app.id}] 계약서 발송 실패: $e');
          return 'failed';
        } catch (e) {
          debugPrint('❌ [${app.id}] 계약서 발송 실패: $e');
          return 'failed';
        }
      }

      const batchSize = 5;
      int successCount = 0;
      int alreadyCount = 0;
      final List<ApplicationModel> successApps = [];
      for (var i = 0; i < toProcess.length; i += batchSize) {
        final batch =
            toProcess.sublist(i, min(i + batchSize, toProcess.length));
        final results = await Future.wait(batch.map(processOne));
        if (!mounted) return;
        for (var j = 0; j < batch.length; j++) {
          if (results[j] == 'sent') {
            successCount++;
            successApps.add(batch[j]);
          } else if (results[j] == 'already') {
            alreadyCount++;
            // [BULK-DISPATCH] 목록이 낡아 다시 누른 경우다. 다만 그 계약이
            //   지금 **어느 상태인지는 모른다** — 근로자가 이미 서명했을 수도
            //   있다. `pending_worker` 로 적으면 완료된 계약을 서명대기로
            //   보여 준다. 추측하지 않고 아래에서 서버를 다시 읽는다.
          }
        }
      }

      if (!mounted) return;
      final failedCount = toProcess.length - successCount - alreadyCount;
      if (failedCount > 0) {
        ToastHelper.showWarning(
            '$successCount/${toProcess.length}명 계약서 발송 완료. 실패한 $failedCount건은 다시 시도해주세요.');
      } else if (alreadyCount > 0) {
        ToastHelper.showSuccess(successCount > 0
            ? '$successCount명에게 계약서가 발송되었습니다 ($alreadyCount건은 이미 발송된 근무)'
            : '$alreadyCount건은 이미 계약서가 발송된 근무예요');
      } else {
        ToastHelper.showSuccess('${toProcess.length}명에게 계약서가 발송되었습니다');
      }
      if (successCount > 0) {
        _hasChanges = true;
        setState(() {
          for (final app in successApps) {
            _contractStatusMap = _contractStatusMap.withStatus(app.id, 'pending_worker');
          }
        });
      }
      if (alreadyCount > 0) {
        _hasChanges = true;
        await _load();
      }
    } catch (e) {
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '처리 중 오류가 발생했습니다'));
      debugPrint('❌ 계약서 일괄 발송 실패: $e');
    } finally {
      if (mounted) setState(() => _contractBatchGroupKey = null);
    }
  }

  Future<bool?> _showBatchContractPreview({
    required EmploymentContractModel contract,
    required String? sealBase64,
    String sealType = 'stamp',
    required int count,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false, // CSN-06: 미리보기 중 실수 닫힘 방지 (취소 버튼으로만 닫기)
      builder: (ctx) => Dialog(
        insetPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 32),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
              decoration: BoxDecoration(
                color: Theme.of(ctx).primaryColor,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(16)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.description_outlined,
                      color: AppColors.textOnDark, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '근로계약서 미리보기',
                      style: ResponsiveHelper.subtitleStyle(ctx).copyWith(
                          color: AppColors.textOnDark, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    icon: const Icon(Icons.close,
                        color: AppColors.textOnDark, size: 20),
                  ),
                ],
              ),
            ),
            Container(
              width: double.infinity,
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              color: AppColors.grey100,
              child: Text(
                '아래 조건으로 선택된 $count명에게 계약서가 발송됩니다.\n이름·생년월일 등 개인정보는 각 근무자별로 적용됩니다.',
                style: ResponsiveHelper.smallStyle(ctx, color: AppColors.textPrimary),
                textAlign: TextAlign.center,
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ContractTemplateWidget(
                  snapshot: contract.snapshot,
                  contractDate: contract.createdAt,
                  slots: contract.slots,
                  articles: contract.articles,
                  // [R8P6-SIG-CUTOVER] 서명 이미지는 열 때마다 서버가 권한을
                  //   보고 15분 링크를 낸다 — 계약과 역할만 넘긴다.
                  contractId: contract.id,
                  hasEmployerSignature: contract.hasEmployerSignature,
                  hasWorkerSignature: contract.hasWorkerSignature,
                  employerSealBase64: sealBase64,
                  employerSealType: sealType,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              decoration: BoxDecoration(
                color: AppColors.surface,
                boxShadow: [
                  BoxShadow(
                    color: AppColors.shadow06,
                    blurRadius: 8,
                    offset: const Offset(0, -2),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('취소'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text('$count명에게 발송'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── 확정 취소 ──────────────────────────────────────────────────────────────

  /// 확정취소 가능 여부 판단
  ///
  /// 단기 근무: 당일 checkIn 기록이 있으면 이미 근무한 것 → 취소 불가
  /// 장기 근무: 계약 시작일(workDate)이 widget.date 이전이면 이미 근무 시작 → 취소 불가
  ///            (workDate == widget.date는 첫 근무일 당일 — 아직 출근 전이면 취소 허용)
  /// 이 화면의 날짜에 대체 인력 충원이 의미 있는가 — 당일만.
  ///
  /// 자동 노쇼는 06:00에 "어제" 근무를 NO_SHOW로
  /// 기록한다. 그 기록은 좌석을 반납하지 않으므로 다른 조건(NO_SHOW · 단기 ·
  /// 미반납 · 권한)이 모두 맞고, 근무 탭은 과거 날짜로 이 화면을 연다.
  /// 끝난 근무에 대체충원 버튼이 뜨면 이미 지나간 날짜에 다시 사람을 구하는
  /// 상태가 만들어진다(totalConfirmed 감소, FULL→ACTIVE).
  ///
  /// 근태 화면(AttendanceStatusDialog)이 이미 쓰는 것과 같은 당일 게이트다.
  /// 과거 NO_SHOW 기록과 '대체 충원 진행 중' 배지는 그대로 보인다 —
  /// 막는 것은 action뿐이다.
  bool get _isReplacementActionable {
    final todayKst = FormatHelper.toKstDate(AppClock.now());
    final dateKst = FormatHelper.toKstDate(widget.date);
    return dateKst.isAtSameMomentAs(todayKst);
  }

  bool _canCancelConfirmation(ApplicationModel app) {
    // 당일 출근 기록 체크 (단기·장기 공통)
    if (_hasWorkedMap[app.uid] == true) return false;
    // 장기 근무자: 계약 시작일 이후 날짜를 보고 있는 경우 취소 불가
    // [특이사항] workEndDate == null 인 무기한 계약도 동일하게 처리됨
    if (app.isLongTermApplication) {
      // workDate 직접 사용 → desiredStartDate ?? workDate
      // desiredStartDate는 희망 시작일(슬롯 날짜), workDate는 계약 기본 날짜
      // 장기 근무자가 특정 슬롯 날짜부터 시작하는 경우 desiredStartDate가 실제 시작일
      final effectiveStart = app.desiredStartDate ?? app.workDate;
      // [R6 J27 D14] 저장 DATE_ONLY 시각 · 이 창의 날짜(시각 — kstDayRange 와 같은 해석) → KST 근무일 키로 비교.
      final contractStart = Kst.dayOf(effectiveStart);
      final viewDate = Kst.dayOf(widget.date);
      if (contractStart.isBefore(viewDate)) return false;
    }
    return true;
  }


  Future<void> _cancelConfirmation(ApplicationModel app) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final user = _userMap[app.uid];
      // 확정 취소 사유 수집 + cancelConfirmedApplication으로 교체
      //   work_applicants_dialog과 동일 패턴 적용 (cancelReason 감사 이력 기록)
      // [CONFIRM-CANCEL-COPY] 지원 거절 창이 아니라 확정 취소 전용 창(사유·버튼·기본 문구).
      final reason = await DialogHelper.showConfirmCancelReasonPicker(
        context,
        message: user?.name != null
            ? '${user!.name}님의 확정된 근무를 취소합니다.\n취소 사유를 선택해 주세요.'
            : null,
      );
      if (reason == null || !mounted) return;
      final adminUID = FirebaseAuth.instance.currentUser?.uid;
      // [impl_59] 결과판 — 서비스는 토스트를 띄우지 않고 사유를 돌려준다(예전: 서비스 사유 토스트를 아래 일반 안내가 덮었다).
      final cancel = await _svc.cancelConfirmedApplicationWithResult(
        app.id,
        canceledBy: adminUID,
        cancelReason: reason,
      );
      _hasChanges = true;
      if (!mounted) return;
      // [impl_58] 실패 = 서버 거절 또는 결과 확인 불가 — 성공이라 말하지 않고 서버에서 다시 읽은 뒤 사유를 말한다.
      if (!cancel.success) {
        await _load();
        if (!mounted) return;
        ToastHelper.showError(cancel.adminToast);
        return;
      }
      ToastHelper.showSuccess('확정이 취소되었습니다');
      await _load();
    } catch (e) {
      // [impl_58] 예외 문자열을 붙이지 않는다.
      debugPrint('❌ 확정 취소 실패: $e');
      if (mounted) ToastHelper.showError('확정을 취소하지 못했어요');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ── [R5.1] 대체 인력 충원 ──────────────────────────────────────────────────

  /// [R7-P1-CORR] 좌석 반납은 정원 카운터를 움직인다 — 두 번 실행되면 정원이
  ///   두 번 복구된다. `_isProcessing` 체크와 설정 사이에 확인 다이얼로그
  ///   await가 있어 그 구간에 들어온 두 번째 탭이 통과할 수 있었다.
  Future<void> _releaseNoshowSeat(ApplicationModel app) =>
      ActionGuard.runVoid(
        ActionGuard.keyOf('releaseNoshowSeat', [app.id]),
        () => _releaseNoshowSeatInner(app),
      );

  Future<void> _releaseNoshowSeatInner(ApplicationModel app) async {
    if (_isProcessing) return;
    final user = _userMap[app.uid];
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '빈자리 다시 모집',
      message:
          '${user?.name ?? '해당 근무자'}님의 오늘 근무가 노쇼로 기록됐어요. 이 자리를 비우고 다시 모집해요.\n'
          '확정 기록은 그대로 남고, 이 근무가 차지하던 1자리를 모집 정원으로 돌려요.',
      confirmText: '다시 모집',
      cancelText: '취소',
      // [DU584b] confirmColor 지정 없음 = 셸 기본 brand(채움 · 머리 아이콘) — 판정170 §5 · O001 같은 행동 확인창과 같다. 제목 · 본문 · 확인 글 · 뒤 실행 그대로.
    );
    if (!confirmed || !mounted) return;
    // [R7-P1-CORR] await 뒤 재확인. ActionGuard가 이미 막지만, 이 가드는
    //   같은 화면의 **다른** 처리(일괄 확정 등)와도 겹치면 안 된다.
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final success = await _svc.releaseNoshowSeat(applicationId: app.id);
      if (!mounted) return;
      if (success == true) {
        _hasChanges = true;
        ToastHelper.showSuccess('자리 비움 처리를 완료했어요');
        await _load();
      } else if (success == null) {
        // [12-06 FSM B4] 결과 모름 — 서버가 반납했을 수 있으니 명단·정원을 다시 읽는다(성공 안내는 하지 않는다).
        _hasChanges = true;
        await _load();
      }
    } catch (e) {
      // [impl_59] 예외 문자열 0. (서비스 실패는 서비스가 false + 안내 — 여기는 그 밖의 예외)
      debugPrint('❌ 빈자리 다시 모집 실패: $e');
      if (mounted) ToastHelper.showError(adminActionErrorMessage(e, fallback: noshowReleaseFailedMessage));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ── 개별 계약서 작성 ────────────────────────────────────────────────────────

  /// [CONFIRM-TO-CONTRACT.21] 확정 직후 이 한 명에게 계약서를 이어 쓸 것인가 — 명단 재조회를
  ///   기다리지 않고 같은 세 사실(확정 지원서·계약 없음 확인·근태 가드)만 한 라운드로 읽는다.
  ///   판정 규칙은 [_needsContractIssue] 와 같다. 확정 명단·계약 상태 읽기가 실패하면 던진다
  ///   (호출부가 재조회 경로로 돌아간다). 근태 실패는 `모름` 으로 두어 단기는 잇지 않는다.
  Future<ApplicationModel?> _contractEntryFor(String appId) async {
    final bizId = _selectedBusinessId;
    if (bizId == null) throw StateError('사업장 없음');
    final attFuture = _reads.contractAttendances
        ?.call(businessId: bizId, date: widget.date)
        .then<List<AttendanceModel>?>((v) => v, onError: (Object e) { // err-ok: J14 실패 = null(근태 모름) 보존 — ContractAttendanceGate 가 단기 계약 발행을 보류(빈 근태로 접지 않음)
      debugPrint('⚠️ [NOSHOW-CONTRACT-GUARD] 근태 조회 실패 — 계약 발행 판정 보류: $e');
      return null;
    });
    final r = await Future.wait<Object?>([
      _reads.confirmedWorkers(date: widget.date, businessId: bizId),
      _reads.contractStatusBatch([appId], businessId: bizId),
      attFuture ?? Future<List<AttendanceModel>?>.value(null),
    ]);
    final fresh = (r[0] as List<ApplicationModel>)
        .where((a) => a.id == appId)
        .firstOrNull;
    if (fresh == null) return null;
    final status = r[1] as ContractStatusBatch;
    final blocked = ContractAttendanceGate.blockedIds(
        [fresh], r[2] as List<AttendanceModel>?);
    final issue = status.isMissingContract(fresh.id) &&
        fresh.isContractIssuable &&
        ContractAttendanceGate.clearForIssue(fresh, blocked);
    return issue ? fresh : null;
  }

  /// [listRefresh] — 확정 직후 진입에서 아직 끝나지 않은 명단 재조회. 템플릿을 고른 뒤
  ///   근무 그룹을 찾기 전에 기다린다(사람이 고르는 동안 끝난다).
  Future<void> _createContractForOne(ApplicationModel app,
      {Future<void>? listRefresh}) async {
    if (_isProcessing) return;
    if (!_businessesReadyOrHint()) return;
    final bizId = _selectedBusinessId ?? '';
    if (bizId.isEmpty || _businesses.isEmpty) return;
    // [특이사항] orElse 폴백 제거 — 잘못된 bizId 시 첫 번째 사업장 명의로 계약서가 생성되는 것을 방지.
    final bizIdx = _businesses.indexWhere((b) => b.id == bizId);
    if (bizIdx < 0) return;
    final business = _businesses[bizIdx];
    var user = _userMap[app.uid];
    if (user == null && listRefresh != null) {
      setState(() => _isProcessing = true);
      await listRefresh;
      if (!mounted) return;
      setState(() => _isProcessing = false);
      user = _userMap[app.uid];
    }
    if (user == null) {
      ToastHelper.showError('지원자 정보를 불러올 수 없습니다');
      return;
    }
    setState(() => _isProcessing = true);

    // 1. 템플릿 선택
    final templatePick =
        await ContractTemplateSelectorDialog.pick(context, businessId: bizId);
    final articles = templatePick?.articles;
    if (articles == null || !mounted) {
      if (mounted) setState(() => _isProcessing = false);
      return;
    }
    if (listRefresh != null) {
      await listRefresh;
      if (!mounted) return;
    }

    // 2. 인감 확인 — SubAdmin은 사업주(ownerId) 문서에서 날인 조회
    final up = context.read<UserProvider>();
    // [P4.4C-SIGNER-01] 계약 날인은 이 사업장의 사업주(owner) 것이다.
    // [CONTRACT-DISPATCH-B1] 서버에 있는지만 묻는다(위 일괄과 같은 판정). 모름은 미등록이 아니다.
    const String? sealBase64 = null;
    const String sealType = 'stamp';
    final sealReady = await BusinessPostingReadiness.employerSealReady(business.id);
    if (!mounted) return;
    if (sealReady == null) {
      ToastHelper.showError('사업주 날인 상태를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.');
      setState(() => _isProcessing = false);
      return;
    }
    if (!sealReady) {
      if (!mounted) {
        return;
      }
      final goSettings = await DialogHelper.showConfirm(
        context,
        title: '사업주 날인 미등록',
        message: up.isSubAdmin
            ? '계약 발송에는 사업주 날인이 필요합니다.\n사업주에게 날인 등록을 요청해주세요.'
            : '계약 발송에는 사업주 날인이 필요합니다.\n설정 > 사업주 날인에서 도장 또는 서명을 먼저 등록해주세요.',
        confirmText: up.isSubAdmin ? '확인' : '설정으로 이동',
        cancelText: '취소',
      );
      if (!mounted) {
        return;
      }
      if (goSettings && !up.isSubAdmin) {
        Navigator.of(context, rootNavigator: true)
            .push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
      }
      setState(() => _isProcessing = false);
      return;
    }

    // 3. TO에서 WorkDetailData 조회 — 해당 앱이 속한 그룹 탐색
    _GroupData? group;
    for (final g in _buildGroups()) {
      if (g.confirmedApps.any((a) => a.id == app.id)) {
        group = g;
        break;
      }
    }
    WorkDetailData? workDetail;
    // [CONFIRM-TO-CONTRACT.21] 확정 직후 진입에서 명단 재조회가 실패했으면 그룹이 없다 —
    //   그룹 값은 원래 지원서 필드에서 온다(_buildGroups). 재조회 실패가 판정된 진입을 막지 않게
    //   그 지원서 자신의 값을 쓴다. 근무 정보 대조는 아래 TO 조회 그대로다.
    final fromApp = group == null && listRefresh != null;
    final toId = fromApp ? app.toId : group?.toId;
    final groupWorkType = fromApp ? app.selectedWorkType : group?.workType;
    final groupStartTime = fromApp ? app.startTime : group?.startTime;
    final groupEndTime = fromApp ? app.endTime : group?.endTime;
    if (toId != null) {
      setState(() => _isProcessing = true);
      try {
        final to = await _reads.to(toId);
        if (to != null && to.workDetails.isNotEmpty) {
          workDetail = to.workDetails
              .where((w) =>
                  w.workType == groupWorkType &&
                  w.startTime == groupStartTime &&
                  w.endTime == groupEndTime)
              .firstOrNull;
        }
      } finally {
        if (mounted) setState(() => _isProcessing = false);
      }
    }
    if (!mounted) return;
    if (workDetail == null) {
      // toId==null 경로에서 _isProcessing=true 상태로 return하면 버튼 영구 비활성화
      // toId!=null 경로는 finally에서 해제되지만 toId==null 경로는 해제 코드 없음
      if (mounted) setState(() => _isProcessing = false);
      ToastHelper.showError('근무 정보를 찾을 수 없습니다');
      return;
    }

    // 4. 미리보기 생성
    setState(() => _isProcessing = true);
    late EmploymentContractModel previewContract;
    try {
      previewContract = await ContractService().buildPreviewContract(
        application: app,
        business: business,
        worker: user,
        workDetail: workDetail,
        articles: articles,
      );
    } catch (e) {
      if (mounted) ToastHelper.showError('계약서 미리보기 생성에 실패했습니다');
      return;
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
    if (!mounted) return;

    // 5. 미리보기 다이얼로그 (1명)
    final confirmed = await _showBatchContractPreview(
      contract: previewContract,
      sealBase64: sealBase64,
      sealType: sealType,
      count: 1,
    );
    if (confirmed != true || !mounted) return;

    // 6. 계약서 생성 + 날인
    setState(() => _isProcessing = true);
    try {
      final contract = await ContractService().findOrCreateContract(
        application: app,
        business: business,
        worker: user,
        workDetail: workDetail,
        articles: articles,
        templateId: templatePick?.templateId, // [DEFECT1-TEMPLATE]
      );
      await ContractService().saveEmployerSignature(contract: contract);
      if (!mounted) return;
      ToastHelper.showSuccess('계약서가 발송되었습니다');
      _hasChanges = true;
      setState(() => _contractStatusMap = _contractStatusMap.withStatus(app.id, 'pending_worker'));
    } catch (e) {
      // [impl_59] 예외 문자열 0. 서명 결과 모름은 그 안내(계약서 목록에서 확인)를 그대로 쓴다.
      debugPrint('❌ 계약서 발송 실패: $e');
      if (mounted) {
        ToastHelper.showError(e is SignatureOutcomeUnknown
            ? (e.message ?? contractSendFailedMessage)
            : adminActionErrorMessage(e, fallback: contractSendFailedMessage));
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ── Batch Action Bar ───────────────────────────────────────────────────────

  Widget _buildBatchActionBar(BuildContext context) {
    final brand = Theme.of(context).primaryColor;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: brand.withValues(alpha: 0.05),
        border: Border(top: BorderSide(color: brand.withValues(alpha: 0.15))),
      ),
      child: Row(
        children: [
          // 처리 중에는 선택 인원 대신 진행 상황을 말한다.
          if (_batchProgress != null) ...[
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: brand),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Text('처리 중 ${_batchProgress!.done}/${_batchProgress!.total}',
                style: ResponsiveHelper.smallStyle(context).copyWith(
                    fontWeight: FontWeight.bold, color: brand)),
          ] else ...[
            Icon(Icons.check_circle_rounded, size: 14, color: brand),
            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            Text('${_selectedIds.length}명 선택',
                style: ResponsiveHelper.smallStyle(context).copyWith(
                    fontWeight: FontWeight.bold, color: brand)),
          ],
          const Spacer(),
          TextButton(
            onPressed: () => setState(() => _selectedIds.clear()),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.grey500,
              padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 8), vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('해제', style: TextStyle(fontSize: 12)),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          ElevatedButton.icon(
            onPressed: _isProcessing ? null : _batchApprove,
            icon: Icon(Icons.check_circle_outline,
                size: ResponsiveHelper.iconSize(context, 14)),
            label: const Text('일괄 확정',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            style: ElevatedButton.styleFrom(
              backgroundColor: brand,
              foregroundColor: AppColors.textOnDark,
              elevation: 0,
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 10),
                vertical: 6,
              ),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
        ],
      ),
    );
  }

  // ── Bottom Bar ─────────────────────────────────────────────────────────────

  Widget _buildBottomBar(BuildContext context) {
    // top-right X 버튼이 기본 닫기 역할 — footer는 접근성 보조용 slim 버튼만 유지
    return AppModalFooter(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: () => Navigator.pop(context, _hasChanges),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              // [DU526] 기본 글자 크기(390×844)에서 받는 자리가 64×40 이었다(DU524 관측 foot48=false) — 세로 최소 48.
              //   글 · 색 · 글자 크기는 그대로이고 버튼 상자만 8 커진다(큰 글자에서는 이미 49 라 변화 없음). 공용 AppModalFooter 는 그대로.
              minimumSize: const Size(64, 48),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('닫기',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
          ),
        ],
      ),
    );
  }

  // ── Actions ────────────────────────────────────────────────────────────────

  Future<void> _approveApp(ApplicationModel app) async {
    if (_isProcessing) return;
    // 개별 확정 시 정원 초과 체크 — _batchApprove에는 있으나 단일 확정에 누락
    final groups = _buildGroups();
    for (final g in groups) {
      if (g.confirmedApps.any((a) => a.id == app.id)) continue; // 이미 confirmed면 체크 불필요
      // [8.1E.4] groupKey와 동일한 우선순위: wdId 우선, composite fallback, legacy fallback
      final wKey = app.wdId?.isNotEmpty == true
          ? app.wdId!
          : (app.workDetailId?.isNotEmpty == true
              ? app.workDetailId!
              : '${app.selectedWorkType}_${app.startTime}_${app.endTime}');
      if (g.groupKey.endsWith('_$wKey') || g.groupKey == '${app.toId ?? app.toTitle}_$wKey') {
        if (g.requiredCount > 0 && g.confirmedApps.length >= g.requiredCount) {
          ToastHelper.showWarning('정원이 초과되어 확정할 수 없습니다 (${g.toTitle} · ${g.workType})');
          return;
        }
        break;
      }
    }
    setState(() => _isProcessing = true);
    try {
      final name = _userMap[app.uid]?.name ?? '근무자';
      final ok = await DialogHelper.showConfirm(
        context,
        title: '확정',
        message:
            '$name을(를) 계약 대기 상태로 변경하시겠습니까?\n이후 계약서를 직접 작성·서명해야 합니다.\n'
            '확정하면 바로 계약서 작성으로 이어지고, 근무자가 동의해야 출근할 수 있어요.',
        confirmText: '확정',
      );
      if (!ok || !mounted) return;
      final adminUID = FirebaseAuth.instance.currentUser?.uid;
      await _svc.updateApplicationStatus(
        applicationId: app.id,
        businessId: app.businessId,
        // contractPending 직접 write 제거 → confirmed CF 경유 필수
        // updateApplicationStatus(confirmed) → _confirmWithConflictCheck() → callableConfirmApplication
        // CF가 TOCTOU 잠금·충돌감지·계약서 생성 후 CONTRACT_PENDING 상태로 설정
        status: AppStatus.confirmed,
        confirmedBy: adminUID,
      );
      _hasChanges = true;
      if (!mounted) return;
      // 계약 권한이 없으면 "작성하라"고 하지 않는다 — 발송 대기와 인계처를 말한다.
      if (_canForSelectedBiz(Perm.manageContract)) {
        ToastHelper.showSuccess('확정되었습니다. 계약서를 작성해 주세요.');  // [4J.0C] CONTRACT_PENDING 결과 — WorkApplicants parity
      } else {
        ToastHelper.showInfo("확정되었습니다. 계약서 발송 대기예요 — 계약 권한이 있는 관리자가 홈 '계약 미발송'에서 보낼 수 있어요.");
      }
      // [CONTRACT-BEFORE-CHECKIN] 확정 → 바로 계약서 발송(2026-10-25 사용자 지시).
      //   새 발송 경로를 만들지 않고 기존 '계약서 작성' 흐름(템플릿 → 사업주 날인 → 미리보기 → 서명)을
      //   그대로 잇는다. 근무자는 그 계약에 동의해야 출근할 수 있다(서버 callableCheckIn 판정).
      //   관리자가 중간에 닫으면 발송되지 않은 채로 남고, 행의 '계약서 작성' 버튼이 그대로 다음 일이다.
      // [CONFIRM-TO-CONTRACT.21] 명단 전체 재조회(2라운드 ~10건)를 다 기다린 뒤에야 템플릿을 열었다.
      //   판정에 필요한 것은 이 한 명의 확정 지원서·계약 상태·근무일 근태뿐이다 — 재조회를 출발시켜
      //   두고 그 셋을 한 라운드로 읽어 같은 판정(_needsContractIssue 와 같은 세 사실)을 먼저 낸다.
      //   판정 읽기가 실패하면 예전 경로(재조회 결과로 판정)로 돌아간다. 확정은 다시 요청하지 않는다.
      final reload = _load();
      final canContract = _canForSelectedBiz(Perm.manageContract);
      ApplicationModel? fresh;
      var decided = false;
      if (canContract) {
        try {
          fresh = await _contractEntryFor(app.id);
          decided = true;
        } catch (e) {
          debugPrint('⚠️ [CONFIRM-TO-CONTRACT] 계약 진입 판정 읽기 실패 — 명단 재조회로 판정: $e');
        }
      }
      if (!decided) {
        await reload;
        if (!mounted) return;
        final f = _confirmedAppById(app.id);
        if (f != null && _needsContractIssue(f)) fresh = f;
      }
      if (!mounted) return;
      // 계약 권한이 없으면 잇지 않는다(행의 작성 버튼과 같은 조건 — worker_detail_dialog 와 대칭)
      if (fresh != null && canContract) {
        setState(() => _isProcessing = false);
        await _createContractForOne(fresh, listRefresh: reload);
      }
      await reload;
    } on FirebaseFunctionsException catch (e) {
      // [P4.4C.2A] 계약 준비가 깨져 확정이 막힌 경우는 이유를 준비 단계로
      //   잇는다. 서버 메시지를 그대로 띄우면 `POSTING_NOT_READY:` 접두어가
      //   샌다. 지원은 취소되지 않았다는 사실도 같이 말한다.
      if (mounted) {
        if (PostingNotReady.parse(e) case final blocked?) {
          // 이 이유만은 **그 지원자**에서 해결된다.
          //   사업장 설정으로 보내는 대신 지원 당시 기준을 보여 주고 확인을
          //   받는다. 확인하면 조건을 바꾸지 않고 그대로 확정한다.
          if (blocked.reason ==
              PostingNotReadyReason.applicationPolicyNotAcknowledged) {
            final acked = await ApplicationPolicyAcknowledgeSheet.show(
              context,
              application: app,
              workerName: _userMap[app.uid]?.name ?? '근무자',
              currentBusinessRules: _businesses
                  .where((b) => b.id == app.businessId)
                  .firstOrNull
                  ?.attendanceRules,
            );
            if (acked && mounted) {
              setState(() => _isProcessing = false);
              await _approveApp(app);
              return;
            }
            return;
          }
          final canSetUp = !context.read<UserProvider>().isSubAdmin;
          ToastHelper.showError(
              blocked.confirmBlockedNotice(canSetUp: canSetUp));
        } else if (_isAmbiguousConfirmError(e.code)) {
          await _reloadAfterAmbiguousConfirm();
        } else {
          // 겹침 확인 미완료(OVERLAP_CHECK_INCOMPLETE · 확정 0)는 다시 시도하라고 말한다.
          ToastHelper.showError(overlapCheckIncompleteMessageOf(e) ?? adminActionErrorMessage(e, fallback: '확정하지 못했어요 · 목록을 새로 고친 뒤 다시 시도해 주세요'));
        }
      }
    } catch (e) {
      // [SIM-A] 서버 응답을 받지 못했거나 받은 뒤 클라이언트가 실패했다 —
      //   확정이 커밋됐는지 알 수 없다. 오류라고 단정하지도, 성공을 추정하지도 않는다.
      if (mounted) await _reloadAfterAmbiguousConfirm();
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// [SIM-A] 서버가 거절 이유를 말한 게 아니라 **결과를 모르는** 응답인가.
  ///   커밋된 뒤 응답만 잃었을 수 있다.
  static bool _isAmbiguousConfirmError(String code) =>
      serverOutcomeUnknownCodes.contains(code); // [R6 J16] 표준 결과 모름 집합(aborted 포함) — 자동 재시도 0 · 다시 읽어 상태 확인

  /// [SIM-A] 확정 결과를 모를 때 — 성공으로 말하지 않고 서버를 다시 읽는다.
  ///
  ///   예전에는 이 경우 `확정 처리 중 오류` 를 띄우고 재조회를 건너뛰었다.
  ///   서버는 이미 확정했는데 창은 `확정` 버튼을, 카드는 `대기 1` 을 계속 보여 줬다.
  ///   다시 읽은 목록이 사실을 말한다. 상위 카드도 다시 읽도록 신호를 남긴다.
  ///   호출부의 finally 가 `_isProcessing` 을 풀기 전까지 같은 버튼은 눌리지 않는다.
  Future<void> _reloadAfterAmbiguousConfirm() async {
    ToastHelper.showWarning('확정 결과를 확인하지 못했어요. 최신 상태를 다시 불러옵니다.');
    _hasChanges = true;
    await _load();
  }

  /// [CROSS-DOMAIN-R5.3B] 다른 업무 제안.
  ///
  /// 이 화면은 하루치 여러 공고를 한 번에 보므로 슬롯의 WorkDetail 목록을
  /// 들고 있지 않다. 눌렀을 때만 그 슬롯을 읽는다 — 상시 listener나 polling을
  /// 추가하지 않는다.
  ///
  /// 읽기 실패는 "제안할 업무가 없다"가 아니다. 실패라고 말하고 아무것도
  /// 바꾸지 않는다.
  Future<void> _offerAlternativeWork(
      ApplicationModel app, UserModel? user) async {
    if (_isProcessing || !mounted) return;
    final toId = app.toId;
    final slotId = app.slotId;
    if (toId == null || slotId == null) return;
    final workerName = user?.name ?? '지원자';

    setState(() => _isProcessing = true);
    List<WorkDetailData> wds;
    try {
      wds = await _reads.slotWorkDetails(toId, slotId);
    } catch (e) {
      debugPrint('⚠️ [R5.3B] slot workDetails 조회 실패 [$toId/$slotId]: $e');
      if (mounted) {
        setState(() => _isProcessing = false);
        ToastHelper.showError('업무 목록을 불러오지 못했습니다. 다시 시도해주세요.');
      }
      return;
    }
    if (!mounted) return;

    // 지금 지원한 업무 — wdId가 canonical, 없으면 후보에서 빼지 못한다.
    WorkDetailData? current;
    for (final w in wds) {
      if (w.id.isNotEmpty && w.id == app.wdId) { current = w; break; }
    }
    final candidates = AlternativeWorkOfferSheet.offerableFrom(wds, current);
    if (candidates.isEmpty) {
      setState(() => _isProcessing = false);
      ToastHelper.showWarning('제안할 수 있는 다른 업무가 없습니다.');
      return;
    }

    // 확정 인원은 이 화면에 로드된 지원서에서 센다(자연키 wdId 기준).
    int confirmedOf(WorkDetailData w) => _confirmedApps
        .where((a) => a.wdId == w.id && a.slotId == slotId)
        .length;

    setState(() => _isProcessing = false);
    // [R5.3C.1] 개별 급여 제안은 canManageWage가 따로 필요하다 — 서버도 같다.
    final picked = await AlternativeWorkOfferSheet.pickOffer(
      context,
      workerName: workerName,
      currentWork: current,
      candidates: candidates,
      confirmedCountOf: confirmedOf,
      sourceWage: app.wage,
      sourceWageType: app.wageType,
      canManageWage: _canForSelectedBiz(Perm.manageWage),
    );
    if (picked == null || !mounted) return;
    final target = candidates.firstWhere((w) => w.id == picked.wdId);

    setState(() => _isProcessing = true);
    try {
      final sent = await AlternativeWorkOfferSheet.confirmAndSend(
        context,
        workerName: workerName,
        sourceApplicationId: app.id,
        target: target,
        option: picked.option,
        sourceWage: app.wage,
      );
      if (!sent || !mounted) return;
      await _load();
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _rejectApp(ApplicationModel app) async {
    if (_isProcessing || !mounted) return;
    setState(() => _isProcessing = true);
    try {
      final userName = _userMap[app.uid]?.name ?? '지원자';
      final reason = await DialogHelper.showRejectReasonPicker(
        context,
        title: '지원 거절',
        message: '$userName님을 거절합니다.\n거절 사유를 선택해주세요.',
      );
      if (reason == null || !mounted) return;
      final adminUID = FirebaseAuth.instance.currentUser?.uid;
      await _svc.updateApplicationStatus(
        applicationId: app.id,
        status: AppStatus.rejected,
        rejectedBy: adminUID,
        message: reason.trim().isEmpty ? null : reason.trim(),
      );
      _hasChanges = true;
      if (!mounted) return;
      ToastHelper.showSuccess('거절 처리되었습니다');
      await _load();
    } catch (e) {
      debugPrint('❌ 지원 거절 실패: $e');
      if (mounted) ToastHelper.showError(adminActionErrorMessage(e, fallback: applicantRejectFailedMessage)); // [impl_59] 예외 문자열 0
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }


  Future<void> _showWorkerDetail(
    ApplicationModel app,
    UserModel? user, {
    required bool isPending,
  }) async {
    if (user == null) {
      ToastHelper.showWarning('근무자 정보를 불러올 수 없습니다');
      return;
    }
    final changed = await WorkerDetailDialog.show(
      context: context,
      user: user,
      application: app,
      businessId: _selectedBusinessId,
      isConfirmed: !isPending,
      showApprovalButtons: isPending,
      onStatusChanged: () {
        _hasChanges = true;
        _load();
      },
    );
    if (changed == true) _hasChanges = true;
  }

  Future<void> _batchApprove() async {
    // PERM-01: 실행 시점 재확인 — UI 토글이 우회되더라도 서버 전 최후 방어
    if (!_canForSelectedBiz(Perm.manageTo)) {
      ToastHelper.showWarning('일괄 확정 권한이 없습니다.');
      return;
    }
    if (_isProcessing || _selectedIds.isEmpty) return;

    // 정원 초과 검증 (TO별로 현재 확정 수 + 선택 수 > 정원이면 경고)
    final selectedApps = _pendingApps.where((a) => _selectedIds.contains(a.id)).toList();

    // M3: toId 없는 지원서 사전 차단
    if (selectedApps.any((a) => a.toId == null)) {
      ToastHelper.showWarning('공고 정보가 없는 지원서가 포함되어 있습니다. 개별 처리해주세요.');
      return;
    }

    // [4J.0C] TO-level canApprovePending 가드 — _toCache에 있는 TO만 검사
    // FULL/TIME_EXPIRED/POSTING_EXPIRED TO는 선제 차단 (CF도 동일 gate)
    final blockedApps = selectedApps.where((a) {
      final to = _toCache[a.toId];
      return to != null && !to.canApprovePending;
    }).toList();
    if (blockedApps.isNotEmpty) {
      ToastHelper.showWarning('현재 상태의 공고(정원 초과·만료)에서는 확정할 수 없습니다. 공고 상태를 확인해 주세요.');
      return;
    }

    // workDetail(업무) 단위 정원 초과 체크
    //   이전 코드는 TO 전체 합산 정원으로 체크해 특정 업무 파트가 초과돼도 허용되는 버그 존재
    final selectedByGroupKey = <String, int>{};
    for (final app in selectedApps) {
      // [8.1E.4] groupKey와 동일한 우선순위: wdId 우선, composite fallback, legacy fallback
      final wKey = app.wdId?.isNotEmpty == true
          ? app.wdId!
          : (app.workDetailId?.isNotEmpty == true
              ? app.workDetailId!
              : '${app.selectedWorkType}_${app.startTime}_${app.endTime}');
      final key = '${app.toId ?? app.toTitle}_$wKey';
      selectedByGroupKey[key] = (selectedByGroupKey[key] ?? 0) + 1;
    }
    final groups = _buildGroups();
    final overflowLabels = <String>[];
    for (final g in groups) {
      final selectedCount = selectedByGroupKey[g.groupKey] ?? 0;
      if (selectedCount == 0) continue;
      if (g.requiredCount > 0 &&
          g.confirmedApps.length + selectedCount > g.requiredCount) {
        overflowLabels.add('${g.toTitle}(${g.workType})');
      }
    }
    if (overflowLabels.isNotEmpty) {
      final names = overflowLabels.toSet().join(', ');
      ToastHelper.showWarning('업무별 정원 초과: $names\n해당 업무의 선택 인원을 줄여주세요.');
      return;
    }

    setState(() => _isProcessing = true);
    try {
      final count = _selectedIds.length;
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: '일괄 확정',
        message:
            '선택한 $count명을 계약 대기 상태로 변경하시겠습니까?\n이후 각 지원자의 계약서를 직접 작성·서명해야 합니다.\n'
            '확정하면 바로 계약서 일괄 작성으로 이어지고, 근무자가 동의해야 출근할 수 있어요.',
        confirmText: '일괄 확정',
      );
      if (!confirmed || !mounted) return;
      final ids = _selectedIds.toList();
      final total = ids.length; // [4J.1] 부분 실패 카운트 계산용
      final confirmedIds = <String>{};
      final adminUID = FirebaseAuth.instance.currentUser?.uid;
      // 서버가 지원서를 읽기 전에 인가하려면 사업장이 필요하다.
      //   선택 사업장이 비어 있을 수 있으므로 화면에 있는 지원서에서 함께 모은다.
      final bizOf = <String, String>{
        for (final g in _cachedGroups)
          for (final a in [...g.pendingApps, ...g.confirmedApps]) a.id: a.businessId,
      };
      // parallel Future.wait → sequential for-loop
      //   confirmed CF 경유: callableConfirmApplication은 Firestore 트랜잭션 내 충돌감지 수행.
      //   병렬 처리 시 CF 간 레이스컨디션으로 동일 슬롯 중복 확정 가능 → 순차 처리 필수.
      //   [보안] PERMISSION_DENIED 포함 실패 로그 유지 — 크로스-사업장 접근 감지용.
      int successCount = 0;
      int processed = 0;
      int overlapIncompleteCount = 0; // OVERLAP_CHECK_INCOMPLETE 로 확정하지 않은 건
      for (final appId in ids) {
        // 순차 처리라 인원에 비례해 걸린다 — DEV 실측 기준
        //   한 건에 약 0.26초, 60명이면 16초다. 그동안 버튼만 잠겨 있으면
        //   관리자는 멈춘 것인지 진행 중인지 알 수 없다. 몇 명째인지 말한다.
        //   (병렬로 바꾸지 않는다 — 동일 슬롯 중복 확정을 막는 순차 처리다.)
        if (mounted && total > 1) {
          setState(() => _batchProgress = (done: processed, total: total));
        }
        try {
          await _svc.updateApplicationStatus(
            applicationId: appId,
            businessId: _selectedBusinessId ?? bizOf[appId],
            // confirmed → _confirmWithConflictCheck() → CF callableConfirmApplication
            // CF가 TOCTOU 잠금·충돌감지·계약서 생성 후 CONTRACT_PENDING 설정
            status: AppStatus.confirmed,
            confirmedBy: adminUID,
          );
          successCount++;
          confirmedIds.add(appId);
        } catch (e) {
          debugPrint('❌ [_batchApprove] 확정 실패 [$appId]: $e');
          // 겹침 확인 미완료는 '상태 확인'이 아니라 '다시 시도'가 할 일이다 — 따로 센다.
          if (overlapCheckIncompleteMessageOf(e) != null) overlapIncompleteCount++;
        }
        processed++;
      }
      if (mounted) setState(() => _batchProgress = null);
      if (successCount > 0) _hasChanges = true;
      if (!mounted) return;
      // [4J.1] 부분 실패 피드백 — 성공/전체 카운트 표시
      // 실패 원인: network 오류 외에 TO 정원 초과(동시 확정)·Application 취소 등
      // 재시도로 해결되지 않는 케이스 포함 → "상태를 확인" 권장
      final overlapNote = overlapIncompleteCount > 0 ? '\n${overlapIncompleteBatchNote(overlapIncompleteCount)}' : '';
      if (successCount == 0) {
        ToastHelper.showError(overlapIncompleteCount == total
            ? overlapCheckIncompleteMessage
            : '확정에 실패했습니다. 지원자 상태를 확인해 주세요.$overlapNote');
      } else if (successCount < total) {
        ToastHelper.showWarning('$successCount/$total명 확정 완료. 실패한 지원자의 상태를 확인해 주세요.$overlapNote');
      } else {
        ToastHelper.showSuccess('$successCount명이 확정되었습니다');
      }
      // 일괄도 같은 사실 — 계약 권한이 없으면 발송 대기·인계처
      if (successCount > 0 && !_canForSelectedBiz(Perm.manageContract)) {
        ToastHelper.showInfo("계약서 발송 대기예요 — 계약 권한이 있는 관리자가 홈 '계약 미발송'에서 보낼 수 있어요.");
      }
      await _load();
      // [CONTRACT-BEFORE-CHECKIN] 일괄 확정 → 바로 기존 '계약서 일괄 작성'(모집 단위별)으로 잇는다.
      //   방금 확정된 사람이 있는 모집 단위만. 닫으면 발송되지 않은 채로 남고 단위의 일괄 작성 버튼이 다음 일이다.
      if (!mounted || confirmedIds.isEmpty || !_canForSelectedBiz(Perm.manageContract)) return;
      for (final g in _buildGroups()) {
        if (!mounted) return;
        if (!g.confirmedApps.any((a) => confirmedIds.contains(a.id) && _needsContractIssue(a))) continue;
        await _batchCreateContracts(g);
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  String _genderAge(UserModel? user) {
    if (user == null) return '';
    final parts = <String>[];
    if (user.birthDate != null) {
      final now = AppClock.now();
      int age = now.year - user.birthDate!.year;
      if (now.month < user.birthDate!.month ||
          (now.month == user.birthDate!.month &&
              now.day < user.birthDate!.day)) {
        age--;
      }
      parts.add('$age세');
    }
    if (user.gender == '남성') {
      parts.add('남');
    } else if (user.gender == '여성') {
      parts.add('여');
    }
    return parts.isNotEmpty ? '(${parts.join(' ')})' : '';
  }

  /// 상대 시각에도 **무엇의** 시각인지 붙인다.
  ///
  ///   `4일 전` 만 적혀 있으면 지원인지 확정인지 계약인지 알 수 없다.
  ///   같은 값의 절대 표기는 이미 `지원 MM/DD HH:mm` 로 이름을 갖고 있다
  ///   (DEVICE.1E) — 두 표기가 같은 이름을 쓰게 맞춘다.
  ///
  ///   `appliedAt` 은 INSTANT 이므로 상대 계산은 timezone 과 무관하다.
  /// [INVITE-TIME-COPY] 초대로 들어온 사람은 **초대한 시각**을 쓴다 — 지원한 적이 없는데
  ///   `지원 N분 전` 이 붙었다(Pixel 5 10-23). 초대 시각 기록이 없으면 시간을 지어내지 않고 `초대` 만.
  String _relationTimeAgo(ApplicationModel app) {
    if (app.invitedAt != null) return _timeAgo(app.invitedAt!, label: '초대');
    if (app.invitedBy != null) return '초대';
    return _timeAgo(app.appliedAt);
  }

  String _timeAgo(DateTime dt, {String label = '지원'}) {
    final diff = AppClock.now().difference(dt);
    final String rel;
    if (diff.isNegative) {
      rel = '방금 전';
    } else if (diff.inDays >= 1) {
      rel = '${diff.inDays}일 전';
    } else if (diff.inHours >= 1) {
      rel = '${diff.inHours}시간 전';
    } else if (diff.inMinutes >= 1) {
      rel = '${diff.inMinutes}분 전';
    } else {
      rel = '방금 전';
    }
    return '$label $rel';
  }
}
