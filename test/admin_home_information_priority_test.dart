
import 'package:flutter_test/flutter_test.dart';
import 'support/app_source.dart';

// ═══════════════════════════════════════════════════════════════
// AH-V2-05B HOME-INFORMATION-PRIORITY
//
//   TODAY → TASK → NEXT
//
// 오늘 상황을 본 다음 바로 지금 처리할 일이 오고,
// 다음 운영 준비가 마지막이다.
//
// 순서만 바꾼다. 데이터·permission·destination·쿼리는 그대로다.
// ═══════════════════════════════════════════════════════════════

const _homePath = 'lib/screens/business_admin/business_admin_home_screen.dart';
// [R7-P1-4 H4] 홈의 원시 외부 읽기는 `admin_home_reads.dart` 경계로 옮겼다.
//   배선 계약은 "홈의 읽기 경로" 전체에 대한 것이므로 화면 + 경계를 함께 읽는다.
//   판정 기준은 낮추지 않았다 — strict variant·같은 로더 재사용을 여전히 요구한다.
const _readsPath = 'lib/screens/business_admin/admin_home_reads.dart';

String _src(String p) => readAppSource(p);
String _codeOf(String b) =>
    b.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _bodyOf(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNot(-1), reason: '$signature 를 찾지 못함');
  var paren = 0;
  var afterParams = start;
  for (var i = source.indexOf('(', start); i < source.length; i++) {
    if (source[i] == '(') paren++;
    if (source[i] == ')') {
      paren--;
      if (paren == 0) {
        afterParams = i;
        break;
      }
    }
  }
  final open = source.indexOf('{', afterParams);
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    if (source[i] == '{') depth++;
    if (source[i] == '}') {
      depth--;
      if (depth == 0) return source.substring(start, i + 1);
    }
  }
  fail('$signature 본문의 끝을 찾지 못함');
}

/// §5 확정 순서
// [F1 · DU 문구 감사 2026-11-11] 행 제목 `스케줄 변경 요청` → `일정 변경 요청`(행·권한·목적지·순서 불변). 이 파일의 라벨 5곳을 같은 뜻으로 갱신.
const _canonicalRowOrder = [
  '퇴사 요청',
  '지원 검토',
  '일정 변경 요청',
  '계약 미발송',
  '마감 필요',
  '중간정산 요청',
  '급여 변경 요청',
  '이체 대기',
  '계약 확인 필요',
];

/// 각 행이 걸린 permission (§12 부분 권한 검증용)
const _rowPermission = {
  '퇴사 요청': 'canManageWorkers',
  '지원 검토': 'canManageTo',
  '일정 변경 요청': 'canManageWorkers',
  '계약 미발송': 'canManageContract',
  '마감 필요': 'canManageWage',
  '중간정산 요청': 'canManageWage',
  '급여 변경 요청': 'canManageWage',
  '이체 대기': 'canManageWage',
  '계약 확인 필요': 'canManageContract',
};

/// [④b §E② 12-05] lib 블록 주석 제목 = 화면 라벨('일정 변경 요청') — 별칭 없이 그대로 대조한다.

/// [F1 · R6 J20] 행 가드가 `_verified(up, (p) => p.canManageX)` 에서 `_verified(up, Perm.manageX)` 로 바뀌었다(같은 권한 판정 입구).
const _permGuard = {
  'canManageWorkers': 'Perm.manageWorkers',
  'canManageTo': 'Perm.manageTo',
  'canManageContract': 'Perm.manageContract',
  'canManageWage': 'Perm.manageWage',
};

void main() {
  late String raw;
  late String home;
  late String rows;

  setUpAll(() {
    raw = _src(_homePath) + _codeOf(_src(_readsPath));
    home = _codeOf(raw);
    rows = _bodyOf(home, '_makeActionRows(BuildContext context');
  });

  /// 소스에서 라벨 등장 순서를 뽑는다 (= 배열 추가 순서 = 렌더 순서)
  List<String> renderedRowOrder() {
    final hits = <MapEntry<int, String>>[];
    for (final label in _canonicalRowOrder) {
      final at = rows.indexOf("label: '$label'");
      expect(at, isNot(-1), reason: '$label 행이 사라졌다');
      hits.add(MapEntry(at, label));
    }
    hits.sort((a, b) => a.key.compareTo(b.key));
    return hits.map((e) => e.value).toList();
  }

  // ───────────────────────────────────────────────────────────
  // PRIORITY-01 섹션 순서
  // ───────────────────────────────────────────────────────────
  group('PRIORITY-01 TODAY → TASK → NEXT', () {
    test('오늘 운영 < 처리할 일 < 다가오는 인력 부족', () {
      // [HOME-V2-08D.2] 섹션 조립이 _buildSections로 옮겨졌다 — 순서는 그대로.
      final b = _bodyOf(home, 'Widget build(') +
          _bodyOf(home, 'List<Widget> _buildSections(');
      final today = b.indexOf('_buildTodayOps(');
      final task = b.indexOf('_buildActionDashboard(');
      final next = b.indexOf('_buildFutureStaffing(');
      expect(today, isNot(-1));
      expect(today, lessThan(task), reason: '오늘 운영이 처리할 일보다 먼저');
      expect(task, lessThan(next), reason: '처리할 일이 향후 인력보다 먼저');
    });

    test('§2 선행 상태 섹션은 상단 유지', () {
      // [HOME-V2-08D.2] 섹션 조립이 _buildSections로 옮겨졌다 — 순서는 그대로.
      final b = _bodyOf(home, 'Widget build(') +
          _bodyOf(home, 'List<Widget> _buildSections(');
      var prev = -1;
      for (final m in [
        '_buildHeader(',
        '_buildStateBanner(',
        '_buildAdaptiveHero(',
        '_buildTodayOps(',
      ]) {
        final at = b.indexOf(m);
        expect(at, greaterThan(prev), reason: m);
        prev = at;
      }
    });

    test('섹션 집합이 그대로 (추가·제거 없음)', () {
      final titles = RegExp(r"_sectionHeader\(context, s, '([^']+)'")
          .allMatches(home)
          .map((m) => m.group(1))
          .toSet();
      // [F1 · 판정304b §4] 섹션 집합이 판정으로 네 개가 됐다(오늘의 근무 · 처리할 일 · 공고 현황 · 다가오는 근무 — 순서는 u304b B-01).
      expect(titles, {'오늘의 근무', '공고 현황', '다가오는 근무', '처리할 일'});
    });

    test('§3 처리할 일이 0건이어도 위치가 고정이다', () {
      // 섹션 배치는 build()의 정적 목록이며 count에 따른 분기가 없다
      // [HOME-V2-08D.2] 섹션 조립이 _buildSections로 옮겨졌다 — 순서는 그대로.
      final b = _bodyOf(home, 'Widget build(') +
          _bodyOf(home, 'List<Widget> _buildSections(');
      // [HOME-V2-08D.2] 이제 각 섹션에 렌더 조건이 붙는다. 다만 그것은
      //   **보이는가**이지 **어디에 오는가**가 아니다 — 목록은 여전히 정적
      //   순서이고, count·연체 같은 우선순위 값이 배치에 끼어들지 않는다.
      final seg = b.substring(
          b.indexOf('_buildTodayOps('), b.indexOf('_buildFutureStaffing('));
      for (final forbidden in ['count', 'overdue', 'sort', 'priority']) {
        expect(seg.contains(forbidden), isFalse, reason: forbidden);
      }
      expect(seg.contains('_showTaskSection(hero, hasRows, hasHealthNotice)'), isTrue,
          reason: '조건은 존재 여부 하나뿐이다');
      // 빈 상태 문구는 대시보드 내부에서 처리된다
      expect(home.contains('처리할 업무가 없어요'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });

  // ───────────────────────────────────────────────────────────
  // PRIORITY-02 행 순서
  // ───────────────────────────────────────────────────────────
  group('PRIORITY-02 전권 관리자 행 순서', () {
    test('§5 확정 순서와 일치한다', () {
      expect(renderedRowOrder(), _canonicalRowOrder);
    });

    test('주석 번호도 새 순서를 따른다', () {
      final nums = RegExp(r'^    // (\d)\. (.+?) —', multiLine: true)
          .allMatches(raw)
          .where((m) => rows.contains("label: '${m.group(2)!}'")) // [④b] 주석 제목 = 현재 라벨
          .toList();
      expect(nums.length, 9);
      for (var i = 0; i < nums.length; i++) {
        expect(nums[i].group(1), '${i + 1}');
        expect(nums[i].group(2)!, _canonicalRowOrder[i]);
      }
    });

    test('9종이 모두 살아 있다', () {
      expect(renderedRowOrder().toSet(), _canonicalRowOrder.toSet());
      // [F1 · 판정304b §4.1] 오늘·7일 운영 행동 3종 + 예약 공개 확인 1종이 오늘 카드·공고 현황에서 처리할 일로 옮겨 왔다
      //   (수량·실행 행동은 처리할 일 한 곳). 기존 9종은 그대로이고 그 밖의 행은 이 4종뿐이다.
      const moved = ['진행 중 배정 공백', '근태 확인', '시작 전 충원 확인', '예약 공개 확인'];
      for (final l in moved) {
        expect(rows.contains("label: '$l'"), isTrue, reason: l);
      }
      expect("label: '".allMatches(rows).length, 9 + moved.length);
    });

    test('deadline 있는 일이 예고성 정보보다 앞선다', () {
      final o = renderedRowOrder();
      // 퇴사 요청(D+3 자동승인) < 계약 확인 필요(예고)
      expect(o.indexOf('퇴사 요청'), lessThan(o.indexOf('계약 확인 필요')));
      // 근무일 지나면 의미 없어지는 요청들이 사후 처리보다 앞
      expect(o.indexOf('지원 검토'), lessThan(o.indexOf('마감 필요')));
      expect(o.indexOf('일정 변경 요청'), lessThan(o.indexOf('마감 필요')));
      // 근무 전 계약 발송이 근무 후 정산보다 앞
      expect(o.indexOf('계약 미발송'), lessThan(o.indexOf('중간정산 요청')));
    });

    test('§6-8 이체 대기를 최상단으로 올리지 않았다', () {
      final o = renderedRowOrder();
      expect(o.indexOf('이체 대기'), greaterThan(o.indexOf('퇴사 요청')));
      expect(o.indexOf('이체 대기'), greaterThan(o.indexOf('마감 필요')));
      expect(o.first, '퇴사 요청');
    });
  });

  // ───────────────────────────────────────────────────────────
  // PRIORITY-03 부분 권한
  // ───────────────────────────────────────────────────────────
  group('PRIORITY-03 부분 권한에서도 상대 순서 유지', () {
    /// 주어진 permission 집합에서 보이는 행만 추린다
    List<String> visibleUnder(Set<String> perms) => renderedRowOrder()
        .where((r) => perms.contains(_rowPermission[r]))
        .toList();

    test('canManageWorkers만', () {
      expect(visibleUnder({'canManageWorkers'}), ['퇴사 요청', '일정 변경 요청']);
    });

    test('canManageWage만', () {
      expect(visibleUnder({'canManageWage'}),
          ['마감 필요', '중간정산 요청', '급여 변경 요청', '이체 대기']);
    });

    test('canManageContract만', () {
      expect(visibleUnder({'canManageContract'}), ['계약 미발송', '계약 확인 필요']);
    });

    test('canManageTo만', () {
      expect(visibleUnder({'canManageTo'}), ['지원 검토']);
    });

    test('혼합 — workers + contract', () {
      expect(visibleUnder({'canManageWorkers', 'canManageContract'}),
          ['퇴사 요청', '일정 변경 요청', '계약 미발송', '계약 확인 필요']);
    });

    test('부분 권한이 다른 행의 상대 순서를 바꾸지 않는다', () {
      final full = renderedRowOrder();
      for (final perms in [
        {'canManageWage'},
        {'canManageWorkers', 'canManageTo'},
        {'canManageTo', 'canManageWage', 'canManageContract'},
      ]) {
        final vis = visibleUnder(perms);
        final expected = full.where(vis.contains).toList();
        expect(vis, expected, reason: perms.toString());
      }
    });

    test('각 행의 permission 게이트가 그대로다', () {
      // 각 블록은 '// N. <라벨> — <permission>' 주석으로 시작한다.
      // 재배열 과정에서 라벨과 가드가 어긋나지 않았는지 확인한다.
      final raw = _src(_homePath) + _codeOf(_src(_readsPath));
      final blocks = RegExp(r'^    // \d\. (.+?) — (canManage\w+)$', multiLine: true)
          .allMatches(raw);
      final mapped = {
        for (final m in blocks) m.group(1)!: m.group(2)!, // [④b] 주석 제목 = 현재 라벨
      };
      expect(mapped, _rowPermission);

      // 주석뿐 아니라 실제 가드도 라벨보다 앞에 있어야 한다
      _rowPermission.forEach((label, perm) {
        final at = rows.indexOf("label: '$label'");
        expect(at, isNot(-1), reason: '$label 행이 사라졌다');
        // [F1 · R6 J20] 가드 꼴 `_verified(up, Perm.manageX)`. 바로 앞 가드가 이 권한이어야 한다(다른 권한 가드 사이에 끼지 않게).
        final guardAt = rows.lastIndexOf('_verified(up, ${_permGuard[perm]})', at);
        expect(guardAt, isNot(-1), reason: '$label → $perm 가드 없음');
        final anyGuardAt = rows.lastIndexOf(RegExp(r'if \(_verified\(up, Perm\.\w+\)'), at);
        expect(rows.substring(anyGuardAt).startsWith('if (_verified(up, ${_permGuard[perm]})'), isTrue,
            reason: '$label 바로 앞 행 가드가 $perm 이 아니다');
      });
    });
  });

  // ───────────────────────────────────────────────────────────
  // §11 동적 정렬 금지
  // ───────────────────────────────────────────────────────────
  group('§11 DYNAMIC_SORTING_ADDED = NO', () {
    test('행 목록을 count/badge로 재정렬하지 않는다', () {
      expect(rows.contains('.sort('), isFalse);
      expect(rows.contains('compareTo'), isFalse);
      final dash = _bodyOf(home, 'Widget _buildActionDashboard(');
      expect(dash.contains('.sort('), isFalse);
      expect(dash.contains('compareTo'), isFalse);
    });

    test('ZERO_COUNT_ACTION_VISIBILITY 기존 정책 유지', () {
      // valid 0 → 숨김. 이건 숨김이지 재정렬이 아니다.
      expect(rows.contains('if (!available || count == 0) return;'), isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────
  // §7 / §22 / §23 내용 불변
  // ───────────────────────────────────────────────────────────
  group('행 내용·destination·source 불변', () {
    test('§22 destination이 그대로다', () {
      expect(rows.contains('SupportReviewQueueScreen.route('), isTrue);
      expect(rows.contains('UnclosedActionQueueScreen.route()'), isTrue);
      expect('_toPayrollTabDrilldown('.allMatches(rows).length, 3);
    });

    test('§9 지원 검토 initialFilter 계약 유지', () {
      expect(rows.contains('initialFilter: (approval?.overdueCount ?? 0) > 0'),
          isTrue);
      expect(rows.contains('? SupportReviewFilter.overdue'), isTrue);
      expect(rows.contains(': SupportReviewFilter.all,'), isTrue);
    });

    test('§23 canonical count source가 그대로다', () {
      for (final sec in [
        'cs?.actions.resignRequest',
        'cs?.actions.approval',
        'cs?.actions.unclosed',
        'cs?.actions.wageChangeRequest',
        'cs?.actions.settlementRequest',
        'cs?.actions.scheduleChangeRequest',
        'cs?.actions.unsentContract',
        'cs?.actions.unpaidWage',
      ]) {
        expect(rows.contains(sec), isTrue, reason: sec);
      }
      expect(rows.contains('upcoming.expiringContract'), isTrue);
    });

    test('§8 퇴사 urgency badge 유지', () {
      // [F1 · CP04 §4] 임박 배지 문구 `내일 자동 승인 N건` → `빠른 검토 필요 N건`(warning) — 자동승인 제외가 완결되지 않은
      //   집계라 확약 문구를 쓰지 않는다. urgency 배지가 서버 soonCount 에서 와서 퇴사 행에 붙는다는 뜻은 그대로.
      final resign = rows.substring(rows.indexOf("label: '퇴사 요청'"), rows.indexOf('final overdueWageSlot'));
      expect(rows.contains('final soon = resign?.soonCount ?? 0;'), isTrue);
      expect(resign.contains(r"if (soon > 0) _TaskSub('빠른 검토 필요 $soon건', tone: _SubTone.warning)"), isTrue);
      expect(rows.contains('자동 승인'), isFalse, reason: '확약 문구 0');
    });

    test('§23 badge source 불변', () {
      expect(rows.contains("'긴급 \${approval!.overdueCount}건'"), isTrue);
      // [ADMIN-HOME.31] 표기만 '가장 오래된 날 YYYY.MM.DD' — 원천(unclosed.oldestDate)은 그대로.
      expect(rows.contains(r"'가장 오래된 날 ${_dotDate(unclosed!.oldestDate!)}'"), isTrue);
    });

    test('§10 이체 대기 의미를 확대하지 않았다', () {
      expect(rows.contains("label: '이체 대기'"), isTrue);
      expect(rows.contains('임금체불'), isFalse);
      // '연체 N건' 배지는 이번 Phase 이전부터 있던 것이고 서버
      // unpaidWage.overdueCount에서 온다. 라벨과 count 의미는 그대로다.
      // [F1 · CP04] 보조줄이 문자열에서 _TaskSub(글 · tone)로 바뀌었다 — 글·원천(overdueCount)은 그대로.
      expect(rows.contains("wageParts.add(_TaskSub('연체 \${wage!.overdueCount}건', tone: _SubTone.urgent))"), isTrue);
      expect(
        rows.contains('final wageTotal = (wage?.count ?? 0) + (wage?.missingDueDateCount ?? 0);'),
        isTrue,
        reason: 'count 산식 불변',
      );
    });

    test('에러 처리 경로 유지', () {
      expect(rows.contains('_showCanonicalError(context)'), isTrue);
      expect(rows.contains('_ensureCanonicalSummary(context)'), isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────
  // §13~15 성능·회귀
  // ───────────────────────────────────────────────────────────
  group('성능·이전 Phase 회귀', () {
    test('§14 loader 병렬 구조를 건드리지 않았다', () {
      final r = _bodyOf(home, 'Future<void> _refresh(');
      expect(r.contains('await Future.wait(['), isTrue);
      for (final l in [
        '_loadCanonicalSummary()',
        '_loadStaffingReadiness()',
        '_loadTodayAttendance()',
        '_reloadReadiness()',
      ]) {
        expect(r.contains(l), isTrue, reason: l);
      }
    });

    test('§13 loader 정의가 늘지 않았다', () {
      final loaders = RegExp(r'Future<void> (_load[A-Za-z]*)\(')
          .allMatches(raw)
          .map((m) => m.group(1))
          .toSet();
      expect(loaders, {
        '_loadApprovedBusinessStatus',
        '_loadCanonicalSummary',
        '_loadPostingReadiness',
        '_loadStaffingReadiness',
        '_loadTodayAttendance',
      });
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('§15 AH-V2-05A dead loader가 되살아나지 않았다', () {
      for (final sym in [
        '_loadSummaryCounts',
        '_summaryActiveTO',
        '_summaryLoading',
        '_summaryRequestGeneration',
        'getTOsByBusiness',
        'callableGetTOsByBiz',
      ]) {
        expect(home.contains(sym), isFalse, reason: sym);
      }
    });

    // [AH-V2-05C 갱신] Home의 elevation은 05C에서 전부 제거됐다.
    test('visual 미변경 — Home은 flat surface', () {
      expect('BoxShadow'.allMatches(home).length, 0);
    });

    test('AH-V2-01 ERROR != ZERO 유지', () {
      expect(home.contains('businessesByIds: svc.getBusinessesByIdsOrThrow'), isTrue);
      final att = _bodyOf(home, 'Future<void> _loadTodayAttendance(');
      expect(att.contains('_todayCheckedIn      = null'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('AH-V2-03 staffing 상태 유지', () {
      expect(home.contains('hasUsableData'), isTrue);
      // [HOME-V2-08D.2] '대상 없음'은 이제 gate가 섹션을 숨기고 Hero가 말한다.

      // [HOME-V2-08D.2] '대상 없음'은 이제 gate가 섹션을 숨기고 Hero가 말한다.

      // [F1 · 판정304b] 향후 인력 실패 문구가 다가오는 근무 칸의 실패 행으로 옮겨졌다(뜻 같음 · 0 으로 합성하지 않음).
      final f = _bodyOf(home, 'Widget _buildFutureStaffing(');
      expect(f.indexOf('!sr.hasUsableData'), lessThan(f.indexOf('다가오는 근무를 불러오지 못했어요')));
    });

    test('AH-V2-04 근태·scope 유지', () {
      expect(home.contains(r"'근태 확인 $needsAttention건'"), isTrue);
      expect(home.contains('AttendanceReviewHelper.requiresReviewNow('), isTrue);
      expect(home.contains('_reads.workDetailTimes(allConfirmed)'), isTrue);
      expect(home.contains('workDetailTimes: WorkDetailTimeService.load'), isTrue);
      expect(home.contains('_isMultiBusinessScope'), isTrue);
      expect(home.contains('targetLocationLabel()'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    // [AH-V2-06 갱신] 05B는 분모를 건드리지 않았고, 06에서 추가됐다.
    test('§17 check-in 지표는 AH-V2-06 계약을 따른다', () {
      // [HOME-V2-08D.3] 표현만 compact해졌다 — 분자/분모와 before-start 처리는 같다.
      final m = _bodyOf(home, 'Widget? _buildTodayAttendanceLine(');
      expect(m.contains('출근'), isTrue);
      expect(m.contains(r"'출근 ${_todayCheckedIn!}/$dueNow'"), isTrue);
      expect(m.contains('dueNow == 0'), isTrue);
      expect(m.contains("'출근 예정 전'"), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });
}
