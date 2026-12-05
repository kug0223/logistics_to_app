// [A4 ERR 재발 방지 · 2026-12-03] 오류를 빈 값으로 바꾸는 옛 꼴 · 오류 코드 문자열 직접 비교를 막는다.
//
//   규칙(판정은 tools/arch/error_scan.dart — 전수 목록 a4/inv_catch.tsv 와 같은 분류기):
//     err_to_empty      — catch/catchError/onError 가 서버·DB 읽기 실패를 빈 목록·0·false·null 로 돌려주거나(return_empty ·
//                         handler_empty · fallthrough) 화면 자료를 빈 값으로 덮거나(assign_empty) 화면 불러오기가 로그만 남김
//                         (silent_load). 재던짐 · 결과형 · 쓰기 실패 신호 · 동기 파싱(tryFromMap 꼴) · 로컬 기능 · 토스트 ·
//                         오류 상태 표시는 제외(CLAUDE.md '잘못 탐지되기 쉬운 패턴').
//     error_code_string — 'permission-denied' 같은 Firebase 오류 코드 · 'TOO_MANY_DATES' 같은 서버 사유 코드를 문자열로
//                         비교하는 줄(분류의 집 lib/api/api_error_classifier.dart · api_reason.dart · api_result.dart ·
//                         widgets/common/api_error_view.dart 제외). 대신 ApiError.kind · ApiError.hasReason(ApiReason.x).
//
//   기준선 모드: 현재 위반을 test/arch/baselines/error_handling.T1.txt + error_handling.T2.txt(트랙별 · `규칙|파일|개수`)를 합친 값과 **정확히** 비교한다
//     (장치 test/arch/support/arch_baseline.dart · judgment-pending 표식 · 엄격 범위 포함 · R0-T2).
//     · 새 위반(새 파일 · 개수 증가) → 실패.  · 줄었는데 기준선에 남음 → 실패(기준선을 줄인다).
//   ③에서 도메인마다 결과형(ApiResult)으로 옮겨 0 이 되면 줄을 지운다. 빈 기준선 = 엄격 모드.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/arch_baseline.dart';

import '../../tools/arch/error_scan.dart';

/// 한 파일의 위반 지점 — errorRuleCounts 와 같은 판정(err_to_empty = catch 줄 · error_code_string = 비교 줄).
List<ArchSite> scanSites(String path, String src) => [
      for (final c in scanCatches(path, src))
        if (c.category == 'a') ArchSite('err_to_empty', c.line),
      if (!errorHomeFiles.contains(path))
        for (final c in scanCodeCompares(path, src)) ArchSite('error_code_string', c.line),
    ];

ArchFileScan scanFileSites(String path, String src) => scanWithSites(src, scanSites(path, src));


String _sub(String path, String src) => scanCatches(path, src).map((c) => '${c.category}.${c.sub}').join(',');

void main() {
  group('[A4-ARCH] 오류 처리 구조 시험(기준선 모드)', () {
    test('ARCH-0a 검출기 — 오류 → 빈 값(양성)', () {
      const src = r'''
class S {
  Future<List<int>> getItems() async {
    try {
      return await _svc.load();
    } catch (e) {
      debugPrint('실패 $e');
      return [];
    }
  }
  Future<int> countAll() async {
    try { return await _api.count(); } catch (_) { return 0; }
  }
  Future<UserModel?> getUser(String id) async {
    try { return await _firestore.doc(id).get(); } on FirebaseException catch (e) { return null; }
  }
  Future<Map<String, int>> fetchMap() async {
    final out = <String, int>{};
    try {
      out = await _service.fetch();
    } catch (e) {
      debugPrint('$e');
    }
    return out;
  }
  Future<void> _loadData() async {
    try {
      final r = await _service.getAll();
      setState(() => _items = r);
    } catch (e) {
      debugPrint('$e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
  void _reload() {
    _service.list().catchError((Object e) => <int>[]);
  }
}
''';
      expect(_sub('lib/screens/x_screen.dart', src),
          'a.return_empty,a.return_empty,a.return_empty,a.fallthrough,a.silent_load,a.handler_empty');
      expect(errorRuleCounts('lib/screens/x_screen.dart', src), {'err_to_empty': 6});
    });

    test('ARCH-0b 검출기 — 안전 꼴(음성 · CLAUDE.md 안전 패턴)', () {
      const src = r'''
class S {
  // 재던짐
  Future<List<int>> a() async { try { return await _svc.load(); } catch (e) { debugPrint('$e'); rethrow; } }
  // 사용자에게 오류 표시(Future.wait 바깥 catch 롤백)
  Future<void> b() async {
    try {
      final r = await Future.wait([_svc.x(), _svc.y()]);
      setState(() => _r = r);
    } catch (e) { if (mounted) ToastHelper.showError('불러오지 못했어요'); }
  }
  // 화면 오류 상태
  Future<void> c() async { try { _d = await _svc.load(); } catch (e) { setState(() => _loadError = true); } }
  // 동기 파싱(tryFromMap 꼴) — await 없음
  static M? tryFromMap(Map m) { try { return M.fromMap(m); } catch (e) { debugPrint('$e'); return null; } }
  // 쓰기 실패 신호(호출부가 실패를 안다)
  Future<bool> saveThing() async { try { await _svc.save(); return true; } catch (e) { return false; } }
  // 결과형(종류 보존)
  Future<TOLookup> getTO() async { try { return TOLookup.found(await _svc.get()); } catch (e) { return const TOLookup.failed(); } }
  Future<ApiResult<int>> r() => ApiResult.guard(() => _svc.count());
  // 로컬 기능(캐시·기기)
  Future<String?> readCache() async { try { return (await SharedPreferences.getInstance()).getString('k'); } catch (_) { return null; } }
  // 주석 안의 꼴은 무시: } catch (e) { return []; }
}
''';
      final subs = _sub('lib/screens/x_screen.dart', src).split(',');
      expect(subs.where((s) => s.startsWith('a.')), isEmpty, reason: subs.join(','));
      expect(errorRuleCounts('lib/screens/x_screen.dart', src), isEmpty);
    });

    test('ARCH-0e 검출기 — err-ok: 사유 표식(같은 줄 · 바로 윗줄 주석) = 승인 예외 c.marked_ok · 빈 사유·떨어진 표식·문자열은 표식 아님(R6-B J14)', () {
      const marked = r'''
class S {
  Future<int?> a() async {
    try { return await _svc.count(); } catch (e) { // err-ok: J14 확인 불가 = null 보존(소비부 '확인 불가')
      return null;
    }
  }
  Future<int?> b() async {
    try {
      return await _svc.count();
      // err-ok: J14 선택 필드 — 그 칸만 '확인 불가'
    } catch (e) {
      return null;
    }
  }
}
''';
      expect(_sub('lib/services/x_service.dart', marked), 'c.marked_ok,c.marked_ok');
      expect(errorRuleCounts('lib/services/x_service.dart', marked), isEmpty);
      // 변이: 사유 없음 · 표식과 catch 사이에 코드 줄 · 문자열 안 표식 → 그대로 a
      const unmarked = r'''
class S {
  Future<int?> a() async {
    try { return await _svc.count(); } catch (e) { // err-ok:
      return null;
    }
  }
  Future<int?> b() async {
    // err-ok: J14 떨어진 표식
    final x = 1;
    try { return await _svc.count(); } catch (e) { return null; }
  }
  Future<int?> c() async {
    try { return await _svc.count('// err-ok: 문자열'); } catch (e) { return null; }
  }
}
''';
      expect(errorRuleCounts('lib/services/x_service.dart', unmarked), {'err_to_empty': 3});
    });

    test('ARCH-0d 검출기 — 실패 경로 안 정리용 빈 catch 는 오류 → 빈 값이 아니다(음성) · 해제가 아닌 읽기면 그대로 양성(변이)', () {
      // [R5-T1] beacon_helper 꼴: 바깥 실패 처리 안에서 스캔 해제 실패만 묻고, 실패 신호(null)는 바깥 흐름이 돌려준다.
      const clean = r'''
class S {
  static Future<bool?> isNear() async {
    bool? found;
    try {
      found = await _svc.scan();
    } catch (e) {
      debugPrint('$e');
      try { await FlutterBluePlus.stopScan(); } catch (_) {}
      return null;
    }
    return found;
  }
  Future<int?> readCount() async { try { await _sub.cancel(); await _ctrl.close(); } catch (_) {} return null; }
}
''';
      final subs = _sub('lib/utils/x_helper.dart', clean).split(',');
      expect(subs.where((s) => s.startsWith('a.')), isEmpty, reason: subs.join(','));
      expect(subs.where((s) => s == 'd.cleanup').length, 2, reason: subs.join(','));
      expect(errorRuleCounts('lib/utils/x_helper.dart', clean), isEmpty);
      // 변이: 정리 대신 읽기(load)를 묻고 null 로 흘러가면 여전히 오류 → 빈 값이다.
      final mutated = clean
          .replaceFirst('await FlutterBluePlus.stopScan();', 'await _svc.loadCount();')
          .replaceFirst('await _sub.cancel(); await _ctrl.close();', 'await _svc.load();');
      expect(errorRuleCounts('lib/utils/x_helper.dart', mutated), {'err_to_empty': 2});
    });

    test('ARCH-0c 검출기 — 오류 코드 문자열 비교', () {
      const src = r'''
void f(Object e) {
  if (e is FirebaseFunctionsException && e.code == 'permission-denied') {}
  final d = e.details;
  if (d is Map && d['code'] == 'TOO_MANY_DATES') {}
  switch (e.code) {
    case 'not-found':
      break;
  }
  const s = {
    'deadline-exceeded',
    'unavailable',
  };
  // e.code == 'not-found' 는 주석
  final status = 'unknown'; // 도메인 값은 코드 비교가 아니다
  if (to.closedReasonCode == 'TIME_EXPIRED') {} // 도메인 상태 사유
  if (lang.languageCode == 'ko') {}
}
''';
      final hits = scanCodeCompares('lib/screens/x.dart', src).map((c) => '${c.line}:${c.code}').toList();
      expect(hits, ['2:permission-denied', '4:TOO_MANY_DATES', '6:not-found', '10:deadline-exceeded', '11:unavailable']);
      expect(errorRuleCounts('lib/api/api_error_classifier.dart', src), isEmpty, reason: '분류의 집은 제외');
    });

    registerArchBaselineTests(
      name: 'error_handling',
      scanFile: scanFileSites,
      sites: scanSites,
      reference: errorRuleCounts,
      fixHint: '실패는 ApiResult.guard/AlfitApi 의 result 로 받아 ApiErrorView 로 보이고, 코드 비교는 ApiError.kind · hasReason(ApiReason.x) 로',
    );

    test('ARCH-2 분류의 집 파일이 있다', () {
      for (final f in errorHomeFiles) {
        expect(File(f).existsSync(), isTrue, reason: f);
      }
    });
  });
}
