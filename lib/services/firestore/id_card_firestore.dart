part of '../firestore_service.dart';

// ═══════════════════════════════════════════════════════════
// 신분증 열람 요청 (ID Card Access Request)
// ═══════════════════════════════════════════════════════════

/// [bundle7 · 감사317 §5 후보③] 읽기 묶음의 신분증 판정(쓰기 0) 뒤 **만료 승인 문서 정리**를 예전 개별 함수에 맡긴다.
///
///   예전에는 개별 callableCheckIdCardAccessBatch 가 판정 중에 만료(approved · expiresAt < now) 문서를 status:expired 로
///   고쳤다. 묶음 판정은 쓰지 않으므로, 결과에 'expired' 가 보인 사람만 모아 같은 함수를 **비동기 1회** 부른다
///   (결과는 버린다 · 화면은 묶음 결과로 이미 그렸다 · 표시는 두 경로가 같다). 실패는 무시한다 — 자정
///   processExpiredIdCardAccess 가 같은 정리를 맡는다(만료 판정·열람 권한은 저장 상태가 아니라 expiresAt 으로 결정).
///   같은 실행에서 같은 (요청자, 대상)은 한 번만 보낸다(이미 정리된 'expired' 문서도 같은 모양이라 매번 부르지 않게).
class IdCardExpiryCleanup {
  IdCardExpiryCleanup._();

  static final Set<String> _sent = {};

  @visibleForTesting
  static Future<void> Function(String requesterId, List<String> uids)? debugCall;
  @visibleForTesting
  static void debugReset() {
    _sent.clear();
    debugCall = null;
  }

  @visibleForTesting
  static int get debugSentCount => _sent.length;

  /// 묶음 판정 결과([requests] = uid → 응답 원자료)에서 'expired' 를 골라 정리를 1회 보낸다.
  static void afterView(String requesterId, Map<String, dynamic> requests) {
    final uids = <String>[];
    for (final e in requests.entries) {
      final v = e.value;
      if (v is Map && v['status'] == 'expired' && _sent.add('$requesterId|${e.key}')) uids.add(e.key);
    }
    if (uids.isEmpty) return;
    unawaited(_send(requesterId, uids));
  }

  static Future<void> _send(String requesterId, List<String> uids) async {
    try {
      final fake = debugCall;
      if (fake != null) {
        await fake(requesterId, uids);
        return;
      }
      // [R2-T2] 서버 호출 창구(A2) — 응답은 보지 않는다(callRaw · 20초 그대로).
      await ApiTransport.instance.callRaw(ApiFns.callableCheckIdCardAccessBatch,
          {'requesterId': requesterId, 'targetUserIds': uids}, timeout: const Duration(seconds: 20));
    } catch (e) {
      // 다음 기회(다음 열기 · 자정 정리)에 다시 — 보낸 표시를 거둔다.
      for (final u in uids) {
        _sent.remove('$requesterId|$u');
      }
      debugPrint('⚠️ [신분증 만료 정리] 개별 함수 호출 실패(무시 · 자정 정리가 맡는다): $e');
    }
  }
}

extension IdCardFirestore on FirestoreService {
  
  // ═══════════════════════════════════════════════════════════
  // 신분증 열람 요청 (ID Card Access Request)
  // ═══════════════════════════════════════════════════════════

  /// 신분증 열람 요청 생성
  /// [CF-MIGRATED 2026-07-15] callableCreateIdCardAccessRequest CF 이전
  ///   · 중복 체크(compound 쿼리)가 FILTERS-BROKEN으로 PERMISSION_DENIED 발생
  ///   · Admin SDK로 중복 체크 + 생성. 알림만 클라이언트에서 처리.
  Future<String?> createIdCardAccessRequest({
    required String requesterId,
    required String requesterName,
    required String requesterBusinessId,
    required String requesterBusinessName,
    required String targetUserId,
    required String targetUserName,
    required IdCardAccessReason reason,
    String? customReason,
    String? applicationId,
  }) async {
    try {
      debugPrint('📄 [createIdCardAccessRequest] 요청 생성');
      final reasonStr = _reasonToString(reason);

      final data = await AlfitApi.instance.profile.createIdCardAccessRequest({
        'requesterId': requesterId,
        'requesterName': requesterName,
        'requesterBusinessId': requesterBusinessId,
        'requesterBusinessName': requesterBusinessName,
        'targetUserId': targetUserId,
        'targetUserName': targetUserName,
        'reason': reasonStr,
        'customReason': customReason,
        'applicationId': applicationId,
      }, const ApiCallOptions(timeout: Duration(seconds: 20)));
      final cfReason = data['reason'] as String?;
      final requestId = data['requestId'] as String?;

      if (cfReason == 'ALREADY_PENDING') {
        debugPrint('⚠️ 이미 대기 중인 요청이 있습니다');
        ToastHelper.showWarning('이미 요청 중입니다. 응답을 기다려주세요.');
        return null;
      }
      if (cfReason == 'ALREADY_APPROVED') {
        debugPrint('⚠️ 이미 유효한 열람 권한이 있습니다');
        ToastHelper.showInfo('이미 열람 권한이 있습니다.');
        return requestId;
      }

      // [R8-P3B.2] CREATED 알림은 callableCreateIdCardAccessRequest 가 보낸다.
      //   근로자 동의가 필요한 요청인데, 그 통지가 요청자 앱의 생존에
      //   달려 있었다. 사유 문구 표(_getReasonText)도 서버로 함께 옮겼다.

      debugPrint('✅ [createIdCardAccessRequest] 요청 생성 완료: $requestId');
      ToastHelper.showSuccess('신분증 열람 요청을 보냈습니다');
      return requestId;
    } catch (e) {
      debugPrint('❌ [createIdCardAccessRequest] 실패: $e');
      // [impl_58 · server_296 A12] 보낸 근무 정보가 이 근무자·사업장·확정과 맞지 않으면(APPLICATION_MISMATCH) 그 사실을 말한다.
      ToastHelper.showError(idCardRequestRejectMessageOf(e) ?? '요청 실패');
      return null;
    }
  }

  /// 신분증 열람 요청 승인
  /// [F-10-3 FIX CF-MIGRATED] callableRespondIdCardAccessRequest CF 이전
  ///   · expiresAt = DateTime.now() 클라이언트 위조 가능 → 서버 타임스탬프 기반으로 교체
  ///   · 타인 데이터 직접 쓰기 / 법적 타임스탬프 → Trust Boundary 위반 해소
  Future<bool> approveIdCardAccessRequest(String requestId) async {
    try {
      debugPrint('✅ [approveIdCardAccessRequest] 승인: $requestId');

      final result = await AlfitApi.instance.profile.respondIdCardAccessRequest({
        'requestId': requestId,
        'action': 'approve',
      }, const ApiCallOptions(timeout: Duration(seconds: 15)));

      final success = result['success'] as bool? ?? false;
      final alreadyHandled = result['alreadyHandled'] as bool? ?? false;

      if (alreadyHandled) {
        debugPrint('⚠️ [approveIdCardAccessRequest] 이미 처리된 요청이거나 찾을 수 없습니다');
        return false;
      }
      debugPrint('✅ [approveIdCardAccessRequest] 승인 완료');
      return success;
    } catch (e) {
      debugPrint('❌ [approveIdCardAccessRequest] 실패: $e');
      return false;
    }
  }

  /// 신분증 열람 요청 거절
  /// [F-10-3 FIX CF-MIGRATED] callableRespondIdCardAccessRequest CF 이전
  Future<bool> rejectIdCardAccessRequest(String requestId, {String? reason}) async {
    try {
      debugPrint('❌ [rejectIdCardAccessRequest] 거절: $requestId');

      final result = await AlfitApi.instance.profile.respondIdCardAccessRequest({
        'requestId': requestId,
        'action': 'reject',
        if (reason != null) 'rejectionReason': reason,
      }, const ApiCallOptions(timeout: Duration(seconds: 15)));

      final success = result['success'] as bool? ?? false;
      final alreadyHandled = result['alreadyHandled'] as bool? ?? false;

      if (alreadyHandled) {
        debugPrint('⚠️ [rejectIdCardAccessRequest] 이미 처리된 요청이거나 찾을 수 없습니다');
        return false;
      }
      debugPrint('✅ [rejectIdCardAccessRequest] 거절 완료');
      return success;
    } catch (e) {
      debugPrint('❌ [rejectIdCardAccessRequest] 실패: $e');
      return false;
    }
  }



  /// 신분증 열람 권한 확인 (최신 요청 1건 반환 — 상태 무관)
  /// [CF-MIGRATED 2026-07-15] callableCheckIdCardAccess CF 이전
  ///   · requesterId+targetUserId compound 쿼리 FILTERS-BROKEN → Admin SDK 경유
  Future<IdCardAccessRequestModel?> checkIdCardAccess({
    required String requesterId,
    required String targetUserId,
  }) async {
    try {
      final data = await AlfitApi.instance.profile.checkIdCardAccess({
        'requesterId': requesterId,
        'targetUserId': targetUserId,
      }, const ApiCallOptions(timeout: Duration(seconds: 15)));
      final raw = data['request'];
      if (raw == null) return null;
      final hydrated = _cfHydrate(Map<String, dynamic>.from(raw as Map));
      final id = hydrated.remove('id') as String? ?? '';
      return IdCardAccessRequestModel.fromMap(hydrated, id);
    } catch (e) {
      // [R6 J14] null 은 '요청 없음'만 뜻한다 — 확인 실패는 던진다(근무자 상세가 그 칸만 모름으로 둔다).
      debugPrint('❌ 열람 권한 확인 실패: $e');
      rethrow;
    }
  }
  /// 신분증 열람 권한 일괄 확인 (N명 → 단일 CF 호출)
  /// [CF-BATCH 2026-07-21] callableCheckIdCardAccessBatch — N × checkIdCardAccess 대체
  /// [bundle7 · 감사317 §5 후보③] [viaBundle] = 데워진 읽기 묶음 인스턴스로 **판정만**(서버 쓰기 0 · 응답 같음) 받는다.
  ///   묶음 결과에 만료(expired)가 있으면 그 사람들만 기존 개별 함수를 비동기로 1회 불러 저장 상태 정리(예전 쓰기)를
  ///   맡긴다([IdCardExpiryCleanup]). 기본 false = 예전 그대로 개별 함수(판정 + 만료 정리).
  Future<Map<String, IdCardAccessRequestModel?>> checkIdCardAccessBatch({
    required String requesterId,
    required List<String> targetUserIds,
    bool viaBundle = false,
  }) async {
    if (targetUserIds.isEmpty) return {};
    try {
      final req = <String, dynamic>{
        'requesterId': requesterId,
        'targetUserIds': targetUserIds,
      };
      var individualCalled = false;
      Future<Map<String, dynamic>> individual() async {
        individualCalled = true;
        return AlfitApi.instance.profile.checkIdCardAccessBatch(
            req, const ApiCallOptions(timeout: Duration(seconds: 20)));
      }
      final data = viaBundle
          ? await ReadBundleHub.instance.viaBundle(ReadBundleHub.idCardViewFn, req, individual,
              perfCall: 'idCard/readBundle')
          : await individual();
      final raw = Map<String, dynamic>.from(data['requests'] as Map? ?? {});
      // 개별 함수가 이미 정리했으면(직접 호출) 다시 부르지 않는다.
      if (viaBundle && !individualCalled) IdCardExpiryCleanup.afterView(requesterId, raw);
      return {
        for (final entry in raw.entries)
          entry.key: () {
            if (entry.value == null) return null;
            final hydrated = _cfHydrate(Map<String, dynamic>.from(entry.value as Map));
            final id = hydrated.remove('id') as String? ?? '';
            return IdCardAccessRequestModel.tryFromMap(hydrated, id);
          }(),
      };
    } catch (e) {
      // [R6 J14] 빈 결과는 '모두 미요청'으로 읽힌다 — 던져서 IdCardHelper.loadStatusBatch 가 '확인 불가'로 표시한다.
      debugPrint('❌ 신분증 일괄 권한 확인 실패: $e');
      rethrow;
    }
  }

  /// 사용자에게 온 신분증 열람 요청 조회 (지원자/근무자용)
  /// [CF 이전 2026-07-15] callableGetMyIdCardRequests — targetUserId 서버 검증 강제
  Future<List<IdCardAccessRequestModel>> getPendingIdCardRequestsForUser(String userId) async {
    try {
      // [R2-T2] callRaw — 응답이 비면 예전처럼 실패로 올린다(빈 목록으로 바꾸지 않음).
      final raw = await ApiTransport.instance.callRaw(ApiFns.callableGetMyIdCardRequests, {'status': 'pending'},
          timeout: const Duration(seconds: 30));
      return _parseMyIdCardRequests(raw as Map); // [PERF-L9 · impl_15] 근로자 홈 묶음과 같은 해석 함수
    } catch (e) {
      // [PREDEVICE-WORKER-ERROR-NOT-ZERO] 실패를 빈 목록으로 바꾸지 않는다.
      //   빈 목록이면 홈의 신분증 열람 요청 카드가 조용히 사라진다 — 요청이
      //   없는 것과 조회를 못 한 것이 같아 보이고, 근로자는 승인/거절할
      //   기회를 잃는다. 호출자 둘 다 try/catch를 갖고 있다.
      debugPrint('❌ 신분증 요청 조회 실패: $e');
      rethrow;
    }
  }

  /// 사용자에게 온 계약해지 요청 조회 (근무자용)
  /// [CF 이전 2026-07-15] callableGetMyApplications — uid 서버 검증 강제
  Future<List<ApplicationModel>> getMyTerminationRequests(String uid) async {
    try {
      // [R2-T2] callRaw(개별 호출 · 묶음 아님) — 응답이 비면 예전처럼 실패로 올린다.
      final raw = await ApiTransport.instance.callRaw(ApiFns.callableGetMyApplications, {
        'statuses': ['CONFIRMED', 'CONTRACT_PENDING'],
        'limit': 200,
      }, timeout: const Duration(seconds: 30));
      return ((raw as Map)['applications'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ApplicationModel.tryFromMap(raw, id);
          })
          .whereType<ApplicationModel>()
          .where((a) => a.terminationStatus == 'PENDING')
          .toList();
    } catch (e) {
      debugPrint('❌ 계약해지 요청 조회 실패: $e');
      // [R8-P7.3] 해지 요청을 못 읽은 것을 "요청 없음"으로 말하지 않는다

      rethrow;
    }
  }

  /// 내가 보낸 신분증 열람 요청 조회 (관리자용)
  /// [CF-MIGRATED 2026-07-15] callableGetMyIdCardRequestsAsAdmin CF 이전
  ///   · requesterId 단일 필터도 FILTERS-BROKEN으로 isSuperAdmin only 규칙에 막힘 → Admin SDK 경유
  // 판정 대기 J42: 시험 전용(앱 호출 0)
  Future<List<IdCardAccessRequestModel>> getMyIdCardRequests(String requesterId) async {
    try {
      final result = await AlfitApi.instance.profile.getMyIdCardRequestsAsAdmin(
          {'limit': 50}, const ApiCallOptions(timeout: Duration(seconds: 15)));
      return ((result['requests'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return IdCardAccessRequestModel.tryFromMap(raw, id);
          })
          .whereType<IdCardAccessRequestModel>()
          .toList()
        ..sort((a, b) => b.requestedAt.compareTo(a.requestedAt)));
    } catch (e) {
      // [R6 J14] 실패 ≠ 요청 0건 — 던진다(앱 호출 0 · 시험 전용 경로도 같은 계약).
      debugPrint('❌ 내 요청 조회 실패: $e');
      rethrow;
    }
  }

  /// 신분증 이미지 서명 URL 발급 (ID-1 보안: 1시간 만료 Signed URL)
  /// CF callableGetIdCardSignedUrl 경유 — 승인 확인 + Storage Signed URL 반환
  ///
  /// [silent] true 이면 에러 Toast 표시 없이 null 반환 (병렬 선제 호출 시 사용)
  Future<String?> getIdCardSignedUrl(String targetUserId, {bool silent = false}) async {
    try {
      debugPrint('🪪 [getIdCardSignedUrl] 요청: $targetUserId');
      // [R2-T2] callRaw — 명세 60초 = 플러그인 기본값(옛 호출) · 응답이 비면 예전처럼 실패 토스트.
      final raw = await ApiTransport.instance.callRaw(
        ApiFns.callableGetIdCardSignedUrl,
        {'targetUserId': targetUserId},
      );
      final signedUrl = (raw as Map)['signedUrl'] as String?;
      if (signedUrl == null || signedUrl.isEmpty) {
        debugPrint('❌ [getIdCardSignedUrl] signedUrl 없음');
        return null;
      }
      debugPrint('✅ [getIdCardSignedUrl] 성공');
      return signedUrl;
    } on FirebaseFunctionsException catch (e) {
      debugPrint('❌ [getIdCardSignedUrl] CF 오류: ${e.code} ${e.message}');
      if (!silent) {
        if (e.code == ApiCode.permissionDenied) {
          ToastHelper.showError('신분증 열람 권한이 없거나 만료되었습니다');
        } else {
          ToastHelper.showError('신분증 이미지 로드 실패');
        }
      }
      return null;
    } catch (e) {
      debugPrint('❌ [getIdCardSignedUrl] 실패: $e');
      if (!silent) ToastHelper.showError('신분증 이미지 로드 실패');
      return null;
    }
  }

  // Helper methods for IdCardAccessReason
  String _reasonToString(IdCardAccessReason reason) {
    switch (reason) {
      case IdCardAccessReason.incomeTax: return 'incomeTax';
      case IdCardAccessReason.laborContract: return 'laborContract';
      case IdCardAccessReason.insurance: return 'insurance';
      case IdCardAccessReason.identityVerify: return 'identityVerify';
      case IdCardAccessReason.other: return 'other';
    }
  }

  // [R8-P3B.2] 사유 문구 표는 서버(ID_ACCESS_REASON_TEXT)로 옮겼다 —
  //   요청을 만드는 곳이 알림 문구도 같이 책임진다.
  
}