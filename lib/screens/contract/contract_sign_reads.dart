import 'package:cloud_firestore/cloud_firestore.dart';

/// 계약서 서명 화면의 **원시 Firestore 읽기 경계** — 화면 안 인라인 읽기를 그대로 옮겼다(같은 호출 · 같은 옵션).
///   파싱·폴백·안내는 화면에 남는다. 주입 대역 없음(예전 화면도 직접 읽었다).
abstract final class ContractSignReads {
  /// 사업장 문서(사업주 경로 — 대표자·ownerId).
  static Future<DocumentSnapshot<Map<String, dynamic>>> business(String businessId) =>
      FirebaseFirestore.instance.collection('businesses').doc(businessId).get();

  /// 사업주 사용자 문서(날인·대표자 이름 폴백).
  static Future<DocumentSnapshot<Map<String, dynamic>>> user(String uid) =>
      FirebaseFirestore.instance.collection('users').doc(uid).get();

  /// 공고 문서(구 계약서 장기 여부 보정 — type).
  static Future<DocumentSnapshot<Map<String, dynamic>>> posting(String toId) =>
      FirebaseFirestore.instance.collection('tos').doc(toId).get();
}
