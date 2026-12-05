/// 배지 설정(슈퍼관리자) 저장소 경계 — 화면은 Firestore 를 직접 만지지 않는다(A2 CALL).
/// 읽기·쓰기 모두 예전 화면 코드와 같은 문서·같은 순서 · 실패는 예외 그대로(화면이 '못 읽음/실패'로 말한다).
library;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../models/settings/trust_settings_model.dart';

CollectionReference<Map<String, dynamic>> get _badges => FirebaseFirestore.instance.collection('badges');

/// 배지 목록(order 순). 비어 있으면 기본 배지를 만들어 돌려주고, 기본 배지 중 빠진 ID 는 채워 넣는다.
Future<List<BadgeModel>> readOrSeedBadges() async {
  final firestore = FirebaseFirestore.instance;
  final snapshot = await _badges.orderBy('order').get();

  List<BadgeModel> badges;
  if (snapshot.docs.isEmpty) {
    // 기본 배지 생성
    badges = BadgeModel.defaultBadges();
    final batch = firestore.batch();
    for (final badge in badges) {
      batch.set(_badges.doc(badge.id), badge.toMap());
    }
    await batch.commit();
  } else {
    badges = snapshot.docs.map((doc) {
      try { return BadgeModel.fromMap(doc.data(), doc.id); } catch (_) { return null; }
    }).whereType<BadgeModel>().toList();

    // 기본 배지 중 파싱 성공한 항목에 없는 ID만 추가 (손상 문서는 기존 ID 보유 상태로 방치하지 않음)
    final existingIds = badges.map((b) => b.id).toSet();
    final missing = BadgeModel.defaultBadges()
        .where((b) => !existingIds.contains(b.id))
        .toList();
    if (missing.isNotEmpty) {
      final batch = firestore.batch();
      for (final badge in missing) {
        batch.set(_badges.doc(badge.id), badge.toMap());
      }
      await batch.commit();
      badges = [...badges, ...missing]..sort((a, b) => a.order.compareTo(b.order));
      debugPrint('✅ 누락 기본 배지 ${missing.length}개 동기화: ${missing.map((b) => b.id).join(', ')}');
    }
  }
  return badges;
}

Future<void> writeBadgeActive(String badgeId, bool isActive) =>
    _badges.doc(badgeId).update({'isActive': isActive});

Future<void> writeBadgeUpdate(BadgeModel badge) => _badges.doc(badge.id).update(badge.toMap());

/// 새 배지 문서 id(자동 id — 쓰기 없음).
String newBadgeId() => _badges.doc().id;

Future<void> writeBadgeCreate(BadgeModel badge) => _badges.doc(badge.id).set(badge.toMap());

Future<void> deleteBadgeDoc(String badgeId) => _badges.doc(badgeId).delete();
