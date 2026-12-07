part of 'my_applications_screen.dart';

// 내 지원 화면 — 초대 수락 창·동의·수락/거절·지원 취소·계약 서명·리뷰 창(행동). my_applications_screen.dart 에서 나눔(동작 동일).
extension _MyApplicationsActions on _MyApplicationsScreenState {
  /// [CROSS-DOMAIN-R5.3B] 제안 비교 한 줄 — A와 B를 같은 축으로 보여준다.
  ///
  /// 값을 모르면 **비워 둔다**. 모르는 조건을 `-`나 `0원`으로 채우면
  /// 근로자가 없는 사실을 근거로 고르게 된다.
  /// [R7-PAYROLL-POLICY.4B] 이 약속에 고정된 근태·급여 기준 — **7개 전부**.
  ///
  ///   `.4A` 는 네 항목만 보여줬다. 그런데 급여에 영향하는 숫자는 7개이고,
  ///   빠진 셋(일찍 도착·조출 단위·늦게 퇴근 인정 범위)도 실제 지급액을
  ///   바꾼다. 항목·문구는 `attendance_policy_disclosure` 한 곳에서 온다 —
  ///   계약서·PDF·관리자 확인 시트가 같은 목록을 쓴다.
  ///
  ///   값은 전달받은 snapshot 만 쓴다. 사업장 문서를 다시 읽지 않는다.
  /// 수락 확인창 맨 위 — 이 초대가 어느 근무인지(날짜·업무·시간·급여).
  Widget _inviteAcceptSummary(ApplicationModel app) {
    final day = app.isLongTermApplication ? (app.desiredStartDate ?? app.workDate) : app.workDate;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${FormatHelper.formatDateKorean(day)} · ${app.selectedWorkType}',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text('${app.startTime} ~ ${app.endTime} · ${_expectedLine(app) ?? ExpectedWageText.rawWage(app.wage)}',
              style: const TextStyle(fontSize: 13, color: AppColors.grey700)),
        ],
      ),
    );
  }

  Widget _acceptDialogSectionTitle(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
      );

  /// [ATTENDANCE-RULE-GUIDE.29-A1] 초대 수락 — 이 약속(지원서 snapshot)의 '근태 인정 기준'.
  ///   공고·계약과 같은 형식: 근무시간 → 출근/퇴근 기준, 기준 설명은 늘 보이고 이 근무 시각의
  ///   사례는 '시간 예시 보기' 로 편다. 예전의 따로 떨어진 회색 사례 묶음(같은 내용)을 합쳤다.
  ///   기록이 없으면 **사업장 현재 기준으로 채우지 않는다.**
  Widget _attendancePolicyBlock(AttendanceRules? rules, ApplicationModel app) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(kAttendanceRuleGuideTitle,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          if (rules == null)
            const Text(kAttendancePolicyUnknownNote,
                style: TextStyle(fontSize: 12, color: AppColors.grey700))
          else ...[
            AttendanceRuleGuideView(
              guide: attendanceRuleGuide(rules,
                  startHHmm: app.startTime, endHHmm: app.endTime),
              collapsibleExamples: true,
            ),
            const SizedBox(height: 4),
            // 근로자에게 가는 문구다 — 폰트 하한(12px)을 지킨다.
            const Text(kAttendancePolicyEffectNote,
                style: TextStyle(fontSize: 12, color: AppColors.grey600)),
            const Text(kAttendancePolicyFrozenNote,
                style: TextStyle(fontSize: 12, color: AppColors.grey600)),
          ],
        ],
      ),
    );
  }

  Widget _offerComparisonRow({
    required String label,
    required String workType,
    required String? timeText,
    required String? wageText,
    required String? wageTypeText,
    required bool muted,
  }) {
    final fg = muted ? AppColors.grey500 : AppColors.textPrimary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: muted ? AppColors.grey100 : AppColors.grey100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: muted ? AppColors.grey500 : AppColors.brand,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            workType,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: fg,
              decoration: muted ? TextDecoration.lineThrough : null,
            ),
          ),
          if (timeText != null) ...[
            const SizedBox(height: 2),
            Text(timeText, style: TextStyle(fontSize: 12, color: fg)),
          ],
          if (wageText != null && wageText.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              wageTypeText != null && wageTypeText.isNotEmpty ?
                  '$wageTypeText $wageText' : wageText,
              style: TextStyle(fontSize: 12, color: fg),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _acceptInvite(String applicationId) async {
    // [INVITE-PREACCEPT] 누른 **즉시** 진행 중으로 표시하고 중복 탭을 막는다.
    //   예전에는 세무 상태 읽기·확인창 준비가 끝난 뒤(DEV 실측 2.4~6.4초)에야
    //   표시가 바뀌어, 반응 없는 버튼을 다시 누르면 확인창이 겹칠 수 있었다.
    if (_acceptingIds.contains(applicationId)) return;
    setState(() => _acceptingIds.add(applicationId));
    try {
      await _acceptInviteFlow(applicationId);
    } finally {
      if (mounted) setState(() => _acceptingIds.remove(applicationId));
    }
  }

  /// [DU575] 서류 열람 동의 · 초대/제안 수락 확인창의 행동 두 개(취소 글자 단추 · 채운 주 행동).
  ///   큰 글자(배율>1.0)에서 반 칸에 든 주 행동 글이 '동의/하고/제안/수락' 4줄로 낱말 안에서 끊겼다(320·2.0 · DU573 관측) —
  ///   공용 확인창 행동(DialogHelper F48-1 · StyledDialog SD4)과 같이 그때는 세로 전체 폭으로 쌓고 주 행동을 위에 둔다.
  ///   기본 배율(1.0)은 지금 가로 두 칸 그대로(셸 showCustom 이 행동마다 반 칸). 반환값 · 누를 때 동작은 각 단추가 그대로 가진다.
  List<Widget> _acceptDialogActions({required Widget cancel, required Widget accept}) {
    if (MediaQuery.textScalerOf(context).scale(1) <= 1.0) return [cancel, accept];
    return [
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [accept, SizedBox(height: ResponsiveHelper.spacing(context, 8)), cancel],
      ),
    ];
  }

  /// [INVITE-PREACCEPT] 이 초대에 서류 열람 동의**만** 기록한다.
  ///
  /// 수락이 아니다 — 상태·자리·계약은 그대로다. 동의가 있어야 사업장이
  /// 서류를 확인할 수 있고, 확인이 끝나야 수락할 수 있다. 수락은 근로자가
  /// 따로 한다. 문구와 버전은 [DocumentAccessConsent] 한 곳에서 온다.
  Future<void> _giveInviteConsent(ApplicationModel app) async {
    if (_consentingIds.contains(app.id)) return;
    setState(() => _consentingIds.add(app.id));
    try {
      final ok = await DialogHelper.showCustom<bool>(
        context,
        title: '서류 열람 동의',
        icon: Icons.assignment_ind_outlined,
        iconColor: AppColors.brand,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '사업장이 서류를 확인해야 이 초대를 수락할 수 있어요.\n'
              '동의만으로 근무가 확정되지는 않아요. 확인이 끝나면 '
              '수락은 따로 해 주세요.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            DocumentAccessConsent.inviteCard(app.businessName),
          ],
        ),
        actions: _acceptDialogActions(
          cancel: TextButton(
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
            child: const Text('취소'),
          ),
          accept: ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.brand),
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
            child: const Text('동의하기', style: TextStyle(color: AppColors.textOnDark)),
          ),
        ),
      );
      if (ok != true || !mounted) return;
      await ApiTransport.instance.callRaw(ApiFns.callableGiveApplicationDocumentConsent, {
        'applicationId': app.id,
        // 동의 전용 writer 는 실제 동의값을 읽는다 — '동의하기'를 눌러
        //   ok == true 인 이 경로에서만 true 를 보낸다(취소는 위에서 return · 요청 0).
        'documentAccessConsentGiven': true,
        'documentAccessConsentVersion': DocumentAccessConsent.inviteVersion,
      });
      if (!mounted) return;
      ToastHelper.showSuccess('동의했어요. 사업장이 서류를 확인하면 수락할 수 있어요.');
      _loadApplications();
    } on FirebaseFunctionsException catch (e) {
      if (mounted) {
        ToastHelper.showError(adminActionErrorMessage(e, fallback: '동의를 기록하지 못했어요. 다시 시도해 주세요.'));
        _loadApplications();
      }
    } catch (_) {
      if (mounted) ToastHelper.showError('동의를 기록하지 못했어요. 다시 시도해 주세요.');
    } finally {
      if (mounted) setState(() => _consentingIds.remove(app.id));
    }
  }

  Future<void> _acceptInviteFlow(String applicationId) async {
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) { ToastHelper.showError('로그인이 필요합니다.'); return; }

    // [CROSS-DOMAIN-R5.2] 수락은 근무 확정이다 — 직접 지원과 같은 문턱을 둔다.
    //
    //   1) 서류가 없으면 좌석을 잡기 전에 등록으로 보낸다(서버도 같은 조건으로
    //      막지만, 여기서 막아야 근로자가 이유를 알고 고칠 수 있다).
    //   2) 동의는 **이 초대 건에 대해** 지금 받는다. 다른 지원서의 동의를
    //      가져다 쓰지 않는다. 문구는 지원 경로의 canonical 카드를 그대로 쓴다.
    final item = _applications.firstWhere(
      (e) => e.application.id == applicationId,
      orElse: () => _applications.first,
    );
    final isFlex = item.to?.isFlexType ?? true;
    final user = context.read<UserProvider>().currentUser;
    if (user == null) return;
    // 지원·수락 모든 진입점이 같은 축을 본다.
    // [R7-PREDEVICE-DISCLOSURE-RENDER.1] 읽기 경계 경유 — 판정은 그대로다.
    //   목록을 받을 때 미리 출발한 같은 조회를 쓴다(60초 안·성공일 때만).
    final acceptTax = await _takeTaxStatus();
    if (!mounted) return;
    if (!meetsApplyPrerequisites(user,
        isFlexType: isFlex, taxStatus: acceptTax)) {
      ToastHelper.showWarning('근무 확정을 위해 서류 등록이 필요합니다.');
      final ok = await ApplyPrerequisitesScreen.show(context, isFlexType: isFlex, taxStatus: acceptTax);
      if (!ok || !mounted) return;
    }

    // 이 약속에 **고정된** 근태·급여 기준.
    //
    //   숫자를 전부 늘어놓지 않는다 — 급여에 가장 자주 영향하는 네 항목만
    //   보여주고, 그 기준이 이 약속에 묶여 있다는 사실을 말한다.
    //   값의 출처는 `Application.attendancePolicySnapshot` 하나다.
    //   사업장의 현재 설정을 읽어 보여주면 수락 뒤 실제 계산과 달라진다.

    // [CROSS-DOMAIN-R5.3B] 제안이면 A와 B를 **나란히** 보여주고 고르게 한다.
    //   "업무를 바로 변경합니다"가 아니다 — 근로자가 B를 확정하고 A를 접는 것이다.
    //   A는 같은 목록에 PENDING으로 함께 있다. 못 찾으면 비교를 생략하되
    //   "기존 지원이 정리된다"는 사실은 그대로 말한다(모름을 없음으로 읽지 않는다).
    final offerApp = item.application;
    final isOfferAccept = offerApp.isAlternativeWorkOffer;
    ApplicationModel? sourceApp;
    if (isOfferAccept && offerApp.sourceApplicationId != null) {
      for (final e in _applications) {
        if (e.application.id == offerApp.sourceApplicationId) {
          sourceApp = e.application;
          break;
        }
      }
      if (sourceApp == null) {
        // 목록은 페이지 단위라 A가 첫 페이지 밖일 수 있다.
        //   비교를 보여줄 수 없으면 근로자는 무엇을 포기하는지 모르고 고른다.
        //   그 한 건만 읽고, **본인 소유일 때만** 쓴다.
        try {
          final one = await _firestoreService
              .getApplicationOnce(offerApp.sourceApplicationId!);
          if (one != null && one.uid == uid) sourceApp = one;
        } catch (e) {
          // 읽지 못한 것은 '기존 지원이 없다'가 아니다 — 비교만 생략한다.
          debugPrint('⚠️ [R5.3B.1] 원 지원서 조회 실패: $e');
        }
        if (!mounted) return;
      }
    }

    final confirmed = await DialogHelper.showCustom<bool>(
      context,
      title: isOfferAccept ? '다른 업무 제안 수락' : '초대 수락',
      icon: isOfferAccept ? Icons.swap_horiz : Icons.check_circle_outline,
      // [DU575] 머리 아이콘 = grey600(판정139 §4 544-7 · 초대 · 제안 모두) — 확정 의미 초록을 확인창에 쓰지 않는다.
      iconColor: AppColors.grey600,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isOfferAccept) ...[
            _offerComparisonRow(
              label: '기존 지원',
              workType: sourceApp?.selectedWorkType ??
                  offerApp.sourceWorkType ?? '기존 업무',
              timeText: sourceApp == null ? null :
                  '${sourceApp.startTime} ~ ${sourceApp.endTime}',
              // 누락 단가는 '급여 확인 필요'.
              wageText: sourceApp == null ? null : (_expectedLine(sourceApp) ?? ExpectedWageText.rawWage(sourceApp.wage)),
              wageTypeText: sourceApp == null || _expectedLine(sourceApp) != null ? null : sourceApp.wageTypeLabel,
              muted: true,
            ),
            const SizedBox(height: 6),
            const Icon(Icons.arrow_downward,
                size: 18, color: AppColors.grey400),
            const SizedBox(height: 6),
            _offerComparisonRow(
              label: offerApp.hasIndividualCompensation
                  ? '제안받은 업무 · 회원님께 제안된 급여'
                  : '제안받은 업무',
              workType: offerApp.selectedWorkType,
              timeText: '${offerApp.startTime} ~ ${offerApp.endTime}',
              wageText: _expectedLine(offerApp) ?? ExpectedWageText.rawWage(offerApp.wage),
              wageTypeText: _expectedLine(offerApp) != null ? null : offerApp.wageTypeLabel,
              muted: false,
            ),
            const SizedBox(height: 12),
            // [R5.3D.1] 이력은 남는다 — 사라지는 것은 불이익이다.
            const KeepWordsText(
              '수락하면 제안 업무로 확정돼요. 기존 지원은 정리돼요(노쇼 아님).',
              style: TextStyle(fontSize: 13),
            ),
          ] else ...[
            // 무엇을 수락하는지가 맨 위 — 질문만 있고
            //   어느 근무인지가 없어 아래 긴 고지 속에서 찾아야 했다(Pixel 5 10-23).
            _inviteAcceptSummary(offerApp),
            const SizedBox(height: 8),
            const Text('수락하면 근무가 확정돼요.',
                style: TextStyle(fontSize: 13, height: 1.45)),
          ],
          // 수락 전에 **이 약속에 고정된**
          //   근태·급여 기준을 볼 수 있어야 한다. 사업장의 현재 설정이 아니다 —
          //   초대·제안을 보낸 시점의 기준이고, 사업장이 그 뒤에 기준을 바꿔도
          //   이 약속에는 적용되지 않는다. 지원서 문서에 이미 있으므로
          //   사업장 문서를 다시 읽지 않는다.
          // [R7-PAYROLL-POLICY.4B] 기록이 없어도 **그 사실을 말한다** —
          //   아무것도 보여주지 않으면 근로자는 기준이 없는지 화면이 빠뜨린
          //   것인지 알 수 없고, 사업장 현재 설정으로 대신 채우는 것은 금지다.
          // 버튼이 말하는 '동의'의 내용을 기준표보다 먼저,
          //   제목으로 나눠 보인다. 동의 문구는 그대로다(버전 토큰이 문장을 가리킨다).
          const SizedBox(height: 16),
          _acceptDialogSectionTitle('서류 열람 동의'),
          DocumentAccessConsent.inviteCard(item.application.businessName),
          const SizedBox(height: 16),
          _attendancePolicyBlock(offerApp.attendancePolicySnapshot, offerApp),
        ],
      ),
      // [INVITE-ACCEPT-POP] 확인창은 루트 Navigator 에 뜨는데 이 화면은 탭 안의 중첩 Navigator 에 있다 —
      //   `Navigator.pop(context)` 는 탭 Navigator 를 닫으려 해서 버튼이 아무것도 하지 않았다(Pixel 5 10-23).
      actions: _acceptDialogActions(
        cancel: TextButton(
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
          child: const Text('취소'),
        ),
        accept: ElevatedButton(
          // [DU575] 주 행동 = brand 채움 + 흰 글(판정139 §4 544-7 · 같은 카드 수락 단추 DU544 · 동의 창 '동의하기'와 같다).
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.brand),
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
          // [.29-A1] 좁은 폭·큰 글자에서 '동의하 / 고 초대 / 수락' 으로 낱말이 갈렸다 — 띄어쓰기에서만 줄바꿈.
          child: Text(
              TextLayout.keepWords(isOfferAccept ? '동의하고 제안 수락' : '동의하고 초대 수락'),
              semanticsLabel: isOfferAccept ? '동의하고 제안 수락' : '동의하고 초대 수락',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textOnDark)),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    // 진행 표시·중복 탭 방지는 [_acceptInvite] 가 이미 켰다.
    try {
      // [CROSS-DOMAIN-R5.2] 이 건에 대한 동의를 함께 보낸다 — 서버가 CONFIRMED와
      //   같은 트랜잭션에 기록한다. 버전은 방금 보여준 문구의 버전이다.
      await ApiTransport.instance.callRaw(ApiFns.callableAcceptTOInvitation, {
        'applicationId': applicationId,
        'documentAccessConsentGiven': true,
        'documentAccessConsentVersion': DocumentAccessConsent.inviteVersion,
      });
      if (!mounted) return;
      ToastHelper.showSuccess('수락했어요. 근무가 확정됐어요.');
      _loadApplications();
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      // [INVITE-PREACCEPT] 서버가 근로자용 문구와 상태 코드를 준다.
      //   목록을 다시 읽어 카드가 그 상태(동의 필요·확인 대기 등)로
      //   바뀌게 한다 — 근로자가 다음에 무엇을 해야 하는지가 카드에 보인다.
      // [MW-52] 서버 문장이 길다(최저임금 미달 초대 안내) — 기기에서 '요/청해'로 낱말 가운데가 끊겼다.
      // [impl_63] OVERLAP_CHECK_INCOMPLETE — 겹침 확인을 끝내지 못해 수락하지 않았다(확정 0) · 다시 시도 안내.
      ToastHelper.showError(TextLayout.keepWords(inviteAcceptRejectMessageOf(e) ?? adminActionErrorMessage(e, fallback: '수락하지 못했어요.')));
      final details = e.details;
      if (details is Map && details['inviteAcceptReadiness'] != null) {
        _loadApplications();
      }
    } catch (e) {
      if (mounted) ToastHelper.showError('수락하지 못했어요.');
    }
  }

  /// [I9 · impl_18] 확인 창이 먼저 떠도 터치 차단막은 **다음 프레임**에 덮인다 — 같은 프레임의 두 번째 탭이
  ///   창을 하나 더 띄우고 처리까지 한 번 더 갈 수 있다. 첫 await 전에 같은 화면·같은 잠금 묶음을 잠근다.
  Future<void> _declineInvite(String applicationId) => ActionGuard.runVoid(
      // [impl_20] 항목 단위 — 같은 초대의 연타만 막고, 다른 초대의 거절은 서로 막지 않는다(Set 잠금과 같은 단위).
      ActionGuard.ownerKey('myApplications._decliningIds#$applicationId', this),
      () => _declineInviteLocked(applicationId));

  Future<void> _declineInviteLocked(String applicationId) async {
    if (_decliningIds.contains(applicationId)) return;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) { ToastHelper.showError('로그인이 필요합니다.'); return; }

    final confirmed = await DialogHelper.showDeclineInviteConfirm(context);
    if (!confirmed || !mounted) return;

    setState(() => _decliningIds.add(applicationId));
    try {
      // [INVITE-DECLINE-INTENT] 상태를 보여 준 뒤의 명시 거절임을 서버에 알린다.
      await ApiTransport.instance.callRaw(ApiFns.callableDeclineTOInvitation, {'applicationId': applicationId, 'declineIntent': 'EXPLICIT'});
      if (!mounted) return;
      ToastHelper.showInfo('초대를 거절했어요.');
      _loadApplications();
    } on FirebaseFunctionsException catch (e) {
      if (mounted) ToastHelper.showError(adminActionErrorMessage(e, fallback: '거절하지 못했어요.'));
    } catch (e) {
      if (mounted) ToastHelper.showError('거절하지 못했어요.');
    } finally {
      if (mounted) setState(() => _decliningIds.remove(applicationId));
    }
  }

  Future<void> _cancelApplication(String applicationId) async {
    if (_cancellingIds.contains(applicationId)) return;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) { ToastHelper.showError('로그인이 필요합니다.'); return; }

    setState(() => _cancellingIds.add(applicationId));
    try {
      final confirmed = await DialogHelper.showCancelConfirm(
        context,
        title: '지원 취소',
        message: '지원을 취소할까요?',
      );
      if (!confirmed || !mounted) return;

      await _firestoreService.cancelApplication(applicationId, uid);
      if (!mounted) return;
      // [12-06 감사9 A9-05] 결과(성공·이미 거절됨·이미 취소됨·확정돼서 거절)는 서비스가 한 번 말한다.
      //   화면은 상태를 '취소됨'으로 덮어쓰지 않고 다시 읽는다 — 예전엔 '이미 거절된 지원서'(true)도 취소됨으로 바뀌었고,
      //   그 사이 확정돼 거절된 경우(false)도 낡은 '대기' 카드가 남았다.
      unawaited(_loadApplications());
    } catch (e) {
      debugPrint('❌ 지원 취소 오류: $e');
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '지원을 취소하지 못했어요.'));
    } finally {
      if (mounted && _cancellingIds.contains(applicationId)) {
        setState(() => _cancellingIds.remove(applicationId));
      }
    }
  }

  /// [12-07 P7 · DEVICE5 판정 §3] 앞날 확정 근무 본인 취소 — 일자리 상세(ApplyWorkDialog 확정취소)·출근 확인과
  ///   **같은 확인창**(ConfirmCancelDialog)·**같은 서버 호출**(callableCancelConfirmedApplication).
  ///   새 정책 0 — 노쇼 벌점·실근무 차단·본인 여부는 서버 판정 그대로이고, 안내도 서버 결과로만 한다.
  Future<void> _cancelConfirmedApplication(ApplicationModel app) async {
    if (_cancellingIds.contains(app.id)) return;
    final user = Provider.of<UserProvider>(context, listen: false).currentUser;
    if (user == null) { ToastHelper.showError('로그인이 필요합니다.'); return; }

    setState(() => _cancellingIds.add(app.id));
    try {
      final choice = await ConfirmCancelDialog.show(
        context: context,
        workDate: app.workDate,
        workType: app.selectedWorkType,
        timeRange: '${app.startTime} ~ ${app.endTime}',
        businessName: app.businessName,
        currentNoShowCount: user.recentNoShowCount,
        scheduledStartTime: app.startTime,
        now: _now(),
      );
      if (choice != ConfirmCancelResult.proceed || !mounted) return;

      final r = await _firestoreService.cancelConfirmedApplicationWithResult(app.id);
      if (!mounted) return;
      // 어느 경우든(성공·거절·결과 모름) 실제 상태를 다시 읽고, 안내는 한 번.
      await _loadApplications();
      if (!mounted) return;
      if (r.success) {
        if (r.noShowApplied == true) {
          ToastHelper.showWarning('확정이 취소되었습니다. 노쇼 1회가 기록되었습니다.');
        } else {
          ToastHelper.showSuccess('확정이 취소되었습니다');
        }
      } else if (r.outcomeUnknown) {
        ToastHelper.showWarning(r.adminToast);
      } else {
        ToastHelper.showError(r.message);
      }
    } finally {
      if (mounted && _cancellingIds.contains(app.id)) {
        setState(() => _cancellingIds.remove(app.id));
      }
    }
  }

  Future<void> _openContractSign(EmploymentContractModel contract) async {
    if (_isContractSignOpening || !mounted) return;
    setState(() => _isContractSignOpening = true);
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ContractSignScreen(contract: contract, role: 'worker'),
        ),
      );
    } finally {
      if (mounted) setState(() => _isContractSignOpening = false);
    }
    if (!mounted) return;
    await _refreshContracts();
  }

  /// 계약 맵만 다시 읽는다.
  ///
  ///   [R8-P7.3] 실패를 삼키지 않는다 — 실패하면 _contractsFailed 를 세워
  ///   화면이 "계약 없음"이 아니라 "불러오지 못했다"라고 말하게 한다.
  ///   지원 목록 자체는 유효하므로 화면 전체를 오류로 만들지는 않는다.
  Future<void> _refreshContracts() async {
    if (!mounted) return;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) return;
    _contractsLoaded = false;
    try {
      final updated = await _loadContracts(uid, _applications);
      if (!mounted) return;
      setState(() {
        _contractMap = {..._contractMap, ...updated};
        _contractsFailed = false;
      });
    } catch (e) {
      debugPrint('⚠️ 계약 재조회 실패: $e');
      if (!mounted) return;
      setState(() => _contractsFailed = true);
      ToastHelper.showError('계약 정보를 불러오지 못했습니다');
    }
  }

  Future<void> _openReviewDialog(ApplicationModel app, DateTime reviewDate) async {
    if (_reviewDialogOpenIds.contains(app.id)) return;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) return;
    setState(() => _reviewDialogOpenIds.add(app.id));
    try {
      ApiResult<ReviewRequestModel?>? requestRead;
      List<AttendanceModel> attendances = [];
      await Future.wait([
        _reviewService.loadReviewRequest(
          ReviewRequestModel.generateKey(
            businessId: app.businessId,
            workerId: uid,
            year: reviewDate.year,
            month: reviewDate.month,
          ),
        ).then((r) => requestRead = r),
        _firestoreService.getMyMonthlyAttendances(
          userId: uid,
          year: reviewDate.year,
          month: reviewDate.month,
        ).then((a) => attendances = a),
      ]);
      if (!mounted) return;

      // [R6 J14] 요청을 못 읽었으면 폼을 열지 않는다 — 보류 여부를 모른 채 빈 폼을 열지 않는다(null = 요청 없음만).
      if (requestRead case ApiFailure(:final error)) {
        ToastHelper.showWarning(ApiErrorCopy.title(error, subject: '리뷰 요청'));
        return;
      }
      final reviewRequest = requestRead?.valueOrNull;

      // 자격 보류 중이면 빈 폼을 열지 않는다.
      if (reviewRequest?.isEligibilitySuspended == true) {
        ToastHelper.showInfo(MonthlyReviewService.eligibilitySuspendedMessage);
        return;
      }

      final workDaysInMonth = attendances
          .where((a) =>
              a.businessId == app.businessId &&
              (a.isWageConfirmed || a.isWageTransferred))
          .length;

      final result = await showBusinessReviewDialog(
        context,
        reviewerId: uid,
        businessId: app.businessId,
        businessName: app.businessName,
        reviewYear: reviewDate.year,
        reviewMonth: reviewDate.month,
        workDaysInMonth: workDaysInMonth,
        requestId: reviewRequest?.id,
      );
      if (result == true && mounted) {
        final key = MonthlyReviewModel.generateKeyForBusiness(
          businessId: app.businessId,
          reviewerId: uid,
          year: reviewDate.year,
          month: reviewDate.month,
        );
        final reviewRead = await _reviewService.loadReviewById(key);
        if (!mounted) return;
        setState(() {
          switch (reviewRead) {
            case ApiOk(:final value):
              _reviewMap[app.id] = value;
              _reviewUnknownAppIds.remove(app.id);
            case ApiFailure():
              // [R6 J14] 방금 쓴 리뷰를 못 읽었다 — '리뷰 없음'(다시 쓰기)으로 두지 않고 확인 불가로 둔다.
              _reviewUnknownAppIds.add(app.id);
          }
        });
      }
    } catch (e) {
      debugPrint('❌ 리뷰 다이얼로그 오류: $e');
      if (mounted) ToastHelper.showError('리뷰 데이터를 불러오는데 실패했습니다.');
    } finally {
      if (mounted) setState(() => _reviewDialogOpenIds.remove(app.id));
    }
  }
}
