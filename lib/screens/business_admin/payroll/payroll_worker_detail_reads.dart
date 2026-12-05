// 근로자 급여 상세 화면의 Firestore 직접 읽기를 화면 밖으로 옮긴 곳(질의·옵션 그대로).
//   지원서는 관리자(isAdminOf/isSubAdminOf) 허용 · 사용자 문서는 관리자에게 막힐 수 있어 호출부가 실패를 null 로 다룬다.
import 'package:cloud_firestore/cloud_firestore.dart';

Future<DocumentSnapshot<Map<String, dynamic>>> readPayrollApplicationDoc(String applicationId) =>
    FirebaseFirestore.instance.collection('applications').doc(applicationId).get();

Future<DocumentSnapshot<Map<String, dynamic>>> readPayrollUserDoc(String uid) =>
    FirebaseFirestore.instance.collection('users').doc(uid).get();
