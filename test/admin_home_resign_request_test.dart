import 'dart:io';

import 'package:ALfit/models/ui/admin_home_summary_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/perm_source.dart';
import 'support/server_source.dart';

// ═══════════════════════════════════════════════════════════════
// AH-V2-02B RESIGN-REQUEST-HOME-ENTRY
//
// 퇴사 요청은 canonical state(applications.resignStatus == "PENDING")가
// 있는데 관리자 발견 경로가 알림뿐이었다.
//
// 다른 Home task와 결정적으로 다른 점:
//   방치하면 D+3에 masterScheduler가 AUTO_APPROVED로 확정한다.
//   즉 "결정하지 않은 것"과 "못 본 것"이 같은 결과를 낸다.
//
// 서버를 붙이지 않고 실행할 수 없으므로 DTO 파싱은 값으로,
// 쿼리·배선은 소스 단정으로 고정한다.
// ═══════════════════════════════════════════════════════════════

const _homePath = 'lib/screens/business_admin/business_admin_home_screen.dart';
// [R7-P1-4 H4] 홈의 원시 외부 읽기는 `admin_home_reads.dart` 경계로 옮겼다.
//   배선 계약은 "홈의 읽기 경로" 전체에 대한 것이므로 화면 + 경계를 함께 읽는다.
//   판정 기준은 낮추지 않았다 — strict variant·같은 로더 재사용을 여전히 요구한다.
const _readsPath = 'lib/screens/business_admin/admin_home_reads.dart';
const _indexPath = 'functions/src/index.ts';
const _indexesJson = 'firestore.indexes.json';

// [R6-T2] 관리자 홈 게이트는 Perm 꼴 → 옛 원문 꼴로 보이게(perm_source.homeGateView · 플래그 대응 확인 포함).
String _src(String path) => homeGateView(path, readRepoSource(path));

String _codeOf(String body) => body
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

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

/// 최상위 함수 본문 — 시그니처부터 컬럼 0의 닫는 중괄호까지.
/// 반환 타입에 `Promise<{...}>` 처럼 중괄호가 있으면 _bodyOf가 오인하므로
/// 최상위 함수에는 이 쪽을 쓴다.
String _fnBody(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, isNot(-1), reason: '$signature 를 찾지 못함');
  final end = source.indexOf('\n}', start);
  expect(end, isNot(-1), reason: '$signature 의 끝을 찾지 못함');
  return source.substring(start, end + 2);
}

/// 퇴사 요청 권한 블록 — 배지 조립부터 다음 권한 게이트 직전까지
String _resignSection(String rows) {
  final at = rows.indexOf('final resign = cs?.actions.resignRequest;');
  expect(at, isNot(-1), reason: '퇴사 요청 블록을 찾지 못함');
  final next = rows.indexOf('if (_verified(up, (p) => p.', at);
  return next == -1 ? rows.substring(at) : rows.substring(at, next);
}

/// row 블록 — 다음 권한 게이트 직전까지
String _rowBlock(String rows, String label) {
  final at = rows.indexOf("label: '$label'");
  expect(at, isNot(-1), reason: "'$label' row를 찾지 못함");
  final next = rows.indexOf('if (_verified(up, (p) => p.', at);
  return next == -1 ? rows.substring(at) : rows.substring(at, next);
}

void main() {
  late String home;
  late String rows;
  late String cf;

  setUpAll(() {
    home = _codeOf(_src(_homePath)) + _codeOf(_src(_readsPath));
    rows = _bodyOf(home, '_makeActionRows(BuildContext context');
    cf = _codeOf(_src(_indexPath));
  });

  // ───────────────────────────────────────────────────────────
  group('AHV2-02B-01 PENDING만 count에 포함', () {
    test('서버가 resignStatus == PENDING으로만 센다', () {
      final helper = _fnBody(cf, 'async function srvHomeResignRequest(');
      expect(helper.contains('.where("resignStatus", "==", "PENDING")'), isTrue);
      expect(helper.contains('.where("businessId", "==", bizId)'), isTrue);
    });

    test('DTO가 count를 파싱한다', () {
      final sec = AdminHomeResignRequestSection.fromMap(
          {'available': true, 'count': 3, 'soonCount': 1, 'byBusiness': []});
      expect(sec.count, 3);
      expect(sec.available, isTrue);
      expect(sec.hasData, isTrue);
    });
  });

  group('AHV2-02B-02 처리된 상태는 제외', () {
    test('APPROVED / AUTO_APPROVED / REJECTED를 세지 않는다', () {
      final helper = _fnBody(cf, 'async function srvHomeResignRequest(');
      for (final s in ['APPROVED', 'AUTO_APPROVED', 'REJECTED']) {
        expect(helper.contains('"$s"'), isFalse,
            reason: '$s 를 쿼리 조건으로 쓰면 안 된다');
      }
    });

    test('자동 승인된 건은 PENDING이 아니므로 자연히 빠진다', () {
      // 스케줄러가 resignStatus를 AUTO_APPROVED로 바꾼다
      expect(cf.contains('resignStatus: "AUTO_APPROVED"'), isTrue);
    });
  });

  group('AHV2-02B-03 canManageWorkers 게이트', () {
    test('서버가 canManageWorkers로 집계한다', () {
      expect(cf.contains('aggSimple("canManageWorkers"'), isTrue);
      expect(cf.contains('canWork  ? srvHomeResignRequest('), isTrue);
    });

    test('권한 없는 SubAdmin은 헬퍼 자체를 호출하지 않는다', () {
      // [R6-T2 J01] 사업장별 gate = 공통 판정표(srvBizHasPerm) — 같은 플래그.
      expect(cf.contains('srvBizHasPerm(az, "canManageWorkers")'), isTrue);
    });

    test('클라이언트 row도 canManageWorkers 아래 있다', () {
      final at = rows.indexOf("label: '퇴사 요청'");
      final gate = rows.substring(0, at).lastIndexOf('if (_verified(up, (p) => p.');
      expect(rows.substring(gate, at).contains('canManageWorkers'), isTrue);
    });

    test('탭 시점에도 권한을 재확인한다', () {
      final block = _rowBlock(rows, '퇴사 요청');
      expect(block.contains("_verified(up, (p) => p.canManageWorkers)"), isTrue);
      // [impl_57 · 홈 A안] 토스트 '근로자 관리 권한이 없습니다' → '근로자 관리 권한이 없어요'
      // [R6-T2 J25] 직접 토스트 → _permBlockedToast(확인된 거부만 같은 문구 · perm_source 가 helper 본문 확인)
      expect(homeBlockedToastPinned(block, 'manageWorkers', '근로자 관리 권한이 없어요'), isTrue);
    });

    test('승인 callable과 같은 권한 축이다', () {
      // callableApproveResignation도 canManageWorkers를 요구한다
      final approve = _bodyOf(cf, 'export const callableApproveResignation = onCall(');
      expect(approve.contains('canManageWorkers'), isTrue);
    });
  });

  group('AHV2-02B-04 multi-business scope', () {
    test('서버 scope model을 그대로 쓴다 — 클라이언트 재계산 없음', () {
      final block = _rowBlock(rows, '퇴사 요청');
      expect(block.contains('sec.byBusiness'), isTrue);
      expect(block.contains('managedBusinessIds'), isFalse);
    });

    test('byBusiness가 유지된다', () {
      final sec = AdminHomeResignRequestSection.fromMap({
        'available': true,
        'count': 5,
        'soonCount': 2,
        'byBusiness': [
          {'businessId': 'b1', 'count': 3},
          {'businessId': 'b2', 'count': 2},
        ],
      });
      expect(sec.byBusiness.length, 2);
      expect(sec.byBusiness.first.businessId, 'b1');
    });

    test('여러 사업장이면 선택 시트를 거친다', () {
      final block = _rowBlock(rows, '퇴사 요청');
      expect(block.contains('_pickBizFromSummary('), isTrue);
    });
  });

  group('AHV2-02B-05 알림 비의존', () {
    test('row가 notification을 참조하지 않는다', () {
      final block = _rowBlock(rows, '퇴사 요청');
      expect(block.contains('otification'), isFalse);
    });

    test('서버 헬퍼도 notification을 보지 않는다', () {
      final helper = _fnBody(cf, 'async function srvHomeResignRequest(');
      expect(helper.contains('notification'), isFalse);
      expect(helper.contains('collection("applications")'), isTrue);
    });
  });

  group('AHV2-02B-06 ERROR != ZERO', () {
    test('available이 false면 0건으로 표시하지 않는다', () {
      final sec = AdminHomeResignRequestSection.fromMap({});
      expect(sec.available, isFalse);
      expect(sec.count, 0);
      expect(sec.hasData, isFalse, reason: '실패를 "처리할 일 없음"으로 읽으면 안 된다');
    });

    test('row가 기존 조회 실패 semantics를 쓴다', () {
      final block = _rowBlock(rows, '퇴사 요청');
      expect(block.contains('available: resign?.available ?? false'), isTrue);
      expect(block.contains('_showCanonicalError(context)'), isTrue);
    });

    test('실패 사업장이 있으면 available이 false가 된다', () {
      // aggSimple: permCount > 0 && successCount === permCount
      expect(cf.contains('available: permCount > 0 && successCount === permCount'),
          isTrue);
    });

    test('noAccess 상수가 거짓 0을 만들지 않는다', () {
      expect(AdminHomeResignRequestSection.noAccess.available, isFalse);
      expect(AdminHomeResignRequestSection.noAccess.hasData, isFalse);
    });
  });

  group('AHV2-02B-07 자동 승인 기한이 스케줄러와 같은 기준', () {
    test('스케줄러는 resignRequestedAt + KST 자정 + 3일을 쓴다', () {
      // [BL284-01 · 판정288] 요청 거래가 접수시각 r 로 저장한 resignAutoApproveAt = ceilKSTMidnight(r+72h) 를
      //   오늘 KST 자정(T)과 비교한다(ceil(r+3d) <= T ⇔ r <= T−3d — 예전 식과 같은 집합).
      final d3 = _fnBody(cf, 'async function srvProcessResignAutoApproveD3(');
      // [R2-T2] 오늘 KST 자정 = 호출부 todayStartMs(kstDayStartMs(now) · common/kst.ts — 옛 todayKST − KST_OFFSET_MS 와 같은 값).
      expect(d3.contains('const cutoff = Timestamp.fromMillis(todayStartMs);'), isTrue);
      expect(d3.contains('.where("resignRetroRequest", "==", false)'), isTrue);
      expect(d3.contains('.where("resignAutoApproveAt", "<=", cutoff)'), isTrue);
      expect(cf.contains('const todayStartMs = kstDayStartMs(now);'), isTrue);
      expect(cf.contains('await srvProcessResignAutoApproveD3(now, todayStartMs);'), isTrue);
      final agg = _src('functions/src/resign_agg.ts');
      expect(agg.contains('RESIGN_AUTO_APPROVE_DELAY_S = 3 * DAY_S'), isTrue);
    });

    test('헬퍼가 같은 필드·같은 KST 자정 기준을 쓴다', () {
      // [BL284-01] 같은 필드(resignAutoApproveAt) · 홈은 다음 KST 자정(T+1d), 스케줄러는 오늘 KST 자정(T).
      //   경계 fixture(정각/±1ms·overdue)는 functions/test/resign_agg_1.test.js T01–T02·H01·H03.
      final helper = _fnBody(cf, 'async function srvHomeResignRequest(');
      final d3 = _fnBody(cf, 'async function srvProcessResignAutoApproveD3(');
      expect(helper.contains('"resignAutoApproveAt", "<=", nextKstMidnight'), isTrue);
      expect(d3.contains('"resignAutoApproveAt", "<=", cutoff'), isTrue);
      expect(helper.contains('todayKSTMidnight.getTime() + 24 * 60 * 60 * 1000'),
          isTrue,
          reason: '스케줄러 오늘 자정 경계보다 하루 뒤 = 다음 자정 실행에서 자동 승인될 건');
      expect(helper.contains('"resignRequestedAt"'), isFalse);
    });

    test('Home이 넘기는 기준값이 스케줄러와 동일 시점이다', () {
      expect(cf.contains('const todayKSTMidnight = srvHomeKSTMidnight()'), isTrue);
      expect(cf.contains('srvHomeResignRequest(bizId, todayKSTMidnight)'), isTrue);
    });

    test('임박 건수가 badge로 표현된다', () {
      // 배지 문자열은 add( 앞에서 조립한다 — 퇴사 요청 권한 블록 전체를 본다.
      final block = _resignSection(rows);
      // [impl_57 · 홈 A안] 배지 '내일 자동 승인 $soon건' → 보조줄 '빠른 검토 필요 $soon건'(CP04 §4 확약 문구 0)
      expect(block.contains("_TaskSub('빠른 검토 필요 \$soon건'"), isTrue);
      expect(block.contains('soon > 0'), isTrue);
    });

    test('[D3-RETRO-EXCLUDE] 수동 검토 수는 아는 경우에만 배지로 말한다', () {
      final block = _resignSection(rows);
      expect(block.contains("'수동 검토 \$manual건'"), isTrue);
      expect(block.contains('manual != null && manual > 0'), isTrue,
          reason: '구버전 서버(필드 없음)를 "수동 검토 0건"으로 확정하지 않는다');
    });

    test('soonCount를 DTO가 파싱한다', () {
      final sec = AdminHomeResignRequestSection.fromMap(
          {'available': true, 'count': 4, 'soonCount': 2});
      expect(sec.soonCount, 2);
    });

    test('[D3-RETRO-EXCLUDE] manualReviewCount — 있으면 값, 없으면 null(0 아님)', () {
      final withField = AdminHomeResignRequestSection.fromMap(
          {'available': true, 'count': 4, 'soonCount': 1, 'manualReviewCount': 2});
      expect(withField.manualReviewCount, 2);
      final zero = AdminHomeResignRequestSection.fromMap(
          {'available': true, 'count': 1, 'soonCount': 1, 'manualReviewCount': 0});
      expect(zero.manualReviewCount, 0);
      final oldServer = AdminHomeResignRequestSection.fromMap(
          {'available': true, 'count': 4, 'soonCount': 2});
      expect(oldServer.manualReviewCount, isNull);
      expect(AdminHomeResignRequestSection.noAccess.manualReviewCount, isNull);
    });
  });

  group('AHV2-02B-08 기존 처리 UI 재사용', () {
    test('ResignRequestManagementDialog로 진입한다', () {
      final block = _rowBlock(rows, '퇴사 요청');
      expect(block.contains('ResignRequestManagementDialog('), isTrue);
      expect(block.contains('businessId: bizId'), isTrue);
    });

    test('다이얼로그는 businessId만 받고 목록을 자체 조회한다', () {
      final dlg = _src(
          'lib/screens/business_admin/dialogs/resign_request_management_dialog.dart');
      expect(dlg.contains('final String businessId;'), isTrue);
      expect(dlg.contains('getResignRequests('), isTrue,
          reason: '단건 전용이 아니라 PENDING 목록 다이얼로그여야 Home에서 재사용 가능하다');
    });

    test('새 Request Center를 만들지 않았다', () {
      expect(File('lib/screens/business_admin/resign_request_center_screen.dart')
          .existsSync(), isFalse);
      expect(home.contains('RequestCenter'), isFalse);
    });

    test('알림 화면의 진입 계약을 바꾸지 않았다', () {
      // [R2-T2] 손 람다 (p) => p.canManageX → 같은 플래그를 그대로 읽는 공용 장치 Perm.X.flagOf.
      expect(permFlagOfField('manageWorkers'), 'canManageWorkers');
      final notif = _src('lib/screens/common/notification_screen.dart');
      expect(notif.contains('ResignRequestManagementDialog('), isTrue);
      expect(notif.contains('requiredPermission: Perm.manageWorkers.flagOf'), isTrue);
    });
  });

  group('AHV2-02B-09 처리 후 Home 갱신', () {
    test('다이얼로그 닫힌 뒤 canonical summary를 재조회한다', () {
      final block = _rowBlock(rows, '퇴사 요청');
      final dlgAt = block.indexOf('ResignRequestManagementDialog(');
      final reloadAt = block.indexOf('_loadCanonicalSummary()');
      expect(reloadAt, greaterThan(dlgAt));
      expect(block.contains('await showDialog<void>('), isTrue);
    });

    test('새 listener·stream을 만들지 않았다', () {
      expect(home.contains('StreamSubscription'), isFalse);
      expect(home.contains('addListener(_onResign'), isFalse);
    });
  });

  group('AHV2-02B-10 중복 처리 서버 차단', () {
    test('승인 callable이 PENDING을 재검증한다', () {
      final approve = _bodyOf(cf, 'export const callableApproveResignation = onCall(');
      expect(approve.contains('resignStatus !== "PENDING"'), isTrue);
      expect(approve.contains('failed-precondition'), isTrue);
    });

    test('거절 callable도 재검증한다', () {
      final reject = _bodyOf(cf, 'export const callableRejectResignation = onCall(');
      expect(reject.contains('resignStatus !== "PENDING"'), isTrue);
    });

    test('자동 승인 TX도 PENDING을 재확인한다', () {
      // [RETRY-OVERLAP 2026-10-27] 승인 거래가 알림 문서까지 같은 커밋에 쓰면서 fresh snapshot 을
      //   변수로 받는다. 검사는 그대로 "D+3 퇴사 자동 승인 거래 안에서, 쓰기 전에 PENDING 재확인".
      final i = cf.indexOf('const autoResignGrantRef = db');
      expect(i, greaterThan(0));
      final tx = cf.substring(i, cf.indexOf('return true;', i));
      final check = tx.indexOf('if (fresh?.resignStatus !== "PENDING") return false;');
      expect(check, greaterThan(0));
      expect(check, lessThan(tx.indexOf('tx.update(doc.ref')));
    });
  });

  group('AH-V2-02B 우선순위·인덱스', () {
    test('퇴사 요청이 처리할 일 최상단이다', () {
      final resign = rows.indexOf("label: '퇴사 요청'");
      for (final label in [
        '지원 검토', '마감 필요', '급여 변경 요청', '중간정산 요청',
        '계약 미발송', '계약 확인 필요', '이체 대기',
      ]) {
        expect(rows.indexOf("label: '$label'"), greaterThan(resign),
            reason: '$label 보다 위에 있어야 한다');
      }
    });

    test('필요한 복합 인덱스가 이미 존재한다', () {
      // [BL284-01 · 판정288 §5] 기존 businessId+resignStatus+resignRequestedAt(ASC·DESC)는 상세 목록 등
      //   소비를 위해 보존하고, 새 3 aggregate 쿼리 shape 의 색인을 추가했다(신규 추가 필요로 바뀜).
      final idx = _src(_indexesJson)
          .replaceAll(RegExp(r'\s+'), ' '); // 공백·줄바꿈 정규화
      expect(
        idx.contains('"fieldPath": "businessId", "order": "ASCENDING" }, '
            '{ "fieldPath": "resignStatus", "order": "ASCENDING" }, '
            '{ "fieldPath": "resignRequestedAt"'),
        isTrue,
        reason: '기존 인덱스 보존',
      );
      expect(
        idx.contains('{ "fieldPath": "businessId", "order": "ASCENDING" }, '
            '{ "fieldPath": "resignStatus", "order": "ASCENDING" }, '
            '{ "fieldPath": "resignRetroRequest", "order": "ASCENDING" }, '
            '{ "fieldPath": "resignAutoApproveAt", "order": "ASCENDING" } ]'),
        isTrue,
        reason: 'soon 집계 색인',
      );
      expect(
        idx.contains('{ "fieldPath": "businessId", "order": "ASCENDING" }, '
            '{ "fieldPath": "resignStatus", "order": "ASCENDING" }, '
            '{ "fieldPath": "resignRetroRequest", "order": "ASCENDING" } ]'),
        isTrue,
        reason: 'manual 집계 색인',
      );
    });

    test('문서 전체 fetch 없이 count() aggregation을 쓴다', () {
      // [BL284-01] 무문서 fetch 계약 유지 · 3 aggregate 를 같은 read-only 거래의 tx.get 으로만 읽는다.
      final helper = _fnBody(cf, 'async function srvHomeResignRequest(');
      expect(RegExp(r'\.count\(\)').allMatches(helper).length, 3);
      expect(helper.contains('Promise.all([tx.get(qAll), tx.get(qManual), tx.get(qSoon)])'), isTrue);
      expect(helper.contains('{readOnly: true}'), isTrue);
      expect(helper.contains('.get()'), isFalse, reason: '거래 밖 독립 get 은 snapshot 이 섞인다');
      expect(helper.contains('.docs'), isFalse, reason: '문서를 받아 세면 안 된다');
    });
  });

  group('AH-V2-02B 범위 제한', () {
    test('계약해지를 구현하지 않았다', () {
      // 스케줄 변경 요청은 AH-V2-02C에서 추가됐다 — 범위 경계가 옮겨졌다.
      expect(rows.contains('계약해지'), isFalse);
      expect(cf.contains('srvHomeTerminationRequest'), isFalse);
    });

    test('기존 7종 row가 그대로다', () {
      for (final label in [
        '지원 검토', '마감 필요', '급여 변경 요청', '중간정산 요청',
        '계약 미발송', '계약 확인 필요', '이체 대기',
      ]) {
        expect(rows.contains("label: '$label'"), isTrue);
      }
    });

    // [AH-V2-05B 갱신] 운영 urgency 기준으로 재정렬됐다.
    test('기존 row가 새 우선순위 순서를 따른다', () {
      final order = [
        '지원 검토', '계약 미발송', '마감 필요', '중간정산 요청',
        '급여 변경 요청', '이체 대기', '계약 확인 필요',
      ];
      var prev = -1;
      for (final label in order) {
        final at = rows.indexOf("label: '$label'");
        expect(at, greaterThan(prev), reason: '$label 순서가 바뀌었다');
        prev = at;
      }
    });

    test('Home 섹션 구성이 그대로다', () {
      final titles = RegExp(r"_sectionHeader\(context, s, '([^']+)'")
          .allMatches(home)
          .map((m) => m.group(1))
          .toSet();
      // [impl_57 · 홈 A안] {'오늘', '다가오는 7일', '처리할 일'} → {'오늘의 근무', '다가오는 근무', '처리할 일'}
      expect(titles, {'오늘의 근무', '다가오는 근무', '처리할 일'});
    }, skip: '[U304b] 판정304b(2026-12-01)로 대체된 HOME-V2 설계 고정 — 오늘 카드·Hero·다가오는 행 구조가 바뀜. 새 계약 시험: test/u304b_admin_home_board_widget_test.dart · test/u304b_home_board_model_test.dart (U304b_impl_1 §시험 표)');

    test('AH-V2-01의 ERROR≠ZERO 배선이 유지된다', () {
      expect(home.contains('direct: () => svc.getBusinessesByIdsOrThrow(ids)'), isTrue);
    });
  });
}
