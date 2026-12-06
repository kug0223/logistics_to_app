// [12-06 감사10] 슈퍼관리자 — 화면이 서버 계약과 같은 말을 하는가.
//   SA-1 A10-02 차단 결과 = 서버 관계 정리(sanctionCleanup) 그대로 · 일부 실패는 경고 · 확인창이 대기·초대 종료를 말한다
//   SA-2 A10-03 관리 동작 결과 모름(시간 초과 포함) = '실패' 단정 0 · 다시 읽기 · 앱 한도 = 서버 한도
//   SA-3 A10-01 노쇼 제한 해제 결론 = RestrictionPolicy(유한 제한만 남으면 로그인은 됨)
//   SA-4 A10-05 잘린 목록(500)에서 못 찾음 ≠ 없음
//   SA-5 A10-06..09 슈퍼관리자 화면 실패 문구에 예외 원문·서버 원문 직접 붙이기 0
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/screens/super_admin/all_users_screen.dart' show blacklistOutcomeMessage;
import 'package:ALfit/utils/network_checker.dart';
import 'package:ALfit/utils/server_reject_codes.dart';

String _read(String p) => File(p).readAsStringSync();

void main() {
  test('SA-1 차단 결과 문구 = 서버 관계 정리', () {
    final ok = blacklistOutcomeMessage({'terminated': 2, 'skipped': 0, 'failed': 0, 'notifiedBusinesses': 1});
    expect(ok.partial, isFalse);
    expect(ok.message, contains('대기 지원·초대 2건 종료'));
    expect(ok.message, contains('사업장 1곳에 알림'));
    final part = blacklistOutcomeMessage({'terminated': 1, 'failed': 3, 'notifiedBusinesses': 0});
    expect(part.partial, isTrue);
    expect(part.message, contains('정리하지 못한 항목 3건'));
    final none = blacklistOutcomeMessage(null);
    expect(none, (message: '계정 이용을 차단했어요', partial: false));
    final src = _read('lib/screens/super_admin/all_users_screen.dart');
    expect(src, contains("blacklistOutcomeMessage(res['sanctionCleanup'])"));
    expect(src, contains('대기 중인 지원과 받은 초대는 종료되고'));
    // 서버가 실제로 그 정리를 하고 결과를 돌려준다.
    final srv = _read('functions/src/business/blacklist.ts');
    expect(srv, contains('return {success: true, sanctionCleanup};'));
    expect(srv, contains('const out = {terminated: 0, skipped: 0, failed: 0, notifiedBusinesses: 0};'));
  });

  test('SA-2 관리 동작 결과 모름 = 다시 읽기 · 한도 = 서버', () {
    FirebaseFunctionsException fx(String code, [String m = '']) => FirebaseFunctionsException(code: code, message: m);
    for (final c in serverOutcomeUnknownCodes) {
      expect(adminActionFailureMessage(fx(c, 'x'), fallback: 'F'), actionOutcomeUnknownReloadedMessage, reason: c);
      expect(actionOutcomeUnknown(fx(c)), isTrue, reason: c);
    }
    expect(actionOutcomeUnknown(StateError('x')), isTrue, reason: '모르는 예외 = 결과 모름');
    expect(actionOutcomeUnknown(const NetworkOfflineException('오프라인')), isFalse, reason: '보내기 전 = 안 보냄');
    expect(adminActionFailureMessage(fx('failed-precondition', 'businessId가 필요합니다.'), fallback: 'F'), 'F', reason: '개발 문장 거르기');
    expect(adminActionFailureMessage(fx('failed-precondition', '운영이 중지된 사업장입니다.'), fallback: 'F'), '운영이 중지된 사업장입니다.');
    final s = _read('lib/screens/super_admin/all_businesses_screen.dart');
    expect(RegExp(r'_showManageFailure\(e').allMatches(s).length, 3, reason: '승인·비활성·재활성 한 벌');
    expect(s, contains('if (reloadOnReject || actionOutcomeUnknown(e)) unawaited(_loadAllBusinesses());'));
    expect(s, contains('_api.manageBusiness(data, _opts60)'));
    expect(s, contains("res['returnedToPending'] == true"));
    final closure = _read('functions/src/business/closure.ts');
    expect(closure, contains('maxInstances: 20, timeoutSeconds: 60},'));
    expect(closure, contains('return {success: true, alreadyDeactivated: true};'));
  });

  test('SA-3 노쇼 제한 해제 결론 = RestrictionPolicy', () {
    final s = _read('lib/screens/super_admin/all_users_screen.dart');
    expect(s, contains('RestrictionPolicy.blocksLogin(base, r!.baseSource)'));
    expect(s, contains("'해제 뒤 로그인은 되지만, 제한이 끝날 때까지 \${RestrictionPolicy.blockedLine}'"));
    expect(s, contains('bool _isPermanentInstant(DateTime t) => RestrictionPolicy.isPermanent(t);'));
    expect(s, isNot(contains("remain.isNotEmpty ? '해제 뒤에도 로그인·지원이 제한돼요.'")));
  });

  test('SA-4 잘린 목록에서 못 찾음 ≠ 없음', () {
    final s = _read('lib/screens/super_admin/all_users_screen.dart');
    final i = s.indexOf("if (_users.length >= _serverListCap) {\n      return AppEmptyState(".replaceAll('\n', s.contains('\r\n') ? '\r\n' : '\n'));
    expect(i, greaterThan(0));
    expect(s.substring(i, i + 300), contains('안에서는 찾지 못했어요'));
  });

  test('SA-5 슈퍼관리자 화면 실패 문구 원문 0', () {
    final bad = <String>[];
    final raw = RegExp(r'''(ToastHelper\.show\w+\(|_failMessage\s*=|errorMsg\s*=|_resultText\s*=)[^;]*(\$e\b|\$\{e\}|\be\.message\b|\$\{e\.message\})''');
    for (final f in Directory('lib/screens/super_admin').listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final src = f.readAsStringSync();
      for (final m in raw.allMatches(src)) {
        bad.add('${f.path}: ${m[0]!.split('\n').first}');
      }
    }
    expect(bad, isEmpty);
  });
}
