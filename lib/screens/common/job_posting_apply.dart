part of 'job_posting_screen.dart';

// 공고 상세 — 이용 제한 안내 · 하단 지원 바 · 서류 준비 시트 · 업무 상세 시트 · 지도 · 지원 확인
extension _JobPostingApply on _JobPostingScreenState {
  /// [DU591c] 이용 제한 안내 — 본문 스크롤 영역 첫 블록(진입 첫 화면에서 앱 바 바로 아래 · 사업장 이름 위)에서 읽는다.
  ///   문장 · 역할(meta 14 · textSecondary · 흰 면 5.92) · 낱말 사이 줄바꿈 · 원문 읽는 이름은 DU591b 그대로 · 여러 줄이라 시작 정렬(가운데 0).
  ///   끝 시각은 날짜 덩어리('2030년 12월 31일') · 시각 덩어리('오후 11시 59분까지') 안에서 줄을 바꾸지 않는다(둘 사이에서만 · _noticeDisplay).
  Widget _buildApplyBlockNotice(BuildContext context) {
    final g = _gutter(context);
    final notice = _applyBlockNotice!;
    return Padding(
      padding: EdgeInsets.fromLTRB(g, 16, g, 0),
      child: Text(_noticeDisplay(notice),
          semanticsLabel: notice, style: ConceptText.meta()),
    );
  }

  /// 이용 제한 안내의 끝 시각(restrictionEndLabel 꼴 + '까지')을
  ///   날짜 · 시각 두 덩어리로 묶는다(TextLayout.unit) — 줄은 두 덩어리 사이와 나머지 낱말 사이에서만 바뀐다. 끝 시각이 없는 갈래(기한 없음)는 keepWords 그대로.
  ///   표시 글만 바뀐다 — 안내 문장 · 읽는 이름(semanticsLabel = 원문) · 판정식 그대로.
  static final RegExp _untilChunk = RegExp(r'(\d{4}년 \d{1,2}월 \d{1,2}일) ((?:오전|오후) \d{1,2}시(?: \d{1,2}분)?까지)');

  static String _noticeDisplay(String notice) {
    final m = _untilChunk.firstMatch(notice);
    if (m == null) return TextLayout.keepWords(notice);
    return '${TextLayout.keepWords(notice.substring(0, m.start))}${TextLayout.unit(m.group(1)!)} '
        '${TextLayout.unit(m.group(2)!)}${TextLayout.keepWords(notice.substring(m.end))}';
  }

  // ── 하단 버튼 바 ──────────────────────────────

  Widget _buildBottomBar(BuildContext context) {
    final theme = Theme.of(context);
    final isClosed = _isEffectivelyClosed;
    final count = _totalSelectedCount;

    // 관리자 미리보기: 하단 닫기 버튼 제거 (앱바 뒤로가기로 충분)
    if (widget.mode == TODetailMode.adminPreview) {
      return const SizedBox.shrink();
    }

    // 내 지원에서 진입: Application 상태에 맞는 CTA (마감된 공고 버튼 없음)
    if (widget.myApplication != null) {
      return _buildApplicationBottomBar(context);
    }

    // 버튼 텍스트 & 활성 여부
    final String buttonText;
    final bool isDisabled;
    // 이용 제한이면 버튼 글은 행동 이름만(아래 !_isApplyable 갈래) — 안내 글은 본문 머리 _buildApplyBlockNotice 가 그린다(판정175 §3-3).
    String? blockNotice;
    // 서류 미완료 차단 여부 — 신분증·통장 관련만 바텀시트로 안내
    final bool isDocumentBlock = !isClosed && !_isApplyable && _isDocumentBlocked;

    if (_detailsPending) {
      // [L33] 슬롯·내 지원을 확정하기 전에는 지원할 수 없다.
      buttonText = '불러오는 중이에요';
      isDisabled = true;
    } else if (isClosed) {
      // [INVITE-CAPACITY] 인원이 찬 것은 공고가 끝난 것이 아니다(취소가 나오면 다시 열린다).
      // [CP05] Q6 버튼·상태 — 해요체로 통일(같은 바의 `모집 인원이 찼어요`와 같은 말투).
      buttonText = _closedByCapacityOnly ? '모집 인원이 찼어요' : '마감된 공고예요';
      isDisabled = true;
    } else if (isDocumentBlock) {
      // 서류 미완료: 버튼 활성 유지 → 탭 시 지원 준비 바텀시트
      buttonText = '지원 준비하기';
      isDisabled = false;
    } else if (!_isApplyable) {
      // 블랙리스트·페널티·본인인증 차단: 기존대로 버튼 비활성
      // 이용 제한은 사유 · 효과를 읽는 안내로 옮기고 버튼은 행동 이름만 — [DU591c] 안내 자리 = 본문 머리(고정 바 = 주 CTA).
      blockNotice = _applyBlockNotice;
      buttonText = blockNotice != null ? '지원하기' : (_applyBlockReason ?? '지원 불가');
      isDisabled = true;
    } else if (_isApplying) {
      buttonText = '처리 중...';
      isDisabled = true;
    } else if (count == 0) {
      // [ISG2-CTA] 고를 것이 있을 때만 고르라고 한다.
      buttonText = _hasSelectableWork
          ? '지원할 업무를 선택해 주세요'
          : '지금 지원할 수 있는 업무가 없어요';
      isDisabled = true;
    } else {
      // 320dp·2.0 에서 '지원하/기'로 끊겼다 — 버튼은 행동만, 선택 수는 위 줄(selectionNote)
      buttonText = '지원하기';
      isDisabled = false;
    }

    // [CP05] 정밀 §8 — 하단 주행동 바: 좌우 gutter, 주CTA 16/700 최소 52·r12(내용이 늘면 자연 높이), 선택 수 메타 14.
    final g = _gutter(context);
    return SafeArea(
      top: false,
      child: Container(
        padding: EdgeInsets.fromLTRB(g, 12, g, 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          boxShadow: [
            BoxShadow(
              color: AppColors.shadow08, // [R6-B J38] 그림자 검정 0.08 = 토큰
              blurRadius: 12,
              offset: const Offset(0, -3),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
          if (!isDisabled && !_isApplying && count > 0 && _applyBlockReason == null) ...[
            Text('$count개 업무 선택됨',
                textAlign: TextAlign.center,
                style: ConceptText.meta().copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
          ],
          // 이용 제한 안내 줄은 본문 머리로 옮겼다 — 고정 바 = 선택 수 줄(있을 때) + 주 CTA.
          SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: isDisabled
                ? null
                : (isDocumentBlock
                    ? () => _showDocumentReadinessSheet(context)
                    : _showConfirmAndApply),
            style: ElevatedButton.styleFrom(
              // 서류 미완료: brandSurface 면 + brand 글(보조 행동 · B5 I1 · 경고색 사용 안 함)
              backgroundColor: isDisabled
                  ? null
                  : (isDocumentBlock ? AppColors.brandSurface : theme.primaryColor),
              foregroundColor: isDisabled
                  ? null
                  : (isDocumentBlock ? AppColors.brand : AppColors.textOnDark),
              disabledBackgroundColor: AppColors.grey100,
              disabledForegroundColor: AppColors.grey400,
              // 주 행동 최소 높이 52(글자 배율이 크면 늘어난다)
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              textStyle: ConceptText.button().copyWith(fontFamily: 'NotoSansKR'),
            ),
            child: _isApplying
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.textOnDark.withValues(alpha: 0.8),
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Text('처리 중'),
                    ],
                  )
                // [DU1] 비활성 안내 문구의 320dp·2.0 음절 끊김은 잔여(시험이 문구 정확 일치로 버튼을 찾는다 — 정규화 후 처리)
                // [CP05] 주행동 글자는 낱말 단위로만 줄을 바꾼다(B 에서 `선택해 주/세요` 같은 음절 끊김 0). 의미 이름은 원문.
                : Text(TextLayout.keepWords(buttonText),
                    semanticsLabel: buttonText, textAlign: TextAlign.center),
          ),
          ),
          ],
        ),
      ),
    );
  }

  // ── 지원 준비 바텀시트 ─────────────────────────

  /// 서류 미완료 상태에서 '지원 준비하기' 버튼 탭 시 표시하는 바텀시트.
  /// 신분 확인(①)·급여정보(②) 완료 여부를 체크 상태로 표시하고
  /// '지원 준비하기' → DocumentManagementScreen 으로 이동.
  void _showDocumentReadinessSheet(BuildContext context) {
    final user = context.read<UserProvider>().currentUser;
    if (user == null) return;

    // (idCardImagePath 신규 flow + idCardImageUrl legacy 양쪽 허용)
    final hasId = user.hasIdDocument;
    // [PII-DOC-R1.5.4] 급여정보 줄 복구 — 계좌 3필드 + 통장사본 등록 여부.
    //   canonical getter를 쓴다(예전 인라인 계산은 accountHolder를 빠뜨렸다).
    final hasWage = user.hasBankAccount && user.hasBankbookDocument;

    DialogHelper.showSheet<void>(
      context,
      useRootNavigator: true,
      // 320·2.0 에서 내용이 아래로 246px 넘쳐 '지원 준비하기'·'나중에'가 화면 밖이었다 —
      //   내용 높이만큼 열고(isScrollControlled), 넘치면 스크롤한다.
      isScrollControlled: true,
      builder: (ctx) => SingleChildScrollView(
        child: Padding(
        padding: EdgeInsets.fromLTRB(
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 24),
          ResponsiveHelper.spacing(context, 20),
          ResponsiveHelper.spacing(context, 16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 본문색, 낱말 단위(B320 '필요해/요'). 읽기 이름은 원문.
            Text(TextLayout.keepWords('지원 준비가 필요해요'),
                semanticsLabel: '지원 준비가 필요해요',
                style: ResponsiveHelper.subtitleStyle(context)
                    .copyWith(fontWeight: FontWeight.bold, color: AppColors.textPrimary)),
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text(TextLayout.keepWords('일자리에 지원하려면\n아래 정보를 먼저 등록해주세요.'),
                // grey500(2.68) → 보조색, 낱말 단위(B320 '등록/해주세요')
                style: ResponsiveHelper.bodyStyle(context)
                    .copyWith(color: AppColors.textSecondary, height: 1.5)),
            SizedBox(height: ResponsiveHelper.spacing(context, 20)),
            _buildReadinessRow(context, '신분 확인', '신분증 등록', hasId),
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            _buildReadinessRow(context, '급여정보', '계좌 및 통장사본 등록', hasWage),
            SizedBox(height: ResponsiveHelper.spacing(context, 24)),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const DocumentManagementScreen()),
                  );
                },
                // 대표색 토큰·높이 52(공고 하단 CTA 와 같다)
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.brand,
                  foregroundColor: AppColors.textOnDark,
                  minimumSize: const Size.fromHeight(52),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 14)),
                  textStyle: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.bold),
                ),
                child: const Text('지원 준비하기'),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Center(
              child: TextButton(
                onPressed: () => Navigator.pop(ctx),
                // grey400(1.88) → 보조색, 터치 48. 스타일은 textStyle 로(Text style 이 전경색을 덮는다 — DU267)
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.textSecondary,
                  minimumSize: const Size(48, 48),
                  textStyle: ResponsiveHelper.bodyStyle(context, fontWeight: FontWeight.w600),
                ),
                child: const Text('나중에'),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  /// 지원 준비 바텀시트의 항목 행 — 상태 아이콘 (! 미완료 / ✓ 완료)
  /// 빈 원(radio_button_unchecked)은 체크박스처럼 보이므로 상태 아이콘으로 명확히 구분
  Widget _buildReadinessRow(
      BuildContext context, String label, String sublabel, bool isDone) {
    // 하드코딩 색(#22C55E 2.3·#9CA3AF 2.5) → 토큰. 완료 = successBg 원·successDark, 미완료 = grey100 원·보조색.
    final mark = isDone ? AppColors.successDark : AppColors.textSecondary;
    return Row(
      children: [
        // 상태 아이콘: 완료 = 체크 원, 미완료 = ! 원
        Container(
          width: ResponsiveHelper.iconSize(context, 24),
          height: ResponsiveHelper.iconSize(context, 24),
          decoration: BoxDecoration(
            color: isDone ? AppColors.successBg : AppColors.grey100,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: isDone
                ? Icon(Icons.check_rounded,
                    size: ResponsiveHelper.iconSize(context, 14),
                    color: mark)
                : Text('!',
                    style: TextStyle(
                      fontSize: ResponsiveHelper.iconSize(context, 13),
                      fontWeight: FontWeight.w700,
                      color: mark,
                      height: 1.0,
                    )),
          ),
        ),
        SizedBox(width: ResponsiveHelper.spacing(context, 12)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary)
                      .copyWith(fontWeight: FontWeight.w600)),
              Text(isDone ? '등록 완료' : '등록 필요',
                  style: ResponsiveHelper.smallStyle(context, color: mark)),
            ],
          ),
        ),
        if (isDone)
          Text('완료',
              style: ResponsiveHelper.smallStyle(context, color: AppColors.successDark)
                  .copyWith(fontWeight: FontWeight.w600)),
      ],
    );
  }

  // ── Helper 위젯 ───────────────────────────────

  /// 순 근무시간을 한국어 형식으로 반환 (예: "8시간", "7시간 30분")
  String _netTimeKorean(WorkDetailModel work) {
    try {
      // [F293-WAGE-01] 하루 예상 금액과 **같은 분 계산** — 종료 < 시작만 다음날 · 종료 = 시작은 24시간으로 만들지 않는다 ·
      //   원문에 시각이 없던 자료(기본 09–18)는 말하지 않는다. 예전에는 종료 = 시작을 24시간으로 셌다.
      final net = work.scheduleFromSource
          ? ExpectedDailyWage.netMinutesOf(work.startTime, work.endTime, work.breakMinutes)
          : null;
      if (net == null || net <= 0) return '';
      final h = net ~/ 60;
      final m = net % 60;
      if (m == 0) return '$h시간';
      if (h == 0) return '$m분';
      return '$h시간 $m분';
    } catch (_) {
      return '';
    }
  }

  /// 휴게시간 문자열 (예: "(휴게 1시간)", "(휴게 30분)")
  String _breakTimeStr(WorkDetailModel work) {
    final mins = work.breakMinutes;
    if (mins <= 0) return '';
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return '(휴게 $m분)';
    if (m == 0) return '(휴게 $h시간)';
    return '(휴게 $h시간 $m분)';
  }

  // ── 업무유형 상세 바텀시트 ──────────────────────

  // 업무 상세 바텀시트 — 순서: 업무명 → 한줄설명 → 이미지 → 업무상세 → 근무정보 → 급여 → 모집 → 조건
  // DraggableScrollableSheet는 backgroundColor:transparent 필수 → 직접 호출 허용 (CLAUDE.md 예외)
  // useRootNavigator:true → UserRootScreen의 BottomNavigationBar까지 Dim 처리
  void _showWorkTypeDetail(
      BuildContext context, WorkDetailModel work, BusinessWorkTypeModel? workType) {
    showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        builder: (context, scrollController) => Container(
          decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              // 드래그 핸들
              Container(
                margin: const EdgeInsets.symmetric(vertical: 12),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.grey300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: () {
                    final cp = ResponsiveHelper.cardPadding(context);
                    return EdgeInsets.fromLTRB(
                      cp.left, 4, cp.right,
                      max(cp.bottom, MediaQuery.viewPaddingOf(context).bottom),
                    );
                  }(),
                  children: [
                    // ── 1. 업무명 ──────────────────────────
                    // 본문색, 식별 단위
                    Text(
                      TextLayout.identity(work.workType),
                      semanticsLabel: work.workType,
                      style: ResponsiveHelper.titleStyle(context)
                          .copyWith(fontWeight: FontWeight.bold, height: 1.3, color: AppColors.textPrimary),
                    ),

                    // ── 2. 한줄 설명 ────────────────────────
                    if (workType?.oneLineIntro != null &&
                        workType!.oneLineIntro!.isNotEmpty) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                      // grey600 → 보조색, 낱말 단위(W360 '일이에/요')
                      Text(
                        TextLayout.keepWords(workType.oneLineIntro!),
                        semanticsLabel: workType.oneLineIntro!,
                        style: ResponsiveHelper.bodyStyle(context)
                            .copyWith(color: AppColors.textSecondary, height: 1.4),
                      ),
                    ],

                    // ── 3. 업무 이미지 gallery (있을 때만, placeholder 금지) ──
                    if (workType != null &&
                        (workType.thumbnailUrl != null ||
                            workType.images?.isNotEmpty == true)) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                      _buildWorkTypeImages(context, workType),
                    ],

                    // ── 3b. 업무 상세 설명 (이미지 뒤, 구분선 앞) ──
                    // 이미지 없음: 한줄설명 → 업무상세 → 구분선
                    // 이미지 있음: 한줄설명 → 이미지 → 업무상세 → 구분선
                    if (workType?.description != null &&
                        workType!.description!.isNotEmpty) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.all(
                            ResponsiveHelper.spacing(context, 14)),
                        // 대표색 4% 면·10% 선 → 바탕색 면(선 없음), 낱말 단위
                        decoration: BoxDecoration(
                          color: AppColors.background,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          TextLayout.keepWords(workType.description!),
                          semanticsLabel: workType.description!,
                          style: ResponsiveHelper.bodyStyle(context).copyWith(
                            height: 1.6,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ],

                    // ── 구분선 ──────────────────────────────
                    SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                    const Divider(height: 1, color: AppColors.grey200),
                    SizedBox(height: ResponsiveHelper.spacing(context, 20)),

                    // ── 근무 정보 ────────────────────────────
                    _buildInfoBlock(
                      context,
                      '근무 시간',
                      () {
                        final t = '${work.startTime} ~ ${work.endTime}';
                        final net = _netTimeKorean(work);
                        return net.isNotEmpty ? '$t  ·  실근무 $net' : t;
                      }(),
                    ),
                    if (_breakTimeStr(work).isNotEmpty) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                      Text(
                        _breakTimeStr(work)
                            .replaceAll('(', '')
                            .replaceAll(')', ''),
                        style: ResponsiveHelper.smallStyle(context)
                            .copyWith(color: AppColors.textSecondary), // grey500 2.68
                      ),
                    ],

                    SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                    // ── 급여 ────────────────────────────────
                    _buildInfoBlock(
                      context,
                      '급여',
                      () {
                        // [F293-WAGE-01] 시급 업무는 하루 예상(주) + 시급(보조) · 지급 시기는 '지급' 으로 구분.
                        final e = ExpectedDailyWage.forWorkDetail(work);
                        final line = ExpectedWageText.combined(e);
                        // 알려진 비시급 유형만 여기로 온다 — 누락 단가는 '급여 확인 필요'.
                        final base = line ?? '${work.wageTypeLabel} ${ExpectedWageText.rawWage(work.wage)}';
                        final sched = work.payScheduleTypeLabel;
                        return sched.isNotEmpty
                            ? '$base  ·  ${line != null ? '지급 ' : ''}$sched'
                            : base;
                      }(),
                      // [DU577b] 업무 상세 시트 급여 값 = brand(판정170 §5 · BL-04) — 값 문장 · 정산 방식 표기 그대로.
                      valueColor: AppColors.brand,
                    ),
                    // [F293-WAGE-01] 하루 예상 금액의 계산 범위 고지(정본 문구 그대로).
                    if (ExpectedDailyWage.forWorkDetail(work).isEstimate) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                      Text(
                        ExpectedWageText.disclosure,
                        style: ResponsiveHelper.smallStyle(context)
                            .copyWith(color: AppColors.textSecondary),
                      ),
                    ],
                    if (work.payScheduleDetail.isNotEmpty) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                      Text(
                        '입금 예정  ${work.payScheduleDetail}',
                        style: ResponsiveHelper.smallStyle(context)
                            .copyWith(color: AppColors.textSecondary), // tiny grey400 1.88
                      ),
                    ],
                    if (work.taxDeductionType != InsuranceRateModel.typeNone) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.receipt_long_outlined,
                              size: ResponsiveHelper.iconSize(context, 14), color: AppColors.textSecondary),
                          const SizedBox(width: 4),
                          Text(
                            InsuranceRateModel.typeLabel(
                                work.taxDeductionType),
                            style: ResponsiveHelper.smallStyle(context)
                                .copyWith(color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                      if (DeductionPolicy.workerGuide(work.taxDeductionType) case final guide?) ...[
                        SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                        Text(
                          TextLayout.keepWords(guide),
                          semanticsLabel: guide,
                          style: ResponsiveHelper.smallStyle(context)
                              .copyWith(color: AppColors.textSecondary),
                        ),
                      ],
                    ],

                    SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                    // ── 모집 인원 ────────────────────────────
                    _buildInfoBlock(
                        context, '모집 인원', '${work.requiredCount}명'),

                    // ── 근무 조건 섹션 (있을 때만) ───────────
                    if (workType != null &&
                        (workType.duties != null ||
                            workType.workEnvironment != null ||
                            workType.requirements != null ||
                            workType.precautions != null)) ...[
                      SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                      const Divider(height: 1, color: AppColors.grey200),
                      SizedBox(height: ResponsiveHelper.spacing(context, 20)),

                      // 주요 업무 — 핵심 정보, 앞에 배치
                      if (workType.duties != null) ...[
                        _buildInfoBlock(
                            context, '주요 업무', workType.duties!),
                        SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                      ],

                      // 근무 환경
                      if (workType.workEnvironment != null) ...[
                        _buildInfoBlock(
                            context, '근무 환경', workType.workEnvironment!),
                        SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                      ],

                      // 지원 조건
                      if (workType.requirements != null) ...[
                        _buildInfoBlock(
                            context, '지원 조건', workType.requirements!),
                        SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                      ],

                      // 유의사항 — warning card 유지
                      if (workType.precautions != null)
                        CommonWidgets.infoCard(
                          context: context,
                          message: workType.precautions!,
                          icon: Icons.warning_amber_outlined,
                          color: AppColors.warningDark,
                        ),
                    ],

                    SizedBox(height: ResponsiveHelper.spacing(context, 32)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWorkTypeImages(
      BuildContext context, BusinessWorkTypeModel workType) {
    final images = <String>[];
    if (workType.thumbnailUrl != null) images.add(workType.thumbnailUrl!);
    if (workType.images != null) images.addAll(workType.images!);
    if (images.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 180,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: images.length,
        itemBuilder: (_, i) => GestureDetector(
          // 탭 → 전체화면 뷰어 (찾아오는 길과 동일한 컴포넌트 재사용)
          // BoxFit.contain · 핀치줌 · 확대 후 드래그 · 좌우 스와이프 모두 지원
          onTap: () => CommonWidgets.showImagePreview(
            context, images, initialIndex: i),
          child: Container(
            width: 240,
            margin: EdgeInsets.only(right: ResponsiveHelper.spacing(context, 12)),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ImageHelper.buildCachedImage(images[i],
                  fit: BoxFit.cover, memCacheWidth: 720, memCacheHeight: 540),
            ),
          ),
        ),
      ),
    );
  }

  /// 정보 블록 — 작은 라벨(grey) + 본문 텍스트 계층 구조
  /// 폼 스타일의 회색 박스 없이 읽기 전용 정보 화면에 적합
  Widget _buildInfoBlock(
    BuildContext context,
    String label,
    String value, {
    Color? valueColor,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 라벨 tiny grey400 w700 자간(1.88) → small 보조색 w600
        Text(
          label,
          style: ResponsiveHelper.smallStyle(context).copyWith(
            color: AppColors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: ResponsiveHelper.spacing(context, 5)),
        // 값은 낱말 단위(B320 '실근/무'). 읽기 이름은 원문.
        Text(
          TextLayout.keepWords(value),
          semanticsLabel: value,
          style: ResponsiveHelper.bodyStyle(context).copyWith(
            color: valueColor ?? AppColors.textPrimary,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  // ── Actions ───────────────────────────────────

  void _showFullMap(BuildContext context) {
    if (_business?.latitude == null || _business?.longitude == null) {
      ToastHelper.showError('위치 정보가 없습니다');
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => FullMapDialog(business: _business!),
    );
  }

  Future<void> _callPhone(String phone) async {
    try {
      await launchUrl(Uri.parse('tel:$phone'));
    } catch (e) {
      if (mounted) ToastHelper.showError('전화를 걸 수 없습니다');
    }
  }

  /// 선택된 업무 확인 시트 표시 후 지원 실행
  Future<void> _showConfirmAndApply() async {
    if (_isLoading || _detailsPending || _isApplying) return;
    if (_to == null) return;
    // 첫 await(세무 축 조회) **전에** 잠그고 처리 중으로 표시한다.
    //   예전에는 그 조회가 끝날 때까지 `_isApplying` 이 false 라 스피너도 중복 탭 잠금도 없었다(콜드 수 초).
    //   모든 끝(전제조건 화면에서 물러남·선택 없음·시트 닫힘·오류)에서 아래 finally 가 푼다.
    //   (판정 계약 GETSLOTS-05-d·COMPLETE-08-e: 지원 동작 안의 게이트를 이 함수 본문에 둔다 — 따로 떼지 않는다.)
    setState(() => _isApplying = true);
    try {
    // 전제조건 확인
    final user = context.read<UserProvider>().currentUser;
    if (user == null) return;
    // 서버가 보는 세무 축을 클라이언트도 같이 본다.
    //   조회 실패는 막지 않는다 — 최종 판단은 callableApplyToTO가 한다.
    final applyTax = await _takeTaxStatus();
    if (!mounted) return;
    if (!meetsApplyPrerequisites(user,
        isFlexType: _to!.isFlexType, taxStatus: applyTax)) {
      final ok = await ApplyPrerequisitesScreen.show(context, isFlexType: _to!.isFlexType, taxStatus: applyTax);
      if (!ok || !mounted) return;
    }

    // [POSTING-V2-03C.1] 근무일 목록이 불완전하면 지원을 진행하지 않는다.
    //   _allSlots가 비어 있어도 아래 폴백이 _currentWorkDetails로 items를
    //   채우므로, 잘린 데이터 위에서 지원이 성립할 수 있었다.
    //   공고 전체를 잠그지는 않고 slot 의존 action만 막는다.
    if (_to!.isFlexType && _slotLoadError) {
      ToastHelper.showError('근무 일정을 불러오지 못했습니다');
      return;
    }

    // 선택 목록 수집
    // [R7-P4.4E.7A] 카운트와 **같은 목록**을 쓴다. 세는 곳과 보내는 곳이
    //   갈라지면 `N개 업무 선택됨` 과 실제 제출이 어긋난다.
    final List<({SlotModel? slot, WorkDetailModel work})> items = [
      ..._newApplyTargets,
    ];

    if (items.isEmpty) {
      // 아무것도 선택 안 됐으면 전체 업무로 (멀티 날짜 선택 없이 전체 지원).
      //   여기서도 이미 관계가 있는 근무는 넣지 않는다.
      if (_to!.isFlexType) {
        if (_currentWorkDetails.isNotEmpty) {
          for (final wd in _currentWorkDetails.where((w) => !w.isTimeExpired)) {
            if (_relationFor(wd, _currentSlot).blocksNewApplication) continue;
            items.add((slot: _currentSlot, work: wd));
          }
        }
      } else if (_contractSelected.isEmpty) {
        for (final work in _workDetails) {
          if (_relationFor(work, null).blocksNewApplication) continue;
          items.add((slot: null, work: work));
        }
      }
    }

    if (items.isEmpty) {
      if (mounted) ToastHelper.showError('지원할 업무가 없습니다');
      return;
    }

    if (!mounted) return;
    setState(() => _isApplying = true);
    try {
      // 장기 TO: LongTermApplySheet (변경 없음)
      if (_to!.isLongTerm) {
        final works = items.map((i) => i.work).toList();
        if (!mounted) return;
        final result = await LongTermApplySheet.show(
          context: context,
          to: _to!,
          selectedWorks: works,
          businessName: _to!.businessName,
          myApplications: _myApplications,
          // [R7-PAYROLL-POLICY.4C] 이 화면이 `[상세 기준]` 으로 보여준 그 값.
          //   새로 읽지 않는다 — 보여준 것과 보내는 것이 같아야 한다.
          policyRules: _business?.attendanceRules,
        );
        // 기준이 바뀌어 막혔으면 **닫지 않고** 이 화면을 다시 읽는다. 그러면
        //   `[상세 기준]` 이 최신 값을 보여주고, 근로자가 확인한 뒤 다시
        //   지원할 수 있다(자동 재지원 없음).
        if (result?.policyChanged == true && mounted) {
          await _refreshAfterPolicyChange();
          return;
        }
        if (result?.hasChanges == true && mounted) Navigator.pop(context, true);
        return;
      }

      // 단기 TO (flex + contract): Multi Apply Confirm 1회
      // AWD 제거 — BottomSheet depth: 3 → 1
      // 이전: _buildConfirmSheetContent → AWD → ApplyConfirmDialog × N
      // 이후: MultiApplyConfirmSheet (conflict check + consent + CF × N + result)
      // [NOTE] UserTOCard 경로는 ApplyWorkDialog → ApplyConfirmDialog 유지
      final result = await DialogHelper.showSheet<MultiApplyResult>(
        context,
        useRootNavigator: true,
        isScrollControlled: true,
        builder: (ctx) => MultiApplyConfirmSheet(
          items: items,
          to: _to!,
          myApplications: _myApplications,
          // [R7-PAYROLL-POLICY.4C] 이 화면이 보여준 그 값(새 읽기 없음).
          policyRules: _business?.attendanceRules,
        ),
      );
      if (result?.policyChanged == true && mounted) {
        await _refreshAfterPolicyChange();
        return;
      }
      if (result?.hasChanges == true && mounted) Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
    } finally {
      // 전제조건에서 물러남·선택 없음·시트 닫힘 등 모든 끝에서 잠금을 푼다.
      if (mounted) setState(() => _isApplying = false);
    }
  }
}
