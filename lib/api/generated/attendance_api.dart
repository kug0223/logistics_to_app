// 생성 파일 — 손으로 고치지 않는다. 정본: tools/api_gen/alfit_api_spec.tsv
// 다시 만들기: dart run tools/api_gen/gen_alfit_api.dart (test/api/api_codegen_drift_test.dart 가 대조)

import '../../services/read_bundle_hub.dart';
import '../api_transport.dart';
import 'api_fns.dart';

/// 영역 attendance — 서버 함수 22.
class AttendanceApi {
  const AttendanceApi(this._t);
  final ApiTransport _t;

  /// `callableAdminHasAttendanceRecord` · 읽기 · 60초
  Future<Map<String, dynamic>> adminHasAttendanceRecord([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableAdminHasAttendanceRecord, data, timeout: options.timeout);

  /// `callableBatchAdjustAttendanceTime` · 쓰기 · 60초
  Future<Map<String, dynamic>> batchAdjustAttendanceTime([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBatchAdjustAttendanceTime, data, timeout: options.timeout);

  /// `callableBatchAdminConfirm` · 쓰기 · 60초
  Future<Map<String, dynamic>> batchAdminConfirm([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBatchAdminConfirm, data, timeout: options.timeout);

  /// `callableBatchCancelNoShow` · 쓰기 · 60초
  Future<Map<String, dynamic>> batchCancelNoShow([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBatchCancelNoShow, data, timeout: options.timeout);

  /// `callableBatchCheckIn` · 쓰기 · 60초
  Future<Map<String, dynamic>> batchCheckIn([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBatchCheckIn, data, timeout: options.timeout);

  /// `callableBatchCheckOut` · 쓰기 · 60초
  Future<Map<String, dynamic>> batchCheckOut([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBatchCheckOut, data, timeout: options.timeout);

  /// `callableBatchResetAttendance` · 쓰기 · 60초
  Future<Map<String, dynamic>> batchResetAttendance([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBatchResetAttendance, data, timeout: options.timeout);

  /// `callableBatchSetNoShow` · 쓰기 · 60초
  Future<Map<String, dynamic>> batchSetNoShow([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableBatchSetNoShow, data, timeout: options.timeout);

  /// `callableCheckIn` · 쓰기 · 30초
  Future<Map<String, dynamic>> checkIn([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCheckIn, data, timeout: options.timeout);

  /// `callableCheckOut` · 쓰기 · 30초
  Future<Map<String, dynamic>> checkOut([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableCheckOut, data, timeout: options.timeout);

  /// `callableConfirmAttendancePolicy` · 쓰기 · 60초
  Future<Map<String, dynamic>> confirmAttendancePolicy([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableConfirmAttendancePolicy, data, timeout: options.timeout);

  /// `callableGetAdminAttendances` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getAdminAttendances([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAdminAttendances, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetAdminAttendances` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getAdminAttendancesItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetAdminAttendances.name, data);

  /// `callableGetAttendanceForClosing` · 읽기 · 60초
  Future<Map<String, dynamic>> getAttendanceForClosing([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetAttendanceForClosing, data, timeout: options.timeout);

  /// `callableGetDayStaffingDetail` · 읽기 · 30초 · 묶음 경유
  Future<Map<String, dynamic>> getDayStaffingDetail([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetDayStaffingDetail, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `callableGetDayStaffingDetail` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getDayStaffingDetailItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.callableGetDayStaffingDetail.name, data);

  /// `callableGetStaffingReadiness` · 읽기 · 60초
  Future<Map<String, dynamic>> getStaffingReadiness([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableGetStaffingReadiness, data, timeout: options.timeout);

  /// `callableMigrateNoShowLedger` · 쓰기 · 540초
  Future<Map<String, dynamic>> migrateNoShowLedger([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableMigrateNoShowLedger, data, timeout: options.timeout);

  /// `callableReleaseManualRestriction` · 쓰기 · 60초
  Future<Map<String, dynamic>> releaseManualRestriction([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableReleaseManualRestriction, data, timeout: options.timeout);

  /// `callableReleaseNoshowSeat` · 쓰기 · 20초
  Future<Map<String, dynamic>> releaseNoshowSeat([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableReleaseNoshowSeat, data, timeout: options.timeout);

  /// `callableReportLate` · 쓰기 · 10초
  Future<Map<String, dynamic>> reportLate([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableReportLate, data, timeout: options.timeout);

  /// `callableResetPenalty` · 쓰기 · 60초
  Future<Map<String, dynamic>> resetPenalty([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableResetPenalty, data, timeout: options.timeout);

  /// `callableWorkerHasAttendanceRecord` · 읽기 · 10초
  Future<Map<String, dynamic>> workerHasAttendanceRecord([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.callableWorkerHasAttendanceRecord, data, timeout: options.timeout);

  /// `getMyMonthlyAttendances` · 읽기 · 15초 · 묶음 경유
  Future<Map<String, dynamic>> getMyMonthlyAttendances([Map<String, dynamic>? data, ApiCallOptions options = const ApiCallOptions()]) =>
      _t.call(ApiFns.getMyMonthlyAttendances, data, timeout: options.timeout, viaBundle: options.viaBundle);

  /// `getMyMonthlyAttendances` 미리 받기 항목(AlfitApi.readBundle.prefetch).
  ReadBundleItem getMyMonthlyAttendancesItem([Map<String, dynamic> data = const {}]) => ReadBundleItem(ApiFns.getMyMonthlyAttendances.name, data);
}
