import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../utils/firestore_helper.dart';
import '../../utils/format_helper.dart';
import '../../utils/contract_period.dart';
import 'work_detail_data.dart';
import '../../time/time.dart';
import '../../presentation/status_tables.dart' show StatusPresentations;
import '../../presentation/deadline_text.dart' show DeadlineText;

/// 공고(TO) 모델 — slots 구조 기반
///
/// type: 'flex'     단기 일용직. 날짜별 SlotModel 서브컬렉션으로 관리.
/// type: 'contract' 장기 계약직. 날짜 슬롯 없이 공고 단위로 지원자 관리.
///
/// workDetails: 배열 필드로 TO 문서에 직접 저장 (별도 서브컬렉션 없음).
///
/// ─── 미구현 필터 (향후 추가 예정) ───────────────────────────────────
/// 아래 조건은 현재 TOModel/지원 로직에 없음 — 구현 시 이 파일 + applyToTO 수정 필요:
///
/// [A08] targetGender: 공고 지원 가능 성별 제한 (예: '남성만', '여성만', '무관')
///   → UserModel.gender와 비교하는 지원 검증 로직 필요
///
/// [A09] minAge / maxAge: 공고 지원 가능 나이 범위 제한
///   → UserModel에서 생년월일 → 나이 계산 후 비교 필요
///
/// [A10] requiredDocuments: 지원에 필요한 서류 목록 (예: ['주민등록증', '통장사본'])
///   → application_firestore.applyToTO 단계에서 UserModel.uploadedDocs 비교 필요
///   → 현재는 hasValidIdDocument(신분증 인증) + documentStatus(서류 완비) 일괄 체크만 수행
/// ──────────────────────────────────────────────────────────────────
class TOModel {
  final String id;

  // ── 사업장 ────────────────────────────────────────
  final String businessId;
  final String businessName;
  final String? businessAddress;
  final String? businessCity;
  final String? businessDistrict;

  /// [IMG1 · 판정302 §6] 사업장 대표사진의 **서버 생성 256px 썸네일** 다운로드 URL(공고 스냅샷 · 서버 소유).
  ///   writer = onBusinessMainImageWritten(사진 변경 반영) · callableCreateTO/callablePublishTO/예약 공개(같은 상태 문서 복사).
  ///   null = 사진 없음/검증 거절/생성 실패/옛 공고 → 카드는 업무유형 아이콘 자리표시. 원본 mainImageUrl 로 대체하지 않는다.
  ///   [toMap] 에 넣지 않는다(앱이 쓰지 않는 필드 · 서버가 생성 때 지운다).
  final String? businessImageThumbnailUrl;

  // ── 공고 유형 ─────────────────────────────────────
  /// 'flex' (단기) | 'contract' (장기)
  final String type;

  // ── 기본 정보 ─────────────────────────────────────
  final String title;
  final String? groupTitle; // 관리자용 카드 제목 (null이면 title 사용)
  final String? description;

  // ── 업무 상세 (배열, 문서 내 저장) ────────────────
  final List<WorkDetailData> workDetails;

  // ── flex 전용 집계 ────────────────────────────────
  /// 등록된 슬롯(날짜) 수
  final int totalSlots;

  /// [R8-P9C] 공고 문서가 들고 있는 슬롯 날짜 키 (`dates`, "YYYY-MM-DD").
  ///
  /// 슬롯 서브컬렉션을 읽지 않고도 "이 공고에 어떤 날짜가 있었나"를 알 수 있는
  /// 유일한 값이다. 근로자 목록은 슬롯을 읽지 않으므로 여기에 의존한다.
  ///
  /// **주의 — 이 값은 뒤처질 수 있다.**
  /// 공고 생성 시점에 기록되고, `callableCreateFlexSlots`(슬롯 추가)와
  /// `callableDeleteSlots`(삭제)는 이 필드를 갱신하지 않는다.
  /// 그래서 "없는 날짜가 들어 있을" 수는 있어도(삭제 미반영),
  /// "있는 날짜가 빠질" 수도 있다(추가 미반영).
  /// 후자가 위험하므로, 이 값으로 **숨기는** 판단을 할 때는 반드시
  /// [slotDatesLookComplete]로 신뢰 가능 여부를 먼저 확인한다.
  final List<String> slotDateKeys;

  // ── contract 전용 ─────────────────────────────────
  final DateTime? rangeStart;
  final DateTime? rangeEnd;
  final List<String> workDays; // ['월', '화', ...]
  final String deadlineType;   // 'HOURS_BEFORE' | 'FIXED_TIME'
  final int? hoursBeforeStart;
  final DateTime? applicationDeadline; // contract: 공고 마감일
  /// 계약 기간 유형: '15days' | '1month' | '3months' | '6months' | '1year' | 'custom'
  final String? contractPeriodType;
  /// 게시 기간 (일수): 3, 5, 7, 10
  final int? postingDurationDays;
  /// 서버 저장 게시 만료일 (CF 계산값 — 연장 시 업데이트됨)
  final DateTime? postingExpiryDateServer;
  /// 근무 시작 가능기간 시작일 (preset 장기공고 전용)
  /// 지원자가 희망 시작일로 선택 가능한 범위의 첫날
  final DateTime? workStartAvailableFrom;
  /// 근무 시작 가능기간 종료일 (preset 장기공고 전용)
  /// 지원자가 희망 시작일로 선택 가능한 범위의 마지막날
  final DateTime? workStartAvailableUntil;

  // ── 인원 집계 ─────────────────────────────────────
  final int totalRequired;
  final int totalConfirmed;
  final int totalPending;

  // ── 낙관적 동시성 토큰 ─────────────────────────────
  /// [STALE-EDIT] 설정 변경 버전 카운터 — callableUpdateTO에 전달하여 lost-update 방지
  /// 운영 카운터(totalConfirmed/Pending)와 무관: 설정 편집 경로에서만 증분됨
  final int editRevision;

  // ── 상태 ─────────────────────────────────────────
  final String status; // 'ACTIVE' | 'CLOSED' | 'FULL' | 'EXPIRED' | 'SCHEDULED'
  final DateTime? statusUpdatedAt;
  final bool isManualClosed;
  final DateTime? closedAt;
  final String? closedBy;
  /// Firestore 저장 마감 원인 코드 (POSTING_EXPIRED | TIME_EXPIRED | MANUAL | ...)
  final String? closedReasonCode;
  final DateTime? reopenedAt;
  final String? reopenedBy;

  // ── 예약 공개 ─────────────────────────────────────
  final String publishMode; // 'immediate' | 'scheduled'
  final DateTime? publishAt;

  /// 서버가 공개 전환 때 적는 시각(예약 공개 scheduler 경로). 읽기 전용 —
  ///   [toMap] 에 넣지 않는다(쓰기는 서버). 즉시 공개 경로는 아직 적지 않는다 → [postedAt] 폴백.
  final DateTime? publishedAt;

  /// [R7-P4.4C.1] 예약 공개가 **막힌 이유**. 서버 scheduler 가 공개 직전
  /// readiness 를 보고 미충족이면 이 값을 적고 SCHEDULED 로 남긴다.
  /// 값은 `POSTING_NOT_READY` 이유 코드와 같다(`NO_CONTRACT_TEMPLATE` 등).
  /// 공개에 성공하면 서버가 지운다 — 클라이언트는 읽기만 한다.
  final String? publishBlockedReason;

  final bool isPublished;

  /// [U304b-D] 원본 문서에 `isPublished` 가 실제 bool 로 있었는가.
  ///   [isPublished] 는 누락을 true 로 기본값 처리한다(구 문서 호환). 홈 공고 현황은
  ///   누락을 공개/미공개 어느 쪽으로도 흡수하지 않고 '확인 필요'로 따로 센다.
  ///   기본값 true — 이 값을 모르는 생성 경로(시험·로컬 객체)는 지금 동작 그대로다.
  final bool publishStateKnown;
  final int? publishDaysBefore;
  final String? publishTime;

  // ── 소프트 삭제 ──────────────────────────────────
  /// true이면 관리자가 삭제 처리한 공고. 문서·기록은 Firestore에 보존됨.
  final bool isDeleted;
  final DateTime? deletedAt;

  // ── 메타 ─────────────────────────────────────────
  final String creatorUID;
  final DateTime createdAt;

  /// [WORKTYPE-IDENTITY] 저장 문서에 **실제로 있던** createdAt. [createdAt] 은 누락 시 현재 시각으로
  ///   채워지므로 "이 공고보다 먼저 만든 업무유형인가" 같은 판정에 쓰면 안 된다 — 그 판정은 이 값만 본다.
  final DateTime? storedCreatedAt;

  TOModel({
    required this.id,
    required this.businessId,
    required this.businessName,
    this.businessAddress,
    this.businessCity,
    this.businessDistrict,
    this.businessImageThumbnailUrl,
    this.type = 'flex',
    required this.title,
    this.groupTitle,
    this.description,
    this.workDetails = const [],
    this.totalSlots = 0,
    this.slotDateKeys = const [],
    this.rangeStart,
    this.rangeEnd,
    this.workDays = const [],
    this.deadlineType = 'HOURS_BEFORE',
    this.hoursBeforeStart = 2,
    this.applicationDeadline,
    this.contractPeriodType,
    this.postingDurationDays,
    this.postingExpiryDateServer,
    this.workStartAvailableFrom,
    this.workStartAvailableUntil,
    this.totalRequired = 0,
    this.totalConfirmed = 0,
    this.totalPending = 0,
    this.editRevision = 0,
    this.status = TOStatus.active,
    this.statusUpdatedAt,
    this.isManualClosed = false,
    this.closedAt,
    this.closedBy,
    this.closedReasonCode,
    this.reopenedAt,
    this.reopenedBy,
    this.publishMode = 'immediate',
    this.publishAt,
    this.publishedAt,
    this.publishBlockedReason,
    this.isPublished = true,
    this.publishStateKnown = true,
    this.publishDaysBefore,
    this.publishTime,
    this.isDeleted = false,
    this.deletedAt,
    required this.creatorUID,
    required this.createdAt,
    this.storedCreatedAt,
  });

  // ── 직렬화 ────────────────────────────────────────

  static TOModel? tryFromMap(Map<String, dynamic> data, String documentId) {
    try {
      return TOModel.fromMap(data, documentId);
    } catch (e, st) {
      debugPrint('[TOModel] tryFromMap 실패 id=$documentId: $e\n$st');
      return null;
    }
  }

  /// [IMG1] Firebase Storage https 다운로드 URL 만 받는다(형식이 다르면 자리표시 — 서버 소유 값의 방어선 하나 더).
  static String? _thumbUrlOrNull(Object? v) =>
      (v is String && v.startsWith('https://firebasestorage.googleapis.com/') && v.length <= 2048) ? v : null;

  factory TOModel.fromMap(Map<String, dynamic> data, String documentId) {
    return TOModel(
      id: documentId,
      businessId: data['businessId'] as String? ?? '',
      businessName: data['businessName'] as String? ?? '',
      businessAddress: data['businessAddress'] as String?,
      businessCity: data['businessCity'] as String?,
      businessDistrict: data['businessDistrict'] as String?,
      businessImageThumbnailUrl: _thumbUrlOrNull(data['businessImageThumbnailUrl']),
      type: data['type'] as String? ?? 'flex',
      title: data['title'] as String? ?? '제목 없음',
      groupTitle: data['groupTitle'] as String?,
      description: data['description'] as String?,
      workDetails: WorkDetailData.listFromFirestore(data['workDetails']),
      // totalSlots=0 폴백 — 서버 FieldValue.increment 완료 전 순간 0으로 읽힐 수 있음
      // 크래시 없음, isFull 계산은 totalRequired 기준으로 별도 처리되므로 영향 없음
      totalSlots: (data['totalSlots'] as num?)?.toInt() ?? 0,
      // [R8-P9C] 형식이 어긋난 항목은 버린다 — 한 건 때문에 파싱을 깨지 않는다.
      slotDateKeys: (data['dates'] is List)
          ? (data['dates'] as List)
              .whereType<String>()
              .where((s) => RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s))
              .toList()
          : const [],
      rangeStart: parseTimestampNullable(data['rangeStart']),
      rangeEnd: parseTimestampNullable(data['rangeEnd']),
      workDays: data['workDays'] != null
          ? List<String>.from(data['workDays'] as List)
          : const [],
      deadlineType: data['deadlineType'] as String? ?? 'HOURS_BEFORE',
      hoursBeforeStart: (data['hoursBeforeStart'] as num?)?.toInt() ?? 2,
      applicationDeadline: parseTimestampNullable(data['applicationDeadline']),
      contractPeriodType: data['contractPeriodType'] as String?,
      postingDurationDays: (data['postingDurationDays'] as num?)?.toInt(),
      postingExpiryDateServer:
          parseTimestampNullable(data['postingExpiryDate']),
      workStartAvailableFrom:
          parseTimestampNullable(data['workStartAvailableFrom']),
      workStartAvailableUntil:
          parseTimestampNullable(data['workStartAvailableUntil']),
      totalRequired: (data['totalRequired'] as num?)?.toInt() ?? 0,
      totalConfirmed: (data['totalConfirmed'] as num?)?.toInt() ?? 0,
      totalPending: (data['totalPending'] as num?)?.toInt() ?? 0,
      editRevision: (data['editRevision'] as num?)?.toInt() ?? 0,
      status: data['status'] as String? ?? TOStatus.active,
      statusUpdatedAt: parseTimestampNullable(data['statusUpdatedAt']),
      isManualClosed: data['isManualClosed'] as bool? ?? false,
      closedAt: parseTimestampNullable(data['closedAt']),
      closedBy: data['closedBy'] as String?,
      closedReasonCode: data['closedReason'] as String?,
      reopenedAt: parseTimestampNullable(data['reopenedAt']),
      reopenedBy: data['reopenedBy'] as String?,
      publishMode: data['publishMode'] as String? ?? 'immediate',
      publishAt: parseTimestampNullable(data['publishAt']),
      publishedAt: parseTimestampNullable(data['publishedAt']),
      publishBlockedReason: data['publishBlockedReason'] as String?,
      isPublished: data['isPublished'] as bool? ?? true,
      publishStateKnown: data['isPublished'] is bool,
      publishDaysBefore: (data['publishDaysBefore'] as num?)?.toInt(),
      publishTime: data['publishTime'] as String?,
      isDeleted: data['isDeleted'] as bool? ?? false,
      deletedAt: parseTimestampNullable(data['deletedAt']),
      creatorUID: data['creatorUID'] as String? ?? '',
      // createdAt 누락 시 DateTime.now() 폴백 — 서버 미저장 임시 객체나 마이그레이션 전 문서에서 발생 가능
      createdAt: parseTimestampNullable(data['createdAt']) ?? AppClock.now(),
      storedCreatedAt: parseTimestampNullable(data['createdAt']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'businessId': businessId,
      'businessName': businessName,
      'businessAddress': businessAddress,
      'businessCity': businessCity,
      'businessDistrict': businessDistrict,
      'type': type,
      'title': title,
      if (groupTitle != null && groupTitle!.isNotEmpty) 'groupTitle': groupTitle,
      'description': description,
      'workDetails': WorkDetailData.listToFirestore(workDetails),
      'totalSlots': totalSlots,
      if (rangeStart != null) 'rangeStart': Timestamp.fromDate(rangeStart!),
      if (rangeEnd != null) 'rangeEnd': Timestamp.fromDate(rangeEnd!),
      'workDays': workDays,
      'deadlineType': deadlineType,
      'hoursBeforeStart': hoursBeforeStart,
      if (applicationDeadline != null)
        'applicationDeadline': Timestamp.fromDate(applicationDeadline!),
      if (contractPeriodType != null) 'contractPeriodType': contractPeriodType,
      if (postingDurationDays != null) 'postingDurationDays': postingDurationDays,
      if (postingExpiryDateServer != null)
        'postingExpiryDate': Timestamp.fromDate(postingExpiryDateServer!),
      if (workStartAvailableFrom != null)
        'workStartAvailableFrom': Timestamp.fromDate(workStartAvailableFrom!),
      if (workStartAvailableUntil != null)
        'workStartAvailableUntil': Timestamp.fromDate(workStartAvailableUntil!),
      'totalRequired': totalRequired,
      'totalConfirmed': totalConfirmed,
      'totalPending': totalPending,
      'editRevision': editRevision,
      'status': status,
      if (statusUpdatedAt != null)
        'statusUpdatedAt': Timestamp.fromDate(statusUpdatedAt!),
      'isManualClosed': isManualClosed,
      if (closedAt != null) 'closedAt': Timestamp.fromDate(closedAt!),
      if (closedReasonCode != null) 'closedReason': closedReasonCode,
      'closedBy': closedBy,
      if (reopenedAt != null) 'reopenedAt': Timestamp.fromDate(reopenedAt!),
      'reopenedBy': reopenedBy,
      'publishMode': publishMode,
      if (publishAt != null) 'publishAt': Timestamp.fromDate(publishAt!),
      'isPublished': isPublished,
      'publishDaysBefore': publishDaysBefore,
      'publishTime': publishTime,
      'isDeleted': isDeleted,
      if (deletedAt != null) 'deletedAt': Timestamp.fromDate(deletedAt!),
      'creatorUID': creatorUID,
      'createdAt': Timestamp.fromDate(createdAt),
    };
  }

  TOModel copyWith({
    String? id,
    String? businessId,
    String? businessName,
    String? businessAddress,
    String? businessCity,
    String? businessDistrict,
    String? businessImageThumbnailUrl,
    String? type,
    String? title,
    String? groupTitle,
    bool clearGroupTitle = false,
    String? description,
    List<WorkDetailData>? workDetails,
    int? totalSlots,
    DateTime? rangeStart,
    DateTime? rangeEnd,
    List<String>? workDays,
    String? deadlineType,
    int? hoursBeforeStart,
    DateTime? applicationDeadline,
    int? totalRequired,
    int? totalConfirmed,
    int? totalPending,
    int? editRevision,
    String? status,
    DateTime? statusUpdatedAt,
    bool? isManualClosed,
    DateTime? closedAt,
    String? closedBy,
    String? closedReasonCode,
    DateTime? reopenedAt,
    String? reopenedBy,
    String? publishMode,
    DateTime? publishAt,
    bool? isPublished,
    int? publishDaysBefore,
    String? publishTime,
    String? contractPeriodType,
    bool clearContractPeriodType = false,
    int? postingDurationDays,
    bool clearPostingDuration = false,
    DateTime? postingExpiryDateServer,
    bool clearPostingExpiryDateServer = false,
    DateTime? workStartAvailableFrom,
    bool clearWorkStartAvailableFrom = false,
    DateTime? workStartAvailableUntil,
    bool clearWorkStartAvailableUntil = false,
    String? creatorUID,
    DateTime? createdAt,
    bool? isDeleted,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
  }) {
    return TOModel(
      id: id ?? this.id,
      businessId: businessId ?? this.businessId,
      businessName: businessName ?? this.businessName,
      businessAddress: businessAddress ?? this.businessAddress,
      businessCity: businessCity ?? this.businessCity,
      businessDistrict: businessDistrict ?? this.businessDistrict,
      businessImageThumbnailUrl: businessImageThumbnailUrl ?? this.businessImageThumbnailUrl,
      type: type ?? this.type,
      title: title ?? this.title,
      groupTitle: clearGroupTitle ? null : (groupTitle ?? this.groupTitle),
      description: description ?? this.description,
      workDetails: workDetails ?? this.workDetails,
      totalSlots: totalSlots ?? this.totalSlots,
      rangeStart: rangeStart ?? this.rangeStart,
      rangeEnd: rangeEnd ?? this.rangeEnd,
      workDays: workDays ?? this.workDays,
      deadlineType: deadlineType ?? this.deadlineType,
      hoursBeforeStart: hoursBeforeStart ?? this.hoursBeforeStart,
      applicationDeadline: applicationDeadline ?? this.applicationDeadline,
      totalRequired: totalRequired ?? this.totalRequired,
      totalConfirmed: totalConfirmed ?? this.totalConfirmed,
      totalPending: totalPending ?? this.totalPending,
      editRevision: editRevision ?? this.editRevision,
      status: status ?? this.status,
      statusUpdatedAt: statusUpdatedAt ?? this.statusUpdatedAt,
      isManualClosed: isManualClosed ?? this.isManualClosed,
      closedAt: closedAt ?? this.closedAt,
      closedBy: closedBy ?? this.closedBy,
      closedReasonCode: closedReasonCode ?? this.closedReasonCode,
      reopenedAt: reopenedAt ?? this.reopenedAt,
      reopenedBy: reopenedBy ?? this.reopenedBy,
      publishMode: publishMode ?? this.publishMode,
      publishAt: publishAt ?? this.publishAt,
      publishedAt: publishedAt,
      isPublished: isPublished ?? this.isPublished,
      publishStateKnown: isPublished != null ? true : publishStateKnown,
      publishDaysBefore: publishDaysBefore ?? this.publishDaysBefore,
      publishTime: publishTime ?? this.publishTime,
      contractPeriodType: clearContractPeriodType ? null : (contractPeriodType ?? this.contractPeriodType),
      postingDurationDays: clearPostingDuration ? null : (postingDurationDays ?? this.postingDurationDays),
      postingExpiryDateServer: clearPostingExpiryDateServer ? null : (postingExpiryDateServer ?? this.postingExpiryDateServer),
      workStartAvailableFrom: clearWorkStartAvailableFrom ? null : (workStartAvailableFrom ?? this.workStartAvailableFrom),
      workStartAvailableUntil: clearWorkStartAvailableUntil ? null : (workStartAvailableUntil ?? this.workStartAvailableUntil),
      creatorUID: creatorUID ?? this.creatorUID,
      createdAt: createdAt ?? this.createdAt,
      storedCreatedAt: storedCreatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
    );
  }

  // ── 타입 헬퍼 ─────────────────────────────────────

  bool get isFlexType => type == TOType.flex;
  bool get isContractType => type == TOType.contract;

  /// 소프트 삭제 여부 — isDeleted == true이면 관리자가 삭제 처리한 공고
  bool get isSoftDeleted => isDeleted;

  /// 관리자 카드에 표시할 제목 (groupTitle 없으면 title 사용)
  String get displayGroupTitle =>
      (groupTitle?.isNotEmpty == true) ? groupTitle! : title;

  /// [R7-P1-PRODUCT §8] 사용자 노출 용어를 "장기"로 통일했다.
  ///
  ///   같은 isLongTerm 타입이 공고 카드에서는 "고정", 인력 현황에서는
  ///   "장기"로 보였다. 코드베이스에서도 11곳은 "장기", 6곳은 "고정"이었다.
  ///
  ///   "고정"은 고정근무·고정시간·**고정 근무자**로도 읽혀 뜻이 갈린다.
  ///   특히 "고정 근무자"는 상시 인력 명부라는 **다른 개념**이므로,
  ///   공고 타입을 "장기"라고 부르면 둘이 오히려 또렷이 구분된다.
  ///   그래서 명부 쪽 "고정 근무자"는 그대로 둔다.
  ///
  ///   enum·state 이름(TOType.contract)은 건드리지 않는다 — 노출 어휘만이다.
  String get typeLabel => isFlexType ? '단기 근무' : '장기 근무';

  // ── workDetails 집계 (computed) ───────────────────

  int get workDetailCount => workDetails.length;

  int? get minWage => workDetails.isEmpty
      ? null
      : workDetails.map((d) => d.wage).reduce((a, b) => a < b ? a : b);

  int? get maxWage => workDetails.isEmpty
      ? null
      : workDetails.map((d) => d.wage).reduce((a, b) => a > b ? a : b);

  String? get wageType => workDetails.isEmpty ? null : workDetails.first.wageType;

  String get timeRange {
    if (workDetails.isEmpty) return '--:-- ~ --:--';
    final starts = workDetails.map((d) => d.startTime).toList()..sort();
    final ends = workDetails.map((d) => d.endTime).toList()..sort();
    // isEmpty 가드 직후 — starts/ends 모두 ≥1개 보장, .first/.last 안전
    return '${starts.first} ~ ${ends.last}';
  }

  // ── 상태 헬퍼 ─────────────────────────────────────

  // totalRequired=0 이면 isFull=false (항상 모집 중) — "인원 제한 없음" 의도한 설계
  // TO 생성 시 totalRequired=0으로 저장하면 슬롯 수 무제한으로 운영 가능
  //
  // [INVITE-CAPACITY] 슬롯(flex) 공고는 **합계로 판정하지 않는다**.
  //   totalRequired 는 만료된 날짜의 필요 인원이 빠진 값(서버 TO-M-06)이고
  //   totalConfirmed 는 모든 날짜를 센다 — 모집단이 다르다. 그래서
  //     닫힌 날 2/2 확정(필요 차감) + 열린 날 0/2  →  합계 2 ≥ 2  →  "꽉 참"
  //   이 되어 열린 날의 확정 버튼이 숨고 근로자 화면은 "모집 종료"라고 했다.
  //   서버가 슬롯 status 에서 정한 FULL(열린 슬롯이 모두 찼다)을 그대로 따른다.
  //   FULL ≠ DONE: 닫힌 날짜의 미충원은 이 값으로 말하지 않는다(날짜 행은 slot.isFull).
  bool get isFull => isFlexType
      ? status == TOStatus.full
      : totalRequired > 0 && totalConfirmed >= totalRequired;
  bool get isActive => status == TOStatus.active;
  bool get isScheduledPublish => publishMode == 'scheduled';

  bool get isPendingPublish {
    if (!isScheduledPublish || isPublished || publishAt == null) return false;
    return AppClock.now().isBefore(publishAt!);
  }

  // 닫힘 여부 단일 판단 — Firestore status + 런타임 만료 조건 통합
  // isManualClosed는 CF 갱신 전(최대 30분)에도 즉시 반영
  // contract TO: 게시만료(isPostingExpired) 또는 지원마감(isDeadlinePassed)도 마감으로 처리
  bool get isClosed =>
      isManualClosed ||
      isFull ||
      status == TOStatus.closed ||
      status == TOStatus.expired ||
      (isContractType && (isPostingExpired || isDeadlinePassed));

  // ── [R8-P9C] flex 공고의 근로자 노출 판정 ─────────────────────
  //
  //   근로자 목록은 슬롯 서브컬렉션을 읽지 않는다. 그래서 날짜 판단은
  //   공고 문서가 들고 있는 값에만 기댈 수 있는데, 그 값들이 서로
  //   신뢰도가 다르다.
  //
  //     isManualClosed / status / isPublished  — writer 가 항상 갱신한다
  //     totalSlots                             — 슬롯 추가·삭제 때 증감한다
  //     dates(slotDateKeys)                    — 생성 시 1회, 이후 갱신 없음
  //     rangeEnd                               — 생성 시 1회, 이후 갱신 없음
  //
  //   뒤처질 수 있는 값으로 **숨기면** 살아 있는 일자리가 사라진다.
  //   그래서 숨김 판단은 신뢰 가능한 값으로만 하고, 날짜는 "확실히 알 때"만
  //   쓴다. 모르면 노출한다 — 최종 판정은 서버 지원 게이트가 한다.

  /// `dates` 를 근거로 "이 공고는 과거 날짜뿐"이라고 단정해도 되는가.
  ///
  /// `totalSlots` 가 `dates` 길이보다 크면 기록되지 않은 슬롯이 있다는 뜻이다.
  /// 그때는 `dates` 만 보고 숨기면 새로 추가된 미래 날짜를 놓친다.
  bool get slotDatesLookComplete =>
      slotDateKeys.isNotEmpty && totalSlots <= slotDateKeys.length;

  /// 슬롯이 하나도 없다고 두 신호가 함께 말하는가.
  ///
  /// flex 지원은 서버에서 slotId 가 필수라, 슬롯이 없으면 지원할 대상 자체가
  /// 없다. 두 값이 모두 비어 있을 때만 그렇게 본다 — `totalSlots` 는 증감
  /// 반영 전 순간 0으로 읽힐 수 있어서 혼자서는 근거가 되지 못한다.
  bool get hasNoSlotsAtAll => slotDateKeys.isEmpty && totalSlots == 0;

  /// [todayKey]는 KST 기준 'YYYY-MM-DD'. 같은 포맷끼리의 문자열 비교다.
  ///
  /// 서버 `callableApplyToTO` 게이트와 같은 의미를 쓴다:
  ///   isManualClosed / status CLOSED / status SCHEDULED → 전면 차단.
  ///   status FULL 은 슬롯 공고에서 차단 사유가 아니다(다른 날짜가 살아 있다).
  bool isVisibleToWorkerFlex(String todayKey) {
    if (isManualClosed) return false;
    if (!isPublished) return false;
    if (status == TOStatus.closed ||
        status == TOStatus.expired ||
        status == TOStatus.scheduled) {
      return false;
    }
    if (hasNoSlotsAtAll) return false;
    // 날짜를 확실히 알 때만 "과거뿐"이라고 말한다.
    if (slotDatesLookComplete &&
        slotDateKeys.every((d) => d.compareTo(todayKey) < 0)) {
      return false;
    }
    return true;
  }

  /// [4J.0B] PENDING 지원자 승인 가능 여부 — isClosed보다 세분화된 판단
  ///
  /// - isManualClosed ONLY: 허용 (4I 설계 — 기존 PENDING은 관리자가 계속 처리 가능)
  /// - isFull: 거부 (정원 충족, CF capacity guard에서도 차단)
  /// - TIME_EXPIRED / POSTING_EXPIRED: 거부 (근무 시점·게시 기간 만료)
  /// - isContractType + postingExpired/deadlinePassed: 거부
  bool get canApprovePending =>
      !isFull &&
      status != TOStatus.expired &&
      !(status == TOStatus.closed && !isManualClosed) &&
      !(isContractType && (isPostingExpired || isDeadlinePassed));

  // ── contract 전용 ─────────────────────────────────

  /// preset 기간 여부
  bool get hasPresetPeriod => contractPeriodType != null && contractPeriodType != 'custom';

  /// 신규 근무 시작 가능기간 필드 존재 여부 (preset 전용)
  /// false이면 legacy 공고 — 기존 동작 유지
  bool get hasWorkStartAvailableRange =>
      workStartAvailableFrom != null && workStartAvailableUntil != null;

  /// [12-06 FSM 소급 D1 후속 · 판정 FSM_retro_audit_5 §8] 근무 시작 가능 기간이 끝나 **고를 시작일이 0일**인가.
  ///   장기 지원은 KST 내일부터 시작일을 고른다 — 내일이 시작 가능 기간 마지막 날보다 뒤면 지원할 수 없다.
  ///   예전엔 지원 마감·게시 만료 전이라 목록·상세가 '모집중'으로 보였고 지원 시트만 막혔다(실기기 D1).
  ///   preset 이고 기간 필드가 완전할 때만 판단한다 — custom·legacy 는 false(기존 동작 그대로 · 임의 숨김 0).
  ///   목록·카드·상세·지원 시트가 이 하나를 쓴다. 기존 지원·계약을 바꾸지 않는다.
  bool get isStartWindowExhausted {
    if (!isContractType || contractPeriodType == 'custom' || !hasWorkStartAvailableRange) return false;
    final tomorrow = FormatHelper.toKstDate(AppClock.now()).add(const Duration(days: 1));
    return tomorrow.isAfter(FormatHelper.toKstDate(workStartAvailableUntil!));
  }

  /// 계약 기간 레이블
  String get contractPeriodLabel {
    switch (contractPeriodType) {
      case '15days': return '15일';
      case '1month': return '1개월';
      case '3months': return '3개월';
      case '6months': return '6개월';
      case '1year': return '1년';
      case 'custom': return '직접 입력';
      default: return '';
    }
  }

  /// 주어진 시작일에서 계약 종료일(= **마지막 유효일**) 계산.
  ///
  /// 규칙은 이 파일에 없다 — `lib/utils/contract_period.dart` 하나다
  /// (`kContractPeriodRuleVersion`). 서버 `functions/src/contract_period.ts`
  /// 가 같은 규칙을 쓰고, 두 구현은 공유 벡터
  /// `test/fixtures/contract_period_vectors.json` 으로 묶여 있다.
  ///
  /// [startDate] 는 **달력에서 고른 날짜**로 본다 — 성분을 그대로 KST
  /// 달력일로 읽는다(`kstDayKeyOfCivil`). 기기 시간대와 무관하다.
  /// 반환값은 그 KST 달력일의 **KST 자정 instant** 로,
  /// 저장소의 DATE_ONLY 관례(`slot.date`·`workDate`)와 같은 꼴이다.
  ///
  /// 예전 식은 `(start + N달, 월말 clamp)
  /// - 1일` 이었다. 월중 기산에서는 민법 160② 와 같았지만 **해당일이 없는
  /// 달에서 clamp 후 또 하루를 빼서** 하루 짧았다(1/31 + 1개월 → 2/27).
  /// 그리고 기기 로컬 성분으로 계산해 UTC+13 기기에서 하루 밀렸다.
  /// 서버는 아예 다른 식이어서 확정 시 3/3 으로 덮어썼다.
  /// 자세한 경위는 `docs/r7-contract-monthend-audit.md`.
  DateTime computeContractEndDate(DateTime startDate) {
    final startKstDay = FormatHelper.kstDayKeyOfCivil(startDate);
    final end = contractPeriodEndInstant(startKstDay, contractPeriodType);
    if (end != null) return end;
    // `custom` 이거나 알 수 없는 유형 — 고정 종료일이 있으면 그것이다.
    return rangeEnd ?? startDate;
  }

  String get workDaysLabel {
    if (!isContractType || workDays.isEmpty) return '';
    final count = workDays.length;
    if (count == 7) return '매일 근무';
    if (count == 6) {
      final all = ['월', '화', '수', '목', '금', '토', '일'];
      final off = all.firstWhere((d) => !workDays.contains(d));
      return '주 6일 ($off 휴무)';
    }
    if (count == 5) {
      final all = ['월', '화', '수', '목', '금', '토', '일'];
      final off = all.where((d) => !workDays.contains(d)).join(', ');
      return '주 5일 ($off 휴무)';
    }
    return '주 $count일 (${workDays.join(', ')})';
  }

  // ── 예약 공개 ─────────────────────────────────────

  String? get publishAtDisplay =>
      publishAt != null ? FormatHelper.formatDateTime(publishAt!) : null;

  // ── 인원 ─────────────────────────────────────────

  /// 남은 모집 인원 — 확정 초과 시(데이터 불일치 등) 0으로 클램핑
  /// (totalConfirmed가 totalRequired를 초과하더라도 음수 노출 방지 — A09)
  int get availableSlots => (totalRequired - totalConfirmed).clamp(0, totalRequired);

  // ── 마감 상태 (contract용) ────────────────────────

  bool get isDeadlinePassed {
    if (applicationDeadline == null) return false;
    return AppClock.now().isAfter(applicationDeadline!);
  }

  // ── 게시 만료 (contract용, postingDurationDays 기반) ─────────

  /// 근로자 목록의 'N분 전' 기준 — **공개된 시각**(만든 시각이 아니다).
  ///
  ///   1. 서버 `publishedAt`(예약 공개 경로가 적는다)
  ///   2. 장기: 서버 게시 만료일 − 게시 기간 — 서버가 공개 순간 `now + 기간` 으로 적고, 편집 때도
  ///      같은 식으로 '원래 공개 시각'을 역산한다(callableUpdateTO). 숨김 → 재공개는 만료일을 유지하므로
  ///      처음 공개 시각이 된다.
  ///   3. 이미 지난 예약 공개 시각 `publishAt`
  ///   4. 만든 시각 `createdAt`
  ///   결과는 [createdAt] 보다 앞서거나 [now] 보다 뒤일 수 없다(어긋난 값은 경계로 자른다).
  DateTime postedAt({DateTime? now}) {
    final n = now ?? AppClock.now();
    DateTime? cand = publishedAt;
    if (cand == null &&
        postingExpiryDateServer != null &&
        postingDurationDays != null &&
        postingDurationDays! > 0) {
      cand = postingExpiryDateServer!.subtract(Duration(days: postingDurationDays!));
    }
    if (cand == null && publishAt != null && !publishAt!.isAfter(n)) cand = publishAt;
    var r = cand ?? createdAt;
    if (r.isBefore(createdAt)) r = createdAt;
    if (r.isAfter(n)) r = n;
    return r;
  }

  /// 게시 만료일: 서버 저장값 우선, 없으면 publishAt(또는 createdAt) + postingDurationDays 계산
  DateTime? get postingExpiryDate {
    if (postingExpiryDateServer != null) return postingExpiryDateServer;
    if (postingDurationDays == null) return null;
    final base = publishAt ?? createdAt;
    return base.add(Duration(days: postingDurationDays!));
  }

  /// "MM/DD" 형식 게시 만료일 (null = 무기한)
  ///
  /// [R7-P1-2 DEVICE.1] 같은 카드의 다른 날짜와 같은 달력을 써야 한다 —
  ///   기기 성분을 직접 읽으면 UTC 기기에서 하루 앞으로 밀린다.
  String? get formattedPostingExpiry {
    final d = postingExpiryDate;
    if (d == null) return null;
    return FormatHelper.formatDateShort(d);
  }

  bool get isPostingExpired {
    final d = postingExpiryDate;
    if (d == null) return false;
    // [12-06 감사9 A9-06] 서버와 같은 순간 기준 — 지원 서버(apply_to)·한도(posting/shared)·스케줄러 모두 `만료 시각 < 지금`.
    //   예전엔 '만료일 당일은 표시, 다음날 00:00(KST) 이후 숨김'이라, 만료 시각 뒤 자정까지 열린 공고로 보였고
    //   지원을 누르면 서버가 '게시 기간이 만료된 공고입니다'로 거절했다.
    return d.isBefore(AppClock.now());
  }

  String get closedReason {
    if (isManualClosed) return '수동 마감';
    if (isFull) return '인원 충족';
    // [R6-B J31] 만료 원인 = 공고 표 '공고 만료'('슬롯 만료' 는 내부 말).
    if (status == TOStatus.expired) return StatusPresentations.ofPosting(TOStatus.expired).label;
    if (isDeadlinePassed) return '지원 마감';
    if (isPostingExpired) return '게시 기간 만료';
    return '';
  }

  @override
  String toString() =>
      'TOModel(id: $id, type: $type, title: $title, status: $status, '
      'slots: $totalSlots, workDetails: ${workDetails.length})';

  // ── 하위 호환성 getters ───────────────────────────────────────
  // 구 아키텍처(groups/date 기반)에서 마이그레이션 중인 화면에서 사용.
  // Phase 5-6 리팩터링 완료 후 제거 예정.

  /// 공고 대표 날짜
  /// - flex(단기): createdAt
  /// - contract custom: rangeStart (고정 계약 시작일)
  /// - contract preset 신규: workStartAvailableFrom (근무 시작 가능 첫날)
  /// - contract preset legacy(신규 필드 없음): rangeStart (기존 동작 유지)
  DateTime get date => rangeStart ?? workStartAvailableFrom ?? createdAt;

  /// isContractType 별칭
  bool get isLongTerm => isContractType;

  /// isFlexType 별칭
  bool get isShortTerm => isFlexType;

  /// 공고 자체의 계약 종료일
  /// - preset 장기공고: null
  ///   (지원자마다 희망 시작일이 달라 TO 단일 종료일 없음 — computeContractEndDate 사용)
  /// - custom 장기공고: rangeEnd (고정 종료일)
  /// - 단기(flex): null
  DateTime? get endDate {
    if (hasPresetPeriod) return null;
    return rangeEnd;
  }

  /// rangeStart 별칭
  DateTime? get startDate => rangeStart;

  /// type 별칭 (구 jobType)
  String get jobType => type;

  /// typeLabel 별칭 (구 jobTypeLabel)
  String get jobTypeLabel => typeLabel;

  /// MM/dd 형식 날짜
  String get formattedDate {
    final d = date;
    return '${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';
  }

  /// 실질 마감시각 — applicationDeadline 우선, 없으면 HOURS_BEFORE 계산
  /// user_to_card / 마감임박 판단의 단일 소스
  /// 공고 레벨 마감 시각 — 저장된 값만 반환 (contract TO: 지원 마감일)
  DateTime? get effectiveDeadline => applicationDeadline;

  /// [B2 · 판정 §1 행1] 공고 단위 지원 마감 임박 — [DeadlineText.isImminent](0 이상 · 24시간 이하 · Duration 비교).
  ///   닫힘은 기존 공용 판정 [isClosed](+ 시작 가능 기간 끝)가 먼저다. 예전 30분(`isDeadlineSoon` · 상세 머리)과
  ///   절삭 24시간(`isDeadlineUrgent` · 목록 카드) 두 사본을 이 하나로 합쳤다. [now] 는 호출부의 한 평가 시각.
  bool isApplyDeadlineImminent(DateTime now) => DeadlineText.isImminent(
      effectiveDeadline, now, closed: isClosed || isStartWindowExhausted);

  /// 마감시간 초과 여부 (구 isTimeExpired)
  bool get isTimeExpired => isDeadlinePassed;

  /// 첫 번째 업무의 시작 시간 (구 startTime)
  String get startTime {
    if (workDetails.isEmpty) return '--:--';
    final starts = workDetails.map((d) => d.startTime).toList()..sort();
    return starts.first;
  }

  /// 마지막 업무의 종료 시간 (구 endTime)
  String get endTime {
    if (workDetails.isEmpty) return '--:--';
    final ends = workDetails.map((d) => d.endTime).toList()..sort();
    return ends.last;
  }

  /// 구 그룹 시간 범위 설정 — no-op (TO는 불변 객체, 이 필드 제거됨)
  // ignore: use_setters_to_change_properties
}

/// TO 타입 상수 (to 컬렉션 type 필드)
abstract class TOType {
  static const String contract = 'contract'; // 장기 고정 근무
  static const String flex     = 'flex';     // 단기 날짜별 근무
}

/// TO Firestore 상태 상수 (대문자 — TO 컬렉션 convention)
abstract class TOStatus {
  static const String active    = 'ACTIVE';
  static const String closed    = 'CLOSED';
  static const String full      = 'FULL';
  static const String expired   = 'EXPIRED';
  static const String scheduled = 'SCHEDULED';
  /// 미공개(초안) — 관리자에게만 보이고 지원자에게 비공개
  static const String draft     = 'DRAFT';

  /// 모집 중 상태 그룹 (Firestore whereIn 쿼리용 — 관리자 TO 목록용)
  /// 주의: 지원자 공개 기준은 isPublished=true + [ACTIVE, FULL] — CF에서 처리
  static const List<String> openStates   = [active, full, scheduled];
  /// 마감 상태 그룹
  static const List<String> closedStates = [closed, expired];
}
