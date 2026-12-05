part of 'business_admin_home_screen.dart';

// 관리자 홈 — 처리할 일 목록과 대상 대화상자(근태 현황 · 업무별 현황) 열기.
extension _HomeTasks on _BusinessAdminHomeScreenState {
  /// 'YYYY-MM-DD' → 'YYYY.MM.DD'. 형식이 다르면 받은 그대로 둔다(값을 추측하지 않는다).
  static String _dotDate(String ymd) =>
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(ymd) ? ymd.replaceAll('-', '.') : ymd;

  // ── 오늘 확인 필요 → AttendanceStatusDialog ────────
  // 탭 조건: _todayNeedsAttention > 0 && canManageWorkers (buildAttendanceMetrics에서 보장)
  // 반환값: hasChanges → 근태·인력 현황 재조회 + 다른 탭에 알림
  Future<void> _openTodayAttendanceDialog(BuildContext context, {String? initialBusinessId}) async {
    PerfLog.mark('PERF_DLG.tap', () => {'d': 'att', 'bizCached': _businesses.isNotEmpty});
    final businesses = await _getBusinesses();
    if (!context.mounted) return;
    // [CP04] 지시 §3 — 오늘 명단 날짜도 홈의 같은 시각 기준(주입 clock, 없으면 실제 now).
    final today = FormatHelper.toKstDate((_reads.clock ?? AppClock.now)());
    // [R6 J11 D1] 대상 사업장이 있으면 그것 · 없으면 공통 규칙(focus → 단일 → 선택 시트 · 취소면 열지 않음).
    final changed = await AdminScopedDialogs.openAttendance(
      context,
      date: today,
      targetBusinessId: initialBusinessId,
      businesses: businesses,
    );
    if ((changed ?? false) && mounted) {
      unawaited(_loadTodayAttendance());
      // [HOME-V2-07.1] 이 다이얼로그 안에서 NO_SHOW 좌석 반납(대체 인력 충원)이
      //   일어날 수 있다. 좌석이 반납되면 확정 인원이 줄어 같은 카드의 `부족`이
      //   바뀌는데, 이전에는 근태 수치만 다시 읽어서 옆 숫자가 낡은 채로 남았다.
      unawaited(_loadStaffingReadiness());
      // [U304b-A] 좌석 반납은 오늘 업무 회차의 배정 수(C)도 바꾼다 — 같은 원천을 다시 읽는다.
      unawaited(_loadTodayUnits());
      // [POSTING-V2-02B.2] 좌석 반납은 slot confirmed/pending을 움직이므로
      //   공고·근무 탭도 stale해진다. Home 자신은 위 두 loader로 이미 갱신됐고,
      //   origin self-skip 계약이 중복 full refresh를 막는다.
      WorkforceController.notifyDataChanged(
        origin: AdminMutationOrigin.home,
      );
    }
  }

  // ── [U304b-B] 날짜 → 업무별 현황(DayApplicantsDialog) ────────
  //
  // 오늘의 `업무별 현황`(전체 맥락) · 처리할 일의 `진행 중 배정 공백`·`시작 전 충원 확인`
  // (문제 대상 사업장) · 다가오는 근무의 날짜 행이 같은 다이얼로그로 간다. [bizIds] 가 비면
  // 같은 범위의 전체 사업장. 다이얼로그 초기 선택은 목록 첫 사업장(직전 사용 사업장이 목록에
  // 있으면 그쪽)이다.
  Future<void> _openDayApplicants(
      BuildContext context, DateTime date, List<String>? bizIds, {String? initialBusinessId}) async {
    PerfLog.mark('PERF_DLG.tap', () => {'d': 'day', 'bizCached': _businesses.isNotEmpty});
    final businesses = await _getBusinesses();
    if (!context.mounted) return;
    final targetBizIds = (bizIds != null && bizIds.isNotEmpty)
        ? bizIds
        : businesses.map((b) => b.id).toList();
    if (targetBizIds.isEmpty) return;

    // [R6 J11 D2] 대상 사업장이 있으면 그것 · 없으면 공통 규칙(focus → 단일 → 선택 시트 · 취소면 열지 않음).
    final changed = await AdminScopedDialogs.openDayApplicants(
        context,
        // [date] = 근무일 D 의 civil 연월일(오늘 `_todayLoadedDay` · 다가오는 근무/충원 `_parseYmd`).
        //   다이얼로그는 받은 값을 instant 로 읽어(KST 하루 창 · 주 범위 · 당일 판정 · 날짜 글) 회차 · 지원 · 확정 · 초대 ·
        //   근태 · 계약을 조회한다 — 예전 `DateTime(y, m, d)`(기기 local 자정)는 UTC+10 이상 기기에서 D−1 을 조회했다.
        //   canonical KST 자정을 넘긴다(라벨 [homeFutureDateLabel] 과 같은 instant).
        date: homeDialogDay(date),
        targetBusinessId: initialBusinessId,
        businessIds: targetBizIds,
        businesses: businesses,
    );
    // DAD 내 확정/거절 → 배정 변동 시 Home 현황 최신화
    if ((changed ?? false) && mounted) {
      unawaited(_loadStaffingReadiness());
      unawaited(_loadTodayUnits());
      unawaited(_loadCanonicalSummary());
      // [POSTING-V2-02B.2] 확정·거절·초대·업무유형 변경·확정 취소·좌석 반납은
      //   전부 slot confirmed/pending 또는 workDetailCounts를 움직인다.
      //   공고·근무 탭이 stale해지므로 알린다. Home 자신은 위 loader로 이미 갱신됐다.
      WorkforceController.notifyDataChanged(
        origin: AdminMutationOrigin.home,
      );
    }
  }

  // ── 처리할 일 — 우선순위 액션 리스트 ─────────────────
  Widget _buildActionDashboard(
      BuildContext context, double s, ThemeData theme, UserProvider up) {
    final cs = _canonicalSummary;

    // 로딩 상태
    if (_canonicalSummaryLoading) {
      return Column(children: [
        _sectionHeader(context, s, '처리할 일'),
        const SizedBox(height: ConceptSpace.sectionTitleToCard),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
          child: Container(
            height: 56 * s,
            decoration: ConceptSurface.raised(),
            child: Center(child: SizedBox(width: 18 * s, height: 18 * s,
              child: CircularProgressIndicator(strokeWidth: 2, color: theme.primaryColor))),
          ),
        ),
      ]);
    }

    final rows = _makeActionRows(context, s, up, cs);

    // [HOME-V2-08D.5] 업무(task)와 데이터 상태(data health)는 다른 것이다.
    //   rows      = 실제로 처리할 대상이 있는 항목만 (KNOWN_NONZERO)
    //   notice    = 확인하지 못한 것이 있다는 사실 (UNKNOWN)
    //   전체 실패(cs == null)는 `일부`가 아니라 섹션 전체의 상태다.
    final summaryFailed = cs == null;
    final unknownCount = _unknownTaskCount(up, cs);
    final showNotice = summaryFailed || unknownCount > 0;

    // 확인하지 못한 것이 있으면 `처리할 업무가 없어요`라고 확정하지 않는다 —
    // 실제로 없는지 알 수 없기 때문이다. 안심 문구는 전부 성공했을 때만 나온다.
    final showReassurance = rows.isEmpty && !showNotice;

    return Column(children: [
      _sectionHeader(context, s, '처리할 일', subtitle: _scopeCaption(up)),
      const SizedBox(height: ConceptSpace.sectionTitleToCard),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: _gutter(context)),
        child: Container(
          // [AH-V2-05C] 상태에 따라 깊이가 달라지지 않는다 — [CP04] 최상위 그룹은 conceptRaised 한 겹, 안쪽 행은 그림자 0(정밀 §5·§6).
          decoration: ConceptSurface.raised(),
          child: Column(children: [
            if (showReassurance)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(children: [
                  const Icon(Icons.check_circle_outline, size: 24, color: AppColors.conceptNavy),
                  const SizedBox(width: 12),
                  Expanded(
                    // 큐 성공 0 원문 `지금 처리할 일이 없어요`(권한이 확인된 업무만 검증한 결과).
                    child: Text(TextLayout.keepWords('지금 처리할 일이 없어요'),
                        semanticsLabel: '지금 처리할 일이 없어요', style: AppTextStyles.roleBody()), // [DU555] R-6 안심 문구 = 본문 16/1.5 textPrimary(이전 14/1.35 textSecondary)
                  ),
                ]),
              ),
            ...rows.asMap().entries.map((e) => _buildActionRowWidget(
                  context, s, e.value,
                  // notice가 뒤에 붙으면 마지막 행에도 divider가 필요하다
                  isLast: e.key == rows.length - 1 && !showNotice,
                )),
            if (showNotice) _taskHealthNotice(s, total: summaryFailed),
          ]),
        ),
      ),
    ]);
  }


  List<_TaskRow> _makeActionRows(BuildContext context, double s, UserProvider up, AdminHomeSummaryModel? cs) {
    final result = <_TaskRow>[];
    // [PH1] SUB_ADMIN 권한 게이트: 권한 없는 항목은 목록에서 제외
    // CF aggSimple()이 permCount==0(권한없음)과 실제 쿼리 실패를 모두 available:false로
    // 반환하기 때문에 클라이언트에서 먼저 권한 기반 필터링을 적용한다.

    // [AH-V2-05B.3] atIndex는 '이체 대기' 연체 상향 한 곳에만 쓴다.
    //   행 목록을 점수로 재정렬하는 구조가 아니라, 정해진 자리에 넣는 것이다.
    // [CP04] 정밀 §5 — 제목·정확 일반 설명·수량 알약·보조줄(실제 metadata).
    // [판정283 A안 · 대표 결정 2026-11-26] 수량 알약 = canonical 총수+단위(`N건`, 마감은 `N일`) 한 번 — 제목 옆에 둔다.
    //   일반 설명은 같은 총수를 되풀이하지 않는다(알약과 의미 이름이 말한다). 값·조건·권한·순서·목적지는 그대로다.
    //   색은 행 종류로 칠하지 않는다: 제목·숫자·아이콘 공통색, 실제 긴급·연체·만료 보조줄만 errorDark(§4).
    void add({
      required IconData icon, required String label, required String desc,
      List<_TaskSub> subs = const [], required int count, required bool available, String? pill,
      required VoidCallback onTap,
      int? atIndex,
    }) {
      // [HOME-V2-08D.5] 행은 **처리할 대상이 실제로 있을 때만** 만든다.
      //
      //   available && count == 0  → KNOWN_ZERO   → 행 없음 (기존 규칙)
      //   available && count > 0   → KNOWN_NONZERO→ 행
      //   !available               → UNKNOWN      → **행 없음** (이번 교정)
      //
      // 이전에는 !available이 행을 만들고 `조회 실패` 칩을 달았다. 그런데
      // `퇴사 요청` 행이 존재한다는 것 자체가 "처리할 퇴사 요청이 있다"는 뜻이라,
      // 퇴사 요청을 받은 적 없는 관리자에게 없는 업무를 만들어 보여줬다.
      //
      // 게다가 서버의 available은 `permCount > 0 && successCount === permCount`라
      // **조회 실패와 권한 없음이 같은 false**로 내려온다(aggSimple). 그 값 하나로
      // 사용자에게 오류를 주장할 수 없다. UNKNOWN은 section-level notice가 말한다.
      if (!available || count == 0) return;
      final row = _TaskRow(icon: icon, label: label, desc: desc, pill: pill ?? '$count건',
          subs: subs, count: count, onTap: onTap);
      if (atIndex != null) {
        result.insert(atIndex, row);
      } else {
        result.add(row);
      }
    }

    // 1. 퇴사 요청 — canManageWorkers
    // [AH-V2-02B] 다른 항목과 달리 방치하면 D+3에 시스템이 자동 승인한다(소급 요청은 제외 — 수동 검토).
    //   관리자가 결정하지 않은 것과 못 본 것이 같은 결과를 내므로 최상단에 둔다.
    //   기존 발견 경로는 알림뿐이었고, 경고(D+1·D+2)도 알림이라 함께 사라졌다.
    if (_verified(up, Perm.manageWorkers)) {
      final resign = cs?.actions.resignRequest;
      final soon = resign?.soonCount ?? 0;
      // [D3-RETRO-EXCLUDE] 소급 요청은 자동 승인되지 않는다 — 서버가 따로 센 수동 검토 수.
      //   null(구버전 서버가 보내지 않음)이면 말하지 않는다. "0건"으로 확정하지 않는다.
      final manual = resign?.manualReviewCount;
      final resignN = resign?.count ?? 0;
      add(
        icon: Icons.logout_outlined, label: '퇴사 요청',
        desc: '퇴사 요청을 검토해 주세요',
        // [CP04 §4] soon 은 자동승인 제외가 완결되지 않은 집계 — `빠른 검토 필요 N건`/warning(확약 문구 0). 수동 검토는 가용값일 때만.
        subs: [
          if (manual != null && manual > 0) _TaskSub('수동 검토 $manual건'),
          if (soon > 0) _TaskSub('빠른 검토 필요 $soon건', tone: _SubTone.warning),
        ],
        count: resignN,
        available: resign?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!_verified(up, Perm.manageWorkers)) {
            _permBlockedToast(up, Perm.manageWorkers, '근로자 관리 권한이 없어요'); return;
          }
          if (!_ensureCanonicalSummary(context)) return;
          final sec = _canonicalSummary!.actions.resignRequest;
          if (!sec.available) { _showCanonicalError(context); return; }
          if (sec.count == 0) return;
          final affectedBiz = sec.byBusiness.where((b) => b.count > 0).toList();
          final countMap = <String, int>{for (final b in sec.byBusiness) b.businessId: b.count};
          final bizId = await _pickBizFromSummary(
            context: context, sheetTitle: '퇴사 요청', totalCount: sec.count,
            bizIds: affectedBiz.map((b) => b.businessId).toList(),
            countPerBiz: countMap,
          );
          if (bizId == null || !context.mounted) return;
          // 기존 처리 UI 재사용 — 이 다이얼로그는 businessId만 받아
          // PENDING 목록을 자체 조회한다 (단건 전용 아님).
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => ResignRequestManagementDialog(
              businessId: bizId,
              onChanged: () {},
            ),
          );
          if (mounted) unawaited(_loadCanonicalSummary());
        })),
      );
    }

    // [AH-V2-05B.3] 연체 급여가 있을 때 '이체 대기'가 들어갈 자리.
    //   퇴사 요청 바로 뒤 — 퇴사 요청이 권한·0건으로 빠졌으면 자연히 맨 앞이 된다.
    //   라벨 비교가 아니라 이 시점의 길이를 쓰므로 뒤 행이 늘어도 흔들리지 않는다.
    final overdueWageSlot = result.length;

    // ── [U304b-B] 오늘·7일 운영 행동 — 오늘 카드에서 옮겨 왔다 ─────────────
    //   판정304b §4.1: 긴급 건도 예외 없이 **처리할 일이 수량·실행 행동을 한 번만 소유**한다.
    //   오늘 카드에는 같은 줄의 징후만 남는다. 진행 중 공백·현재 근태·가장 가까운 시작 전 충원을
    //   같은 긴급 구역(퇴사 요청·연체 이체 뒤, 지원 검토 앞)에 둔다 — 법적·급여 기한을 밀지 않는다.
    //   데이터를 확인하지 못하면 행을 만들지 않고(available=false) 섹션 하단 안내가 말한다.
    final board = _currentBoard();

    // a. 진행 중 배정 공백 — 공고 관리(업무 현황 원천이 같은 권한). 시작 후 충원 허용 정책 확장 0.
    if (_verified(up, Perm.manageTo) && board != null) {
      final vNow = board.vNow;
      add(
        icon: Icons.person_search_outlined, label: '진행 중 배정 공백',
        desc: '시작 후 충원 가능 여부는 현황에서 확인해 주세요',
        count: vNow, pill: '$vNow자리',
        available: _todayUnitsFailedBiz == 0,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          final b = _currentBoard();
          if (b == null || b.vNow == 0) return;
          await _openDayApplicants(context, b.day, b.vNowBusinessIds);
        })),
      );
    }

    // b. 근태 확인 — 오늘 로스터의 검토 필요(AttendanceStatusDialog 검토 탭과 같은 판정).
    //   단위 건 · 한 배정의 복수 사유는 한 건. 전날 시작 야간(Kprev)은 이번 범위에서 따로 세지 않는다.
    if (_verified(up, Perm.manageWorkers)) {
      final k = _todayNeedsAttention;
      add(
        icon: Icons.schedule_outlined, label: '근태 확인',
        desc: '출퇴근 기록을 확인해 주세요',
        subs: [if (k != null && k > 0) _TaskSub('오늘 $k건')],
        count: k ?? 0,
        available: !_attendanceLoading && k != null,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(
            context, () => _openTodayAttendanceDialog(context))),
      );
    }

    // c. 시작 전 충원 확인 — D…D+7 의 시작 전 공백 중 서버가 충원 경로를 연다고 말한 자리(F).
    //   오늘 = 업무 회차(공개 모집 중 또는 초대 열림), D+1…D+7 = 기존 readiness 부족(종료 단위 제외).
    //   단위 자리. 실제 확정·초대 직전 서버가 다시 판정한다.
    if (_verified(up, Perm.manageTo)) {
      final fill = _fillTargets(board);
      final sr = _staffingReadiness;
      final total = fill.fold<int>(0, (a, x) => a + x.seats);
      String? desc;
      if (fill.isNotEmpty) {
        final first = fill.first;
        final md = '${first.date.month}/${first.date.day}';
        desc = first.earliest != null
            ? '오늘부터 앞으로 7일 · 가장 빠른 시작 $md ${first.earliest}'
            : '오늘부터 앞으로 7일 · 가장 빠른 날 $md';
      }
      add(
        icon: Icons.group_add_outlined, label: '시작 전 충원 확인',
        desc: desc ?? '오늘부터 앞으로 7일',
        subs: [
          if (sr != null && sr.partial) const _TaskSub('일부 사업장은 확인하지 못했어요', tone: _SubTone.warning),
        ],
        count: total, pill: '$total자리',
        available: board != null && _todayUnitsFailedBiz == 0 && sr != null && sr.hasUsableData,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          final targets = _fillTargets(_currentBoard());
          if (targets.isEmpty) return;
          var pick = targets.first;
          if (targets.length > 1) {
            final id = await HomeTargetPickSheet.show(
              context,
              title: '시작 전 충원 확인',
              subtitle: '날짜를 고르면 그날의 업무 현황으로 가요',
              items: [
                for (final t in targets)
                  HomeTargetPickItem(
                    id: t.key,
                    title: _futureDateLabel(t.key),
                    detail: t.earliest != null
                        ? '${t.seats}자리 · 가장 빠른 시작 ${t.earliest}'
                        : '${t.seats}자리',
                  ),
              ],
            );
            if (id == null || !context.mounted) return;
            pick = targets.firstWhere((t) => t.key == id, orElse: () => targets.first);
          }
          await _openDayApplicants(context, pick.date, pick.bizIds);
        })),
      );
    }

    // 2. 지원 검토 — canManageTo
  
    if (_verified(up, Perm.manageTo)) {
      final approval = cs?.actions.approval;
      final approvalN = approval?.count ?? 0;
      add(
        icon: Icons.assignment_late_outlined, label: '지원 검토',
        desc: '대기 중인 지원을 확인해 주세요',
        subs: [
          if ((approval?.overdueCount ?? 0) > 0) _TaskSub('긴급 ${approval!.overdueCount}건', tone: _SubTone.urgent),
        ],
        // [R7-P1-4 H1] 단위는 **건**이다 — 서버(`srvHomeApproval`)가 세는 것은
        //   `applications where status == PENDING` 이고, 한 사람이 여러 공고에
        //   PENDING 을 동시에 낼 수 있다(Application = 관심 표현). `명` 이라고 하면
        //   없는 사람을 센다. 같은 행의 배지가 이미 `긴급 N건` 이고, 목적지
        //   drill-down 시트도 `총 N건` 이다.
        count: approvalN,
        available: approval?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          final businesses = await _getBusinesses();
          if (businesses.isEmpty || !context.mounted) return;
          // [AH-V2-04C] Home이 '긴급 N건'을 강조했으면 그 집합으로 바로 착지한다.
          //   긴급이 0이면 기존대로 전체 — 오늘/예정으로 임의 이동하지 않는다.
          //   매 진입 시 최신 canonical summary를 기준으로 다시 판단한다.
          final changed = await Navigator.push<bool>(context,
            SupportReviewQueueScreen.route(
              businessIds: businesses.map((b) => b.id).toList(),
              businesses: businesses,
              initialFilter: (approval?.overdueCount ?? 0) > 0
                  ? SupportReviewFilter.overdue
                  : SupportReviewFilter.all,
            ),
          );
          if (changed == true && mounted) {
            unawaited(_loadCanonicalSummary());
            // [POSTING-V2-02B.2] 승인/거절은 DayApplicantsDialog와 같은
            //   updateApplicationStatus CF를 타므로 동일 카운터를 움직인다.
            WorkforceController.notifyDataChanged(
              origin: AdminMutationOrigin.home,
            );
          }
        })),
      );
    }

    // ── [U304b-D] 예약 공개 확인 — 서버가 알려진 공개 중단 사유를 남긴 미공개 예약 공고 ──
    //   (publishMode=scheduled · isPublished=false · 공개 시각 지남 · 알려진 사유 코드 · 진행중 목록).
    //   공고 현황 카드에는 숫자 없이 징후만 — 건수·행동은 여기 한 곳. 사유는 서버의 **마지막 기록**이라
    //   수정 화면에서 현재 준비·공개 상태를 다시 본다. 단순 시각 경과·조회 실패·모르는 코드는 세지 않는다.
    if (_canSeePostings(up)) {
      final sum = _postingSummary(up);
      final blocked = sum?.blocked ?? const <TOGroupItem>[];
      add(
        icon: Icons.schedule_send_outlined, label: '예약 공개 확인',
        desc: '서버에 기록된 공개 중단 사유를 확인해 주세요',
        count: blocked.length,
        available: sum != null && _postingController.loadError == null,
        onTap: () => _safeNavigate(() async {
          final list = _postingSummary(up)?.blocked ?? const <TOGroupItem>[];
          if (list.isEmpty) return;
          var pick = list.first;
          if (list.length > 1) {
            final id = await HomeTargetPickSheet.show(
              context,
              title: '예약 공개 확인',
              subtitle: '공고를 고르면 수정 화면에서 중단 사유를 볼 수 있어요',
              items: [
                for (final g in list)
                  HomeTargetPickItem(
                    id: g.id,
                    title: g.title,
                    detail: _isMultiBusinessScope ? g.businessName : null,
                  ),
              ],
            );
            if (id == null || !context.mounted) return;
            pick = list.firstWhere((g) => g.id == id, orElse: () => list.first);
          }
          if (!context.mounted) return;
          await NavigationHelper.push<bool>(
            context,
            useRootNavigator: true,
            destination: AdminEditTOScreen(to: pick.masterTO),
            onReturn: (result) {
              if (result == true && mounted) {
                _loadPostings();
                WorkforceController.notifyDataChanged(origin: AdminMutationOrigin.home);
              }
            },
          );
        }),
      );
    }

    // 3. 일정 변경 요청 — canManageWorkers
    // [AH-V2-02C] 지원자가 보낸 휴무/휴무취소/추가근무취소 요청.
    //   서버가 requestedBy == APPLICANT 로 이미 걸러서 내려준다 —
    //   관리자가 보낸 NO_WORK/EXTRA_WORK는 근로자 응답 대기라 여기 없다.
    //   자동 처리가 없어 방치하면 영구 PENDING으로 남는다.
    if (_verified(up, Perm.manageWorkers)) {
      final sched = cs?.actions.scheduleChangeRequest;
      add(
        icon: Icons.edit_calendar_outlined, label: '일정 변경 요청',
        desc: '근로자의 일정 변경 요청이 있어요',
        count: sched?.count ?? 0,
        available: sched?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!_verified(up, Perm.manageWorkers)) {
            _permBlockedToast(up, Perm.manageWorkers, '근로자 관리 권한이 없어요'); return;
          }
          if (!_ensureCanonicalSummary(context)) return;
          final sec = _canonicalSummary!.actions.scheduleChangeRequest;
          if (!sec.available) { _showCanonicalError(context); return; }
          if (sec.count == 0) return;
          final affectedBiz = sec.byBusiness.where((b) => b.count > 0).toList();
          final countMap = <String, int>{for (final b in sec.byBusiness) b.businessId: b.count};
          final bizId = await _pickBizFromSummary(
            context: context, sheetTitle: '일정 변경 요청', totalCount: sec.count,
            bizIds: affectedBiz.map((b) => b.businessId).toList(),
            countPerBiz: countMap,
          );
          if (bizId == null || !context.mounted) return;
          // 기존 처리 UI 재사용 — businessId만 받아 목록을 자체 조회하고
          // requestedBy == APPLICANT 로 필터한 뒤 PENDING을 기본 표시한다.
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => ScheduleRequestManagementDialog(
              businessId: bizId,
              onChanged: () {},
            ),
          );
          if (mounted) unawaited(_loadCanonicalSummary());
        })),
      );
    }

    // 4. 계약 미발송 — canManageContract
    if (_verified(up, Perm.manageContract)) {
      final unsent = cs?.actions.unsentContract;
      add(
        icon: Icons.folder_off_outlined, label: '계약 미발송',
        desc: '발송이 필요한 계약이 있어요',
        // [R7-P1-4 H1] 단위는 **건**이다 — 서버는 좌석을 가진 지원서를 순회하며
        //   `아직 발송되지 않은 계약서`를 센다(`CONTRACT_SEAT_STATUSES`).
        //   한 사람이 두 자리를 확정받으면 보낼 계약서도 두 건이다.
        count: unsent?.count ?? 0,
        available: unsent?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!_verified(up, Perm.manageContract)) {
            _permBlockedToast(up, Perm.manageContract, '계약서 관리 권한이 없어요'); return;
          }
          if (!_ensureCanonicalSummary(context)) return;
          final sec = _canonicalSummary!.actions.unsentContract;
          if (!sec.available) { _showCanonicalError(context); return; }
          if (sec.count == 0) return;
          final unsentBiz = sec.byBusiness.where((b) => b.count > 0).toList();
          final countMap = <String, int>{for (final b in sec.byBusiness) b.businessId: b.count};
          final bizId = await _pickBizFromSummary(
            context: context, sheetTitle: '계약 미발송', totalCount: sec.count,
            bizIds: unsentBiz.map((b) => b.businessId).toList(), countPerBiz: countMap,
          );
          if (bizId == null || !context.mounted) return;
          final businesses = await _getBusinesses();
          final bizName = businesses.where((b) => b.id == bizId).firstOrNull?.name;
          if (!context.mounted) return;
          await Navigator.push(context, MaterialPageRoute(
            builder: (_) => AdminContractManagementScreen(
                businessId: bizId, businessName: bizName, initialTab: 1),
          ));
          if (mounted) unawaited(_loadCanonicalSummary());
        })),
      );
    }

    // 5. 마감 필요 — canManageWage
    if (_verified(up, Perm.manageWage)) {
      final unclosed = cs?.actions.unclosed;
      final unclosedN = unclosed?.count ?? 0;
      add(
        icon: Icons.lock_open_outlined, label: '마감 필요',
        // 사업장×KST 근무일 합계 — 단위 `일`(알약 `N일`). 같은 날짜여도 사업장별로 각각 센다.
        desc: '사업장별 미마감 근무일 합계',
        // [ADMIN-HOME.31] ISO('2026-10-05') 대신 앱의 날짜 표기 — 값·기준은 그대로(연도 보존).
        subs: [
          if (unclosed?.oldestDate != null) _TaskSub('가장 오래된 날 ${_dotDate(unclosed!.oldestDate!)}'),
        ],
        count: unclosedN, pill: '$unclosedN일',
        available: unclosed?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          final changed = await Navigator.push<bool>(context, UnclosedActionQueueScreen.route());
          if (changed == true && mounted) unawaited(_loadCanonicalSummary());
        })),
      );
    }

    // 6. 중간정산 요청 — canManageWage
    // [AH-V2-02A] 근로자가 보낸 중간정산 요청(interim_settlement_requests
    //   status=PENDING). showPendingSettlementOnly는 "홈 진입 시 true"로
    //   설계돼 있었으나 Home에서 넘기는 곳이 없어 dead parameter였다.
    if (_verified(up, Perm.manageWage)) {
      final settlement = cs?.actions.settlementRequest;
      add(
        icon: Icons.payments_outlined, label: '중간정산 요청',
        desc: '대기 중인 중간정산 요청이 있어요',
        count: settlement?.count ?? 0,
        available: settlement?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!_ensureCanonicalSummary(context)) return;
          final sec = _canonicalSummary!.actions.settlementRequest;
          if (!sec.available) { _showCanonicalError(context); return; }
          if (sec.count == 0) return;
          final affectedBiz = sec.byBusiness.where((b) => b.count > 0).toList();
          final countMap = <String, int>{for (final b in sec.byBusiness) b.businessId: b.count};
          // 중간정산 탭(3) + PENDING 전용 필터 — 승인·거절·처리완료 건 제외
          await _toPayrollTabDrilldown(
            context: context, tab: 3, sheetTitle: '중간정산 요청',
            bizIds: affectedBiz.map((b) => b.businessId).toList(),
            countPerBiz: countMap,
            showPendingSettlementOnly: true,
          );
        })),
      );
    }

    // 7. 급여 변경 요청 — canManageWage
    // [AH-V2-02A] 근로자가 보낸 급여 지급주기 변경 요청(payment_change_requests
    //   status=PENDING). CF·DTO는 이미 집계해 내려보내고 있었고 Home row만 없었다.
    //   방치하면 effectiveFrom(다음 지급 주기) 전에 처리되지 못한다.
    if (_verified(up, Perm.manageWage)) {
      final wageChange = cs?.actions.wageChangeRequest;
      add(
        icon: Icons.edit_calendar_outlined, label: '급여 변경 요청',
        // 지급방식(주기) 변경 — 지급액 변경이라고 쓰지 않는다.
        desc: '지급방식 변경 요청을 확인해 주세요',
        count: wageChange?.count ?? 0,
        available: wageChange?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!_ensureCanonicalSummary(context)) return;
          final sec = _canonicalSummary!.actions.wageChangeRequest;
          if (!sec.available) { _showCanonicalError(context); return; }
          if (sec.count == 0) return;
          final affectedBiz = sec.byBusiness.where((b) => b.count > 0).toList();
          final countMap = <String, int>{for (final b in sec.byBusiness) b.businessId: b.count};
          // 변경요청 탭(2) — 급여 첫 화면이 아니라 실제 처리 목록으로 진입
          await _toPayrollTabDrilldown(
            context: context, tab: 2, sheetTitle: '급여 변경 요청',
            bizIds: affectedBiz.map((b) => b.businessId).toList(),
            countPerBiz: countMap,
          );
        })),
      );
    }

    // 8. 이체 대기 — canManageWage
    if (_verified(up, Perm.manageWage)) {
      final wage = cs?.actions.unpaidWage;
      final wageParts = <_TaskSub>[];
      if ((wage?.overdueCount ?? 0) > 0) wageParts.add(_TaskSub('연체 ${wage!.overdueCount}건', tone: _SubTone.urgent));
      // [R7-P1-4 H1] 단위는 **건**이다. 서버는 이 값을 고유 userId 수로 세지만
      //   (`missingUserIds.size`), 목적지 급여 화면에서 그 사람 하나가 카드
      //   하나(`userId::no_date`)이고 아래 `wageTotal` 이 그 카드 수를 `건` 으로
      //   합산한다. 같은 값이 배지에서는 `명`, 합계에서는 `건` 이면 두 숫자의
      //   관계가 끊긴다 — 처리 단위(카드=이체 묶음)로 맞춘다.
      if ((wage?.missingDueDateCount ?? 0) > 0) wageParts.add(_TaskSub('지급일 확인 필요 ${wage!.missingDueDateCount}건'));
      // count(지급일 있는 그룹) + missingDueDateCount(지급일 없는 유니크 유저) 합산
      final wageTotal = (wage?.count ?? 0) + (wage?.missingDueDateCount ?? 0);
      // [AH-V2-05B.3] 지급예정일이 지난 급여가 있으면 퇴사 요청 바로 뒤로 올린다.
      //   평상시에는 8순위 그대로 — 정기 이체 대기 물량이 많다는 것은 긴급이 아니다.
      //   조건은 canonical overdueCount 하나뿐이다. count·missingDueDateCount·
      //   배지 문자열은 이동 근거로 쓰지 않는다.
      //   available=false면 숫자를 신뢰할 수 없으므로 옮기지 않는다.
      //   [HOME-V2-08D.5] 그때는 행 자체가 생기지 않고, 확인하지 못했다는
      //   사실은 섹션 하단 notice가 말한다.
      final wageOverdue = wage?.available == true && (wage?.overdueCount ?? 0) > 0;
      add(
        icon: Icons.account_balance_wallet_outlined, label: '이체 대기',
        // N = count + missingDueDateCount 처리카드 단위(알약 `N건`). 은행 입금·실지급 완료로 확약하지 않는다.
        desc: '이체 확인이 필요한 급여가 있어요',
        subs: wageParts,
        count: wageTotal,
        available: wage?.available ?? false,
        atIndex: wageOverdue ? overdueWageSlot : null,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!_ensureCanonicalSummary(context)) return;
          final w = _canonicalSummary!.actions.unpaidWage;
          if (!w.available) { _showCanonicalError(context); return; }
          if (w.count == 0 && w.missingDueDateCount == 0) return;
          final affectedBiz = w.byBusiness.where((b) => b.count > 0 || b.missingDueDateCount > 0).toList();
          final countMap = <String, int>{for (final b in w.byBusiness) b.businessId: b.count};
          final missingMap = <String, int>{for (final b in w.byBusiness) b.businessId: b.missingDueDateCount};
          await _toPayrollTabDrilldown(
            context: context, tab: 0, sheetTitle: '이체 대기',
            bizIds: affectedBiz.map((b) => b.businessId).toList(),
            countPerBiz: countMap, showAllOutstanding: true,
            secondaryLabel: '지급일 확인 필요', secondaryCountPerBiz: missingMap,
          );
        })),
      );
    }

    // 9. 계약 확인 필요 — canManageContract
    // ExpiringContractsScreen 진입점 추가
    // 홈 upcoming.expiringContract 데이터가 계산되지만 UI 진입 경로가 없었던 P2 갭 수정
    //
    // [HOME-V2-08D.5.1] 이 블록은 `이체 대기`(canManageWage)의 if 안에 중첩돼
    //   있었다. 그래서 계약서 권한만 가진 SubAdmin은 실제 종료 예정 계약이
    //   있어도 이 행을 볼 수 없었다 — 없는 업무를 보여주던 08D.5의 반대 방향
    //   결함이다. canonical 권한은 server aggregation·행 onTap 가드·
    //   contractExpiringReminder 알림 모두 canManageContract 단독이다.
    if (_verified(up, Perm.manageContract)) {
      final expiring = cs?.upcoming.expiringContract;
      // [CORRECTION-EXPIRED-UNDECIDED-RENEWAL-ACTION-SURFACE]
      //   `종료 예정`은 이미 끝난 계약을 부를 이름이 아니다. 만료된 미결정
      //   건이 같은 줄에 들어오므로 우산 라벨을 쓰고, 늦은 건수는 따로 말한다.
      final expiredCount = cs?.upcoming.expiredContractCount ?? 0;
      final totalDecisions = expiring?.count ?? 0;
      add(
        icon: Icons.event_busy_outlined, label: '계약 확인 필요',
        // [R7-P1-4 H1] 단위는 **건**이다 — 서버(`srvHomeExpiringContract`)는 갱신
        //   결정이 필요한 **장기 지원서(관계)**를 센다. 한 사람이 같은 사업장에서
        //   두 관계를 가지면 결정도 두 건이다.
        // 주 알약 N(같은 집합)과 `만료 후 미결정 M건` 보조줄(expired>0)로 숫자와 사유를 나눈다.
        desc: '연장·종료를 정할 계약을 확인해 주세요',
        subs: [
          if (expiredCount > 0) _TaskSub('만료 후 미결정 $expiredCount건', tone: _SubTone.urgent),
        ],
        count: totalDecisions,
        available: expiring?.available ?? false,
        onTap: () => _safeNavigate(() => _requireApprovedBusiness(context, () async {
          if (!_verified(up, Perm.manageContract)) {
            _permBlockedToast(up, Perm.manageContract, '계약서 관리 권한이 없어요'); return;
          }
          if (!_ensureCanonicalSummary(context)) return;
          final sec = _canonicalSummary!.upcoming.expiringContract;
          if (!sec.available) { _showCanonicalError(context); return; }
          if (sec.count == 0) return;
          final businesses = await _getBusinesses();
          if (!context.mounted) return;
          // byBusiness에서 count > 0인 사업장만 전달 (없으면 전체 전달)
          final expiringBizIds = sec.byBusiness
              .where((b) => b.count > 0)
              .map((b) => b.businessId)
              .toList();
          final relevantBiz = businesses
              .where((b) =>
                  expiringBizIds.isEmpty || expiringBizIds.contains(b.id))
              .toList();
          await Navigator.push(context, MaterialPageRoute(
            builder: (_) => ExpiringContractsScreen(
              businessIds: expiringBizIds.isEmpty
                  ? businesses.map((b) => b.id).toList()
                  : expiringBizIds,
              businesses: relevantBiz,
            ),
          ));
          if (mounted) unawaited(_loadCanonicalSummary());
        })),
      );
    }

    return result;
  }

  /// [HOME-V2-08D.5] 확인하지 못한 task source의 수 — **행이 아니라 상태다.**
  ///
  /// `available == false`는 서버 `aggSimple`에서
  /// `permCount > 0 && successCount === permCount`의 부정이므로 두 가지를 겸한다:
  ///   · 권한 있는 사업장 중 하나라도 쿼리 실패
  ///   · 그 task에 대한 권한이 **어느 사업장에도** 없음(permCount == 0)
  ///
  /// 그래서 **클라이언트 권한 게이트를 통과한 항목만** 센다. 권한이 없어 비어
  /// 있는 것을 장애라고 말하면 보안·UX가 둘 다 틀린다(§15).
  ///
  /// 전체 실패(cs == null)는 여기서 세지 않는다 — 그건 `일부`가 아니라
  /// 섹션 전체의 상태이고 다른 문구를 쓴다.
  int _unknownTaskCount(UserProvider up, AdminHomeSummaryModel? cs) {
    if (cs == null) return 0;
    // _makeActionRows의 9종과 **같은** 권한 게이트를 쓴다.
    final canWorkers  = _verified(up, Perm.manageWorkers);
    final canTo       = _verified(up, Perm.manageTo);
    final canContract = _verified(up, Perm.manageContract);
    final canWage     = _verified(up, Perm.manageWage);

    var n = 0;
    void chk({required bool permitted, required bool available}) {
      if (permitted && !available) n++;
    }

    final a = cs.actions;
    chk(permitted: canWorkers,  available: a.resignRequest.available);
    chk(permitted: canTo,       available: a.approval.available);
    chk(permitted: canWorkers,  available: a.scheduleChangeRequest.available);
    chk(permitted: canContract, available: a.unsentContract.available);
    chk(permitted: canWage,     available: a.unclosed.available);
    chk(permitted: canWage,     available: a.settlementRequest.available);
    chk(permitted: canWage,     available: a.wageChangeRequest.available);
    chk(permitted: canWage,     available: a.unpaidWage.available);
    chk(permitted: canContract, available: cs.upcoming.expiringContract.available);
    // 오늘·7일 운영 행동의 원천 — 확인하지 못했으면(전체·부분 실패) 행을 만들지 않고 여기서 센다.
    //   로딩 중·권한 없음은 장애가 아니다.
    if (canTo && _todayUnitsConnected && !_todayUnitsLoading && !_todayUnitsDenied &&
        (_todayUnits == null || _todayUnitsFailedBiz > 0)) {
      n++;
    }
    final sr = _staffingReadiness;
    if (canTo && !_staffingLoading && (sr == null || !sr.hasUsableData)) n++;
    if (canWorkers && !_attendanceLoading && _todayNeedsAttention == null) n++;
    if (_canSeePostings(up) && _postingController.loadError != null && !_postingController.isLoading) n++;
    return n;
  }

  /// [U304b-B] 시작 전 충원 확인의 날짜별 대상 — 오늘(업무 회차) + D+1…D+7(readiness 부족).
  ///   날짜순. 0 자리 날짜는 넣지 않는다.
  List<_FillTarget> _fillTargets(HomeTodayBoard? board) {
    final out = <_FillTarget>[];
    if (board != null && board.fToday > 0) {
      final d = board.day;
      out.add(_FillTarget(
        key: '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}',
        date: d,
        seats: board.fToday,
        bizIds: board.fTodayBusinessIds,
        earliest: board.fTodayEarliest,
      ));
    }
    final sr = _staffingReadiness;
    if (sr != null && sr.hasUsableData) {
      for (final d in sr.days.skip(1)) {
        if (d.shortageCount <= 0) continue;
        final date = _HomeBoards._parseYmd(d.date);
        if (date == null) continue;
        out.add(_FillTarget(
          key: d.date,
          date: date,
          seats: d.shortageCount,
          bizIds: d.shortageBusinesses.map((b) => b.businessId).toList(),
        ));
      }
    }
    out.sort((a, b) => a.date.compareTo(b.date));
    return out;
  }

  /// [HOME-V2-08D.5] 업무 상태를 확인하지 못했다는 **데이터 상태** 한 줄.
  ///
  /// 어떤 업무인지 말하지 않는다 — `퇴사 요청을 확인하지 못했어요`는 퇴사 요청이
  /// 실재한다는 뜻으로 읽힌다(§9). 말하는 것은 "우리가 못 읽었다"까지다.
  /// 재시도는 기존 canonical summary 로더를 그대로 쓴다.
  Widget _taskHealthNotice(double s, {required bool total}) {
    return _todayOpsErrorRow(s,
      message: total
          ? '처리할 업무 상태를 확인하지 못했어요'
          : '일부 업무 상태를 확인하지 못했어요',
      onRetry: () => unawaited(_loadCanonicalSummary()),
      // 일부 미확인은 부분 실패 표현(작은 주의+중립), 전체 미확인은 실패 안내 errorDark 그대로.
      partial: !total,
    );
  }

  /// [CP04] 처리할 일 한 행(정밀 §5). 상자 없는 Material outlined 아이콘 24(진남색) · 제목 17/700 · 정확 일반 설명 14 ·
  ///   보조줄(실제 metadata, 긴급·연체·만료만 errorDark) · 수량 알약(#E3EAFE, 총수+단위 `N건`/`N일`·99+ 없음 · [판정283 A안] 제목 옆, 못 들면 다음 줄) · 꺾쇠 18(#45474E · 오른쪽엔 꺾쇠만).
  ///   행 min 68·H16/V10, 내용이 크면 자연 확장. 뒤(꺾쇠)가 본문을 압박하면 아래 오른쪽 줄(_rowWithTrailing · 공용 판정식 그대로) — [DU585b] 이웃 두 낱말이 한 줄에 못 들 때도(pairWords).
  ///   행 전체가 receiver 하나 — 의미 이름 `제목, 총수+단위, 설명[, 보조줄], 열기`(아이콘·알약·꺾쇠 장식, 같은 콜백). 색은 행 종류로 칠하지 않는다.
  Widget _buildActionRowWidget(
    BuildContext context, double s,
    _TaskRow item,
    {required bool isLast}
  ) {
    // [DU555] 이름 = 카드 · 목록 제목 17/1.3/700(이전 17/1.25) · 설명(다음 행동) = R-3 판단 본문 16/1.5/400 · R-6 textPrimary(이전 14/1.35 textSecondary) ·
    //   보조줄(운영 판단) = R-3 본문 16/1.5 · tone 색과 400/700 그대로 · 설명 → 보조줄 4(R-7 · 이전 2) · 알약 = 짧은 카운트 14/1.3/700(이전 14/1.2) · 폭 측정(bodyTexts)도 같은 스타일.
    TextStyle subStyle(_TaskSub sub) =>
        AppTextStyles.roleBody(color: sub.color).copyWith(fontWeight: sub.tone == _SubTone.neutral ? FontWeight.w400 : FontWeight.w700);
    // [판정283 A안 · 대표 결정 2026-11-26 · X1 실기기 '빡빡함'] 수량 알약(총수+단위)을 오른쪽 뒤에서 제목 옆으로 옮긴다 —
    //   오른쪽엔 꺾쇠만 남겨 본문 열 폭을 되찾는다. 제목+알약이 한 줄에 못 들면 Wrap 이 알약을 본문 열 안 다음 줄 왼쪽으로 내린다
    //   (글자 축소·말줄임·고정 높이 0). 알약 모양(바탕·패딩·최소 크기)·글 스타일은 이전과 같다.
    final pillStyle = AppTextStyles.roleBadge(color: AppColors.brand);
    final pill = Container(
      constraints: const BoxConstraints(minWidth: 36, minHeight: 24),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: ConceptSurface.count(),
      child: Center(widthFactor: 1, heightFactor: 1, child: Text(item.pill, style: pillStyle)),
    );
    final body = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(TextLayout.keepWords(item.label), semanticsLabel: item.label, style: AppTextStyles.roleCardTitle()),
          pill,
        ],
      ),
      const SizedBox(height: 4),
      Text(TextLayout.keepWords(item.desc), semanticsLabel: item.desc, style: AppTextStyles.roleBody()),
      for (final sub in item.subs) ...[
        const SizedBox(height: 4),
        Text(TextLayout.keepWords(sub.text), semanticsLabel: sub.text, style: subStyle(sub)),
      ],
    ]);
    const trailing = Icon(Icons.chevron_right, size: 18, color: AppColors.conceptChevron);
    // [판정283 A안] 의미 이름 = `제목, 총수+단위, 설명[, 보조줄], 열기` — 보이는 순서(제목 → 알약 → 설명) 그대로, 총수+단위는 한 번.
    //   설명이 총수를 되풀이하지 않으므로 알약 글을 여기 넣어야 수량이 읽힌다. 행 하나·버튼 하나·같은 콜백은 그대로.
    final semanticsLabel = [item.label, item.pill, item.desc, for (final sub in item.subs) sub.text, '열기'].join(', ');
    return Column(children: [
      Semantics(
        container: true,
        button: true,
        label: semanticsLabel,
        excludeSemantics: true,
        onTap: item.onTap,
        child: InkWell(
          onTap: item.onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 68),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: _rowWithTrailing(
                context,
                leading: Icon(item.icon, size: 24, color: AppColors.conceptNavy),
                leadingWidth: 24,
                leadingGap: 12,
                body: body,
                bodyTexts: [
                  (TextLayout.keepWords(item.label), AppTextStyles.roleCardTitle()),
                  // [판정283 A안] 알약이 본문 열(제목 묶음)로 들어왔으니 그 글도 본문 측정에 넣는다(실제 스타일·글자 배율 — _oneLineWidth).
                  (item.pill, pillStyle),
                  (TextLayout.keepWords(item.desc), AppTextStyles.roleBody()),
                  for (final sub in item.subs) (TextLayout.keepWords(sub.text), subStyle(sub)),
                ],
                trailing: trailing,
                trailingWidth: 18,
                // [DU585b] 판정148 F148-B-TASK-READING — 낱말이 한 줄에 하나씩 쌓이면 알약·꺾쇠를 아래 줄로(본문 폭 확보 · 행 탭/의미 이름/순서 그대로).
                pairWords: true,
              ),
            ),
          ),
        ),
      ),
      if (!isLast)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Container(height: 1 / MediaQuery.devicePixelRatioOf(context), color: AppColors.conceptDivider),
        ),
    ]);
  }
}

/// [CP04] 처리할 일 한 행의 표시 값 — 값·조건·권한·목적지는 `_makeActionRows` 의 기존 판정 그대로다.
class _TaskRow {
  const _TaskRow({
    required this.icon,
    required this.label,
    required this.desc,
    required this.pill,
    required this.subs,
    required this.count,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  /// 정밀 §5 의 일반 설명 — [판정283 A안] 총수 없음(알약이 말한다).
  final String desc;
  /// 수량 알약 — canonical 총수+단위(`N건`, 마감은 `N일`) · 99+ 같은 상한 없음. [판정283 A안] 단위는 알약과 의미 이름이 말한다(설명은 총수를 되풀이하지 않는다).
  final String pill;
  final List<_TaskSub> subs;
  final int count;
  final VoidCallback onTap;
}

/// [U304b-B] 시작 전 충원 확인의 날짜 하나 — 자리 수와 대상 사업장.
class _FillTarget {
  const _FillTarget({
    required this.key,
    required this.date,
    required this.seats,
    required this.bizIds,
    this.earliest,
  });
  /// 'YYYY-MM-DD'
  final String key;
  final DateTime date;
  final int seats;
  final List<String> bizIds;
  /// 오늘이면 가장 이른 대상 시작(HH:mm). 다른 날은 회차 시각이 응답에 없어 null.
  final String? earliest;
}

enum _SubTone { neutral, warning, urgent }

/// [CP04] 보조줄 — 실제 metadata(긴급·연체·만료·빠른 검토·수동 검토·지급일 확인·가장 오래된 날).
class _TaskSub {
  const _TaskSub(this.text, {this.tone = _SubTone.neutral});
  final String text;
  final _SubTone tone;
  Color get color => switch (tone) {
        _SubTone.urgent => AppColors.errorDark,
        _SubTone.warning => AppColors.warningDark,
        _SubTone.neutral => AppColors.textPrimary, // [DU578] 판정148 F148-R6 운영 판단 보조줄 textPrimary(이전 textSecondary) · warning/urgent 의미색 · 700 그대로
      };
}


/// [D316 §2.1] 현재 시간대(>0) 행만 옅은 brandSurface 바탕 — 반경 8.
///   행 배치(아이콘 칸 · 본문 시작선)는 다른 시간 행과 같게 두고, 바탕만 좌우 8 · 위아래 6 바깥으로 칠한다
///   (카드 안쪽 여백 16 안 · 시간 행 사이 12 안). 누르는 면이 아니다.
class _D316WashPainter extends CustomPainter {
  const _D316WashPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(
      Rect.fromLTRB(-8, -6, size.width + 8, size.height + 6),
      const Radius.circular(8),
    );
    canvas.drawRRect(r, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_D316WashPainter old) => old.color != color;
}
