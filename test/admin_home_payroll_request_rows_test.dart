import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';
import 'support/perm_source.dart';

// ═══════════════════════════════════════════════════════════════
// AH-V2-02A EXISTING-PENDING-ROWS-CONNECTION
//
// 중간정산 요청 / 급여 변경 요청은 이미
//   Firestore canonical state → CF 집계 → callable 응답 → Dart DTO
// 까지 전부 구현돼 있었고, Home action row만 없었다.
//
// 이 Phase는 새 기능을 만들지 않는다 — 있는 것을 Home에 연결한다.
// 서버를 붙이지 않고 실행할 수 없으므로 구조 수준 고정이다.
// ═══════════════════════════════════════════════════════════════

const _homePath = 'lib/screens/business_admin/business_admin_home_screen.dart';
// [R7-P1-4 H4] 홈의 원시 외부 읽기는 `admin_home_reads.dart` 경계로 옮겼다.
//   배선 계약은 "홈의 읽기 경로" 전체에 대한 것이므로 화면 + 경계를 함께 읽는다.
//   판정 기준은 낮추지 않았다 — strict variant·같은 로더 재사용을 여전히 요구한다.
const _readsPath = 'lib/screens/business_admin/admin_home_reads.dart';
const _dtoPath = 'lib/models/ui/admin_home_summary_model.dart';
const _indexPath = 'functions/src/index.ts';

// [R6-T2] 관리자 홈 게이트는 Perm 꼴 → 옛 원문 꼴로 보이게(perm_source.homeGateView · 플래그 대응 확인 포함).
String _src(String path) => homeGateView(path, readRepoSource(path));

/// 주석 줄을 제거한 사본. 설명 주석이 배선 스캔에 잡히는 것을 막는다.
String _codeOf(String body) => body
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

/// 시그니처에서 시작해 중괄호 짝을 맞춰 메서드 본문만 잘라낸다.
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

/// _makeActionRows 안에서 특정 row 블록만 잘라낸다.
String _rowBlock(String rows, String label, String nextLabel) {
  final start = rows.indexOf("label: '$label'");
  expect(start, isNot(-1), reason: "'$label' row를 찾지 못함");
  final end = rows.indexOf("label: '$nextLabel'", start);
  return end == -1 ? rows.substring(start) : rows.substring(start, end);
}

void main() {
  late String home;
  late String rows;
  late String dto;

  setUpAll(() {
    home = _codeOf(_src(_homePath)) + _codeOf(_src(_readsPath));
    // 호출부(_buildActionDashboard)가 파일에서 먼저 나오므로 정의부를 특정한다.
    rows = _bodyOf(home, '_makeActionRows(BuildContext context');
    dto = _src(_dtoPath);
  });

  // ───────────────────────────────────────────────────────────
  // 서버·DTO 선행 조건 (변경하지 않았음도 함께 확인)
  // ───────────────────────────────────────────────────────────
  group('AH-V2-02A 선행 조건 — 서버·DTO 무변경', () {
    test('CF가 두 섹션을 이미 집계해 응답에 담는다', () {
      final cf = _codeOf(_src(_indexPath));
      expect(cf.contains('wageChangeRequest: aggSimple("canManageWage"'), isTrue);
      expect(cf.contains('settlementRequest: aggSimple("canManageWage"'), isTrue);
      expect(cf.contains('srvHomeWageChangeRequest'), isTrue);
      expect(cf.contains('srvHomeSettlementRequest'), isTrue);
    });

    test('CF가 canonical 컬렉션의 PENDING을 센다', () {
      final cf = _src(_indexPath);
      expect(cf.contains('db.collection("payment_change_requests")'), isTrue);
      expect(cf.contains('db.collection("interim_settlement_requests")'), isTrue);
    });

    test('DTO 슬롯이 그대로다', () {
      expect(dto.contains('final AdminHomeSimpleSection wageChangeRequest;'), isTrue);
      expect(dto.contains('final AdminHomeSimpleSection settlementRequest;'), isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────
  group('AHV2-02A-01 중간정산 요청 row 표시', () {
    test('row가 canonical summary를 source로 쓴다', () {
      expect(rows.contains("label: '중간정산 요청'"), isTrue);
      expect(rows.contains('cs?.actions.settlementRequest'), isTrue);
    });

    test('건수 단위가 건이다', () {
      final block = _rowBlock(rows, '중간정산 요청', '계약 미발송');
      // [impl_26 · DU_concept_CP04 정밀 사양(2026-11-12) · 코드 [CP04] 표지] 행 레코드의 countStr 필드가 `_TaskRow` 알약(pill)으로 바뀌었다.
      //   이 행은 알약을 따로 주지 않고, 공용 add() 의 기본 알약이 `'$count건'` 이다 — 단위 `건` 그대로.
      expect(block.contains('count: settlement?.count ?? 0,'), isTrue);
      expect(block.contains('pill:'), isFalse, reason: '이 행이 단위를 바꾸는 알약을 따로 주지 않는다');
      expect(rows.contains("pill: pill ?? '\$count건'"), isTrue, reason: '기본 알약 단위 = 건');
    });
  });

  group('AHV2-02A-02 0건 숨김', () {
    test('add() 공통 규칙이 유지된다', () {
      expect(rows.contains('if (!available || count == 0) return;'), isTrue,
          reason: 'ZERO_COUNT_ACTION_VISIBILITY = HIDE');
    });

    test('두 row 모두 count를 add()에 넘긴다 — 별도 표시 규칙 없음', () {
      for (final pair in [
        ['중간정산 요청', '계약 미발송'],
        ['급여 변경 요청', '중간정산 요청'],
      ]) {
        final block = _rowBlock(rows, pair[0], pair[1]);
        expect(block.contains('count: '), isTrue);
        expect(block.contains('available: '), isTrue);
      }
    });
  });

  group('AHV2-02A-03 조회 실패 semantics 재사용', () {
    test('available은 canonical 값에서 온다', () {
      final settlement = _rowBlock(rows, '중간정산 요청', '계약 미발송');
      expect(settlement.contains('available: settlement?.available ?? false'), isTrue);
      final wage = _rowBlock(rows, '급여 변경 요청', '중간정산 요청');
      expect(wage.contains('available: wageChange?.available ?? false'), isTrue);
    });

    test('탭 시 기존 실패 UX를 그대로 쓴다', () {
      for (final pair in [
        ['중간정산 요청', '계약 미발송'],
        ['급여 변경 요청', '중간정산 요청'],
      ]) {
        final block = _rowBlock(rows, pair[0], pair[1]);
        expect(block.contains('_ensureCanonicalSummary(context)'), isTrue);
        expect(block.contains('_showCanonicalError(context)'), isTrue);
      }
    });

    test('새 에러 UI를 만들지 않았다', () {
      final home2 = _src(_homePath) + _codeOf(_src(_readsPath));
      expect(home2.contains('중간정산 요청을 불러오지 못했습니다'), isFalse);
      expect(home2.contains('급여 변경 요청을 불러오지 못했습니다'), isFalse);
    });
  });

  group('AHV2-02A-04 중간정산 destination 정밀도', () {
    test('중간정산 탭(3) + PENDING 전용 필터로 진입한다', () {
      final block = _rowBlock(rows, '중간정산 요청', '계약 미발송');
      expect(block.contains('_toPayrollTabDrilldown('), isTrue);
      expect(block.contains('tab: 3'), isTrue);
      expect(block.contains('showPendingSettlementOnly: true'), isTrue);
    });

    test('dead parameter가 살아났다 — Home이 true를 넘기는 유일한 곳', () {
      final hits = 'showPendingSettlementOnly: true'.allMatches(home).length;
      expect(hits, 1);
    });

    test('사업장 drilldown에 byBusiness를 넘긴다', () {
      final block = _rowBlock(rows, '중간정산 요청', '계약 미발송');
      expect(block.contains('sec.byBusiness.where((b) => b.count > 0)'), isTrue);
    });
  });

  group('AHV2-02A-05 급여 변경 요청 row 표시', () {
    test('row가 canonical summary를 source로 쓴다', () {
      expect(rows.contains("label: '급여 변경 요청'"), isTrue);
      expect(rows.contains('cs?.actions.wageChangeRequest'), isTrue);
    });
  });

  group('AHV2-02A-06 급여 변경 destination 정밀도', () {
    test('변경요청 탭(2)으로 진입한다 — 급여 첫 화면 아님', () {
      final block = _rowBlock(rows, '급여 변경 요청', '중간정산 요청');
      expect(block.contains('_toPayrollTabDrilldown('), isTrue);
      expect(block.contains('tab: 2'), isTrue);
      expect(block.contains('showPendingSettlementOnly'), isFalse,
          reason: '변경요청 탭에는 정산 필터를 넘기지 않는다');
    });

    test('대시보드 탭 순서가 그대로다', () {
      final dash = _src(
          'lib/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart');
      final t2 = dash.indexOf("label: '변경요청'");
      final t3 = dash.indexOf("label: '중간정산'");
      expect(t2, isNot(-1));
      expect(t3, greaterThan(t2), reason: '변경요청(2) → 중간정산(3) 순서');
    });
  });

  group('AHV2-02A-07 canManageWage 게이트', () {
    test('두 row 모두 canManageWage로 게이트된다', () {
      for (final pair in [
        ['급여 변경 요청', '중간정산 요청'],
        ['중간정산 요청', '계약 미발송'],
      ]) {
        final at = rows.indexOf("label: '${pair[0]}'");
        final before = rows.substring(0, at);
        final gate = before.lastIndexOf('if (_verified(up, (p) => p.');
        expect(gate, isNot(-1));
        expect(before.substring(gate).contains('canManageWage'), isTrue,
            reason: '${pair[0]} 가 canManageWage 게이트 아래 있어야 한다');
      }
    });

    test('권한 확대가 없다', () {
      // row 블록은 다음 row의 권한 게이트 직전까지만 본다.
      for (final label in ['급여 변경 요청', '중간정산 요청']) {
        final at = rows.indexOf("label: '$label'");
        final nextGate = rows.indexOf('if (_verified(up, (p) => p.', at);
        final block =
            nextGate == -1 ? rows.substring(at) : rows.substring(at, nextGate);
        expect(block.contains('canManageWorkers'), isFalse);
        expect(block.contains('canManageTo'), isFalse);
        expect(block.contains('canManageContract'), isFalse);
      }
    });

    test('서버도 canManageWage로 집계한다', () {
      final cf = _codeOf(_src(_indexPath));
      expect(cf.contains('wageChangeRequest: aggSimple("canManageWage"'), isTrue);
      expect(cf.contains('settlementRequest: aggSimple("canManageWage"'), isTrue);
    });

    test('목적지 헬퍼도 자체 권한 검증을 유지한다', () {
      final helper = _bodyOf(home, 'Future<void> _toPayrollTabDrilldown(');
      expect(helper.contains("_verified(up, (p) => p.canManageWage)"), isTrue);
      // [impl_26 · UX Master §150 「앱 전체 문구 정본과 두 홈 표현」(2026-11-11) · 대표 홈 정본 보충 표 · DU 0fa6948] 해요체.
      expect(helper.contains('급여 관리 권한이 없어요'), isTrue);
    });
  });

  group('AHV2-02A-08 알림 비의존', () {
    test('두 row 어디에도 notification 참조가 없다', () {
      for (final pair in [
        ['급여 변경 요청', '중간정산 요청'],
        ['중간정산 요청', '계약 미발송'],
      ]) {
        final block = _rowBlock(rows, pair[0], pair[1]);
        expect(block.contains('otification'), isFalse);
      }
    });

    test('_makeActionRows 전체가 canonical summary만 읽는다', () {
      expect(rows.contains('otification'), isFalse);
      expect(rows.contains('cs?.actions.'), isTrue);
    });
  });

  group('AHV2-02A-09 기존 row 회귀', () {
    test('기존 5종이 그대로 있다', () {
      for (final label in [
        '지원 검토', '마감 필요', '계약 미발송', '계약 확인 필요', '이체 대기',
      ]) {
        expect(rows.contains("label: '$label'"), isTrue);
      }
    });

    test('기존 row의 permission이 그대로다', () {
      expect(rows.contains('cs?.actions.approval'), isTrue);
      expect(rows.contains('cs?.actions.unclosed'), isTrue);
      expect(rows.contains('cs?.actions.unsentContract'), isTrue);
      expect(rows.contains('cs?.upcoming.expiringContract'), isTrue);
      expect(rows.contains('cs?.actions.unpaidWage'), isTrue);
    });

    // [AH-V2-05B 갱신] 운영 urgency 기준으로 재정렬됐다.
    test('기존 row가 새 우선순위 순서를 따른다', () {
      final order = ['지원 검토', '계약 미발송', '마감 필요', '이체 대기', '계약 확인 필요'];
      var prev = -1;
      for (final label in order) {
        final at = rows.indexOf("label: '$label'");
        expect(at, greaterThan(prev), reason: '$label 순서가 바뀌었다');
        prev = at;
      }
    });

    // [AH-V2-05B 갱신] 삽입 위치가 아니라 운영 urgency가 순서를 정한다.
    //   근무 전 계약 발송 < 근무 후 마감 < 근로자 요청(정산/급여변경) < 이체
    test('신규 2종이 마감 필요 뒤, 이체 대기 앞에 온다', () {
      final unsent = rows.indexOf("label: '계약 미발송'");
      final unclosed = rows.indexOf("label: '마감 필요'");
      final settle = rows.indexOf("label: '중간정산 요청'");
      final wage = rows.indexOf("label: '급여 변경 요청'");
      final pay = rows.indexOf("label: '이체 대기'");
      expect(unclosed, greaterThan(unsent));
      expect(settle, greaterThan(unclosed));
      expect(wage, greaterThan(settle));
      expect(pay, greaterThan(wage));
    });

    test('이체 대기의 전체기간 뷰 파라미터가 유지된다', () {
      final block = _rowBlock(rows, '이체 대기', 'ZZZ_NO_SUCH_LABEL');
      expect(block.contains('showAllOutstanding: true'), isTrue);
      expect(block.contains('tab: 0'), isTrue);
    });
  });

  group('AH-V2-02A 완료 후 갱신', () {
    test('목적지 pop 시 canonical summary를 재조회한다', () {
      final helper = _bodyOf(home, 'Future<void> _toPayrollTabDrilldown(');
      expect(helper.contains('route.popped.then('), isTrue);
      expect(helper.contains('_loadCanonicalSummary()'), isTrue);
    });

    test('새 global listener를 만들지 않았다', () {
      expect(home.contains('addListener(_onSettlement'), isFalse);
      expect(home.contains('StreamSubscription'), isFalse);
    });
  });

  group('AH-V2-02A 범위 제한', () {
    test('계약해지 row는 아직 없다', () {
      // 퇴사 요청은 AH-V2-02B, 스케줄 변경 요청은 AH-V2-02C에서 추가됐다.
      // 이 Phase의 범위 경계가 그만큼 옮겨졌다.
      expect(rows.contains('계약해지'), isFalse);
    });

    test('새 카드·섹션을 만들지 않았다', () {
      // [HOME-V2-08D.2] 섹션 조립이 _buildSections로 옮겨졌다 — 순서는 그대로.
      final body = _bodyOf(home, 'Widget build(') +
          _bodyOf(home, 'List<Widget> _buildSections(');
      final order = [
        '_buildHeader(',
        '_buildStateBanner(',
        '_buildAdaptiveHero(',
        // [AH-V2-05B] TODAY → TASK → NEXT
        '_buildTodayOps(',
        '_buildActionDashboard(',
        '_buildFutureStaffing(',
      ];
      var prev = -1;
      for (final m in order) {
        final at = body.indexOf(m);
        expect(at, greaterThan(prev), reason: '$m 순서가 바뀌었다');
        prev = at;
      }
      final titles = RegExp(r"_sectionHeader\(context, s, '([^']+)'")
          .allMatches(home)
          .map((m) => m.group(1))
          .toSet();
      // [impl_26 · UX Master §150 「앱 전체 문구 정본과 두 홈 표현」(2026-11-11) · 대표 홈 정본 보충 표 · DU 0fa6948] 섹션 제목 = 「오늘의 근무 / 처리할 일 / 다가오는 근무 + 앞으로 7일」.
      //   집합 크기 3 · 순서 단언은 그대로 — 이름만 정본으로 바뀌었다.
      expect(titles, {'오늘의 근무', '다가오는 근무', '처리할 일'},
          reason: '섹션이 늘거나 줄지 않았다');
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    // [AH-V2-03 갱신] 향후 7일 empty copy는 두 상태로 분리됐다.
    // AH-V2-02A가 staffing을 건드리지 않았다는 사실은 유효하다.
    test('staffing·empty copy는 AH-V2-03 계약을 따른다', () {
      // [HOME-V2-08D.2] '대상 없음'은 이제 gate가 섹션을 숨기고 Hero가 말한다.

      // [impl_26 · UX Master §150 「앱 전체 문구 정본과 두 홈 표현」(2026-11-11) · 대표 홈 정본 보충 표 · DU 0fa6948] 해요체 — 같은 상태 문구의 어미만 바뀌었다.
      expect(home.contains('향후 인력 현황을 불러오지 못했어요'), isTrue);
      expect(home.contains('처리할 업무가 없어요'), isTrue);
      expect(home.contains('인력 정보를 불러오지 못했어요'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('AH-V2-01의 ERROR≠ZERO 배선이 유지된다', () {
      expect(home.contains('businessesByIds: svc.getBusinessesByIdsOrThrow'), isTrue);
      final att = _bodyOf(home, 'Future<void> _loadTodayAttendance(');
      expect(att.contains('_todayCheckedIn      = null'), isTrue);
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');
  });
}
