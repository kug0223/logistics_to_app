// 최저시급 설정 화면의 Firestore 직접 읽기를 화면 밖으로 옮긴 곳(질의 그대로).
import 'package:cloud_firestore/cloud_firestore.dart';

/// settings/wage_config 문서의 데이터(없으면 null).
Future<Map<String, dynamic>?> readWageConfig() async =>
    (await FirebaseFirestore.instance.collection('settings').doc('wage_config').get()).data();
