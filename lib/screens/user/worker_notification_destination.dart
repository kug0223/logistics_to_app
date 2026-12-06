import 'package:flutter/material.dart';

import '../../utils/toast_helper.dart';
import '../common/notification_screen_reads.dart';
import 'attendance_check_screen.dart';
import 'interim_settlement_result_destination.dart';
import 'my_applications_screen.dart';
import 'my_schedule_screen.dart';
import 'renewal_proposal_screen.dart';

/// [12-06 FSM P7 N08·N10 · 판정 FSM_policy_bundle_decision_1 A-2] 근로자 수신 알림의 목적지 — 알림함 탭과 푸시가 같은 판정을 쓴다.
///
///   예전: 같은 알림이 두 길에서 다른 곳으로 갔다.
///   · 연장 제안 — 알림함은 그 제안, 푸시는 screen 'renewalProposal' 분기가 없어 알림 목록.
///   · 확정 근무 변경 제안 — 알림함은 내 지원(원 지원서 포커스), 푸시는 분기가 없어 알림 목록.
///   · 중간정산 이체 완료(wageTransferred + screen interimSettlement) — 푸시는 수입 현황, 알림함은 내 일정.
///   · 출근 확인 요청 — 알림함만 '이미 응답함'을 확인했다.
///   · 근무 취소(workCanceled) · 계약 기간 종료(workerContractEnded) — 취소·종료 건이 보이지 않는 내 일정으로 갔다(N10).
///   미래 근무가 남는 사건(근무 예정 · 계약 종료 예정 · 연장 확정 · 해지 예정 · 변경 제안 철회)은 내 일정 그대로.
///   일반 wageTransferred(정규 이체)는 두 길 모두 내 일정 — 그대로.
enum WorkerNotificationDestination {
  myApplications,
  mySchedule,
  renewalProposal,
  interimSettlementResult,
  reconfirm,
}

/// [12-06 FSM 소급 P7 반복 focus] 푸시 중복 판정 키 — 지목 대상이 있으면 키에 넣는다.
///   예전: 같은 화면(키)이 맨 위면 builder 를 버려, 제안 A 화면 위에서 제안 B 푸시를 눌러도 B 로 가지 않았다.
///   같은 대상의 연타만 건너뛰고, 다른 대상은 새로 연다.
String notificationFocusKey(String base, String? focusId) =>
    (focusId == null || focusId.isEmpty) ? base : '$base#$focusId';

/// type(서버 원문) → 목적지. 이 판정에 없는 type 은 null(각 라우터의 기존 분기).
WorkerNotificationDestination? workerNotificationDestinationOf(String? type, Map<String, dynamic>? data) {
  switch (type) {
    case 'renewalProposal':
      return WorkerNotificationDestination.renewalProposal;
    case 'confirmedReassignmentProposed':
    case 'workCanceled':
    case 'workerContractEnded':
      return WorkerNotificationDestination.myApplications;
    case 'wageTransferred':
      return data?['screen']?.toString() == 'interimSettlement'
          ? WorkerNotificationDestination.interimSettlementResult
          : WorkerNotificationDestination.mySchedule;
    case 'workReminder':
    case 'workerContractExpiring':
    case 'contractRenewed':
    case 'contractTerminating':
    case 'confirmedReassignmentCanceled':
      return WorkerNotificationDestination.mySchedule;
    case 'reconfirmRequest':
      return WorkerNotificationDestination.reconfirm;
  }
  return null;
}

/// 내 지원 목록에서 포커스할 지원서 — 변경 제안은 원 지원서(sourceApplicationId), 그 밖은 applicationId.
String? workerNotificationFocusApplicationId(String? type, Map<String, dynamic>? data) {
  final key = type == 'confirmedReassignmentProposed' ? 'sourceApplicationId' : 'applicationId';
  final v = data?[key];
  final s = v?.toString();
  return (s == null || s.isEmpty) ? null : s;
}

/// 목적지 열기. [push] = 라우트를 쌓는 방법(알림함 = Navigator.push · 푸시 = 중복 방지 push).
Future<void> openWorkerNotificationDestination(
  BuildContext context, {
  required WorkerNotificationDestination destination,
  required String? type,
  required Map<String, dynamic>? data,
  required String? uid,
  required Future<void> Function(WidgetBuilder builder, String destinationKey) push,
}) async {
  switch (destination) {
    case WorkerNotificationDestination.myApplications:
      final focus = workerNotificationFocusApplicationId(type, data);
      await push((_) => MyApplicationsScreen(focusApplicationId: focus), notificationFocusKey('my_applications', focus));
    case WorkerNotificationDestination.mySchedule:
      await push((_) => const MyScheduleScreen(), 'my_schedule');
    case WorkerNotificationDestination.renewalProposal:
      final pid = data?['proposalId']?.toString();
      await push((_) => RenewalProposalScreen(focusProposalId: (pid == null || pid.isEmpty) ? null : pid),
          notificationFocusKey('renewal_proposal', pid));
    case WorkerNotificationDestination.interimSettlementResult:
      await openInterimSettlementResult(context, type: type, uid: uid, push: push);
    case WorkerNotificationDestination.reconfirm:
      await openReconfirmDestination(applicationId: data?['applicationId']?.toString(), push: push);
  }
}

/// 출근 확인 요청 — 이미 응답한 요청이면 안내 뒤 내 일정, 아니면 출근 확인 화면. (알림함 · 푸시 한 벌)
///   조회 실패는 확인을 건너뛰고 출근 확인 화면으로 간다(그 화면이 지금 상태를 다시 읽는다 — 예전 알림함과 같다).
Future<void> openReconfirmDestination({
  required String? applicationId,
  required Future<void> Function(WidgetBuilder builder, String destinationKey) push,
  Future<bool> Function(String applicationId)? isAnswered,
}) async {
  if (applicationId != null && applicationId.isNotEmpty) {
    try {
      final answered = await (isAnswered ?? reconfirmAlreadyAnswered)(applicationId);
      if (answered) {
        ToastHelper.showInfo('이미 처리된 근무 확인 요청입니다.');
        await push((_) => const MyScheduleScreen(), 'my_schedule');
        return;
      }
    } catch (e) {
      debugPrint('[openReconfirmDestination] applicationId 조회 실패: $e');
    }
  }
  await push((_) => const AttendanceCheckScreen(), 'attendance_check');
}

/// 지원서의 reconfirmRespondedAt 이 있으면 이미 응답한 요청.
Future<bool> reconfirmAlreadyAnswered(String applicationId) async {
  final doc = await readNotificationApplication(applicationId);
  return doc.exists && doc.data()?['reconfirmRespondedAt'] != null;
}
