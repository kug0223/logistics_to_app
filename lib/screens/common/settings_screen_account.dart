part of 'settings_screen.dart';

// R2-T2 분할 — 약관 보기 · 로그아웃 · 탈퇴 · 이전 작업 · 본문은 옮기기만 했다(setState → _rebuild 통로, 같은 동작).

extension _SettingsAccount on _SettingsScreenState {
  // ── 약관 앱 내 뷰어 ─────────────────────────────────────────────
  // [LEGAL-FIX 2026-08-10] 개인정보보호법 제35조 열람 요구권 + Google Play 정책 대응
  // Firestore에서 해당 termId 항목을 로드 후 전체화면으로 표시
  Future<void> _showTermsInApp(
      BuildContext ctx, String termId, String fallbackTitle) async {
    LegalTermsItem? item;
    try {
      final terms = await LegalTermsService().fetchEffectiveTerms();
      item = terms.items.where((t) => t.id == termId).firstOrNull;
    } catch (_) {
      item = null;
    }
    if (!mounted) return;
    // ignore: use_build_context_synchronously
    final nav = Navigator.of(ctx);
    await nav.push(
      MaterialPageRoute(
        fullscreenDialog: true,
        // [DU263] 공용 약관 화면(두 설정 화면의 같은 사본을 합침). 못 읽으면 본문 대신 실패 상태를 보인다
        //   — 이전에는 실패 문장을 약관 본문처럼 그렸다.
        builder: (_) => TermsReadOnlyScreen(
          title: item?.title ?? fallbackTitle,
          content: item?.content ?? '',
          version: item?.version,
          loadFailed: item == null,
        ),
      ),
    );
  }

  Widget _buildLogoutButton(BuildContext context, UserProvider userProvider) {
    return Container(
      width: double.infinity,
      decoration: CommonWidgets.compactCardDecoration(),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () async {
            final themeProvider = context.read<ThemeProvider>();
            final confirmed = await DialogHelper.showLogoutConfirm(context);
            // async gap 이후 mounted 체크 (CLAUDE.md 비동기 안전성 규칙)
            if (!mounted) return;
            if (confirmed) {
              themeProvider.reset();
              await userProvider.signOut();
            }
          },
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 16),
              vertical: ResponsiveHelper.spacing(context, 13),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.logout,
                    color: AppColors.textSecondary,
                    size: ResponsiveHelper.iconSize(context, 18)),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Text('로그아웃',
                    style: ResponsiveHelper.bodyStyle(context).copyWith(
                        color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
  // ━━━ 회원탈퇴 ━━━

  Widget _buildDeleteAccountButton(
      BuildContext context, UserProvider userProvider) {
    return TextButton(
      onPressed: () => _showWithdrawalChecklist(context, userProvider),
      child: Text(
        '회원탈퇴',
        // [DU245] 덜 띄게 = 중립 보조색 밑줄 작은 글자(바탕 위 ≥4.5). 위험색(빨강)은 탈퇴를 오히려 강조하므로
        //   쓰지 않는다(사용자 11-10). 근로자 설정(S082)과 같다. 실수 방지는 체크리스트·확인 대화가 맡는다.
        style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary)
            .copyWith(
          decoration: TextDecoration.underline,
          decorationColor: AppColors.textSecondary,
        ),
      ),
    );
  }

  // ━━━ 탈퇴 전 체크리스트 ━━━
  // callableGetWithdrawBlockers CF로 BLOCK/WARNING 조건 확인 후 비밀번호 시트로 이동
  Future<void> _showWithdrawalChecklist(
      BuildContext context, UserProvider userProvider) async {
    String? navTarget; // 네비게이션 목적지 (null = 이동 없음)

    final shouldProceed = await DialogHelper.showSheet<bool>(
      context,
      isScrollControlled: true,
      builder: (outerCtx) {
        // StatefulBuilder 외부에 선언 → 한 번만 초기화
        bool isLoading = true;
        List<Map<String, dynamic>> hardBlocks = [];
        List<Map<String, dynamic>> warnings = [];
        String? cfError;
        bool cfStarted = false; // CF 중복 호출 방지

        return StatefulBuilder(builder: (ctx, setSheet) {
          // CF 최초 1회만 호출
          if (!cfStarted) {
            cfStarted = true;
            Future.microtask(() async {
              try {
                // [R2-T2] callRaw — 응답이 비면 예전처럼 실패 쪽(막힘 확인 못 함)으로 간다 · 20초 그대로.
                final result = (await ApiTransport.instance.callRaw(
                    ApiFns.callableGetWithdrawBlockers, <String, dynamic>{},
                    timeout: const Duration(seconds: 20))) as Map;
                if (!ctx.mounted) return;
                setSheet(() {
                  isLoading = false;
                  hardBlocks = List<Map<String, dynamic>>.from(
                      (result['hardBlocks'] as List? ?? [])
                          .map((e) => Map<String, dynamic>.from(e as Map)));
                  warnings = List<Map<String, dynamic>>.from(
                      (result['warnings'] as List? ?? [])
                          .map((e) => Map<String, dynamic>.from(e as Map)));
                });
              } catch (_) {
                if (!ctx.mounted) return;
                setSheet(() {
                  isLoading = false;
                  cfError = '확인 중 오류가 발생했습니다. 다시 시도해 주세요.';
                });
              }
            });
          }

          // ── 로컬 헬퍼 ──────────────────────────────────────────────────
          // [DU593b · 판정128 :60 · 장부 031] 반복 행은 중립 면(surface) · 중립 선(border) · 본문 글(textPrimary)로 낮춘다 —
          //   실제 상태는 작은 아이콘 색(color 인자)과 명시 문구(label)로만 말한다. '확인하기 →' 이동은 진입이라 brand 글(C5 · C2).
          //   문구 · 차단 · 이동 행동 · 아이콘 · 크기 · 여백 그대로.
          Widget blockRow({
            required Color color,
            required IconData icon,
            required String label,
            required String? navKey,
          }) {
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.border),
              ),
              // [DU593c · 판정175 §2 :21 F175-WITHDRAW-READ-TAP] 행 글은 낱말 사이에서만 줄을 바꾸고(읽는 이름 = 원문) '확인하기 →' 받는 자리는
              //   최소 48×48(같은 앱 글자 링크 기준). 남은 폭이 좁거나 글자가 크면(320 · 글자 2.0 에서 글 칸이 약 3자로 눌렸다) 이동을 글 아래
              //   오른쪽으로 내린다 — 넓으면 이전 한 줄 배치 그대로. 기준 200 = 글자 배율 1.0 에서 아이콘+간격 24 + '확인하기 →' 약 76 + 가장 긴
              //   낱말 약 96(TextLayout.fits 가 사용자 배율을 곱한다 · DU590c 와 같은 값). 문구 · 색 · 글자 크기 · 아이콘 · 이동 행동 그대로.
              child: LayoutBuilder(builder: (lc, cons) {
                final wide = TextLayout.fits(lc, cons.maxWidth, 200);
                final go = navKey == null
                    ? null
                    : TextButton(
                        onPressed: () {
                          navTarget = navKey;
                          Navigator.pop(ctx, null);
                        },
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          minimumSize: const Size(48, 48),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          foregroundColor: AppColors.brand,
                        ),
                        child:
                            const Text('확인하기 →', style: TextStyle(fontSize: 12)),
                      );
                final head = Row(
                  children: [
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(TextLayout.keepWords(label),
                          semanticsLabel: label,
                          style: ResponsiveHelper.tinyStyle(ctx, color: AppColors.textPrimary)
                              .copyWith(height: 1.4)),
                    ),
                    if (go != null && wide) go,
                  ],
                );
                if (go == null || wide) return head;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [head, go],
                );
              }),
            );
          }

          String blockLabel(Map<String, dynamic> b) {
            final n = (b['count'] as num?)?.toInt() ?? 0;
            return switch (b['type'] as String? ?? '') {
              'UNPAID_WAGES' => '미확정/미이체 급여 $n건',
              'INTERIM_PENDING' => '중간정산 승인 대기 $n건',
              // [R7-P4.4E.11C.0C.0a.6] 승인된 돈인데 끝낼 사람이 남지 않는 경우다.
              //   "승인 대기"(INTERIM_PENDING)와 다른 사실이므로 문구를 섞지 않는다.
              'INTERIM_SETTLEMENT_UNPROCESSED' =>
                '승인된 중간정산 $n건 미이체 — 탈퇴 후 처리할 관리자가 없습니다',
              'CONFIRMED_WORKERS' => '확정 근무자 $n명이 있는 진행 중 공고',
              // [R7-P4.4E.11C.0C.0a.6.2] 출근은 했는데 급여 계산 전인 기록이다.
              //   "미확정/미이체"(UNPAID_WAGES)는 정산이 이미 개시된 건이라
              //   해야 할 일이 다르다 — 문구를 섞지 않는다.
              'WORKED_WAGE_UNCALCULATED' =>
                '급여 계산 전 완료 근무 $n건 — 계산·확정 후 탈퇴 가능',
              // 근로자 본인 — 지급이 끝나기 전에 계정이 사라지면 그 돈은
              //   되살릴 수 없다. 본인이 직접 해소할 수 없는 조건이므로
              //   무엇을 해야 하는지 문구로 말한다.
              'PENDING_WAGES' =>
                '받지 못한 급여 $n건 — 관리자에게 이체 요청 후 탈퇴 가능',
              'UNSIGNED_CONTRACT' => '미서명 계약서 $n건',
              'SUBADMIN_MEMBERSHIP' => '서브관리자로 등록된 사업장 $n곳 — 탈퇴 전 해제 필요',
              'ACTIVE_CONTRACTS' => '고정계약 근로자 $n명 — 탈퇴 전 계약 종료 필요',
              // [R7-P4.4E.11C.1.2] 관리자가 남아 사업장은 살아남지만,
              //   계약서 사업주란과 날인은 `ownerId` 를 따른다. 그 계정이
              //   사라지면 그 사업장은 공고·지원·확정·계약을 더 이상
              //   진행할 수 없다.
              //   소유권 이전 기능이 제품에 없으므로 "대표자 변경" 같은
              //   없는 행동을 요구하지 않는다(blockNavKey 도 null 이다).
              'BUSINESS_OWNER_SUCCESSION_REQUIRED' =>
                '대표자로 지정된 사업장 $n곳 — 탈퇴 후에도 활성으로 남아 '
                    '모집이 불가능해집니다. 사업장 비활성화는 고객센터 문의 필요',
              final t => t,
            };
          }

          String warnLabel(Map<String, dynamic> w) {
            final n = (w['count'] as num?)?.toInt() ?? 0;
            return switch (w['type'] as String? ?? '') {
              'PENDING_APPLICANTS' => '대기 중 지원자 $n명 — 탈퇴 시 자동 취소',
              'ACTIVE_TOS' => '활성 공고 $n개 — 탈퇴 시 자동 마감',
              'CONFIRMED_WORK' => '진행 중 장기 근무 $n건 — 탈퇴 전 관리자에게 퇴사 신청 권장',
              // [서버296 P2 · impl_60] 미서명 계약은 이제 관문이 아니라 경고다 — 탈퇴하면 무효 처리되고 사업주에게 알린다.
              //   (구서버는 같은 유형을 hardBlocks 로 보낸다 — blockLabel 쪽 문구 그대로.)
              'UNSIGNED_CONTRACT' => '서명하지 않은 계약서 $n건 — 탈퇴하면 무효 처리되고 사업주에게 알려요',
              final t => t,
            };
          }

          String? blockNavKey(Map<String, dynamic> b) =>
              switch (b['type'] as String? ?? '') {
                'UNPAID_WAGES' => 'payroll_unpaid',
                'INTERIM_PENDING' => 'payroll_interim',
                // 같은 화면(중간정산 탭)이지만 PENDING 필터를 끈 경로다 —
                //   막힌 이유가 APPROVED 미이체이므로 그 행이 보여야 한다.
                'INTERIM_SETTLEMENT_UNPROCESSED' => 'payroll_interim_approved',
                'CONFIRMED_WORKERS' => 'to_management',
                'UNSIGNED_CONTRACT' => 'my_applications',
                'SUBADMIN_MEMBERSHIP' => 'subadmin_leave',
                'ACTIVE_CONTRACTS' => 'contract_management',
                _ => null,
              };

          String? warnNavKey(Map<String, dynamic> w) =>
              switch (w['type'] as String? ?? '') {
                'PENDING_APPLICANTS' || 'ACTIVE_TOS' => 'to_management',
                _ => 'my_applications',
              };
          // ───────────────────────────────────────────────────────────────

          return Container(
            decoration: const BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 핸들
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.grey300,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text('탈퇴 전 확인',
                      style: ResponsiveHelper.titleStyle(ctx)
                          .copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  // [DU593c · F175] 안내 문장은 낱말 사이에서만 줄을 바꾼다(읽는 이름 = 원문 · 글 · 색 · 크기 그대로).
                  Text(TextLayout.keepWords('처리 필요 항목을 먼저 완료해 주세요'),
                      semanticsLabel: '처리 필요 항목을 먼저 완료해 주세요',
                      style: ResponsiveHelper.smallStyle(ctx,
                          color: AppColors.grey500)),
                  const SizedBox(height: 20),

                  if (isLoading)
                    const Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else if (cfError != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(cfError!,
                          style: ResponsiveHelper.smallStyle(ctx,
                              color: AppColors.error)),
                    )
                  else ...[
                    if (hardBlocks.isNotEmpty) ...[
                      // [DU593b · 판정128 :60 · 장부 031] 구역 제목은 중립 본문 글(textPrimary) — 상태색은 행의 작은 아이콘에만 남는다(C6).
                      Text('처리 필요 항목',
                          style: ResponsiveHelper.smallStyle(ctx,
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      for (final b in hardBlocks)
                        blockRow(
                          color: AppColors.error,
                          icon: Icons.block_rounded,
                          label: blockLabel(b),
                          navKey: blockNavKey(b),
                        ),
                      const SizedBox(height: 12),
                    ],
                    if (warnings.isNotEmpty) ...[
                      // [R7-P1-6 P16-M] 상태색은 AppColors 계약 안에서만 쓴다 —
                      //   바로 위 hardBlocks 는 이미 error/errorBg 를 쓰고 있었다.
                      Text('확인 권장 사항',
                          style: ResponsiveHelper.smallStyle(ctx,
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      for (final w in warnings)
                        blockRow(
                          color: AppColors.warningDark,
                          icon: Icons.warning_amber_rounded,
                          label: warnLabel(w),
                          navKey: warnNavKey(w),
                        ),
                      const SizedBox(height: 12),
                    ],
                    // [DU593b · 판정130 :76 (b) · 장부 032] 정상 '탈퇴 가능' 안내는 중립 면/선 · 본문 글 + 작은 체크(아이콘 그대로) — 넓은 초록 면 0.
                    if (hardBlocks.isEmpty && warnings.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Row(
                          children: [
                            // [DU593c · J3 · 판정175 :49] 작은 체크는 흰 면 비문자 대비 ≥3(success 2.78 → successDark 약 7.1) — 같은 화면 아이콘(iconColor successDark)과 같은 토큰.
                            const Icon(Icons.check_circle_outline,
                                size: 18, color: AppColors.successDark),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(TextLayout.keepWords('탈퇴 가능한 상태입니다.'),
                                  semanticsLabel: '탈퇴 가능한 상태입니다.',
                                  style: ResponsiveHelper.smallStyle(ctx,
                                      color: AppColors.textPrimary)),
                            ),
                          ],
                        ),
                      ),
                  ],

                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx, null),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text('닫기'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        // [DU529 · 감사128 L3] 첫째 단계 '탈퇴 진행'은 최종이 아니다(뒤에 비밀번호 시트 → 최종 확인창) —
                        //   빨강 채움을 중립 외곽선 · 중립 글자로 낮춘다. 빨강 채움은 셋째 확인창(showDangerConfirm)에만 둔다.
                        child: OutlinedButton(
                          onPressed: (hardBlocks.isEmpty &&
                                  !isLoading &&
                                  cfError == null)
                              ? () => Navigator.pop(ctx, true)
                              : null,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.textSecondary,
                            side: const BorderSide(color: AppColors.grey300),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          child: Text('탈퇴 진행',
                              style: ResponsiveHelper.bodyStyle(ctx).copyWith(
                                  // 누를 수 없을 때(처리 필요 항목 · 조회 중 · 조회 실패)는 비활성 글자색.
                                  color: (hardBlocks.isEmpty &&
                                          !isLoading &&
                                          cfError == null)
                                      ? AppColors.textSecondary
                                      : AppColors.textDisabled,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        });
      },
    );

    if (!context.mounted) return;

    // 항목 네비게이션 처리 (탈퇴 flow는 종료)
    if (navTarget != null) {
      switch (navTarget) {
        case 'payroll_unpaid':
          // 미이체 탭(0) — 사업장 선택 후 당월 급여 지급현황으로 이동
          final bizUnpaid =
              await BusinessPickerHelper.pick(context, includeClosed: true);
          if (bizUnpaid == null || !context.mounted) return;
          final nowUnpaid = AppClock.now();
          await Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => PayrollPaymentDashboardScreen(
                        businessId: bizUnpaid.id,
                        businessName: bizUnpaid.name,
                        year: nowUnpaid.year,
                        month: nowUnpaid.month,
                        initialTab: 0,
                        showAllOutstanding: true, // [5C.2-S21] Home 드릴다운과 동일 전체기간 뷰
                      )));
        case 'payroll_interim':
        case 'payroll_interim_approved':
          // 중간정산 탭(3) — 사업장 선택 후 당월 급여 지급현황으로 이동
          //
          // [R7-P4.4E.11C.0C.0a.6 §18] 두 blocker 가 가리키는 **행이 다르다.**
          //   `INTERIM_PENDING` 은 승인 대기(PENDING)로 보내고,
          //   `INTERIM_SETTLEMENT_UNPROCESSED` 는 이미 승인된(APPROVED)
          //   미이체 행으로 보내야 한다. PENDING 필터를 그대로 쓰면 후자는
          //   "처리 대기 중인 중간정산이 없습니다" 가 떠서, 막힌 이유를
          //   말해 놓고 그 일을 할 화면이 비어 있게 된다.
          final bizInterim =
              await BusinessPickerHelper.pick(context, includeClosed: true);
          if (bizInterim == null || !context.mounted) return;
          final nowInterim = AppClock.now();
          await Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => PayrollPaymentDashboardScreen(
                        businessId: bizInterim.id,
                        businessName: bizInterim.name,
                        year: nowInterim.year,
                        month: nowInterim.month,
                        initialTab: 3,
                        // [5C.2-S21] Home 드릴다운과 동일 PENDING 필터 —
                        //   승인 미이체 경로에서는 끈다(PENDING+APPROVED 전체).
                        showPendingSettlementOnly:
                            navTarget != 'payroll_interim_approved',
                      )));
        case 'to_management':
          await Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const BusinessAdminHomeScreen()));
        case 'my_applications':
          await Navigator.push(context,
              MaterialPageRoute(builder: (_) => const MyApplicationsScreen()));
        case 'subadmin_leave':
          await Navigator.push(context,
              MaterialPageRoute(builder: (_) => const SubadminLeaveScreen()));
        case 'contract_management':
          // 고정계약 근로자 계약 관리 — 사업장 선택 후 계약 관리 화면으로 이동
          final bizContract =
              await BusinessPickerHelper.pick(context, includeClosed: true);
          if (bizContract == null || !context.mounted) return;
          await Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => AdminContractManagementScreen(
                        businessId: bizContract.id,
                        businessName: bizContract.name,
                      )));
      }
      return;
    }

    // 탈퇴 진행 → 비밀번호 확인 시트
    if (shouldProceed == true && context.mounted) {
      await _showDeleteAccountSheet(context, userProvider);
    }
  }

  Future<void> _showDeleteAccountSheet(
      BuildContext context, UserProvider userProvider) async {
    // [FC-SET-01 OWNERSHIP FIX] _DeleteAccountSheet(StatefulWidget)이 passwordCtrl을
    // 직접 소유하고 State.dispose()에서 해제한다.
    // ThemeProvider.reset() + signOut()은 sheet 종료 후 부모에서 처리.
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정280 B280-02] 카카오(비밀번호 없는) 계정은 비밀번호 시트 대신
    //   KG 재확인 화면 — 같은 삭제 파이프라인을 증명 뒤에 돈다. 완료면 true 로 닫힌다.
    final bool? deleted;
    if (userProvider.currentUser?.isProviderAccount == true) {
      deleted = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => const DeletionReauthScreen(intent: DeletionReauthIntent.withdraw),
      ));
    } else {
      deleted = await DialogHelper.showSheet<bool>(
        context,
        isScrollControlled: true,
        builder: (ctx) => _DeleteAccountSheet(userProvider: userProvider),
      );
    }
    if (deleted == true) {
      if (context.mounted) context.read<ThemeProvider>().reset();
      // signOut()은 notifyListeners()로 라우팅 처리 — 이후 mounted 체크 불필요 (의도된 설계)
      await userProvider.signOut();
    }
  }

  /// 🔄 Application 마이그레이션 실행
  Future<void> _runApplicationMigration(BuildContext context) async {
    // 확인 다이얼로그
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: 'Application 마이그레이션',
      message: '기존 지원서에 누락된 workDetailId, toId, groupId를 채웁니다.\n\n'
          '⚠️ 데이터가 많으면 시간이 걸릴 수 있습니다.\n'
          '계속하시겠습니까?',
      confirmText: '실행',
      cancelText: '취소',
      icon: Icons.sync,
      iconColor: AppColors.warningDark,
    );

    if (confirmed != true || !context.mounted) return;
    final rootNav = Navigator.of(context, rootNavigator: true);

    DialogHelper.showLoading(context, message: '마이그레이션 진행 중...\n잠시만 기다려주세요.');

    Map<String, dynamic>? result;
    try {
      result = await FirestoreService().migrateApplicationWorkDetailIds();
    } catch (e) {
      if (context.mounted) ToastHelper.showError('마이그레이션 오류: $e');
    } finally {
      if (rootNav.mounted && rootNav.canPop()) rootNav.pop();
    }

    if (result == null) return;

    // 결과 표시
    final migrated = result['migrated'] ?? 0;
    final skipped = result['skipped'] ?? 0;
    final failed = result['failed'] ?? 0;

    if (context.mounted) {
      if (failed == -1) {
        ToastHelper.showError('마이그레이션 실패');
      } else {
        await DialogHelper.showInfo(
          context,
          title: '마이그레이션 완료',
          message: '✅ 마이그레이션: $migrated개\n'
              '⏭️ 스킵 (이미 있음): $skipped개\n'
              '❌ 실패: $failed개',
        );
      }
    }
  }

  /// 🔄 총 근무시간(totalWorkHours) 마이그레이션 실행
  ///
  /// 원인: callableCalculateAndConfirmWage가 attendance.workHours(최상위 필드)를 쓰지 않아
  ///   onAttendanceWageStatusChanged 트리거에서 0이 누적된 사용자 복구.
  Future<void> _runWorkHoursMigration(BuildContext context) async {
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '총 근무시간 마이그레이션',
      message: '확정된 근태 기록을 기반으로 모든 사용자의\n'
          '총 근무시간(totalWorkHours)을 재계산합니다.\n\n'
          '⚠️ 기존 값을 덮어씁니다.\n'
          '계속하시겠습니까?',
      confirmText: '실행',
      cancelText: '취소',
      icon: Icons.access_time_filled,
      iconColor: AppColors.brand,
    );

    if (confirmed != true || !context.mounted) return;
    final rootNav = Navigator.of(context, rootNavigator: true);

    DialogHelper.showLoading(context, message: '근무시간 재계산 중...\n잠시만 기다려주세요.');

    int? updatedUsers;
    int? scannedAttendances;
    try {
      // [R2-T2] callRaw — 응답이 비면 예전처럼 오류 토스트(완료 0명으로 말하지 않음) · 60초 = 플러그인 기본값.
      final result = (await ApiTransport.instance.callRaw(ApiFns.callableMigrateUserWorkHours, null,
          timeout: const Duration(seconds: 60))) as Map;
      updatedUsers = result['updatedUsers'] ?? 0;
      scannedAttendances = result['scannedAttendances'] ?? 0;
    } catch (e) {
      if (context.mounted) ToastHelper.showError('마이그레이션 오류: $e');
    } finally {
      if (rootNav.mounted && rootNav.canPop()) rootNav.pop();
    }

    if (updatedUsers == null) return;

    if (context.mounted) {
      await DialogHelper.showInfo(
        context,
        title: '마이그레이션 완료',
        message: '✅ 업데이트된 사용자: $updatedUsers명\n'
            '📋 처리된 근태 기록: $scannedAttendances건',
      );
    }
  }

  // ── 서명 등록 카드 ────────────────────────────────────────────

}


// ─────────────────────────────────────────────────────────────────────────────
// FC-SET-01 OWNERSHIP FIX: _DeleteAccountSheet
// passwordCtrl을 BottomSheet State가 직접 소유하고 dispose().
// ThemeProvider.reset() + signOut()은 sheet 종료 후 부모(_showDeleteAccountSheet)가 처리.
// ─────────────────────────────────────────────────────────────────────────────

class _DeleteAccountSheet extends StatefulWidget {
  final UserProvider userProvider;
  const _DeleteAccountSheet({required this.userProvider});

  @override
  State<_DeleteAccountSheet> createState() => _DeleteAccountSheetState();
}

class _DeleteAccountSheetState extends State<_DeleteAccountSheet> {
  final _passwordCtrl = TextEditingController();
  bool _obscure = true;
  bool _isLoading = false;
  String? _errorMsg;

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  /// [I9 · impl_18] 확인 창이 먼저 떠도 터치 차단막은 **다음 프레임**에 덮인다 — 같은 프레임의 두 번째 탭이
  ///   창을 하나 더 띄우고 탈퇴 준비 단계까지 한 번 더 갈 수 있다. 첫 await 전에 같은 화면·같은 잠금 묶음을 잠근다.
  Future<void> _doDelete() => ActionGuard.runVoid(
      ActionGuard.ownerKey('settingsDelete._isLoading', this), () => _doDeleteLocked());

  Future<void> _doDeleteLocked() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final pw = _passwordCtrl.text.trim();
    if (pw.isEmpty) {
      setState(() => _errorMsg = '비밀번호를 입력해주세요');
      return;
    }

    if (!mounted) return;
    final confirmed = await DialogHelper.showDangerConfirm(
      context,
      title: '정말 탈퇴하시겠습니까?',
      message: '탈퇴 후 계정 및 모든 데이터가 삭제되며 복구할 수 없습니다.',
      confirmText: '탈퇴하기',
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isLoading = true;
      _errorMsg = null;
    });

    final authService = AuthService();
    final err = await authService.deleteAccountWithPassword(pw);

    if (!mounted) return;

    if (err != null) {
      setState(() {
        _isLoading = false;
        _errorMsg = err;
      });
    } else {
      // 탈퇴 성공 → sheet 닫기 (true 반환)
      // ThemeProvider.reset() + signOut()은 부모(_showDeleteAccountSheet)가 처리
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(
        24,
        16,
        24,
        MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 핸들 바
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.grey300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 20),

            // 제목
            Text(
              '회원탈퇴',
              style: ResponsiveHelper.titleStyle(context)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            // [DU593c · F175] 부제 · 주의 제목 · 네 항목은 낱말 사이에서만 줄을 바꾼다(읽는 이름 = 원문 · 글 · 색 · 크기 · 순서 그대로).
            Text(
              TextLayout.keepWords('탈퇴 후 계정 복구는 불가능합니다'),
              semanticsLabel: '탈퇴 후 계정 복구는 불가능합니다',
              style: ResponsiveHelper.smallStyle(context, color: AppColors.grey500),
            ),
            const SizedBox(height: 16),

            // 통합 안내 박스
            // [DU593b · 판정130 :76 (b) · 장부 033] 중립 면/선 · 본문 글 + 작은 경고 아이콘 · 분명한 주의 제목 — 넓은 빨강 면 0.
            //   네 항목 전문 · 읽기 순서 · 비밀번호/버튼/최종 확인 흐름 그대로(감추거나 접지 않는다).
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded,
                          size: 18, color: AppColors.error),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          TextLayout.keepWords('탈퇴 시 아래 사항을 확인해주세요'),
                          semanticsLabel: '탈퇴 시 아래 사항을 확인해주세요',
                          style: ResponsiveHelper.smallStyle(context,
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  for (final text in <String>[
                    '프로필 및 개인정보 즉시 삭제',
                    '업로드한 서류 삭제 (신분증, 통장사본 등)',
                    '진행 중인 지원·공고 자동 취소',
                    '탈퇴 후 30일간 재가입 제한',
                  ])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('• ',
                              style: ResponsiveHelper.tinyStyle(context,
                                  color: AppColors.textPrimary)),
                          Expanded(
                            child: Text(TextLayout.keepWords(text),
                                semanticsLabel: text,
                                style: ResponsiveHelper.tinyStyle(context,
                                        color: AppColors.textPrimary)
                                    .copyWith(height: 1.4)),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // 비밀번호 입력
            Text(
              '비밀번호 확인',
              style: ResponsiveHelper.bodyStyle(context)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _passwordCtrl,
              obscureText: _obscure,
              decoration: InputDecoration(
                hintText: '현재 비밀번호 입력',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
                errorText: _errorMsg,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscure ? Icons.visibility_off : Icons.visibility,
                    size: 20,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              onSubmitted: (_) => _doDelete(),
            ),
            const SizedBox(height: 20),

            // 버튼
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _isLoading ? null : () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('취소'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  // [DU529 · 감사128 L3] 둘째 단계 '탈퇴하기'는 최종 확인창(showDangerConfirm)을 여는 버튼이다 —
                  //   빨강 채움을 중립 외곽선 · 중립 글자로 낮춘다. 실제 탈퇴는 셋째 확인창의 빨강 버튼 뒤에만 일어난다.
                  child: OutlinedButton(
                    onPressed: _isLoading ? null : _doDelete,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      side: const BorderSide(color: AppColors.grey300),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: AppColors.textSecondary),
                          )
                        : Text(
                            '탈퇴하기',
                            style: ResponsiveHelper.bodyStyle(context).copyWith(
                                color: AppColors.textSecondary,
                                fontWeight: FontWeight.w600),
                          ),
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
