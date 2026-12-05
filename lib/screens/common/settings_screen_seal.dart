part of 'settings_screen.dart';

// R2-T2 분할 — 서명 · 인감/날인 · 본문은 옮기기만 했다(setState → _rebuild 통로, 같은 동작).

/// [DEVICE-GP-SEAL] 못 그리는 이미지를 Flutter 기본 오류 위젯에 맡기면
///   사용자에게 `Exception: Invalid image data` 가 그대로 보인다.
///   무엇이 잘못됐고 무엇을 하면 되는지 한국어로 말한다.
Widget _unreadableImageNote(BuildContext context, String what) {
  return Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Text(
        '$what 이미지를 읽지 못했어요 · 다시 등록해 주세요',
        textAlign: TextAlign.center,
        style: ResponsiveHelper.smallStyle(context, color: AppColors.error),
      ),
    ),
  );
}


extension _SettingsSeal on _SettingsScreenState {
  Widget _buildSignatureCard(BuildContext context, UserModel? user) {
    final theme = Theme.of(context);
    final signatureBase64 = user?.signatureBase64;
    final hasSignature = signatureBase64 != null && signatureBase64.isNotEmpty;

    // [PERF-FIX] base64 변경 시에만 재디코딩 — build마다 decode 방지
    if (hasSignature && signatureBase64 != _cachedSignatureBase64) {
      _cachedSignatureBase64 = signatureBase64;
      // 깨진 base64 는 build 중에 던진다 — 화면 전체를 잃지 않는다.
      try {
        _cachedSignatureBytes = base64Decode(signatureBase64);
      } catch (_) {
        _cachedSignatureBytes = null;
      }
    } else if (!hasSignature) {
      _cachedSignatureBase64 = null;
      _cachedSignatureBytes = null;
    }

    return Container(
      decoration: CommonWidgets.compactCardDecoration(),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: ResponsiveHelper.spacing(context, 12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Container(
                width: ResponsiveHelper.spacing(context, 34),
                height: ResponsiveHelper.spacing(context, 34),
                decoration: BoxDecoration(
                  color: theme.primaryColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.draw_outlined,
                    color: theme.primaryColor,
                    size: ResponsiveHelper.iconSize(context, 18)),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('내 서명',
                        style: ResponsiveHelper.bodyStyle(context)
                            .copyWith(fontWeight: FontWeight.w600)),
                    Text(
                      hasSignature
                          ? '등록됨 · 계약서 서명 시 자동 사용'
                          : '미등록 · 계약서 서명에 사용됩니다',
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.grey500),
                    ),
                  ],
                ),
              ),
            ]),
            if (hasSignature) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 10)),
              Container(
                width: double.infinity,
                height: 58,
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.grey200),
                  borderRadius: BorderRadius.circular(8),
                  color: AppColors.grey50,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _cachedSignatureBytes == null
                      ? _unreadableImageNote(context, '서명')
                      : Image.memory(
                          _cachedSignatureBytes!,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) =>
                              _unreadableImageNote(context, '서명'),
                        ),
                ),
              ),
            ],
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _registerSignature(context),
                  icon: const Icon(Icons.edit_outlined, size: 14),
                  label: Text(hasSignature ? '변경' : '등록',
                      style: ResponsiveHelper.smallStyle(context)),
                  style: OutlinedButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                        vertical: ResponsiveHelper.spacing(context, 8)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              ),
              if (hasSignature) ...[
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _deleteSignature(context),
                    // [DU525] 삭제 '진입' 버튼은 중립 외곽선 — 빨강은 뒤따르는 확인창(confirmColor)에만 둔다.
                    icon: const Icon(Icons.delete_outline,
                        size: 14, color: AppColors.textSecondary),
                    label: Text('삭제',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.textSecondary)),
                    style: OutlinedButton.styleFrom(
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 8)),
                      side: const BorderSide(color: AppColors.grey300),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ),
              ],
            ]),
          ],
        ),
      ),
    );
  }

  Future<void> _registerSignature(BuildContext context) async {
    final userProvider = context.read<UserProvider>();
    final uid = userProvider.currentUser?.uid;
    final bytes = await showSignaturePad(context, title: '내 서명 등록');
    if (bytes == null || !mounted) return;
    if (uid == null) return;

    try {
      // [SEC-SS01] 서명 이미지 크기 제한 — Firestore 문서 1MB 한계 방어
      if (bytes.length > 500000) {
        if (mounted) ToastHelper.showError('서명 이미지가 너무 큽니다. 더 작게 그려주세요.');
        return;
      }
      final b64 = base64Encode(bytes);
      await ApiTransport.instance.callRaw(ApiFns.callableSaveUserSignature, {'signatureBase64': b64},
          timeout: const Duration(seconds: 60));
      // [impl_12 · PERF-L43] users 전체 재적재(전역 로딩·FCM·미서명 계약) 대신 서버가 확정한 값만 반영한다.
      userProvider.applyConfirmedSignature(uid: uid, signatureBase64: b64);
      if (mounted) ToastHelper.showSuccess('서명이 등록되었습니다');
    } catch (e) {
      if (mounted) ToastHelper.showError('서명 등록에 실패했습니다');
    }
  }

  Future<void> _deleteSignature(BuildContext context) async {
    final userProvider = context.read<UserProvider>();
    final uid = userProvider.currentUser?.uid;
    final confirm = await DialogHelper.showConfirm(
      context,
      title: '서명 삭제',
      message: '등록된 서명을 삭제하시겠습니까?',
      confirmText: '삭제',
      confirmColor: AppColors.error,
    );
    if (confirm != true || !mounted) return;
    if (uid == null) return;

    try {
      await ApiTransport.instance.callRaw(ApiFns.callableSaveUserSignature, {'signatureBase64': null},
          timeout: const Duration(seconds: 60));
      userProvider.applyConfirmedSignature(uid: uid, signatureBase64: null); // [impl_12 · PERF-L43]
      if (mounted) ToastHelper.showSuccess('서명이 삭제되었습니다');
    } catch (e) {
      if (mounted) ToastHelper.showError('서명 삭제에 실패했습니다');
    }
  }

  // ── 사업자 날인 등록 카드 (도장 이미지 / 직접 서명 선택) ────────────────


  /// [R7-P4.4E.3A] 고용주 날인 **상태만** 보여주는 카드 (SubAdmin).
  ///
  ///   등록·변경·삭제 CTA 를 주지 않는다. 등록할 수 있는 사람은 사업장
  ///   owner 뿐이고, 여기서 저장하면 호출자 **본인** 날인이 기록돼
  ///   계약서 사업주란과는 무관한 값이 생긴다(P4.4C §9 — SubAdmin 에게
  ///   인감을 등록하라고 하지 않는다).
  ///
  ///   상태는 Home 이 쓰는 준비 판정과 **같은 것**을 읽는다. 못 읽은 것을
  ///   '미등록' 으로 접지 않는다 — 실제로는 등록돼 있는데 사업장 관리자에게
  ///   헛된 요청을 하게 만든다.
  Widget _buildEmployerSealStatusCard(BuildContext context) {
    return ValueListenableBuilder<FirstPostingReadinessSnapshot>(
      valueListenable: FirstPostingReadinessStore.current,
      builder: (ctx, snap, _) {
        // [PERF-L16 근본 수정] 다시 세는 동안에도 아는 값을 그린다(공용 판단 `displayValue`).
        final r = snap.displayValue;

        late final String title;
        late final String body;
        late final IconData icon;
        late final Color tone;

        if (snap.status == FirstPostingReadinessStatus.failed) {
          icon = Icons.cloud_off_rounded;
          tone = AppColors.grey500;
          title = '사업주 날인';
          body = '상태를 확인하지 못했어요';
        } else if (r == null) {
          icon = Icons.hourglass_empty_rounded;
          tone = AppColors.grey400;
          title = '사업주 날인';
          body = '확인 중이에요';
        } else if (r.sealReady) {
          icon = Icons.verified_rounded;
          tone = AppColors.success;
          title = '사업주 날인';
          body = '등록됨 · 계약서 사업주란에 사용됩니다';
        } else if (r.sealUnknown) {
          icon = Icons.help_outline_rounded;
          tone = AppColors.grey500;
          title = '사업주 날인';
          body = '상태를 확인할 수 없어요\n사업장 관리자에게 확인하세요';
        } else {
          icon = Icons.error_outline_rounded;
          tone = AppColors.warningDark;
          title = '사업주 날인';
          body = '미등록 · 사업장 관리자에게 등록을 요청하세요';
        }

        return Container(
          decoration: CommonWidgets.compactCardDecoration(),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 16),
              vertical: ResponsiveHelper.spacing(context, 12),
            ),
            child: Row(
              children: [
                Container(
                  width: ResponsiveHelper.spacing(context, 34),
                  height: ResponsiveHelper.spacing(context, 34),
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon,
                      color: tone,
                      size: ResponsiveHelper.iconSize(context, 18)),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.w600)),
                      Text(
                        body,
                        style: ResponsiveHelper.tinyStyle(context,
                            color: AppColors.grey500),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSealCard(BuildContext context, UserModel? user) {
    // 사업장 조회 중
    if (_isSealLoading) {
      return Container(
        decoration: CommonWidgets.compactCardDecoration(),
        padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 20)),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Theme.of(context).primaryColor,
            ),
          ),
        ),
      );
    }

    // [J14] 사업장 조회 실패 — 미등록으로 단정하지 않는다(등록 안내 대신 다시 시도).
    if (_resolvedBusinessId == null && _businessLookupFailed) {
      return Container(
        decoration: CommonWidgets.compactCardDecoration(),
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: ResponsiveHelper.spacing(context, 10),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text('사업장 정보를 확인하지 못해 날인 설정을 보여 드리지 못했어요',
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary)),
            ),
            TextButton(
              onPressed: () async {
                _rebuild(() => _isSealLoading = true);
                await _loadBusinessSeal();
              },
              child: Text('다시 시도',
                  style: ResponsiveHelper.smallStyle(context,
                      color: Theme.of(context).primaryColor, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
    }

    // 사업장 미등록 — 먼저 사업장 등록 안내
    if (_resolvedBusinessId == null) {
      return Container(
        decoration: CommonWidgets.compactCardDecoration(),
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: ResponsiveHelper.spacing(context, 14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: ResponsiveHelper.spacing(context, 34),
                  height: ResponsiveHelper.spacing(context, 34),
                  decoration: BoxDecoration(
                    color: AppColors.grey200,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.verified_outlined,
                      color: AppColors.grey400,
                      size: ResponsiveHelper.iconSize(context, 18)),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('사업주 날인',
                          style: ResponsiveHelper.bodyStyle(context).copyWith(
                              fontWeight: FontWeight.w600,
                              color: AppColors.grey500)),
                      SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                      Text('사업장 등록 후 설정 가능합니다',
                          style: ResponsiveHelper.tinyStyle(context,
                              color: AppColors.grey400)),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 10)),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () async {
                  await NavigationHelper.push<void>(
                    context,
                    destination: const BusinessListScreen(),
                  );
                  if (!mounted) return;
                  // 사업장 등록 후 돌아오면 날인 정보 새로고침
                  _rebuild(() => _isSealLoading = true);
                  await _loadBusinessSeal();
                },
                icon: Icon(Icons.add_business_outlined,
                    size: ResponsiveHelper.iconSize(context, 14)),
                label: Text('사업장 등록하기',
                    style: ResponsiveHelper.smallStyle(context,
                        color: Theme.of(context).primaryColor,
                        fontWeight: FontWeight.w600)),
                style: OutlinedButton.styleFrom(
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 8)),
                  side: BorderSide(color: Theme.of(context).primaryColor),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // [R7-P4.4E.3] 값을 **복사해 들고 있지 않는다.**
    //
    //   예전에는 `_loadBusinessSeal()` 이 initState 에서 한 번 읽어 둔
    //   `_businessSealBase64` 를 그렸다. 관리 탭 root 는 IndexedStack 안에서
    //   계속 살아 있고 재진입 시 다시 읽는 곳이 없다. 그래서 Home 의 준비
    //   카드에서 인감을 등록하면(그쪽은 **다른 인스턴스**다) Home 은 완료로
    //   바뀌는데 관리 탭은 계속 '미등록' 이었다 — 같은 값을 두고 두 화면이
    //   다른 말을 한 것이다.
    //
    //   바로 옆 서명 카드는 처음부터 `user.signatureBase64` 를 build 때
    //   읽고 있었다. 인감도 같은 규칙으로 맞춘다. 저장 경로가 이미
    //   서버 성공 뒤 provider 에 확정 값을 반영하므로(`applyConfirmedSeal` · impl_12 — 예전 `refreshUserData()`) provider 가 알리면 여기까지 닿는다.
    // [R7-P4.4E.3A] 계약서 사업주란에 들어가는 것은 **사업장 owner 의 날인**
    //   이다(P4.4C). 호출자 자신의 날인이 아니다.
    //
    //   여기는 `users/{callerUid}.sealBase64` 를 그리는 자리라, 호출자가
    //   owner 인 동안만 맞는 말이었다. SubAdmin 에게는 본인 날인을 고용주
    //   날인인 것처럼 보여 줬고 — 개인 날인이 있으면 '등록됨' 이라고 했다.
    //   그 날인은 계약 writer 가 쓰지 않으므로 준비되지 않았는데 되었다고
    //   말한 셈이다. 등록 버튼도 눌러 봐야 그 칸을 채우지 못한다.
    //
    //   owner 날인을 직접 읽을 수는 없다 — `users/{uid}` get 은 본인과
    //   SUPER_ADMIN 만이다(firestore.rules). 그래서 Home 이 이미 쓰고 있는
    //   준비 판정을 **같이** 본다. 새 조회도, 새 listener 도 만들지 않는다.
    if (user?.isSubAdmin == true) {
      return _buildEmployerSealStatusCard(context);
    }

    final sealBase64 = user?.sealBase64;
    final hasSeal = sealBase64 != null && sealBase64.isNotEmpty;
    final isStamp = (user?.sealType ?? _sealType) == 'stamp';

    // [PERF-FIX] base64 변경 시에만 재디코딩 — build마다 decode 방지
    if (hasSeal && sealBase64 != _cachedSealBase64) {
      _cachedSealBase64 = sealBase64;
      try {
        _cachedSealBytes = base64Decode(sealBase64);
      } catch (_) {
        _cachedSealBytes = null;
      }
    } else if (!hasSeal) {
      _cachedSealBase64 = null;
      _cachedSealBytes = null;
    }

    return Container(
      decoration: CommonWidgets.compactCardDecoration(),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: ResponsiveHelper.spacing(context, 12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 헤더
            // [UI-BALANCE.38] 큰 글자에서 제목·설명이 3줄이 되면 아이콘 상자가 세로 가운데에 떠 제목과 어긋났다
            //   (392·2.0 기기). 한 줄 높이가 상자보다 클 때만 제목 첫 줄에 맞춘다 — 기본 크기는 예전 가운데 정렬.
            Builder(builder: (context) {
            final box = ResponsiveHelper.spacing(context, 34);
            final lineH = MediaQuery.textScalerOf(context)
                    .scale(ResponsiveHelper.bodyStyle(context).fontSize ?? 15) * 1.35;
            final topAlign = lineH > box;
            return Row(
                crossAxisAlignment: topAlign ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                children: [
              Container(
                margin: EdgeInsets.only(top: topAlign ? (lineH - box) / 2 : 0),
                width: ResponsiveHelper.spacing(context, 34),
                height: ResponsiveHelper.spacing(context, 34),
                decoration: BoxDecoration(
                  // [DU525] 분류색 아이콘 면 → 중립(메뉴 행 아이콘 상자 DU241 과 같은 grey100 · grey600).
                  color: AppColors.grey100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.verified_outlined,
                    color: AppColors.grey600,
                    size: ResponsiveHelper.iconSize(context, 18)),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('인감/서명',
                        style: ResponsiveHelper.bodyStyle(context)
                            .copyWith(fontWeight: FontWeight.w600)),
                    Text(
                      hasSeal
                          ? '등록됨 · 계약서 서명 시 자동 사용'
                          : '미등록 · 계약서 사업주란에 사용됩니다',
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.grey500),
                    ),
                  ],
                ),
              ),
            ]);
            }),

            SizedBox(height: ResponsiveHelper.spacing(context, 12)),

            // 도장/서명 방식 선택 탭
            Container(
              decoration: BoxDecoration(
                color: AppColors.grey100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(children: [
                _SealTypeTab(
                  label: '도장 이미지',
                  icon: Icons.image_outlined,
                  selected: isStamp,
                  onTap: () {
                    if (!isStamp) _rebuild(() => _sealType = 'stamp');
                  },
                ),
                _SealTypeTab(
                  label: '직접 서명',
                  icon: Icons.draw_outlined,
                  selected: !isStamp,
                  onTap: () {
                    if (isStamp) _rebuild(() => _sealType = 'signature');
                  },
                ),
              ]),
            ),

            // 등록된 이미지 미리보기
            if (hasSeal) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 10)),
              Container(
                width: double.infinity,
                height: 70,
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.grey200),
                  borderRadius: BorderRadius.circular(8),
                  color: AppColors.grey50,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _cachedSealBytes == null
                      ? _unreadableImageNote(context, '인감/서명')
                      : Image.memory(
                          _cachedSealBytes!,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) =>
                              _unreadableImageNote(context, '인감/서명'),
                        ),
                ),
              ),
            ],

            SizedBox(height: ResponsiveHelper.spacing(context, 10)),

            // 등록/변경/삭제 버튼
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: isStamp
                      ? () => _registerSeal(context, user)
                      : () => _registerBusinessSignature(context, user),
                  icon: Icon(
                    isStamp ? Icons.upload_outlined : Icons.draw_outlined,
                    size: 14,
                  ),
                  label: Text(hasSeal ? '변경' : '등록',
                      style: ResponsiveHelper.smallStyle(context)),
                  style: OutlinedButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                        vertical: ResponsiveHelper.spacing(context, 8)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              ),
              if (hasSeal) ...[
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _deleteSeal(context, user),
                    // [DU525] 삭제 '진입' 버튼은 중립 외곽선 — 빨강은 뒤따르는 확인창(confirmColor)에만 둔다.
                    icon: const Icon(Icons.delete_outline,
                        size: 14, color: AppColors.textSecondary),
                    label: Text('삭제',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.textSecondary)),
                    style: OutlinedButton.styleFrom(
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 8)),
                      side: const BorderSide(color: AppColors.grey300),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ),
              ],
            ]),
          ],
        ),
      ),
    );
  }

  Future<void> _callSaveSeal(String? b64, String sealType) async {
    // [R2-T2] 서버 호출 창구(A2) — 응답은 보지 않는다(callRaw · 60초 = 플러그인 기본값).
    await ApiTransport.instance.callRaw(ApiFns.callableSaveSeal, {'sealBase64': b64, 'sealType': sealType},
        timeout: const Duration(seconds: 60));
  }

  // [impl_23] 기기 사진 고르기 단일 실행(`ImageHelper.exclusive`) — 출처 시트가 뜨기 전 연타의 두 번째 탭은
  //   시트·피커를 다시 열지 않는다(진행 중이면 아무것도 하지 않음 = 취소와 같다). 저장까지 한 흐름으로 묶는다.
  Future<void> _registerSeal(BuildContext context, UserModel? user) =>
      ImageHelper.exclusive<void>(() => _registerSealLocked(context, user));

  Future<void> _registerSealLocked(BuildContext context, UserModel? user) async {
    if (user == null) return;

    final userProvider = context.read<UserProvider>();
    final source = await ImageHelper.showImageSourceBottomSheet(context);
    if (source == null || !mounted) return;

    // [SIM-PICKER-CACHE] 인감 이미지 — picker 가 cache 에 만든 UUID 사본·scaled_ 는
    //   `readAsBytes()` 로 메모리에 올린 뒤에는 쓰지 않는다. 그 직후 이 선택의 것만 지운다.
    final pickScope = await PickerCacheScope.begin();
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        imageQuality: 80,
        maxWidth: 600,
      );
      await pickScope.capture(picked?.path);
      if (picked == null || !mounted) return;

      try {
        final bytes = await picked.readAsBytes();
        // 마지막 소비자 — 이후로는 메모리의 bytes 만 쓴다.
        await pickScope.release();
        if (bytes.length > 500000) {
          if (mounted) ToastHelper.showError('이미지가 너무 큽니다. 더 작은 이미지를 선택해 주세요.');
          return;
        }
        final b64 = base64Encode(bytes);
        await _callSaveSeal(b64, 'stamp');
        // [impl_12 · PERF-L43] 서버가 쓴 두 필드(sealBase64·sealType)만 반영 — 전체 재적재 0.
        userProvider.applyConfirmedSeal(uid: user.uid, sealBase64: b64, sealType: 'stamp');
        if (!mounted) return;
        _rebuild(() {
          _sealType = 'stamp';
        });
        ToastHelper.showSuccess('도장이 등록되었습니다');
      } catch (e) {
        // [P4.4B-SEAL-01] 예전에는 원인을 하나로 뭉개고 로그도 남기지 않았다.
        //   권한 거부·네트워크·서버 거절이 같은 문장이라, 관리자는 다시 눌러야
        //   하는지 다른 이미지를 골라야 하는지 알 수 없었다.
        debugPrint('❌ 도장 등록 실패: $e');
        if (mounted) ToastHelper.showError(_sealErrorMessage(e));
      }
    } finally {
      // 취소·화면 이탈·선택 예외도 이 선택이 만든 것은 남기지 않는다(여러 번 불러도 안전).
      await pickScope.release();
    }
  }

  /// [P4.4B-SEAL-01] 인감/서명 저장 실패 — 원인별로 다음 행동이 다르다.
  String _sealErrorMessage(Object e) {
    if (e is FirebaseFunctionsException) {
      return switch (e.code) {
        ApiCode.unauthenticated => '로그인이 만료됐어요\n다시 로그인한 뒤 등록해주세요',
        ApiCode.permissionDenied => '이 계정에는 날인을 등록할 권한이 없어요',
        // 서버가 크기·형식을 거절한 경우 — 다시 눌러도 같다.
        ApiCode.invalidArgument => '이미지를 등록할 수 없어요\n더 작고 선명한 이미지로 다시 시도해주세요',
        ApiCode.unavailable || ApiCode.deadlineExceeded =>
          '네트워크가 불안정해요\n잠시 후 다시 시도해주세요',
        _ => '등록하지 못했어요\n잠시 후 다시 시도해주세요',
      };
    }
    return '등록하지 못했어요\n잠시 후 다시 시도해주세요';
  }

  Future<void> _registerBusinessSignature(
      BuildContext context, UserModel? user) async {
    if (user == null) return;

    final userProvider = context.read<UserProvider>();
    final bytes = await showSignaturePad(context, title: '사업주 서명');
    if (bytes == null || !mounted) return;

    try {
      if (bytes.length > 500000) {
        if (mounted) ToastHelper.showError('서명 이미지가 너무 큽니다. 더 작게 그려주세요.');
        return;
      }
      final b64 = base64Encode(bytes);
      await _callSaveSeal(b64, 'signature');
      userProvider.applyConfirmedSeal(uid: user.uid, sealBase64: b64, sealType: 'signature'); // [impl_12 · PERF-L43]
      if (!mounted) return;
      _rebuild(() {
        _sealType = 'signature';
      });
      ToastHelper.showSuccess('서명이 등록되었습니다');
    } catch (e) {
      // [P4.4B-SEAL-01] 사업주 서명도 도장과 같은 저장 경로(callableSaveSeal)다.
      debugPrint('❌ 사업주 서명 등록 실패: $e');
      if (mounted) ToastHelper.showError(_sealErrorMessage(e));
    }
  }

  Future<void> _deleteSeal(BuildContext context, UserModel? user) async {
    if (user == null) return;

    final userProvider = context.read<UserProvider>();
    final confirm = await DialogHelper.showConfirm(
      context,
      title: '날인 삭제',
      message: '등록된 날인을 삭제하시겠습니까?',
      confirmText: '삭제',
      confirmColor: AppColors.error,
    );
    if (confirm != true || !mounted) return;

    try {
      await _callSaveSeal(null, 'stamp');
      userProvider.applyConfirmedSeal(uid: user.uid, sealBase64: null, sealType: 'stamp'); // [impl_12 · PERF-L43]
      if (!mounted) return;
      // 화면 값은 provider 에서 다시 읽는다 — 여기서 따로 들고 있지 않는다.
      _rebuild(() => _sealType = 'stamp');
      ToastHelper.showSuccess('날인이 삭제되었습니다');
    } catch (e) {
      // [P4.4B-SEAL-01] 삭제 실패를 조용히 넘기면 화면은 지워진 것처럼 보이고
      //   서버에는 남는다 — 다음 계약에 옛 날인이 찍힌다.
      debugPrint('❌ 날인 삭제 실패: $e');
      if (mounted) ToastHelper.showError(_sealErrorMessage(e));
    }
  }
}

// ── 날인 방식 선택 탭 버튼 ──────────────────────────────────────────
class _SealTypeTab extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _SealTypeTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          margin: const EdgeInsets.all(3),
          padding: EdgeInsets.symmetric(
            vertical: ResponsiveHelper.spacing(context, 8),
          ),
          decoration: BoxDecoration(
            color: selected ? AppColors.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: AppColors.shadow06,
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    )
                  ]
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: ResponsiveHelper.iconSize(context, 14),
                // [DU529 · 감사128 L2] 방식 선택은 경고 상태가 아니다 — 선택 아이콘 · 글자만 brand(이 자리만 · 전역 치환 0).
                color: selected ? AppColors.brand : AppColors.grey500,
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              // [DU241] 큰 글자에서 탭 폭을 넘쳤다(320·2.0 baseline 18px) — 남은 폭 안에서 낱말 단위로 줄을 바꾼다.
              Flexible(
                child: Text(
                  TextLayout.keepWords(label),
                  semanticsLabel: label,
                  textAlign: TextAlign.center,
                  style: ResponsiveHelper.smallStyle(
                    context,
                    color: selected ? AppColors.brand : AppColors.textSecondary,
                  ).copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
