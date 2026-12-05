import '../../models/core/application_model.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/business_model.dart';
import '../../models/core/contract_template_model.dart';
import '../../models/ui/admin_home_summary_model.dart';
import '../../models/ui/day_staffing_row.dart';
import '../../models/ui/staffing_readiness_model.dart';
import '../../services/admin_home_summary_service.dart';
import '../../services/business_posting_readiness.dart';
import '../../services/contract_template_service.dart';
import '../../services/firestore_service.dart';
import '../../services/staffing_readiness_service.dart';
import '../../services/work_detail_time_service.dart';
import '../../utils/perf_log.dart';
import '../../utils/tour_helper.dart';
import '../legal/legal_consent_reads.dart';
import 'package:flutter/foundation.dart';
import '../../models/core/legal_readiness.dart';

/// [R7-P1-4 H4] 관리자 홈의 **원시 외부 읽기 경계**.
///
/// P1-3 의 `AttendanceReads` · 8차의 `DayApplicantsReads` 와 같은 형태다 —
/// 홈이 실제로 나가서 읽는 7개 호출만 함수로 들고 있고, **파싱 이전에서 끊는다.**
/// 병합·파생·수치·문구·권한 판정·탭 분류는 전부 화면에 남는다. 그래야 테스트가
/// 화면의 계약을 검증하고, 테스트용 복제본을 검증하지 않는다.
///
/// 기본값은 production owner 그대로다(`AdminHomeReads.of()`), 테스트만 대체한다.
class AdminHomeReads {
  const AdminHomeReads({
    required this.summary,
    required this.businessesByIds,
    required this.staffingReadiness,
    required this.attendanceByDate,
    required this.confirmedWorkers,
    required this.workDetailTimes,
    required this.postingReadiness,
    required this.contractTemplates,
    required this.tourCompleted,
    this.clock,
    this.legalReadiness,
    this.dayStaffing,
    this.beginRound,
    this.endRound,
  });

  /// [BUNDLE1] 관리자 홈 회차 시작 — production 은 묶음(`callableGetAdminHomeBundle`) 하나를 출발시키고,
  ///   아래 읽기들이 그 회차의 섹션을 한 번씩 꺼내 쓴다(없거나 못 쓰면 원래 개별 호출). null(시험 대역) = 회차 없음.
  final void Function(AdminHomeRoundRequest request)? beginRound;

  /// [BUNDLE1] 회차 닫기(홈 dispose).
  final void Function()? endRound;

  /// [U304b-A] CF `callableGetDayStaffingDetail` — 그날의 업무 회차(사업장 하나).
  ///
  ///   홈 `오늘의 근무` 카드의 업무·배정·시간 분할이 `업무별 현황`(일자별 인력 현황
  ///   다이얼로그)과 **같은 원천**을 읽게 하는 자리다. 실패는 throw(빈 목록 = 그날 회차 없음).
  ///   null 이면 이 원천이 연결되지 않은 것이다 — 홈은 업무 현황을 '확인하지 못했어요'로
  ///   말한다(0건으로 꾸미지 않는다). production(`AdminHomeReads.of`)은 항상 연결한다.
  final Future<List<DayStaffingRow>> Function({
    required String businessId,
    required int dayStartMs,
  })? dayStaffing;

  /// [DU1 VQ] 오늘 기준 시각. null 이면 AppClock.now — production 은 넘기지 않는다(LOCAL 렌더 동일 조건용).
  final DateTime Function()? clock;

  /// [DU1 VQ] 약관 할 일 카드 읽기. null 이면 카드 기본 reader — production 은 넘기지 않는다.
  final Future<LegalReadiness> Function()? legalReadiness;

  /// CF `callableGetAdminHomeSummary` — 처리할 일 canonical.
  final Future<AdminHomeSummaryModel> Function({String? selectedBusinessId})
      summary;

  /// 관리 사업장 조회. 실패는 throw 로 올라온다(빈 목록으로 삼키지 않는다).
  final Future<List<BusinessModel>> Function(List<String> ids) businessesByIds;

  /// CF `callableGetStaffingReadiness` — 오늘/D+1~D+7 인력.
  final Future<StaffingReadinessModel> Function({String? selectedBusinessId})
      staffingReadiness;

  final Future<List<AttendanceModel>> Function({
    required String businessId,
    required DateTime date,
  }) attendanceByDate;

  final Future<List<ApplicationModel>> Function({
    required DateTime date,
    required String businessId,
  }) confirmedWorkers;

  final Future<Map<String, dynamic>> Function(List<ApplicationModel> workers)
      workDetailTimes;

  final Future<Map<String, BusinessPostingReadiness>> Function(
      List<BusinessModel> businesses) postingReadiness;

  final Future<List<ContractTemplateModel>> Function(String businessId)
      contractTemplates;

  /// 관리자 홈 투어를 이미 봤는지(로컬 저장소 한 줄).
  /// **데이터의 전제가 아니다** — 이 future 가 늦거나 던져도 수치 조회는 진행된다.
  final Future<bool> Function() tourCompleted;

  factory AdminHomeReads.of(
    FirestoreService svc, {
    AdminHomeSummaryService? summaryService,
    ContractTemplateService? templateService,
  }) {
    final summarySvc = summaryService ?? AdminHomeSummaryService();
    final templateSvc = templateService ?? ContractTemplateService();
    // 호출마다 소요·성공·건수 한 줄(ALFIT_PERF 빌드에서만 · 꺼지면 그대로 통과).
    //   [BUNDLE1] 묶음 회차에서 꺼낸 섹션도 같은 이름으로 남는다(소요 = 묶음 도착까지) — 묶음 자체는 call=adminHomeBundle.
    const ev = 'PERF_HOME.call';
    final hub = AdminHomeBundleHub.instance;
    bool day(AdminHomeRound r, DateTime date) =>
        r.dayStartMs == AdminHomeBundleHub.dayStartOf(date);
    return AdminHomeReads(
      beginRound: hub.begin,
      endRound: hub.end,
      summary: ({String? selectedBusinessId}) => PerfLog.timed(ev, 'summary',
          () => hub.takeOr<AdminHomeSummaryModel>('summary',
              path: const ['summary'],
              matches: (r) => AdminHomeBundleHub.hasSection(r, 'summary') &&
                  r.req.selectedBusinessId == selectedBusinessId,
              parse: (d) => AdminHomeSummaryModel.fromMap(Map<String, dynamic>.from(d as Map)),
              direct: () => summarySvc.fetchSummary(selectedBusinessId: selectedBusinessId))),
      businessesByIds: (ids) => PerfLog.timed(ev, 'businesses',
          () => hub.takeOr<List<BusinessModel>>('businesses',
              path: const ['businesses'],
              matches: (r) => AdminHomeBundleHub.hasSection(r, 'businesses') &&
                  AdminHomeBundleHub.sameIds(r.req.businessIds, ids),
              parse: parseBundleBusinesses,
              direct: () => svc.getBusinessesByIdsOrThrow(ids)),
          count: (r) => r.length),
      staffingReadiness: ({String? selectedBusinessId}) => PerfLog.timed(
          ev, 'staffingReadiness',
          () => hub.takeOr<StaffingReadinessModel>('staffing',
              path: const ['staffing'],
              matches: (r) => AdminHomeBundleHub.hasSection(r, 'staffing') &&
                  r.req.selectedBusinessId == selectedBusinessId,
              parse: StaffingReadinessModel.fromData,
              direct: () => StaffingReadinessService.fetchReadiness(
                  selectedBusinessId: selectedBusinessId))),
      attendanceByDate: ({required String businessId, required DateTime date}) =>
          PerfLog.timed(ev, 'attendanceByDate',
              () => hub.takeOr<List<AttendanceModel>>('attendance:$businessId',
                  path: ['perBusiness', businessId, 'attendance'],
                  matches: (r) => AdminHomeBundleHub.hasSection(r, 'attendance') &&
                      AdminHomeBundleHub.hasBiz(r, businessId) && day(r, date),
                  parse: (d) {
                    final m = d as Map;
                    if (m['limitReached'] == true) {
                      debugPrint('⚠️ callableGetAdminAttendances: limit(10000) 도달 — 데이터 누락 가능 (bizId=$businessId)');
                    }
                    return parseAdminAttendanceItems(m['items'] as List?);
                  },
                  direct: () => svc.getAttendanceByDate(businessId: businessId, date: date)),
              count: (r) => r.length),
      confirmedWorkers: ({required DateTime date, required String businessId}) =>
          PerfLog.timed(ev, 'confirmedWorkers',
              () => hub.takeOr<List<ApplicationModel>>('roster:$businessId',
                  path: ['perBusiness', businessId, 'roster'],
                  matches: (r) => AdminHomeBundleHub.hasSection(r, 'attendance') &&
                      AdminHomeBundleHub.hasBiz(r, businessId) && day(r, date),
                  parse: (d) {
                    final m = d as Map;
                    return ApplicationFirestore.confirmedWorkersFromRaw(
                        date: date,
                        shortRaw: m['short'] as List? ?? const [],
                        longRaw: m['long'] as List? ?? const []);
                  },
                  direct: () => svc.getConfirmedWorkersByDateAndBusinessOrThrow(
                      date: date, businessId: businessId)),
              count: (r) => r.length),
      workDetailTimes: (workers) => hub.takeOr<Map<String, dynamic>>('workDetailTimes',
          path: const ['workDetailTimes'],
          matches: (r) => AdminHomeBundleHub.hasSection(r, 'attendance'),
          parse: (d) {
            final raw = parseBundleWorkDetailRaw(d);
            return WorkDetailTimeService.loadFromRaw(workers,
                slots: raw.slots, tos: raw.tos, slotMissing: raw.slotMissing, toMissing: raw.toMissing);
          },
          direct: () => WorkDetailTimeService.load(workers),
          directOnSectionError: true),
      postingReadiness: (businesses) => PerfLog.timed(ev, 'postingReadiness',
          () async => Map.fromEntries(await Future.wait(businesses.map((biz) async => MapEntry(
              biz.id,
              await hub.takeOr<BusinessPostingReadiness>('readiness:${biz.id}',
                  path: ['perBusiness', biz.id, 'readiness'],
                  matches: (r) => AdminHomeBundleHub.hasSection(r, 'readiness') &&
                      AdminHomeBundleHub.hasBiz(r, biz.id),
                  parse: (d) => BusinessPostingReadiness.fromBundleFacts(biz, d as Map),
                  direct: () => BusinessPostingReadiness.forBusiness(biz, svc),
                  directOnSectionError: true))))),
          count: (r) => r.length),
      contractTemplates: (businessId) => hub.takeOr<List<ContractTemplateModel>>('templates:$businessId',
          path: ['perBusiness', businessId, 'templates'],
          matches: (r) => AdminHomeBundleHub.hasSection(r, 'readiness') &&
              AdminHomeBundleHub.hasBiz(r, businessId),
          // 홈 준비 판정이 쓰는 것은 '신규 계약에 쓸 수 있는 종류인가' 하나다 — 앱 해석이 버리는 문서(ok:false)는 뺀다.
          parse: (d) => [
            for (final x in ((d as Map)['types'] as List? ?? const []).whereType<Map>())
              if (x['ok'] == true)
                ContractTemplateModel(
                  id: '',
                  businessId: businessId,
                  name: '',
                  templateType: x['t'] as String? ?? ContractTemplateType.daily,
                  articles: const [],
                  createdAt: DateTime.fromMillisecondsSinceEpoch(0),
                ),
          ],
          direct: () => templateSvc.getTemplates(businessId)),
      tourCompleted: () => TourHelper.isCompleted(TourHelper.adminHome),
      legalReadiness: () => hub.takeOr<LegalReadiness>('legalReadiness',
          path: const ['legalReadiness'],
          matches: (r) => AdminHomeBundleHub.hasSection(r, 'legalReadiness'),
          parse: (d) => LegalReadiness.fromServer(d as Map?),
          direct: LegalConsentReads.of().readiness),
      dayStaffing: ({required String businessId, required int dayStartMs}) =>
          PerfLog.timed(ev, 'dayStaffing',
              () => hub.takeOr<List<DayStaffingRow>>('units:$businessId',
                  path: ['perBusiness', businessId, 'units'],
                  matches: (r) => AdminHomeBundleHub.hasSection(r, 'units') &&
                      AdminHomeBundleHub.hasBiz(r, businessId) && r.dayStartMs == dayStartMs,
                  parse: parseDayStaffingRows,
                  direct: () => svc.getDayStaffingDetail(
                      businessId: businessId, dayStartMs: dayStartMs)),
              count: (r) => r.length),
    );
  }
}
