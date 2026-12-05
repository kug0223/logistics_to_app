import 'package:cloud_firestore/cloud_firestore.dart';

// 공고 등록·수정 화면이 저장 직전에 직접 읽는 두 값 — 화면에서 Firestore 를 직접 부르지 않게 모은다(읽는 문서·필드 그대로).

/// users/{uid}.sealBase64(고용주 날인). 문서·필드가 없으면 null. 읽기 실패는 그대로 던진다.
Future<String?> readUserSealBase64(String uid) async {
  final snap = await FirebaseFirestore.instance.collection('users').doc(uid).get();
  return snap.data()?['sealBase64'] as String?;
}

/// 서버에서 바로 읽은 tos/{toId}.totalSlots(캐시 건너뜀). 없으면 null.
Future<int?> readServerTotalSlots(String toId) async {
  final snap = await FirebaseFirestore.instance
      .collection('tos')
      .doc(toId)
      .get(const GetOptions(source: Source.server));
  return snap.data()?['totalSlots'] as int?;
}
