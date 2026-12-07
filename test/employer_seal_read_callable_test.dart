// [R7-P4.4E.3B] 하위관리자가 고용주 날인 상태를 **안전하게** 알 수 있다.
//
//   날인은 `users/{ownerId}.sealBase64` 에 있고 그 문서는 본인과
//   SUPER_ADMIN 만 읽는다(firestore.rules). 그래서 SubAdmin 은 영영
//   모름(UNKNOWN)에 머물렀고, 화면은 그 모름을 '미등록' 으로 말하거나
//   본인 날인을 고용주 날인인 것처럼 보여 줬다(P4.4E.3A 에서 멈춤).
//
//   이제 서버가 **있는지 여부만** 답한다. 이 파일의 계약은 두 가지다 —
//   값이 새지 않을 것, 그리고 공고 gate 와 같은 술어를 쓸 것.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

String _cf() => readRepoSource('functions/src/index.ts');
String _resolver() =>
    readRepoSource('lib/services/business_posting_readiness.dart');
String _settings() =>
    readRepoSource('lib/screens/common/settings_screen.dart');

/// onCall export 의 **핸들러 본문**만 — 옵션 객체에서 멈추지 않게 센다.
String _handler(String src, String name) {
  final start = src.indexOf('export const $name = onCall');
  expect(start, greaterThan(-1), reason: '$name 을 찾지 못했다');
  // [R3-T2] 핸들러를 이름 붙은 함수로 넘기는 꼴(`onCall(opts, srvHandleX)`)이면 그 함수 본문 —
  //   예전에는 다음 파일의 다른 onCall 본문을 읽고 있었다(그 본문이 바뀌자 드러남).
  final call = src.substring(start, src.indexOf(');', start));
  final named = RegExp(r'\b(srvHandle\w+)\s*$').firstMatch(call.trimRight());
  final h = named != null
      ? src.indexOf('async function ${named.group(1)}(')
      : src.indexOf('async (request', start);
  expect(h, greaterThan(-1));
  final open = src.indexOf('{', h);
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}') {
      depth--;
      if (depth == 0) return src.substring(open, i + 1);
    }
  }
  return src.substring(open);
}

void main() {
  late final String cf = _cf();
  late final String body =
      _handler(cf, 'callableGetEmployerSealReadiness');

  group('[R7-P4.4E.3B] 서버 — 권한', () {
    test('EMP-SEAL-READ-01 로그인하지 않으면 거부한다', () {
      // [R4-T2] 공용 장치 requireAuth(request) — 장치 본문이 비로그인을 unauthenticated 로 거부한다(common/guard.ts).
      expect(body.contains('const callerUid = requireAuth(request);'), isTrue);
      expect(File('functions/src/common/guard.ts').readAsStringSync().contains('if (!request.auth) throw new HttpsError("unauthenticated", "로그인이 필요합니다.");'), isTrue);
    });

    test('EMP-SEAL-READ-02 관계없는 사업장이면 거부한다', () {
      // [R6-T2 J01] 소속+세부 권한이 공용 인가 authorizeBusiness(anyPerm canManageTo|canManageContract) 한 줄로 —
      //   판정표(srvDecideBizAuthz)는 관계(슈퍼·owner·adminIds) 아니면 배정 두 필드 + 현재 members 행을 요구한다.
      expect(body.contains('await authorizeBusiness(callerUid, businessId, {'), isTrue,
          reason: 'businessId 를 안다는 것만으로 읽히면 안 된다');
      final g = File('functions/src/common/guard.ts').readAsStringSync();
      expect(g.contains('if (adminIds.includes(callerUid)) return "admin";'), isTrue);
      expect(g.contains('if (!srvAssignedSubAdminBusinessIds(callerData).includes(businessId) || !docs.memberExists) {'), isTrue,
          reason: '후보(배정)만으로는 통과시키지 않는다 — 현재 멤버 행');
      expect(g.contains('Array.isArray(callerData?.subAdminBusinessIds)'), isTrue);
      expect(g.contains('bizRef.collection("members").doc(callerUid).get(),'), isTrue);
      expect(g.contains('if (!docs.bizExists) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");'), isTrue);
    });

    test('EMP-SEAL-READ-02-legacy 옛 소속 판정기(assertBizAdmin) 본문 고정', () {
      // 옛 판정기는 다른 소비자를 위해 남아 있다 — 이 callable 은 더 쓰지 않는다.
      expect(body.contains('assertBizAdmin'), isFalse);
      // 소속 판정기 자체는 owner·adminIds·subAdminBusinessIds 를 본다.
      final i = cf.indexOf('async function assertBizAdmin');
      final gate = cf.substring(i, i + 3000);
      expect(gate.contains('adminIds'), isTrue);
      // [server_299 §8 갱신] 하위 관리자 소속 판정이 공용 helper 로 옮겨졌다(인라인 4곳과 공유).
      //   assertBizAdmin 은 owner·adminIds 를 직접 보고, 하위 관리자는 srvIsCurrentSubAdminOf 를 부른다.
      //   그 helper 가 subAdminBusinessIds·subAdminOf 를 **후보**로 읽고(srvAssignedSubAdminBusinessIds),
      //   그 사업장의 현재 members 행이 있어야 통과시킨다.
      final hs = cf.indexOf('async function srvIsCurrentSubAdminOf(');
      expect(hs, greaterThan(-1));
      final sub = cf.substring(hs, cf.indexOf('\n}\n', hs));
      final ha = cf.indexOf('function srvAssignedSubAdminBusinessIds(');
      expect(ha, greaterThan(-1));
      final cand = cf.substring(ha, cf.indexOf('\n}\n', ha));
      expect(gate.contains('srvIsCurrentSubAdminOf(callerUid, businessId, callerData)'), isTrue);
      expect(sub.contains('srvAssignedSubAdminBusinessIds(callerData)'), isTrue);
      expect(cand.contains('subAdminBusinessIds'), isTrue);
      expect(sub.contains('collection("members").doc(uid).get()'), isTrue);
    });

    test('EMP-SEAL-READ-02b 새 permission 을 만들지 않았다', () {
      // [R7-P4.4E.3B.1 갱신] 이 셀은 "소속만 본다" 를 고정했었다. 그건
      //   틀렸다 — 이 제품은 TO 관리 = canManageTo, 계약 = canManageContract
      //   이고, UI 에서만 숨기고 서버가 소속만 보는 구조를 허용하지 않는다.
      //   지켜야 할 것은 **새 capability 를 만들지 않는 것**이지, 권한을
      //   보지 않는 것이 아니다.
      expect(body.contains('canManageTo'), isTrue);
      expect(body.contains('canManageContract'), isTrue);
      // 기존 두 개만 쓴다 — 새 이름을 발명하지 않았다.
      for (final invented in const [
        'canReadSeal',
        'canViewEmployerSeal',
        'canManageSeal',
      ]) {
        expect(body.contains(invented), isFalse, reason: '$invented 를 만들었다');
      }
    });

    test('EMP-SEAL-READ-08 없는 사업장은 fail closed 다', () {
      final i = cf.indexOf('async function assertBizAdmin');
      expect(
          cf
              .substring(i, i + 3000)
              .contains('"not-found", "사업장을 찾을 수 없습니다."'),
          isTrue);
    });

    test('EMP-SEAL-READ-09 App Check 를 이 callable 만 열지 않았다', () {
      final decl = cf.substring(
          cf.indexOf('export const callableGetEmployerSealReadiness'),
          cf.indexOf('async (request',
              cf.indexOf('export const callableGetEmployerSealReadiness')));
      expect(decl.contains('enforceAppCheck: true'), isTrue);
    });
  });

  group('[R7-P4.4E.3B] 서버 — 값이 새지 않는다', () {
    test('EMP-SEAL-READ-06 응답은 boolean 하나다', () {
      expect(body.contains('return {employerSealReady: ready};'), isTrue);
      // 날인 값·소유자 식별자는 응답에도 로그에도 없다.
      //   주석은 제외한다 — 무엇을 내보내지 않는지 적어 둔 설명까지
      //   금지하면 근거를 남길 수 없다. 계약은 **실행되는 코드**에 대한 것이다.
      final code = body
          .split('\n')
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      expect(code.contains('sealBase64'), isFalse,
          reason: '원문이 핸들러 안에 등장하면 새어 나갈 길이 생긴다');
      expect(code.contains('ownerId'), isFalse,
          reason: '다른 관리자 UID 를 돌려주지 않는다 (SEC-20 과 같은 이유)');
      expect(code.contains('console.'), isFalse, reason: '로그로도 남기지 않는다');
    });

    test('EMP-SEAL-READ-07 클라이언트가 owner 를 지목할 수 없다', () {
      // 입력은 businessId 뿐 — ownerId/targetUid 를 받지 않는다.
      expect(body.contains('request.data as {businessId?: string}'), isTrue);
      expect(body.contains('targetUid'), isFalse);
      // 서버가 businessId → 사업장 문서 → owner 로 스스로 간다.
      expect(body.contains('employerSealPresent(bizData, dbReadinessReader)'),
          isTrue);
    });
  });

  group('[R7-P4.4E.3B] 서버 — 공고 gate 와 같은 술어', () {
    test('EMP-SEAL-READ-10 날인 판정이 한 벌이다', () {
      expect(cf.contains('async function employerSealPresent('), isTrue);
      // 공고/계약 gate 도 같은 helper 를 쓴다 — 손으로 복제하지 않았다.
      expect(cf.contains('if (!(await employerSealPresent(bizData, reader)))'),
          isTrue);
      // 추출 전 인라인 판정이 남아 있지 않다.
      expect('ownerSnap.data()?.sealBase64'.allMatches(cf).length, 1,
          reason: '두 곳에서 따로 판정하면 언젠가 갈라진다');
    });

    test('EMP-SEAL-READ-10b owner 의 날인을 본다 — 호출자가 아니다', () {
      final i = cf.indexOf('async function employerSealPresent(');
      final fn = cf.substring(i, i + 700);
      expect(fn.contains('bizData?.ownerId'), isTrue);
      expect(fn.contains('request.auth'), isFalse);
    });
  });

  group('[R7-P4.4E.3B] 클라이언트 — 상태 의미', () {
    test('SEAL-READ-CLIENT-01/02 서버가 답하면 모름이 아니다', () {
      final i = _resolver().indexOf('final viaServer =');
      final blk = _resolver().substring(i, i + 500);
      expect(blk.contains('if (viaServer == null)'), isTrue);
      expect(blk.contains('employerSealUnknown = true;'), isTrue);
      expect(blk.contains('hasEmployerSeal = viaServer;'), isTrue,
          reason: 'true 도 false 도 확정된 답이다');
    });

    test('SEAL-READ-CLIENT-03 서버 실패만 모름이다', () {
      final i = _resolver().indexOf('static Future<bool?> _employerSealFromServer');
      final fn = _resolver().substring(i, i + 1200);
      // [R2] 서버 호출이 AlfitApi 창구 + ApiResult 로 옮겨 갔다 — bool 이 아닌 답·실패는 모름(null) 그대로.
      expect(fn.contains("ok: (res) => res['employerSealReady'] is bool ? res['employerSealReady'] as bool : null,"), isTrue);
      expect(fn.contains('return null;'), isTrue, reason: '예외는 모름으로');
    });

    test('SEAL-READ-CLIENT-06 owner 는 CF 를 부르지 않는다', () {
      // 본인 문서 읽기가 성공하면 fallback 자체에 도달하지 않는다.
      final r = _resolver();
      final tryIdx = r.indexOf("collection('users')");
      final callIdx = r.indexOf('_employerSealFromServer(biz.id)');
      expect(callIdx, greaterThan(tryIdx),
          reason: 'catch 안에서만 부른다 — 모든 관리자가 CF 를 치지 않는다');
    });

    test('SEAL-READ-CLIENT-07 화면 build 에서 직접 부르지 않는다', () {
      // 호출은 readiness 적재 경로(forBusiness) 안에서만 일어난다.
      // [R2] 창구 이름(AlfitApi …getEmployerSealReadiness)도 같은 호출로 센다.
      final call = RegExp(r'callableGetEmployerSealReadiness|getEmployerSealReadiness\(');
      expect(call.hasMatch(_settings()), isFalse);
      expect(call.hasMatch(readRepoSource('lib/screens/business_admin/jobs_root_screen.dart')), isFalse);
      expect(call.allMatches(_resolver()).length, 1, reason: '호출 지점은 한 곳이다');
    });

    test('SEAL-READ-CLIENT-08 새 listener·polling 을 만들지 않았다', () {
      expect(_resolver().contains('Timer.periodic'), isFalse);
      expect(_resolver().contains('snapshots()'), isFalse);
    });
  });

  group('[R7-P4.4E.3B] 역할 회귀', () {
    test('SEAL-READ-CLIENT-04 SubAdmin 관리 화면에 편집 입구가 없다', () {
      final s = _settings();
      final i = s.indexOf('Widget _buildEmployerSealStatusCard');
      final j = s.indexOf('Widget _buildSealCard', i);
      final card = s.substring(i, j);
      for (final cta in ['_registerSeal', '_deleteSeal', '_callSaveSeal']) {
        expect(card.contains(cta), isFalse);
      }
    });

    test('SEAL-READ-CLIENT-05 BUSINESS_ADMIN 편집 흐름은 그대로다', () {
      final s = _settings();
      final i = s.indexOf('Widget _buildSealCard');
      final next = s.indexOf('\n  Future<void> _registerSeal', i);
      final card = s.substring(i, next > i ? next + 2000 : s.length);
      expect(card.contains('final sealBase64 = user?.sealBase64;'), isTrue);
      expect(card.contains('_registerSeal(context, user)'), isTrue);
      expect(card.contains('_deleteSeal(context, user)'), isTrue);
    });

    test('EMP-SEAL-READ-05 SubAdmin 개인 날인은 어떤 축도 열지 않는다', () {
      // 서버는 owner 문서만 보고, 클라이언트 판정도 owner 날인에서만 온다.
      final i = _cf().indexOf('async function employerSealPresent(');
      expect(_cf().substring(i, i + 700).contains('callerUid'), isFalse);
      expect(
          _resolver().contains('readinessMap.values.any((r) => r.hasEmployerSeal)'),
          isTrue);
    });

    test('EMP-SEAL-READ-11 callableSaveSeal 은 건드리지 않았다', () {
      final save = _handler(_cf(), 'callableSaveSeal');
      expect(save.contains('const uid = requireAuth(request);'), isTrue); // [R4-T2] 공용 장치(같은 uid)
      expect(save.contains('collection("users").doc(uid).update('), isTrue,
          reason: 'owner-target write API 로 넓히지 않았다');
    });
  });

  // ═══════════════════════════════════════════════════════════
  // [R7-P4.4E.3B.1] 소속만으로 열지 않는다
  // ═══════════════════════════════════════════════════════════
  group('[R7-P4.4E.3B.1] 권한 경계', () {
    test('EMP-SEAL-PERM-00 assertBizAdmin 은 소속까지만 본다', () {
      final i = cf.indexOf('async function assertBizAdmin');
      final gate = cf.substring(i, i + 2200);
      // 소속은 본다.
      for (final k in ['adminIds', 'ownerId']) {
        expect(gate.contains(k), isTrue);
      }
      // [server_299 §8 갱신] 하위 관리자 소속 판정이 공용 helper 로 옮겨졌다(인라인 4곳과 공유).
      //   assertBizAdmin 은 owner·adminIds 를 직접 보고, 하위 관리자는 srvIsCurrentSubAdminOf 를 부른다.
      //   그 helper 가 subAdminBusinessIds·subAdminOf 를 **후보**로 읽고(srvAssignedSubAdminBusinessIds),
      //   그 사업장의 현재 members 행이 있어야 통과시킨다.
      final hs = cf.indexOf('async function srvIsCurrentSubAdminOf(');
      expect(hs, greaterThan(-1));
      final sub = cf.substring(hs, cf.indexOf('\n}\n', hs));
      final ha = cf.indexOf('function srvAssignedSubAdminBusinessIds(');
      expect(ha, greaterThan(-1));
      final cand = cf.substring(ha, cf.indexOf('\n}\n', ha));
      expect(gate.contains('srvIsCurrentSubAdminOf(callerUid, businessId, callerData)'), isTrue);
      for (final k in ['subAdminBusinessIds', 'subAdminOf']) {
        expect(cand.contains(k), isTrue, reason: '$k 는 후보로 읽는다');
      }
      expect(sub.contains('collection("members").doc(uid).get()') && sub.contains('return m.exists;'), isTrue,
          reason: '후보만으로는 통과시키지 않는다 — 현재 멤버 행');
      expect(sub.contains('permissions'), isFalse);
      // 세부 권한은 보지 않는다 — 그래서 callable 쪽에 따로 둬야 한다.
      expect(gate.contains('canManageTo'), isFalse);
      expect(gate.contains('canManageContract'), isFalse);
      expect(gate.contains('permissions'), isFalse);
    });

    test('EMP-SEAL-PERM-01/04 owner·관리자는 통과, 역할 없으면 세부 권한을 본다', () {
      // [R6-T2 J01] 세부 권한 개념이 없는 쪽 = 사업장과의 **관계**(슈퍼관리자·owner·adminIds) — 역할 이름이 아니다.
      final g = File('functions/src/common/guard.ts').readAsStringSync();
      expect(g.contains('if (isSuperAdmin(callerData)) return {relation: "superAdmin", callerData, bizData, memberData: undefined};'), isTrue);
      expect(g.contains('if (bizData?.ownerId === callerUid) return "owner";'), isTrue);
      expect(g.contains('if (rel) return {relation: rel, callerData, bizData, memberData: undefined};'), isTrue);
    });

    test('EMP-SEAL-PERM-02/03 canManageTo 또는 canManageContract 면 통과', () {
      final flat = body.replaceAll(RegExp(r'\s+'), ' ');
      expect(flat.contains('anyPerm: ["canManageTo", "canManageContract"],'), isTrue,
          reason: '둘의 합집합 — 하나로 좁히면 한쪽 소비자가 막힌다');
      final g = File('functions/src/common/guard.ts').readAsStringSync();
      expect(g.contains('if (any.length > 0 && !any.some((p) => flags[p] === true)) {'), isTrue);
    });

    test('EMP-SEAL-PERM-05/06 둘 다 없으면 거부한다', () {
      // 근무만·급여만 가진 하위관리자는 이 값을 쓰는 화면이 없다.
      // [R6-T2 J01] 거절(permission-denied)은 공용 판정표 anyPerm 분기 — 문구는 이 callable 의 deniedMessage.
      expect(File('functions/src/common/guard.ts').readAsStringSync().contains(
          'throw new HttpsError("permission-denied", opts.deniedMessage ?? SRV_BIZ_PERM_DENIED[any[0]]);'), isTrue);
      expect(body.contains('deniedMessage: "공고 또는 계약 관리 권한이 필요합니다.",'), isTrue);
      expect(body.contains('canManageWorkers'), isFalse,
          reason: '쓸 일이 없는 권한으로 열지 않는다');
      expect(body.contains('canManageWage'), isFalse);
    });

    test('EMP-SEAL-PERM-07 권한은 그 사업장 member 문서에서 읽는다', () {
      // [R6-T2 J01] 공용 인가가 대상 사업장(businessId)의 members/{callerUid} 를 읽고 그 행의 permissions 로 판정한다.
      expect(body.contains('await authorizeBusiness(callerUid, businessId, {'), isTrue);
      final g = File('functions/src/common/guard.ts').readAsStringSync();
      expect(g.contains('const bizRef = db.collection("businesses").doc(businessId);'), isTrue);
      expect(g.contains('bizRef.collection("members").doc(callerUid).get(),'), isTrue,
          reason: '다른 사업장 권한으로 통과할 수 없다');
      expect(g.contains('const flags = (docs.memberData?.permissions as Record<string, boolean> | undefined) ?? {};'), isTrue);
    });

    test('EMP-SEAL-PERM-09 거부에도 내부 정보가 없다', () {
      final code = body
          .split('\n')
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      // 거부 메시지는 무엇이 필요한지만 말한다.
      expect(code.contains('"공고 또는 계약 관리 권한이 필요합니다."'), isTrue);
      expect(code.contains('sealBase64'), isFalse);
      expect(code.contains('ownerId'), isFalse);
      // 권한 목록·membership 세부를 돌려주지 않는다.
      expect(code.contains('return {employerSealReady: ready};'), isTrue);
      expect(code.contains('perms}'), isFalse);
    });

    test('EMP-SEAL-PERM-10 전역 assertBizAdmin semantics 는 그대로다', () {
      // 다른 CF 소비자가 많아 전역 계약을 바꾸지 않았다 — gate 는 이 callable
      // 안에만 있다.
      expect('permissions as Record<string, boolean>'.allMatches(cf).length,
          greaterThan(1),
          reason: '기존 CF 들이 쓰던 같은 패턴을 그대로 썼다');
      // [server_299 · AUD-9 T1 갱신] assertBizAdmin 은 이제 하위 관리자에게 그 사업장의
      //   **현재 멤버 행 존재**를 요구한다(해제와 경합해 되살아난 users 배정 차단). 그래도
      //   capability(permissions) 판정은 여전히 이 callable 안에만 있다 — 전역 gate 는
      //   멤버 행의 권한 필드를 보지 않는다. 그 계약을 고정한다.
      //   [server_299 §8] 그 판정은 공용 helper srvIsCurrentSubAdminOf 로 모였다(인라인 판정 4곳과 공유).
      final i = cf.indexOf('async function assertBizAdmin');
      final j = cf.indexOf('\n}\n', i);
      final body = cf.substring(i, j);
      expect(body.contains('srvIsCurrentSubAdminOf(callerUid, businessId, callerData)'), isTrue,
          reason: '하위 관리자는 현재 멤버 행이 있어야 한다(공용 판정)');
      expect(body.contains('permissions'), isFalse,
          reason: '전역 gate 는 capability 를 보지 않는다');
      final h = cf.indexOf('async function srvIsCurrentSubAdminOf(');
      expect(h, greaterThan(-1));
      final helper = cf.substring(h, cf.indexOf('\n}\n', h));
      expect(helper.contains('collection("members").doc(uid).get()'), isTrue,
          reason: '판정 근거는 멤버 행 존재');
      expect(helper.contains('permissions'), isFalse,
          reason: '공용 판정도 capability 를 보지 않는다');
    });

    test('EMP-SEAL-PERM-11 Home 준비 카드는 하위관리자 소비자가 아니다', () {
      final home =
          readRepoSource('lib/screens/business_admin/business_admin_home_screen.dart');
      final i = home.indexOf('Widget _buildPostingSetupCard');
      expect(i, greaterThan(-1));
      expect(
          home
              .substring(i, i + 400)
              .contains('!AdminPermissions.of(context, listen: false).isOwner'),
          isTrue,
          // [DECIDE1 PM-1] 부정 역할 → isOwner(사장만 · SA·미로드도 닫힘) — 하위관리자 비소비자 계약 그대로.
          reason: '그래서 권한 합집합에 Home 을 넣지 않았다');
    });
  });
}
