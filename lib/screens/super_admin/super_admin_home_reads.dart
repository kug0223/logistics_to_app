/// 슈퍼관리자 홈 통계(전체 사용자·사업장 수)를 읽는 경계 — 화면은 Firestore 를 직접 만지지 않는다.
/// 실패는 예외 그대로 올린다(화면이 '확인 못함'으로 말한다 — 0명·0개로 바꾸지 않는다).
library;

import 'package:cloud_firestore/cloud_firestore.dart';

Future<({int users, int businesses})> readSuperAdminCounts() async {
  final results = await Future.wait([
    FirebaseFirestore.instance.collection('users').count().get(),
    FirebaseFirestore.instance.collection('businesses').count().get(),
  ]);
  return (users: results[0].count ?? 0, businesses: results[1].count ?? 0);
}
