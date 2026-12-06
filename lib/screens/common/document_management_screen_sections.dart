part of 'document_management_screen.dart';

// R2-T2 분할 — 신분증·급여정보 카드 · 통장사본 올리기 · 공통 UI 도우미 · 본문은 옮기기만 했다(원래 순서 그대로 · setState → _rebuild 통로, 같은 동작).

extension _DocSections on _DocumentManagementScreenState {
  /// 📄 신원 확인 카드 — 단층 구조 (Nested Card 금지)
  /// 아이템 행 + 구분선 + CTA 버튼으로만 구성
  ///
  /// [V3 FOREIGN-DOCUMENT-FIRST]
  ///   외국인 isIdVerified=true: 가입 중 등록된 외국인등록증과 연결됨
  ///   → 재업로드를 요구하지 않음. 이미지 갱신은 허용 (카드 갱신 등).
  Widget _buildIdCardSection(UserModel user) {
    // [BUG-ID-01] 신규 flow는 idCardImagePath만 저장 → idCardImageUrl 없어도 등록 상태 표시
    final hasIdCard = user.idCardImagePath != null || user.idCardImageUrl != null;
    // [V3 FOREIGN-DOCUMENT-FIRST] 외국인 여부 & 가입 시 등록 완료 여부
    final isForeignRegistered = user.isForeign && user.isIdVerified;

    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.grey200),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow03,
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        children: [
          // ── 아이템 행 ──────────────────────────────────────────────
          Row(
            children: [
              Icon(
                Icons.badge_outlined,
                size: 22,
                // [DU627b · 판정207 §4] 항목 식별 아이콘 = 장식 → 중립 textSecondary(등록됨) / grey400(미등록) — 행의 강조는 오른쪽 상태 칩 하나.
                // 예전 infoDark 는 같은 카드의 brand 단추 · 상태 칩 옆 두 번째 파랑이었다(세무 · 급여 계좌 아이콘도 같은 값).
                color: hasIdCard ? AppColors.textSecondary : AppColors.grey400,
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
              // [DU1 구현137 ②] 세무 머리와 같은 Wrap — B 320×2.0 에서 칩 옆 부제가 '주민등록 / 증 또는 운 / 전면허증' 으로 끊겼다(구현136 관측).
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: ResponsiveHelper.spacing(context, 6),
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isForeignRegistered ? '외국인등록증' : '신분증',
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          isForeignRegistered
                              ? '가입 시 등록됨 — 갱신 시 재업로드 가능'
                              : '주민등록증 또는 운전면허증',
                          style: ResponsiveHelper.tinyStyle(context,
                              color: isForeignRegistered ? AppColors.successDark : AppColors.textSecondary), // [DU1 구현89] 2.68 → textSecondary
                        ),
                      ],
                    ),
                    // [DOCUMENT-VERIFICATION-INTEGRITY-R0] 상태를 그대로 말한다.
                    //
                    //   예전에는 파일이 있기만 하면 '✓ 등록완료'였다. 인식이
                    //   실패했든, 이름이 달랐든, 사용자가 경고를 넘겼든 화면은
                    //   똑같이 초록 체크를 보여줬다 — 그것이 제보된 현상이다.
                    //   '확인 완료'는 사람이 확인한 경우에만 쓴다.
                    if (hasIdCard)
                      _docStatusChip(context, _idCardStatus(user))
                    else
                      // [DU1 후속110 S038] 세무 미등록과 같은 중립 표시(⊖ 미등록) — 이 상태 행에는 탭 동작이 없는데
                      //   chevron 이 '눌러서 이동'처럼 보였다. 등록은 아래 '신분증 등록하기' 버튼이 맡는다.
                      _docStatusChip(context, _DocumentManagementScreenState._unregisteredStatus),
                  ],
                ),
              ),
            ],
          ),

          // ── 구분선 ─────────────────────────────────────────────────
          Padding(
            padding: EdgeInsets.symmetric(
                vertical: ResponsiveHelper.spacing(context, 12)),
            child: const Divider(
                height: 1, thickness: 0.5, color: AppColors.grey200),
          ),

          // [RELEASE-CORRECTION-PRIVACY-INLINE-DISCLOSURE]
          //   올리기 전에 무엇에 쓰이고 누가 언제 열 수 있는지 먼저 말한다.
          //   방침 링크를 눌러야만 알 수 있는 상태로 두지 않는다.
          const PrivacyInlineNotice(
            disclosure: PrivacyDisclosure.idDocument,
            icon: Icons.badge_outlined,
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),

          // ── CTA 버튼 ───────────────────────────────────────────────
          if (hasIdCard)
            // 완료: 경량 텍스트 링크 행 — "다시 등록하기"는 사진 재촬영/재업로드 의미 명확화
            Row(
              children: [
                TextButton(
                  onPressed: _isLoading ? null : _uploadIdCardTap,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    // [DU1 구현129 C128-1] 글자 링크도 터치 최소 48×48(구현128 관측: 높이 N 19 / B 37). 글자·색·배치는 그대로.
                    minimumSize: const Size(48, 48),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: AppColors.grey600,
                  ),
                  child: Text('다시 등록하기',
                      style: ResponsiveHelper.smallStyle(context,
                          color: AppColors.grey600,
                          fontWeight: FontWeight.w500)),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _isLoading ? null : _deleteIdCardTap,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    // [DU1 구현129 C128-1] 글자 링크도 터치 최소 48×48(구현128 관측: 높이 N 19 / B 37). 글자·색·배치는 그대로.
                    minimumSize: const Size(48, 48),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    // [DU1 구현131 C128-2] 인라인 삭제는 글자 링크(채움 없음)라 낮은 강조이고, 색은 작은 글 대비를 넘는 errorDark —
                    //   예전 errorFaded(#EF5350)는 흰 카드 위 3.49:1(작은 글 4.5 미만, 구현128 관측). 확인 dialog 의 강한 red 는 그대로다.
                    foregroundColor: AppColors.errorDark,
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.delete_outline, size: 13),
                    const SizedBox(width: 3),
                    Text('삭제',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.errorDark,
                            fontWeight: FontWeight.w500)),
                  ]),
                ),
              ],
            )
          else if (user.isNationalityUnconfirmed)
            // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 국적 미확정(새 계정) — 두 서류를 같은 틀로 받는다는 것을 말한다.
            _flatPrimaryButton(
              text: '신분증 · 외국인등록증 등록하기',
              onPressed: _isLoading ? null : _uploadIdCardTap,
              icon: Icons.camera_alt,
            )
          else
            // 미등록: 신분증 등록하기 flat primary
            _flatPrimaryButton(
              text: '신분증 등록하기',
              onPressed: _isLoading ? null : _uploadIdCardTap,
              icon: Icons.camera_alt,
            ),
        ],
      ),
    );
  }

  /// 💳 급여정보 준비 카드 — 단층 구조 (Nested Card 금지)
  /// 완료 조건: 계좌정보(은행+계좌번호) + 통장사본 모두 있어야 등록완료
  ///
  /// 6-상태 분기 (verificationStatus 우선, 없으면 문서 존재 여부로 판단):
  ///   B+ (등록 완료): hasBankAccount && hasBankbookDocument
  ///   B (계좌만)   : hasBankAccount && !hasBankbookDocument
  ///   A (미등록)   : !hasBankAccount
  ///
  /// [PII-DOC-R1.5.5] bankVerificationStatus 기반 3분기('확인 완료' /
  ///   '제출 완료' / '확인 필요')를 제거했다. 그 필드에는 값을 쓰는 서버
  ///   코드가 하나도 없다(남은 것은 legacy 정리용 delete뿐). 아무도 만들지
  ///   않는 값으로 "확인 완료"라고 말하면 하지 않은 확인을 했다고 하는 것이고,
  ///   "확인 필요"라고 말하면 해결할 수 없는 할 일을 주는 것이다.
  ///   남는 것은 사실뿐이다 — 등록됐는가.
  ///   지급 가능 여부의 canonical 판정은 R1.6 Payroll Readiness가 맡는다.
  Widget _buildBankInfoSection(UserModel user) {
    // [V3 FOREIGN HOLDER] user.hasBankAccount getter 사용 — accountHolder 포함
    final hasBankAccount = user.hasBankAccount;
    final hasBankbook = user.hasBankbookDocument;

    // ── 우측 상태 뱃지 ────────────────────────────────────────────
    final Widget statusBadge;
    if (hasBankAccount && hasBankbook) {
      // B+: 계좌 + 통장사본 제출 완료.
      //   [DOCUMENT-VERIFICATION-INTEGRITY-R0] 여기가 '등록완료' 초록 체크였다.
      //   제출은 확인이 아니다 — 서버가 기록한 상태를 그대로 말한다.
      statusBadge = _docStatusChip(context, _bankbookStatus(user));
    } else if (hasBankAccount) {
      // B: 계좌만 있고 통장사본 없음 — '미등록' 표시 금지 (BANKBOOK-UX-01 수정)
      statusBadge = Text('계좌 등록됨',
          style: ResponsiveHelper.smallStyle(context,
              color: AppColors.textSecondary, fontWeight: FontWeight.w500));
    } else {
      // A: 완전 미등록
      // [DU1 후속110 S038] 세무·신분증 미등록과 같은 중립 표시 — chevron 은 탭 동작 없는 상태 행에 '이동'을 암시했다.
      statusBadge = _docStatusChip(context, _DocumentManagementScreenState._unregisteredStatus);
    }

    // ── 부제 텍스트 ────────────────────────────────────────────────
    // accountNumber는 AES-CBC 암호화 저장 → 복호화 불가 → 전체 노출 금지
    // bankName은 평문 저장 → 표시 가능
    final String subText;
    if (hasBankAccount && hasBankbook) {
      // B+: V3 완료 — 은행명만 표시 (통장사본 포함 등록 완료)
      subText = user.bankName ?? '급여 계좌 등록됨';
    } else if (hasBankAccount) {
      // B: 계좌만 — 통장사본 미제출
      subText = '${user.bankName!} · 통장사본 등록 필요';
    } else {
      subText = '은행 · 계좌 · 예금주 · 통장사본';
    }

    // [DU1 구현130 C128-3] 제목 · 은행명 묶음 — 아래 머리 Row 에서 상태에 따라 Wrap / Expanded 로 쓴다(위젯 구성은 예전 Column 그대로).
    final Widget titleBlock = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('급여 계좌',
                        style: ResponsiveHelper.bodyStyle(context)
                            .copyWith(fontWeight: FontWeight.w600)),
                    Text(subText,
                        // [DU1 구현89 S038] 2.68:1 → textSecondary
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.textSecondary)),
                  ],
                );

    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.grey200),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow03,
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        children: [
          // ── 아이템 행 ──────────────────────────────────────────────
          Row(
            children: [
              Icon(
                Icons.account_balance_wallet_outlined,
                size: 22,
                // 계좌가 등록되면 아이콘 색상 활성화 (통장사본 여부 무관)
                color: hasBankAccount ? AppColors.textSecondary : AppColors.grey400,
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
              // [DU1 구현130 C128-3] 제출 완료에서는 묶음과 상태 칩을 Wrap 으로 — 한 줄에 들어가면 칩이 예전처럼 오른쪽,
              //   모자라면(좁은 폭 · 큰 글자) 칩이 묶음 아래 줄로 가서 제목 '급여 계좌' 가 음절로 끊기지 않는다
              //   (구현128 관측: B 320×2.0 에서 '급여 계 / 좌'). 계좌만 · 미등록은 예전 Row 배치 그대로.
              // [DU1 구현137 ②] 미등록도 Wrap(B 관측: 부제 '통장 / 사본') — 계좌만(통장사본 없음)은 fixture 가 없어 예전 Row 그대로.
              if (!(hasBankAccount && !hasBankbook))
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    runSpacing: ResponsiveHelper.spacing(context, 6),
                    children: [titleBlock, statusBadge],
                  ),
                )
              else ...[
                Expanded(child: titleBlock),
                // 상태 뱃지 (우측)
                statusBadge,
              ],
            ],
          ),

          // ── 구분선 ─────────────────────────────────────────────────
          Padding(
            padding: EdgeInsets.symmetric(
                vertical: ResponsiveHelper.spacing(context, 12)),
            child: const Divider(
                height: 1, thickness: 0.5, color: AppColors.grey200),
          ),

          // ── CTA ────────────────────────────────────────────────────
          // [PII-DOC-R1.5.5] isVerified / isMismatch / isReviewRequired
          //   세 분기를 제거했다. 모두 bankVerificationStatus 값에 걸려
          //   있었고 그 값을 만드는 서버 코드가 없어 도달 불가였다.
          //   isVerified 분기의 CTA는 아래 등록 완료 분기와 동일했다.
          if (hasBankAccount && hasBankbook)
            // 등록 완료 — 계좌 변경 / 전체 삭제 경량 행
            Row(
              children: [
                TextButton(
                  onPressed: _isLoading ? null : _showBankEditDialog,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    // [DU1 구현129 C128-1] 글자 링크도 터치 최소 48×48(구현128 관측: 높이 N 19 / B 37). 글자·색·배치는 그대로.
                    minimumSize: const Size(48, 48),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: AppColors.grey600,
                  ),
                  child: Text('계좌 변경하기',
                      style: ResponsiveHelper.smallStyle(context,
                          color: AppColors.grey600,
                          fontWeight: FontWeight.w500)),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _isLoading ? null : _deleteBankInfoTap,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    // [DU1 구현129 C128-1] 글자 링크도 터치 최소 48×48(구현128 관측: 높이 N 19 / B 37). 글자·색·배치는 그대로.
                    minimumSize: const Size(48, 48),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    // [DU1 구현131 C128-2] 신분증 삭제와 같은 errorDark(작은 글 대비).
                    foregroundColor: AppColors.errorDark,
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.delete_outline, size: 13),
                    const SizedBox(width: 3),
                    Text('삭제',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.errorDark,
                            fontWeight: FontWeight.w500)),
                  ]),
                ),
              ],
            )
          else if (hasBankAccount && !hasBankbook)
            // B: 계좌만 — 통장사본 등록 유도
            _flatPrimaryButton(
              text: '통장사본 등록하기',
              onPressed: _isLoading ? null : _uploadBankbookImage,
              icon: Icons.camera_alt,
            )
          else
            // A: 완전 미등록
            _flatPrimaryButton(
              text: '급여정보 등록하기',
              onPressed: _showBankEditDialog,
              icon: Icons.add,
            ),
        ],
      ),
    );
  }

  // [12-06 감사5] 본 파일 1,500줄 한도 — 신분증 삭제를 이 묶음으로 옮김(동작 그대로).
  /// 신분증 삭제
  Future<void> _deleteIdCard() async {
    if (_isLoading) return;
    final confirmed = await DialogHelper.showDangerConfirm(
      context,
      title: '신분증 삭제',
      message: '삭제하면 다시 등록해야 합니다.\n등록된 신분증을 삭제하시겠습니까?',
      confirmText: '삭제',
    );

    if (!confirmed || !mounted) return;

    final userProvider = context.read<UserProvider>();
    final user = userProvider.currentUser;

    if (user == null) return;

    _rebuild(() => _isLoading = true);

    try {
      // [HIGH-01] CF callableDeleteIdCard — Firestore 먼저 업데이트 + Storage best-effort 삭제 CF 내부 처리
      await ApiTransport.instance.callRaw(ApiFns.callableDeleteIdCard, {}, timeout: const Duration(seconds: 60));

      await userProvider.refreshCurrentUser();
      if (!mounted) return;

      ToastHelper.showSuccess('신분증이 삭제되었습니다');
      _hasChanges = true;
    } catch (e) {
      debugPrint('❌ 신분증 삭제 실패: $e');
      // [12-06 감사5 D5-02] 결과 모름·방금 바뀜(aborted)이면 다시 읽는다.
      if (e is FirebaseFunctionsException && serverOutcomeUnknownCodes.contains(e.code)) {
        try { await userProvider.refreshCurrentUser(); } catch (_) {}
      }
      if (mounted) ToastHelper.showError(documentActionErrorMessage(e, action: '신분증 삭제'));
    } finally {
      if (mounted) _rebuild(() => _isLoading = false);
    }
  }

  /// 급여정보 수정 다이얼로그
  Future<void> _showBankEditDialog() async {
    // [FC-DOC-02 OWNERSHIP FIX] _BankEditDialog(StatefulWidget)이 customBankCtrl을
    // 직접 소유하고 State.dispose()에서 해제한다. _accountNumberController는
    // Dialog가 초기값을 받아 로컬 컨트롤러로 관리하고, 결과를 _BankEditResult로 반환.

    // [V3 FOREIGN HOLDER] isForeign + 기존 accountHolder 전달
    final user = context.read<UserProvider>().currentUser;
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · server_api_1 §6] 국적 미확정이면 예금주 기준(이름 출처)을 정할 수 없다 —
    //   서버도 NATIONALITY_UNCONFIRMED 로 거절한다. 입력을 받기 전에 서류 먼저라고 말한다.
    if (user != null && user.isNationalityUnconfirmed) {
      ToastHelper.showInfo('신분증 또는 외국인등록증을 먼저 등록해 주세요');
      return;
    }
    final isForeign = user?.isForeign ?? false;
    final initialAccountHolder = user?.accountHolder;

    final result = await showDialog<_BankEditResult>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _BankEditDialog(
        initialBank: _selectedBank,
        initialAccountNumber: _accountNumberController.text,
        isForeign: isForeign,
        initialAccountHolder: initialAccountHolder,
      ),
    );

    if (result == null || !mounted) return;

    // [12-06 감사5 D5-03] 서버(callableUpdateBankAccount)는 호출마다 계좌가 바뀐 것으로 보고 통장사본을 지운다
    //   (암호문 IV 가 매번 달라 같은 계좌인지 판별 불가). 바뀐 게 없으면 부르지 않고, 통장사본이 있으면 지워진다고 먼저 묻는다.
    if (bankEditUnchanged(user, result.bankName, result.accountNumber, result.accountHolder)) {
      ToastHelper.showInfo('바뀐 내용이 없어요');
      return;
    }
    if (user?.hasBankbookDocument ?? false) {
      final go = await DialogHelper.showConfirm(
        context,
        title: '계좌 변경',
        message: '계좌를 바꾸면 등록한 통장사본이 지워져요.\n새 계좌의 통장사본을 다시 올려야 지원할 수 있어요.',
        confirmText: '변경',
      );
      if (!go || !mounted) return;
    }

    final previousBank = _selectedBank; // [BUG-ROLLBACK] 실패 시 롤백용 이전 값 보존
    final previousNumber = _accountNumberController.text;
    _rebuild(() {
      _selectedBank = result.bankName;
      _accountNumberController.text = result.accountNumber; // _saveBankInfo()가 읽는 컨트롤러 동기화
    });
    // [12-06 감사5 D5-10] _saveBankInfo 는 예외를 안에서 처리한다 — 결과(bool)로 되돌린다(은행·번호 둘 다).
    // [V3 FOREIGN HOLDER] 외국인이면 result.accountHolder를 CF로 전달
    final saved = await _saveBankInfo(accountHolder: result.accountHolder);
    if (!saved && mounted) {
      final u = context.read<UserProvider>().currentUser;
      _rebuild(() {
        _selectedBank = u?.bankName ?? previousBank;
        _accountNumberController.text = u?.accountNumber ?? previousNumber;
      });
    }
  }

  /// 통장사본 업로드
  /// [AUD-5 ②-3] callable 실패가 '서버가 기록하지 않았음' 이 확정인 오류인가(입력·권한·상태 거절 등).
  ///   시간 초과 · 연결 끊김 · 내부 오류 · 알 수 없음 · 취소는 결과를 모른다 — false.
  static bool _bankbookMarkDefinitelyFailed(Object e) =>
      e is FirebaseFunctionsException &&
      const {
        ApiCode.invalidArgument,
        ApiCode.failedPrecondition,
        ApiCode.permissionDenied,
        ApiCode.notFound,
        ApiCode.unauthenticated,
        ApiCode.alreadyExists,
        ApiCode.resourceExhausted,
        ApiCode.outOfRange,
        ApiCode.unimplemented,
      }.contains(e.code);

  Future<void> _uploadBankbookImage() async {
    if (_isLoading) return;
    final userProvider = context.read<UserProvider>();
    final user = userProvider.currentUser;
    if (user == null) return;

    _rebuild(() => _isLoading = true); // 피커 전에 설정 — 피커 도중 이중 탭 방지
    _stage('사진을 준비하고 있어요'); // [PERF-L42] 압축 구간 단계 문구

    // [R8-P5] orphan 추적을 URL 이 아니라 Storage 경로로 한다 —
    //   업로드가 더 이상 download URL 을 만들지 않으므로 지울 대상도 경로다.
    String? newBankbookPath;
    try {
      // [V3 FOREIGN HOLDER] 외국인: user.name 기반 예금주 비교 skip (legalName 불일치 오탐)
      // 내국인: user.name 기반 SOFT 이름 검증 유지
      final picked = await DocumentUploadHelper.pickAndVerifyBankbook(
        context,
        user.isForeign ? null : user.name,
        expectedAccountNumber: (user.accountNumber?.isEmpty ?? true) ? null : user.accountNumber,
        // expectedBankName 미사용: 스크린샷 내 은행명 표기가 다양해 오탐 가능성 높음
      );

      if (picked == null || !mounted) return; // finally가 _isLoading 초기화
      final imagePath = picked.path;

      // [R7-P4.4E.11B §16] 이전 경로를 여기서 캡처하지 않는다 — 서버가
      //   검증해서 돌려주는 `previousBankbookPath` 만 삭제 대상이다.

      // 1. 새 이미지 먼저 업로드 — 예외 여부와 무관하게 임시 파일 삭제 보장
      //
      // [R8-P5] uploadImage → uploadImageNoUrl.
      //   uploadImage 는 업로드 뒤 getDownloadURL() 을 한 번 더 부른다.
      //   DEV 실측 warm 약 250ms 짜리 왕복인데, 그렇게 얻은 URL 로 하는 일이 없다:
      //     · 통장사본 열람은 callableGetBankbookSignedUrl(1시간 Signed URL) 전용이고
      //       ([V3] worker_detail_dialog — bankbookImageUrl 직접 노출 금지)
      //     · callableGetUsersBatch 는 응답에서 이 필드를 지워서 보낸다
      //   그러면서도 **영구 토큰이 박힌 다운로드 URL** 이 PII 문서에 대해 만들어져
      //   Firestore 에 저장되고 있었다. 신분증은 [BUG-ID-01] 로 이미 이 경로를 막았다 —
      //   통장사본만 남아 있었다.
      _stage('사진을 올리고 있어요');
      final storagePath = 'users/${user.uid}/bankbook_${DateTime.now().millisecondsSinceEpoch}.jpg';
      bool uploadOk = false;
      try {
        _lastUploadPct = -1; // [PERF-L42] 보낸 비율을 단계 문구로
        uploadOk = await _storageService.uploadImageNoUrl(imagePath, storagePath,
            onProgress: _uploadProgress);
      } finally {
        // TMP-01: pickAndVerifyBankbook이 반환한 임시 압축 파일.
        try { await File(imagePath).delete(); } catch (_) {}
      }

      if (!uploadOk) {
        if (mounted) ToastHelper.showError('이미지 업로드에 실패했습니다');
        return;
      }

      // 2. CF로 통장사본 canonical state 기록 — Admin SDK 경유로 직접 쓰기 차단 준수
      //    [DOCUMENT-VERIFICATION-INTEGRITY-R0] storagePath 직통 + 기기 확인 근거.
      //    [R8-P5] imageUrl 미전달 — 서버가 canonical 로 쓰는 값은 storagePath 하나다.
      _stage('등록하고 있어요');
      newBankbookPath = storagePath; // CF 호출 전 Storage orphan 추적
      final markData = await ApiTransport.instance.callRaw(ApiFns.callableMarkBankbookVerified, {
        'storagePath': storagePath,
        'selfCheck': picked.selfCheck,
      }, timeout: const Duration(seconds: 60));
      newBankbookPath = null; // CF 성공 — Storage 정리 불필요

      // 3. 기존 이미지 삭제 (best-effort)
      //
      // [R7-P4.4E.11B §16·§17] 예전엔 **클라이언트가 자기 로컬 모델의**
      //   `bankbookImagePath`/`bankbookImageUrl` 을 그대로 믿고 지웠다.
      //   그 값이 (패치 전에 심어진) 신분증 경로라면 신분증 object 가
      //   삭제됐다 — 통장사본 교체가 다른 서류를 파괴하는 경로였다.
      //
      //   이제 서버가 트랜잭션에서 읽은 값을 통장사본 술어로 검증해
      //   `previousBankbookPath` 로 돌려준다. 그 값만 지운다.
      //   경로 문법을 클라이언트에 복제하지 않는다.
      final prev = (markData is Map)
          ? (markData as Map)['previousBankbookPath'] as String?
          : null;
      // [PERF-L42] 서버(callableMarkBankbookVerified)가 같은 거래에서 옛 경로를 정리 목록에 올리고
      //   응답 전에 지운다(functions/src/index.ts — arrayUnion(safePrevPath) · await srvDrainBankbookCleanup).
      //   그래서 평소에는 클라이언트가 같은 파일을 한 번 더 지우지 않는다. 서버가 아직 못 지웠다고 알릴 때만
      //   (`cleanupPending == true`) 예전처럼 한 번 지운다 — 지워도 지우지 않아도 안전하다(서버가 다시 시도한다).
      final cleanupPending = (markData is Map) &&
          (markData as Map)['cleanupPending'] == true;
      if (cleanupPending && prev != null && prev.isNotEmpty) {
        try {
          await _storageService.deleteImage(prev);
        } catch (e) {
          debugPrint('⚠️ 기존 통장사본 삭제 실패 (무시): $e');
        }
      }

      await userProvider.refreshCurrentUser();
      if (!mounted) return;

      _hasChanges = true;
      ToastHelper.showSuccess('통장사본이 등록되었습니다');
    } catch (e) {
      // [R8-P5] CF 실패 시 업로드된 통장사본 Storage orphan 방지 (경로 기반 — 신분증과 동일)
      // [AUD-5 ②-3] 단, **서버가 기록하지 않았다고 확정된 실패**일 때만 지운다. 시간 초과 · 연결 끊김처럼 결과를 모르는
      //   실패에서 지우면, 서버가 이미 현재 통장사본으로 등록한 파일을 앱이 지워 users 는 '등록' 인데 파일이 없게 됐다.
      //   결과를 모르면 지우지 않고 users 문서를 다시 읽어 실제로 등록됐는지 확인한다(등록됐으면 성공으로 맞춘다).
      var committed = false;
      if (newBankbookPath != null) {
        if (_bankbookMarkDefinitelyFailed(e)) {
          try { await _storageService.deleteImage(newBankbookPath); } catch (_) {}
        } else {
          try {
            await userProvider.refreshCurrentUser();
            committed = userProvider.currentUser?.bankbookImagePath == newBankbookPath;
          } catch (_) {}
        }
      }
      if (committed) {
        _hasChanges = true;
        if (mounted) ToastHelper.showSuccess('통장사본이 등록되었습니다');
      } else if (mounted) {
        ToastHelper.showError('통장사본 등록에 실패했습니다');
      }
    } finally {
      if (mounted) _rebuild(() { _isLoading = false; _loadingMessage = null; });
    }
  }

  // ============================================================
  // 공통 UI 헬퍼 위젯
  // ============================================================

  /// 플랫 기본 버튼 — Gradient 없음, ALfit Blue 단색
  Widget _flatPrimaryButton({
    required String text,
    required VoidCallback? onPressed,
    IconData? icon,
  }) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          // [DU1 구현89 S038] 옛 #1565C0 이 같은 화면 단계 원(브랜드 #3859E8)·앱 주 행동색과 달랐다 — 브랜드 토큰(흰 글자 5.58:1).
          backgroundColor: AppColors.brand,
          foregroundColor: AppColors.textOnDark,
          elevation: 0,
          padding: EdgeInsets.symmetric(
              vertical: ResponsiveHelper.spacing(context, 10)),  // 14→10: 카드 시각 무게 경감
          // [DU1 구현89 S038] 실측 48 — 공통 기준 주 버튼 최소 52(여백은 그대로, 최소값만).
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12)),
          disabledBackgroundColor: AppColors.grey200,
          disabledForegroundColor: AppColors.grey500,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18),
              SizedBox(width: ResponsiveHelper.spacing(context, 6)),
            ],
            // [R7-P2-1 후속 H6-D] 320dp·글자 2.0 에서 '신분증 등록하기' 가
            //   Row 를 0.3px~30px 넘겼다(측정). 아이콘과 함께 놓이는 라벨은
            //   남는 폭 안에서 줄어들게 한다 — 버튼이 잘려 나가지 않는다.
            Flexible(
              child: Text(text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ResponsiveHelper.bodyStyle(context,
                      color: AppColors.textOnDark, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }

  /// 섹션 헤더 (settings_screen.dart 동일 스타일)
  ///   [DU485] 설정 화면은 DU241 에서 16 bold 본문색 · 아이콘 없음으로 바뀌었는데 여기는 옛 양식(grey500 작은 글자 + 아이콘 · grey50 위 약 2.6)이었다.
  ///   설정의 `_buildSectionHeader` 와 같은 정의로 맞춘다. 원문 그대로(짧은 두세 낱말).
  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: EdgeInsets.only(left: ResponsiveHelper.spacing(context, 4)),
      child: Text(
        title,
        style: const TextStyle(
            fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.textPrimary),
      ),
    );
  }

  /// 안내 배너 (CommonWidgets.infoCard 대체)
  Widget _buildInfoBanner({
    required String message,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 14),
        vertical: ResponsiveHelper.spacing(context, 10),
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              message,
              style: ResponsiveHelper.tinyStyle(context, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
