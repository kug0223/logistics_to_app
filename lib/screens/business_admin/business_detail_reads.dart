/// 사업장 상세 화면이 나가는 읽기 경계 — 화면은 Firestore 를 직접 만지지 않는다.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

class BusinessDetailReads {
  const BusinessDetailReads._();

  /// 사업장 문서를 서버에서 다시 읽는다(캐시 아님 — 수정 직후 최신 값을 보이려고).
  /// 문서가 없거나 비어 있으면 null. 읽기 실패는 그대로 던진다.
  static Future<Map<String, dynamic>?> businessDataFromServer(String businessId) async {
    final doc = await FirebaseFirestore.instance
        .collection('businesses')
        .doc(businessId)
        .get(const GetOptions(source: Source.server));
    final data = doc.data();
    return doc.exists ? data : null;
  }
}
