part of 'payroll_payment_dashboard_screen.dart';

// 급여 지급 현황 — 근무자 급여 상세 화면·사유/메모 입력 창·계좌 확인 시트(본 파일에서 옮김 · 동작 그대로)

// ─── 급여 상세 화면 (공용 — 미이체/부분이체/이체완료 모두 사용) ─────────
/// [impl_40 · AUD-4 H7] 주급 근무자 상세의 주차 — 대시보드 칩(`_calcWeekRanges` = `weeksOfMonth`)과 **같은 helper**.
///   가장 이른 근무일(KST)의 주. 예전: '1일 이전 월요일'부터 세어(subtract · 1380행이 금지한 방식) 칩보다 1주차 컸고,
///   기기 시간대 날짜를 썼다(UTC 기기에서 D-1).
({String weekLabel, String rangeLabel}) workerPayWeekInfo(Iterable<DateTime> workDates) {
  final first = workDates.reduce((a, b) => a.isBefore(b) ? a : b);
  final w = PayslipPeriodHelper.weekOfWorkDate(first);
  final s = w.start;
  final e = w.end;
  return (
    weekLabel: '${w.month}월 ${w.weekNo}주차',
    rangeLabel: '${w.weekNo}주차 · ${s.month}/${s.day} ~ ${e.month}/${e.day}',
  );
}

/// [impl_40] 시험용 진입 — 화면 자체는 private 이다(대시보드 3곳이 push).
@visibleForTesting
Widget debugWorkerPayDetailScreen({
  required String workerName,
  required List<AttendanceModel> records,
  required String businessId,
  String? bankInfo,
}) =>
    _WorkerPayDetailScreen(workerName: workerName, records: records, businessId: businessId, bankInfo: bankInfo);

class _WorkerPayDetailScreen extends StatefulWidget {
  final String workerName;
  final List<AttendanceModel> records;
  final String? bankInfo;

  /// [CROSS-DOMAIN-R5.1F.3] 진입 시점 bool 대신 **대상 사업장 id**를 받는다.
  ///
  /// 예전에는 호출부가 계산한 `canCancelTransfer` bool을 그대로 들고 있었다.
  /// 그러면 이 화면에 머무는 동안 권한이 회수돼도 버튼이 남고, bool 하나로는
  /// "검증된 허용"과 "마지막으로 봤을 때 허용"이 구분되지 않는다.
  /// 여기서 현재 권한을 직접 본다 — 판정하는 자리가 하나다.
  final String businessId;

  const _WorkerPayDetailScreen({
    required this.workerName,
    required this.records,
    required this.businessId,
    this.bankInfo,
  });

  @override
  State<_WorkerPayDetailScreen> createState() => _WorkerPayDetailScreenState();
}

class _WorkerPayDetailScreenState extends State<_WorkerPayDetailScreen> {
  bool _deductionExpanded = false;
  bool _isCancelling = false;
  final _payService = PayrollPaymentService();

  // [CROSS-DOMAIN-R5.1F.3] 이 화면이 열려 있는 동안만 대상 사업장을 구독한다.
  VoidCallback? _releasePermsWatch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _releasePermsWatch = context
          .read<UserProvider>()
          .watchBusinessPermissions(widget.businessId);
    });
  }

  @override
  void dispose() {
    _releasePermsWatch?.call();
    super.dispose();
  }

  /// [CROSS-DOMAIN-R5.1F.3] 이체 취소 권한 — 네 상태를 구분한다.
  ///
  /// canonical invariant: `canManageWage && canCancelTransfer`
  /// (서버 `callableCancelTransfer`가 두 권한을 차례로 검증한다.)
  /// 확인하지 못한 상태(unknown/error)에서는 **허용하지 않는다** — 예전 값이
  /// 남아 있어도 그것으로 금전 mutation을 열지 않는다.
  PermissionCheck _cancelCheck(BuildContext ctx) =>
      // [R6 J25·J23] Perm.cancelTransfer = 급여 AND 이체취소 · 사장 목록 밖 = 모름 · 읽기 실패 = 확인 실패.
      AdminPermissions.fromUserProvider(ctx.watch<UserProvider>()).check(Perm.cancelTransfer, widget.businessId);

  Future<void> _cancelTransfer(AttendanceModel r) async {
    // [P12] 첫 await(사유 창) 전에 잠근다 — 예전에는 창을 닫은 뒤에야 잠가서, 창이 뜨기 전 연타로 취소 창이
    //   두 번 열리고 취소가 두 번 나갈 수 있었다(버튼 비활성도 잠근 뒤에야 걸렸다). 닫으면 finally 가 푼다.
    if (_isCancelling) return;
    setState(() => _isCancelling = true);
    try {
    final note = await DialogHelper.showTextInput(
      context,
      title: '이체 완료 처리 취소', // [5C.2-P2] CANCEL 용어 통일
      message: '이체 완료 처리 상태를 미이체로 되돌립니다.\n실제 은행 이체는 취소되지 않습니다.',
      hintText: '예) 잘못된 금액으로 이체, 계좌 오입력 등',
      maxLength: 200,
      maxLines: 2,
      confirmText: '취소 처리',
      cancelText: '닫기',
      confirmColor: AppColors.error,
      icon: Icons.undo_outlined,
      iconColor: AppColors.error,
      validator: (v) => v != null && v.trim().isNotEmpty,
    );
    if (note == null || note.trim().isEmpty || !mounted) return;
    // [CROSS-DOMAIN-R5.1F.3] 확인 직전에 한 번 더 — 다이얼로그를 띄운 사이에
    //   권한이 회수됐을 수 있다. 검증된 허용이 아니면 보내지 않는다.
    final again = AdminPermissions.fromUserProvider(context.read<UserProvider>()).check(Perm.cancelTransfer, widget.businessId);
    if (again != PermissionCheck.allowed) {
      ToastHelper.showWarning(again == PermissionCheck.denied ? '이체 취소 권한이 없습니다.' : '이체 취소 권한을 확인하지 못했습니다.');
      return;
    }

      await _payService.cancelTransfer(
        attendanceId: r.id,
        businessId: r.businessId,
        cancelNote: note,
      );
      if (!mounted) return;
      ToastHelper.showSuccess('이체 완료 처리가 취소되었습니다.');
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      debugPrint('❌ 이체 완료 취소 실패: $e');
      ToastHelper.showError(adminActionErrorMessage(e, fallback: transferCancelFailedMessage)); // [impl_59] 예외 문자열 0
    } finally {
      if (mounted) setState(() => _isCancelling = false);
    }
  }

  static const _weekdays = ['월', '화', '수', '목', '금', '토', '일'];

  String _payTypeLabel(String? type) => switch (type) {
    'monthly'               => '월급',
    'weekly'                => '주급',
    'same_day' || 'next_day' => '일급',
    _                       => '',
  };

  // 주급 주차 + 날짜 범위 계산
  // 예: records의 workDate 중 가장 이른 날의 월요일~일요일을 기준으로
  //     해당 월의 몇 주차인지와 MM/DD ~ MM/DD 범위를 반환
  ({String weekLabel, String rangeLabel})? _weekInfo() {
    final isWeekly = widget.records.any((r) => r.wageDetail?.payScheduleType == 'weekly');
    if (!isWeekly) return null;

    return workerPayWeekInfo(widget.records.map((r) => r.workDate));
  }

  Widget _buildDeductionSection(BuildContext context, List<AttendanceModel> records) {
    // 전체 records의 공제 합산
    final nationalPension = records.fold(0, (a, r) => a + (r.wageDetail?.nationalPensionDeduction ?? 0));
    final healthInsurance = records.fold(0, (a, r) => a + (r.wageDetail?.healthInsuranceDeduction ?? 0));
    final ltcInsurance    = records.fold(0, (a, r) => a + (r.wageDetail?.ltcInsuranceDeduction ?? 0));
    final employment      = records.fold(0, (a, r) => a + (r.wageDetail?.employmentInsuranceDeduction ?? 0));
    final incomeTax       = records.fold(0, (a, r) => a + (r.wageDetail?.incomeTaxDeduction ?? 0));
    final retroactive     = records.fold(0, (a, r) => a + (r.wageDetail?.retroactiveDeduction ?? 0));
    final manualDeduction = records.fold(0, (a, r) => a + (r.wageDetail?.deductionAmount ?? 0));
    final totalDeduction  = nationalPension + healthInsurance + ltcInsurance +
                            employment + incomeTax + retroactive + manualDeduction;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() => _deductionExpanded = !_deductionExpanded),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              const Icon(Icons.remove_circle_outline, size: 13, color: AppColors.grey400),
              const SizedBox(width: 5),
              RichText(
                textScaler: MediaQuery.textScalerOf(context), // [SCALE-BALANCE.34] RichText 는 배율을 스스로 받지 않는다
                text: TextSpan(
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
                  children: [
                    const TextSpan(text: '공제  '),
                    TextSpan(
                      text: totalDeduction > 0
                          ? FormatHelper.formatWage(totalDeduction)
                          : '없음',
                      style: TextStyle(
                        color: totalDeduction > 0 ? AppColors.grey800 : AppColors.grey400,
                        fontWeight: totalDeduction > 0 ? FontWeight.w700 : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                _deductionExpanded ? Icons.expand_less : Icons.expand_more,
                size: 16,
                color: AppColors.grey400,
              ),
            ]),
          ),
        ),
        if (_deductionExpanded) ...[
          const SizedBox(height: 6),
          if (totalDeduction == 0)
            Padding(
              padding: const EdgeInsets.only(left: 18, bottom: 4),
              child: Text('공제 없음',
                  style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400)),
            )
          else ...[
            _deductRow(context, '국민연금', nationalPension),
            _deductRow(context, '건강보험', healthInsurance),
            _deductRow(context, '장기요양', ltcInsurance),
            _deductRow(context, '고용보험', employment),
            _deductRow(context, '소득세',   incomeTax),
            if (retroactive > 0) _deductRow(context, '소급공제', retroactive),
            if (manualDeduction > 0) _deductRow(context, '추가공제', manualDeduction),
          ],
        ],
      ],
    );
  }

  Widget _deductRow(BuildContext context, String label, int amount) {
    if (amount == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 3, left: 18),
      child: Row(children: [
        SizedBox(
          width: 60,
          child: Text(label,
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500)),
        ),
        Text('- ${FormatHelper.formatWage(amount)}',
            style: ResponsiveHelper.tinyStyle(context,
                color: AppColors.error, fontWeight: FontWeight.w500)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final records    = widget.records;
    final workerName = widget.workerName;
    final weekInfo   = _weekInfo();
    final dueDate    = records.map((r) => r.paymentDueDate).whereType<DateTime>().firstOrNull;
    final titleSuffix = weekInfo != null
        ? weekInfo.weekLabel
        // 지급 예정일 instant → KST 달력 월(경계 시각에 기기 월로 읽지 않는다)
        : (dueDate != null ? '${FormatHelper.toKstDate(dueDate).month}월' : '');

    final totalNet    = records.fold(0, (a, r) => a + (r.wageDetail?.effectiveNetWage ?? 0));
    final xferRecs    = records.where((r) => r.wageStatus == AttendanceModel.wageTransferred).toList();
    final pendRecs    = records.where((r) => r.wageStatus != AttendanceModel.wageTransferred).toList();
    final transferred = xferRecs.fold(0, (a, r) => a + (r.wageDetail?.effectiveNetWage ?? 0));
    final pending     = totalNet - transferred;
    final isPartial   = xferRecs.isNotEmpty && pendRecs.isNotEmpty;

    final totalMinutes = records.fold(0, (a, r) => a + (r.wageDetail?.workMinutes ?? 0));

    // 섹션 구분: 부분이체일 때 이체완료/잔여 그룹으로 나눔, 아니면 평탄 목록
    // 아이템 타입: String(섹션 헤더) | AttendanceModel(기록 카드)
    final List<dynamic> items;
    if (isPartial) {
      items = [
        '이체완료 ${xferRecs.length}건',
        ...xferRecs,
        '잔여 ${pendRecs.length}건',
        ...pendRecs,
      ];
    } else {
      items = [...records];
    }

    // PATCH-5 (ADMIN-DESIGN-7): Scaffold → AppPageScaffold (수동 AppBar/back 제거)
    return AppPageScaffold(
      title: '$workerName · $titleSuffix',
      body: Column(children: [
        // ── 요약 헤더
        Container(
          color: AppColors.surface,
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 상태 배지
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: isPartial
                      ? AppColors.tealBg
                      : (xferRecs.isEmpty ? AppColors.warningBg : AppColors.successBg),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isPartial ? '부분이체' : (xferRecs.isEmpty ? '미이체' : '이체완료'),
                  style: ResponsiveHelper.smallStyle(context,
                      color: isPartial
                          ? AppColors.teal
                          : (xferRecs.isEmpty ? AppColors.warningDark : AppColors.successDark),
                      fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 14),
              // 총액
              Text(
                FormatHelper.formatWage(totalNet),
                style: ResponsiveHelper.titleStyle(context,
                    color: pending > 0 ? AppColors.warningDark : AppColors.successDark)
                    .copyWith(fontSize: 30, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                isPartial ? '실수령 합계 (중간정산 포함)' : '실수령 합계',
                style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
              ),
              // 부분이체일 때만 이체/잔여 분리 표시
              if (isPartial) ...[
                const SizedBox(height: 10),
                // 좁은 폭·큰 글자에서 '잔여' 금액이 밖으로 밀려 안 보였다 — 두 조각을 줄바꿈 가능한 Wrap 으로
                //   (각 조각 안의 점·금액은 붙여 둔다 · 금액을 말줄임하지 않는다).
                Wrap(spacing: 14, runSpacing: 4, children: [
                  Text.rich(TextSpan(children: [
                    const WidgetSpan(alignment: PlaceholderAlignment.middle,
                        child: Icon(Icons.circle, size: 7, color: AppColors.success)),
                    TextSpan(text: ' 이체 ${FormatHelper.formatWage(transferred)}'),
                  ]), style: ResponsiveHelper.smallStyle(context,
                      color: AppColors.successDark, fontWeight: FontWeight.w600)),
                  Text.rich(TextSpan(children: [
                    const WidgetSpan(alignment: PlaceholderAlignment.middle,
                        child: Icon(Icons.circle, size: 7, color: AppColors.warning)),
                    TextSpan(text: ' 잔여 ${FormatHelper.formatWage(pending)}'),
                  ]), style: ResponsiveHelper.smallStyle(context,
                      color: AppColors.warningDark, fontWeight: FontWeight.w600)),
                ]),
              ],
              const SizedBox(height: 14),
              // 통계 한 줄 (• 구분자)
              Text(
                [
                  '${records.length}일 근무',
                  '${totalMinutes ~/ 60}h',
                  if (weekInfo != null) weekInfo.rangeLabel,
                ].join('  •  '),
                style: ResponsiveHelper.bodyStyle(context, color: AppColors.grey700),
              ),
              // 계좌 정보
              if (widget.bankInfo != null) ...[
                const SizedBox(height: 6),
                Row(children: [
                  const Icon(Icons.account_balance_outlined, size: 13, color: AppColors.grey500),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(widget.bankInfo!,
                        style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700),
                        overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: widget.bankInfo!));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('계좌번호가 복사되었습니다'),
                          duration: Duration(seconds: 1),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                    child: const Icon(Icons.copy, size: 14, color: AppColors.grey500),
                  ),
                ]),
              ],
              // 공제 내역 접기/펼치기
              const SizedBox(height: 14),
              _buildDeductionSection(context, records),
            ],
          ),
        ),
        const Divider(height: 1, color: AppColors.grey100),

        // ── 레코드 목록 (섹션 헤더 포함)
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(
              16, 16, 16,
              24 + MediaQuery.of(context).padding.bottom,
            ),
            itemCount: items.length,
            itemBuilder: (ctx, i) {
              final item = items[i];

              // 섹션 헤더
              if (item is String) {
                final isXferSection = item.startsWith('이체완료');
                return Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 8),
                  child: Row(children: [
                    Container(
                      width: 3, height: 14,
                      decoration: BoxDecoration(
                        color: isXferSection ? AppColors.success : AppColors.warning,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(item,
                        style: ResponsiveHelper.smallStyle(ctx,
                            color: isXferSection ? AppColors.successDark : AppColors.warningDark,
                            fontWeight: FontWeight.w700)),
                  ]),
                );
              }

              // 기록 카드
              final r      = item as AttendanceModel;
              final wd     = r.wageDetail;
              final net    = wd?.effectiveNetWage ?? 0;
              final isXfer = r.wageStatus == AttendanceModel.wageTransferred;
              // workDate = KST 자정 instant — KST 달력으로 읽는다(UTC 기기에서 D-1 이던 것). 요일도 같은 날짜로.
              final d      = FormatHelper.toKstDate(r.workDate);
              final dayLabel   = '${d.month}/${d.day} (${_weekdays[(d.weekday - 1) % 7]})';
              final minutes    = wd?.workMinutes ?? 0;
              final payLabel   = _payTypeLabel(wd?.payScheduleType);
              final xferDate   = r.transferDate;

              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isXfer ? AppColors.successBg : AppColors.grey200),
                  boxShadow: [BoxShadow(
                    color: AppColors.shadow04,
                    blurRadius: 6, offset: const Offset(0, 2))],
                ),
                // 고정 76칸 + 제약 없는 금액 열이 320@2.0 에서 넘쳤고(가운데 열 폭 0), 1.0 에서도 '12/31 (수)'가
                //   숫자 중간에서 줄바꿈됐다. 폭이 모자라거나 글자가 크면 위아래로 쌓는다(금액·날짜를 자르지 않는다 ·
                //   payroll_worker_detail_screen 근무 카드와 같은 원칙).
                child: LayoutBuilder(builder: (lctx, c) {
                  final dateBlock = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(dayLabel,
                              style: ResponsiveHelper.bodyStyle(ctx,
                                  fontWeight: FontWeight.w600)),
                          if (r.workType.isNotEmpty)
                            Text(r.workType,
                                style: ResponsiveHelper.smallStyle(ctx,
                                    color: AppColors.grey600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                          if (payLabel.isNotEmpty)
                            Container(
                              margin: const EdgeInsets.only(top: 4),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppColors.grey100,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(payLabel,
                                  style: ResponsiveHelper.tinyStyle(ctx,
                                      color: AppColors.grey600,
                                      fontWeight: FontWeight.w600)),
                            ),
                        ],
                      );
                  final infoBlock = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (r.businessName.isNotEmpty)
                            Text(r.businessName,
                                style: ResponsiveHelper.smallStyle(ctx,
                                    color: AppColors.grey600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                          if (r.checkIn != null && r.checkOut != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text('${r.checkIn} ~ ${r.checkOut}',
                                  style: ResponsiveHelper.smallStyle(ctx,
                                      color: AppColors.grey700)),
                            ),
                          if (wd != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text('실근무 ${minutes ~/ 60}h ${minutes % 60}m',
                                  style: ResponsiveHelper.smallStyle(ctx,
                                      color: AppColors.grey500)),
                            ),
                        ],
                      );
                  final amountBlock = Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(net > 0 ? FormatHelper.formatWage(net) : '-',
                            style: ResponsiveHelper.subtitleStyle(ctx,
                                fontWeight: FontWeight.w700,
                                color: isXfer
                                    ? AppColors.successDark
                                    : AppColors.grey800)
                                .copyWith(fontSize: 17)),
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: isXfer ? AppColors.successBg : AppColors.warningBg,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(isXfer ? '이체완료' : '잔여',
                              style: ResponsiveHelper.tinyStyle(ctx,
                                  color: isXfer
                                      ? AppColors.successDark
                                      : AppColors.warningDark,
                                  fontWeight: FontWeight.w600)),
                        ),
                        if (isXfer && xferDate != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            // 이체 시각 → KST 날짜(00–09시 이체가 D-1 로 보이던 것)
                            '${FormatHelper.toKstDate(xferDate).month}/${FormatHelper.toKstDate(xferDate).day} 이체',
                            style: ResponsiveHelper.tinyStyle(ctx,
                                color: AppColors.grey400),
                          ),
                        ],
                        // 중간정산 처리된 이체는 개별 취소 불가 (r.isFromInterimSettlement)
                        // [CROSS-DOMAIN-R5.1F.3] 권한은 지금 값으로 본다.
                        //   allowed만 CTA — denied는 아무것도 없고,
                        //   unknown/error는 이유를 말하되 누르게 하지 않는다.
                        if (isXfer && !r.isFromInterimSettlement) ...[
                          if (_cancelCheck(ctx) == PermissionCheck.allowed) ...[
                            const SizedBox(height: 6),
                            GestureDetector(
                              onTap: _isCancelling ? null : () => _cancelTransfer(r),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  border: Border.all(color: AppColors.border),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text('이체 취소',
                                    style: ResponsiveHelper.tinyStyle(ctx,
                                        color: AppColors.textSecondary,
                                        fontWeight: FontWeight.w600)),
                              ),
                            ),
                          ] else if (_cancelCheck(ctx) == PermissionCheck.unknown ||
                              _cancelCheck(ctx) == PermissionCheck.error) ...[
                            const SizedBox(height: 6),
                            // [CROSS-DOMAIN-R5.1F.4] 확인 실패는 terminal이다 —
                            //   기다린다고 저절로 낫지 않으므로 다시 붙일
                            //   방법을 준다. 자동 반복도 타이머도 없다.
                            GestureDetector(
                              onTap: () => ctx
                                  .read<UserProvider>()
                                  .retryBusinessPermissionWatch(widget.businessId),
                              child: Text('권한 정보를 확인하지 못했습니다 · 다시 확인',
                                  style: ResponsiveHelper.tinyStyle(ctx,
                                      color: AppColors.grey500)),
                            ),
                          ],
                        ],
                      ],
                    );
                  final stacked = MediaQuery.textScalerOf(lctx).scale(1) > 1.15 || c.maxWidth < 300;
                  if (!stacked) {
                    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      ConstrainedBox(constraints: const BoxConstraints(minWidth: 76, maxWidth: 120), child: dateBlock),
                      const SizedBox(width: 10),
                      Expanded(child: infoBlock),
                      const SizedBox(width: 8),
                      amountBlock,
                    ]);
                  }
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    dateBlock,
                    const SizedBox(height: 6),
                    infoBlock,
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: amountBlock),
                  ]);
                }),
              );
            },
          ),
        ),
      ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// FC-PAY-01/02 — 거절 사유 입력 다이얼로그
// AlertDialog + TextEditingController 소유권: State가 직접 소유·해제
// ══════════════════════════════════════════════════════════════════════════════
class _RejectReasonDialog extends StatefulWidget {
  final String title;
  final String hintText;
  const _RejectReasonDialog({
    required this.title,
    this.hintText = '거절 사유를 입력하세요',
  });

  @override
  State<_RejectReasonDialog> createState() => _RejectReasonDialogState();
}

class _RejectReasonDialogState extends State<_RejectReasonDialog> {
  final _ctrl = TextEditingController();

  // PATCH-7.1 (ADMIN-DESIGN-10.1): GAP-REJECT-VALIDATION-01 closure
  // caller의 reason.isEmpty guard는 defensive correctness 계층으로 그대로 유지.
  bool get _isValid => _ctrl.text.trim().isNotEmpty;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  // PATCH-7 (ADMIN-DESIGN-10): raw AlertDialog → StyledDialog
  // - AlertDialog 기본 스타일 → canonical modal surface (white bg, radius 24)
  // - DialogFocusSafeArea 자동 적용 (StyledDialog 내부)
  // - result contract (String?), autofocus, caller mutation 100% 보존
  // - showCloseButton: false — 기존 AlertDialog에 X 버튼 없었으므로 미추가
  @override
  Widget build(BuildContext context) {
    return StyledDialog(
      title: widget.title,
      icon: Icons.cancel_outlined,
      headerColor: AppColors.error,
      showCloseButton: false,
      content: TextField(
        controller: _ctrl,
        decoration: InputDecoration(hintText: widget.hintText),
        autofocus: true,
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        OutlinedButton(
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context);
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.grey600,
            side: BorderSide(color: AppColors.grey300),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          child: const Text('취소'),
        ),
        ElevatedButton(
          onPressed: _isValid
              ? () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  Navigator.pop(context, _ctrl.text.trim());
                }
              : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.errorDark,
            foregroundColor: AppColors.textOnDark,
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          child: const Text('거절'),
        ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// FC-PAY-03 — 이체 메모 입력 다이얼로그
// DialogFocusSafeArea + TextEditingController 소유권: State가 직접 소유·해제
// ══════════════════════════════════════════════════════════════════════════════
class _TransferNoteDialog extends StatefulWidget {
  final String initialNote;
  const _TransferNoteDialog({this.initialNote = ''});

  @override
  State<_TransferNoteDialog> createState() => _TransferNoteDialogState();
}

class _TransferNoteDialogState extends State<_TransferNoteDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialNote);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  // PATCH-8 (ADMIN-DESIGN-11): raw Dialog + LinearGradient header → StyledDialog
  // - gradient header 제거 → canonical neutral modal surface
  // - DialogFocusSafeArea StyledDialog 내부로 이동 (동일 보호)
  // - result contract 보존: '' = 건너뛰기(wrapper→null), trim = 확인, null = system back
  // - NOTE_REQUIRED_POLICY = OPTIONAL (선택 입력), 'barrierDismissible = false' 유지
  // - showCloseButton: false — 기존 Dialog에 X 없었으므로 미추가
  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).primaryColor;
    return StyledDialog(
      title: '이체 메모',
      subtitle: '선택 입력',
      icon: Icons.edit_note_rounded,
      showCloseButton: false,
      content: Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: AppColors.shadow05,
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: TextField(
          controller: _ctrl,
          autofocus: true,
          maxLines: 3,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context, v.trim());
          },
          style: ResponsiveHelper.bodyStyle(context),
          decoration: InputDecoration(
            hintText: widget.initialNote.isNotEmpty
                ? '이전: ${widget.initialNote}'
                : '이체 번호, 참고사항 등 자유롭게 입력',
            hintStyle: ResponsiveHelper.smallStyle(context,
                color: AppColors.grey400),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.all(14),
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context, '');
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.grey600,
            side: BorderSide(color: AppColors.grey300),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          child: const Text('건너뛰기'),
        ),
        ElevatedButton(
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.pop(context, _ctrl.text.trim());
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: primaryColor,
            foregroundColor: AppColors.textOnDark,
            elevation: 0,
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          child: const Text('확인'),
        ),
      ],
    );
  }
}

/// [PII-DOC-R1.6.1A] 지급 문맥의 통장사본 확인 시트.
///
///   여기서 하는 판단은 "이 통장사본이 지금 등록된 계좌의 것인가" 하나다.
///   지원자 확정도, 공고 상태도, 신분증도 이 자리에 오지 않는다.
///
///   금융기관이 계좌를 검증했다는 뜻이 아니다 — 사람이 원본을 봤다는
///   기록일 뿐이고, 자동 판정(bankbookMatchStatus)은 그대로 남는다.
class _PayrollBankReviewSheet extends StatelessWidget {
  const _PayrollBankReviewSheet({
    required this.workerName,
    required this.imageUrl,
    required this.readiness,
  });

  final String workerName;
  final String imageUrl;
  final PayrollReadinessInfo readiness;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$workerName님 통장사본 확인',
                style: ResponsiveHelper.subtitleStyle(context)
                    .copyWith(fontWeight: FontWeight.bold)),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Text(
              readiness.reason ?? '자동으로 확인하지 못했습니다.',
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.grey500),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text(
              '등록된 계좌와 같은 계좌인지 확인해주세요. '
              '계좌 v${readiness.accountVersion} · 통장사본 v${readiness.bankbookVersion}',
              style: ResponsiveHelper.tinyStyle(context,
                  color: AppColors.grey400),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 14)),
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.42),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: InteractiveViewer(
                  child: Image.network(imageUrl, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                            height: 160,
                            alignment: Alignment.center,
                            color: AppColors.grey100,
                            child: Text('이미지를 불러오지 못했습니다',
                                style: ResponsiveHelper.smallStyle(context,
                                    color: AppColors.grey500)),
                          )),
                ),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 16)),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () =>
                        Navigator.pop(context, 'REUPLOAD_REQUIRED'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      side: const BorderSide(color: AppColors.border),
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 13)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('다시 등록 요청'),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                Expanded(
                  flex: 2,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(context, 'REVIEWED_OK'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brand,
                      foregroundColor: AppColors.textOnDark,
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 13)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('확인 완료'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
