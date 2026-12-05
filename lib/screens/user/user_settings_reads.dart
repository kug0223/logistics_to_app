/// 근로자 설정 화면의 내 사용자 문서 경계 — 화면은 Firestore 를 직접 만지지 않는다(A2 CALL).
/// 같은 문서(users/{uid}) · 같은 필드 · 실패는 예외 그대로.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

/// 내 사용자 문서 data(없으면 null) — 푸시 토큰 유무 · 알림 종류 설정을 읽는다.
Future<Map<String, dynamic>?> readMyUserDocForSettings(String uid) async =>
    (await FirebaseFirestore.instance.collection('users').doc(uid).get()).data();

/// 알림 종류 설정 저장(notifPrefs 전체).
Future<void> writeMyNotifPrefs(String uid, Map<String, bool> prefs) =>
    FirebaseFirestore.instance.collection('users').doc(uid).update({'notifPrefs': prefs});
