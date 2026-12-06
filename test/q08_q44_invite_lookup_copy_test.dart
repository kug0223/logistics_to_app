// [Q08 · Q44 · 판정302 §3 · 12-05] 초대 전화 검색 — 지키지 못할 약속 0 · 여러 계정 ≠ 미가입.
//   IL-01 미가입 창: '문자 발송'·'준비 중' 0 · 다시 검색 안내 · 확인 버튼 하나
//   IL-02 서비스: 서버 reason AMBIGUOUS → PhoneLookupAmbiguous(미가입 null 과 구분) · 일반 오류 catch 보다 먼저 rethrow
//   IL-03 두 검색 화면(초대 대화상자 · 멤버 관리)이 일반 catch 앞에서 같은 문구로 안내
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/services/member_service.dart';

void main() {
  String src(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');
  final dialog = src('lib/screens/business_admin/dialogs/invite_worker_dialog.dart');
  final svc = src('lib/services/member_service.dart');
  final cards = src('lib/screens/business_admin/member_management_cards.dart');

  test('IL-01 미가입 창 — 지키지 못할 약속 0', () {
    final i = dialog.indexOf('void _showNotFoundDialog() {');
    final body = dialog.substring(i, dialog.indexOf('\n  }\n', i));
    expect(body.contains('문자 발송'), isFalse);
    expect(body.contains('준비 중'), isFalse);
    expect(body.contains('TODO'), isFalse);
    expect(body.contains('같은 번호로 다시 검색해 주세요'), isTrue);
    expect('TextButton('.allMatches(body).length, 1);
  });

  test('IL-02 서비스 — AMBIGUOUS 는 따로 던진다', () {
    expect(svc.contains("if (data['reason'] == 'AMBIGUOUS') throw const PhoneLookupAmbiguous();"), isTrue);
    final iOn = svc.indexOf('} on PhoneLookupAmbiguous {\n      rethrow;');
    final iCatch = svc.indexOf("debugPrint('전화번호 검색 실패: \$e');");
    expect(iOn, greaterThan(-1));
    expect(iOn, lessThan(iCatch));
    expect(PhoneLookupAmbiguous.message.contains('여러 개'), isTrue);
  });

  test('IL-03 두 검색 화면이 같은 문구', () {
    for (final (name, s) in [('dialog', dialog), ('cards', cards)]) {
      final iOn = s.indexOf('} on PhoneLookupAmbiguous {');
      expect(iOn, greaterThan(-1), reason: name);
      expect(s.indexOf('ToastHelper.showError(PhoneLookupAmbiguous.message)', iOn), greaterThan(iOn), reason: name);
      final iCatch = s.indexOf('} catch (e) {', iOn - 400);
      expect(iCatch, greaterThan(iOn), reason: '$name: 일반 catch 보다 앞');
    }
  });
}
