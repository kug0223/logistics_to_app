// [A2 CALL · 2026-12-03] 서버 호출 창구 — 이 묶음 하나로 가져다 쓴다.
//   AlfitApi.instance.<영역>.<함수>(data) · 미리 받기 AlfitApi.instance.readBundle.prefetch([...Item(data)]).
//   명세 정본 tools/api_gen/alfit_api_spec.tsv → 생성 lib/api/generated/. 구조 시험 test/arch/api_gateway_guard_test.dart.
//   [A4 ERR] 결과형 ApiResult/ApiError · 분류표 · 사유 코드 ApiReason — 화면 표시는 widgets/common/api_error_view.dart.
export 'api_fn.dart';
export 'api_transport.dart';
export 'generated/alfit_api_root.dart';
export 'generated/api_fns.dart';
export 'read_bundle_api.dart';
export 'api_error_classifier.dart' show apiErrorKindByCode, apiErrorOf, classifyApiError;
export 'api_code.dart';
export 'api_reason.dart';
export 'api_result.dart';
export '../widgets/common/api_error_view.dart';
