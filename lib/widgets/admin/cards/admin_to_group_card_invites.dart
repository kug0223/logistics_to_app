part of 'admin_to_group_card.dart';

// 공고 그룹 카드 — 보낸 초대 관리 바텀시트(INVITED 목록 · 취소) · 굵은 라벨 도우미.

// ────────────────────────────────────────────────────────────────────────────
// 보낸 초대 관리 바텀시트
// ────────────────────────────────────────────────────────────────────────────

class _SentInvitesSheet extends StatefulWidget {
  final String toId;
  final String businessId;

  const _SentInvitesSheet({required this.toId, required this.businessId});

  @override
  State<_SentInvitesSheet> createState() => _SentInvitesSheetState();
}

class _SentInvitesSheetState extends State<_SentInvitesSheet> {
  // [ISG2] `MM/dd HH:mm` 포맷터를 지웠다 — DateFormat 은 받은 DateTime 의
  //   자기 성분을 찍어 기기 시간대에 따라 만료 시각이 달라졌다.
  //   `FormatHelper.formatKstMonthDayTime` 이 KST 로 고정한다.

  bool _isLoading = true;
  List<Map<String, dynamic>> _invites = [];
  String? _cancelingId;

  @override
  void initState() {
    super.initState();
    _loadInvites();
  }

  Future<void> _loadInvites() async {
    // Firestore 직접 list → CF 경유 (SuperAdmin 전용 규칙 우회)
    try {
      // [R8-P7.1] limit 100 에서 잘린 초대를 전부로 보지 않는다 — 헬퍼가 끝까지 읽는다.
      final result = await fetchApplicationsByBizPaged({
        'businessId': widget.businessId,
        'toId': widget.toId,
        'status': 'INVITED',
        // [R7-P1-2.3] 초대 현황은 사람을 뽑는 일의 일부다 — canManageTo.
        'purpose': 'applicantReview',
        'limit': 100,
      });

      if (!mounted) return;
      final raw = result
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();

      setState(() {
        _invites = raw;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ToastHelper.showError('초대 목록을 불러오지 못했습니다.');
    }
  }

  Future<void> _cancelInvite(String applicationId) async {
    final confirmed = await DialogHelper.showDangerConfirm(
      context,
      title: '초대 취소',
      message: '이 근로자의 초대를 취소하시겠습니까?',
      confirmText: '취소하기',
    );
    if (!confirmed) return;

    setState(() => _cancelingId = applicationId);
    try {
      await AlfitApi.instance.application.cancelTOInvitation({'applicationId': applicationId});

      if (!mounted) return;
      ToastHelper.showSuccess('초대가 취소되었습니다.');
      setState(() {
        _invites.removeWhere((inv) => inv['id'] == applicationId);
        _cancelingId = null;
      });
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      setState(() => _cancelingId = null);
      ToastHelper.showError(adminActionErrorMessage(e, fallback: '초대 취소에 실패했습니다.'));
    } catch (e) {
      if (!mounted) return;
      setState(() => _cancelingId = null);
      ToastHelper.showError('초대 취소에 실패했습니다.');
    }
  }

  /// CF 응답의 Timestamp 표현(둘 다) → DateTime. 아니면 null.
  DateTime? _asDateTime(dynamic v) {
    if (v == null) return null;
    if (v is Timestamp) return v.toDate();
    if (v is Map) {
      // CF serializeFirestoreData → {_seconds, _nanoseconds}
      final seconds = (v['_seconds'] as num?)?.toInt();
      if (seconds == null) return null;
      return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
    }
    return null;
  }

  /// [ISG2] 관리자도 **실제로 수락 가능한 마지막 시각**을 본다.
  ///
  ///   저장된 `inviteExpiresAt`만 읽으면 그 계약 이전에 만들어진 초대에서
  ///   근무가 끝난 다음 날이 만료로 보인다 — 관리자는 그 자리를 아직
  ///   채워질 자리로 읽는다. 식은 `effectiveInviteDeadlineOf` 하나다.
  String _formatExpiry(Map<String, dynamic> inv) {
    try {
      final stored = _asDateTime(inv['inviteExpiresAt']);
      final workDate = _asDateTime(inv['workDate']);
      final startTime = inv['startTime'] as String?;
      final workDays = inv['workDays'];
      final slotId = inv['slotId'] as String?;
      final isLong = (slotId == null || slotId.isEmpty) &&
          (inv['type'] == 'long_term' ||
              inv['workEndDate'] != null ||
              (workDays is List && workDays.isNotEmpty));
      final shiftStart = (workDate != null && startTime != null)
          ? FormatHelper.kstWallClockInstant(
              FormatHelper.toKstDate(workDate), startTime)
          : null;
      final dt = effectiveInviteDeadlineOf(
        storedExpiry: stored,
        shiftStart: shiftStart,
        isLongTerm: isLong,
      );
      if (dt == null) return '';
      // [ISG2] 표기는 KST 고정 — 기기 시간대 성분을 찍지 않는다.
      return '만료: '
          '${FormatHelper.formatKstMonthDayTime(dt, dateSeparator: '/')}';
    } catch (_) {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: 20,
        left: 16,
        right: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 헤더
          Row(
            children: [
              Icon(Icons.mail_outline, color: AppColors.info, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '보낸 초대 관리',
                  style: ResponsiveHelper.bodyStyle(context)
                      .copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              if (!_isLoading)
                Text(
                  '${_invites.length}건',
                  style: ResponsiveHelper.smallStyle(
                    context,
                    color: AppColors.textSecondary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '수락 대기 중인 초대 목록입니다. 만료 전 취소할 수 있습니다.',
            style: ResponsiveHelper.smallStyle(
              context,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 16),

          // 본문
          if (_isLoading)
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: CircularProgressIndicator(),
              ),
            )
          else if (_invites.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Text(
                  '대기 중인 초대가 없습니다.',
                  style: ResponsiveHelper.bodyStyle(
                    context,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.45,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _invites.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (ctx, i) {
                  final inv = _invites[i];
                  final appId = inv['id'] as String? ?? '';
                  final uid = inv['uid'] as String? ?? '';
                  final workerName = inv['applicantName'] as String? ?? uid; // CF 저장 필드명 applicantName
                  final expiryLabel = _formatExpiry(inv);
                  final isCanceling = _cancelingId == appId;
                  final docLine = sentInviteDocumentLine(inv);

                  return Container(
                    decoration: CommonWidgets.compactCardDecoration(),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                workerName,
                                style: ResponsiveHelper.bodyStyle(context)
                                    .copyWith(fontWeight: FontWeight.w600),
                              ),
                              if (expiryLabel.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  expiryLabel,
                                  style: ResponsiveHelper.smallStyle(
                                    context,
                                    color: AppColors.warning,
                                  ),
                                ),
                              ],
                              if (docLine != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  docLine,
                                  style: ResponsiveHelper.smallStyle(
                                    context,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        isCanceling
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : TextButton(
                                onPressed: () => _cancelInvite(appId),
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.error,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 6,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                child: Text(
                                  '취소',
                                  style: ResponsiveHelper.smallStyle(
                                    context,
                                    color: AppColors.error,
                                  ).copyWith(fontWeight: FontWeight.bold),
                                ),
                              ),
                      ],
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// [UI-BALANCE.38] 낱말 단위 표시 문자(WORD JOINER)를 품은 Text.rich — 화면 읽기에는 원문을 준다.
Widget _richWithPlainLabel(TextSpan span) =>
    Text.rich(span, semanticsLabel: TextLayout.plain(span.toPlainText()));
