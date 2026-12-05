// [R6-T1b J44 · 2026-12-04] contactPhone — 읽기·우선순위·copy·직렬화 유지 · 클라이언트 갱신 차단 유지.
//   운영 갱신 callable 은 삭제됐지만(A0) 필드·모델 경로는 구 데이터 호환으로 남는다(필드/rules 쓰기 경계 변경 0).
import 'dart:io';

import 'package:ALfit/models/core/user_model.dart';
import 'package:flutter_test/flutter_test.dart';

UserModel _u({String? phone, String? authPhone, String? contactPhone}) => UserModel(
      uid: 'u1',
      username: 'u1',
      name: '근로자',
      email: 'u1@test.local',
      role: UserRole.USER,
      phone: phone,
      authPhone: authPhone,
      contactPhone: contactPhone,
    );

void main() {
  test('J44-1 effectivePhone 우선순위 — contactPhone > authPhone > phone · 모두 없으면 null', () {
    expect(_u(phone: 'p', authPhone: 'a', contactPhone: 'c').effectivePhone, 'c');
    expect(_u(phone: 'p', authPhone: 'a').effectivePhone, 'a');
    expect(_u(phone: 'p').effectivePhone, 'p');
    expect(_u().effectivePhone, isNull);
  });

  test('J44-2 copyWith 보존 · toMap/fromMap 왕복', () {
    final u = _u(phone: 'p', authPhone: 'a', contactPhone: 'c');
    expect(u.copyWith(name: 'x').contactPhone, 'c');
    final m = u.toMap();
    expect(m['contactPhone'], 'c');
    final back = UserModel.fromMap(m, 'u1');
    expect(back.contactPhone, 'c');
    expect(back.authPhone, 'a');
    expect(back.effectivePhone, 'c');
    expect(UserModel.fromMap(_u(authPhone: 'a').toMap(), 'u1').effectivePhone, 'a');
  });

  test('J44-3 클라이언트 갱신 차단 유지 — UserFirestore 보호 목록에 contactPhone', () {
    final src = File('lib/services/firestore/user_firestore.dart').readAsStringSync();
    final at = src.indexOf('static const _protectedUserFields = {');
    expect(at, greaterThan(-1));
    final set = src.substring(at, src.indexOf('};', at));
    expect(set.contains("'contactPhone'"), isTrue);
    expect(set.contains("'authPhone'"), isTrue);
  });
}
