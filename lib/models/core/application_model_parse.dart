part of 'application_model.dart';

// 지원 문서(Map) → ApplicationModel 변환 — ApplicationModel.fromMap 의 본문. application_model.dart 에서 나눔(동작 동일).
ApplicationModel _applicationModelFromMap(Map<String, dynamic> data, String documentId) {
  return ApplicationModel(
    id: documentId,
    businessId: data['businessId'] ?? '',
    businessName: data['businessName'] ?? '',
    toTitle: data['toTitle'] ?? '',
    // workDate는 DB 스키마 필수 필드 — 누락 시 의도적으로 ArgumentError throw (fast-fail)
    workDate: data['workDate'] != null
        ? parseTimestamp(data['workDate'])
        : (throw ArgumentError('ApplicationModel: workDate 필드 누락 (id: $documentId)')),
    workEndDate: parseTimestampNullable(data['workEndDate']),
    workEndDatePresentedAtApply:
        parseTimestampNullable(data['workEndDatePresentedAtApply']),
    workEndDateRevisedAt:
        parseTimestampNullable(data['workEndDateRevisedAt']),
    workDays: data['workDays'] != null
        ? List<String>.from(data['workDays'])
        : null,  // ⭐
    startTime: data['startTime'] ?? '',
    endTime: data['endTime'] ?? '',
    uid: data['uid'] ?? '',
    selectedWorkType: data['selectedWorkType'] ?? '',
    workDetailId: data['workDetailId'],
    wdId: data['wdId'] as String?,
    toId: data['toId'],
    slotId: data['slotId'],
    groupId: data['groupId'],
    wage: (data['wage'] as num?)?.toInt() ?? 0,
    // 🔥 업무 상세 정보
    wageType: data['wageType'],
    // [POSTING-V2-03I.3] 없으면 null — 레거시 지원서와 구분된다
    baseHourlyWage: (data['baseHourlyWage'] as num?)?.toInt(),
    baseHourlyWageMode: data['baseHourlyWageMode'] as String?,
    breakMinutes: (data['breakMinutes'] as num?)?.toInt(),
    nightAllowanceApplied: data['nightAllowanceApplied'] as bool?,
    nightIncluded: data['nightIncluded'] as bool?,
    taxDeductionType: data['taxDeductionType'] as String?,
    // [R7-PAYROLL-POLICY.4] 없으면 null — 사업장 현재 기준으로 계산되는
    //   레거시 근무다. 기본값으로 채워 "약속된 기준" 처럼 만들지 않는다.
    attendancePolicySnapshot: data['attendancePolicySnapshot'] is Map
        ? AttendanceRules.fromMap(Map<String, dynamic>.from(
            data['attendancePolicySnapshot'] as Map))
        : null,
    attendancePolicyAcknowledgement:
        data['attendancePolicyAcknowledgement'] is Map
            ? AttendancePolicyConfirmation.acknowledgementFromMap(
                Map<String, dynamic>.from(
                    data['attendancePolicyAcknowledgement'] as Map))
            : null,
    workTypeIcon: data['workTypeIcon'],
    workTypeColor: data['workTypeColor'],
    workTypeBackgroundColor: data['workTypeBackgroundColor'],
    originalWorkType: data['originalWorkType'],
    originalWage: (data['originalWage'] as num?)?.toInt(),
    changedAt: parseTimestampNullable(data['changedAt']),
    changedBy: data['changedBy'],
    status: data['status'] ?? 'PENDING',
    appliedAt: data['appliedAt'] != null
        ? parseTimestamp(data['appliedAt'])
        : (throw ArgumentError('ApplicationModel: appliedAt 필드 누락 (id: $documentId)')),
    confirmedAt: parseTimestampNullable(data['confirmedAt']),
    confirmedBy: data['confirmedBy'],
    // ⭐ Phase 2: 추가
    canceledAt: parseTimestampNullable(data['canceledAt']),
    cancelReason: data['cancelReason'],
    conflictingAppId: data['conflictingAppId'],
    conflictingBusiness: data['conflictingBusiness'],
    conflictingTime: data['conflictingTime'],
    applicationMessage: data['applicationMessage'],
    confirmMessage: data['confirmMessage'],
    rejectMessage: data['rejectMessage'],
    cancelMessage: data['cancelMessage'],
    // 🔥 Phase A: 퇴사 관리
    resignRequestedAt: parseTimestampNullable(data['resignRequestedAt']),
    resignRequestDate: parseTimestampNullable(data['resignRequestDate']),
    resignStatus: data['resignStatus'],
    resignApprovedAt: parseTimestampNullable(data['resignApprovedAt']),
    resignApprovedBy: data['resignApprovedBy'],
    // M-4: 퇴사 거절 전용 필드 파싱 추가
    resignRejectedAt: parseTimestampNullable(data['resignRejectedAt']),
    resignRejectedBy: data['resignRejectedBy'],
    resignRejectReason: data['resignRejectReason'],
    actualResignDate: parseTimestampNullable(data['actualResignDate']),
    // 🔥 Phase C: 계약해지 관리
    terminationStatus: data['terminationStatus'],
    terminationRequestedAt: parseTimestampNullable(data['terminationRequestedAt']),
    terminationReason: data['terminationReason'],
    terminationEffectiveDate: parseTimestampNullable(data['terminationEffectiveDate']),
    terminationAutoApproveAt: parseTimestampNullable(data['terminationAutoApproveAt']), // [B6] 서버 전용
    terminationRequestedByUid: data['terminationRequestedByUid'],
    terminationRespondedAt: parseTimestampNullable(data['terminationRespondedAt']),
    terminationRejectReason: data['terminationRejectReason'],
    // 🔄 계약 연장/종료 관리
    renewalDecision: data['renewalDecision'],
    renewalNotifiedAt: parseTimestampNullable(data['renewalNotifiedAt']),
    renewedFromApplicationId: data['renewedFromApplicationId'],
    // ⭐ 장기공고 희망 시작일
    desiredStartDate: parseTimestampNullable(data['desiredStartDate']),
    leaveDates: data['leaveDates'] != null
        ? (data['leaveDates'] as List)
            .map((e) => parseTimestampNullable(e))
            .whereType<DateTime>()
            .toList()
        : null,
    extraWorkDates: data['extraWorkDates'] != null
        ? (data['extraWorkDates'] as List)
            .map((e) => parseTimestampNullable(e))
            .whereType<DateTime>()
            .toList()
        : null,
        // 🔥 상태 변경 이력
    statusHistory: data['statusHistory'] != null
        ? (data['statusHistory'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList()
        : null,
    applicationType: data['type'] as String?,
    isStarred: data['isStarred'] as bool? ?? false,
    lastContractRequestedAt: parseTimestampNullable(data['lastContractRequestedAt']),
    applicantName: data['applicantName'] as String?,
    reconfirmStatus: data['reconfirmStatus'] as String?,
    reconfirmSentAt: parseTimestampNullable(data['reconfirmSentAt']),
    reconfirmRespondedAt: parseTimestampNullable(data['reconfirmRespondedAt']),
    // 🎫 초대 시스템
    invitedBy: data['invitedBy'] as String?,
    invitedAt: parseTimestampNullable(data['invitedAt']),
    inviteExpiresAt: parseTimestampNullable(data['inviteExpiresAt']),
    // [R5.3B] 다른 업무 제안 (server-owned, 읽기 전용)
    offerKind: data['offerKind'] as String?,
    offerId: data['offerId'] as String?,
    sourceApplicationId: data['sourceApplicationId'] as String?,
    sourceWdId: data['sourceWdId'] as String?,
    sourceWorkType: data['sourceWorkType'] as String?,
    compensationOption: data['compensationOption'] as String?,
    reassignedToApplicationId: data['reassignedToApplicationId'] as String?,
    // Firestore 필드가 아니라 조회 시점에 서버가 계산해 준 값.
    //   **없으면 unknown이다.** 없음을 `자리 있음`으로 읽지 않는다 —
    //   그것이 UNKNOWN을 AVAILABLE로 흘려보낸 원래 결함이었다.
    workInstanceCapacityState:
        _parseCapacityState(data['workInstanceCapacityState']),
    // [INVITE-PREACCEPT] 조회 시점에 서버가 계산한 값. 없으면 unknown.
    inviteAcceptReadiness:
        parseInviteAcceptReadiness(data['inviteAcceptReadiness']),
    inviteAcceptDeadline: data['inviteAcceptDeadlineMs'] is num
        ? DateTime.fromMillisecondsSinceEpoch(
            (data['inviteAcceptDeadlineMs'] as num).toInt(), isUtc: true)
        : null,
    // [INVITE-CLOSURE-PROJECTION] 조회 시점에 서버가 계산한 값.
    publicIntakeClosed: data['publicIntakeClosed'] == true,
    inviteEndedReason: data['inviteEndedReason'] as String?,
    // [ID-CONSENT] 신분증 열람 사전동의 (legacy)
    idCardConsentGiven: data['idCardConsentGiven'] as bool? ?? false,
    idCardConsentAt: parseTimestampNullable(data['idCardConsentAt']),
    idCardConsentVersion: data['idCardConsentVersion'] as String?,
    // [DOCUMENT-CONSENT] 소득신고·급여처리 목적 서류 통합 동의 (V3 신규)
    documentAccessConsentGiven: data['documentAccessConsentGiven'] as bool? ?? false,
    documentAccessConsentAt: parseTimestampNullable(data['documentAccessConsentAt']),
    documentAccessConsentVersion: data['documentAccessConsentVersion'] as String?,
    // 좌석 반납 마커
    staffingReleasedAt: parseTimestampNullable(data['staffingReleasedAt']),
    staffingReleaseReason: data['staffingReleaseReason'] as String?,
  );
}
