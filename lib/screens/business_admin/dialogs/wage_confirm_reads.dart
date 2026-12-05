import 'package:cloud_firestore/cloud_firestore.dart';

/// 급여 확정 대화상자가 쓰는 업무 상세(workDetails) 원본 — 슬롯 문서에 비어 있지 않은 목록이 있으면 그것,
/// 없으면 공고 문서의 목록(없으면 빈 목록). 슬롯 수정이 공고 템플릿과 다를 수 있어 슬롯을 먼저 본다.
///   [source] = 'slot' · 'to'(공고 문서가 있을 때) · ''(둘 다 없음) — 진단 로그용.
Future<({List<dynamic> raw, String source})> readWageWorkDetails({
  required String toId,
  String? slotId,
}) async {
  final db = FirebaseFirestore.instance;
  if (slotId != null && slotId.isNotEmpty) {
    final slotDoc = await db.collection('tos').doc(toId).collection('slots').doc(slotId).get();
    final slotWorkDetails = slotDoc.data()?['workDetails'] as List<dynamic>?;
    if (slotWorkDetails != null && slotWorkDetails.isNotEmpty) {
      return (raw: slotWorkDetails, source: 'slot');
    }
  }
  final toDoc = await db.collection('tos').doc(toId).get();
  return (raw: toDoc.data()?['workDetails'] as List<dynamic>? ?? <dynamic>[], source: toDoc.exists ? 'to' : '');
}
