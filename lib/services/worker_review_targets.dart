import 'package:flutter/foundation.dart';

import '../api/alfit_api.dart';
import '../models/core/monthly_review_model.dart';
import '../models/core/review_request_model.dart';
import '../time/time.dart';
import 'monthly_review_service.dart';

/// [DECIDE1 DR-1 · SCAN_date_range_permission_audit_1 §2] 근무자 상세의 '리뷰 작성 여부'·'리뷰 열기'가 고르는 대상.
///
///   예전에는 상세 두 곳이 '지금 기준 5일 규칙·1월이면 작년 12월'(기기 성분)로 연·월을 만들었다 — 서버가 실제로
///   만든 요청(review_requests · 키 `${businessId}_${workerId}_${year}_${month}` · 단기 근무월 · 급여 확정 근무월 ·
///   장기 종료월)과 달라 작성했어도 '미작성'이거나 반대일 수 있었다.
///   이제 **실제 요청과 이미 쓴 리뷰의 연·월·id** 로 표시와 열기를 같이 정한다.
@immutable
class WorkerReviewTarget {
  const WorkerReviewTarget({
    required this.year,
    required this.month,
    this.request,
    this.review,
  });

  final int year;
  final int month;

  /// 아직 쓰지 않은 유효 요청(관리자 미작성 · 기한 안). 새로 쓸 때 requestId 로 넘긴다.
  final ReviewRequestModel? request;

  /// 이미 쓴 리뷰(관리자 → 근무자). 있으면 열람한다 — 요청이 없어도 연다.
  final MonthlyReviewModel? review;

  bool get isWritten => review != null;
  bool get isWritable => review == null && request != null;
  String? get requestId => request?.id;
}

/// 표시 상태 — null = 확인 못 함(읽기 실패).
enum WorkerReviewState {
  /// 쓸 수 있는 요청이 있다 → '리뷰 작성'.
  writable,

  /// 쓸 요청은 없고 이미 쓴 리뷰가 있다 → '리뷰 확인'.
  written,

  /// 요청도 리뷰도 없다 → '리뷰 작성'(누르면 안내).
  none,
}

abstract final class WorkerReviewTargets {
  /// 순수 결정 — 같은 입력이면 표시와 열기가 같은 대상을 고른다.
  ///
  ///   [requests] 사업장의 관리자 미작성 요청(목록 화면과 같은 출처) · [reviews] 이 사업장이 쓴 리뷰.
  ///   근무자·사업장이 다른 것, 기한이 지난 요청(목록 화면에서도 쓸 수 없음)은 뺀다.
  ///   [onlyMonth] 가 있으면 그 달만(단기 = 근무일 KST 월). 결과는 최근 달 먼저.
  static List<WorkerReviewTarget> resolve({
    required String businessId,
    required String workerId,
    required Iterable<ReviewRequestModel> requests,
    required Iterable<MonthlyReviewModel> reviews,
    ({int year, int month})? onlyMonth,
    DateTime? now,
  }) {
    final at = now ?? AppClock.now();
    bool inScope(int y, int m) =>
        onlyMonth == null || (onlyMonth.year == y && onlyMonth.month == m);
    final reqBy = <(int, int), ReviewRequestModel>{};
    for (final r in requests) {
      if (r.businessId != businessId || r.workerId != workerId) continue;
      if (r.adminStatus != ReviewPartyStatus.pending) continue;
      if (at.isAfter(r.deadline)) continue;
      if (!inScope(r.reviewYear, r.reviewMonth)) continue;
      reqBy[(r.reviewYear, r.reviewMonth)] = r;
    }
    final revBy = <(int, int), MonthlyReviewModel>{};
    for (final v in reviews) {
      if (v.businessId != businessId || v.targetUserId != workerId) continue;
      if (v.reviewType != ReviewType.ADMIN_TO_USER) continue;
      if (!inScope(v.reviewYear, v.reviewMonth)) continue;
      revBy[(v.reviewYear, v.reviewMonth)] = v;
    }
    final keys = {...reqBy.keys, ...revBy.keys}.toList()
      ..sort((a, b) => a.$1 != b.$1 ? b.$1.compareTo(a.$1) : b.$2.compareTo(a.$2));
    return [
      for (final k in keys)
        WorkerReviewTarget(year: k.$1, month: k.$2, review: revBy[k], request: revBy[k] == null ? reqBy[k] : null),
    ];
  }

  /// 버튼 표시 — 쓸 요청이 하나라도 있으면 작성, 아니면 쓴 리뷰가 있으면 확인.
  static WorkerReviewState stateOf(List<WorkerReviewTarget> targets) {
    if (targets.any((t) => t.isWritable)) return WorkerReviewState.writable;
    if (targets.any((t) => t.isWritten)) return WorkerReviewState.written;
    return WorkerReviewState.none;
  }

  /// 단기 근무의 후보 달 — 근무일의 **KST** 연·월(서버 요청 키와 같은 축 · 기기 시간대 무관).
  static ({int year, int month}) shortTermMonth(DateTime workDate) {
    final d = Kst.dayOf(workDate);
    return (year: d.year, month: d.month);
  }

  /// 읽기 — 단기는 근무월 키 두 건을 직접(요청 · 리뷰 문서 id 가 같은 키), 장기는 사업장 목록 화면과 같은
  ///   미작성 요청 목록 + 이 근무자에게 쓴 리뷰 목록. 실패면 [ApiFailure] — '미작성'으로 접지 않는다.
  static Future<ApiResult<List<WorkerReviewTarget>>> load({
    required String businessId,
    required String workerId,
    required bool isLongTerm,
    required DateTime workDate,
    MonthlyReviewService? service,
  }) async {
    final svc = service ?? MonthlyReviewService();
    if (!isLongTerm) {
      final m = shortTermMonth(workDate);
      final key = ReviewRequestModel.generateKey(
          businessId: businessId, workerId: workerId, year: m.year, month: m.month);
      final reviewKey = MonthlyReviewModel.generateKeyForUser(
          businessId: businessId, targetUserId: workerId, year: m.year, month: m.month);
      final req = await svc.loadReviewRequest(key);
      if (req case ApiFailure(:final error)) return ApiResult.failure(error);
      final rev = await svc.loadReviewById(reviewKey);
      if (rev case ApiFailure(:final error)) return ApiResult.failure(error);
      return ApiResult.ok(resolve(
        businessId: businessId,
        workerId: workerId,
        requests: [if (req.valueOrNull case final r?) r],
        reviews: [if (rev.valueOrNull case final v?) v],
        onlyMonth: m,
      ));
    }
    return ApiResult.guard(() async {
      final results = await Future.wait([
        svc.getPendingRequestsForBusiness(businessId),
        svc.getAdminReviewsForWorker(businessId: businessId, workerId: workerId),
      ]);
      return resolve(
        businessId: businessId,
        workerId: workerId,
        requests: results[0].whereType<ReviewRequestModel>(),
        reviews: results[1].whereType<MonthlyReviewModel>(),
      );
    });
  }

  /// 표시 문구 — 'YYYY년 M월'.
  static String monthLabel(WorkerReviewTarget t) => '${t.year}년 ${t.month}월';

  /// 요청도 리뷰도 없을 때 안내.
  static const String noRequestMessage = '아직 작성할 리뷰 요청이 없어요 · 급여 확정 뒤 요청이 오면 리뷰 관리에서 작성할 수 있어요';
}
