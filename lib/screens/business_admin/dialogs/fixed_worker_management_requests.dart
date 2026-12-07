part of 'fixed_worker_management_dialog.dart';

// 근무자 한 명에 대한 요청(추가근무 · 미출근 · 계약해지) · 연장 계약서 작성 · 상세 보기.
extension _FwRequests on _FixedWorkerManagementDialogState {
  /// 연장된 신규 Application에 대해 근로계약서 작성 후 발송
  Future<void> _createContractForRenewal(ApplicationModel newApp, UserModel? user) async {
    if (user == null || !mounted || _showingStale) return;
    final businessId = newApp.businessId;
    if (businessId.isEmpty) {
      ToastHelper.showSuccess('계약이 연장되었습니다');
      return;
    }

    // 템플릿 선택
    final templatePick = await ContractTemplateSelectorDialog.pick(context, businessId: businessId);
    final articles = templatePick?.articles;
    // articles==null(사용자 취소)이면 Toast 후 리턴, unmount면 조용히 리턴.
    if (articles == null) {
      if (mounted) ToastHelper.showSuccess('계약이 연장됐어요 · 계약서는 나중에 작성 가능');
      return;
    }
    if (!mounted || _showingStale) return;

    setLoading(true);
    try {
      // 업무 상세 로드 (WorkDetailData는 workType으로 매칭)
      final workDetails = newApp.toId?.isNotEmpty == true
          ? await _firestoreService.getWorkDetails(newApp.toId!)
          : <WorkDetailData>[];
      if (!mounted) return;

      if (workDetails.isEmpty) {
        ToastHelper.showError('업무 정보를 불러올 수 없습니다');
        return;
      }

      // 위 isEmpty 조기 반환으로 여기 도달 시 workDetails는 비어있지 않음 — .first 안전
      final workDetail = workDetails.firstWhere(
        (w) => w.workType == newApp.selectedWorkType,
        orElse: () => workDetails.first,
      );

      // [R6 J14] 못 읽음은 던진다(null = 사업장 문서 없음만) — 예전엔 실패도 null 이라 계약서 없이 '연장되었습니다'로 끝났다. 실패는 catch 의 작성 실패 안내로 간다.
      final business = await _firestoreService.getBusinessByIdOrThrow(businessId);
      if (!mounted) return;
      if (business == null) {
        ToastHelper.showSuccess('계약이 연장되었습니다');
        return;
      }

      final contract = await ContractService().findOrCreateContract(
        application: newApp,
        business: business,
        worker: user,
        workDetail: workDetail,
        articles: articles,
        templateId: templatePick?.templateId,
      );
      if (!mounted) return;

      // 연장 계약서는 항상 서명 화면으로 이동 — 사업주가 내용 확인 후 서명
      final nav = Navigator.of(context, rootNavigator: true);
      await nav.push(MaterialPageRoute(
        builder: (_) => ContractSignScreen(contract: contract, role: 'employer'),
      ));
      if (mounted) ToastHelper.showSuccess('계약이 연장되었습니다');
    } catch (e) {
      debugPrint('❌ 연장 계약서 생성 실패: $e');
      if (mounted) ToastHelper.showError('계약서 작성에 실패했습니다. 상세 정보에서 다시 시도하세요');
    } finally {
      setLoading(false);
    }
  }

  /// 근무자 상세 정보 (WorkerDetailDialog 활용)
  void _showWorkerDetail(_FixedWorkerItem item) {
    if (item.user == null) {
      ToastHelper.showError('사용자 정보를 불러올 수 없습니다');
      return;
    }

    // 위 null 가드로 item.user! 안전
    WorkerDetailDialog.show(
      context: context,
      user: item.user!,
      application: item.application,
      businessId: _selectedBusinessId!,
      isConfirmed: true,
      showApprovalButtons: false,
      onStatusChanged: () {
        widget.onChanged();
        _loadFixedWorkers();
      },
    );
  }

  /// [B1 · 개념 지도 판정 §2] 추가 근무 요청을 고를 수 있는 날 = 지금 근무일이 아닌 날(휴무 · 비근무 요일).
  ///   판정은 LongTermDay.verdict 하나(서버 longTermEligibleOnDay 와 같은 사례 표) — 요일 미지정 계약은 명시 추가근무일 외 전부 비근무일.
  ///   (예전: 요일 미지정이면 매일 근무로 보고 · 확정일 보정 없는 시작일 · 기기 시간대 요일.)
  static bool _extraWorkSelectable(ApplicationModel app, DateTime day) {
    final v = LongTermDay.verdict(app, day);
    return v == LongTermDayReason.leave || v == LongTermDayReason.nonWorkday;
  }

  /// 추가 근무 요청 다이얼로그
  Future<void> _showExtraWorkRequestDialog(ApplicationModel app) async {
    if (_showingStale) return;
    // canManageWorkers guard — Firestore rules 중복 방어, UX 오류 방지
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    // 실제 근무 기간 — [B1] 시작은 LongTermDay.effectiveStart(희망시작일 · 없으면 확정일 보정) · 종료는 퇴사일 우선
    final effectiveStartDate = LongTermDay.effectiveStart(app);
    final effectiveEndDate = app.actualResignDate ?? app.workEndDate;
    
    if (effectiveEndDate == null) {
      ToastHelper.showError('근무 종료일 정보가 없습니다');
      return;
    }
    
    // 선택 가능한 첫 날짜 찾기
    DateTime? findFirstSelectableDate() {
      final now = AppClock.now();
      final today = FormatHelper.toKstDate(now);
      final workStart = FormatHelper.toKstDate(effectiveStartDate);
      final workEnd = FormatHelper.toKstDate(effectiveEndDate);

      DateTime checkDate = now.isAfter(workStart) ? today : workStart;

      while (!checkDate.isAfter(workEnd)) {
        // [B1] 지금 근무일이 아닌 날(휴무 · 비근무 요일)만 추가 근무 대상 — 판정은 LongTermDay.verdict 하나.
        if (_extraWorkSelectable(app, checkDate)) return checkDate;
        checkDate = checkDate.add(const Duration(days: 1));
      }

      return null;
    }

    final initialDate = findFirstSelectableDate();

    if (initialDate == null) {
      ToastHelper.showWarning('추가 근무 요청 가능한 날짜가 없습니다');
      return;
    }

    final selectedDate = await DatePickerBottomSheet.show(
      context: context,
      initialDate: initialDate,
      title: '추가 근무 날짜 선택',
      maxDate: effectiveEndDate,
      enabledDayPredicate: (date) {
        final dateKey = Kst.dayOfCivil(date); // 달력 칸(연·월·일 성분) → 근무일 키
        // [R6 J27 D11] 오늘(KST)까지는 고를 수 없다 — 예전 minDate: DateTime.now()(KST 기기: 오늘 칸 자정 < 지금 → 비활성)의
        //   KST 답을 키 공간에서 그대로 낸다(기기 시간대 무관).
        if (!dateKey.isAfter(Kst.today())) return false;
        final workStart = FormatHelper.toKstDate(effectiveStartDate);
        final workEnd = FormatHelper.toKstDate(effectiveEndDate);
        if (dateKey.isBefore(workStart) || dateKey.isAfter(workEnd)) return false;

        return _extraWorkSelectable(app, dateKey);
      },
    );

    if (selectedDate == null || !mounted) return;

    // 사유 입력칸은 _WorkReasonDialog State 가 소유하고 dispose 에서 해제한다.
    final reason = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _WorkReasonDialog(
        title: '추가 근무 요청',
        icon: Icons.add_circle_outline,
        headerColor: AppColors.success,
        isSuccessCard: true,
        dateLabel: FormatHelper.formatDateLong(selectedDate),
        reasonLabel: '요청 사유 (선택)',
        hintText: '추가 근무 요청 사유를 입력하세요',
      ),
    );
    if (reason == null || !mounted || _showingStale) return; // null = 취소

    await _submitExtraWorkRequest(app, selectedDate, reason);
  }

  /// 미출근 요청 다이얼로그
  Future<void> _showNoWorkRequestDialog(ApplicationModel app) async {
    if (_showingStale) return;
    // canManageWorkers guard — Firestore rules 중복 방어, UX 오류 방지
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    // 실제 근무 기간 — [B1] 시작은 LongTermDay.effectiveStart(희망시작일 · 없으면 확정일 보정) · 종료는 퇴사일 우선
    final effectiveStartDate = LongTermDay.effectiveStart(app);
    final effectiveEndDate = app.actualResignDate ?? app.workEndDate;
    
    if (effectiveEndDate == null) {
      ToastHelper.showError('근무 종료일 정보가 없습니다');
      return;
    }
    
    // 선택 가능한 첫 날짜 찾기
    DateTime? findFirstSelectableDate() {
      final now = AppClock.now();
      final today = FormatHelper.toKstDate(now);
      final workStart = FormatHelper.toKstDate(effectiveStartDate);
      final workEnd = FormatHelper.toKstDate(effectiveEndDate);

      DateTime checkDate = now.isAfter(workStart) ? today : workStart;

      while (!checkDate.isAfter(workEnd)) {
        // [B1] 근무일(추가근무 포함 · 휴무 제외)만 미출근 대상 — LongTermDay.verdict 하나.
        if (LongTermDay.isWorkDay(app, checkDate)) return checkDate;
        checkDate = checkDate.add(const Duration(days: 1));
      }

      return null;
    }

    final initialDate = findFirstSelectableDate();

    if (initialDate == null) {
      ToastHelper.showWarning('미출근 요청 가능한 날짜가 없습니다');
      return;
    }

    final selectedDate = await DatePickerBottomSheet.show(
      context: context,
      initialDate: initialDate,
      title: '미출근 날짜 선택',
      maxDate: effectiveEndDate,
      enabledDayPredicate: (date) {
        final dateKey = Kst.dayOfCivil(date); // 달력 칸(연·월·일 성분) → 근무일 키
        // [R6 J27 D11] 오늘(KST)까지는 고를 수 없다 — 예전 minDate: DateTime.now()(KST 기기: 오늘 칸 자정 < 지금 → 비활성)의
        //   KST 답을 키 공간에서 그대로 낸다(기기 시간대 무관).
        if (!dateKey.isAfter(Kst.today())) return false;
        final workStart = FormatHelper.toKstDate(effectiveStartDate);
        final workEnd = FormatHelper.toKstDate(effectiveEndDate);
        if (dateKey.isBefore(workStart) || dateKey.isAfter(workEnd)) return false;

        return LongTermDay.isWorkDay(app, dateKey);
      },
    );

    if (selectedDate == null || !mounted) return;

    // 사유 입력칸은 _WorkReasonDialog State 가 소유하고 dispose 에서 해제한다.
    final noWorkReason = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _WorkReasonDialog(
        title: '미출근 요청',
        icon: Icons.remove_circle_outline,
        headerColor: AppColors.warning,
        isSuccessCard: false,
        dateLabel: FormatHelper.formatDateLong(selectedDate),
        reasonLabel: '요청 사유',
        hintText: '미출근 요청 사유를 입력하세요',
      ),
    );
    if (noWorkReason == null || !mounted || _showingStale) return; // null = 취소

    await _submitNoWorkRequest(app, selectedDate, noWorkReason);
  }

  /// 계약해지 요청 다이얼로그
  Future<void> _showTerminationRequestDialog(_FixedWorkerItem item) async {
    if (_showingStale) return;
    // canManageWorkers guard — CF 호출 전 UX 오류 방지 (서버도 assertBizAdmin)
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    // 사유 상태는 _TerminationRequestDialog State 가 소유하고 dispose 에서 해제한다.
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _TerminationRequestDialog(
        workerName: PersonName.worker(item.user?.name),
      ),
    );

    if (result == null || !mounted || _showingStale) return;
    await _submitTerminationRequest(item.application, result);
  }

  /// 계약해지 요청 제출
  Future<void> _submitTerminationRequest(ApplicationModel app, String reason) async {
    final userProvider = context.read<UserProvider>();
    final adminUid = userProvider.currentUser?.uid;

    if (adminUid == null) {
      ToastHelper.showError('관리자 정보를 찾을 수 없습니다');
      return;
    }

    try {
      final success = await _firestoreService.requestTermination(
        applicationId: app.id,
        reason: reason,
      );

      if (success && mounted) {
        ToastHelper.showSuccess('계약해지 요청이 전송되었습니다');
        widget.onChanged();
        _loadFixedWorkers();
      }
    } catch (e) {
      debugPrint('❌ 계약해지 요청 실패: $e');
      if (mounted) {
        // [12-06 감사2 F4] 연결 계약 확인 미완료 · 이미 요청됨 · 결과 모름을 구분해 말한다.
        ToastHelper.showError(requestActionErrorMessage(e, action: '계약해지 요청'));
        if (requestActionNeedsReload(e)) _loadFixedWorkers();
      }
    }
  }

  // [12-07 B4] 일괄 연장 건별 실행 — 본 파일 크기 상한(1500줄) 때문에 이 part 로 옮겼다(동작 동일).
  /// 단일 연장 실행 (setLoading 미포함 — 일괄 처리에서 호출)
  ///
  ///   시작일을 `workEndDate + 1일` 로 고정하고 있었다. 이미 만료된
  ///   근무자가 일괄 연장에 섞여 들어오면 그 하나가 과거 날짜로
  ///   시작하는 계약이 된다 — 개별 연장과 같은 결함이 batch 에도
  ///   있었다. 이제 같은 정책 helper 에서 기간을 받는다.
  ///   [12-07 B4] 건별 결과는 [outcome] 에 '이름 · 사유'로 남긴다 — 예전엔 catch 가 false 만 돌려
  ///   서버 거절 사유(서명 전·기간 등)가 'n명 연장 실패'로 사라졌다. 사유 = 개별 연장과 같은 공용 처리.
  Future<void> _executeExtend(_FixedWorkerItem item, BatchOutcome outcome) async {
    final app = item.application;
    final name = PersonName.worker(item.user?.nameWithPersonNo);
    if (app.workEndDate == null) {
      outcome.fail(app.id, name: name, reason: '계약 종료일이 없어 연장을 제안하지 않았어요');
      return;
    }
    try {
      final period =
          defaultRenewalPeriod(app, FormatHelper.toKstDate(AppClock.now()));
      // 일괄 연장도 **제안**이다.
      //   한 사람이 수락했다고 다른 사람까지 약속이 생기지 않는다.
      await _firestoreService.createRenewalProposal(
        oldApplicationId: app.id,
        effectiveStart: period.start,
        effectiveEnd: period.end,
      );
      outcome.done(app.id);
    } catch (e) {
      debugPrint('❌ 계약 연장 실패 (${app.uid}): $e');
      outcome.failWith(app.id, name: name, error: e, fallback: '연장 제안을 보내지 못했어요');
    }
  }
}

// 계약해지 사유 선택 창 — 고른 사유와 직접 입력칸을 창 State 가 소유하고 dispose 에서 해제한다.
class _TerminationRequestDialog extends StatefulWidget {
  final String workerName;
  const _TerminationRequestDialog({required this.workerName});

  @override
  State<_TerminationRequestDialog> createState() =>
      _TerminationRequestDialogState();
}

class _TerminationRequestDialogState
    extends State<_TerminationRequestDialog> {
  String? _selectedReason;
  final _customReasonCtrl = TextEditingController();

  static const _reasons = [
    '업무 능력 부족',
    '근태 불량 (지각/결근)',
    '업무 태도 불량',
    '인력 구조 조정',
    '계약 조건 불일치',
    '기타',
  ];

  @override
  void dispose() {
    _customReasonCtrl.dispose();
    super.dispose();
  }

  // AppColors.error 는 머리 아이콘 · 확인 버튼에만 쓴다. 반환 = 고른 사유(String) · 취소 = null.
  @override
  Widget build(BuildContext context) {
    return StyledDialog(
      title: '계약해지 요청',
      subtitle: '${widget.workerName}님',
      icon: Icons.cancel_outlined,
      headerColor: AppColors.error,
      showCloseButton: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 안내
          Container(
            margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 16)),
            padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
            decoration: BoxDecoration(
              color: AppColors.infoBg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline,
                    size: ResponsiveHelper.iconSize(context, 20),
                    color: AppColors.infoDark),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: Text(
                    '근무자가 3일 이내 승인/거절하지 않으면\n자동으로 계약이 해지됩니다.',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.infoDark),
                  ),
                ),
              ],
            ),
          ),

          // 사유 선택
          Text(
            '해지 사유를 선택해주세요',
            style: ResponsiveHelper.bodyStyle(context)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),

          ..._reasons.map((reason) => Padding(
                padding: EdgeInsets.only(
                    bottom: ResponsiveHelper.spacing(context, 8)),
                child: InkWell(
                  onTap: () => setState(() => _selectedReason = reason),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveHelper.spacing(context, 12),
                      vertical: ResponsiveHelper.spacing(context, 12),
                    ),
                    decoration: BoxDecoration(
                      color: _selectedReason == reason
                          ? AppColors.errorBg
                          : AppColors.grey100,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _selectedReason == reason
                            ? AppColors.error
                            : AppColors.grey300,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _selectedReason == reason
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          color: _selectedReason == reason
                              ? AppColors.error
                              : AppColors.grey400,
                          size: ResponsiveHelper.iconSize(context, 20),
                        ),
                        SizedBox(
                            width: ResponsiveHelper.spacing(context, 12)),
                        // 긴 사유('근태 불량 (지각/결근)')가 B(320 · 글자 2.0)에서 칸 오른쪽으로 넘쳤다(62px) —
                        //   남은 폭 안에서 낱말 사이로만 줄을 바꾼다. 글 · 크기 · 색 그대로 · 읽는 이름 = 원문 · 고르는 값(reason)과 선택 표시 그대로.
                        Expanded(
                          child: Text(TextLayout.keepWords(reason),
                              semanticsLabel: reason,
                              style: ResponsiveHelper.bodyStyle(context)),
                        ),
                      ],
                    ),
                  ),
                ),
              )),

          // 기타 사유 직접 입력
          if (_selectedReason == '기타') ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            TextField(
              controller: _customReasonCtrl,
              maxLength: 200,
              decoration: InputDecoration(
                hintText: '상세 사유를 입력하세요',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8)),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 12),
                  vertical: ResponsiveHelper.spacing(context, 12),
                ),
                counterText: '',
              ),
              style: ResponsiveHelper.bodyStyle(context),
              maxLines: 2,
            ),
          ],
        ],
      ),
      // 두 단추 배치만 _termActions 가 정한다(넓으면 이전 반반 그대로 · 좁거나 글자가 크면 쌓기) — 단추 자체(글 · 색 · 크기 · 행동)는 그대로.
      actions: _termActions([
        OutlinedButton(
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context);
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.grey600,
            side: BorderSide(color: AppColors.grey300),
            padding: EdgeInsets.symmetric(
                vertical: ResponsiveHelper.spacing(context, 12)),
          ),
          child: Text(TextLayout.keepWords('취소'), semanticsLabel: '취소'),
        ),
        ElevatedButton(
          onPressed: _selectedReason != null
              ? () {
                  final reason = _selectedReason == '기타' &&
                          _customReasonCtrl.text.trim().isNotEmpty
                      ? _customReasonCtrl.text.trim()
                      : _selectedReason;
                  FocusManager.instance.primaryFocus?.unfocus();
                  Navigator.pop(context, reason);
                }
              : null,
          style: ElevatedButton.styleFrom(
            // 마지막 '해지 요청'은 3일 무응답 자동 해지 책임과 이어진다 — 빨강 채움 유지 · 대비만 error(흰 글 3.68) → errorDark(흰 글 6.57). 사유창 머리 · 진입 아이콘 · 다른 요청 그대로.
            backgroundColor: AppColors.errorDark,
            foregroundColor: AppColors.textOnDark,
            padding: EdgeInsets.symmetric(
                vertical: ResponsiveHelper.spacing(context, 12)),
          ),
          child: Text(TextLayout.keepWords('해지 요청'), semanticsLabel: '해지 요청'),
        ),
      ]),
    );
  }

  /// 최종 두 단추(취소 · 해지 요청) 배치. 한 줄 반반 칸에 '해지 요청'이 한 줄로 들어가지
  ///   않으면(B 320 · 글자 2.0 에서 '해지 요/청' 음절 끊김) 전체 폭으로 쌓는다 — 채움(주)이 위, 테두리(보조)가 아래(StyledDialog 셸 SD4 ·
  ///   DialogHelper F48-1 과 같은 순서). 넉넉하면 셸이 그리던 반반(간격 12) 그대로. 기준 200 = 글자 배율 1.0 에서 '해지 요청'(16 굵게 ≈ 68) +
  ///   안쪽 여유 16 을 두 칸 + 간격(TextLayout.fits 가 사용자 글자 배율을 곱한다). [pair] = [취소, 해지 요청] — 받은 단추를 그대로 놓기만 한다.
  List<Widget> _termActions(List<Widget> pair) {
    final cancel = pair[0];
    final go = pair[1];
    return [
      LayoutBuilder(builder: (c, cons) {
        if (TextLayout.fits(c, cons.maxWidth, 200)) {
          return Row(children: [
            Expanded(child: cancel),
            SizedBox(width: ResponsiveHelper.spacing(c, 12)),
            Expanded(child: go),
          ]);
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [go, SizedBox(height: ResponsiveHelper.spacing(c, 8)), cancel],
        );
      }),
    ];
  }
}

// 추가근무/미출근 요청 사유 입력 다이얼로그(공용) — 입력칸은 State 가 소유·해제한다.
class _WorkReasonDialog extends StatefulWidget {
  final String title;
  final IconData icon;
  final Color headerColor;
  final bool isSuccessCard; // true → StyledDialogInfoCard.success, false → .warning
  final String dateLabel;
  final String reasonLabel;
  final String hintText;

  const _WorkReasonDialog({
    required this.title,
    required this.icon,
    required this.headerColor,
    required this.isSuccessCard,
    required this.dateLabel,
    required this.reasonLabel,
    required this.hintText,
  });

  @override
  State<_WorkReasonDialog> createState() => _WorkReasonDialogState();
}

class _WorkReasonDialogState extends State<_WorkReasonDialog> {
  final _reasonCtrl = TextEditingController();

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StyledDialog(
      title: widget.title,
      icon: widget.icon,
      headerColor: widget.headerColor,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.isSuccessCard
              ? StyledDialogInfoCard.success(widget.dateLabel)
              : StyledDialogInfoCard.warning(widget.dateLabel),
          SizedBox(height: ResponsiveHelper.spacing(context, 16)),
          Text(
            widget.reasonLabel,
            style: ResponsiveHelper.bodyStyle(context)
                .copyWith(fontWeight: FontWeight.bold),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          TextField(
            controller: _reasonCtrl,
            maxLength: 200,
            decoration: InputDecoration(
              hintText: widget.hintText,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8)),
              counterText: '',
            ),
            maxLines: 2,
          ),
        ],
      ),
      actions: [
        StyledDialogButton.cancel(
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context); // null = 취소
          },
        ),
        StyledDialogButton.primary(
          text: '요청',
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context, _reasonCtrl.text.trim()); // String = 확인
          },
        ),
      ],
    );
  }
}

// 명단 한 줄 — 지원서 + 사용자 + 업무 유형 아이콘.
class _FixedWorkerItem {
  final ApplicationModel application;
  final UserModel? user;
  final String? workTypeIcon;
  final String? workTypeColor;
  final String? workTypeBackgroundColor;

  _FixedWorkerItem({
    required this.application,
    this.user,
    this.workTypeIcon,
    this.workTypeColor,
    this.workTypeBackgroundColor,
  });
}
