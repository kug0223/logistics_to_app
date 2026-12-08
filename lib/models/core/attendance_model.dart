import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'wage_detail_model.dart';
import '../../utils/firestore_helper.dart';
import '../../time/time.dart';
import '../../presentation/money_format.dart';
import '../../presentation/status_tables.dart' show StatusPresentations;

/// 출근 기록 모델
///
/// ## 시간 필드 설계 (v2 — DateTime 기반)
///
/// 모든 시각은 [DateTime] (Firestore Timestamp)으로 저장한다.
/// - [checkInAt]        : 반올림 적용 후 최종 출근 시각 (관리자 수정 가능)
/// - [checkOutAt]       : 반올림 적용 후 최종 퇴근 시각 (관리자 수정 가능)
/// - [originalCheckInAt]: GPS/비콘 원본 출근 시각 (절대 불변)
/// - [originalCheckOutAt]: GPS/비콘 원본 퇴근 시각 (절대 불변)
///
/// 표시용 "HH:mm" 문자열은 getter [checkIn] / [checkOut] 등을 사용한다.
/// 날짜가 포함된 [DateTime]을 사용하므로 야간 교대·자정 출근 등
/// 모든 경계가 특수 처리 없이 올바르게 계산된다.
class AttendanceModel {
  // ── DB status 상수 ──────────────────────────────────────────
  static const String statusPresent    = 'present';
  static const String statusLate       = 'late';
  static const String statusEarlyLeave = 'early_leave';
  static const String statusAbsent     = 'absent';
  static const String statusNoShow     = 'NO_SHOW';
  /// 출근 기록은 있고 퇴근이 없어 스케줄러(processMissedCheckouts)가 표시한 상태 — 결근이 아니다.
  static const String statusMissedCheckout = 'missed_checkout';
  /// [P2-귀책 · 판정302 §2-2] 출근 기록이 없지만 **사업주 쪽 원인**(계약 미발송·사업주 미서명·좌표 없음·
  ///   관리자 기록 사업장·운영 종료)으로 출근이 막혔을 수 있는 근무 — 서버 자동 판정이 노쇼 대신 쓴다.
  ///   급여 미확정(wageStatus 없음) · 벌점 0 · 관리자가 출근 입력/결근/노쇼로 정리한다. 원인 = noShowReviewCause.
  static const String statusNoShowReview = 'NO_SHOW_REVIEW';
  /// [UNKNOWN-ATTENDANCE] 저장된 status 가 없거나 알 수 없는 값 — **클라이언트 표시 전용, DB 에 쓰지 않는다.**
  ///   통계가 원본에서 status 를 확인하지 못했을 때만 붙인다(fromMap 의 'absent' 기본값은 그대로).
  static const String statusUnconfirmed = 'attendance_unconfirmed';

  /// [UNKNOWN-ATTENDANCE] 서버가 근태 문서에 쓰는 status 여섯 가지. 그 밖(없음·빈 값·모르는 값)은
  ///   '근태 확인 필요' — 결근도 출근도 아니다.
  static const Set<String> knownStatuses = {
    statusPresent, statusLate, statusEarlyLeave, statusAbsent, statusNoShow, statusMissedCheckout,
    statusNoShowReview,
  };

  /// [ATTENDANCE-UNKNOWN-DEST.28] **원본 map** 의 status 를 화면 표시용으로 고른다 — 모르면 [statusUnconfirmed].
  ///   `fromMap` 은 status 가 없으면 'absent' 로 채우므로(기본값은 그대로 둔다), 결근과 '모름'을 가려야 하는
  ///   표시 경로(통계·당일 근태 화면)는 파싱 **전에** 이것을 거친다. DB 에 쓰지 않는다.
  static String displayStatusOfRaw(Object? raw) =>
      raw is String && knownStatuses.contains(raw) ? raw : statusUnconfirmed;

  // ── wageStatus 상수 ─────────────────────────────────────────
  static const String wagePending     = 'pending';
  static const String wageCalculated  = 'calculated';
  static const String wageConfirmed   = 'confirmed';
  static const String wageTransferred = 'transferred';

  /// [R7-P1-4 §11] **실제로 일했고 그 근무가 마감됐는가** — canonical 판정.
  ///
  /// 서버의 `srvIsActualFinalizedWork`와 **같은 식**이다. 리뷰 자격·실근무일
  /// 집계처럼 "이 사람이 여기서 일한 적이 있는가"를 묻는 모든 곳이 이것 하나를
  /// 쓴다. 클라이언트가 다른 식을 쓰면 서버는 리뷰를 거부하는데 화면은
  /// `리뷰미작성`이라고 재촉하는 상태가 된다.
  ///
  /// 두 조건을 **함께** 본다:
  ///   · status가 실제 출근 계열인가 (present·late·early_leave)
  ///   · 그 근무의 급여가 마감됐는가 (confirmed·transferred)
  ///
  /// wageStatus만 보면 NO_SHOW가 실근무로 새어 들어온다.
  /// `callableBatchSetNoShow`는 status를 NO_SHOW로 두면서 wageStatus는
  /// `confirmed`로 쓰기 때문이다(금액 0으로 마감된 것은 맞다).
  /// 반대로 status만 보면 아직 마감되지 않은 오늘 근무가 섞인다.
  static bool isActualFinalizedWork(String? status, String? wageStatus) {
    final worked = status == statusPresent ||
        status == statusLate ||
        status == statusEarlyLeave;
    if (!worked) return false;
    return wageStatus == wageConfirmed || wageStatus == wageTransferred;
  }

  /// [REVIEW-ABSENCE-METRIC] 관리자 월간 리뷰 작성창의 근태 요약 — **근무일과 같은**
  ///   실근무 확정 행([isActualFinalizedWork])에서만 센다.
  ///
  ///   정시 = present·early_leave, 지각 = late — 월간 통계(`admin_stats_service`)와 같은 분류.
  ///   그래서 workDays == onTime + late 이고, 작성창의 `근무일 − 정시 − 지각` 은 0 이다.
  ///   예전엔 진입점이 정시·지각을 넘기지 않아(0·0) **근무한 날 전부가 결근**으로 그려졌다.
  ///
  ///   노쇼·결근 status 는 근무일에 들어가지 않으므로 여기서 결근 수를 만들지 않는다
  ///   (작성창의 `결근` 정의는 제품 결정 대상).
  /// [REVIEW-WORKER-SUMMARY] `callableGetWorkerReviewSummary` 응답 해석 — 근로자 상세 경로.
  ///
  ///   summaryVersion ≥ 2 : 서버가 [reviewAttendanceSummary] 와 같은 기준으로 센
  ///                        실근무·정시·지각을 그대로 쓴다.
  ///   그 밖(구 서버)      : 근무일은 `confirmedWorkDayCount`(wageStatus 만 — 노쇼·결근이
  ///                        섞일 수 있음)뿐이고 정시·지각은 **모른다(null)**.
  ///                        예전처럼 정시 = 근무일 전체로 추측하지 않는다.
  static ({int workDays, int? onTime, int? late}) parseWorkerReviewSummary(
      Map? data) {
    final d = data ?? const {};
    final v = d['summaryVersion'];
    final a = d['actualWorkDayCount'], o = d['onTimeCount'], l = d['lateCount'];
    if (v is num && v >= 2 && a is num && o is num && l is num) {
      return (workDays: a.toInt(), onTime: o.toInt(), late: l.toInt());
    }
    final legacy = d['confirmedWorkDayCount'];
    return (workDays: legacy is num ? legacy.toInt() : 0, onTime: null, late: null);
  }

  static ({int workDays, int onTime, int late}) reviewAttendanceSummary(
      Iterable<Map> items) {
    var onTime = 0, late = 0;
    for (final m in items) {
      final status = m['status'] as String?;
      if (!isActualFinalizedWork(status, m['wageStatus'] as String?)) continue;
      if (status == statusLate) {
        late++;
      } else {
        onTime++;
      }
    }
    return (workDays: onTime + late, onTime: onTime, late: late);
  }

  final String id;
  final String applicationId;
  final String userId;
  final String businessId;
  final String businessName;

  // 근무 정보
  final DateTime workDate;
  final String workType;

  // ── 출근 시각 (DateTime 기반) ────────────────────────────────
  /// 반올림 적용 후 최종 출근 시각 (Firestore: Timestamp)
  final DateTime? checkInAt;
  /// GPS/비콘 원본 출근 시각 — 절대 불변
  final DateTime? originalCheckInAt;
  final double? checkInLat;
  final double? checkInLng;
  final String? checkInMethod;   // "gps" | "beacon" | "manual"

  // ── 퇴근 시각 (DateTime 기반) ────────────────────────────────
  /// 반올림 적용 후 최종 퇴근 시각 (Firestore: Timestamp)
  final DateTime? checkOutAt;
  /// GPS/비콘 원본 퇴근 시각 — 절대 불변
  final DateTime? originalCheckOutAt;
  final double? checkOutLat;
  final double? checkOutLng;
  final String? checkOutMethod;  // "gps" | "beacon" | "manual"

  // 상태
  final String status;
  final bool isZeroWork;

  // 수정 관리
  final bool isModified;
  final bool modifyRequested;
  final String? modifyReason;
  final String? modifiedBy;
  final DateTime? modifiedAt;

  // 급여 계산
  final double? workHours;
  final int? calculatedWage;     // ⚠️ 하위 호환용 (deprecated)

  // 관리자 확인 (⚠️ 하위 호환용 - deprecated)
  final String? confirmedBy;
  final DateTime? confirmedAt;

  // 급여 관련
  final String wageStatus;
  final int? finalWage;
  final WageDetailModel? wageDetail;
  final String? yearMonth;

  // 관리자 확인 플래그
  final bool adminConfirmed;

  // 지급 예정일
  final DateTime? paymentDueDate;

  // 송금 관련
  final DateTime? transferDate;
  final String? transferNote;
  final String? transferredBy;

  // 중간정산 lock + provenance
  /// APPROVED 상태 중간정산이 이 attendance에 lock을 보유하는 경우 해당 ISR ID
  /// null이면 일반 이체 대상 (lock 없음)
  final String? activeInterimSettlementId;
  /// 이 attendance를 processed한 중간정산 요청 ID (영구 provenance 기록)
  /// null이면 일반 이체이거나 아직 미이체
  final String? interimSettlementRequestId;

  // 서버 측 GPS 검증
  final bool checkInSuspicious;
  final int? checkInDistance;

  // 파트전환 대비 — 체크인 시점 임금 스냅샷 (CF callableCheckIn에서 저장)
  // 파트전환 후 급여 계산 시 이 값을 우선 사용 → 전환 전 날짜는 구 임금으로 정확히 계산
  final int? snapshotWage;
  final String? snapshotWageType;

  // ── 급여 이체 계좌 스냅샷 ─────────────────────────────────────
  // callableConfirmFinalWage 시점에 User 문서에서 복사 (복호화 없음, AES 암호문 그대로)
  // 이후 User 계좌 변경과 무관하게 확정 시점 계좌로 이체 처리 가능
  final String? wageAccountBankName;
  /// AES-CBC 암호문 — 클라이언트 EncryptionHelper.decrypt()로만 복호화 가능
  final String? wageAccountNumberEncrypted;
  final String? wageAccountHolder;
  /// 스냅샷 시점 계좌 인증 상태: 'verified' | 'review_required'
  final String? wageAccountVerificationStatus;
  final DateTime? wageAccountSnapshotAt;
  /// SUPER_ADMIN이 snapshot 계좌를 현재 사용자 계좌와 대조 승격한 시각
  final DateTime? wageAccountVerifiedAt;

  /// [PII-DOC-R0.1] V3 스냅샷 경로로 마감됐는지. `1`이면 `callableConfirmFinalWage`가
  /// 처리한 건이고, `null`이면 그 이전(legacy) 건이다.
  ///
  /// 이 값이 없다는 것은 "계좌가 없다"가 아니라 **"스냅샷이라는 개념 이전의
  /// 기록이다"**라는 뜻이다. 둘을 같은 칸에 넣으면 legacy를 정상처럼 다루게 된다.
  final int? wageAccountSnapshotVersion;

  /// [R1.2] 지급 계좌 스냅샷을 만들지 못했다는 서버의 표시.
  /// 금액은 확정됐고 이체만 막힌 상태다 — ERROR ≠ ZERO.
  final bool? wageAccountReviewRequired;

  /// [PII-DOC-R1.6] 왜 못 만들었는가. bool 하나로는 무엇을 해야 하는지
  /// 말할 수 없다 — 계좌가 없는 것과 통장사본이 안 맞는 것은 다른 일이다.
  /// 값은 [PayrollReadinessReason]의 상수.
  final String? wageAccountReadinessReason;

  /// [PII-DOC-R1.6] 이 스냅샷이 **어느 시점의 어느 계좌**를 근거로 만들어졌는가.
  /// 이체 직전에 현재 버전과 비교해 낡음을 판정한다.
  final int? wageAccountSourceBankAccountVersion;
  final int? wageAccountSourceBankbookDocumentVersion;

  /// 'AUTO_MATCH' | 'MANUAL_REVIEW' — 자동 판정과 사람 검토를 섞지 않는다.
  final String? wagePaymentReadinessSource;

  // [PII-DOC-R0.1] 위 필드들은 **읽기 전용 투영**이다. toMap()에 넣지 않는다:
  //   firestore.rules가 confirmed 이후 이 키들의 클라이언트 변경을 DENY하므로,
  //   toMap()에 실리면 정상적인 클라이언트 쓰기 경로가 규칙에 걸려 죽는다.
  //   writer는 callableConfirmFinalWage 하나뿐이고, 그게 맞다.

  final DateTime createdAt;
  final DateTime? updatedAt;

  AttendanceModel({
    required this.id,
    required this.applicationId,
    required this.userId,
    required this.businessId,
    required this.businessName,
    required this.workDate,
    required this.workType,
    this.checkInAt,
    this.originalCheckInAt,
    this.checkInLat,
    this.checkInLng,
    this.checkInMethod,
    this.checkOutAt,
    this.originalCheckOutAt,
    this.checkOutLat,
    this.checkOutLng,
    this.checkOutMethod,
    required this.status,
    this.isZeroWork = false,
    this.isModified = false,
    this.modifyRequested = false,
    this.modifyReason,
    this.modifiedBy,
    this.modifiedAt,
    this.workHours,
    this.calculatedWage,
    this.confirmedBy,
    this.confirmedAt,
    required this.createdAt,
    this.updatedAt,
    this.wageStatus = 'pending',
    this.finalWage,
    this.wageDetail,
    this.yearMonth,
    this.adminConfirmed = false,
    this.paymentDueDate,
    this.transferDate,
    this.transferNote,
    this.transferredBy,
    this.activeInterimSettlementId,
    this.interimSettlementRequestId,
    this.checkInSuspicious = false,
    this.checkInDistance,
    this.snapshotWage,
    this.snapshotWageType,
    // 급여 이체 계좌 스냅샷
    this.wageAccountBankName,
    this.wageAccountNumberEncrypted,
    this.wageAccountHolder,
    this.wageAccountVerificationStatus,
    this.wageAccountSnapshotAt,
    this.wageAccountVerifiedAt,
    this.wageAccountSnapshotVersion,
    this.wageAccountReviewRequired,
    this.wageAccountReadinessReason,
    this.wageAccountSourceBankAccountVersion,
    this.wageAccountSourceBankbookDocumentVersion,
    this.wagePaymentReadinessSource,
  });

  // ── 표시용 "HH:mm" getter ───────────────────────────────────

  static String _fmt(DateTime dt) {
    final kst = Kst.wall(dt);
    return '${kst.hour.toString().padLeft(2, '0')}:${kst.minute.toString().padLeft(2, '0')}';
  }

  // ── 급여 이체 계좌 getter ────────────────────────────────────

  /// 이 attendance가 중간정산을 통해 이체되었는지 (개별 cancelTransfer 불가)
  bool get isFromInterimSettlement => interimSettlementRequestId != null;

  /// 최종 출근 시각 "HH:mm" (UI 표시용)
  String? get checkIn         => checkInAt        != null ? _fmt(checkInAt!)        : null;
  /// 원본 출근 시각 "HH:mm" (UI 표시용)
  String? get originalCheckIn => originalCheckInAt != null ? _fmt(originalCheckInAt!) : null;
  /// 최종 퇴근 시각 "HH:mm" (UI 표시용)
  String? get checkOut         => checkOutAt        != null ? _fmt(checkOutAt!)        : null;
  /// 원본 퇴근 시각 "HH:mm" (UI 표시용)
  String? get originalCheckOut => originalCheckOutAt != null ? _fmt(originalCheckOutAt!) : null;

  // ── 역직렬화 ─────────────────────────────────────────────────

  factory AttendanceModel.fromFirestore(DocumentSnapshot doc) {
    final raw = doc.data();
    if (raw == null) {
      throw ArgumentError('AttendanceModel.fromFirestore: 문서 데이터 없음 (id: ${doc.id})');
    }
    return AttendanceModel.fromMap(raw as Map<String, dynamic>, doc.id);
  }

  static AttendanceModel? tryFromFirestore(DocumentSnapshot doc) {
    try {
      return AttendanceModel.fromFirestore(doc);
    } catch (e, st) {
      debugPrint('[AttendanceModel] 역직렬화 실패 id=${doc.id}: $e\n$st');
      return null;
    }
  }

  static AttendanceModel? tryFromMap(Map<String, dynamic> map, String id) {
    try {
      return AttendanceModel.fromMap(map, id);
    } catch (e, st) {
      debugPrint('[AttendanceModel] tryFromMap 실패 id=$id: $e\n$st');
      return null;
    }
  }

  factory AttendanceModel.fromMap(Map<String, dynamic> map, String id) {
    // ── 시각 파싱 (v2 Timestamp / CF Map / v1 String 모두 처리) ──────
    final checkInAt         = _parseTimeField(map['checkIn'],          map['workDate']);
    final originalCheckInAt = _parseTimeField(map['originalCheckIn'],  map['workDate']);

    // v1 야간교대 보정: String "HH:mm" 파싱 시 항상 workDate 당일로 복원되므로
    // checkOut이 checkIn보다 이전이면 익일로 보정 (예: checkIn 22:00 / checkOut 06:00)
    var checkOutAt         = _parseTimeField(map['checkOut'],         map['workDate']);
    var originalCheckOutAt = _parseTimeField(map['originalCheckOut'], map['workDate']);
    if (checkInAt != null) {
      if (checkOutAt != null && checkOutAt.isBefore(checkInAt)) {
        checkOutAt = checkOutAt.add(const Duration(days: 1));
      }
      if (originalCheckOutAt != null && originalCheckOutAt.isBefore(checkInAt)) {
        originalCheckOutAt = originalCheckOutAt.add(const Duration(days: 1));
      }
    }

    return AttendanceModel(
      id: id,
      applicationId: map['applicationId'] ?? '',
      userId:        map['userId']        ?? '',
      businessId:    map['businessId']    ?? '',
      businessName:  map['businessName']  ?? '',
      workDate: map['workDate'] != null
          ? parseTimestamp(map['workDate'])
          : throw ArgumentError('AttendanceModel: workDate 필드 누락 (id: $id)'),
      workType: map['workType'] ?? '',

      // ── 출근 시각 ──────────────────────────────────────────────
      checkInAt:         checkInAt,
      originalCheckInAt: originalCheckInAt,
      checkInLat:    (map['checkInLat']  as num?)?.toDouble(),
      checkInLng:    (map['checkInLng']  as num?)?.toDouble(),
      checkInMethod: map['checkInMethod'],

      // ── 퇴근 시각 ──────────────────────────────────────────────
      checkOutAt:         checkOutAt,
      originalCheckOutAt: originalCheckOutAt,
      checkOutLat:    (map['checkOutLat']  as num?)?.toDouble(),
      checkOutLng:    (map['checkOutLng']  as num?)?.toDouble(),
      checkOutMethod: map['checkOutMethod'],

      status:           map['status']   ?? 'absent',
      isZeroWork:       map['isZeroWork'] as bool? ?? false,
      isModified:       map['isModified']       ?? false,
      modifyRequested:  map['modifyRequested']  ?? false,
      modifyReason:     map['modifyReason'],
      modifiedBy:       map['modifiedBy'],
      modifiedAt:       parseTimestampNullable(map['modifiedAt']),
      workHours:        (map['workHours']     as num?)?.toDouble(),
      calculatedWage:   (map['calculatedWage'] as num?)?.toInt(),
      confirmedBy:      map['confirmedBy'],
      confirmedAt:      parseTimestampNullable(map['confirmedAt']),
      createdAt: map['createdAt'] != null
          ? parseTimestamp(map['createdAt'])
          : throw ArgumentError('AttendanceModel: createdAt 필드 누락 (id: $id)'),
      updatedAt:        parseTimestampNullable(map['updatedAt']),
      wageStatus:       map['wageStatus']  ?? 'pending',
      finalWage:        (map['finalWage']  as num?)?.toInt(),
      wageDetail: map['wageDetail'] != null
          ? WageDetailModel.tryFromMap(Map<String, dynamic>.from(map['wageDetail'] as Map))
          : null,
      yearMonth:        map['yearMonth']    as String?,
      adminConfirmed:   map['adminConfirmed'] ?? false,
      paymentDueDate:   parseTimestampNullable(map['paymentDueDate']),
      transferDate:     parseTimestampNullable(map['transferDate']),
      transferNote:     map['transferNote']  as String?,
      transferredBy:    map['transferredBy'] as String?,
      activeInterimSettlementId:  map['activeInterimSettlementId'] as String?,
      interimSettlementRequestId: map['interimSettlementRequestId'] as String?,
      checkInSuspicious: map['checkInSuspicious'] as bool? ?? false,
      checkInDistance:   (map['checkInDistance'] as num?)?.toInt(),
      snapshotWage:      (map['snapshotWage']     as num?)?.toInt(),
      snapshotWageType:  map['snapshotWageType']  as String?,
      // 급여 이체 계좌 스냅샷
      wageAccountBankName:             map['wageAccountBankName']             as String?,
      wageAccountNumberEncrypted:      map['wageAccountNumberEncrypted']      as String?,
      wageAccountHolder:               map['wageAccountHolder']               as String?,
      wageAccountVerificationStatus:   map['wageAccountVerificationStatus']   as String?,
      wageAccountSnapshotAt:           parseTimestampNullable(map['wageAccountSnapshotAt']),
      wageAccountVerifiedAt:           parseTimestampNullable(map['wageAccountVerifiedAt']),
      wageAccountSnapshotVersion:      (map['wageAccountSnapshotVersion'] as num?)?.toInt(),
      wageAccountReviewRequired:       map['wageAccountReviewRequired']       as bool?,
      wageAccountReadinessReason:      map['wageAccountReadinessReason']      as String?,
      wageAccountSourceBankAccountVersion:
          (map['wageAccountSourceBankAccountVersion'] as num?)?.toInt(),
      wageAccountSourceBankbookDocumentVersion:
          (map['wageAccountSourceBankbookDocumentVersion'] as num?)?.toInt(),
      wagePaymentReadinessSource:      map['wagePaymentReadinessSource']      as String?,
    );
  }

  /// v1(String "HH:mm") / v2(Timestamp) 혼용 파싱
  ///
  /// - Timestamp → DateTime 변환
  /// - "HH:mm" String → workDate 기준 DateTime 복원 (v1 하위 호환)
  /// - null → null
  static DateTime? _parseTimeField(dynamic value, dynamic workDateRaw) {
    if (value == null) return null;
    // 기기 타임존과 무관하게 항상 KST(UTC+9)로 반환한다.
    if (value is Timestamp) return value.toDate();
    // CF 응답: {_seconds: N, _nanoseconds: N} Map 형식
    if (value is Map) {
      try {
        final s = (value['_seconds'] as num).toInt();
        final ns = (value['_nanoseconds'] as num? ?? 0).toInt();
        return Timestamp(s, ns).toDate();
      } catch (_) {
        return null;
      }
    }
    if (value is String && value.length >= 4) {
      // v1: "H:mm"/"HH:mm"/"HH:mm:ss" — workDate 기준으로 복원 (문자열 자체가 KST)
      final mins = Kst.parseMinutesLoose(value);
      if (mins == null) return null;
      if (workDateRaw == null) return null;
      try {
        final wd = workDateRaw is Timestamp
            ? workDateRaw.toDate()
            : workDateRaw is Map
                ? Timestamp((workDateRaw['_seconds'] as num).toInt(),
                            (workDateRaw['_nanoseconds'] as num? ?? 0).toInt())
                    .toDate()
                : null;
        if (wd == null) return null;
        // [R6 J27] v1 HH:mm = 그 근무일(KST) + 시각(instant) · v2(Timestamp.toDate)와 같은 local 표현.
        return DateTime.fromMillisecondsSinceEpoch(Kst.atMinutes(wd, mins).millisecondsSinceEpoch);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  // ── 직렬화 ───────────────────────────────────────────────────

  Map<String, dynamic> toMap() {
    return {
      'applicationId': applicationId,
      'userId':        userId,
      'businessId':    businessId,
      'businessName':  businessName,
      'workDate':      Timestamp.fromDate(workDate),
      'workType':      workType,

      // 출근 시각 — Timestamp 저장
      if (checkInAt != null)
        'checkIn':         Timestamp.fromDate(checkInAt!),
      if (originalCheckInAt != null)
        'originalCheckIn': Timestamp.fromDate(originalCheckInAt!),
      'checkInLat':    checkInLat,
      'checkInLng':    checkInLng,
      'checkInMethod': checkInMethod,

      // 퇴근 시각 — Timestamp 저장
      if (checkOutAt != null)
        'checkOut':         Timestamp.fromDate(checkOutAt!),
      if (originalCheckOutAt != null)
        'originalCheckOut': Timestamp.fromDate(originalCheckOutAt!),
      'checkOutLat':    checkOutLat,
      'checkOutLng':    checkOutLng,
      'checkOutMethod': checkOutMethod,

      'status':          status,
      if (isZeroWork)    'isZeroWork': true,
      'isModified':      isModified,
      'modifyRequested': modifyRequested,
      'modifyReason':    modifyReason,
      'modifiedBy':      modifiedBy,
      if (modifiedAt != null)
        'modifiedAt': Timestamp.fromDate(modifiedAt!),
      'workHours':       workHours,
      'calculatedWage':  calculatedWage,
      'confirmedBy':     confirmedBy,
      if (confirmedAt != null)
        'confirmedAt': Timestamp.fromDate(confirmedAt!),
      'createdAt': Timestamp.fromDate(createdAt),
      if (updatedAt != null)
        'updatedAt': Timestamp.fromDate(updatedAt!),
      'wageStatus': wageStatus,
      'finalWage':  finalWage,
      'wageDetail': wageDetail?.toMap(),
      if (yearMonth != null)     'yearMonth':     yearMonth,
      if (adminConfirmed)        'adminConfirmed': adminConfirmed,
      if (paymentDueDate != null)
        'paymentDueDate': Timestamp.fromDate(paymentDueDate!),
      if (transferDate != null)
        'transferDate': Timestamp.fromDate(transferDate!),
      if (transferNote != null)  'transferNote':  transferNote,
      if (transferredBy != null) 'transferredBy': transferredBy,
      if (checkInSuspicious)       'checkInSuspicious': checkInSuspicious,
      if (checkInDistance != null) 'checkInDistance':   checkInDistance,
      if (snapshotWage != null)    'snapshotWage':      snapshotWage,
      if (snapshotWageType != null)'snapshotWageType':  snapshotWageType,
      // 급여 이체 계좌 스냅샷
      if (wageAccountBankName != null)           'wageAccountBankName':           wageAccountBankName,
      if (wageAccountNumberEncrypted != null)    'wageAccountNumberEncrypted':    wageAccountNumberEncrypted,
      if (wageAccountHolder != null)             'wageAccountHolder':             wageAccountHolder,
      if (wageAccountVerificationStatus != null) 'wageAccountVerificationStatus': wageAccountVerificationStatus,
      if (wageAccountSnapshotAt != null)         'wageAccountSnapshotAt':         Timestamp.fromDate(wageAccountSnapshotAt!),
      if (wageAccountVerifiedAt != null)         'wageAccountVerifiedAt':         Timestamp.fromDate(wageAccountVerifiedAt!),
    };
  }

  // ── 상태 getter ──────────────────────────────────────────────

  bool get hasCheckedIn  => checkInAt  != null;
  bool get hasCheckedOut => checkOutAt != null;
  bool get isLate        => status == statusLate;
  bool get isEarlyLeave  => status == statusEarlyLeave;
  bool get isNoShow      => status == statusNoShow;
  bool get isAbsent      => status == statusAbsent;
  /// [P2-귀책] 사업주 원인 의심 · 관리자 확인 필요(근무 안 함 · 급여 미확정 · 벌점 0).
  bool get isNoShowReview => status == statusNoShowReview;
  bool get isMissedCheckout => hasCheckedIn && !hasCheckedOut && !isNoShow;

  /// [.6-P1] 지급할 것이 없는 종결 상태.
  ///
  /// 서버 `srvIsNonPayableZero` 와 **같은 식**이다. 노쇼·결근은 finalWage 0
  /// 으로 마감되면서 wageStatus 가 confirmed 가 되므로, wageStatus 만 보는
  /// 자리는 그 둘을 "미이체 급여"로 읽는다.
  ///
  /// 금액이 0 일 때만이다. 노쇼인데 금액이 남아 있는 기록은 비정상이고,
  /// 비정상은 목록에서 지우지 않고 보이게 둔다.
  bool get isNonPayableZero => isNonPayableZeroOf(status, finalWage);

  /// 원시 map 에서도 같은 식을 쓰기 위한 진입점 — 판정은 여기 하나뿐이다.
  static bool isNonPayableZeroOf(String? status, num? finalWage) =>
      (status == statusNoShow || status == statusAbsent) &&
      (finalWage ?? 0) == 0;

  /// [.6-P1] 이체 대상인가 — Home·이체목록·배지·카운트가 같이 쓰는 하나의 식.
  ///
  /// 서버 `srvPayableForTransfer` 와 같다.
  bool get isPayableForTransfer =>
      wageStatus == wageConfirmed && !isNonPayableZero;

  // ── [B7 공용 계약 · 개념 지도 판정 §1 · 2026-12-07] 확정 상태 · 표시 금액 · 현재 지급 대상은 구분한다 ──

  /// 급여가 확정됐는가(confirmed ∥ transferred). '지급 완료'가 아니다 — 이체 완료는 [isWageTransferred].
  bool get isWageSettled => isWageConfirmed || isWageTransferred;

  /// 확정 급여 실수령(표시 금액). 확정 전([isWageSettled] 아님)이면 null — calculated 잔류값은 공개하지 않는다.
  ///   알려진 wageDetail 실수령(effectiveNetWage)이 먼저 · 옛 확정 기록은 finalWage 실수령 fallback.
  ///   둘 다 없으면 null(금액 누락 — 호출부가 확인 필요/부분합으로 다룬다 · net 으로 gross 를 만들지 않는다).
  ///   통계 표시용이다 — 이체/export 의 내역·계좌·권한 검증을 대신하지 않는다.
  int? get settledNet {
    if (!isWageSettled) return null;
    return wageDetail?.effectiveNetWage ?? finalWage;
  }

  /// [LABOR1 · 대표 12-08 '세전·세후 둘 다'] 확정 급여 **세전**(wageDetail.totalAmount · 공제 전 · 수동 추가공제 반영 후).
  ///   확정 전이면 null. 원천에 세전이 숫자로 있을 때만 값이다([WageDetailModel.totalAmountKnown]).
  ///   노쇼·결근 0원 마감([isNonPayableZero])은 세전도 0. 그 밖(옛 finalWage-only 확정)은 null = 세전 확인 필요 —
  ///   실수령으로 세전을 만들지 않는다. 서버 payroll_summaries 세전 합(srvSettledGrossOf)과 같은 원천이다.
  int? get settledGross {
    if (!isWageSettled) return null;
    final wd = wageDetail;
    if (wd != null && wd.totalAmountKnown) return wd.totalAmount;
    if (isNonPayableZero) return 0;
    return null;
  }

  /// 지금 지급(이체) 대상인가 — [isPayableForTransfer] 이고 승인된 중간정산이 잡지 않은 건.
  ///   서버 홈 미이체(admin_home srvHomeUnpaidWage)·이체 목록과 같은 대상 계약. 역사 실수령 합에는 영향 없음.
  bool get isPayableNow =>
      isPayableForTransfer && !(activeInterimSettlementId?.isNotEmpty ?? false);

  /// [R6-B J31] 근태 이름 = 근태 표(StatusPresentations.attendance) 한 곳 — 문구 같음(출근·지각·결근·조퇴·노쇼·퇴근 미확인·근태 확인 필요).
  ///   [ADMIN-MONTHLY-1] 퇴근 미확인 = 출근은 했다('미출근' 아님).
  String get statusLabel =>
      StatusPresentations.attendance[status]?.label ??
      // presentation-ok: 표에 없는 raw status(빈 문자열 · 알 수 없는 새 값)만 기존 '미출근' 폴백으로 접는다 — 누락→absent 는 표의 '결근' · 표 unknown('근태 확인 필요')과 다름 · 알 수 없는 값 유입 미관측(④b 판정2 §A 확정 문안 · 의미 변경은 대표 결정)
      '미출근';

  // ── 급여 getter ──────────────────────────────────────────────

  bool get isWagePending    => wageStatus == wagePending;
  bool get isWageCalculated => wageStatus == wageCalculated;
  bool get isWageConfirmed  => wageStatus == wageConfirmed;
  bool get isWageTransferred => wageStatus == wageTransferred;

  /// [12-06 표시 A] 인정 근무시간(분) = 급여 계산의 실근무(출퇴근 − 휴게). 급여 계산 전이면 null.
  ///   `workHours`(최상위)는 출근~퇴근 경과 시간이라 휴게가 빠지지 않는다 — '근무 시간'으로 보이면 안 된다.
  int? get recognizedWorkMinutes =>
      (wageDetail != null && !isWagePending) ? wageDetail!.workMinutes : null;

  /// [R6-B J31 · A7 §5-12·13] 급여 단계 이름 = 급여 표(관리자) — '검토중' → '정산 중' · '송금완료' → '이체 완료'.
  ///   모르는 값은 기존처럼 미계산(표 pending)으로 본다.
  String get wageStatusLabel =>
      (StatusPresentations.wage[wageStatus] ?? StatusPresentations.wage[wagePending]!).label;

  /// 표시용 급여 (confirmed·transferred 상태일 때만)
  ///
  /// [HB3-VISIBILITY] 근무자에게 보이는 금액의 **유일한 기준**이다.
  ///   관리자가 마감을 취소하면 서버는 wageStatus 만 calculated 로 되돌리고
  ///   finalWage·wageDetail 은 재마감용으로 남긴다. 근무자 화면이 finalWage 를
  ///   직접 읽으면 '숨겨진다'는 관리자 안내와 달리 취소된 금액이 보인다.
  int? get displayWage =>
      (isWageConfirmed || isWageTransferred) ? finalWage : null;

  /// 표시용 급여 내역 — [displayWage] 와 같은 기준(confirmed·transferred 만).
  ///
  /// [HB3-VISIBILITY] 근무자 화면의 기본급·수당·공제·실수령액 항목은 이 값만 쓴다.
  WageDetailModel? get displayWageDetail =>
      (isWageConfirmed || isWageTransferred) ? wageDetail : null;

  String get formattedDisplayWage {
    if (displayWage == null) return '-';
    return Money.won(displayWage!);
  }

  // ── copyWith ────────────────────────────────────────────────

  AttendanceModel copyWith({
    String? id,
    String? applicationId,
    String? userId,
    String? businessId,
    String? businessName,
    DateTime? workDate,
    String? workType,
    DateTime? checkInAt,
    DateTime? originalCheckInAt,
    double? checkInLat,
    double? checkInLng,
    String? checkInMethod,
    DateTime? checkOutAt,
    DateTime? originalCheckOutAt,
    double? checkOutLat,
    double? checkOutLng,
    String? checkOutMethod,
    String? status,
    bool? isZeroWork,
    bool? isModified,
    bool? modifyRequested,
    String? modifyReason,
    String? modifiedBy,
    DateTime? modifiedAt,
    double? workHours,
    int? calculatedWage,
    String? confirmedBy,
    DateTime? confirmedAt,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? wageStatus,
    int? finalWage,
    WageDetailModel? wageDetail,
    String? yearMonth,
    bool? adminConfirmed,
    DateTime? paymentDueDate,
    DateTime? transferDate,
    String? transferNote,
    String? transferredBy,
    bool? checkInSuspicious,
    int? checkInDistance,
    int? snapshotWage,
    String? snapshotWageType,
    // 급여 이체 계좌 스냅샷
    String? wageAccountBankName,
    String? wageAccountNumberEncrypted,
    String? wageAccountHolder,
    String? wageAccountVerificationStatus,
    DateTime? wageAccountSnapshotAt,
    DateTime? wageAccountVerifiedAt,
    int? wageAccountSnapshotVersion,
    bool? wageAccountReviewRequired,
  }) {
    return AttendanceModel(
      id:            id            ?? this.id,
      applicationId: applicationId ?? this.applicationId,
      userId:        userId        ?? this.userId,
      businessId:    businessId    ?? this.businessId,
      businessName:  businessName  ?? this.businessName,
      workDate:      workDate      ?? this.workDate,
      workType:      workType      ?? this.workType,
      checkInAt:         checkInAt         ?? this.checkInAt,
      originalCheckInAt: originalCheckInAt ?? this.originalCheckInAt,
      checkInLat:    checkInLat    ?? this.checkInLat,
      checkInLng:    checkInLng    ?? this.checkInLng,
      checkInMethod: checkInMethod ?? this.checkInMethod,
      checkOutAt:         checkOutAt         ?? this.checkOutAt,
      originalCheckOutAt: originalCheckOutAt ?? this.originalCheckOutAt,
      checkOutLat:    checkOutLat    ?? this.checkOutLat,
      checkOutLng:    checkOutLng    ?? this.checkOutLng,
      checkOutMethod: checkOutMethod ?? this.checkOutMethod,
      status:          status          ?? this.status,
      isZeroWork:      isZeroWork      ?? this.isZeroWork,
      isModified:      isModified      ?? this.isModified,
      modifyRequested: modifyRequested ?? this.modifyRequested,
      modifyReason:    modifyReason    ?? this.modifyReason,
      modifiedBy:      modifiedBy      ?? this.modifiedBy,
      modifiedAt:      modifiedAt      ?? this.modifiedAt,
      workHours:       workHours       ?? this.workHours,
      calculatedWage:  calculatedWage  ?? this.calculatedWage,
      confirmedBy:     confirmedBy     ?? this.confirmedBy,
      confirmedAt:     confirmedAt     ?? this.confirmedAt,
      createdAt:       createdAt       ?? this.createdAt,
      updatedAt:       updatedAt       ?? this.updatedAt,
      wageStatus:      wageStatus      ?? this.wageStatus,
      finalWage:       finalWage       ?? this.finalWage,
      wageDetail:      wageDetail      ?? this.wageDetail,
      yearMonth:       yearMonth       ?? this.yearMonth,
      adminConfirmed:  adminConfirmed  ?? this.adminConfirmed,
      paymentDueDate:  paymentDueDate  ?? this.paymentDueDate,
      transferDate:    transferDate    ?? this.transferDate,
      transferNote:    transferNote    ?? this.transferNote,
      transferredBy:   transferredBy   ?? this.transferredBy,
      checkInSuspicious: checkInSuspicious ?? this.checkInSuspicious,
      checkInDistance:   checkInDistance   ?? this.checkInDistance,
      snapshotWage:      snapshotWage      ?? this.snapshotWage,
      snapshotWageType:  snapshotWageType  ?? this.snapshotWageType,
      wageAccountBankName:           wageAccountBankName           ?? this.wageAccountBankName,
      wageAccountNumberEncrypted:    wageAccountNumberEncrypted    ?? this.wageAccountNumberEncrypted,
      wageAccountHolder:             wageAccountHolder             ?? this.wageAccountHolder,
      wageAccountVerificationStatus: wageAccountVerificationStatus ?? this.wageAccountVerificationStatus,
      wageAccountSnapshotAt:         wageAccountSnapshotAt         ?? this.wageAccountSnapshotAt,
      wageAccountVerifiedAt:         wageAccountVerifiedAt         ?? this.wageAccountVerifiedAt,
      wageAccountSnapshotVersion:    wageAccountSnapshotVersion    ?? this.wageAccountSnapshotVersion,
      wageAccountReviewRequired:     wageAccountReviewRequired     ?? this.wageAccountReviewRequired,
    );
  }
}
