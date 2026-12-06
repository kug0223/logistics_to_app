part of '../firestore_service.dart';

// ═══════════════════════════════════════════════════════════
// 사용자 관리 (User Management)
// ═══════════════════════════════════════════════════════════

extension UserFirestore on FirestoreService {
  
  /// 사용자 정보 조회 (캐싱 적용!)
  ///
  /// [R6 J14] null 은 **문서가 없을 때만**이다. 읽기 실패는 그대로 던진다 — 호출부(급여 명세 이름 칸)가
  ///   선택 필드로 잡아 그 칸만 생략한다(없음과 못 읽음을 같은 null 로 접지 않는다).
  Future<UserModel?> getUser(String uid, {bool forceRefresh = false}) async {
    if (kDebugMode) debugPrint('🔍 getUser 호출: $uid, forceRefresh=$forceRefresh');

    // 🔥 강제 새로고침이 아닐 때만 캐시 확인
    if (!forceRefresh && _userCache.containsKey(uid)) {
      final cacheTime = _userCacheTimestamps[uid];
      if (cacheTime != null && DateTime.now().difference(cacheTime) < FirestoreService._userCacheTTL) {
        if (kDebugMode) debugPrint('📦 User 캐시 사용: $uid');
        return _userCache[uid];
      }
    }

    if (kDebugMode) debugPrint('🔄 User Firestore 조회: $uid');
    final doc = await _firestore.collection('users').doc(uid).get();

    if (!doc.exists) {
      if (kDebugMode) debugPrint('❌ 사용자를 찾을 수 없습니다: $uid');
      return null;
    }

    final user = UserModel.fromMap(doc.data()!, doc.id);

    // ✅ 캐시 저장
    _userCache[uid] = user;
    _userCacheTimestamps[uid] = AppClock.now();

    if (kDebugMode) debugPrint('✅ User 조회 완료: uid=$uid');
    return user;
  }

  /// 마지막 로그인 시간 업데이트
  Future<void> updateLastLogin(String uid) async {
    try {
      await _firestore.collection('users').doc(uid).update({
        'lastLoginAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('⚠️ updateLastLogin 실패 ($uid): $e');
    }
  }

  // CF/보안 규칙이 차단해야 하는 민감 필드 목록 (코드 레벨 2차 방어)
  // Firestore rules owner-update denylist와 반드시 동기화 유지.
  // 2차 방어 원칙:
  //   - Firestore rules가 PRIMARY security boundary (1차 차단)
  //   - _protectedUserFields는 client accidental-write 방지용 2차 방어
  //   - rules denylist에 추가된 필드는 여기에도 반드시 추가 (역방향도 동일)
  static const _protectedUserFields = {
    'role', 'isBlacklisted', 'subAdminBusinessIds', 'subAdminOf', 'businessId',
    'blacklistReason', 'blacklistedBy', 'blacklistedAt',
    'unblacklistedBy', 'unblacklistedAt',
    'trustScore', 'noShowCount', 'recentNoShowCount', 'noShowDates',
    'lateCount', 'recentLateCount', 'lateDates', 'totalWorkDays', 'lastRestartAt',
    'restrictedUntil', 'isAdmin', 'sealBase64', 'signatureBase64',
    'accountStatus', 'rejectionReason', 'approvedBy', 'approvedAt',
    'rejectedBy', 'rejectedAt',
    'ci', 'ciHash', 'passVerifiedAt',
    // [PII-B4-R1.4.3] 신원 기준 — 세무 identity 대조가 이 값 위에 선다.
    //   rules가 1차 경계이고 여기는 실수로 보내는 것을 막는 2차 방어다.
    //   정당한 writer는 전부 CF(Admin SDK)이므로 이 목록에 걸리지 않는다.
    'birthDate', 'gender', 'identityBasisSource', 'identityBasisAt',
    'name', 'legalName', 'koreanName',
    // [PII-B4-R1.1] 주민등록번호 — 세무 identity 확인의 근거값.
    //   클라이언트 재저장이 곧 재암호화이고, 재암호화는 근거 없는 STALE 이다.
    'residentNumber',
    'averageRating', 'reviewCount', 'rehireRate', 'totalWorkHours',
    'passwordHistory', 'badges',
    'termsConsentAt', 'termsConsent',
    'isIdVerified', 'idCardVerifiedAt',
    'isDummy', // 계정 영구 삭제 유도 방지
    // CF 전용 필드 — rules denylist와 동일 목록
    //   authPhone/phoneVerificationLevel: CF 전용(클라이언트 쓰기 금지)
    //   contactPhone: CF 전용(클라이언트 쓰기 금지 · 옛 갱신 CF 는 A0 에서 삭제)
    //   bankVerificationStatus/bankbookUploadedAt: CF callableMarkBankbookVerified 전용
    //   bankVerifiedAt/bankVerifiedBy: CF callableSuperAdminVerifyBankAccount 전용 (SUPER_ADMIN 계좌 승인)
    //   bankReviewedBy/bankReviewedAt: CF callableSuperAdminMarkBankMismatch 전용 (명의 불일치 처리)
    'authPhone', 'phoneVerificationLevel', 'contactPhone',
    'bankVerificationStatus', 'bankbookUploadedAt',
    'bankVerifiedAt', 'bankVerifiedBy',
    // [R8-P5.1] 사업자등록증 — callableRegisterBusinessLicense CF 전용.
    //   사업장 자동승인·공고 등록 선행조건을 여는 값이라 클라이언트가 쓰면 안 된다.
    'businessLicenseImageUrl', 'businessLicenseImagePath', 'businessLicenseUploadedAt',
    'bankReviewedBy', 'bankReviewedAt',
    // [POSTING-QUOTA-42] 공고 한도 — callableSetAdminTOLimit(슈퍼관리자) 전용. rules denylist 와 동기화.
    'maxActiveTOs',
  };

  Future<void> updateUserDocument(String uid, Map<String, dynamic> data) async {
    NetworkChecker.instance.assertOnline('프로필 수정을 하려면 인터넷 연결이 필요합니다.');
    // 민감 필드 방어적 제거 (Firestore 규칙이 1차 차단, 코드에서 2차 차단)
    final sanitized = Map<String, dynamic>.from(data)
      ..removeWhere((k, _) => _protectedUserFields.contains(k));
    if (sanitized.isEmpty) return;
    try {
      await _firestore.collection('users').doc(uid).update(sanitized);
      _userCache.remove(uid);
      _userCacheTimestamps.remove(uid);
      if (kDebugMode) debugPrint('✅ 사용자 정보 업데이트 완료: $uid');
    } catch (e) {
      debugPrint('❌ 사용자 정보 업데이트 실패: $e');
      rethrow;
    }
  }
  
}