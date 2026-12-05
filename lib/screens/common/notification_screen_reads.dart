/// 알림 목적지를 열 때 읽는 문서 경계 — 알림 화면은 Firestore 를 직접 만지지 않는다(A2 CALL).
/// 읽은 문서(스냅샷)를 그대로 돌려준다 — 없음·빈 문서·실패를 화면이 예전과 같은 분기로 말한다. 실패는 예외 그대로.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

/// 지원서 한 건(재확인 요청의 처리 여부 · 지원 알림의 공고/업무 역추적).
Future<DocumentSnapshot<Map<String, dynamic>>> readNotificationApplication(String applicationId) =>
    FirebaseFirestore.instance.collection('applications').doc(applicationId).get();

/// 공고 한 건(지원 알림 → 업무별 지원자 대화상자).
Future<DocumentSnapshot<Map<String, dynamic>>> readNotificationTo(String toId) =>
    FirebaseFirestore.instance.collection('tos').doc(toId).get();
