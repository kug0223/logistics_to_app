// [R6-C2 · 2026-12-05] J16 나머지 · J17 소비부 확인.
//   · J16-C1 실제 전송 뒤 결과 모름 = 표준 집합 하나(serverOutcomeUnknownCodes · aborted · unknown 포함) —
//            화면별 집합 0(작업 지원자 일괄 계약 · 약관 발행 · 확정 오류 문구 · 장기 퇴사 요청).
//   · J16-C2 전송 전 offline = 결과 앎(처리 안 됨) · 시간 초과(TimeoutException) = 결과 모름 · 서버 확정 거절 = 결과 앎.
//   · J16-C3 확정 오류: aborted(경합) · deadline = 다시 읽기(결과 모름) · 확정 거절 = 다시 읽지 않음(자동 재시도 0).
//   · J17-C1 소비부: 계약 관리 · 관리자 홈 · 공고 컨트롤러는 ReadBundleSessionChanged 면 상태·토스트·마감 쓰기 0(원문 대조).
import 'dart:async';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/utils/approve_review_error_message.dart';
import 'package:ALfit/utils/network_checker.dart';
import 'package:ALfit/utils/server_reject_codes.dart';

String _src(String p) => File(p).readAsStringSync();

void main() {
  group('J16-C1 표준 결과 모름 집합 하나', () {
    test('표준 집합 = 시간 초과·연결·내부·불명·취소·경합', () {
      expect(serverOutcomeUnknownCodes,
          {'deadline-exceeded', 'unavailable', 'internal', 'unknown', 'cancelled', 'aborted'});
    });
    for (final (path, needle) in const [
      ('lib/screens/business_admin/dialogs/work_applicants_dialog.dart',
          'const Set<String> _indeterminateCfCodes = serverOutcomeUnknownCodes;'),
      ('lib/screens/super_admin/legal_terms_management_screen.dart', 'const _uncertainCodes = serverOutcomeUnknownCodes;'),
      ('lib/utils/approve_review_error_message.dart',
          'static const Set<String> _uncertainCodes = serverOutcomeUnknownCodes;'),
      ('lib/widgets/dialogs/long_term_work_management_dialog.dart', 'serverOutcomeUnknownCodes.contains(e.code)'),
      ('lib/screens/business_admin/dialogs/day_applicants_dialog_actions.dart',
          'serverOutcomeUnknownCodes.contains(code)'),
    ]) {
      test('$path — 표준 집합 사용 · 화면별 문자열 집합 0', () {
        final s = _src(path);
        expect(s.contains(needle), isTrue);
        expect(RegExp(r"\{\s*'deadline-exceeded'").hasMatch(s), isFalse);
        expect(RegExp(r'\{\s*ApiCode\.deadlineExceeded').hasMatch(s), isFalse);
      });
    }
  });

  group('J16-C2 전송 전 · 뒤 구분', () {
    test('offline(보내기 전 막음) = 결과 앎 · TimeoutException = 결과 모름', () {
      expect(classifyApiError(const NetworkOfflineException('오프라인')).outcomeUnknown, isFalse);
      expect(classifyApiError(TimeoutException('t')).outcomeUnknown, isTrue);
    });
    test('서버 확정 거절(invalid-argument · failed-precondition · permission-denied) = 결과 앎 · aborted = 모름', () {
      for (final c in ['invalid-argument', 'failed-precondition', 'permission-denied', 'not-found']) {
        expect(apiErrorOf(code: c).outcomeUnknown, isFalse, reason: c);
      }
      for (final c in serverOutcomeUnknownCodes) {
        expect(apiErrorOf(code: c).outcomeUnknown, isTrue, reason: c);
      }
    });
  });

  group('J16-C3 확정 오류 문구 — 결과 모름은 다시 읽기', () {
    test('aborted · deadline-exceeded · unknown → reload(상태 재조회 · 자동 재시도 0)', () {
      for (final c in ['aborted', 'deadline-exceeded', 'unknown', 'unavailable']) {
        final r = ApproveReviewError.of(FirebaseFunctionsException(code: c, message: 'x'), canSetUp: false);
        expect(r.reload, isTrue, reason: c);
        expect(r.message, ApproveReviewError.genericText, reason: c);
      }
    });
    test('invalid-argument(서버 확정 거절) → reload 0', () {
      final r = ApproveReviewError.of(FirebaseFunctionsException(code: 'invalid-argument', message: 'x'), canSetUp: false);
      expect(r.reload, isFalse);
    });
  });

  group('J17-C1 소비부 — 세션 바뀐 읽기 응답', () {
    test('관리자 홈 섹션 catch 6 + 사업장별 catch 1 — 상태·토스트 전에 끝난다', () {
      final s = _src('lib/screens/business_admin/business_admin_home_screen.dart');
      expect('if (e is ReadBundleSessionChanged) return;'.allMatches(s).length, 6);
      expect(s.contains('if (e is ReadBundleSessionChanged) rethrow;'), isTrue);
      // 가드는 각 catch 의 첫 줄 — 토스트·setState 보다 앞
      final biz = s.indexOf("debugPrint('❌ 사업장 조회 실패: \$e');");
      expect(s.lastIndexOf('if (e is ReadBundleSessionChanged) return;', biz), greaterThan(s.lastIndexOf('} catch (e) {', biz)));
    });
    test('계약 관리 — 목록·미발송 실패 상태/토스트 전에 끝난다', () {
      final s = _src('lib/screens/business_admin/admin_contract_management_screen.dart');
      final list = s.indexOf("ToastHelper.showError('계약서 목록을 불러오는데 실패했습니다.');");
      expect(s.lastIndexOf('if (e is ReadBundleSessionChanged) return;', list), greaterThan(0));
      final unsent = s.indexOf('_unsentLoadFailed = true);');
      expect(s.lastIndexOf('if (e is ReadBundleSessionChanged) return;', unsent), greaterThan(list));
    });
    test('공고 컨트롤러 — 세션 변경은 _loadError 0 · 마감 쓰기 0', () {
      final s = _src('lib/controllers/workforce_controller.dart');
      final on = s.indexOf('} on ReadBundleSessionChanged catch (e) {');
      expect(on, greaterThan(0));
      final body = s.substring(on, s.indexOf('} catch (e) {', on));
      expect(body.contains('_loadError ='), isFalse);
      expect(body.contains('_sessionDropped = true;'), isTrue);
      expect(s.contains('if (_sessionDropped) return;'), isTrue);
    });
  });
}
