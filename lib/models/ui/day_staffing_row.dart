// [SYSTEM-INTEGRATION-R2] 하루치 FLEX 모집 단위(wdId) 한 줄.
//
// 부족은 지원서가 아니라 slot capacity에 속한다. 지원자가 0명인 모집 단위도
// 부족으로 존재하므로, 지원서에서 유도하면 그 부족은 화면에서 사라진다.
// 이 모델은 callableGetDayStaffingDetail이 slot에서 직접 읽어 준 canonical row다.

class DayStaffingRow {
  final String toId;
  final String toTitle;
  final String slotId;
  final String wdId;
  final String workType;
  final String startTime;
  final String endTime;
  final int requiredCount;
  final int confirmedCount;
  final int pendingCount;

  /// [R2 FINAL] 이 모집 단위가 종료됐는가 — 정원이 찬 것과 다르다.
  ///
  ///   `필요 5 · 확정 2 · 관리자가 마감` 은 `모두 찼다`가 아니라
  ///   `더 이상 뽑지 않는다`다. 충원 대상에서는 빠지지만, 이유는 다르게 말한다.
  final bool isClosed;

  /// [R7-P1-2 DEVICE.1I] 이 row 로 **새 모집 단위 그룹을 세우는가.**
  ///
  ///   일자별 인력 현황의 그룹 보강 루프는 "지원자 0명이어도 채울 수 있는
  ///   자리" 를 보여 주기 위한 것이다. 종료된 단위는 채울 수 없으므로 새
  ///   그룹을 만들지 않는다(이미 지원·초대로 그룹이 선 경우에는 종료 사실만
  ///   실어 준다 — 그 초대가 왜 수락되지 않는지 알 수 있어야 한다).
  ///
  ///   이 규칙 때문에 **raw row 수와 화면에 보이는 그룹 수가 다르다.**
  ///   DEV 실측(9/28·9/30): raw 8건 중 6건이 종료 → 본문 2건.
  ///   머리말·요약이 raw 를 세면 `공고 8개` 라고 하면서 본문에는 2개만 보인다.
  ///   그래서 이 술어를 이름으로 두고, 세는 쪽과 그리는 쪽이 같이 쓴다.
  bool get seedsGroup => !isClosed || inviteOpen;

  /// [U304b-A] 홈 `오늘의 근무` 가 이 row 를 **업무 1건**으로 세는가.
  ///
  ///   홈 카드의 숫자는 `업무별 현황`(일자별 인력 현황 다이얼로그)이 본문에 그리는
  ///   그룹과 같은 기준이어야 한다(대표 지적 · 판정304b §6 U304b-A). 다이얼로그는
  ///   [seedsGroup] 인 row 와, 지원·확정 사람이 있어 그룹이 이미 선 row 를 그린다.
  ///   그래서 종료된 단위라도 확정·대기 사람이 있으면 센다(유효 약속 보존 · 304 §3.1).
  ///   종료됐고 사람도 초대 여지도 없는 단위만 세지 않는다 — 다이얼로그 본문에도 없다.
  bool get countsAsDayUnit =>
      seedsGroup || confirmedCount > 0 || pendingCount > 0;

  /// [INVITE-TERMINAL] 지금 이 단위에 **새 초대**를 보낼 수 있는가 — 서버가 읽은
  /// 시각 기준(근무 시작 전 · 초대 효력 종료 아님 · 단위 자리 있음).
  ///
  /// 공개 지원이 자동 마감된 단위도 true 일 수 있다 — 관리자의 비공개 인력
  /// 제안은 근무 시작 전까지 열려 있다. 화면 힌트일 뿐이고 서버가 초대를 만들 때
  /// 다시 판정한다. 구버전 서버(필드 없음)는 false — 예전처럼 마감 단위에 초대를
  /// 권하지 않는다.
  final bool inviteOpen;

  /// [INVITE-CLOSURE-PROJECTION] 이 단위에 **이미 발송된 초대**가 끝났는가.
  ///
  ///   [isClosed] 는 공개 모집이 끝났다는 사실이고, 이것은 초대의 효력이다.
  ///   공개 지원 접수만 자동으로 끝난 단위는 isClosed=true · inviteEnded=false —
  ///   초대는 기한까지 수락될 수 있다(서버 수락 tx 와 같은 판정).
  ///   서버가 이 필드를 주지 않으면(구버전) [isClosed] 를 따른다 — 그때는
  ///   서버도 종료된 단위의 수락을 거절했다.
  final bool inviteEnded;

  /// 일자별 인력 현황 머리말의 범위 문구.
  ///
  ///   [dateLabel] 뒤에 `· 공고 N개 · 업무 M개` 를 붙인다. 수는 **화면이 그리는
  ///   그룹**에서 온다 — raw row 수가 아니다.
  ///   `전체` 라는 말은 쓰지 않는다: 사업장 전체인지 진입 시 좁혀진 범위인지
  ///   (`filterToId`) 이 화면이 단정할 수 없다.
  ///   보여 줄 그룹이 없거나 조회가 UNKNOWN 이면 날짜만 남긴다 — 수를 만들지
  ///   않는다.
  static String scopeLabel({
    required String dateLabel,
    required bool rowsUnknown,
    required Set<String> postingIds,
    required int workUnitCount,
  }) {
    if (rowsUnknown) return dateLabel;
    // [BUNDLE1 · 다중 사업장] 확인된 0 도 같은 자리에 적는다 — 사업장을 바꾸면 머리 줄이 사라져 '못 읽었는지/없는지'
    //   구별이 안 되고 화면 높이가 흔들렸다(실측 사업장 B). 못 읽은 경우(rowsUnknown)만 날짜만 남긴다.
    return '$dateLabel · 공고 ${postingIds.length}개 · 업무 $workUnitCount개';
  }

  /// [R7-P1-PRODUCT] 장기(고정) 공고의 모집 단위인가.
  ///
  /// 장기에는 슬롯이라는 개념이 없어 [slotId]가 빈 문자열이다. 그것은
  /// "식별할 수 없다"가 아니라 "그런 것이 존재하지 않는다"는 뜻이다.
  ///
  /// ── 장기의 canonical identity ────────────────
  ///
  /// R7-P1R 보고서는 `CONTRACT = toId × wdId`라고 적었다. **틀렸다.**
  ///
  /// `wdId`는 서버의 `generateWdId()`로만 생기고, 그 호출은 전부 슬롯
  /// 생성·수정 경로에 있다(`callableCreateFlexSlots`,
  /// `callableUpdateSlotWorkDetails`). `callableCreateTO`도
  /// `callableUpdateTO`도 wdId를 만들지 않는다 — 코드베이스가 이미
  /// 그렇게 적어 두었다(POSTING-V2-03J.3).
  ///
  /// 즉 DEV의 장기 공고 3건에 wdId가 없는 것은 legacy가 아니라
  /// **현재 writer의 정상 산출물**이다. 지원서도 마찬가지다.
  ///
  /// 그래서 장기의 canonical target은
  ///
  ///     toId × (workType_startTime_endTime)
  ///
  /// 이고, 이것은 `WorkDetailData.canonicalId`(= wdId ?? id)가 이미
  /// 선언한 규칙 그대로다. reader fallback을 새로 늘린 것이 아니라
  /// writer가 실제로 만드는 것을 따른다.
  ///
  /// 장기에 stable wdId를 **도입하지 않았다**. 도입하면 새 TO의
  /// workDetails에는 wdId가 생기지만 그 이전에 만들어진 지원서에는
  /// 없어서, 같은 업무가 두 키로 갈라져 그룹이 둘로 보인다. 식별자
  /// 보강은 약속(임금·시간·업무) mutation과 분리해야 하고, 그 판단은
  /// 이 phase의 범위가 아니다.
  final bool isLongTerm;

  /// [R7-P1R §14] 장기 초대가 만들어야 하는 약속의 범위.
  ///
  /// 장기 초대는 하루가 아니라 **기간**에 대한 제안이다. 이 둘이 없으면
  /// 서버는 하루짜리 지원서를 만든다 — 그래서 장기 CTA를 막아 두었다.
  /// 클라이언트가 TO를 따로 읽어 조립하지 않는다. 이 row를 만든 reader가
  /// 이미 TO를 읽었으므로 그쪽이 canonical source다.
  ///
  /// 단기에서는 null / 빈 목록이다 — 그 개념이 없다.
  final DateTime? workEndDate;
  final List<String> workDays;

  const DayStaffingRow({
    required this.toId,
    required this.toTitle,
    required this.slotId,
    required this.wdId,
    required this.workType,
    required this.startTime,
    required this.endTime,
    required this.requiredCount,
    required this.confirmedCount,
    required this.pendingCount,
    this.isClosed = false,
    bool? inviteEnded,
    this.inviteOpen = false,
    this.isLongTerm = false,
    this.workEndDate,
    this.workDays = const [],
  }) : inviteEnded = inviteEnded ?? isClosed;

  /// canonical shortage — 서버 staffing readiness와 같은 식.
  /// 초과 확정이 다른 모집 단위의 부족을 상쇄하지 않도록 음수는 0으로 막는다.
  ///
  /// 종료된 모집 단위는 부족이 아니다 — 채울 대상이 아니기 때문이다.
  int get shortage => isClosed
      ? 0
      : (requiredCount - confirmedCount > 0
          ? requiredCount - confirmedCount
          : 0);

  static DayStaffingRow? tryFromMap(Object? raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final toId = m['toId'] as String?;
    final slotId = m['slotId'] as String?;
    final wdId = m['wdId'] as String?;
    final isLongTerm = m['isLongTerm'] == true;
    if (toId == null || toId.isEmpty) return null;
    // [R7-P1-PRODUCT] slotId 비어 있음을 버리는 조건이었다.
    //   단기에서는 슬롯 없는 row가 곧 깨진 데이터지만, 장기에는 슬롯이
    //   **애초에 없다**. 그래서 서버가 장기 row를 보내기 시작하면 여기서
    //   전부 버려져, 고친 집계가 화면에 닿지 못한다.
    if (!isLongTerm && (slotId == null || slotId.isEmpty)) return null;
    // [R7-P1R] wdId 비어 있음을 버리는 조건이었다.
    //
    //   장기 공고의 TO.workDetails에는 wdId가 없는 레코드가 있다(DEV 실측:
    //   3건 전부). 서버가 장기 row를 보내기 시작한 뒤에도 여기서 전부
    //   버려져, 고친 집계가 화면에 닿지 못했다 — 1차 검증은 스크립트가
    //   서버 응답을 직접 읽어 통과한 것이라 이 층을 지나지 않았다.
    //
    //   단기는 그대로 거부한다. FLEX 슬롯의 workDetails에는 wdId가 항상
    //   있고(없으면 서버가 WORKDETAIL_CONTRACT_BROKEN으로 던진다),
    //   그 자리의 빈 wdId는 곧 깨진 데이터다.
    //
    //   장기는 코드베이스가 이미 쓰는 fallback 식별자로 대체한다 —
    //   `workType_startTime_endTime`. WorkDetailData.id·_GroupData.groupKey·
    //   loadTOWorkDetails의 workStats 키가 모두 같은 형식을 쓴다.
    //   새 identity를 만드는 것이 아니라 있는 것을 따른다.
    if (!isLongTerm && (wdId == null || wdId.isEmpty)) return null;
    final workType = (m['workType'] as String?) ?? '';
    final startTime = (m['startTime'] as String?) ?? '';
    final endTime = (m['endTime'] as String?) ?? '';
    // wdId가 없으면 코드베이스 공통 fallback 식별자를 쓴다.
    final effectiveWdId = (wdId != null && wdId.isNotEmpty)
        ? wdId
        : '${workType}_${startTime}_$endTime';
    int n(String k) => (m[k] as num?)?.toInt() ?? 0;
    return DayStaffingRow(
      toId: toId,
      toTitle: (m['toTitle'] as String?) ?? '',
      slotId: slotId ?? '',
      wdId: effectiveWdId,
      workType: workType,
      startTime: startTime,
      endTime: endTime,
      requiredCount: n('requiredCount'),
      confirmedCount: n('confirmedCount'),
      pendingCount: n('pendingCount'),
      isClosed: m['isClosed'] == true,
      inviteEnded: m.containsKey('inviteEnded')
          ? m['inviteEnded'] == true
          : null,
      inviteOpen: m['inviteOpen'] == true,
      isLongTerm: isLongTerm,
      workEndDate: (m['workEndDateMs'] as num?) == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (m['workEndDateMs'] as num).toInt()),
      workDays: ((m['workDays'] as List?) ?? const [])
          .whereType<String>()
          .toList(),
    );
  }
}
