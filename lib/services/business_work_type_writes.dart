import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/core/business_work_type_model.dart';

// 업무 유형 화면의 Firestore 쓰기 자리(A2 · 화면에 Firestore 직접 접근 0).
//   규칙(firestore.rules)이 허용하는 필드만 쓰는 기존 직접 쓰기 그대로 — 경로·필드·순서 변경 0.

/// `businesses/{businessId}/workTypes/{workTypeId}` 문서.
DocumentReference<Map<String, dynamic>> businessWorkTypeRef(String businessId, String workTypeId) =>
    FirebaseFirestore.instance
        .collection('businesses')
        .doc(businessId)
        .collection('workTypes')
        .doc(workTypeId);

/// 두 업무 유형의 표시 순서를 한 묶음 쓰기로 맞바꾼다.
Future<void> swapBusinessWorkTypeOrder(
    String businessId, BusinessWorkTypeModel a, BusinessWorkTypeModel b) {
  final batch = FirebaseFirestore.instance.batch();
  batch.update(businessWorkTypeRef(businessId, a.id), {'displayOrder': b.displayOrder});
  batch.update(businessWorkTypeRef(businessId, b.id), {'displayOrder': a.displayOrder});
  return batch.commit();
}
