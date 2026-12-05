import 'package:cloud_firestore/cloud_firestore.dart';

// 공고 등록 개수 전역 기본값(settings/app_config.maxActiveTOPerBusiness) 저장 — 슈퍼관리자 한도 설정 화면 전용.
//   규칙(firestore.rules)이 슈퍼관리자에게 허용하는 기존 직접 쓰기 그대로. 읽기는 ToLimitReads(to_limit_reads.dart).

Future<void> saveGlobalTOLimit(int value) => FirebaseFirestore.instance
    .collection('settings')
    .doc('app_config')
    .set({'maxActiveTOPerBusiness': value}, SetOptions(merge: true));
