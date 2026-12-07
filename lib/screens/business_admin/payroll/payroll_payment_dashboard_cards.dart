part of 'payroll_payment_dashboard_screen.dart';

// 급여 지급 현황 — 근무자 카드·요청 카드·요약 머리·지급일 칩·미지급 달력 시트(본 파일에서 옮김 · 동작 그대로)

// ─── 네비게이션 화살표 버튼 ──────────────────────────────────────
class _NavArrow extends StatelessWidget {
  final VoidCallback onTap;
  final IconData icon;
  const _NavArrow({required this.onTap, required this.icon});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Icon(icon, size: 20, color: AppColors.grey600),
      ),
    );
  }
}

// ─── 근무자별 급여 카드 ───────────────────────────────────────────
class _WorkerPayCard extends StatelessWidget {
  final String workerName;
  /// [PAYROLL-V3-NAME · O2] 인력번호(P-014) — 확인 창과 같은 값. 동명이인을 가른다. 없으면 null.
  final String? personLabel;
  final String bankInfo;
  final String? businessName;
  final int netAmount;
  /// [B7 표시 합계] 금액 누락 안내('부분합 · 확인 필요 N건') — 없으면 null.
  final String? amountNote;
  final int recordCount;
  final bool isTransferred;
  final bool isPartiallyTransferred; // 일부 이체 완료 (중간정산)
  final bool isPending;              // 미이체 탭 전용 — 기한 여유 항목도 빨간 바 표시
  final bool isBatchMode;
  final bool isSelected;
  final bool isOverdue;
  final bool isDueToday;
  final DateTime? dueDate;
  final String? scheduleLabel;
  final int? daysUntilDue;
  final VoidCallback? onSelect;
  final VoidCallback? onMarkTransferred;
  final VoidCallback? onCardTap;

  /// [PII-DOC-R1.6.1] 스냅샷만 갱신하면 이체 가능한 경우에만 non-null.
  final VoidCallback? onRefreshSnapshot;

  /// [DOC-P2] 지급할 돈이 남아 있으면 non-null — 예외 상태와 무관하다.
  final VoidCallback? onReviewBankDocument;

  /// [DOC-P2] 자동 판정이 못 읽어 사람이 봐야 하는 경우. 접근 자격이 아니라
  ///   주의 표시다 — 같은 버튼의 문구와 색만 달라진다.
  final bool bankViewAttention;

  /// 관리자가 풀 수 없는 경우 보여줄 상태 문구.
  final String? waitLabel;

  const _WorkerPayCard({
    required this.workerName,
    this.personLabel,
    required this.bankInfo,
    this.businessName,
    required this.netAmount,
    this.amountNote,
    required this.recordCount,
    required this.isTransferred,
    this.isPartiallyTransferred = false,
    this.isPending = false,
    this.isBatchMode = false,
    this.isSelected = false,
    this.isOverdue = false,
    this.isDueToday = false,
    this.dueDate,
    this.scheduleLabel,
    this.daysUntilDue,
    this.onSelect,
    this.onMarkTransferred,
    this.onCardTap,
    this.onRefreshSnapshot,
    this.onReviewBankDocument,
    this.bankViewAttention = false,
    this.waitLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final Color leftBarColor = isTransferred
        ? AppColors.success
        : isPartiallyTransferred
            ? AppColors.teal
            : isOverdue
                ? AppColors.error
                : isDueToday
                    ? AppColors.warning
                    : isPending
                        ? AppColors.error.withValues(alpha: 0.45) // 미이체 탭 — 기한 여유 항목도 빨간 바
                        : AppColors.grey300;

    return GestureDetector(
      onTap: isBatchMode ? onSelect : onCardTap,
      child: Container(
        margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
        decoration: BoxDecoration(
          // [UI-3] 연체는 왼쪽 막대 + `초과` 칩이 말한다. 카드 전체 분홍 바탕·
          //   빨간 테두리까지 겹치면 금액·이름보다 색이 먼저 읽혔다.
          color: isSelected
              ? theme.primaryColor.withValues(alpha: 0.05)
              : AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? theme.primaryColor : AppColors.grey200,
            width: isSelected ? 1.5 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: AppColors.shadow04,
              blurRadius: 6, offset: const Offset(0, 2),
            ),
          ],
        ),
        clipBehavior: Clip.hardEdge,
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
              // [COMMON-TEXT-LAYOUT.28] 오른쪽 금액·버튼 열이 고정이라 큰 글자에서 버튼 글자가 잘리고 겹쳤다 —
              //   카드 폭이 모자라면(글자 배율 반영) 금액·버튼을 정보 아래로 내린다. 글자는 줄이지 않는다.
              child: LayoutBuilder(builder: (context, c) {
                final checkbox = <Widget>[
                        // 배치 체크박스
                        if (isBatchMode) ...[
                          Icon(
                            isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
                            color: isSelected ? theme.primaryColor : AppColors.grey400,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                        ],

                ];
                final info = Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              // 1행: 이름 + 지급일/이체상태 칩
                              // [DEVICE-MISMATCH-FIX] Row 의 Flexible 두 개는 남는 폭을
                              //   반씩 나눠 칩이 절반만 받았다 — Pixel 5 실기에서
                              //   `주급 · 10.13 초과` 가 `주급 · 10.13 …` 로 **연체(초과)라는
                              //   말이 잘렸다.** 줄여 숨기지 않고, 자리가 모자라면 칩이
                              //   다음 줄로 내려가게 한다(Wrap).
                              Wrap(
                                spacing: 6,
                                runSpacing: 3,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                Text(workerName,
                                    style: ResponsiveHelper.bodyStyle(context)
                                        .copyWith(fontWeight: FontWeight.w700)),
                                if (personLabel != null)
                                  Text(personLabel!,
                                      style: ResponsiveHelper.tinyStyle(context,
                                          color: AppColors.grey500,
                                          fontWeight: FontWeight.w600)),
                                if (isTransferred)
                                  Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AppColors.successBg,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                                        const Icon(Icons.check_circle, size: 10, color: AppColors.success),
                                        const SizedBox(width: 3),
                                        Text('이체완료',
                                            style: ResponsiveHelper.tinyStyle(context,
                                                color: AppColors.successDark,
                                                fontWeight: FontWeight.w600)),
                                      ]),
                                  )
                                else if (dueDate != null)
                                  _DueDateChip(
                                    dueDate: dueDate!,
                                    isOverdue: isOverdue,
                                    isDueToday: isDueToday,
                                    scheduleLabel: scheduleLabel,
                                    daysUntilDue: daysUntilDue,
                                  )
                                else
                                  // 지급일 미설정 anomaly — 명시적 경고 칩
                                  Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AppColors.warningBg,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                            color: AppColors.warning.withValues(alpha: 0.4)),
                                      ),
                                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                                        const Icon(Icons.warning_amber_outlined,
                                            size: 11, color: AppColors.warningDark),
                                        const SizedBox(width: 3),
                                        Flexible(
                                          child: Text('지급일 확인 필요',
                                              style: ResponsiveHelper.tinyStyle(context,
                                                  color: AppColors.warningDark,
                                                  fontWeight: FontWeight.w600)),
                                        ),
                                      ]),
                                  ),
                              ]),
                              // 2행: 사업장 · 계좌 + [계좌상태칩] + 건수
                              const SizedBox(height: 3),
                              Row(children: [
                                Expanded(child: () { // L3: 동일 리스트 2회 생성 방지
                                    final infoLabel = [
                                      if (businessName != null && businessName!.isNotEmpty) businessName!,
                                      // [COMMON-TEXT-LAYOUT.28] 계좌번호 안에서 끊지 않는다(기기: 'ENCl- / ****-ocal').
                                      if (bankInfo.isNotEmpty) TextLayout.keepWords(bankInfo),
                                    ].join(' · ');
                                    // [DEVICE-MISMATCH-FIX] 사업장·계좌를 말줄임으로
                                    //   자르지 않는다 — 모자라면 줄을 바꿔 카드가 늘어난다.
                                    return Text(
                                      infoLabel.isNotEmpty ? infoLabel : '계좌 정보 없음',
                                      semanticsLabel: infoLabel.isNotEmpty ? TextLayout.plain(infoLabel) : null,
                                      style: ResponsiveHelper.tinyStyle(context,
                                          color: bankInfo.isNotEmpty || isTransferred
                                              ? AppColors.grey400
                                              : AppColors.error),
                                    );
                                  }()),
                                // [UI-3] 계좌 끝 글자와 건수가 `…ocal1건` 으로 붙었다.
                                const SizedBox(width: 8),
                                Text('$recordCount건',
                                    style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey400)),
                              ]),
                            ],
                          );
                final side = Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              FormatHelper.formatWage(netAmount),
                              style: ResponsiveHelper.bodyStyle(context).copyWith(
                                fontWeight: FontWeight.bold,
                                color: isTransferred ? AppColors.successDark : AppColors.grey800,
                              ),
                              // [COMMON-TEXT-LAYOUT.28] 금액은 말줄임하지 않는다 — 좁으면 위에서 배치를 바꾼다.
                              softWrap: false,
                            ),
                            if (amountNote != null)
                              Text(amountNote!,
                                  style: ResponsiveHelper.tinyStyle(context,
                                      color: AppColors.warningDark, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 6),
                            // [DOC-P2] 지급 준비의 일상 동작이다 — 예외일
                            //   때만 열리던 것을 지급할 돈이 남아 있으면
                            //   열리게 바꿨다. '계좌 인증'이 아니라
                            //   '통장사본'을 보는 일이다.
                            //
                            //   자동이 못 읽은 건은 같은 버튼에 주의 색과
                            //   '확인' 문구를 준다 — 접근 자격이 아니라
                            //   봐야 한다는 표시다.
                            if (!isTransferred && !isBatchMode &&
                                onReviewBankDocument != null)
                              ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 28),
                                child: OutlinedButton(
                                  onPressed: onReviewBankDocument,
                                  // [UI-3] 이체 전에 사람이 해야 하는 단계(확인·갱신)는
                                  //   브랜드 테두리 하나로, 보기만은 중립 테두리로.
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: bankViewAttention
                                        ? AppColors.brand
                                        : AppColors.textSecondary,
                                    side: BorderSide(
                                        color: bankViewAttention
                                            ? AppColors.brand
                                            : AppColors.grey300),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    minimumSize: const Size(0, 28),
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    textStyle: ResponsiveHelper.tinyStyle(context,
                                        fontWeight: FontWeight.w600),
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(6)),
                                  ),
                                  child: Text(bankViewAttention
                                      ? '통장사본 확인'
                                      : '통장사본 보기'),
                                ),
                              ),
                            // [PAYROLL-V3-CONNECTED] 통장사본 보기는 지급 사유가 있으면 늘 열린다(62507e1).
                            //   그 버튼이 아래 사슬의 첫 갈래라 준비가 끝난 카드에서도 '이체처리'가
                            //   그려지지 않았다 — 전체 미이체 화면(급여 탭 배너의 도착지)에는 일괄 모드가
                            //   없어 이체 처리 입구가 사라졌다. 통장사본은 따로 두고 아래 사슬을 그대로 쓴다.
                            if (!isTransferred && !isBatchMode &&
                                onReviewBankDocument != null &&
                                (onRefreshSnapshot != null || waitLabel != null ||
                                    (onMarkTransferred != null && !bankViewAttention)))
                              const SizedBox(height: 4),
                            // 지급정보는 멀쩡한데
                            //   스냅샷만 낡은 건 — 관리자가 풀 수 있다.
                            //   '급여 다시 확정'이 아니라 '지급정보 갱신'이다.
                            if (!isTransferred && !isBatchMode &&
                                onRefreshSnapshot != null)
                              ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 28),
                                child: OutlinedButton(
                                  onPressed: onRefreshSnapshot,
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppColors.brand,
                                    side: const BorderSide(
                                        color: AppColors.brand),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    minimumSize: const Size(0, 28),
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    textStyle: ResponsiveHelper.tinyStyle(context,
                                        fontWeight: FontWeight.w600),
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(6)),
                                  ),
                                  child: const Text('지급정보 갱신'),
                                ),
                              )
                            // [§16] 관리자가 풀 수 없는 문제에는 버튼 대신
                            //   상태만 보여준다. 가짜 CTA를 만들지 않는다.
                            else if (!isTransferred && !isBatchMode &&
                                waitLabel != null)
                              Text(waitLabel!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ResponsiveHelper.tinyStyle(context,
                                      color: AppColors.grey500,
                                      fontWeight: FontWeight.w600))
                            // [PAYROLL-V3-CONNECTED] 사람이 통장사본을 확인해야 하는 카드(주의 표시)는
                            //   예전처럼 이체처리를 달지 않는다 — 통장사본 확인이 그 카드의 행동이다.
                            else if (!isTransferred && !isBatchMode &&
                                onMarkTransferred != null && !bankViewAttention)
                              ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 28),
                                child: ElevatedButton(
                                  onPressed: onMarkTransferred,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.brand,
                                    foregroundColor: AppColors.textOnDark,
                                    elevation: 0,
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    minimumSize: const Size(0, 28),
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    textStyle: ResponsiveHelper.tinyStyle(context,
                                        fontWeight: FontWeight.w600),
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(6)),
                                  ),
                                  child: const Text('이체처리'),
                                ),
                              ),
                          ],
                        );
                if (TextLayout.fits(context, c.maxWidth, 300)) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [...checkbox, Expanded(child: info), const SizedBox(width: 10), side],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(crossAxisAlignment: CrossAxisAlignment.start,
                        children: [...checkbox, Expanded(child: info)]),
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: side),
                  ],
                );
              }),
            ),
            Positioned(
              top: 0, left: 0, bottom: 0,
              child: Container(width: 4, color: leftBarColor),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── 요청 카드 (변경요청/중간정산) ────────────────────────────────
class _RequestCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String detail;
  final VoidCallback? onApprove;
  final VoidCallback? onReject;
  /// APPROVED 상태 중간정산 이체 처리 버튼 — null이면 미표시
  final VoidCallback? onProcess;
  /// APPROVED 취소 버튼 — null이면 미표시
  final VoidCallback? onCancelApproved;
  final String? statusLabel;

  const _RequestCard({
    required this.title,
    required this.subtitle,
    required this.detail,
    this.onApprove,
    this.onReject,
    this.onProcess,
    this.onCancelApproved,
    this.statusLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 14)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow04,
            blurRadius: 6, offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
              child: Text(title,
                  style: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.w700),
                  overflow: TextOverflow.ellipsis),
            ),
            if (statusLabel != null)
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 8),
                  vertical:   ResponsiveHelper.spacing(context, 2),
                ),
                decoration: BoxDecoration(
                  color: AppColors.infoBg,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(statusLabel!,
                    style: ResponsiveHelper.tinyStyle(context,
                        color: AppColors.infoDark,
                        fontWeight: FontWeight.w600)),
              ),
          ]),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Text(subtitle,
              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey700)),
          SizedBox(height: ResponsiveHelper.spacing(context, 2)),
          Text(detail,
              style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500)),
          if (onApprove != null || onReject != null || onProcess != null || onCancelApproved != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (onReject != null)
                  OutlinedButton(
                    onPressed: onReject,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      side: const BorderSide(color: AppColors.border),
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 14),
                        vertical:   ResponsiveHelper.spacing(context, 6),
                      ),
                    ),
                    child: const Text('거절'),
                  ),
                // APPROVED 취소 버튼 — APPROVED 상태일 때만 표시
                if (onCancelApproved != null) ...[
                  SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                  OutlinedButton(
                    onPressed: onCancelApproved,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.grey600,
                      side: const BorderSide(color: AppColors.grey400),
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 14),
                        vertical:   ResponsiveHelper.spacing(context, 6),
                      ),
                    ),
                    child: const Text('승인 취소'),
                  ),
                ],
                if (onApprove != null) ...[
                  SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                  ElevatedButton(
                    onPressed: onApprove,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brand,
                      foregroundColor: AppColors.textOnDark,
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 14),
                        vertical:   ResponsiveHelper.spacing(context, 6),
                      ),
                      elevation: 0,
                    ),
                    child: const Text('승인'),
                  ),
                ],
                if (onProcess != null) ...[
                  SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                  ElevatedButton(
                    onPressed: onProcess,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brand,
                      foregroundColor: AppColors.textOnDark,
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 14),
                        vertical:   ResponsiveHelper.spacing(context, 6),
                      ),
                      elevation: 0,
                    ),
                    child: const Text('이체 처리'),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ─── 요약 헤더 ───────────────────────────────────────────────────
class _DashboardSummaryHeader extends StatelessWidget {
  final int pendingAmount;
  final int transferredAmount;
  /// [B7 표시 합계] 금액 누락 안내 — 없으면 null.
  final String? pendingNote;
  final String? transferredNote;
  final int pendingCount;
  final int completedCount;
  final int overdueCount;
  final bool isExporting;
  final VoidCallback? onExportCsv;

  const _DashboardSummaryHeader({
    required this.pendingAmount,
    required this.transferredAmount,
    this.pendingNote,
    this.transferredNote,
    required this.pendingCount,
    required this.completedCount,
    required this.overdueCount,
    this.isExporting = false,
    this.onExportCsv,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasPending    = pendingAmount > 0 || pendingNote != null;
    final pendingColor  = hasPending ? AppColors.warningDark : AppColors.grey400;
    final pendingBg     = hasPending
        ? AppColors.warning.withValues(alpha: 0.08)
        : AppColors.grey100;
    final pendingBorder = hasPending
        ? AppColors.warning.withValues(alpha: 0.35)
        : AppColors.grey200;

    return Container(
      color: theme.primaryColor.withValues(alpha: 0.04),
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 상단 행: 연체 상태 + 엑셀 버튼
          Row(
            children: [
              if (overdueCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.errorBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.warning_amber_rounded,
                        size: 11, color: AppColors.errorDark),
                    const SizedBox(width: 3),
                    Text('연체 ${FormatHelper.formatNumber(overdueCount)}명',
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.errorDark,
                            fontWeight: FontWeight.bold)),
                  ]),
                )
              else
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.check_circle_outline,
                      size: 11, color: AppColors.success),
                  const SizedBox(width: 3),
                  Text('연체 없음',
                      style: ResponsiveHelper.tinyStyle(
                          context, color: AppColors.success)),
                ]),
              const Spacer(),
              if (onExportCsv != null)
                ConstrainedBox(
                  // [UI-INTEGRATION.33] 고정 높이 26 은 큰 글자에서 버튼 글자 위아래를 잘랐다 — 최소 높이만.
                  constraints: const BoxConstraints(minHeight: 26),
                  child: TextButton.icon(
                    onPressed: isExporting ? null : onExportCsv,
                    icon: isExporting
                        ? const SizedBox(
                            width: 11, height: 11,
                            child: CircularProgressIndicator(strokeWidth: 1.5))
                        : const Icon(Icons.download_outlined, size: 13),
                    label: const Text('엑셀'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 26),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: AppColors.brand,
                      padding:
                          const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                      textStyle: ResponsiveHelper.tinyStyle(context,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          // ── 투 카드
          Row(
            children: [
              // 미이체 카드 (보조)
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: pendingBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: pendingBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Icon(
                          hasPending
                              ? Icons.schedule_outlined
                              : Icons.check_circle_outline,
                          size: 11,
                          color: pendingColor,
                        ),
                        const SizedBox(width: 3),
                        Text('미이체',
                            style: ResponsiveHelper.tinyStyle(context,
                                color: pendingColor,
                                fontWeight: FontWeight.w600)),
                      ]),
                      const SizedBox(height: 4),
                      // [UI-INTEGRATION.33] 글자 축소 상자 대신 쉼표 뒤 줄바꿈 — 12억대 금액이
                      //   반쪽 카드에서 작게 줄어 읽기 어려웠다.
                      AmountText(
                        FormatHelper.formatWage(pendingAmount),
                        style: ResponsiveHelper.titleStyle(context,
                                color: pendingColor)
                            .copyWith(
                                fontSize: 22, fontWeight: FontWeight.w800),
                      ),
                      if (pendingNote != null)
                        Text(pendingNote!,
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.warningDark, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 3),
                      Row(children: [
                        Icon(Icons.person_outline,
                            size: 11, color: AppColors.grey500),
                        const SizedBox(width: 2),
                        Text('${FormatHelper.formatNumber(pendingCount)}명',
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.grey600,
                                fontWeight: FontWeight.w600)),
                      ]),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              // 이체완료 카드 (주인공)
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: AppColors.success.withValues(alpha: 0.35)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        const Icon(Icons.check_circle_outline,
                            size: 11, color: AppColors.successDark),
                        const SizedBox(width: 3),
                        Text('이체완료',
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.successDark,
                                fontWeight: FontWeight.w600)),
                      ]),
                      const SizedBox(height: 4),
                      AmountText(
                        FormatHelper.formatWage(transferredAmount),
                        style: ResponsiveHelper.titleStyle(context,
                                color: AppColors.successDark)
                            .copyWith(
                                fontSize: 22, fontWeight: FontWeight.w800),
                      ),
                      if (transferredNote != null)
                        Text(transferredNote!,
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.warningDark, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 3),
                      Row(children: [
                        const Icon(Icons.person_outline,
                            size: 11, color: AppColors.grey500),
                        const SizedBox(width: 2),
                        Text('${FormatHelper.formatNumber(completedCount)}명',
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.grey600,
                                fontWeight: FontWeight.w600)),
                      ]),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─── 지급일 칩 ───────────────────────────────────────────────────
class _DueDateChip extends StatelessWidget {
  final DateTime dueDate;
  final bool isOverdue;
  final bool isDueToday;
  final String? scheduleLabel;
  final int? daysUntilDue;

  const _DueDateChip({
    required this.dueDate,
    required this.isOverdue,
    required this.isDueToday,
    this.scheduleLabel,
    this.daysUntilDue,
  });

  @override
  Widget build(BuildContext context) {
    final shortDate = '${dueDate.month}.${dueDate.day.toString().padLeft(2, '0')}';
    final bool isDue1 = !isOverdue && !isDueToday && daysUntilDue == 1;
    final bool isDue2 = !isOverdue && !isDueToday && daysUntilDue == 2;

    final Color chipColor = isOverdue
        ? AppColors.error
        : isDueToday
            ? AppColors.warning
            : isDue1
                ? AppColors.warningMedium
                : isDue2
                    ? AppColors.warningSoft
                    : AppColors.grey500;

    final String dateText = isOverdue
        ? '$shortDate 초과'
        : isDueToday
            ? '오늘 지급'
            : isDue1
                ? 'D-1  $shortDate'
                : isDue2
                    ? 'D-2  $shortDate'
                    : shortDate;

    final String chipText = scheduleLabel != null ? '$scheduleLabel · $dateText' : dateText;
    final bool isUrgent = isOverdue || isDueToday || isDue1 || isDue2;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: chipColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (isUrgent)
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: Icon(
              isOverdue ? Icons.warning_amber_rounded : Icons.schedule,
              size: 10, color: chipColor,
            ),
          ),
        // [DEVICE-MISMATCH-FIX] `초과`(연체)가 잘리면 칩의 뜻이 사라진다 —
        //   말줄임 대신 줄바꿈.
        Flexible(
          child: Text(chipText,
              style: ResponsiveHelper.tinyStyle(context,
                  color: chipColor,
                  fontWeight: isUrgent ? FontWeight.w700 : FontWeight.normal)),
        ),
      ]),
    );
  }
}


// ─── 미이체 날짜 선택 캘린더 바텀시트 ────────────────────────────────
class _PendingCalendarSheet extends StatefulWidget {
  final DateTime initialDate;
  final Map<DateTime, int> countByDate;

  const _PendingCalendarSheet({
    required this.initialDate,
    required this.countByDate,
  });

  @override
  State<_PendingCalendarSheet> createState() => _PendingCalendarSheetState();
}

class _PendingCalendarSheetState extends State<_PendingCalendarSheet> {
  late DateTime _selectedDate;

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 핸들바
          Container(
            margin: const EdgeInsets.only(top: 12),
            width: 40, height: 4,
            decoration: BoxDecoration(
              color: AppColors.grey300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          // 헤더
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Row(children: [
              Icon(Icons.calendar_month_outlined,
                  size: 20, color: theme.primaryColor),
              const SizedBox(width: 8),
              Text('날짜 선택',
                  style: ResponsiveHelper.subtitleStyle(context,
                      fontWeight: FontWeight.bold)),
              const Spacer(),
              Text('날짜를 선택하면 이동합니다',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.grey400)),
            ]),
          ),
          // 선택된 날짜 표시
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
            child: Row(children: [
              Text(
                '${_selectedDate.year}년 ${_selectedDate.month}월 ${_selectedDate.day}일',
                style: ResponsiveHelper.titleStyle(context,
                    color: theme.primaryColor)
                    .copyWith(fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ]),
          ),
          // 캘린더
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: CarrotStyleCalendar(
              mode: CalendarMode.single,
              selectedDate: _selectedDate,
              allowPastDates: true,
              focusedMonth: DateTime.utc(_selectedDate.year, _selectedDate.month), // [R6 J27 D11] 보이는 달 = 성분(근무일 키)
              onDateSelected: (date) => Navigator.pop(context, date),
              dayBadgeBuilder: (date) {
                final key = DateTime.utc(date.year, date.month, date.day);
                final count = widget.countByDate[key] ?? 0;
                if (count == 0) return null;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    '${FormatHelper.formatNumber(count)}명',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.error,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }
}
