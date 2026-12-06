// [P-제한A · 판정302 §2-1 · 대표 결정 12-01 · 12-05] 이용 제한 A — 앱 쪽 구조 시험.
//
//   RA-P* : RestrictionPolicy 판정(정각 해제 · KST 9999 경계 · source=permanent).
//   RA-L* : 로그인 3 경로(아이디 signIn · 카카오 custom token · 자동 복원)가 같은 함수로 판정 — 유한 허용 · 영구 거절.
//   RA-H* : 홈 제한 카드 — 유한이면 KST 끝 시각 + 막히는 일 + 그대로 되는 일 · 끝났으면 높이 0.
//   RA-C* : 안내 문구 정렬 — 서버와 다른 옛 문장('확정 근무도 출근 체크 불가' · '새로 로그인할 수도 없어요') 재유입 0.

import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/services/auth/login_gate.dart';
import 'package:ALfit/services/auth/restriction_policy.dart';
import 'package:ALfit/widgets/home/restriction_notice_card.dart';

void main() {
  final now = DateTime.utc(2026, 12, 5, 3); // KST 12:00
  final perm = DateTime.utc(9998, 12, 31, 15); // KST 9999-01-01 00:00

  group('RA-P 판정', () {
    test('RA-P1 정각 해제 · 1ms 전은 제한 중', () {
      expect(RestrictionPolicy.isActive(now, now: now), isFalse);
      expect(RestrictionPolicy.isActive(now.add(const Duration(milliseconds: 1)), now: now), isTrue);
      expect(RestrictionPolicy.isActive(null, now: now), isFalse);
    });
    test('RA-P2 영구 = KST 9999-01-01 이후 또는 source=permanent', () {
      expect(RestrictionPolicy.isPermanent(perm), isTrue);
      expect(RestrictionPolicy.isPermanent(perm.subtract(const Duration(milliseconds: 1))), isFalse);
      expect(RestrictionPolicy.isPermanent(now.add(const Duration(days: 1)), 'permanent'), isTrue);
      expect(RestrictionPolicy.isPermanent(now.add(const Duration(days: 1)), 'auto'), isFalse);
    });
    test('RA-P3 로그인 차단은 영구만', () {
      final day = now.add(const Duration(days: 1));
      expect(RestrictionPolicy.blocksLogin(day, 'auto', now: now), isFalse);
      expect(RestrictionPolicy.blocksLogin(day, 'manual', now: now), isFalse);
      expect(RestrictionPolicy.blocksLogin(perm, null, now: now), isTrue);
      expect(RestrictionPolicy.blocksLogin(day, 'permanent', now: now), isTrue);
      expect(RestrictionPolicy.endLabel(perm), isNull);
      expect(RestrictionPolicy.endLabel(day), isNotNull);
    });
  });

  group('RA-L 로그인 경로', () {
    test('RA-L1 LoginGate — 유한 ok · 영구 restricted(세션 정리) · 블랙/거절/deleting 분기 그대로', () {
      Map<String, dynamic> d(DateTime u, [String? s]) =>
          {'restrictedUntil': Timestamp.fromDate(u), 'restrictionSource': s};
      expect(LoginGate.fromMap(d(now.add(const Duration(hours: 24)), 'auto'), now: now).kind, LoginGateKind.ok);
      expect(LoginGate.fromMap(d(now.add(const Duration(days: 30)), 'manual'), now: now).kind, LoginGateKind.ok);
      expect(LoginGate.fromMap(d(perm), now: now).signsOut, isTrue);
      expect(LoginGate.fromMap({'isBlacklisted': true, ...d(now.add(const Duration(days: 1)))}, now: now).kind,
          LoginGateKind.blacklisted);
      expect(LoginGate.fromMap({'accountStatus': 'rejected'}, now: now).kind, LoginGateKind.rejected);
      expect(LoginGate.fromMap({'accountStatus': 'deleting', ...d(perm)}, now: now).kind, LoginGateKind.deleting);
    });
    test('RA-L2 아이디 signIn · LoginGate 가 같은 RestrictionPolicy.blocksLogin 을 쓴다(소스)', () {
      final auth = File('lib/services/auth_service.dart').readAsStringSync();
      final gate = File('lib/services/auth/login_gate.dart').readAsStringSync();
      // [12-06 감사7 F7-02] 아이디 signIn 은 LoginGate.fromMap 을 지난다(같은 RestrictionPolicy.blocksLogin).
      expect(auth.contains('LoginGate.fromMap(data)'), isTrue);
      expect(gate.contains('RestrictionPolicy.blocksLogin('), isTrue);
      // 옛 판정(유한 제한도 isAfter 로 로그인 거절) 재유입 0.
      expect(auth.contains("if (restrictedUntilTs.toDate().isAfter(AppClock.now())) {"), isFalse);
      expect(gate.contains('if (restrictedUntil.isAfter(now ?? AppClock.now())) {'), isFalse);
      // 자동 복원은 LoginGate.fromUser 를 지난다.
      expect(File('lib/providers/user_provider_session.dart').readAsStringSync().contains('LoginGate.fromUser('),
          isTrue);
    });
  });

  group('RA-H 홈 카드', () {
    Future<void> pump(WidgetTester t, DateTime? until) => t.pumpWidget(MaterialApp(
        home: Scaffold(body: Column(children: [RestrictionNoticeCard(restrictedUntil: until, now: now)]))));

    testWidgets('RA-H1 유한 — KST 끝 시각 · 막히는 일 · 그대로 되는 일', (t) async {
      await pump(t, DateTime.utc(2026, 12, 6, 3)); // KST 12-06 12:00
      expect(find.byKey(const ValueKey('home-restriction-notice')), findsOneWidget);
      final texts = t.widgetList<Text>(find.byType(Text)).map((w) => w.data ?? '').join('\n').replaceAll('⁠', '');
      expect(texts.contains('(한국시간)까지 이용이 제한돼요'), isTrue);
      expect(texts.contains('12월 6일'), isTrue, reason: texts);
      expect(texts.contains('출근·퇴근은 그대로'), isTrue);
      expect(texts.contains('새 지원'), isTrue);
    });
    testWidgets('RA-H2 정각/없음 — 높이 0', (t) async {
      await pump(t, now);
      expect(find.byKey(const ValueKey('home-restriction-notice')), findsNothing);
      await pump(t, null);
      expect(find.byKey(const ValueKey('home-restriction-notice')), findsNothing);
    });
    test('RA-H3 홈 머리 바로 아래 한 자리 배치', () {
      final h = File('lib/screens/user/user_home_header.dart').readAsStringSync();
      final g = h.indexOf('_buildGreeting(context, s, up)),');
      final c = h.indexOf('RestrictionNoticeCard(');
      final o = h.indexOf('_buildOvernightCheckoutCard(context, s)');
      expect(g > 0 && c > g && o > c, isTrue);
    });
  });

  group('RA-C 문구', () {
    test('RA-C1 서버와 다른 옛 문장 재유입 0', () {
      final bad = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final s = f.readAsStringSync();
        if (s.contains('새로 로그인할 수도 없어요')) bad.add('${f.path} 로그인');
        if (s.contains('이미 확정된 근무도 제한이 끝날 때까지 출근 체크')) bad.add('${f.path} 유한 출근');
        if (s.contains('이용 제한 중에는 이미 확정된 근무도 출근 체크')) bad.add('${f.path} 취소 안내');
      }
      expect(bad, isEmpty);
    });
  });
}
