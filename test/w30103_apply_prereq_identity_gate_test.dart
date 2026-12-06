// [W301-03 / U10 · 판정302 §3 · 12-05] 지원 준비 화면 — 서버가 보는 신원 조건을 화면도 본다.
//   예전: 화면 버튼은 카드 4/3항목만 셌다 → 본인인증(PASS) 기록 없는 내국인 계정·국적 미분류 계정에서도 '지원하기'가 켜졌고
//   서버가 '설정 > 본인인증에서 완료'(없는 메뉴)로 거절했다.
//   PIG-01 canonical 판정: PASS 없는 내국인 거절 · 외국인 면제 · 미분류(신분증 있음) 거절 · 정상 통과
//   PIG-02 화면 버튼 = canonical 판정 · 카드 밖 조건은 배너 · 없는 메뉴 안내 0(앱·서버)
//   PIG-03 공고 상세 사유도 같은 자리(신분증 뒤)에서 미분류를 말한다
import 'dart:io';

import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/screens/user/apply_prerequisites_screen.dart';
import 'package:flutter_test/flutter_test.dart';

UserModel _u({DateTime? pass, String? nationality, String? foreignFp}) => UserModel(
      uid: 'w1',
      username: 'w1',
      name: '근로자',
      email: 'w1@alfit.local',
      role: UserRole.USER,
      createdAt: DateTime(2026, 1, 1),
      passVerifiedAt: pass,
      nationalityStatus: nationality,
      foreignIdentityFingerprint: foreignFp,
      idCardImagePath: 'users/w1/id.jpg',
      isIdVerified: true,
      bankName: '은행',
      accountNumber: '000',
      accountHolder: '근로자',
      bankbookImagePath: 'users/w1/bankbook.jpg',
    );

void main() {
  test('PIG-01 canonical 판정 — PASS · 국적 분류', () {
    final ok = DateTime(2026, 1, 2);
    expect(meetsApplyPrerequisites(_u(pass: ok, nationality: 'domestic'), isFlexType: true), isTrue);
    expect(meetsApplyPrerequisites(_u(pass: null, nationality: 'domestic'), isFlexType: false), isFalse);
    expect(meetsApplyPrerequisites(_u(pass: null, nationality: 'foreign'), isFlexType: false), isTrue);
    expect(meetsApplyPrerequisites(_u(pass: null, foreignFp: 'fp'), isFlexType: false), isTrue);
    expect(meetsApplyPrerequisites(_u(pass: ok, nationality: 'unknown'), isFlexType: false), isFalse);
  });

  test('PIG-02 화면 버튼 = canonical · 배너 · 없는 메뉴 안내 0', () {
    final s = File('lib/screens/user/apply_prerequisites_screen.dart').readAsStringSync();
    final i = s.indexOf('bool get _allPrerequisitesMet {');
    final body = s.substring(i, s.indexOf('\n  }', i));
    expect(body.contains('meetsApplyPrerequisites(u, isFlexType: widget.isFlexType, taxStatus: _taxStatus)'), isTrue); // [12-06 감사5 D5-05] 호출자와 같은 세무 상태
    expect(s.contains('] else if (_identityGap != null) ...['), isTrue);
    expect(s.contains('message: _identityGap!'), isTrue);
    expect(s.contains("'가입 때 본인인증 기록이 없는 계정이라 지원할 수 없어요.'"), isTrue);
    final server = File('functions/src/application/apply_to.ts').readAsStringSync();
    expect(server.contains('"본인인증 기록이 없는 계정이라 지원할 수 없습니다."'), isTrue);
    for (final f in ['functions/src/application/apply_to.ts', 'lib/screens/user/apply_prerequisites_screen.dart']) {
      expect(File(f).readAsStringSync().contains('설정 > 본인인증'), isFalse, reason: f);
    }
  });

  test('PIG-03 공고 상세 사유 — 신분증 뒤 미분류', () {
    final s = File('lib/screens/common/job_posting_screen.dart').readAsStringSync();
    final a = s.indexOf("newReason = '신분증 등록이 필요합니다';");
    final b = s.indexOf('} else if (user.isNationalityUnconfirmed) {');
    final c = s.indexOf("newReason = '신분증 인증이 필요합니다';");
    expect(a > 0 && b > a && c > b, isTrue);
  });
}
