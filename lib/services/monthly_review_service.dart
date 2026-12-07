import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../api/alfit_api.dart';
import '../models/core/monthly_review_model.dart';
import '../models/core/review_request_model.dart';
import '../models/settings/trust_settings_model.dart';
import '../time/time.dart';
import '../utils/network_checker.dart';

/// 리뷰 커서 기반 페이지네이션 결과
///
/// [CF 전환] cursor는 DocumentSnapshot 대신 문서 ID 문자열 사용.
/// CF 응답에서 DocumentSnapshot을 반환할 수 없으므로 String? 타입으로 변경.
class ReviewPage<T> {
  final List<T> records;
  final String? cursor;
  final bool hasMore;
  const ReviewPage({required this.records, this.cursor, required this.hasMore});
}

/// [J15] Rules 거부 뒤 자격 보류 진단 결과 — 확인 못 함(unknown)을 '보류 아님'으로 접지 않는다.
enum ReviewSuspensionCheck { suspended, notSuspended, unknown }

/// 월별 리뷰 서비스 (재설계 v2)
///
/// 핵심 변경사항:
///   - reviewKey를 문서 ID로 사용 → Race Condition 방지 (C-2)
///   - publishAt은 CF에서 서버 시간 기준 설정 (C-3)
///   - 통계는 isPublished=true 리뷰만 반영 (C-1)
///   - USER_TO_BUSINESS 리뷰에 reviewerId 미저장 (C-4)
///   - review_requests 페어를 통한 양방향 동시 공개
///   - 리뷰 작성 기한 14일 검증 (H-3)
class MonthlyReviewService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  static const int _reviewWindowDays = 14;

  /// [R7-RER.2 §5] 자격 보류 안내 — 내부 상태가 아니라 복구 경로를 말한다.
  ///
  /// 리뷰 요청은 발급 시점의 근무 자격을 담은 토큰이고, 관리자가 급여 마감을
  /// 취소하면 그 달의 근거가 사라진다. 영구 차단이 아니라 보류이므로
  /// "다시 확정되면 작성할 수 있다"까지 함께 말해야 복구 경로가 전달된다.
  static const String eligibilitySuspendedMessage =
      '현재 근무 정산이 다시 확인 중이어서 리뷰를 작성할 수 없습니다. '
      '정산이 확정되면 다시 작성할 수 있습니다.';

  // ═══════════════════════════════════════════════════════════
  // 리뷰 요청 (review_requests)
  // ═══════════════════════════════════════════════════════════

  // [R6 J14] 읽기 실패도 null('요청 없음')로 접던 getReviewRequest 는 지웠다 — 호출부 4곳이 결과형으로 옮겼다(호출 0).

  /// [J14] 단일 review_request — 성공 null = 정말 없음 · 읽기 실패 = [ApiFailure](없음과 다르다).
  Future<ApiResult<ReviewRequestModel?>> loadReviewRequest(String requestKey) =>
      ApiResult.guard(() async {
        final doc = await _db.collection('review_requests').doc(requestKey).get();
        if (!doc.exists) return null;
        return ReviewRequestModel.fromFirestore(doc);
      });

  /// [R7-RER.2 §5 · J15] Rules 거부 뒤 원인 진단 — 그 요청이 자격 보류인가.
  ///
  /// 세 결과를 나눈다: 보류(suspended) · 보류 아님(notSuspended · 요청 없음 포함) · 확인 못 함(unknown).
  /// 읽기 실패를 '보류 아님'으로 접지 않는다(그러면 일반 실패로 보여 다시 쓰게 된다) —
  /// 그렇다고 보류로 위조하지도 않는다. 쓰기는 이미 거절됐으므로 어느 쪽이든 reviewId 는 null 이다.
  @visibleForTesting
  static Future<ReviewSuspensionCheck> checkEligibilitySuspension(
      Future<Map<String, dynamic>?> Function() readRequest) async {
    try {
      final data = await readRequest();
      if (data == null) return ReviewSuspensionCheck.notSuspended;
      return data['eligibilitySuspendedAt'] != null
          ? ReviewSuspensionCheck.suspended
          : ReviewSuspensionCheck.notSuspended;
    } catch (e) {
      debugPrint('⚠️ 리뷰 자격 보류 확인 실패: $e');
      return ReviewSuspensionCheck.unknown;
    }
  }

  Future<ReviewSuspensionCheck> _isEligibilitySuspended(String? requestId) async {
    if (requestId == null) return ReviewSuspensionCheck.notSuspended;
    return checkEligibilitySuspension(() async {
      final doc = await _db.collection('review_requests').doc(requestId).get();
      if (!doc.exists) return null;
      return doc.data() ?? const <String, dynamic>{};
    });
  }

  /// [J15·J16·J18] 리뷰 저장이 Firestore 에서 거절됐을 때의 안내(두 작성 경로 공통).
  ///   [requestExpiredInTx] = 거래 안에서 우리가 던진 명시 기한 사유('review_request_expired').
  ///   그 밖의 deadline-exceeded 는 전송 시간 초과 — 저장됐는지 모른다(결과 모름 · 자동 재시도 없음).
  ///   permission-denied 만 자격 보류 진단을 돌린다 — unauthenticated 는 인증 안내(진단 확장 0).
  @visibleForTesting
  static Future<String> rejectedWriteMessage(
    FirebaseException e,
    Future<ReviewSuspensionCheck> Function() diagnose,
  ) async {
    if (e.code == ApiCode.deadlineExceeded) {
      return e.message == 'review_request_expired'
          ? '리뷰 작성 기한이 지났습니다.'
          : reviewOutcomeUnknownMessage;
    }
    if (e.code == ApiCode.failedPrecondition ||
        e.message == 'review_eligibility_suspended') {
      return eligibilitySuspendedMessage;
    }
    if (e.code == ApiCode.unauthenticated) return reviewLoginRequiredMessage;
    if (e.code == ApiCode.permissionDenied) {
      switch (await diagnose()) {
        case ReviewSuspensionCheck.suspended:
          return eligibilitySuspendedMessage;
        case ReviewSuspensionCheck.unknown:
          return reviewDeniedUncheckedMessage;
        case ReviewSuspensionCheck.notSuspended:
          break;
      }
    }
    if (ApiError.from(e).outcomeUnknown) return reviewOutcomeUnknownMessage;
    return '리뷰 작성에 실패했습니다.';
  }

  /// 저장 결과를 모를 때(시간 초과·연결 끊김) — 다시 누르게 하지 않고 목록에서 확인하게 한다.
  static const String reviewOutcomeUnknownMessage =
      '리뷰 저장 결과를 확인하지 못했어요. 리뷰 목록에서 작성 여부를 확인해 주세요.';

  /// 거절 원인(자격 보류 여부)을 확인하지 못했을 때 — 보류라고 단정하지 않는다.
  static const String reviewDeniedUncheckedMessage =
      '리뷰를 저장하지 못했어요. 작성 가능 여부를 확인하지 못했으니 잠시 뒤 다시 확인해 주세요.';

  /// 로그인 세션 문제 — 권한 없음·자격 보류와 구분한다.
  static const String reviewLoginRequiredMessage =
      '로그인 정보를 확인하지 못해 리뷰를 저장하지 못했어요. 다시 로그인한 뒤 작성해 주세요.';

  /// 특정 businessId의 미작성 리뷰 요청 조회 (관리자용)
  ///
  /// [CF 전환] businessId + adminStatus + isPublished 복합 equality 필터 → PERMISSION_DENIED 우회.
  Future<List<ReviewRequestModel>> getPendingRequestsForBusiness(
      String businessId) async {
    try {
      final res = await AlfitApi.instance.stats.getReviewRequestsByBiz(
          {'businessId': businessId, 'adminStatus': 'pending', 'limit': 200},
          const ApiCallOptions(timeout: Duration(seconds: 60)));
      final raw = (res['reviewRequests'] as List? ?? []).whereType<Map>().toList();
      return raw
          .map((e) {
            final m = Map<String, dynamic>.from(e);
            final id = m.remove('id') as String? ?? '';
            return ReviewRequestModel.tryFromMap(m, id);
          })
          .whereType<ReviewRequestModel>()
          .toList();
    } catch (e) {
      debugPrint('❌ admin 리뷰 요청 조회 실패: $e');
      rethrow; // 빈 목록 반환 시 관리자가 대기 리뷰 없는 것으로 오인
    }
  }

  /// 미공개 리뷰 요청 전체 조회 (deadline 맵 구성용)
  /// adminStatus 무관 — 작성완료 후 상대방 대기 중인 요청도 포함
  ///
  /// [CF 전환] businessId + isPublished 복합 equality 필터 → PERMISSION_DENIED 우회.
  Future<List<ReviewRequestModel>> getAllNonPublishedRequestsForBusiness(
      String businessId) async {
    try {
      final res = await AlfitApi.instance.stats.getReviewRequestsByBiz(
          {'businessId': businessId, 'isPublished': false, 'limit': 500},
          const ApiCallOptions(timeout: Duration(seconds: 60)));
      final raw = (res['reviewRequests'] as List? ?? []).whereType<Map>().toList();
      return raw
          .map((e) {
            final m = Map<String, dynamic>.from(e);
            final id = m.remove('id') as String? ?? '';
            return ReviewRequestModel.tryFromMap(m, id);
          })
          .whereType<ReviewRequestModel>()
          .toList();
    } catch (e) {
      // [R8-P7.4] 소비부(admin_review_list_screen)에 _hasError 분기가 이미 있다.
      //   여기서 빈 목록을 돌려주면 마감일 맵이 통째로 비어 "마감 없음"이 된다.
      debugPrint('❌ 미공개 리뷰 요청 조회 실패: $e');
      rethrow;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 리뷰 작성
  // ═══════════════════════════════════════════════════════════

  /// 관리자 → 지원자 리뷰 작성
  ///
  /// - reviewKey를 doc ID로 set() → 동시 요청 중복 방지
  /// - review_requests.adminStatus 업데이트
  /// - 양쪽 모두 submitted이면 CF가 즉시 공개 처리
  Future<({String? reviewId, String? error})> createReviewForUser({
    required String reviewerId,
    required String reviewerName,
    required String businessId,
    required String businessName,
    required String targetUserId,
    required String targetUserName,
    String? targetUserGender,
    int? targetUserAge,
    required int reviewYear,
    required int reviewMonth,
    required int workDaysInMonth,
    // [REVIEW-WORKER-SUMMARY] null = 확인할 수 없음 — 저장값도 null(0 으로 추측하지 않는다).
    required int? normalAttendanceDays,
    required int? lateDays,
    required int rating,
    required bool wouldRehire,
    required List<String> positiveTags,
    required List<String> improvementTags,
    String? comment,
    String? requestId,
  }) async {
    NetworkChecker.instance.assertOnline('리뷰 작성을 하려면 인터넷 연결이 필요합니다.');
    try {
      // 작성 기한 검증 (H-3): 해당 월 마지막 날 + 14일 이내
      if (!_isWithinReviewWindow(reviewYear, reviewMonth)) {
        return (reviewId: null, error: '리뷰 작성 기한(근무 완료 후 14일)이 지났습니다.');
      }

      final reviewKey = MonthlyReviewModel.generateKeyForUser(
        businessId: businessId,
        targetUserId: targetUserId,
        year: reviewYear,
        month: reviewMonth,
      );

      // [BUG-REV-02 수정] rating 범위 강제 클리핑 — UI 레이어 검증 누락 시 0이나 6이 저장되는 것 방지
      final clampedRating = rating.clamp(1, 5);
      final review = MonthlyReviewModel(
        id: reviewKey,
        reviewKey: reviewKey,
        reviewType: ReviewType.ADMIN_TO_USER,
        reviewerId: reviewerId,
        reviewerName: reviewerName,
        businessId: businessId,
        businessName: businessName,
        targetUserId: targetUserId,
        targetUserName: targetUserName,
        targetUserGender: targetUserGender,
        targetUserAge: targetUserAge,
        reviewYear: reviewYear,
        reviewMonth: reviewMonth,
        workDaysInMonth: workDaysInMonth,
        normalAttendanceDays: normalAttendanceDays ?? 0,
        lateDays: lateDays ?? 0,
        rating: clampedRating,
        wouldRehire: wouldRehire,
        positiveTags: positiveTags,
        improvementTags: improvementTags,
        comment: comment,
        requestId: requestId,
        createdAt: AppClock.now(),
      );

      // 트랜잭션으로 중복 제출 방지 + review_requests 원자 갱신 (BUG-G-01)
      // review_requests를 트랜잭션 밖에서 업데이트하면 CF 공개 트리거 미발동 가능
      final docRef = _db.collection('monthly_reviews').doc(reviewKey);
      await _db.runTransaction((tx) async {
        final existing = await tx.get(docRef);
        if (existing.exists) {
          throw FirebaseException(plugin: 'firestore', code: 'already-exists');
        }

        // [REVIEW-BINDING 2026-09-08] defense-in-depth: TX 진입 시 review_requests fresh read로 binding 검증.
        // canonical write boundary는 Firestore Rules(isAdminReviewRequestBound).
        // 이 검증은 정상 경로에서 명확한 오류 메시지를 조기 제공하고 불필요한 TX write를 차단함.
        if (requestId != null) {
          final reqRef = _db.collection('review_requests').doc(requestId);
          final reqSnap = await tx.get(reqRef);
          if (!reqSnap.exists) {
            throw FirebaseException(
                plugin: 'firestore', code: 'not-found',
                message: 'review_request_missing');
          }
          final reqData = reqSnap.data() as Map<String, dynamic>? ?? {};
          if (reqData['workerId'] != targetUserId ||
              reqData['businessId'] != businessId) {
            throw FirebaseException(
                plugin: 'firestore', code: 'invalid-argument',
                message: 'review_request_binding_mismatch');
          }
          if (reqData['adminStatus'] != 'pending') {
            throw FirebaseException(
                plugin: 'firestore', code: 'already-exists',
                message: 'review_request_already_submitted');
          }
          // [R7-RER.2 §3B·§4] 자격 보류 — canonical 경계는 Rules·onReviewCreated.
          //   여기서 먼저 걸러 정상 경로에 복구 가능한 안내를 돌려준다.
          if (reqData['eligibilitySuspendedAt'] != null) {
            throw FirebaseException(
                plugin: 'firestore', code: 'failed-precondition',
                message: 'review_eligibility_suspended');
          }
          final deadline =
              (reqData['deadline'] as Timestamp?)?.toDate();
          if (deadline != null && AppClock.now().isAfter(deadline)) {
            throw FirebaseException(
                plugin: 'firestore', code: 'deadline-exceeded',
                message: 'review_request_expired');
          }
        }

        // [TS-FIX 2026-07-16] createdAt 서버타임스탬프 강제 — 법적 감사 기록 시각 위조 차단
        tx.set(docRef, {
          ...review.toMap(),
          // 모르는 근태 수치는 0 이 아니라 null 로 남긴다(모델 기본값 0 을 덮는다).
          if (normalAttendanceDays == null) 'normalAttendanceDays': null,
          if (lateDays == null) 'lateDays': null,
          'createdAt': FieldValue.serverTimestamp(),
        });
        if (requestId != null) {
          final requestRef = _db.collection('review_requests').doc(requestId);
          tx.set(requestRef, {
            'adminStatus': 'submitted',
            'adminReviewId': reviewKey,
          }, SetOptions(merge: true));
        }
      });

      if (kDebugMode) debugPrint('✅ 리뷰 작성 완료: $reviewKey');
      return (reviewId: reviewKey, error: null);
    } on FirebaseException catch (e) {
      if (e.code == ApiCode.alreadyExists) {
        if (e.message == 'review_request_already_submitted') {
          return (reviewId: null, error: '이미 작성된 리뷰 요청입니다.');
        }
        return (reviewId: null, error: '이번 달 리뷰는 이미 작성되었습니다.');
      }
      if (ApiError.from(e).isNotFound) {
        return (reviewId: null, error: '리뷰 요청을 찾을 수 없습니다.');
      }
      if (e.code == ApiCode.invalidArgument) {
        return (reviewId: null, error: '리뷰 대상이나 사업장 정보가 일치하지 않습니다.');
      }
      // [R7-RER.2 §4·§5 · J15·J16·J18] 기한·보류·인증·Rules 거부 원인을 공통 판정으로 나눈다.
      debugPrint('❌ 리뷰 작성 실패: $e');
      return (
        reviewId: null,
        error: await rejectedWriteMessage(e, () => _isEligibilitySuspended(requestId)),
      );
    } catch (e) {
      debugPrint('❌ 리뷰 작성 실패: $e');
      return (
        reviewId: null,
        error: ApiError.from(e).outcomeUnknown ? reviewOutcomeUnknownMessage : '리뷰 작성에 실패했습니다.',
      );
    }
  }

  /// 지원자 → 사업장 리뷰 작성 (익명)
  ///
  /// - reviewerId는 문서에 저장하지 않음 (review_requests로 작성자 추적)
  /// - review_requests.workerStatus 업데이트
  Future<({String? reviewId, String? error})> createReviewForBusiness({
    required String reviewerId,
    required String businessId,
    required String businessName,
    required int reviewYear,
    required int reviewMonth,
    required int workDaysInMonth,
    required int rating,
    required bool wouldWorkAgain,
    required List<String> positiveTags,
    required List<String> improvementTags,
    String? comment,
    String? requestId,
  }) async {
    NetworkChecker.instance.assertOnline('리뷰 작성을 하려면 인터넷 연결이 필요합니다.');
    try {
      if (!_isWithinReviewWindow(reviewYear, reviewMonth)) {
        return (reviewId: null, error: '리뷰 작성 기한(근무 완료 후 14일)이 지났습니다.');
      }

      final reviewKey = MonthlyReviewModel.generateKeyForBusiness(
        businessId: businessId,
        reviewerId: reviewerId,
        year: reviewYear,
        month: reviewMonth,
      );

      // [BUG-REV-02 수정] rating 범위 강제 클리핑
      final clampedRating = rating.clamp(1, 5);
      final review = MonthlyReviewModel(
        id: reviewKey,
        reviewKey: reviewKey,
        reviewType: ReviewType.USER_TO_BUSINESS,
        // reviewerId 저장 안 함 (익명 보장)
        reviewerName: '익명',
        businessId: businessId,
        businessName: businessName,
        reviewYear: reviewYear,
        reviewMonth: reviewMonth,
        workDaysInMonth: workDaysInMonth,
        rating: clampedRating,
        wouldRehire: wouldWorkAgain,
        positiveTags: positiveTags,
        improvementTags: improvementTags,
        comment: comment,
        requestId: requestId,
        createdAt: AppClock.now(),
      );

      // 트랜잭션으로 중복 제출 방지 + review_requests 원자 갱신 (BUG-G-02)
      // reviewerId 미저장(익명) 특성상 중복 감지가 어려우므로 반드시 트랜잭션 사용
      final docRef = _db.collection('monthly_reviews').doc(reviewKey);
      await _db.runTransaction((tx) async {
        final existing = await tx.get(docRef);
        if (existing.exists) {
          throw FirebaseException(plugin: 'firestore', code: 'already-exists');
        }

        // [R7-RER.2 §3B·§4] 지원자 쪽에도 같은 자격 보류를 적용한다.
        //   이 경로는 지금까지 review_requests 를 읽지 않고 merge 쓰기만 했다.
        //   canonical 경계는 Rules(isReviewRequestOwnedBy)와 onReviewCreated 지만,
        //   여기서 먼저 읽어야 정상 경로에 복구 가능한 안내를 줄 수 있다.
        if (requestId != null) {
          final reqSnap =
              await tx.get(_db.collection('review_requests').doc(requestId));
          final reqData = reqSnap.data() as Map<String, dynamic>? ?? {};
          if (reqSnap.exists && reqData['eligibilitySuspendedAt'] != null) {
            throw FirebaseException(
                plugin: 'firestore', code: 'failed-precondition',
                message: 'review_eligibility_suspended');
          }
        }

        // [TS-FIX 2026-07-16] createdAt 서버타임스탬프 강제 — 법적 감사 기록 시각 위조 차단
        tx.set(docRef, {
          ...review.toMap(),
          'createdAt': FieldValue.serverTimestamp(),
        });
        if (requestId != null) {
          final requestRef = _db.collection('review_requests').doc(requestId);
          tx.set(requestRef, {
            'workerStatus': 'submitted',
            'workerReviewId': reviewKey,
          }, SetOptions(merge: true));
        }
      });

      if (kDebugMode) debugPrint('✅ 사업장 리뷰 작성 완료: $reviewKey');
      return (reviewId: reviewKey, error: null);
    } on FirebaseException catch (e) {
      if (e.code == ApiCode.alreadyExists) {
        return (reviewId: null, error: '이번 달 리뷰는 이미 작성되었습니다.');
      }
      // [R7-RER.2 §4·§5 · J15·J16·J18] Rules 가 막은 것이 자격 보류인지 확인한다.
      //   보류 쓰기와 Rules 평가가 겹치면 TX 내 선행 읽기는 통과하고
      //   Rules 에서 거부될 수 있다. 그 경우 "실패했습니다"가 아니라
      //   복구 경로를 말해야 한다(관리자 경로와 같은 공통 판정).
      debugPrint('❌ 사업장 리뷰 작성 실패: $e');
      return (
        reviewId: null,
        error: await rejectedWriteMessage(e, () => _isEligibilitySuspended(requestId)),
      );
    } catch (e) {
      debugPrint('❌ 사업장 리뷰 작성 실패: $e');
      return (
        reviewId: null,
        error: ApiError.from(e).outcomeUnknown ? reviewOutcomeUnknownMessage : '리뷰 작성에 실패했습니다.',
      );
    }
  }

  /// 사업장 답변 달기 (USER_TO_BUSINESS 리뷰)
  ///
  /// ⚠️ G-072: 기존 답변 덮어쓰기 가능 — 존재 여부 체크 없음.
  /// UI에서 businessResponse == null 일 때만 "답변하기" 버튼 표시하므로 실제 발생 가능성 낮음.
  Future<bool> addBusinessResponse({
    required String reviewId,
    required String response,
  }) async {
    try {
      await _db.collection('monthly_reviews').doc(reviewId).update({
        'businessResponse': response,
        'businessRespondedAt': FieldValue.serverTimestamp(),
      });
      return true;
    } catch (e) {
      debugPrint('❌ 사업장 답변 실패: $e');
      return false;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 리뷰 조회
  // ═══════════════════════════════════════════════════════════

  /// 사용자가 받은 공개 리뷰 (지원자 본인 + 관리자용)
  /// [CF 이전 2026-07-15] callableGetReviewsForUser
  /// USER 본인이면 전체, 타인(관리자 등)이면 공개 리뷰만 반환 (서버 강제)
  Future<List<MonthlyReviewModel>> getPublishedReviewsForUser({
    required String targetUserId,
    int limit = 20,
  }) async {
    try {
      final result = await AlfitApi.instance.stats.getReviewsForUser({
            'targetUserId': targetUserId,
            'isPublishedOnly': true,
            'reviewType': ReviewType.ADMIN_TO_USER.name,
            'limit': limit,
          }, const ApiCallOptions(timeout: Duration(seconds: 15)));
      return ((result['reviews'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final d = Map<String, dynamic>.from(m);
            final id = d.remove('id') as String? ?? '';
            return MonthlyReviewModel.tryFromMap(d, id);
          })
          .whereType<MonthlyReviewModel>()
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt)));
    } catch (e) {
      // [R8-P7.4] "리뷰 없음"과 "리뷰를 못 읽음"은 다른 말이다.
      //   소비부(worker_detail_dialog)에 _loadFailed 분기가 이미 있다.
      debugPrint('❌ 공개 리뷰 조회 실패: $e');
      rethrow;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 리뷰 대상자 조회 (H-1 장기 근로자 포함, H-2 N+1 제거)
  // ═══════════════════════════════════════════════════════════

  // ═══════════════════════════════════════════════════════════
  // 작성 기한 검증 (H-3)
  // ═══════════════════════════════════════════════════════════

  /// 해당 년월의 리뷰 작성 가능 여부
  /// 해당 월 마지막 날 + 14일 이내만 허용
  ///
  /// ⚠️ G-013: 기기 클라이언트 시간 기준 — 기기 시간 조작 시 기한 우회 가능.
  /// UX 제어 목적으로 의도된 설계. 엄격한 강제가 필요하면 CF에서 serverTimestamp 재검증 필요.
  bool _isWithinReviewWindow(int year, int month) =>
      AppClock.now().isBefore(reviewWindowDeadline(year, month));

  /// [J27 D10] 리뷰 작성 기한 = 그 달 말일(KST) + 14일의 끝 = 말일+15일 KST 자정(instant).
  ///   말일 00:00 에 +14일 하면 14일째 하루가 통째로 빠진다 — 다음 날 자정을 쓴다.
  ///   기기 시간대와 무관하다(DateTime.utc(y, m+1, 15) = 말일+15일 · 일 넘침은 달 넘김으로 정규화).
  @visibleForTesting
  static DateTime reviewWindowDeadline(int year, int month) =>
      Kst.midnightOf(year, month + 1, _reviewWindowDays + 1);

  // ═══════════════════════════════════════════════════════════
  // 중복 확인 (review_requests 기반)
  // ═══════════════════════════════════════════════════════════

  // [R6 J14] 읽기 실패도 null('리뷰 없음')로 접던 getReviewById 는 지웠다 — 호출부가 결과형으로 옮겼다(호출 0).

  /// [J14] 기작성 리뷰 단건 — 성공 null = 정말 없음 · 읽기 실패 = [ApiFailure].
  Future<ApiResult<MonthlyReviewModel?>> loadReviewById(String reviewId) =>
      ApiResult.guard(() async {
        final doc = await _db.collection('monthly_reviews').doc(reviewId).get();
        if (!doc.exists) return null;
        return MonthlyReviewModel.fromFirestore(doc);
      });

  // ═══════════════════════════════════════════════════════════
  // 설정 조회
  // ═══════════════════════════════════════════════════════════

  /// [.63] 고른 태그 중 최신 설정 목록에 없는 것(작성 창을 연 사이 SA 가 지운 것).
  ///   분류(좋았던 점/아쉬운 점)와 방향(관리자→근로자 / 근로자→사업장)별 목록으로만 본다 —
  ///   다른 분류 목록에 같은 글자가 있어도 통과시키지 않는다.
  static List<String> unavailableTags(ReviewTagsModel latest,
      {required List<String> positive,
      required List<String> improvement,
      required bool business}) {
    final pos = business ? latest.businessPositiveTags : latest.positiveTags;
    final imp = business ? latest.businessImprovementTags : latest.improvementTags;
    return [
      ...positive.where((t) => !pos.contains(t)),
      ...improvement.where((t) => !imp.contains(t)),
    ];
  }

  /// 문서가 없으면 기본 목록, **읽기 실패는 던진다**.
  ///
  /// [.62] 실패도 기본 목록으로 돌려줬다 — SA 가 지운 태그가 작성 창에 다시 나타나
  ///   그대로 저장될 수 있었다(리뷰는 태그를 글자로 저장한다). 호출자가 실패를 안내한다.
  Future<ReviewTagsModel> getReviewTags() async {
    final doc =
        await _db.collection('settings').doc('review_tags').get();
    // 문서 미존재 시 클라이언트에서 set() 금지 — settings 쓰기는 isSuperAdmin() 전용.
    // 슈퍼어드민이 아닌 사용자가 set()을 시도하면 PERMISSION_DENIED 발생.
    // 문서가 없으면 기본값을 반환하고, 초기 생성은 슈퍼어드민 설정 화면에서 수행.
    if (!doc.exists) return ReviewTagsModel.defaults();
    return ReviewTagsModel.fromFirestore(doc);
  }

  // ═══════════════════════════════════════════════════════════
  // 커서 기반 페이지네이션 (pageSize+1 패턴으로 hasMore 정확도 보장)
  // ═══════════════════════════════════════════════════════════

  /// 사업장이 작성한 리뷰 (ADMIN_TO_USER) — 페이지네이션
  ///
  /// [CF 전환] businessId + reviewType 복합 equality 필터 → PERMISSION_DENIED 우회.
  /// startAfterId: DocumentSnapshot 대신 문서 ID 문자열 사용.
  Future<ReviewPage<MonthlyReviewModel>> getReviewsByBusinessPaged({
    required String businessId,
    String? startAfterId,
    int pageSize = 50,
  }) async {
    try {
      final res = await AlfitApi.instance.stats.getMonthlyReviewsByBiz({
            'businessId': businessId,
            'reviewType': ReviewType.ADMIN_TO_USER.name,
            'limit': pageSize + 1,
            if (startAfterId != null) 'startAfterId': startAfterId,
          }, const ApiCallOptions(timeout: Duration(seconds: 60)));
      final raw = (res['reviews'] as List? ?? []).whereType<Map>().toList();
      final hasMore = raw.length > pageSize;
      final page = hasMore ? raw.sublist(0, pageSize) : raw;
      final records = page
          .map((e) {
            final m = Map<String, dynamic>.from(e);
            final id = m.remove('id') as String? ?? '';
            return MonthlyReviewModel.tryFromMap(m, id);
          })
          .whereType<MonthlyReviewModel>()
          .toList();
      final cursor = page.isNotEmpty ? page.last['id'] as String? : null;
      return ReviewPage(records: records, cursor: cursor, hasMore: hasMore);
    } catch (e) {
      debugPrint('❌ 사업장 작성 리뷰 페이지 조회 실패: $e');
      // [impl_54 · AUD-4 H2] 실패를 빈 페이지로 돌려주면 관리자 화면이 '리뷰가 없습니다'로 말한다 — 다시 던져
      //   화면의 실패 상태(_hasError · 더 불러오기 실패 토스트)가 받게 한다.
      rethrow;
    }
  }

  /// [DECIDE1 DR-1] 이 사업장이 한 근무자에게 쓴 리뷰(ADMIN_TO_USER) 전부 — 근무자 상세의 작성 여부·열람 대상.
  ///   목록 화면과 같은 callable(canManageWorkers 서버 재검증) · 실패는 던진다('미작성'으로 접지 않음).
  Future<List<MonthlyReviewModel>> getAdminReviewsForWorker({
    required String businessId,
    required String workerId,
  }) async {
    final res = await AlfitApi.instance.stats.getMonthlyReviewsByBiz({
          'businessId': businessId,
          'reviewType': ReviewType.ADMIN_TO_USER.name,
          'targetUserId': workerId,
          'limit': 100,
        }, const ApiCallOptions(timeout: Duration(seconds: 30)));
    final raw = (res['reviews'] as List? ?? []).whereType<Map>().toList();
    return raw
        .map((e) {
          final m = Map<String, dynamic>.from(e);
          final id = m.remove('id') as String? ?? '';
          return MonthlyReviewModel.tryFromMap(m, id);
        })
        .whereType<MonthlyReviewModel>()
        .toList();
  }

  /// 사업장이 받은 공개 리뷰 (USER_TO_BUSINESS) — 페이지네이션
  ///
  /// [CF 전환] businessId + reviewType + isPublished 복합 equality 필터 → PERMISSION_DENIED 우회.
  /// startAfterId: DocumentSnapshot 대신 문서 ID 문자열 사용.
  Future<ReviewPage<MonthlyReviewModel>> getPublishedReviewsForBusinessPaged({
    required String businessId,
    String? startAfterId,
    int pageSize = 50,
  }) async {
    try {
      final res = await AlfitApi.instance.stats.getMonthlyReviewsByBiz({
            'businessId': businessId,
            'reviewType': ReviewType.USER_TO_BUSINESS.name,
            'isPublished': true,
            'limit': pageSize + 1,
            if (startAfterId != null) 'startAfterId': startAfterId,
          }, const ApiCallOptions(timeout: Duration(seconds: 60)));
      final raw = (res['reviews'] as List? ?? []).whereType<Map>().toList();
      final hasMore = raw.length > pageSize;
      final page = hasMore ? raw.sublist(0, pageSize) : raw;
      final records = page
          .map((e) {
            final m = Map<String, dynamic>.from(e);
            final id = m.remove('id') as String? ?? '';
            return MonthlyReviewModel.tryFromMap(m, id);
          })
          .whereType<MonthlyReviewModel>()
          .toList();
      final cursor = page.isNotEmpty ? page.last['id'] as String? : null;
      return ReviewPage(records: records, cursor: cursor, hasMore: hasMore);
    } catch (e) {
      debugPrint('❌ 사업장 받은 리뷰 페이지 조회 실패: $e');
      // [impl_54 · AUD-4 H2] 실패를 빈 페이지로 돌려주면 관리자 화면이 '리뷰가 없습니다'로 말한다 — 다시 던져
      //   화면의 실패 상태(_hasError · 더 불러오기 실패 토스트)가 받게 한다.
      rethrow;
    }
  }

  /// [CF 이전 2026-07-15] callableGetReviewsForUser (본인은 미공개 포함 가능)
  Future<ReviewPage<MonthlyReviewModel>> getAllReviewsForUserPaged({
    required String targetUserId,
    String? startAfterId,
    int pageSize = 30,
  }) async {
    try {
      final result = await AlfitApi.instance.stats.getReviewsForUser({
            'targetUserId': targetUserId,
            'isPublishedOnly': false,
            'reviewType': ReviewType.ADMIN_TO_USER.name,
            'limit': pageSize,
            if (startAfterId != null) 'startAfterId': startAfterId,
          }, const ApiCallOptions(timeout: Duration(seconds: 15)));
      final reviews = (result['reviews'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final d = Map<String, dynamic>.from(m);
            final id = d.remove('id') as String? ?? '';
            return MonthlyReviewModel.tryFromMap(d, id);
          })
          .whereType<MonthlyReviewModel>()
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return ReviewPage(
        records: reviews,
        cursor: result['lastDocId'] as String?,
        hasMore: result['hasMore'] as bool? ?? false,
      );
    } catch (e) {
      // [AUD-4 M1 · impl_60] 실패를 빈 페이지로 접지 않는다 — 내 근무 평가 화면은 던져진 실패로 '리뷰를 불러오지 못했습니다 ·
      //   다시 시도'(첫 조회) · '리뷰를 더 불러오지 못했습니다'(다음 페이지)를 이미 구분한다. 예전에는 '아직 받은 평가가 없습니다'.
      debugPrint('❌ 근무자 전체 리뷰 조회 실패: $e');
      rethrow;
    }
  }
}

