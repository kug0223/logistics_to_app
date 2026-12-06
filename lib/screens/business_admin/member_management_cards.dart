part of 'member_management_screen.dart';

// 멤버 관리 화면의 카드·초대 창(멤버 카드 · 대기 중 초대 카드 · 초대 대화상자).

class _MemberCard extends StatelessWidget {
  final BusinessMemberModel member;
  final String? businessName; // 다중 사업장 시 소속 사업장명, 단일 시 null
  final VoidCallback onEdit;
  final VoidCallback onRemove;
  final bool canEdit; // false이면 편집·삭제 메뉴 숨김 (SubAdmin은 읽기 전용)

  const _MemberCard({
    required this.member,
    this.businessName,
    required this.onEdit,
    required this.onRemove,
    this.canEdit = true,
  });

  List<String> _activePerms() {
    final p = member.permissions;
    return [for (final perm in Perm.values) if (perm.flagOf(p)) perm.label];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final activePerms = _activePerms();

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow04,
            blurRadius: 6,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 14),
          vertical: ResponsiveHelper.spacing(context, 12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: theme.primaryColor.withValues(alpha: 0.12),
              child: Text(
                member.name.isNotEmpty ? member.name[0] : '?',
                style: ResponsiveHelper.bodyStyle(context).copyWith(
                    color: theme.primaryColor, fontWeight: FontWeight.bold),
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 이름 줄 = [이름 · 메뉴 48](초대 카드와 같은 구조) — 전화 · 칩 행이 메뉴 폭만큼 넓어져 B 에서 전화 전문이 한 줄에 들어간다.
                  //   이름은 말줄임 없이 자연 분할(긴 한 낱말은 가운데에서만), 전화는 별도 행에서 전문(번호 안 줄바꿈 0) · 읽기 색.
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          TextLayout.identity(member.name),
                          semanticsLabel: member.name,
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (canEdit)
                        InkWell(
                          onTap: () => AppMenuSheet.show(
                            context: context,
                            headerTitle: member.name,
                            headerSubtitle: member.phone != null
                                ? FormatHelper.formatPhone(member.phone!)
                                : null,
                            headerAvatarLetter:
                                member.name.isNotEmpty ? member.name[0] : '?',
                            headerAvatarColor: theme.primaryColor,
                            itemGroups: [
                              [
                                AppMenuSheetItem(
                                  icon: Icons.tune,
                                  label: '권한 수정',
                                  color: theme.primaryColor,
                                  onTap: onEdit,
                                ),
                              ],
                              [
                                AppMenuSheetItem(
                                  icon: Icons.person_remove_outlined,
                                  label: '멤버 제거',
                                  color: AppColors.error,
                                  isDanger: true,
                                  onTap: onRemove,
                                ),
                              ],
                            ],
                          ),
                          borderRadius: BorderRadius.circular(8),
                          // 누르는 영역 48×48(아이콘 크기 · 중앙 그대로), 아이콘 색 grey400 → textTertiary(흰 카드 5.25)
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: Center(
                              child: Icon(Icons.more_vert,
                                  color: AppColors.textTertiary,
                                  size: ResponsiveHelper.iconSize(context, 20)),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (member.phone != null) ...[
                    SizedBox(height: ResponsiveHelper.spacing(context, 2)),
                    Text(
                      TextLayout.unit(FormatHelper.formatPhone(member.phone!)),
                      semanticsLabel: FormatHelper.formatPhone(member.phone!),
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.textSecondary),
                    ),
                  ],
                  if (businessName != null) ...[
                    SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                    Row(
                      children: [
                        Icon(
                          Icons.storefront_outlined,
                          size: ResponsiveHelper.iconSize(context, 11),
                          color: AppColors.grey500,
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 3)),
                        Flexible(
                          child: Text(
                            businessName!,
                            style: ResponsiveHelper.tinyStyle(context,
                                color: AppColors.grey500),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                  SizedBox(height: ResponsiveHelper.spacing(context, 5)),
                  if (activePerms.isNotEmpty)
                    Wrap(
                      spacing: ResponsiveHelper.spacing(context, 4),
                      runSpacing: ResponsiveHelper.spacing(context, 3),
                      children: activePerms
                          .map((label) => Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal:
                                      ResponsiveHelper.spacing(context, 7),
                                  vertical:
                                      ResponsiveHelper.spacing(context, 2),
                                ),
                                decoration: BoxDecoration(
                                  color: theme.primaryColor
                                      .withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                      color: theme.primaryColor
                                          .withValues(alpha: 0.25)),
                                ),
                                child: Text(
                                  label,
                                  style: ResponsiveHelper.tinyStyle(context,
                                          color: theme.primaryColor)
                                      .copyWith(fontWeight: FontWeight.w600),
                                ),
                              ))
                          .toList(),
                    )
                  else
                    Text(
                      '권한 없음',
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.textTertiary), // grey400 1.88 → 5.25(흰 카드)
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── 초대 대기 카드 ──────────────────────────────────────────────

class _PendingInvitationCard extends StatelessWidget {
  final MemberInvitationModel invitation;
  final VoidCallback onCancel;

  const _PendingInvitationCard({
    required this.invitation,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final elapsed = AppClock.now().difference(invitation.createdAt);
    final elapsedLabel = elapsed.inHours < 1
        ? '방금 전'
        : elapsed.inHours < 24
            ? '${elapsed.inHours}시간 전'
            : '${elapsed.inDays}일 전';

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      // [판정51] 초대 대기 카드 = 흰 면 · 중립 테두리(같은 화면 멤버 카드와 같음) — 노란 전체 면 대신 작은 시계 칸 · 안내 글만 따뜻한 경고 강조
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.grey200),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: ResponsiveHelper.spacing(context, 12),
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: AppColors.conceptAmberSurface,
              child: Icon(
                Icons.schedule,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.conceptAmberInk,
              ),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            // 이름 줄 = [이름 · '취소'], 전화 · 안내는 아래에서 넓은 폭(취소 동작 · 색 · 크기 그대로)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          TextLayout.identity(invitation.targetName),
                          semanticsLabel: invitation.targetName,
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      TextButton(
                        onPressed: onCancel,
                        style: TextButton.styleFrom(
                          foregroundColor: AppColors.textSecondary, // [판정52] 확인창 진입 = 중립(흰 위 5.92) — 위험색은 확인창 최종 실행에만
                          padding: EdgeInsets.symmetric(
                            horizontal: ResponsiveHelper.spacing(context, 8),
                          ),
                        ),
                        child: Text('취소',
                            style: ResponsiveHelper.smallStyle(context,
                                    color: AppColors.textSecondary)
                                .copyWith(fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                  if (invitation.targetPhone != null)
                    Text(
                      TextLayout.unit(FormatHelper.formatPhone(invitation.targetPhone!)),
                      semanticsLabel: FormatHelper.formatPhone(invitation.targetPhone!),
                      style: ResponsiveHelper.tinyStyle(context,
                          color: AppColors.textSecondary),
                    ),
                  Text(
                    TextLayout.keepWords('초대 발송 $elapsedLabel · 3일 내 미수락 시 자동 만료'),
                    semanticsLabel: '초대 발송 $elapsedLabel · 3일 내 미수락 시 자동 만료',
                    style: ResponsiveHelper.tinyStyle(context,
                        color: AppColors.conceptAmberInk), // [판정51] 발송 · 자동 만료 안내 = 작은 따뜻한 경고 강조
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── 초대 다이얼로그 ──────────────────────────────────────────────

class _InviteDialog extends StatefulWidget {
  final String businessId;
  final String businessName;

  const _InviteDialog({required this.businessId, required this.businessName});

  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  final _service = MemberService();
  final _phoneCtrl = TextEditingController();
  final _phoneFmt = PhoneNumberFormatter(); // L3: rebuild마다 새 인스턴스 방지
  Map<String, dynamic>? _found;
  bool _searching = false;
  bool _sending = false;
  MemberPermissions _permissions = MemberPermissions.none();

  @override
  void dispose() {
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final phone = _phoneCtrl.text.replaceAll('-', '').trim();
    if (phone.isEmpty) return;
    setState(() {
      _searching = true;
      _found = null;
    });
    try {
      final result = await _service.findUserByPhone(phone);
      if (!mounted) return;
      setState(() => _found = result);
      if (result == null) {
        ToastHelper.showError('해당 전화번호로 가입된 근무자를 찾을 수 없습니다');
      }
    } on PhoneLookupAmbiguous {
      // [Q44 · 12-05] 여러 계정 = 미가입이 아니다.
      if (mounted) ToastHelper.showError(PhoneLookupAmbiguous.message);
    } catch (e) {
      if (mounted) ToastHelper.showError('검색 중 오류가 발생했습니다. 다시 시도해주세요.');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _send() async {
    if (_found == null || !_permissions.hasAnyPermission) return;
    setState(() => _sending = true);

    try {
      final userProvider = context.read<UserProvider>();
      final currentUser = userProvider.currentUser;
      if (currentUser == null) {
        ToastHelper.showError('로그인 정보를 찾을 수 없습니다');
        setState(() => _sending = false);
        return;
      }

      final checkResults = await Future.wait([
        _service.isAlreadyMember(widget.businessId, _found!['uid']),
        _service.hasPendingInvitation(widget.businessId, _found!['uid']),
      ]);
      if (!mounted) return;
      if (checkResults[0]) {
        ToastHelper.showError('이미 멤버로 등록된 사용자입니다');
        return; // L1: finally가 _sending=false 처리
      }
      if (checkResults[1]) {
        ToastHelper.showError('이미 초대가 발송된 사용자입니다');
        return; // L1: finally가 _sending=false 처리
      }

      await _service.sendInvitation(
        businessId: widget.businessId,
        businessName: widget.businessName,
        targetUid: _found!['uid'],
        targetName: _found!['name'],
        targetPhone: _found!['phone'],
        invitedBy: currentUser.uid,
        invitedByName: currentUser.name,
        permissions: _permissions,
      );

      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      ToastHelper.showSuccess('${_found!['name']}님에게 초대를 발송했습니다');
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ToastHelper.showError(actionErrorMessage(e, fallback: '초대 발송 중 오류가 발생했습니다'));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canSend =
        _found != null && _permissions.hasAnyPermission && !_sending;

    return PopScope(
      canPop: !_sending,
      child: Dialog(
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        clipBehavior: Clip.antiAlias,
        insetPadding:
            const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── 헤더 ──
              // 넓은 그라데이션 띠 · 흰 제목을 걷었다.
              //   흰 면 · 작은 brand 타일 · 진한 제목 · 사업장명 textSecondary(전문 · 말줄임 없음) · 중립 닫기(grey600) ·
              //   아래 옅은 구분선(공용 AppModalHeader 와 같은 grey200). 좁거나 큰 글자에서 제목 옆 칸이 모자라면
              //   타일 · 닫기 줄 아래로 제목 · 사업장명을 내린다(DU433 과 같은 기준). 닫기 동작(unfocus → pop false)은 그대로다.
              Container(
                padding: EdgeInsets.fromLTRB(
                  ResponsiveHelper.spacing(context, 20),
                  ResponsiveHelper.spacing(context, 18),
                  ResponsiveHelper.spacing(context, 16),
                  ResponsiveHelper.spacing(context, 18),
                ),
                decoration: const BoxDecoration(
                  color: AppColors.surface,
                  border: Border(bottom: BorderSide(color: AppColors.grey200)),
                ),
                child: LayoutBuilder(builder: (_, box) {
                  final tilePad = ResponsiveHelper.spacing(context, 8);
                  final tileIcon = ResponsiveHelper.iconSize(context, 20);
                  final gap = ResponsiveHelper.spacing(context, 12);
                  final closePad = ResponsiveHelper.spacing(context, 6);
                  final closeIcon = ResponsiveHelper.iconSize(context, 18);
                  final tile = Container(
                    padding: EdgeInsets.all(tilePad),
                    decoration: BoxDecoration(
                      color: AppColors.brandSurface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.person_add_outlined,
                        color: AppColors.brand, size: tileIcon),
                  );
                  final close = Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      onTap: () {
                        FocusManager.instance.primaryFocus?.unfocus();
                        Navigator.pop(context, false);
                      },
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: EdgeInsets.all(closePad),
                        child: Icon(Icons.close,
                            color: AppColors.grey600, size: closeIcon),
                      ),
                    ),
                  );
                  final titles = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(TextLayout.keepWords('멤버 초대'),
                          semanticsLabel: '멤버 초대',
                          style: ResponsiveHelper.subtitleStyle(context)
                              .copyWith(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.bold)),
                      Text(TextLayout.keepWords(widget.businessName),
                          semanticsLabel: widget.businessName,
                          style: ResponsiveHelper.tinyStyle(context,
                              color: AppColors.textSecondary)),
                    ],
                  );
                  final side = box.maxWidth - tilePad * 2 - tileIcon - gap - closePad * 2 - closeIcon;
                  if (TextLayout.fits(context, side, 120)) {
                    return Row(children: [tile, SizedBox(width: gap), Expanded(child: titles), close]);
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [tile, const Spacer(), close]),
                      SizedBox(height: gap),
                      titles,
                    ],
                  );
                }),
              ),

              // ── 본문 ──
              Container(
                color: AppColors.grey50,
                child: Padding(
                  padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 전화번호 검색
                      // [DU441] 그림자 카드 안에 테마 입력 테두리가 한 겹 더 그려져 틀이 이중이었다(W · B).
                      //   B(320 · 2.0)는 안내 '010-0000-0000'이 '010-000…'으로 잘렸다. 다음처럼 바꾼다.
                      //   - 입력 칸 하나가 틀이다(흰 면 + 테마 테두리 · 포커스 테두리). 그림자 카드는 걷었다.
                      //   - 안내 grey400(흰 위 1.88) → textTertiary, 전화 아이콘 grey400 → grey600(공용 AppSearchBar 와 같다).
                      //   - 칸 안 글 자리가 안내 폭(배율 1.0 · 102)보다 좁으면 전화 아이콘을 빼고 검색 버튼을 칸 아래 줄(전체 폭 · '검색')로 내린다.
                      //   검색 동작 · 입력 형식 · 진행 표시 · 활성 조건은 그대로다.
                      LayoutBuilder(builder: (_, box) {
                        final iconPadL = ResponsiveHelper.spacing(context, 14);
                        final iconPadR = ResponsiveHelper.spacing(context, 8);
                        final phoneIcon = ResponsiveHelper.iconSize(context, 18);
                        final btnGap = ResponsiveHelper.spacing(context, 8);
                        final btnPad = ResponsiveHelper.spacing(context, 10);
                        final searchIcon = ResponsiveHelper.iconSize(context, 20);
                        final textRoom = box.maxWidth -
                            (iconPadL + phoneIcon + iconPadR) -
                            (btnGap * 2 + btnPad * 2 + searchIcon);
                        final inline = TextLayout.fits(context, textRoom, 102);
                        final searchBtn = Material(
                          color: _searching
                              ? AppColors.grey200
                              : theme.primaryColor,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            onTap: _searching ? null : _search,
                            borderRadius: BorderRadius.circular(10),
                            child: Padding(
                              padding: EdgeInsets.all(btnPad),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  _searching
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: AppColors.textOnDark))
                                      : Icon(Icons.search_rounded,
                                          color: AppColors.textOnDark,
                                          size: searchIcon),
                                  if (!inline) ...[
                                    SizedBox(
                                        width: ResponsiveHelper.spacing(
                                            context, 6)),
                                    Text('검색',
                                        style: ResponsiveHelper.bodyStyle(
                                            context,
                                            color: AppColors.textOnDark,
                                            fontWeight: FontWeight.w600)),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                        final field = TextField(
                          controller: _phoneCtrl,
                          keyboardType: TextInputType.phone,
                          inputFormatters: [_phoneFmt],
                          style: ResponsiveHelper.bodyStyle(context),
                          decoration: InputDecoration(
                            hintText: '010-0000-0000',
                            hintStyle: ResponsiveHelper.bodyStyle(context,
                                color: AppColors.textTertiary),
                            filled: true,
                            fillColor: AppColors.surface,
                            prefixIcon: inline
                                ? Padding(
                                    padding: EdgeInsets.only(
                                        left: iconPadL, right: iconPadR),
                                    child: Icon(Icons.phone_outlined,
                                        color: AppColors.grey600,
                                        size: phoneIcon),
                                  )
                                : null,
                            prefixIconConstraints: const BoxConstraints(),
                            suffixIcon: inline
                                ? Padding(
                                    padding: EdgeInsets.symmetric(
                                        horizontal: btnGap),
                                    child: searchBtn,
                                  )
                                : null,
                            suffixIconConstraints: const BoxConstraints(),
                            contentPadding: EdgeInsets.symmetric(
                                vertical: ResponsiveHelper.spacing(context, 14),
                                horizontal: inline ? 0 : iconPadL),
                          ),
                          onSubmitted: (_) {
                            if (!_searching) _search();
                          },
                        );
                        if (inline) return field;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            field,
                            SizedBox(height: btnGap),
                            searchBtn,
                          ],
                        );
                      }),
                      if (_found == null && !_searching) ...[
                        SizedBox(height: ResponsiveHelper.spacing(context, 24)),
                        Center(
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.manage_search_rounded,
                                    size:
                                        ResponsiveHelper.iconSize(context, 44),
                                    color: AppColors.grey300),
                                SizedBox(
                                    height: ResponsiveHelper.spacing(
                                        context, 8)),
                                // [DU441] 안내 grey400(옅은 면 위 1.8) → textTertiary.
                                Text('전화번호를 입력하고 검색하세요',
                                    style: ResponsiveHelper.smallStyle(
                                        context,
                                        color: AppColors.textTertiary)),
                              ]),
                        ),
                        SizedBox(height: ResponsiveHelper.spacing(context, 16)),
                      ],

                      if (_found != null) ...[
                        SizedBox(
                            height: ResponsiveHelper.spacing(context, 14)),
                        Container(
                          padding: EdgeInsets.all(
                              ResponsiveHelper.spacing(context, 14)),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color:
                                    AppColors.borderLight),
                          ),
                          child: Row(children: [
                            CircleAvatar(
                              radius: 20,
                              backgroundColor:
                                  AppColors.grey100,
                              child: Text(
                                ((_found!['name'] as String?) ?? '')
                                        .isNotEmpty
                                    ? ((_found!['name'] as String?) ?? '')[0]
                                    : '?',
                                style: ResponsiveHelper.bodyStyle(context)
                                    .copyWith(
                                        color: AppColors.textSecondary,
                                        fontWeight: FontWeight.bold),
                              ),
                            ),
                            SizedBox(
                                width: ResponsiveHelper.spacing(context, 12)),
                            Expanded(
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(_found!['name'],
                                        style:
                                            ResponsiveHelper.bodyStyle(context)
                                                .copyWith(
                                                    fontWeight:
                                                        FontWeight.w700,
                                                    color:
                                                        AppColors.textPrimary)),
                                    const SizedBox(height: 2),
                                    Text(
                                        FormatHelper.formatPhone(
                                            _found!['phone'] ?? ''),
                                        style: ResponsiveHelper.tinyStyle(
                                                context,
                                                color: AppColors.textSecondary
                                                    )),
                                  ]),
                            ),
                            Icon(Icons.verified_rounded,
                                color: AppColors.successDark,
                                size: ResponsiveHelper.iconSize(context, 22)),
                          ]),
                        ),

                        SizedBox(
                            height: ResponsiveHelper.spacing(context, 18)),

                        Row(children: [
                          Text('권한 설정',
                              style: ResponsiveHelper.bodyStyle(context)
                                  .copyWith(fontWeight: FontWeight.w700)),
                          const Spacer(),
                          Container(
                            padding: EdgeInsets.symmetric(
                              horizontal:
                                  ResponsiveHelper.spacing(context, 8),
                              vertical:
                                  ResponsiveHelper.spacing(context, 3),
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.warningBg,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text('1개 이상 선택',
                                style: ResponsiveHelper.tinyStyle(context,
                                    color: AppColors.warningDark,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ]),
                        SizedBox(
                            height: ResponsiveHelper.spacing(context, 10)),
                        _PermissionToggleList(
                          permissions: _permissions,
                          onChanged: (p) =>
                              setState(() => _permissions = p),
                        ),
                      ],

                      SizedBox(height: ResponsiveHelper.spacing(context, 16)),

                      Container(
                        decoration: BoxDecoration(
                          border: Border(
                              top: BorderSide(color: AppColors.grey100)),
                        ),
                        padding: EdgeInsets.only(
                            top: ResponsiveHelper.spacing(context, 12)),
                        child: Column(children: [
                          // [DU449] 비활성 라벨을 흰색으로 직접 지정해 grey200 위 흰 글(≈ 1.2)이었다 · 반경 14 · 패딩 15 → 공용 주 버튼
                          //   (평면 brand · 최소 52 · 반경 12 · 비활성 grey200/grey500 · 진행 중 회전 표시). 눌림 조건 · 동작 · 아이콘은 그대로다.
                          CommonWidgets.primaryButton(
                            context: context,
                            text: '초대 발송',
                            icon: Icons.send_rounded,
                            isLoading: _sending,
                            onPressed: canSend ? _send : null,
                          ),
                          TextButton(
                            onPressed: () {
                              FocusManager.instance.primaryFocus?.unfocus();
                              Navigator.pop(context, false);
                            },
                            // [DU441] '취소' grey400(옅은 면 위 1.8) → textSecondary(보조 행동 글자 · DU437 하단 바와 같다).
                            child: Text('취소',
                                style: ResponsiveHelper.smallStyle(context,
                                    color: AppColors.textSecondary)),
                          ),
                        ]),
                      ),
                    ],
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

// ─── 권한 토글 리스트 ─────────────────────────────────────────────
