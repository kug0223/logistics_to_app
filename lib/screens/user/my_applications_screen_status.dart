part of 'my_applications_screen.dart';

// 내 지원 화면 — 상태 표시·변경 제안 배너·장기 근무 상태 구역·중간 정산·퇴사 버튼. my_applications_screen.dart 에서 나눔(동작 동일).
extension _MyApplicationsStatus on _MyApplicationsScreenState {
  /// [SYSTEM-INTEGRATION-R2.2] [app]을 함께 받는다 — REJECTED 하나에 관리자 거절과
  /// 근로자의 초대 거절이 같이 들어 있어 상태 값만으로는 라벨을 정할 수 없다.
  _StatusInfo _statusInfo(String status, {ApplicationModel? app}) {
    // [12-06 표시 E] 맥락 이름(계약 미완료 · 초대 거절 · 다른 업무로 확정됨)은 공통 판정 한 곳
    //   StatusPresentations.workerApplicationContext — 공고 상세 '내 지원' 카드와 같은 답.
    //   대기 중 · 계약 진행 중 · 확정 · 지원 종료 · 취소 · 자동 취소 · 근무 초대 · 초대 만료 = 근로자 표 그대로.
    //   [R6-B J31 · A7 §5-10] 모르는 값 = 표 '확인 필요'(check) — 다른 상태로 접지 않는다.
    final p = app != null
        ? StatusPresentations.ofWorkerApplication(app, _now())
        : StatusPresentations.ofApplication(status, audience: StatusAudience.worker);
    return _StatusInfo(label: p.label, color: p.fg, bgColor: p.bg);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // [CROSS-DOMAIN-R5.3E.2] 확정 근무 변경 제안
  //
  //   제안이 왔다고 이 카드의 확정 표시가 바뀌지는 않는다. 근로자가 고르기
  //   전까지 근무는 지금 조건 그대로이고, 카드가 먼저 바뀌면 "이미 변경됐다"로
  //   읽힌다. 그래서 확정 정보는 손대지 않고 아래에 한 줄을 더한다.
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildReassignmentBanner(ApplicationModel app) {
    final p = _reassignProposals
        .where((e) => e.sourceApplicationId == app.id && e.isActionable)
        .firstOrNull;
    if (p == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        onTap: () => _openReassignmentSheet(p),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: AppColors.brandSurface,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(Icons.swap_horiz,
                  size: ResponsiveHelper.iconSize(context, 18),
                  color: AppColors.brand),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '근무 변경 제안이 왔어요 · 확인 전까지 지금 근무 그대로예요',
                  style: ResponsiveHelper.smallStyle(context,
                      color: AppColors.brand),
                ),
              ),
              Icon(Icons.chevron_right,
                  size: ResponsiveHelper.iconSize(context, 18),
                  color: AppColors.brand),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openReassignmentSheet(ConfirmedReassignmentProposal p) async {
    final decision = await ConfirmedReassignmentSheet.decide(context, p);
    if (!mounted || decision == ReassignmentDecision.dismissed) return;
    // [12-06 감사2 F5] 결과 모름 — 성공이라 말하지 않고 서버 상태로 다시 읽는다(서비스가 이미 안내했다).
    if (decision != ReassignmentDecision.unknown) {
      ToastHelper.showSuccess(decision == ReassignmentDecision.changed
          ? '변경된 근무로 확정됐습니다.'
          : '기존 근무 조건을 유지합니다.');
    }
    await _loadReassignProposals();
    if (!mounted) return;
    await _loadApplications();
  }

  Future<void> _loadReassignProposals() async {
    final gen = ++_proposalsGen;
    try {
      final list = await PerfLog.timed('PERF_SCREEN.call', 'myApplications/proposals', () => ConfirmedReassignmentService.instance.myProposals());
      if (!mounted || gen != _proposalsGen) return;
      setState(() => _reassignProposals = list);
    } catch (e) { // err-ok: J14 직전 목록 유지(제안 없음으로 바꾸지 않음) + 못 읽었다는 안내 — 지원 목록 본문은 그대로
      // 못 읽은 것을 "제안 없음"으로 바꾸지 않는다 — 직전 목록을 유지하고, 새로 확인하지 못했다고 말한다.
      debugPrint('[R5.3E.2] 변경 제안 조회 실패: $e');
      if (!mounted || gen != _proposalsGen) return;
      final err = ApiError.from(e);
      if (!err.isSessionChanged) ToastHelper.showWarning(ApiErrorCopy.title(err, subject: '근무 변경 제안'));
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 장기 공고 전용 섹션 — 기존 로직 그대로 유지
  // ═══════════════════════════════════════════════════════════════════════════

  /// [12-06 N3 · 실기기2] 장기 카드 배너가 '계약 기간이 끝났어요'를 말하는가 — 카드 맥락 줄이 같은 사실을 다시 말하지 않게
  ///   두 곳이 이 판정 하나를 쓴다(가드: test/my_applications_contract_ended_once_test.dart).
  bool _showsContractEndedBanner(ApplicationModel app) =>
      app.resignStatus == null &&
      app.terminationStatus == null &&
      renewalDecisionStateOf(app, _now()) == RenewalDecisionState.expired;

  Widget _buildLongTermStatusSection(ApplicationModel app) {
    final resignStatus      = app.resignStatus;
    final terminationStatus = app.terminationStatus;
    if (resignStatus == null && terminationStatus == null) {
      // [12-06 FSM P4 · 판정 FSM_policy_bundle_decision_1 P4] 기간이 끝났는데 연장·종료가 정해지지 않은 관계 —
      //   관계는 아직 정리되지 않았다(퇴사 신청·확정 미지급분 정산은 그대로 열려 있다). 그 사실을 말한다.
      if (_showsContractEndedBanner(app)) {
        return _longTermBanner(Icons.event_busy_outlined, AppColors.infoDark, AppColors.infoBg,
            '계약 기간이 끝났어요 · 연장 여부를 사업장이 정하는 중이에요');
      }
      return const SizedBox.shrink();
    }

    final banners = <Widget>[];
    // [12-06 표시 2] 퇴사·해지 날짜 = KST 달력일(기기 시간대 무관)
    String mdFmt(DateTime d) => Kst.format(d, 'MM.dd');

    if (resignStatus != null) {
      final (icon, color, bgColor, label) = switch (resignStatus) {
        'PENDING' => ( // presentation-ok: J31 날짜·사유 포함 안내 문장(보존) · 색 = 퇴사·해지 표(J32)
            Icons.exit_to_app_outlined, StatusPresentations.ofResign(resignStatus).fg, StatusPresentations.ofResign(resignStatus).bg,
            // [U5 · 판정302 §3 · 12-05] 언제 처리되는지 — 관리자 카드·장기 관리 대화상자와 같은 자동 승인 판정(D+3 · 소급 제외).
            '${app.resignRequestDate != null ? '퇴사 신청 중 · 희망일 ${mdFmt(app.resignRequestDate!)}' : '퇴사 신청 중'}'
                ' · ${ResignAutoApproval.of(requestedAt: app.resignRequestedAt, requestDate: app.resignRequestDate, now: _now()).workerDetailText}',
          ),
        'APPROVED' || 'AUTO_APPROVED' => ( // presentation-ok: J31 날짜·사유 포함 안내 문장(보존) · 색 = 퇴사·해지 표(J32)
            Icons.check_circle_outline, StatusPresentations.ofResign(resignStatus).fg, StatusPresentations.ofResign(resignStatus).bg,
            app.actualResignDate != null
                ? '퇴사 확정 · ${mdFmt(app.actualResignDate!)}'
                : '퇴사 확정',
          ),
        'REJECTED' => ( // presentation-ok: J31 날짜·사유 포함 안내 문장(보존) · 색 = 퇴사·해지 표(J32) — 퇴사 거절 error → neutral(A7 §5-19)
            Icons.cancel_outlined, StatusPresentations.ofResign(resignStatus).fg, StatusPresentations.ofResign(resignStatus).bg,
            app.resignRejectReason?.isNotEmpty == true
                ? '퇴사 신청 거절 · ${app.resignRejectReason}'
                : '퇴사 신청이 거절되었습니다',
          ),
        _ => (Icons.info_outline, AppColors.grey600, AppColors.grey100, '퇴사 신청 처리 중'),
      };
      banners.add(_longTermBanner(icon, color, bgColor, label));
    }

    if (terminationStatus != null) {
      final (icon, color, bgColor, label) = switch (terminationStatus) {
        'PENDING' => ( // presentation-ok: J31 날짜·사유 포함 안내 문장(보존) · 색 = 퇴사·해지 표(J32)
            Icons.warning_amber_outlined, StatusPresentations.ofResign(terminationStatus).fg, StatusPresentations.ofResign(terminationStatus).bg,
            app.terminationReason?.isNotEmpty == true
                ? '계약해지 요청 수신 · ${app.terminationReason}'
                : '계약해지 요청이 접수되었습니다',
          ),
        'APPROVED' || 'AUTO_APPROVED' => ( // presentation-ok: J31 날짜·사유 포함 안내 문장(보존) · 색 = 퇴사·해지 표(J32) — 해지 완료 info → success(A7 §5-19)
            Icons.assignment_turned_in_outlined, StatusPresentations.ofResign(terminationStatus).fg, StatusPresentations.ofResign(terminationStatus).bg,
            app.terminationEffectiveDate != null
                ? '계약해지 완료 · ${mdFmt(app.terminationEffectiveDate!)}'
                : '계약해지 완료',
          ),
        'REJECTED' => ( // presentation-ok: J31 날짜·사유 포함 안내 문장(보존) · 색 = 퇴사·해지 표(J32)
            Icons.block_outlined, StatusPresentations.ofResign(terminationStatus).fg, StatusPresentations.ofResign(terminationStatus).bg,
            app.terminationRejectReason?.isNotEmpty == true
                ? '계약해지 거절 · ${app.terminationRejectReason}'
                : '계약해지 거절 처리됨',
          ),
        _ => (Icons.info_outline, AppColors.grey600, AppColors.grey100, '계약해지 처리 중'),
      };
      banners.add(_longTermBanner(icon, color, bgColor, label));
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: banners);
  }

  Widget _longTermBanner(
    IconData icon, Color color, Color bgColor, String label,
  ) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ),
      ]),
    );
  }

  Widget _buildInterimSettlementButton(ApplicationModel app) {
    return Container(
      margin: const EdgeInsets.only(top: 6),
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: () async {
          final requested = await Navigator.push<bool>(
            context,
            MaterialPageRoute(
              builder: (_) => InterimSettlementRequestScreen(app: app),
            ),
          );
          if (requested == true && mounted) _loadApplications();
        },
        icon: const Icon(Icons.account_balance_wallet_outlined, size: 15),
        label: const Text('중간정산 요청', style: TextStyle(fontSize: 13)),
        style: OutlinedButton.styleFrom(
          // [DU575] 일반 실행 진입 = brand 외곽선 · brand 글 · 중립 면(판정139 §4 544-2 · teal 식별색 제거 · 이 한 단추).
          foregroundColor: AppColors.brand,
          side: const BorderSide(color: AppColors.brand),
          padding: const EdgeInsets.symmetric(vertical: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }

  Widget _buildResignButton(ApplicationModel app) {
    final isRejected = app.resignStatus == 'REJECTED';
    return Container(
      margin: const EdgeInsets.only(top: 6),
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: () async {
          final allApps = _applications.map((a) => a.application).toList();
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => LongTermWorkManagementDialog(
              applications: allApps,
              onChanged: _loadApplications,
            ),
          );
        },
        icon: const Icon(Icons.logout_outlined, size: 15),
        label: Text(
          // presentation-ok: 버튼 행동 문구(반려 뒤 다시 신청) — 상태 이름이 아니다
          isRejected ? '퇴사 재신청' : '퇴사 신청',
          style: const TextStyle(fontSize: 13),
        ),
        // [DU544] 관리 창을 여는 진입이라 중립(감사114 §6) — 빨강은 최종 확인에서만.
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textSecondary,
          side: const BorderSide(color: AppColors.border),
          padding: const EdgeInsets.symmetric(vertical: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 액션 핸들러 — 비즈니스 로직 변경 없음
  // ═══════════════════════════════════════════════════════════════════════════
}
