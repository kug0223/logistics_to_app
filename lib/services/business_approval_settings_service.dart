import 'package:cloud_firestore/cloud_firestore.dart';

// 사업장 승인 정책(settings/system.businessAutoApprove) 읽기·쓰기 — 슈퍼관리자 설정 화면 전용.
//   규칙(firestore.rules)이 슈퍼관리자에게 허용하는 기존 직접 읽기·쓰기 그대로.

DocumentReference<Map<String, dynamic>> get _systemDoc =>
    FirebaseFirestore.instance.collection('settings').doc('system');

/// 저장된 자동 승인 값. 문서가 없으면 null(화면 기본값 유지) · 필드가 없으면 true(기본 ON).
Future<bool?> loadBusinessAutoApprove() async {
  final doc = await _systemDoc.get();
  if (!doc.exists) return null;
  return (doc.data()!['businessAutoApprove'] as bool?) ?? true;
}

Future<void> saveBusinessAutoApprove(bool value) =>
    _systemDoc.set({'businessAutoApprove': value}, SetOptions(merge: true));
