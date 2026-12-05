// admin_home_summary_service.dart
//
// callableGetAdminHomeSummary를 호출하는 클라이언트 서비스
// OWNER scope는 서버가 auth uid 기준으로 결정 (selectedBusinessId 없음)
// SUB_ADMIN은 effectiveBusinessId를 selectedBusinessId로 전달 → 서버가 membership 검증 후 단일 scope 반환
//
// 사용 예:
//   // OWNER:
//   final summary = await AdminHomeSummaryService().fetchSummary();
//   // SUB_ADMIN:
//   final summary = await AdminHomeSummaryService().fetchSummary(
//     selectedBusinessId: up.effectiveBusinessId,
//   );

import '../api/alfit_api.dart';

import '../models/ui/admin_home_summary_model.dart';

class AdminHomeSummaryService {
  /// Admin Home Summary를 서버에서 가져온다.
  ///
  /// - [selectedBusinessId]: SUB_ADMIN이 특정 사업장 scope를 요청할 때 전달.
  ///   서버가 caller의 subAdminBusinessIds 기반으로 권한 검증 후 해당 사업장만 집계.
  ///   null이면 기존 동작 유지 (OWNER=전체 aggregate, SUB_ADMIN=전체 subAdmin aggregate).
  /// - 반환: [AdminHomeSummaryModel] 또는 예외 throw
  /// - 오류 처리: 호출자가 try-catch로 감싸야 함
  Future<AdminHomeSummaryModel> fetchSummary({String? selectedBusinessId}) async {
    final raw = await ApiTransport.instance.callRaw(ApiFns.callableGetAdminHomeSummary, {
      if (selectedBusinessId != null) 'selectedBusinessId': selectedBusinessId,
    });
    return AdminHomeSummaryModel.fromCallable(raw);
  }
}
