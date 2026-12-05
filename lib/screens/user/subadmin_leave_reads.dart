// 서브관리자 직책 해제 화면의 읽기 경계 — 배정된 사업장 이름 일괄 조회.
import 'package:cloud_firestore/cloud_firestore.dart';

/// [ids] 사업장 문서를 한꺼번에 읽어 id → 이름. 이름이 없으면 '알 수 없는 사업장'. 읽기 실패는 그대로 던진다.
Future<Map<String, String>> loadSubadminBusinessNames(List<String> ids) async {
  final snaps = await Future.wait(
    ids.map((id) => FirebaseFirestore.instance.collection('businesses').doc(id).get()),
  );
  return {
    for (var i = 0; i < ids.length; i++) ids[i]: snaps[i].data()?['name'] as String? ?? '알 수 없는 사업장',
  };
}
