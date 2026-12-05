part of 'worker_detail_dialog.dart';

// 근무자 상세 창 — 머리·기본 정보·근무 통계·이력·리뷰(본 파일에서 옮김 · 동작 그대로)
extension _WorkerDetailInfo on _WorkerDetailDialogState {
  /// 헤더 (프로필 + 전화 버튼)
  Widget _buildHeader(BuildContext context, ThemeData theme) {
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(ResponsiveHelper.spacing(context, 20)),
          topRight: Radius.circular(ResponsiveHelper.spacing(context, 20)),
        ),
        border: const Border(bottom: BorderSide(color: AppColors.grey200)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              // 프로필 이미지 — soft brand bg (흰색 배경 → 이니셜이 허공에 뜨는 현상 수정)
              CircleAvatar(
                radius: ResponsiveHelper.spacing(context, 28),
                backgroundColor: theme.primaryColor.withValues(alpha: 0.10),
                child: widget.user.profileImageUrl != null
                    ? ClipOval(
                        child: CachedNetworkImage(
                          imageUrl: widget.user.profileImageUrl!,
                          width: ResponsiveHelper.spacing(context, 56),
                          height: ResponsiveHelper.spacing(context, 56),
                          fit: BoxFit.cover,
                          placeholder: (_, __) => const SizedBox.shrink(),
                          errorWidget: (_, __, ___) => Text(
                            widget.user.name.isNotEmpty ? widget.user.name[0] : '?',
                            style: ResponsiveHelper.titleStyle(context).copyWith(
                              fontWeight: FontWeight.bold,
                              color: theme.primaryColor,
                            ),
                          ),
                        ),
                      )
                    : Text(
                        widget.user.name.isNotEmpty ? widget.user.name[0] : '?',
                        style: ResponsiveHelper.titleStyle(context).copyWith(
                          fontWeight: FontWeight.bold,
                          color: theme.primaryColor,
                        ),
                      ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 12)),
              
              // 이름 + 정보
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        // [COMMON-TEXT-LAYOUT.28] 식별 정보인 이름이 '남궁아리아…' 로 잘렸다 — 줄 수 제한 없이 다 보인다
                        //   (기기 392dp·글자 2.0 에서 세 줄 제한도 '스티나합성근…' 로 잘렸다).
                        //   띄어쓰기 없는 긴 이름은 가운데에서만 끊는다(마지막 한 음절만 남지 않게).
                        Flexible(
                          child: Text(
                            TextLayout.identity(widget.user.name),
                            semanticsLabel: widget.user.name,
                            style: ResponsiveHelper.titleStyle(context).copyWith(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                        // 상태 배지
                        if (widget.application != null)
                          Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: ResponsiveHelper.spacing(context, 8),
                              vertical: ResponsiveHelper.spacing(context, 2),
                            ),
                            decoration: BoxDecoration(
                              color: _getStatusColor(widget.application!.status).bg,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _getStatusLabel(widget.application!.status),
                              style: ResponsiveHelper.tinyStyle(context, color: _getStatusColor(widget.application!.status).fg).copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                    SizedBox(height: ResponsiveHelper.spacing(context, 4)),
                    // [UI-3] 저장값이 제품 용어('남성'·'여성')일 때만 성별을, 생년월일이
                    //   있을 때만 나이를 쓴다. 없는 값을 `-세`·빈 구분점으로 만들지 않는다.
                    Builder(builder: (context) {
                      final facts = _profileFacts(widget.user);
                      return Text(
                        facts.isEmpty ? '성별·나이 정보 없음' : facts.join(' · '),
                        style: ResponsiveHelper.bodyStyle(context,
                            color: facts.isEmpty
                                ? AppColors.grey500
                                : AppColors.textSecondary),
                      );
                    }),
                  ],
                ),
              ),
              
              // [5A.2A] 신뢰도 점수 컨테이너 제거
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          
          // 연락처 + 전화 버튼
          // [UI-3] 번호가 없으면 테두리 상자(전화 버튼처럼 보임) 대신 사실만 적는다.
          if (widget.user.effectivePhone?.isNotEmpty != true)
            Row(
              children: [
                Icon(Icons.phone_disabled_outlined,
                    size: ResponsiveHelper.iconSize(context, 16),
                    color: AppColors.grey400),
                SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                Text('연락처 정보 없음',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.grey500)),
              ],
            )
          else
          Container(
            // 칸 폭은 이전 Row 가 채우던 폭 그대로. 번호 묶음과 전화 칩이 한 줄에 안 들어가면
            //   (좁은 폭 · 큰 글자) 칩이 번호 아래 줄 가운데로 내려간다 — 번호 전문 · 글자 크기 · 칩 동작 그대로.
            width: double.infinity,
            padding: EdgeInsets.symmetric(
              horizontal: ResponsiveHelper.spacing(context, 12),
              vertical: ResponsiveHelper.spacing(context, 8),
            ),
            decoration: BoxDecoration(
              color: AppColors.grey50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.grey200),
            ),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: ResponsiveHelper.spacing(context, 12),
              runSpacing: ResponsiveHelper.spacing(context, 4),
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.phone, size: ResponsiveHelper.iconSize(context, 16), color: AppColors.grey600),
                    SizedBox(width: ResponsiveHelper.spacing(context, 8)),
                    Flexible(
                      child: Text(
                        widget.user.effectivePhone ?? '-',
                        style: ResponsiveHelper.bodyStyle(context, color: AppColors.textPrimary),
                      ),
                    ),
                  ],
                ),
                if (widget.user.effectivePhone != null && widget.user.effectivePhone!.isNotEmpty)
                  Material(
                    color: theme.primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                    child: InkWell(
                      onTap: () => _makePhoneCall(widget.user.effectivePhone),
                      borderRadius: BorderRadius.circular(20),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: ResponsiveHelper.spacing(context, 12),
                          vertical: ResponsiveHelper.spacing(context, 4),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.call,
                              size: ResponsiveHelper.iconSize(context, 14),
                              color: theme.primaryColor,
                            ),
                            SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                            Text(
                              '전화',
                              style: ResponsiveHelper.smallStyle(context, color: theme.primaryColor),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<String> _profileFacts(UserModel user) => workerProfileFacts(user);

  // [DU541] 상태 이름 칩 — 옅은 짝 면 + 진한 짝 글(StatusBadge 짝 · 원색 채움 위 흰 글은 대비 미달).
  //   [R6-B J32 · A7 §5-18] 색 = 지원 표(관리자) — 거절 error → neutral(지난 사건) · 계약 대기 = 확정 짝(R8) · 취소·만료 neutral
  //   · 초대 중 brand · 모르는 값 = 확인 필요(check).
  ({Color bg, Color fg}) _getStatusColor(String status) {
    final p = StatusPresentations.ofApplication(status);
    return (bg: p.bg, fg: p.fg);
  }

  // [PII-B4-R1] 주민번호 복사 감사 로그·포맷터 제거 — 복사 기능 자체가
  //   없어졌다. 대조만 필요하면 복사는 필요하지 않다(§25).

  //   [R6-B J31 · A7 §5-3·6·7] 문구 = 지원 표(관리자) — '대기중' → '대기 중' · '취소됨' → '취소' · '자동 취소됨' → '자동 취소'.
  //   [INVITE-PREACCEPT] 원문 enum(`INVITED` 등)을 그대로 보이지 않는다 — 모르는 값은 표 '확인 필요'.
  String _getStatusLabel(String status) => StatusPresentations.ofApplication(status).label;

  /// 기본 정보
  Widget _buildBasicInfo(BuildContext context) {
    final app = widget.application;
    
    return _buildSection(
      context,
      title: '기본 정보',
      icon: Icons.person_outline,
      child: Column(
        children: [
          // [R1.2.1] 검토 단계에서는 정확한 주거 주소를 쓰지 않는다.
          //   통근 판단에 필요한 것은 시/군/구 수준이고 homeRegion이 이미 그 값이다.
          //   서버도 purpose=applicantReview 응답에서 address/detailAddress를 뺀다.
          if (!widget.isConfirmed)
            if (widget.user.homeRegion != null)
              _buildInfoRow(context, '거주 지역', _coarseRegionLabel(widget.user.homeRegion!))
            else
              const SizedBox.shrink()
          else if (widget.user.address != null)
            _buildInfoRow(context, '주소',
              '${widget.user.address}${widget.user.detailAddress != null ? ' ${widget.user.detailAddress}' : ''}'),
          // 사건 시각은 KST 로 그린다(기기 시간대 무관) — 날짜별
          //   명단의 `MM/dd HH:mm 발송` 과 같은 시각이 나와야 한다.
          //   초대는 지원이 아니다. 아직 응답하지 않은 초대는 `초대 발송` 으로 말한다.
          if (app != null)
            widget.isConfirmed && app.confirmedAt != null
                ? _buildInfoRow(context, '확정일', FormatHelper.formatDateTimeFull(app.confirmedAt!))
                : (app.status == AppStatus.invited && app.invitedAt != null) // presentation-ok: 초대 발송/지원일 행 이름 — 맥락 문장
                    ? _buildInfoRow(context, '초대 발송', FormatHelper.formatDateTimeFull(app.invitedAt!))
                    : _buildInfoRow(context, '지원일', FormatHelper.formatDateTimeFull(app.appliedAt)),
          if (app != null && // presentation-ok: 수락 기한 행 표시 조건 — 맥락
              app.status == AppStatus.invited &&
              app.effectiveInviteDeadline != null)
            _buildInfoRow(context, '수락 기한',
                FormatHelper.formatDateTimeFull(app.effectiveInviteDeadline!)),
          if (app != null)
            _buildInfoRow(context, '지원 업무', app.selectedWorkType),
          // 근무 시간 표시
          if (app != null) ...[
            Builder(builder: (context) {
              if (widget.toItem != null) {
                final workDetail = widget.toItem!.workDetails.where(
                  (w) => w.workType == app.selectedWorkType,
                ).firstOrNull;
                if (workDetail != null) {
                  return _buildInfoRow(context, '근무 시간', '${workDetail.startTime} ~ ${workDetail.endTime}');
                }
              }
              if (_workTime != null) {
                return _buildInfoRow(context, '근무 시간', _workTime!);
              }
              return const SizedBox.shrink();
            }),
          ],
          if (app != null && app.isLongTermApplication) ...[
            _buildInfoRow(context, '근무 기간', app.workPeriodDisplay),
            // ✅ 희망 시작일 강조 표시
            if (app.desiredStartDate != null)
              _buildInfoRow(
                context, 
                '희망 시작일', 
                '${app.desiredStartDate!.month}/${app.desiredStartDate!.day} (${_getWeekdayName(app.desiredStartDate!)})',
                highlight: true,
              ),
        ],
        ],
      ),
      
    );
  }
  String _getWeekdayName(DateTime date) => FormatHelper.weekday(date);

  /// [R1.2.1] 시/군/구까지만. district(동)는 붙이지 않는다 —
  /// 통근 판단에 필요한 정밀도를 넘어선다.
  String _coarseRegionLabel(UserRegion r) =>
      r.province != null && r.province!.isNotEmpty ? '${r.province} ${r.city}' : r.city;

  /// 근무 통계
  Widget _buildWorkStats(BuildContext context) {
    final user = widget.user;
    return _buildSection(
      context,
      title: '근무 통계',
      icon: Icons.bar_chart,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _buildStatCard(
                  context,
                  icon: Icons.work_history_outlined,
                  label: '총 근무',
                  value: '${user.totalWorkDays}일',
                  // neutral — 근무일수는 semantic 강조 대상이 아님
                  color: AppColors.textPrimary,
                  bgColor: AppColors.grey100,
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: _buildStatCard(
                  context,
                  icon: Icons.star_rounded,
                  label: '평균 평점',
                  value: user.averageRating > 0
                      ? user.averageRating.toStringAsFixed(1)
                      : '-',
                  // [DU541] 평점도 집계 칸 — 면 · 숫자 중립(DU426 평점 amber → textPrimary 와 같다)
                  color: AppColors.textPrimary,
                  bgColor: AppColors.grey100,
                ),
              ),
            ],
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 8)),
          Row(
            children: [
              Expanded(
                child: _buildStatCard(
                  context,
                  icon: Icons.cancel_outlined,
                  label: '노쇼(90일)',
                  value: '${user.recentNoShowCount}회',
                  color: user.recentNoShowCount > 0 ? AppColors.errorDark : AppColors.textPrimary,
                  bgColor: AppColors.grey100,
                ),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 8)),
              Expanded(
                child: _buildStatCard(
                  context,
                  icon: Icons.schedule_outlined,
                  label: '지각(90일)',
                  value: '${user.recentLateCount}회',
                  color: user.recentLateCount > 0 ? AppColors.warningDark : AppColors.textPrimary,
                  bgColor: AppColors.grey100,
                ),
              ),
            ],
          ),
          if (user.reviewCount > 0) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),
            _buildRehireRateBadge(context, user.rehireRate, user.reviewCount),
          ],
        ],
      ),
    );
  }

  Widget _buildRehireRateBadge(BuildContext context, double rate, int reviewCount) {
    final pct = (rate * 100).round();
    final IconData icon;
    if (rate >= 0.7) {
      icon = Icons.thumb_up_rounded;
    } else if (rate >= 0.4) {
      icon = Icons.thumbs_up_down_rounded;
    } else {
      icon = Icons.thumb_down_rounded;
    }

    // 재고용 추천률 — metric이므로 full colored bg 대신
    // neutral surface + subtle border. 집계값 · 아이콘 · 선도 중립(구간은 엄지 모양이 말한다).
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 12),
        vertical: ResponsiveHelper.spacing(context, 8),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 14), color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 6)),
          // 라벨이 남은 폭(이전 빈 칸 자리)을 채운다 — 좁으면 라벨이 낱말 사이에서 줄을 바꾸고 % · 건수는 오른쪽 끝 그대로.
          Expanded(
            child: Text(
              TextLayout.keepWords('재고용 추천률'),
              style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
            ),
          ),
          Text(
            '$pct%',
            style: ResponsiveHelper.bodyStyle(context).copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
          Text(
            '($reviewCount건)',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildStatCard(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    Color? bgColor,
  }) {
    final bg = bgColor ?? color.withValues(alpha: 0.1);
    return Container(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 12)),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 20), color: AppColors.grey600),
          SizedBox(height: ResponsiveHelper.spacing(context, 6)),
          Text(
            value,
            style: ResponsiveHelper.subtitleStyle(context).copyWith(
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 2)),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  /// [R1.2] 이력 섹션의 안내 행 — '없음'과 '확인하지 못함'이 같은 모양을 쓰되
  /// 문구와 색으로 구분된다.
  Widget _buildHistoryNotice(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String message,
  }) {
    return Container(
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: ResponsiveHelper.iconSize(context, 16)),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Flexible(
            child: Text(
              message,
              style: ResponsiveHelper.smallStyle(context, color: color),
            ),
          ),
        ],
      ),
    );
  }

  /// '2026.10.29 · 분류' — 날짜·업무 중 있는 것만. 둘 다 없으면 '-'.
  static String _lastWorkLabel(Map<String, dynamic> h) {
    final d = h['lastWorkDate'];
    final type = h['lastWorkType'] as String?;
    final label = [
      if (d is DateTime) FormatHelper.formatDateDot(d),
      if (type != null && type.isNotEmpty) type,
    ].join(' · ');
    return label.isEmpty ? '-' : label;
  }

  /// 우리 사업장 이력
  Widget _buildBusinessHistory(BuildContext context) {
    return _buildSection(
      context,
      title: '우리 사업장 이력',
      icon: Icons.business,
      // [R1.2] 조회 실패는 '이력 없음'이 아니다 — 모른다고 말한다.
      // [HISTORY-CLOSEOUT.30] 이력 조회만 실패해도(권한 거부·요청 실패) 따로 말한다 — 다른 영역은 그대로.
      child: _loadFailed || _businessHistory?['error'] == 'failed'
          ? _buildHistoryNotice(
              context,
              icon: Icons.error_outline,
              color: AppColors.errorDark,
              message: '근무 이력을 확인하지 못했어요',
            )
          : _businessHistory?['error'] == 'denied'
          ? _buildHistoryNotice(
              context,
              icon: Icons.lock_outline,
              color: AppColors.grey600,
              message: '근무 이력을 볼 권한이 없어요 (근무자 관리 권한 필요)',
            )
          : _businessHistory == null || (_businessHistory!['workCount'] ?? 0) == 0
          ? _buildHistoryNotice(
              context,
              icon: Icons.info_outline,
              color: AppColors.grey500,
              message: '이 사업장에서 근무한 이력이 없습니다',
            )
          : Column(
              children: [
                _buildInfoRow(context, '근무 횟수', '${_businessHistory!['workCount']}회'),
                // [HISTORY-CLOSEOUT.30] 서비스가 돌려주는 키는 lastWorkDate·lastWorkType·averageRating 이다
                //   ('lastWork'·'avgRating' 을 읽어 최근 근무가 늘 '-', 평점이 늘 빠졌다).
                _buildInfoRow(context, '최근 근무', _lastWorkLabel(_businessHistory!)),
                if (_businessHistory!['averageRating'] is num && (_businessHistory!['averageRating'] as num) > 0)
                  _buildInfoRow(context, '평균 평점', '${(_businessHistory!['averageRating'] as num).toDouble().toStringAsFixed(1)}점'),
              ],
            ),
    );
  }

  /// 자기소개
  Widget _buildSelfIntro(BuildContext context) {
    // 지원서 메시지 또는 사용자 bio
    final message = widget.application?.applicationMessage ?? widget.user.bio;
    
    if (message == null || message.isEmpty) {
      return SizedBox.shrink();
    }
    
    return _buildSection(
      context,
      title: '자기소개',
      icon: Icons.chat_bubble_outline,
      child: Container(
        width: double.infinity,
        padding: ResponsiveHelper.cardPadding(context),
        decoration: BoxDecoration(
          color: AppColors.grey50,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          message,
          style: ResponsiveHelper.bodyStyle(context),
        ),
      ),
    );
  }

  /// 최근 리뷰
  Widget _buildRecentReviews(BuildContext context) {
    return _buildSection(
      context,
      title: '최근 리뷰',
      icon: Icons.rate_review,
      // [R1.2] 조회 실패를 '리뷰 없음'으로 표시하지 않는다.
      child: _loadFailed
          ? _buildHistoryNotice(
              context,
              icon: Icons.error_outline,
              color: AppColors.errorDark,
              message: '리뷰를 확인하지 못했어요',
            )
          : _recentReviews.isEmpty
          ? _buildHistoryNotice(
              context,
              icon: Icons.info_outline,
              color: AppColors.grey500,
              message: '아직 등록된 리뷰가 없습니다',
            )
          : Column(
              children: _recentReviews.map((review) => _buildReviewItem(context, review)).toList(),
            ),
    );
  }

  Widget _buildReviewItem(BuildContext context, MonthlyReviewModel review) {
    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      padding: ResponsiveHelper.cardPadding(context),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // 별점 — 채움/윤곽으로 구분 · 색은 중립 grey600(새 amber 예외 0)
              Row(
                children: List.generate(5, (index) => Icon(
                  index < review.rating ? Icons.star : Icons.star_border,
                  size: ResponsiveHelper.iconSize(context, 14),
                  color: AppColors.grey600,
                )),
              ),
              const Spacer(),
              Text(
                DateFormat('yy.MM.dd').format(review.createdAt),
                style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500),
              ),
            ],
          ),
          if (review.comment?.isNotEmpty == true) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 6)),
            Text(
              review.comment!,
              style: ResponsiveHelper.smallStyle(context),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Text(
            '${review.businessName} · ${review.reviewYear}년 ${review.reviewMonth}월',
            style: ResponsiveHelper.tinyStyle(context, color: AppColors.grey500),
          ),
        ],
      ),
    );
  }

  // ── [DOCUMENT-VERIFICATION-INTEGRITY-R1.2] 지원자 서류 확인 ──────────────
  //
  //   신분증과 통장사본을 한 섹션에 둔다. 두 화면으로 갈라 두면 관리자가
  //   하나만 보고 확정하고, 나머지는 급여 단계에서 처음 발견된다.
  //
  //   판정은 전부 서버가 준 값이다 — 여기서 낡음을 다시 계산하지 않는다.
}
