import '../../models/core/application_model.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/business_model.dart';
import '../../models/core/employment_contract_model.dart';
import '../../models/core/id_card_access_request_model.dart';
import '../../models/core/renewal_proposal_model.dart';
import '../../models/core/slot_model.dart';
import '../../models/core/to_model.dart';
import '../../services/contract_service.dart';
import '../../services/firestore_service.dart';
import '../../services/payroll_correction_service.dart';
import '../../utils/perf_log.dart';
import '../../models/core/legal_readiness.dart';

/// [R7-P2-1 P21-E] 지원자 홈의 **원시 외부 읽기 경계**.
///
/// 관리자 쪽 `AdminHomeReads`·`PayrollOverviewReads` 와 같은 형태다 — 홈이 실제로
/// 나가서 읽는 호출만 함수로 들고 있고 **파싱 이전에서 끊는다.** Priority Hero 판정,
/// 주간 7일, 지원현황 집계, 수입, 추천, 실패·부분 문구는 전부 화면에 남는다.
///
/// 실패는 **throw** 한다 — 홈이 호출마다 따로 잡아 이전 값을 유지하고
/// "최신이 아닐 수 있다"고 말한다(0으로 덮지 않는다).
class UserHomeReads {
  const UserHomeReads({
    required this.myApplications,
    required this.myMonthlyAttendances,
    required this.publishedTOs,
    required this.pendingIdCardRequests,
    required this.myRenewalProposals,
    required this.businessById,
    required this.slotsForTO,
    required this.invalidatePublishedTOsCache,
    required this.documentCorrections,
    required this.myContracts,
    this.legalReadiness,
    this.homeBundle,
    this.applicationsRevision,
  });

  /// [12-07 P5] 이 사용자의 내 지원 캐시 무효화 세대(지원·취소·확정 때 오른다) — 일자리 탭과 같은 신호.
  ///   홈이 다시 보일 때 마지막 읽기 뒤 바뀌었으면 홈을 다시 읽는다. null(시험 대역) = 세대 비교 안 함.
  final int Function(String uid)? applicationsRevision;

  /// [CONTRACT-DISPATCH-B4] 오늘 근무 CTA 가 출퇴근 화면과 **같은 계약 판정**을 쓰도록 —
  ///   홈 로드 1회에 합류한다(상시 listener 없음). 실패는 throw — 화면이 '모름'으로 둔다.
  final Future<List<EmploymentContractModel>> Function(String uid) myContracts;

  /// [DU1 VQ] 약관 할 일 카드의 읽기. null 이면 카드가 기존 기본 reader(LegalConsentReads)를 쓴다 — production 은 넘기지 않는다.
  ///   LOCAL 렌더(전후 비교)에서 같은 약관 상태를 고정하려고 둔다.
  final Future<LegalReadiness> Function()? legalReadiness;

  /// [PERF-L9 · impl_15] 홈 1라운드 묶음(`callableGetWorkerHomeBundle`). null(시험 대역 · 옛 구성) = 기존 개별 호출.
  ///   production 은 [FirestoreService.getWorkerHomeBundle] — 구서버면 그 안에서 개별 호출로 폴백한다.
  final Future<WorkerHomeBundle> Function({
    required String uid,
    required String generation,
    required List<({int year, int month})> months,
    bool includeLegal,
    bool includeRenewal,
  })? homeBundle;

  final Future<List<ApplicationModel>> Function(String uid) myApplications;

  final Future<List<AttendanceModel>> Function({
    required String userId,
    required int year,
    required int month,
  }) myMonthlyAttendances;

  final Future<List<TOModel>> Function() publishedTOs;

  final Future<List<IdCardAccessRequestModel>> Function(String uid)
      pendingIdCardRequests;

  /// [R7-P2 잔여 H6] 서류 보완 요청. 홈의 숫자를 만들지 않으므로 **별도 호출**이고,
  ///   화면이 `unawaited` 로 따로 띄운다 — 다른 여섯 읽기의 실패·지연에
  ///   종속되지 않는다. 실패는 throw 하지 않고 `loadFailed` surface 로 온다
  ///   (그 계약을 바꾸지 않는다).
  final Future<DocumentCorrectionSurface> Function() documentCorrections;

  final Future<List<RenewalProposalModel>> Function() myRenewalProposals;

  final Future<BusinessModel?> Function(String businessId) businessById;

  final void Function() invalidatePublishedTOsCache;

  /// [R7-P4.4E.8A] flex 공고의 **그 날짜 근무 목록**.
  ///
  ///   새 reader 를 만들지 않았다 — 공고 상세(`JobPostingReads.slots`)가 쓰는
  ///   `svc.getSlots` 를 그대로 가져왔다.
  ///   홈은 이것을 **내가 활성 지원을 가진 공고에만** 부른다. 모든 후보
  ///   공고마다 부르면 공고 수만큼 읽기가 늘어난다(N+1) — 그건 하지 않는다.
  final Future<List<SlotModel>> Function(String toId) slotsForTO;

  factory UserHomeReads.of([FirestoreService? service]) {
    final svc = service ?? FirestoreService();
    return UserHomeReads(
      myApplications: svc.getMyApplications,
      applicationsRevision: svc.myApplicationsGenerationOf,
      // 공고 상세가 쓰는 것과 **같은 호출**이다 — 새 reader 를 만들지 않았다.
      slotsForTO: (toId) => svc.getSlots(toId, visibleOnly: true),
      myMonthlyAttendances: ({
        required String userId,
        required int year,
        required int month,
      }) =>
          svc.getMyMonthlyAttendances(userId: userId, year: year, month: month),
      publishedTOs: svc.getPublishedTOs,
      pendingIdCardRequests: svc.getPendingIdCardRequestsForUser,
      myRenewalProposals: svc.getMyRenewalProposals,
      businessById: svc.getBusinessByIdOrThrow, // [R6 J14] 실패는 던짐 — 홈은 사업장별로 그 카드 정보만 생략
      invalidatePublishedTOsCache: svc.invalidatePublishedTOsCache,
      // 같은 정적 호출을 그대로 쓴다 — uid·시점·캐시 계약을 바꾸지 않는다.
      documentCorrections: () => PerfLog.timed('PERF_WHOME.call', 'documentCorrections',
          PayrollCorrectionService.loadMine),
      myContracts: (uid) => ContractService().getByWorker(uid),
      // [PERF-L9 · impl_15] · [PERF_WHOME · BUNDLE1] 묶음 호출 소요 한 줄(ALFIT_PERF 빌드에서만).
      homeBundle: ({
        required String uid,
        required String generation,
        required List<({int year, int month})> months,
        bool includeLegal = false,
        bool includeRenewal = false,
      }) =>
          PerfLog.timed('PERF_WHOME.call', 'workerHomeBundle', () => svc.getWorkerHomeBundle(
              uid: uid, generation: generation, months: months,
              includeLegal: includeLegal, includeRenewal: includeRenewal)),
    );
  }
}
