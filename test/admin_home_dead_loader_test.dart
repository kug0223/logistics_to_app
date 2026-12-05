import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';
import 'support/api_source.dart';

// ═══════════════════════════════════════════════════════════════
// AH-V2-05A HOME-DEAD-LOADER-REMOVAL
//
// Home은 진입·새로고침마다 사업장 수만큼 callableGetTOsByBiz를 호출하고
// 결과를 전량 버리고 있었다. 화면·navigation·정책 어디에도 consumer가 없었다.
//
// 순수 제거다. 대체 쿼리를 넣지 않고, 보이는 것은 하나도 바뀌지 않는다.
// ═══════════════════════════════════════════════════════════════

const _homePath = 'lib/screens/business_admin/business_admin_home_screen.dart';
// [R7-P1-4 H4] 홈의 원시 외부 읽기는 `admin_home_reads.dart` 경계로 옮겼다.
//   배선 계약은 "홈의 읽기 경로" 전체에 대한 것이므로 화면 + 경계를 함께 읽는다.
//   판정 기준은 낮추지 않았다 — strict variant·같은 로더 재사용을 여전히 요구한다.
const _readsPath = 'lib/screens/business_admin/admin_home_reads.dart';

String _src(String p) => readRepoSource(p);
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

void main() {
  late String raw;
  late String home;

  setUpAll(() {
    raw = _src(_homePath) + _codeOf(_src(_readsPath));
    home = _codeOf(raw);
  });

  // ───────────────────────────────────────────────────────────
  // PERF-01 / 02 죽은 심볼 제거
  // ───────────────────────────────────────────────────────────
  group('PERF-01/02 dead symbols', () {
    test('PERF-01 _loadSummaryCounts가 없다', () {
      expect(home.contains('_loadSummaryCounts'), isFalse);
    });

    test('PERF-02 죽은 상태 필드가 없다', () {
      for (final sym in [
        '_summaryActiveTO',
        '_summaryLoading',
        '_summaryRequestGeneration',
      ]) {
        expect(home.contains(sym), isFalse, reason: sym);
      }
    });

    // [POSTING-V2-02B.2] 05A는 '죽은 activeTO 카운트만 갱신하던 revision listener'를
    // 제거했다. 02B.2가 Home을 다시 consumer로 만들었지만 목적이 다르다 —
    // 이번엔 화면에 표시 중인 운영 수치(인력 부족·처리할 일)를 회수하기 위한 것이고,
    // 죽은 심볼과 죽은 로더는 여전히 돌아오지 않아야 한다.
    test('05A가 제거한 죽은 revision 심볼은 돌아오지 않았다', () {
      for (final sym in [
        '_lastSeenPostingRevision',
        '_onPostingRevisionChanged',
        'callableGetTOsByBiz',
        '_summaryActiveTO',
      ]) {
        expect(home.contains(sym), isFalse, reason: sym);
      }
    });

    test('새 revision listener는 mutation 수신 전용이다', () {
      // 02B.2: origin != home 인 성공 mutation만 받아 기존 _autoRefresh를 돌린다
      expect(home.contains('void _onAdminMutation()'), isTrue);
      expect(
        home.contains(
            'WorkforceController.dataRevision.addListener(_onAdminMutation);'),
        isTrue,
      );
      expect(
        home.contains(
            'WorkforceController.dataRevision.removeListener(_onAdminMutation);'),
        isTrue,
      );
      // 죽은 카운트를 위한 로드를 다시 만들지 않았다
      expect(home.contains('getTOsByBusiness'), isFalse);
    });

    test('import는 revision 수신 목적으로만 복귀했다', () {
      expect(raw.contains("import '../../controllers/workforce_controller.dart';"),
          isTrue);
      // 그 외 controller API는 Home에서 쓰지 않는다
      expect(home.contains('WorkforceController('), isFalse,
          reason: 'Home이 controller 인스턴스를 갖게 되면 05A 이전으로 되돌아간다');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('ignore: unused_field 우회가 남아 있지 않다', () {
      expect(raw.contains('// ignore: unused_field'), isFalse,
          reason: '죽은 필드를 숨기던 pragma가 제거돼야 한다');
    });
  });

  // ───────────────────────────────────────────────────────────
  // PERF-03 Home callable inventory
  // ───────────────────────────────────────────────────────────
  group('PERF-03 Home callable 인벤토리', () {
    test('Home에서 TO 목록 조회가 0건', () {
      // 프로젝트 전체가 아니라 Home 화면에서만 0건을 요구한다.
      expect(home.contains('getTOsByBusiness'), isFalse);
      expect(home.contains('callableGetTOsByBiz'), isFalse);
    });

    test('Home이 직접 호출하는 callable이 없다 (서비스 경유만)', () {
      expect(home.contains('httpsCallable'), isFalse);
    });

    test('남은 고정 callable 2종은 서비스로 유지된다', () {
      expect(home.contains('AdminHomeSummaryService()'), isTrue);
      expect(home.contains('StaffingReadinessService.fetchReadiness('), isTrue);
    });

    test('§16 대체 쿼리를 추가하지 않았다', () {
      // TO를 다시 세는 어떤 경로도 생기지 않아야 한다
      expect(home.contains('activeTO'), isFalse);
      expect(home.contains("status == 'ACTIVE'"), isFalse);
      expect(home.contains('TOStatus.openStates'), isFalse);
    });
  });

  // ───────────────────────────────────────────────────────────
  // PERF-04 로더·refresh 계약
  // ───────────────────────────────────────────────────────────
  group('PERF-04 남은 로더', () {
    test('로더 정의 집합이 정확히 5종', () {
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

    test('refresh가 실제 loader만 호출한다', () {
      final r = _bodyOf(home, 'Future<void> _refresh(');
      for (final l in [
        '_loadCanonicalSummary()',
        '_loadStaffingReadiness()',
        '_loadTodayAttendance()',
        '_reloadReadiness()',
      ]) {
        expect(r.contains(l), isTrue, reason: l);
      }
      expect(r.contains('_loadSummaryCounts'), isFalse);
      expect(r.contains('_isRefreshing'), isTrue);
      expect(r.contains('await Future.wait(['), isTrue);
    });

    test('AH-V2-03 readiness refresh 계약 유지', () {
      final rr = _bodyOf(home, 'Future<void> _reloadReadiness(');
      expect(rr.indexOf('_loadApprovedBusinessStatus()'),
          lessThan(rr.indexOf('_loadPostingReadiness()')));
    });

    test('사업장 전환 시 재조회 목록에서도 빠졌다', () {
      final s = _bodyOf(home, 'void _onBusinessSwitchCheck(');
      expect(s.contains('_loadSummaryCounts'), isFalse);
      for (final l in [
        '_loadApprovedBusinessStatus()',
        '_loadStaffingReadiness()',
        '_loadTodayAttendance()',
        '_loadPostingReadiness()',
        '_loadCanonicalSummary()',
      ]) {
        expect(s.contains(l), isTrue, reason: l);
      }
    });

    test('FCM·앱 복귀 신선도 경로는 유지된다', () {
      expect(home.contains('addAdminRefreshListener(_onFcmRefresh)'), isTrue);
      expect(home.contains('if (state == AppLifecycleState.resumed) _autoRefresh();'),
          isTrue);
      expect(home.contains('onRefresh: _refresh'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });

  // ───────────────────────────────────────────────────────────
  // §4 _getBusinesses 보존
  // ───────────────────────────────────────────────────────────
  group('§4 _getBusinesses 의미 불변', () {
    test('strict fetch semantics 유지', () {
      final g = _bodyOf(home, 'Future<List<BusinessModel>> _getBusinesses(');
      expect(g.contains('if (_businesses.isNotEmpty) return _businesses;'), isTrue);
      expect(g.contains('_reads.businessesByIds('), isTrue);
      // [R6 J24] '서브관리자 = 선택 사업장 하나 · 사장 = 관리 목록'이 공용 AdminPermissions.focusScopeIds 로 — 같은 두 값.
      expect(g.contains('AdminPermissions.fromUserProvider(up).focusScopeIds'), isTrue);
      final ap = File('lib/permissions/admin_permissions.dart').readAsStringSync();
      expect(ap.contains('AdminRole.subAdmin => [if (facts.selectedId != null) facts.selectedId!],'), isTrue);
      expect(ap.contains('AdminRole.owner => facts.ownedIds,'), isTrue);
      expect(ap.contains('final selected = up.effectiveBusinessId;'), isTrue);
      expect(ap.contains('ownedIds: List.unmodifiable(u.managedBusinessIds)'), isTrue);
    });

    test('AH-V2-01 ERROR != ZERO 유지', () {
      expect(home.contains('businessesByIds: svc.getBusinessesByIdsOrThrow'), isTrue);
      final att = _bodyOf(home, 'Future<void> _loadTodayAttendance(');
      expect(att.contains('_todayCheckedIn      = null'), isTrue);
      final st = _bodyOf(home, 'Future<void> _loadStaffingReadiness(');
      expect(st.contains('_staffingReadiness = null'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });

  // ───────────────────────────────────────────────────────────
  // PERF-05 / §12~15 표시 불변
  // ───────────────────────────────────────────────────────────
  group('PERF-05 화면 계약 불변', () {
    test('§13 Home section 집합·순서 그대로', () {
      final titles = RegExp(r"_sectionHeader\(context, s, '([^']+)'")
          .allMatches(home)
          .map((m) => m.group(1))
          .toSet();
      // [impl_26 · UX Master §150 「앱 전체 문구 정본과 두 홈 표현」(2026-11-11) · 대표 홈 정본 보충 표 · DU 0fa6948] 섹션 제목 = 「오늘의 근무 / 처리할 일 / 다가오는 근무 + 앞으로 7일」.
      //   집합 크기 3 · 순서 단언은 그대로 — 이름만 정본으로 바뀌었다.
      expect(titles, {'오늘의 근무', '다가오는 근무', '처리할 일'});

      // [HOME-V2-08D.2] 섹션 조립이 _buildSections로 옮겨졌다 — 순서는 그대로.
      final b = _bodyOf(home, 'Widget build(') +
          _bodyOf(home, 'List<Widget> _buildSections(');
      var prev = -1;
      for (final m in [
        '_buildHeader(', '_buildStateBanner(', '_buildAdaptiveHero(',
        // [AH-V2-05B] TODAY → TASK → NEXT
        '_buildTodayOps(', '_buildActionDashboard(', '_buildFutureStaffing(',
      ]) {
        final at = b.indexOf(m);
        expect(at, greaterThan(prev), reason: m);
        prev = at;
      }
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    // [AH-V2-05B 갱신] 05A는 순서를 건드리지 않았고, 05B에서 운영
    // urgency 기준으로 재정렬됐다. 9종 집합은 그대로다.
    test('§14 처리할 일 9종이 우선순위 순서를 따른다', () {
      final rows = _bodyOf(home, '_makeActionRows(BuildContext context');
      const order = [
        // [impl_26 · UX Master §150 「앱 전체 문구 정본과 두 홈 표현」(2026-11-11) · 대표 홈 정본 보충 표 · DU 0fa6948] 할 일 제목 `스케줄 변경 요청` → `일정 변경 요청`(9종 · 순서 그대로).
        '퇴사 요청', '지원 검토', '일정 변경 요청', '계약 미발송', '마감 필요',
        '중간정산 요청', '급여 변경 요청', '이체 대기', '계약 확인 필요',
      ];
      var prev = -1;
      for (final label in order) {
        final at = rows.indexOf("label: '$label'");
        expect(at, greaterThan(prev), reason: label);
        prev = at;
      }
    });

    // [AH-V2-05C 갱신] Home의 elevation은 05C에서 전부 제거됐다.
    test('visual 미변경 — Home은 flat surface', () {
      expect('BoxShadow'.allMatches(home).length, 0);
    });

    test('AH-V2-03 staffing 상태 문구 유지', () {
      expect(home.contains('hasUsableData'), isTrue);
      // [HOME-V2-08D.2] '대상 없음'은 이제 gate가 섹션을 숨기고 Hero가 말한다.

      // [HOME-V2-08D.2] '대상 없음'은 이제 gate가 섹션을 숨기고 Hero가 말한다.

      // [impl_26 · UX Master §150 「앱 전체 문구 정본과 두 홈 표현」(2026-11-11) · 대표 홈 정본 보충 표 · DU 0fa6948] 해요체 — `…못했습니다` → `…못했어요`(같은 오류 상태 문구).
      expect(home.contains('향후 인력 현황을 불러오지 못했어요'), isTrue);
      expect(home.contains('_partialStaffingNotice(s)'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('AH-V2-04A/B/C 계약 유지', () {
      expect(home.contains(r"'근태 확인 $needsAttention건'"), isTrue);
      expect(home.contains('AttendanceReviewHelper.requiresReviewNow('), isTrue);
      expect(home.contains('_reads.workDetailTimes(allConfirmed)'), isTrue);
      expect(home.contains('workDetailTimes: WorkDetailTimeService.load'), isTrue);
      expect(home.contains('_isMultiBusinessScope'), isTrue);
      expect(home.contains('targetLocationLabel()'), isTrue);
      expect(home.contains('initialFilter: (approval?.overdueCount ?? 0) > 0'),
          isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('§11 WorkDetailTimeService를 건드리지 않았다', () {
      final svc = _src('lib/services/work_detail_time_service.dart');
      expect(svc.contains('static Future<Map<String, dynamic>> load('), isTrue);
      expect(svc.contains('final slotPairs = <String, Set<String>>{}'), isTrue);
      // cache/preload를 추가하지 않았다
      expect(svc.contains('_cache'), isFalse);
    });
  });

  // ───────────────────────────────────────────────────────────
  // §8 Functions 불변
  // ───────────────────────────────────────────────────────────
  group('§8 서버 함수 불변', () {
    test('callableGetTOsByBiz는 서버에 그대로 있다', () {
      final cf = _src('functions/src/index.ts');
      expect(cf.contains('callableGetTOsByBiz'), isTrue,
          reason: 'Home이 안 쓸 뿐, 다른 화면이 쓸 수 있으므로 삭제 금지');
    });

    test('다른 화면의 TO 조회 경로는 살아 있다', () {
      final toFs = _src('lib/services/firestore/to_firestore.dart');
      expect(toFs.contains('getTOsByBusiness('), isTrue);
      expect(hasApiCall(toFs, 'callableGetTOsByBiz'), isTrue); // [R2] 옛 httpsCallable 꼴 또는 창구(AlfitApi) 꼴
    });

    // [POSTING-V2-03O.1] 공고 목록 revision consumer는 JobsRoot 하나로 모였다.
    //   Workforce는 공유 controller를 구독만 하므로 자체 listener가 없다.
    test('다른 화면의 revision listener는 그대로', () {
      expect(_src('lib/screens/business_admin/jobs_root_screen.dart')
          .contains('WorkforceController.dataRevision.addListener'), isTrue);
      expect(_src('lib/screens/business_admin/business_admin_home_screen.dart')
          .contains('WorkforceController.dataRevision.addListener'), isTrue);
    });
  });
// ─────────────────────────────────────────────────────────
  // [R7-P1-4 후속 H2] 투어는 데이터 loader 의 전제가 아니다
  // ─────────────────────────────────────────────────────────
  group('[R7-P1-4 후속] 투어 판정과 데이터 로드의 의존관계', () {
    test('네 loader 도, 권한 판정도 투어 값을 읽지 않는다', () {
      for (final sig in const [
        'Future<void> _loadCanonicalSummary(',
        'Future<void> _loadStaffingReadiness(',
        'Future<void> _loadTodayAttendance(',
        'Future<void> _loadPostingReadiness(',
      ]) {
        final body = _codeOf(_bodyOf(home, sig));
        expect(body.toLowerCase().contains('tour'), isFalse, reason: sig);
      }
      // 권한은 provider 에서만 온다.
      final verified = _codeOf(_bodyOf(home, 'bool _verified('));
      expect(verified.toLowerCase().contains('tour'), isFalse);
    });

    test('initState 는 사업장 → 사업장 의존 loader 순서다', () {
      // [PERF-L7 · 판정289 §1] 요약·인력은 `_businesses` 를 읽지 않으므로 사업장 읽기와 동시에
      //   출발한다. 사업장에 의존하는 두 loader(공고 준비 · 오늘 출근)만 사업장 확정 뒤다.
      final init = _codeOf(_bodyOf(home, 'void initState()'));
      final bizAt = init.indexOf('await _loadApprovedBusinessStatus();');
      expect(bizAt, isNot(-1));
      for (final dep in const ['_loadPostingReadiness()', '_loadTodayAttendance()']) {
        expect(bizAt, lessThan(init.indexOf(dep)),
            reason: '$dep 는 _businesses(캐시)를 읽으므로 사업장 확정 뒤다');
      }
      for (final indep in const ['_loadCanonicalSummary()', '_loadStaffingReadiness()']) {
        expect(init.indexOf(indep), allOf(isNot(-1), lessThan(bizAt)),
            reason: '$indep 는 사업장 읽기를 기다리지 않는다');
      }
      expect(init.contains('Future.wait(['), isFalse,
          reason: '한쪽이 멈추면 둘 다 멈춘다');
    });

    // [R7-ONBOARDING.1] 자동 기능 투어를 제거했다.
    //
    //   그 투어는 가입 직후 보는 온보딩과 같은 자산이었다(관리자 5페이지의
    //   제목이 글자까지 같았다). 그래서 "투어가 데이터 조회를 지연시키지
    //   않는가" 를 지키던 셀들이 뜻을 잃었다. 지연을 걱정하는 대신 **열지
    //   않는다**를 지킨다 — 더 강한 계약이다.
    test('홈이 자동으로 기능 투어를 열지 않는다', () {
      final init = _codeOf(_bodyOf(home, 'void initState()'));
      expect(init.contains('pushTourScreen'), isFalse,
          reason: '자동 투어가 돌아왔다');
      expect(init.contains('tourCompleted'), isFalse);
      expect(home.contains('markCompleted'), isFalse,
          reason: '열지 않으면서 완료로 저장할 이유가 없다');
      expect(home.contains('TourHelper.reset'), isFalse,
          reason: '투어 기록을 지우는 경로를 만들지 않는다');
    });
  });
}
