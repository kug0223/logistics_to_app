part of '../firestore_service.dart';

// 계약 종료(해지·퇴사) 요청 처리와 우리 사업장 근무 이력 — 서버 호출만(창구 경유).
extension ContractLifecycleFirestore on FirestoreService {
  /// 계약해지 요청 (관리자 → 근무자) — CF callableRequestTermination 위임 (Admin SDK로 보안 규칙 우회)
  Future<bool> requestTermination({
    required String applicationId,
    String? uid,
    String? businessId,
    String? reason,
  }) async {
    GlobalLoadingController.show('계약해지 요청 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableRequestTermination, {
        'applicationId': applicationId,
        'businessId': businessId,
        'uid': uid,
        'reason': reason,
      });
      debugPrint('✅ 계약해지 요청 전송 (CF): $applicationId');
      return true;
    } catch (e) {
      debugPrint('❌ requestTermination 실패: $e');
      // 연결 계약을 끝까지 확인하지 못한 거절(CONTRACT_SCAN_TRUNCATED · 처리 0)은 false 로 뭉개지 않고 올린다 —
      //   화면이 이유('다시 시도')를 말한다. 그 밖의 실패는 예전처럼 false.
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 서버 사유·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 계약해지 요청 취소 — CF callableCancelTermination 위임 (Admin SDK로 보안 규칙 우회)
  Future<bool> cancelTerminationRequest(String applicationId) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableCancelTermination, {'applicationId': applicationId});
      debugPrint('✅ 계약해지 요청 취소 (CF): $applicationId');
      return true;
    } catch (e) {
      debugPrint('❌ cancelTerminationRequest 실패: $e');
      // 위 requestTermination 과 같은 처리.
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 서버 사유·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 계약해지 승인 (근무자 → 관리자 요청 수락)
  /// CF callableApproveTermination으로 위임 — 트랜잭션·TO 카운터·알림을 서버에서 원자적 처리
  Future<bool> approveTermination(String applicationId, {String? adminUID}) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableApproveTermination, {'applicationId': applicationId});
      debugPrint('✅ 계약해지 승인 (CF): $applicationId');
      return true;
    } catch (e) {
      debugPrint('❌ approveTermination 실패: $e');
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 서버 사유·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 계약해지 거절 (근무자 → 관리자 요청 거절)
  Future<bool> rejectTermination({
    required String applicationId,
    String? rejectReason,
  }) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableRejectTermination, {
        'applicationId': applicationId,
        if (rejectReason != null) 'rejectReason': rejectReason,
      });
      debugPrint('✅ 계약해지 거절 (CF): $applicationId');
      return true;
    } catch (e) {
      debugPrint('❌ rejectTermination 실패: $e');
      // [impl_63] 연결 계약을 끝까지 읽지 못한 거절(처리 0)은 일반 실패로 접지 않는다 — 호출자가 '다시 시도' 로 안내한다.
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 서버 사유·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 퇴사 요청 (근무자 → 관리자)
  Future<bool> requestResignation({
    required String applicationId,
    DateTime? resignDate,
  }) async {
    GlobalLoadingController.show('퇴사 요청 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableRequestResignation, {
        'applicationId': applicationId,
        if (resignDate != null) 'resignDateIso': resignDate.toIso8601String(),
      });
      debugPrint('✅ 퇴사 요청 (CF): $applicationId');
      return true;
    } catch (e) {
      // 실패를 false 하나로 접지 않는다 — 호출자가 서버 사유(이미 요청됨 · 해지 진행 중 · 탈퇴 중)와
      //   결과를 모르는 실패(시간 초과 · 연결 끊김 — 서버는 이미 PENDING 을 기록했을 수 있다)를 구분해 말해야 한다.
      debugPrint('❌ requestResignation 실패: $e');
      rethrow;
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 퇴사 요청 취소 (근무자) — CF callableCancelResignRequest 위임
  /// cancelTerminationRequest와 대칭성 확보, rules 클라이언트 경로 제거를 위해 CF 이전
  Future<bool> cancelResignRequest(String applicationId) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableCancelResignRequest, {'applicationId': applicationId});
      debugPrint('✅ 퇴사 요청 취소 (CF): $applicationId');
      return true;
    } catch (e) {
      debugPrint('❌ cancelResignRequest 실패: $e');
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 서버 사유·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 퇴사 승인 (관리자)
  /// CF callableApproveResignation으로 위임 — 트랜잭션·TO 카운터·scheduled attendance·알림을 서버에서 원자적 처리
  Future<bool> approveResignation({
    required String applicationId,
  }) async {
    GlobalLoadingController.show('퇴사 승인 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableApproveResignation, {'applicationId': applicationId});
      debugPrint('✅ 퇴사 승인 (CF): $applicationId');
      return true;
    } catch (e) {
      debugPrint('❌ approveResignation 실패: $e');
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 서버 사유·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 퇴사 거절 (관리자) — CF callableRejectResignation 위임
  /// resignRejectedBy를 서버 검증된 callerUid로 기록 — 클라이언트 adminUID 위조 차단
  Future<bool> rejectResignation({
    required String applicationId,
    String? rejectReason,
  }) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableRejectResignation, {
        'applicationId': applicationId,
        if (rejectReason != null) 'rejectReason': rejectReason,
      });
      debugPrint('✅ 퇴사 거절 (CF): $applicationId');
      return true;
    } catch (e) {
      debugPrint('❌ rejectResignation 실패: $e');
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 서버 사유·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 퇴사 신청 목록 조회 (resignStatus == PENDING) — CF 경유, 보안 규칙 우회
  Future<List<ApplicationModel>> getResignRequests(String businessId) async {
    try {
      final result = await fetchApplicationsByBizPaged({
        'businessId': businessId,
        'resignStatus': AppStatus.pending,
        // [R7-P1-2.3] 퇴사 요청 처리 — Home 진입 게이트와 같은 canManageWorkers.
        'purpose': FirestoreService.purposeWorkerOperation,
        'limit': 200,
      });
      final raw = (result).whereType<Map>().toList();
      final apps = raw.map((e) {
        final hydrated = _cfHydrate(Map<String, dynamic>.from(e));
        final id = hydrated.remove('id') as String? ?? '';
        return ApplicationModel.tryFromMap(hydrated, id);
      }).whereType<ApplicationModel>().toList();
      // CF는 orderBy 미지원 — 클라이언트에서 resignRequestedAt 기준 정렬
      apps.sort((a, b) =>
          (b.resignRequestedAt ?? DateTime.utc(0)).compareTo(a.resignRequestedAt ?? DateTime.utc(0)));
      return apps;
    } catch (e) {
      debugPrint('❌ getResignRequests 실패: $e');
      // 실패를 [] 로 돌려주면 화면이 '퇴사 요청이 없습니다'로 말한다(잘림 StateError 도 삼켰다) — 다시 던진다.
      rethrow;
    }
  }

  /// 특정 사용자의 우리 사업장 근무 이력 조회
  ///
  /// [R1.2.1] [purpose]를 지정하면 서버가 그 목적의 capability를 재검증한다.
  Future<Map<String, dynamic>> getBusinessWorkHistory({
    required String userId,
    required String businessId,
    String? purpose,
  }) async {
    try {
      debugPrint('🔍 [getBusinessWorkHistory] 조회: userId=$userId, businessId=$businessId');
      
      // uid + businessId 다중 equality 쿼리 → PERMISSION_DENIED 우회
      // callableGetApplicationsByBiz (Admin SDK)로 교체
      // [PERF] applications + reviews 두 CF 호출 병렬화
      final appsPayload = <String, dynamic>{
        'businessId': businessId,
        'uid': userId,
        if (purpose != null) 'purpose': purpose,
      };
      final reviewsPayload = <String, dynamic>{
        'targetUserId': userId,
        'businessId': businessId,
        'reviewType': 'ADMIN_TO_USER',
        'publishedOnly': true,
        'limit': 5,
      };
      final appsFuture = (FirestoreService.debugWorkHistoryAppsReader ?? fetchApplicationsByBizPaged)(appsPayload);
      final reviewFuture = FirestoreService.debugWorkHistoryReviewsReader != null
          ? FirestoreService.debugWorkHistoryReviewsReader!(reviewsPayload)
          : AlfitApi.instance.stats.getMonthlyReviewsForUser(reviewsPayload);
      // [ADMIN-DOC-REVIEW-UX] appsFuture 가 먼저 실패하면 아래 await 에 닿지
      //   않아 reviewFuture 의 오류가 **처리되지 않은 비동기 오류**로 샜다.
      //   ignore() 는 핸들러만 붙인다 — 이어지는 await 은 여전히 오류를 받는다.
      reviewFuture.ignore();
      final rawApps = (await appsFuture).whereType<Map>().toList();
      final reviewResult = await reviewFuture;

      if (rawApps.isEmpty) {
        return {
          'workCount': 0,
          'lastWorkDate': null,
          'lastWorkType': null,
          'averageRating': null,
          'reviews': <ReviewModel>[],
        };
      }

      final allFetched = rawApps.map((e) => ApplicationModel.tryFromMap(
        Map<String, dynamic>.from(e),
        e['id'] as String? ?? '',
      )).whereType<ApplicationModel>().toList();

      final applications = allFetched
          .where((a) => AppStatus.confirmedStatuses.contains(a.status))
          .toList()
          ..sort((a, b) => b.workDate.compareTo(a.workDate));
      final rawReviewItems = (reviewResult['items'] as List? ?? []);
      final reviews = rawReviewItems
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return MonthlyReviewModel.tryFromMap(raw, id);
          })
          .whereType<MonthlyReviewModel>()
          .toList();

      double? avgRating;
      if (reviews.isNotEmpty) {
        double total = 0;
        for (var review in reviews) {
          total += review.rating;
        }
        avgRating = total / reviews.length;
      }
      
      if (applications.isEmpty) {
        return {
          'workCount': 0,
          'lastWorkDate': null,
          'lastWorkType': null,
          'averageRating': avgRating,
          'reviews': reviews,
        };
      }
      final lastApp = applications.first;

      debugPrint('✅ [getBusinessWorkHistory] 조회 완료: ${applications.length}회 근무');

      return {
        'workCount': applications.length,
        'lastWorkDate': lastApp.workDate,
        'lastWorkType': lastApp.selectedWorkType,
        'averageRating': avgRating,
        'reviews': reviews,
        'applications': applications,
      };
    } catch (e) {
      debugPrint('❌ [getBusinessWorkHistory] 실패: $e');
      // [HISTORY-CLOSEOUT.30] 실패는 '이력 0건'이 아니다 — 화면이 '이력 없음'으로 말하지 않게
      //   권한 거부(denied)와 그 밖의 실패(failed)를 구분해 돌려준다.
      final denied = e is FirebaseFunctionsException && e.code == ApiCode.permissionDenied;
      return {
        'error': denied ? 'denied' : 'failed',
        'workCount': 0,
        'lastWorkDate': null,
        'lastWorkType': null,
        'averageRating': null,
        'reviews': <ReviewModel>[],
      };
    }
  }
}
