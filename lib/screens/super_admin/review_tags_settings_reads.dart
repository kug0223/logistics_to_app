/// 리뷰 태그 설정(슈퍼관리자) 저장소 경계 — 화면은 Firestore 를 직접 만지지 않는다(A2 CALL).
/// 같은 문서(settings/review_tags) · 같은 쓰기 · 실패는 예외 그대로.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

DocumentReference<Map<String, dynamic>> get _doc =>
    FirebaseFirestore.instance.collection('settings').doc('review_tags');

/// 문서 data(없으면 null).
Future<Map<String, dynamic>?> readReviewTagsDoc() async {
  final doc = await _doc.get();
  return doc.exists ? doc.data() : null;
}

/// 문서가 없을 때만 기본 목록으로 만든다 — 이미 누가 만들었으면 덮지 않는다(트랜잭션).
Future<void> createReviewTagsIfAbsent(Map<String, dynamic> defaults) =>
    FirebaseFirestore.instance.runTransaction((tx) async {
      if ((await tx.get(_doc)).exists) return;
      tx.set(_doc, {...defaults, 'updatedAt': FieldValue.serverTimestamp()});
    });

/// 태그 한 개만 더하거나 뺀다 — 다른 SA 가 그 사이 바꾼 태그를 덮지 않는다.
Future<void> mutateReviewTag(String field, String tag, {required bool add}) => _doc.update({
      field: add ? FieldValue.arrayUnion([tag]) : FieldValue.arrayRemove([tag]),
      'updatedAt': FieldValue.serverTimestamp(),
    });
