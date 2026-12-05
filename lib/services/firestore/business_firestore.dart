part of '../firestore_service.dart';

// ═══════════════════════════════════════════════════════════
// 사업장 및 업무 유형 관리 (Business & Work Type Management)
// ═══════════════════════════════════════════════════════════

extension BusinessFirestore on FirestoreService {
  // ═══════════════════════════════════════════════════════════
  // 사업장 관리 (Business Management)
  // ═══════════════════════════════════════════════════════════
  
  /// 사업장 ID로 조회
  /// 조회 실패와 "그런 사업장 없음"을 구분하는 변형.
  ///
  /// null 은 오직 문서가 실제로 없을 때만 뜻한다. 읽기 실패는 throw 한다.
  /// 둘을 같은 null 로 돌려주면 SubAdmin 의 사업장 하나가 조회 실패만으로
  /// 사라지고, 그 위의 화면은 "사업장 없음"이라고 말하게 된다.
  Future<BusinessModel?> getBusinessByIdOrThrow(String businessId) async {
    final doc = await _firestore
        .collection('businesses')
        .doc(businessId)
        .get(const GetOptions(source: Source.server));
    if (!doc.exists) {
      debugPrint('⚠️ 사업장을 찾을 수 없습니다: $businessId');
      return null;
    }
    return BusinessModel.fromFirestore(doc);
  }

  // [R6-C2 · J14] 실패를 부재(null)로 접던 관대 변형 getBusinessById 삭제 — 호출부 모두 [getBusinessByIdOrThrow].

  /// 여러 사업장의 이름을 한 번에 조회 (병렬 get — list 권한 불필요)
  /// [R6-C2 · J14] 읽기 실패는 던진다(빈 이름 맵으로 접지 않음) — 호출부가 그 칸만 '확인 불가'로 받는다.
  Future<Map<String, String>> getBusinessNames(List<String> businessIds) async {
    if (businessIds.isEmpty) return {};
    final ids = businessIds.toSet().toList();
    final docs = await Future.wait(
      ids.map((id) => _firestore.collection('businesses').doc(id)
          .get(const GetOptions(source: Source.server))),
    );
    final Map<String, String> result = {};
    for (final doc in docs) {
      if (doc.exists) {
        result[doc.id] = (doc.data()?['name'] as String?) ?? 'Unknown';
      }
    }
    return result;
  }

  /// ID 목록으로 사업장 일괄 조회 — 병렬 doc.get (list 권한 불필요, 오프라인 캐시 활용)
  /// [AH-V2-01] 조회 실패를 빈 목록으로 바꾸지 않는 변형.
  ///
  /// 호출부가 "조회 실패"와 "사업장 0개"를 구분해야 할 때 사용한다.
  /// 둘을 같은 값으로 돌려주면 실패가 정상 0으로 표시된다 (ERROR≠ZERO).
  /// 개별 문서 파싱 실패는 기존대로 건너뛴다 — 한 건 손상이 전체를 막지 않는다.
  Future<List<BusinessModel>> getBusinessesByIdsOrThrow(List<String> ids) async {
    if (ids.isEmpty) return [];
    final uniqueIds = ids.toSet().toList();
    final docs = await Future.wait(
      uniqueIds.map((id) => _firestore.collection('businesses').doc(id).get()),
    );
    return docs
        .where((d) => d.exists)
        .map((d) {
          try {
            return BusinessModel.fromFirestore(d);
          } catch (e) {
            debugPrint('⚠️ BusinessModel 파싱 실패 [${d.id}]: $e');
            return null;
          }
        })
        .whereType<BusinessModel>()
        .toList();
  }

  // [R6-C2 · J14] 실패를 빈 목록으로 접던 getBusinessesByIds 삭제(lib 호출 0) — [getBusinessesByIdsOrThrow] 만 남긴다.

  /// 내 사업장 목록 조회 — CF callableGetMyBusiness (adminIds 노출 없이 서버 검증)
  ///
  /// 조회 실패를 빈 목록으로 바꾸지 않는 변형.
  ///
  /// 호출부가 "조회 실패"와 "사업장 0개"를 구분해야 할 때 쓴다. 근무 관리처럼
  /// 사업장 목록이 그 아래 모든 조회의 전제인 화면에서는 이 구분이 없으면
  /// 읽기 실패 한 번이 "근무 없음"이라는 전혀 다른 사실로 번진다.
  /// 개별 문서 파싱 실패는 기존대로 건너뛴다 — 한 건 손상이 전체를 막지 않는다.
  Future<List<BusinessModel>> getMyBusinessOrThrow(String uid) async {
    debugPrint('🔍 [FirestoreService] 내 사업장 조회 시작...');
    // 근무 탭 첫 진입 읽기 묶음이 미리 받았으면 그 응답(같은 endpoint handler)을 쓴다.
    final data = await ReadBundleHub.instance.takeOr(ApiFns.callableGetMyBusiness.name, const {},
        () => ApiTransport.instance.call(ApiFns.callableGetMyBusiness, {}, viaBundle: false));
    final list = (data['businesses'] as List?) ?? [];
    final businesses = list
        .whereType<Map>()
        .map((e) {
          final map = Map<String, dynamic>.from(e);
          final id = map['id'] as String? ?? '';
          try {
            return BusinessModel.fromMap(map, id);
          } catch (e) {
            debugPrint('⚠️ BusinessModel 파싱 실패 [$id]: $e');
            return null;
          }
        })
        .whereType<BusinessModel>()
        .toList();
    debugPrint('✅ [FirestoreService] 조회 완료: ${businesses.length}개');
    return businesses;
  }

  // [R6-C2 · J14] 실패를 빈 목록으로 접던 getMyBusiness 삭제 — 마지막 호출부(countAllActiveTO)는 [getMyBusinessOrThrow].

  // ═══════════════════════════════════════════════════════════
  // 업무 유형 관리 (Work Type Management)
  // ═══════════════════════════════════════════════════════════

  // ═══════════════════════════════════════════════════════════
  // 사업장별 업무 유형 관리 (Business Work Type Management)
  // ═══════════════════════════════════════════════════════════

  /// 특정 사업장의 업무 유형 목록 조회
  Future<List<BusinessWorkTypeModel>> getBusinessWorkTypes(String businessId) async {
    try {
      // [J10 · R6-C2] 공고 탭 준비 판정이 읽기 묶음(workTypesView)으로 미리 받았으면 그것을 한 번 꺼낸다.
      //   같은 조건(활성 · displayOrder 순 · 최대 100). 미리 받지 않음 · 항목 실패(서버 인가는 규칙보다 좁다) ·
      //   상한 초과(truncated) · 모양 어긋남 = 아래 기존 직접 읽기. 세션 변경은 그대로 던진다(옛 loader 종료).
      final pre = await workTypesFromPrefetch(businessId);
      if (pre != null) return pre;
      final snapshot = await _firestore
          .collection('businesses')
          .doc(businessId)
          .collection('workTypes')
          .where('isActive', isEqualTo: true)
          .orderBy('displayOrder')
          .limit(100)
          .get();

      final workTypes = snapshot.docs
          .map((doc) => BusinessWorkTypeModel.tryFromMap(doc.data(), doc.id))
          .whereType<BusinessWorkTypeModel>()
          .toList();

      debugPrint('🔍 Firestore 조회: ${workTypes.length}개');
      return workTypes;
    } catch (e) {
      // 못 읽은 것을 "업무 없음"으로 말하지 않는다.
      //   빈 목록은 공고 준비 gate에서 "업무 유형 미등록"으로 굳어지고,
      //   업무가 멀쩡히 있는 사업장에 등록하라는 안내가 뜬다.
      debugPrint('❌ getBusinessWorkTypes 오류: $e');
      rethrow;
    }
  }

  /// [J10 · R6-C2] workTypesView 항목 인자 — 미리 받기와 꺼내기가 같은 맵을 쓰게 한 곳에서 만든다.
  static Map<String, dynamic> workTypesViewParams(String businessId) => {'businessId': businessId};

  /// [J10 · R6-C2] 미리 받은 workTypesView 결과(없거나 쓸 수 없으면 null — 호출부가 직접 읽기).
  Future<List<BusinessWorkTypeModel>?> workTypesFromPrefetch(String businessId) async {
    final Map<String, dynamic> d;
    try {
      d = await ReadBundleHub.instance.takeOr(ApiFns.workTypesView.name, workTypesViewParams(businessId),
          () async => const <String, dynamic>{});
    } on ReadBundleSessionChanged {
      rethrow;
    } catch (e) { // err-ok: J10 미리 받기 항목 실패 = null('직접 읽기' 신호) — 호출부가 기존 직접 읽기로 진실을 얻는다(빈 목록 0)
      debugPrint('ℹ️ [J10] workTypesView 항목 실패 — 직접 읽기: $e');
      return null;
    }
    final list = d['workTypes'];
    if (list is! List || d['truncated'] != false) return null;
    return list.whereType<Map>().map((m) {
      final raw = _cfHydrate(Map<String, dynamic>.from(m));
      final id = raw.remove('id') as String? ?? '';
      return BusinessWorkTypeModel.tryFromMap(raw, id);
    }).whereType<BusinessWorkTypeModel>().toList();
  }

  /// [WORKTYPE-IDENTITY] 사업장 업무유형 전체(비활성 포함) — 기존 공고·일정의 안내 원천.
  ///   새 공고 선택 목록은 [getBusinessWorkTypes](활성만)를 쓴다. 실패는 그대로 던진다.
  Future<WorkTypeCatalog> getBusinessWorkTypeCatalog(String businessId) {
    final col = _firestore.collection('businesses').doc(businessId).collection('workTypes');
    return WorkTypeCatalog.load(
      businessId: businessId,
      fetchPage: (afterId, pageSize) async {
        Query<Map<String, dynamic>> q = col.orderBy(FieldPath.documentId).limit(pageSize);
        if (afterId != null) q = q.startAfter([afterId]);
        final snap = await q.get();
        return [for (final d in snap.docs) (d.id, d.data())];
      },
    );
  }

  /// 업무 유형 추가
  Future<String?> addBusinessWorkType({
    required String businessId,
    required String name,
    required String icon,
    String? color,
    String? backgroundColor,
    String wageType = 'hourly',
    int? displayOrder,
  }) async {
    NetworkChecker.instance.assertOnline('업무 유형 추가를 하려면 인터넷 연결이 필요합니다.');
    try {
      debugPrint('🔍 [FirestoreService] 업무 유형 추가...');

      // displayOrder 자동 설정 (기존 개수 + 1)
      final existingTypes = await getBusinessWorkTypes(businessId);
      final order = displayOrder ?? existingTypes.length;

      // 같은 사업장에 같은 이름의 활성 업무를 두 개 만들지 않는다.
      //
      //   새 정책이 아니라, 이미 시스템이 깔고 있는 전제를 지키는 것이다 —
      //   서버 `assertWorkTypesInBusiness` 는 제출된 업무를 **이름으로**
      //   대조하고(`validNames.has(name)`), 공고·지원 snapshot 도 업무를
      //   이름으로 저장한다. 그래서 같은 이름 문서가 둘이면 downstream 에서
      //   어느 쪽인지 구별할 방법이 없다(임금·아이콘이 달라도 마찬가지다).
      //
      //   비활성 업무는 보지 않는다 — 서버 대조도 active 만 본다.
      final normalized = name.trim();
      if (existingTypes
          .any((w) => w.name.trim() == normalized)) {
        throw StateError('같은 이름의 업무가 이미 있습니다: $normalized');
      }

      final workType = BusinessWorkTypeModel(
        id: '',
        businessId: businessId,
        name: name,
        icon: icon,
        color: color,
        backgroundColor: backgroundColor,
        displayOrder: order,
        isActive: true,
        createdAt: AppClock.now(),
      );

      final docRef = await _firestore
          .collection('businesses')
          .doc(businessId)
          .collection('workTypes')
          .add({
            ...workType.toMap(),
            'createdAt': FieldValue.serverTimestamp(),
          });

      debugPrint('✅ [FirestoreService] 업무 유형 추가 완료: ${docRef.id}');
      ToastHelper.showSuccess('업무 유형이 추가되었습니다');
      return docRef.id;
    } catch (e) {
      debugPrint('❌ [FirestoreService] 업무 유형 추가 실패: $e');
      // 중복 이름은 "실패" 가 아니라 **고칠 수 있는 입력 문제**다.
      //   같은 문장으로 뭉개면 관리자는 네트워크 탓인 줄 알고 같은 이름으로
      //   계속 다시 누른다.
      ToastHelper.showError(e is StateError
          ? '같은 이름의 업무가 이미 있습니다\n다른 이름으로 등록해주세요'
          : '업무 유형 추가에 실패했습니다');
      return null;
    }
  }

  /// 업무 유형 수정 — 판정 대기 J42: 시험 전용
  Future<bool> updateBusinessWorkType({
    required String businessId,
    required String workTypeId,
    String? name,
    String? icon,
    String? color,
    String? backgroundColor,
    String? wageType,
    int? displayOrder,
    bool showToast = true,
  }) async {
    NetworkChecker.instance.assertOnline('업무 유형 수정을 하려면 인터넷 연결이 필요합니다.');
    try {
      debugPrint('🔍 [FirestoreService] 업무 유형 수정...');

      final updates = <String, dynamic>{};
      if (name != null) updates['name'] = name;
      if (icon != null) updates['icon'] = icon;
      if (color != null) updates['color'] = color;
      if (backgroundColor != null) updates['backgroundColor'] = backgroundColor;
      if (displayOrder != null) updates['displayOrder'] = displayOrder;
      if (wageType != null) updates['wageType'] = wageType;

      if (updates.isEmpty) {
        debugPrint('⚠️ 수정할 내용이 없습니다');
        return false;
      }

      await _firestore
          .collection('businesses')
          .doc(businessId)
          .collection('workTypes')
          .doc(workTypeId)
          .update(updates);

      debugPrint('✅ [FirestoreService] 업무 유형 수정 완료');
      
      if (showToast) {
        ToastHelper.showSuccess('업무 유형이 수정되었습니다');
      }
      
      return true;
    } catch (e) {
      debugPrint('❌ [FirestoreService] 업무 유형 수정 실패: $e');
      
      if (showToast) {
        ToastHelper.showError('업무 유형 수정에 실패했습니다');
      }
      
      return false;
    }
  }

  /// 업무 유형 삭제 = 비활성화(isActive:false) — 새 공고 선택 목록에서만 빠진다.
  Future<bool> deleteBusinessWorkType({
    required String businessId,
    required String workTypeId,
  }) async {
    NetworkChecker.instance.assertOnline('업무 유형 삭제를 하려면 인터넷 연결이 필요합니다.');
    try {
      debugPrint('🔍 [FirestoreService] 업무 유형 삭제...');

      // ✅ 1. 업무유형 문서 조회 (이미지 URL 확인)
      final doc = await _firestore
          .collection('businesses')
          .doc(businessId)
          .collection('workTypes')
          .doc(workTypeId)
          .get();
      
      if (doc.exists) {
        // [WORKTYPE-IDENTITY] 사진은 지우지 않는다. 이 업무로 만든 기존 공고·예정 근무가 계속 이
        //   문서의 최신 설명·사진을 보여 준다 — 비활성화가 그 사진을 끊으면 안 된다.
        //   (서버 callableDeleteBusinessImage 도 업무유형 문서가 아직 참조하는 사진은 지우지 않는다 —
        //   이전 버전 앱이 비활성화 뒤 사진 삭제를 요청해도 막힌다.)
        await _firestore
            .collection('businesses')
            .doc(businessId)
            .collection('workTypes')
            .doc(workTypeId)
            .update({'isActive': false});
        ToastHelper.showSuccess('업무 유형이 삭제되었습니다');
        return true;
      }

      // 문서가 없으면 이미 삭제된 것으로 간주 — 성공 처리
      debugPrint('⚠️ [deleteBusinessWorkType] 문서 없음 — 이미 삭제된 것으로 간주');
      ToastHelper.showSuccess('업무 유형이 삭제되었습니다');
      return true;
    } catch (e) {
      debugPrint('❌ [FirestoreService] 업무 유형 삭제 실패: $e');
      ToastHelper.showError('업무 유형 삭제에 실패했습니다');
      return false;
    }
  }

}