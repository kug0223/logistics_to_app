// 근무자 상세 창의 Firestore 직접 읽기를 화면 밖으로 옮긴 곳(동작 그대로).
//   승인 직후 지원서를 서버에서 다시 읽는다 — 로컬 객체가 옛 값일 수 있어서(computedWorkEndDate 등).
import 'package:cloud_firestore/cloud_firestore.dart';

/// 지원서 문서를 캐시 없이 서버에서 읽는다(원래 화면에 있던 질의 그대로).
Future<DocumentSnapshot<Map<String, dynamic>>> readApplicationFromServer(String applicationId) =>
    FirebaseFirestore.instance
        .collection('applications')
        .doc(applicationId)
        .get(const GetOptions(source: Source.server));
