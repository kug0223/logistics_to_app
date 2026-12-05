import 'package:cloud_firestore/cloud_firestore.dart';

/// 사업장 등록/수정 화면(business_form_screen)의 Firestore 쓰기.
///
/// 화면은 Firestore 를 직접 만지지 않는다. 쿼리·필드·순서는 화면에 있던 그대로이고,
/// 실패는 삼키지 않고 그대로 던진다(화면이 종류별로 안내한다).
class BusinessFormService {
  BusinessFormService({FirebaseFirestore? firestore}) : _firestore = firestore;

  final FirebaseFirestore? _firestore;

  // 부를 때 잡는다 — 화면을 그리기만 하는 시험(Firebase 초기화 없음)에서 생성만으로 깨지지 않게.
  FirebaseFirestore get _db => _firestore ?? FirebaseFirestore.instance;

  /// 신규 사업장 id 를 미리 만든다(읽기·쓰기 없음).
  /// 이미지 업로드 경로(`businesses/{bizId}/`)와 문서 id 를 같게 맞추려고 먼저 정한다.
  String newBusinessId() => _db.collection('businesses').doc().id;

  /// 수정 저장 — 사업장 문서 갱신 + 소유자 `managedBusinessIds` ↔ 사업장 `adminIds` 양방향 동기화를
  /// 한 WriteBatch 로 원자적으로 처리한다(하나라도 실패하면 전체 롤백).
  ///
  /// adminIds arrayUnion: ownerId 가 이미 들어 있으면 no-op 이라 affectedKeys() 에 adminIds 가 없어
  /// 보안 규칙을 통과한다. 빠져 있는 옛 데이터는 규칙이 막는다. 신규 사업장은 create 때
  /// adminIds=[ownerId] 로 만들어지므로 정상 흐름에서는 no-op 이다.
  Future<void> commitEdit({
    required String businessId,
    required String ownerId,
    required Map<String, dynamic> businessData,
  }) async {
    final editBatch = _db.batch();
    editBatch.update(
      _db.collection('businesses').doc(businessId),
      businessData,
    );
    editBatch.update(
      _db.collection('users').doc(ownerId),
      {'managedBusinessIds': FieldValue.arrayUnion([businessId])},
    );
    editBatch.update(
      _db.collection('businesses').doc(businessId),
      {'adminIds': FieldValue.arrayUnion([ownerId])},
    );
    await editBatch.commit();
  }

  /// 신규 등록 — 사업장 생성 + 소유자 `managedBusinessIds` 추가를 한 WriteBatch 로 처리한다.
  /// [businessId] 는 [newBusinessId] 로 미리 만든 값(이미지 업로드 경로와 같은 id)이다.
  Future<void> commitCreate({
    required String businessId,
    required String ownerId,
    required Map<String, dynamic> businessData,
  }) async {
    final batch = _db.batch();
    final bizRef = _db.collection('businesses').doc(businessId);
    batch.set(bizRef, businessData);

    batch.update(
      _db.collection('users').doc(ownerId),
      {
        'managedBusinessIds': FieldValue.arrayUnion([bizRef.id]),
      },
    );
    await batch.commit();
  }

  /// 등록 뒤에 올린 표시용 이미지 URL 을 사업장 문서에 붙인다.
  Future<void> attachImageUrls(String businessId, Map<String, dynamic> updates) async {
    await _db.collection('businesses').doc(businessId).update(updates);
  }
}
