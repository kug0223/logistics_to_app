part of 'notification_screen.dart';

// [R2-T2] notification_screen.dart 에서 옮긴 알림 탭 처리(_handleNotificationTap · 동작 동일 · 파일 1,500줄 상한).
extension _NotificationTapHandling on _NotificationScreenState {
  Future<void> _handleNotificationTap(
    BuildContext context,
    NotificationModel notification,
    NotificationProvider provider,
  ) async {
    if (_isHandlingTap) return;
    _isHandlingTap = true;
    // try/finally로 예외 발생 시에도 플래그를 반드시 해제한다.
    // 예외 없이 정상 완료해도 마지막에 해제되므로 중복 탭 방어가 유지된다.
    try {
      // 1. 읽음 처리 — 완료를 기다리지 않고 fire-and-forget (UI 반응성 우선)
      // [POSTING-V2-03A.1] FCM payload로 합성된 알림은 Firestore 문서 id가 없다.
      if (notification.id.isNotEmpty) {
        provider.markAsRead(notification.id).catchError((_) {});
      }

      if (!context.mounted) return;

      // 2. 알림 타입에 따른 화면 이동
      final userProvider = context.read<UserProvider>();
      // SubAdmin은 role==USER이지만 관리자 알림을 수신하므로 관리자 분기로 처리한다.
      // isUser만 체크하면 SubAdmin이 isUser==true → 근무자 화면으로 잘못 이동한다.
      // [12-06 감사6 N-04] 역할이 아니라 알림 기준 — 다른 사업장에서 근로자로 받은 서브관리자 알림은 내 근무 쪽으로 연다.
      final isUser = notificationOpensAsWorker(
        isUser: userProvider.isUser,
        isSubAdmin: userProvider.isSubAdmin,
        managedBusinessIds: userProvider.currentUser?.subAdminBusinessIds ?? const [],
        notification: notification,
      );

      switch (notification.type) {
      // ═══════════════════════════════════════════════════════════
      // 지원 관련 알림
      // ═══════════════════════════════════════════════════════════
      // applicationConfirmed·applicationRejected는 근무자(지원자) 전용 발송 — isUser 가드 불필요
      case NotificationType.applicationConfirmed:
      case NotificationType.applicationRejected:
        // [CROSS-DOMAIN-R5.1G.1] N3 — 이 알림은 지원서 **하나**에 대한 소식이다.
        //   여태 목록만 열어 어느 건인지 말하지 않았다. canonical identity는
        //   payload의 applicationId다(두 생산 지점 모두 넣는다).
        //   화면은 그 id로 **지금 상태를** 다시 읽어 연다 — payload에 실린
        //   과거 상태는 쓰지 않는다. id가 없는 옛 payload는 예전처럼 목록만 연다.
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => MyApplicationsScreen(
              focusApplicationId:
                  notification.data?['applicationId'] as String?,
            ),
          ),
        );
        break;

      // confirmationCanceled는 양방향:
      //   createConfirmationCanceled        → 지원자에게 (data에 toId/workDetailId 없음)
      //   createConfirmationCanceledByWorker → 관리자에게 (data에 toId/workDetailId 포함)
      // 관리자가 탭하면 권한 확인 후 WorkApplicantsDialog를 연다.
      //
      // [FCM vs 알림함 라우팅 불일치 — 의도적 유지]
      // FCMService의 confirmationCanceled는 screen: "mySchedule" 데이터를 받아 MyScheduleScreen으로 이동.
      // 알림함 탭은 MyApplicationsScreen으로 이동한다.
      //
      // 이 불일치는 의도적으로 유지한다:
      //   - 취소된 확정 지원(CONFIRMED→CANCELED)은 MyScheduleScreen에서 보이지 않는다.
      //     MyScheduleScreen은 PENDING/CONFIRMED/SCHEDULE_CHANGE 상태만 표시한다.
      //   - MyApplicationsScreen은 취소된 지원 내역을 포함하므로 근로자가 실제 내역을 확인할 수 있다.
      //   - FCM의 "mySchedule" 데이터 필드는 CF가 설정하지만 해당 화면에 해당 정보가 없으므로
      //     알림함은 더 적절한 MyApplicationsScreen을 사용한다.
      case NotificationType.confirmationCanceled:
        if (isUser) {
          // 취소된 지원 내역 확인 → MyApplicationsScreen (MyScheduleScreen은 취소 건 미표시)
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
          );
        } else {
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageTo.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            await _openWorkApplicantsFromNotification(context, notification);
          }
        }
        break;

      // 파트변경 알림 — 근무자에게만 발송, 내 지원내역에서 변경된 파트 확인 가능
      case NotificationType.workTypeChanged:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
        );
        break;

      // newApplication/applicationCanceled는 관리자에게만 발송되는 알림.
      // USER가 이 타입의 알림을 수신한 경우 → 에러 토스트 (MyApplicationsScreen 폴백 금지).
      case NotificationType.newApplication:
      case NotificationType.applicationCanceled:
        final legacyVoided = notification.type == NotificationType.applicationCanceled &&
            (notification.data?['contractId']?.toString() ?? '').isNotEmpty;
        if (isUser) {
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        } else if (!legacyVoided) {
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageTo.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            await _openWorkApplicantsFromNotification(context, notification);
          }
        } else {
          // [12-06 FSM P7 N07] 옛 '미서명 계약 무효' 알림(applicationCanceled + contractId) = 새 contractVoidedAdmin 과 같은 곳·같은 권한.
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageContract.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) _openVoidedContractsFromNotification(context, notification);
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // TO 초대 관련 알림
      // ═══════════════════════════════════════════════════════════
      // toInvite/toInviteCanceled — 초대받은 근로자에게 발송, 내 지원 현황에서 확인
      case NotificationType.toInvite:
      case NotificationType.toInviteCanceled:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
        );
        break;

      // toInviteAccepted/Declined — 초대한 관리자에게 발송
      // USER(근로자)가 수신한 경우 → 에러 토스트 (관리자 화면 진입 차단).
      case NotificationType.toInviteAccepted:
      case NotificationType.toInviteDeclined:
        if (isUser) {
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        } else {
          // [AUDIT.2R2] TO 초대 응답은 TO 관리 도메인 — canManageTo 필요.
          // BUSINESS_ADMIN(OWNER)은 _validateAdminNotificationAccess 내부에서 자동 통과.
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageTo.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            // [CALLER1-PATCH] IWS → WorkApplicantsDialog
            // 수락: CONFIRMED 지원자 auto-focus / 거절: REJECTED는 activeList 미포함(의도적 UX).
            await _openWorkApplicantsFromNotification(context, notification);
          }
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // [CROSS-DOMAIN-R5.3B] 다른 업무 제안 (PENDING 재배치)
      // ═══════════════════════════════════════════════════════════
      // workReassignmentOffered — 제안받은 근로자에게 발송.
      //   제안은 **어느 지원서인지**가 전부다. 목록만 열면 A와 B가 같은 날
      //   같은 사업장으로 나란히 보여서 무엇을 수락하는지 알 수 없다.
      //   그래서 대상 Application(B)을 정확히 지목해 연다 — FCM도 같은 값.
      case NotificationType.workReassignmentOffered:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => MyApplicationsScreen(
              focusApplicationId:
                  notification.data?['applicationId']?.toString(),
            ),
          ),
        );
        break;

      // [R5-F.1] 확정 근무의 변경 제안 — 원 지원(A)이 살아 있고 그 화면이
      //   제안을 다시 읽어 시트를 연다. 그래서 sourceApplicationId 로 간다.
      //   제안의 현재 상태는 화면이 다시 읽는다(payload 는 과거다).
      // [12-06 FSM P7 N08] 푸시와 같은 판정(workerNotificationDestinationOf) — 원 지원서 포커스.
      case NotificationType.confirmedReassignmentProposed:
        await _openWorkerNotificationDestination(context, notification, userProvider);
        break;

      // [R5-F.1] 서류 재등록 요청 — 근로자가 올리는 곳으로 간다.
      // [12-05 알림 전수] 서류 확인 결과도 같은 곳(내 서류 상태 · 반려면 다시 등록).
      case NotificationType.documentReuploadRequested:
      case NotificationType.documentReviewed:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => const DocumentManagementScreen(),
          ),
        );
        break;

      // workReassignmentAccepted/Declined — 제안한 관리자에게 발송.
      //   초대 결과와 같은 도메인(canManageTo)·같은 목적지를 쓴다.
      case NotificationType.workReassignmentAccepted:
      case NotificationType.workReassignmentDeclined:
      // [Q35 · 12-05] 확정 근무 변경 결과 — 같은 관리자 · 같은 권한 · 같은 지원자 목적지.
      case NotificationType.confirmedReassignmentAccepted:
      case NotificationType.confirmedReassignmentDeclined:
      case NotificationType.confirmedReassignmentSuperseded:
        if (isUser) {
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        } else {
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageTo.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            await _openWorkApplicantsFromNotification(context, notification);
          }
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // 스케줄 변경 관련 알림
      // ═══════════════════════════════════════════════════════════
      // scheduleChangeRequested: 근로자→관리자 발송 — ADMIN_ONLY
      // USER 수신은 데이터 불일치. 개인 화면으로 이동 금지.
      // [12-06 감사6 N-02] 관리자가 만든 요청(서버 type 'scheduleChangeRequest')은 근로자에게 간다 — 파서가 같은 값으로
      //   접으므로 근로자 쪽은 막다른 토스트가 아니라 내 요청(요청 카드가 있는 곳)으로 연다.
      case NotificationType.scheduleChangeRequested:
        if (isUser) {
          _showMyRequestsDialog(context, userProvider.currentUser?.uid);
        } else {
          // [PATCH-NOTIF-B1] IWS → ScheduleRequestManagementDialog(B)
          final schedBizId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: schedBizId,
            requiredPermission: Perm.manageWorkers.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            if (schedBizId != null && schedBizId.isNotEmpty) {
              showDialog(
                context: context,
                barrierDismissible: false,
                builder: (_) => ScheduleRequestManagementDialog(
                  businessId: schedBizId,
                  onChanged: () {},
                ),
              );
            } else {
              // validator step2 가 noBusinessId 반환하므로 실질적으로 도달 불가.
              // 안전 처리: 경고 표시 후 종료.
              ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
            }
          }
        }
        break;

      case NotificationType.scheduleChangeApproved:
      case NotificationType.scheduleChangeRejected:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const MyScheduleScreen()),
        );
        break;

      // ═══════════════════════════════════════════════════════════
      // 근로계약서 서명 요청
      // ═══════════════════════════════════════════════════════════
      case NotificationType.contractSignRequested:
        await _openContractSignFromNotification(context, notification);
        break;

      // contractSigned: 근무자 서명 완료 → 관리자에게만 발송 — ADMIN_ONLY
      // USER 수신 시 에러 토스트 (UserContractsScreen 폴백 금지 — 관리자 전용 알림).
      case NotificationType.contractSigned:
        {
          if (isUser) {
            ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
          } else {
            final businessId = notification.data?['businessId']?.toString();
            final access = await _validateAdminNotificationAccess(
              context,
              businessId: businessId,
              requiredPermission: Perm.manageContract.flagOf,
            );
            if (!context.mounted) return;
            if (_handleAdminAccess(access)) {
              if (businessId != null && businessId.isNotEmpty) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => AdminContractManagementScreen(businessId: businessId),
                  ),
                );
              } else {
                // businessId 없음 — validator가 noBusinessId 반환하므로 실질적으로 도달 불가.
                // 안전 처리: 경고 표시 후 종료 (IWS 폴백 제거).
                ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
              }
            }
          }
        }
        break;

      // 계약서 무효화 알림 — 근무자의 계약서 목록 화면으로 이동 (H-34)
      case NotificationType.contractVoided:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const UserContractsScreen()),
        );
        break;

      // [12-06 FSM P7 N07] 근무 취소로 서명 전 계약서 무효(사업장 소유자 수신) — 계약 관리 무효 탭 · canManageContract.
      case NotificationType.contractVoidedAdmin:
        if (isUser) {
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        } else {
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageContract.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) _openVoidedContractsFromNotification(context, notification);
        }
        break;

      // [12-06 감사6 N-03] 연장 제안 수락·거절은 사업장 관리자(owner·adminIds)가 받는다 — 예전엔 근로자 '내 일정'으로 갔다.
      //   만료 알림과 같은 목적지(고정 근로자 관리 · 해당 지원서 포커스)·같은 권한.
      case NotificationType.renewalAccepted:
      case NotificationType.renewalDeclined:
      case NotificationType.contractExpiringReminder:
        {
          // 관리자 전용 알림 — SubAdmin 권한 재검증 후 이동
          final notifBusinessId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notifBusinessId,
            requiredPermission: Perm.manageContract.flagOf,
          );
          if (!context.mounted) return;
          if (!_handleAdminAccess(access)) break;
          // 알림 data의 businessId 우선 — 다중 사업장 관리자가 다른 사업장 선택 중일 때 정확한 대화상자 표시
          final businessId = (notifBusinessId != null && notifBusinessId.isNotEmpty)
              ? notifBusinessId
              : userProvider.effectiveBusinessId;
          if (businessId != null) {
            // [5B.3B] applicationId 전달 — notification 경유 시 해당 근로자 자동 포커스
            final notifApplicationId = notification.data?['applicationId']?.toString();
            // [J11 · D13] 대상 사업장 = 알림 businessId(없으면 effectiveBusinessId) — AdminScopedDialogs 로 연다(대상 우선 ·
            //   대상 목록 밖이면 그 사업장 하나로 좁힘 · 대상을 연 것만으로 focus 변경 0).
            AdminScopedDialogs.openFixedWorkers(
              context,
              targetBusinessId: businessId,
              onChanged: () {},
              applicationId: notifApplicationId?.isNotEmpty == true ? notifApplicationId : null,
            );
          } else {
            // 목적지 해소 불가 — validator 통과 후 notifBusinessId는 항상 non-null/non-empty이므로
            // 실질적으로 도달 불가. 안전 처리: 경고 표시 후 종료 (IWS 폴백 제거).
            ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
          }
        }
        break;

      case NotificationType.renewalProposal:
        // [RENEWAL-PROPOSAL-COMMITMENT] 정확히 그 제안으로 간다 —
        //   일반 계약 목록만 열면 어디에 답해야 할지 근로자가 찾아야 한다.
        //   제안의 현재 상태는 화면이 다시 읽는다(payload 는 과거다).
        // [12-06 FSM P7 N08] 푸시도 같은 판정으로 간다(예전엔 알림 목록).
        await _openWorkerNotificationDestination(context, notification, userProvider);
        break;

      // [WORKER-CONTRACT-EXPIRY-NOTICE] 계약 기간 정보 — 지금 상태를
      //   확인할 수 있는 곳으로 보낸다. 수락/거절 action 은 여기 없다.
      case NotificationType.workerContractExpiring:
      case NotificationType.workerContractEnded:
      case NotificationType.contractRenewed:
      case NotificationType.contractTerminating:
      // [Q35 · 12-05] 확정 근무 변경 철회 — 기존 근무가 유지되므로 내 일정(서버 action='mySchedule').
      case NotificationType.confirmedReassignmentCanceled:
        // [12-06 FSM P7 N10] 미래 근무가 남는 사건(종료 예정·연장·해지 예정·철회) = 내 일정 ·
        //   계약 기간이 실제로 끝난 사건(workerContractEnded) = 내 지원(그 관계). 판정은 푸시와 한 벌.
        await _openWorkerNotificationDestination(context, notification, userProvider);
        break;

      // ═══════════════════════════════════════════════════════════
      // 계약해지 / 퇴사 관련 알림
      // ═══════════════════════════════════════════════════════════
      case NotificationType.terminationRequested:
        if (isUser) {
          _showMyRequestsDialog(context, userProvider.currentUser?.uid);
        } else {
          // [F-11-3 수정] 권한 회수 후 탭 시 무효화 — resignRequested와 동일 패턴
          // [PATCH-NOTIF-B1] IWS → ResignRequestManagementDialog(B)
          final termBizId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: termBizId,
            requiredPermission: Perm.manageWorkers.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            if (termBizId != null && termBizId.isNotEmpty) {
              showDialog(
                context: context,
                barrierDismissible: false,
                builder: (_) => ResignRequestManagementDialog(
                  businessId: termBizId,
                  onChanged: () {},
                ),
              );
            } else {
              // validator step2 가 noBusinessId 반환하므로 실질적으로 도달 불가.
              // 안전 처리: 경고 표시 후 종료.
              ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
            }
          }
        }
        break;

      // [PATCH-NOTIF-B2] 계약해지/퇴사 완료 결과 — 최종 상태, 추가 관리자 액션 없음
      // 완료된 결과를 보여주는 canonical screen 없음 → 피드백만 제공 후 종료 (no navigation)
      case NotificationType.terminationApproved:
      case NotificationType.resignApproved:
        if (isUser) {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
          );
        } else {
          final outcomeBizId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: outcomeBizId,
            requiredPermission: Perm.manageWorkers.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            ToastHelper.showSuccess(
              notification.type == NotificationType.terminationApproved
                  ? '계약해지가 완료되었습니다.'
                  : '퇴사 요청이 승인되었습니다.',
            );
          }
        }
        break;

      // [PATCH-NOTIF-B2] 계약해지 거절 결과 — 거절 사유는 알림 카드 body에 포함됨 (no navigation)
      case NotificationType.terminationRejected:
        if (isUser) {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
          );
        } else {
          final rejBizId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: rejBizId,
            requiredPermission: Perm.manageWorkers.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            ToastHelper.showWarning('계약해지 요청이 거절되었습니다.');
          }
        }
        break;

      // [PATCH-NOTIF-B2] resignRejected — DEAD_ADMIN_HANDLER: callableRejectResignation은 workerUid에게만 발송
      // 관리자는 정상 경로에서 이 알림을 수신하지 않음 — 혹시 수신 시 안전 처리
      case NotificationType.resignRejected:
        if (isUser) {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
          );
        } else {
          // DEAD_ADMIN_HANDLER: validator 불필요 — business context 없음, 안전 피드백 후 종료
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        }
        break;

      // resignRequested: 근로자→관리자 퇴직 요청, resignReminder: D+1/D+2 미처리 경고
      // 두 타입 모두 항상 관리자 수신 — USER 수신 시 에러 토스트 (navigation 없음)
      // [PATCH-NOTIF-B1] IWS → ResignRequestManagementDialog(B)
      case NotificationType.resignRequested:
      case NotificationType.resignReminder:
        {
          final resignBizId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: resignBizId,
            requiredPermission: Perm.manageWorkers.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            if (resignBizId != null && resignBizId.isNotEmpty) {
              showDialog(
                context: context,
                barrierDismissible: false,
                builder: (_) => ResignRequestManagementDialog(
                  businessId: resignBizId,
                  onChanged: () {},
                ),
              );
            } else {
              // validator step2 가 noBusinessId 반환하므로 실질적으로 도달 불가.
              // 안전 처리: 경고 표시 후 종료.
              ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
            }
          }
        }
        break;

      // contractRequested: 근무자→관리자 계약서 작성 요청 — 항상 관리자 수신
      // USER 수신 시 에러 토스트 (navigation 없음)
      // [PATCH-NOTIF-A1-CONTRACT] IWS → AdminContractManagementScreen(Tab 1 = 미발송)
      // [GAPFIX-NOTIF-CONTRACTREQUESTED-NULL-BIZ-01] businessId null/empty 명시 차단
      case NotificationType.contractRequested:
        {
          final contractReqBusinessId = notification.data?['businessId']?.toString();
          if (contractReqBusinessId == null || contractReqBusinessId.isEmpty) {
            ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
            return;
          }
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: contractReqBusinessId,
            requiredPermission: Perm.manageContract.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => AdminContractManagementScreen(
                businessId: contractReqBusinessId,
                initialTab: 1,
              )),
            );
          }
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // 신분증 열람 관련 알림
      // ═══════════════════════════════════════════════════════════
      case NotificationType.idCardAccessRequested:
        // 이 알림은 근무자에게 전송됨 — 관리자가 신분증 열람 요청 시 근무자에게 발송
        if (isUser) {
          _showMyRequestsDialog(context, userProvider.currentUser?.uid);
        } else {
          // [PATCH-NOTIF-C2] DEAD_ADMIN_HANDLER — 현재 producer가 근무자(targetUserId)에게만 발송함
          // legacy/stale notification 안전 처리: validator 불필요, business context 없음
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        }
        break;

      case NotificationType.idCardAccessApproved:
      case NotificationType.idCardAccessRejected:
      case NotificationType.idCardAccessExpiringSoon:
      case NotificationType.idCardConsentGranted: // [ID-CONSENT] 사전동의 Grant 활성화 → 내 지원 목록
        if (isUser) {
          _showMyRequestsDialog(context, userProvider.currentUser?.uid);
        } else {
          // [F-11-3 수정] 관리자 수신 시 권한 재검증 — canManageWorkers
          final businessId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: businessId,
            requiredPermission: Perm.manageWorkers.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            final workerId = notification.data?['workerId']?.toString();
            if (workerId != null && workerId.isNotEmpty) {
              await _openWorkerDetailFromNotification(context, workerId, businessId);
            } else {
              // [PATCH-NOTIF-C1] workerId 없음 — worker 특정 불가, IWS fallback 제거
              ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
            }
          }
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // 근무 관련 알림
      // ═══════════════════════════════════════════════════════════
      case NotificationType.workReminder:
      case NotificationType.workCanceled:
        // [12-06 FSM P7 N10] 근무 예정 = 내 일정 · 근무 취소 = 내 지원(취소 건이 보이는 곳 · 그 지원서 포커스).
        await _openWorkerNotificationDestination(context, notification, userProvider);
        break;

      // ═══════════════════════════════════════════════════════════
      // 출퇴근 재확인 관련 알림 (근무 당일 H-2/H-1 스케줄러)
      // ═══════════════════════════════════════════════════════════
      // reconfirmRequest: 근로자에게 오늘 근무 확인 요청
      // [E-1 수정] FCMService와 동일하게 AttendanceCheckScreen으로 이동.
      // 이전: MyScheduleScreen (FCM과 불일치). 수정 후: AttendanceCheckScreen (일관성 확보).
      // 스테일 방어: reconfirmRespondedAt != null → "이미 처리된 요청" 안내 후 MyScheduleScreen 이동
      case NotificationType.reconfirmRequest:
        await _openReconfirmFromNotification(context, notification);
        break;

      // reconfirmAdminWarning: 출근 미확인 경고 → 관리자에게만 발송 — ADMIN_ONLY
      // reconfirmDeclined: 재확인 거절(근무 취소) → 관리자에게만 발송 — ADMIN_ONLY
      // USER 수신 시 에러 토스트 (MyScheduleScreen 폴백 금지)
      // [CALLER2-PATCH] IWS(canManageWorkers) → WorkApplicantsDialog(canManageTo).
      // 두 이벤트 모두 단기(type="short") TO 슬롯 인력 공백 이벤트 — canManageTo 도메인.
      // payload: {screen:"fixedWorker"(레거시 힌트), applicationId, businessId}.
      // applicationId → Application 역추적 → toId/wdId 복원은 _openWorkApplicantsFromNotification 담당.
      case NotificationType.reconfirmAdminWarning:
      case NotificationType.reconfirmDeclined:
        if (isUser) {
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        } else {
          await _openWorkApplicantsFromNotification(context, notification);
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // 멤버 초대 관련 알림
      // ═══════════════════════════════════════════════════════════
      case NotificationType.memberInvitationReceived:
        await _handleMemberInvitation(context, notification);
        break;

      // [CALLER3-PATCH] IWS → MemberManagementScreen(OWNER-ONLY).
      // 두 이벤트 모두 초대한 BUSINESS_ADMIN(OWNER)에게 발송 — member management 도메인.
      // payload: {action:"memberManagement", businessId}.
      // requiredPermission: (p) => false → SubAdmin은 멤버십 존재 여부와 무관하게 차단.
      // MemberManagementScreen 자체 가드(isBusinessAdmin)와 이중 방어.
      case NotificationType.memberInvitationAccepted:
      case NotificationType.memberInvitationRejected:
        {
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: (p) => false,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const MemberManagementScreen(),
              ),
            );
          }
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // 급여 관련 알림 — 모두 MyScheduleScreen으로 통일
      // · wageConfirmed / wageCancelConfirmed / retroactiveDeductionAlert / wageTransferred
      //   → 근무 일정·확정 금액·송금 내역 확인 목적
      // ═══════════════════════════════════════════════════════════
      // [12-06 FSM P7 N08] 중간정산 이체 완료(wageTransferred + screen interimSettlement)는 푸시와 같은 수입 현황.
      case NotificationType.wageTransferred:
        await _openWorkerNotificationDestination(context, notification, userProvider);
        break;
      case NotificationType.wageConfirmed:
      case NotificationType.wageCancelConfirmed:
      case NotificationType.retroactiveDeductionAlert:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const MyScheduleScreen()),
        );
        break;

      case NotificationType.reviewReceived:
        if (isUser) {
          // "리뷰 받았습니다" → 내 근무 평가 화면에서 직접 확인
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const MyReviewsScreen()),
          );
        } else {
          // AdminReviewListScreen은 별도 businessId 파라미터 없이 목록 조회 — businessIdRequired: false
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageWorkers.flagOf,
            businessIdRequired: false,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AdminReviewListScreen()),
            );
          }
        }
        break;

      // 리뷰 작성 요청 — requestKey로 review_requests 조회 후 다이얼로그 직접 표시
      // [SECURITY-ADMIN-REVIEW-NOTIFICATION-GATE 2026-09-05]
      // 관리자 경로에서 canManageWorkers 게이트 추가 — reviewReceived와 동일 패턴.
      // 순수 USER는 isUser==true이므로 _openReviewDialogFromNotification 내 isUser 분기가 처리.
      // SUB_ADMIN은 isUser==false(local compound var)이므로 이 gate가 먼저 실행됨.
      case NotificationType.reviewRequest:
        if (!isUser) {
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
            requiredPermission: Perm.manageWorkers.flagOf,
            businessIdRequired: false,
          );
          if (!context.mounted) return;
          if (!_handleAdminAccess(access)) break;
        }
        await _openReviewDialogFromNotification(context, notification, isUser);
        break;
      // ═══════════════════════════════════════════════════════════
      // 중간정산 관련 알림
      // · interimSettlementRequested → 관리자에게 발송
      // · interimSettlementApproved / Rejected → 근로자에게 발송
      // ═══════════════════════════════════════════════════════════
      // interimSettlementRequested: 근로자→관리자 발송 — ADMIN_ONLY
      // USER 수신 시 에러 토스트 (MyRequestsDialog 폴백 금지)
      // [FCM-ROUTE-01] destination 교체: IntegratedWorkforceScreen → PayrollPaymentDashboardScreen(tab 3)
      case NotificationType.interimSettlementRequested:
        if (isUser) {
          ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        } else {
          final targetBusinessId = notification.data?['businessId']?.toString();
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: targetBusinessId,
            requiredPermission: Perm.manageWage.flagOf,
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            // 중간정산 관리 canonical destination: 급여 지급 현황 대시보드 tab 3
            // year/month: settlement tab query는 businessId 기준(month-free), AppClock.now() fallback 안전.
            final now = AppClock.now();
            final route = MaterialPageRoute<void>(
              builder: (_) => PayrollPaymentDashboardScreen(
                businessId: targetBusinessId ?? '',
                year: now.year,
                month: now.month,
                initialTab: 3,
                showPendingSettlementOnly: true,
              ),
            );
            // Settlement tab canonical routing (Back: Dashboard → PayrollOverview)
            if (!AdminTabSwitcher.instance.switchToTabAndPush(AdminTabSwitcher.payrollTab, route)) {
              // Shell 미등록 fallback (NotificationScreen은 통상 Shell 내부라 비상용)
              Navigator.push(context, route);
            }
          }
        }
        break;

      // [U2 · 판정302 §3 · 12-05] 중간정산 결과는 그 정산의 현재 상태가 보이는 곳으로 — 예전엔 셋 다
      //   내 일정(정산 정보 없음)이었다. 목적지는 FCM 경로(openInterimSettlementResult)와 한 벌.
      case NotificationType.interimSettlementApproved:
      case NotificationType.interimSettlementRejected:
      case NotificationType.interimSettlementCompleted:
        await openInterimSettlementResult(
          context,
          type: notification.type.name,
          uid: userProvider.currentUser?.uid,
          push: (builder, _) => Navigator.push(context, MaterialPageRoute(builder: builder)),
        );
        break;

      // 공고 만료 임박/만료됨 — 관리자(creatorUID)에게만 발송
      // USER가 혹시 수신한 경우 관리자 전용 화면 진입 차단
      // [DECOMMISSION] 연장하기 제거 — 다시 모집하기 → JobsRootScreen
      case NotificationType.toPostingExpiringTomorrow:
      case NotificationType.toPostingExpired:
        if (isUser) {
          ToastHelper.showWarning('관리자 전용 알림입니다.');
        } else {
          // [POSTING-V2-03A.1] 공고를 여는 것은 READ action이다.
          //   02G canonical: READ = membership, MUTATION = 대상 사업장 canManageTo.
          //   여기서 canManageTo를 요구하면 membership만 있는 사업장의 만료 알림이
          //   막히는데, FCM 경로는 Jobs의 정상 READ scope로 같은 공고를 보여준다 —
          //   entry point에 따라 결과가 갈렸다. requiredPermission을 주지 않으면
          //   SubAdmin은 멤버십만 검증되고 BUSINESS_ADMIN/SUPER_ADMIN은 그대로 통과한다.
          //   공고를 연 뒤의 mutation은 카드의 canForBusiness(canManageTo)가 계속 막는다.
          final access = await _validateAdminNotificationAccess(
            context,
            businessId: notification.data?['businessId']?.toString(),
          );
          if (!context.mounted) return;
          if (_handleAdminAccess(access)) {
            // [POSTING-V2-03A.1] 특정 공고의 lifecycle 이벤트다 — payload의 toId로
            //   해당 공고까지 연다. container는 role별 canonical을 따른다.
            final expiredToId = notification.data?['toId']?.toString();
            final isSuper = AdminPermissions.fromUserProvider(context.read<UserProvider>()).role ==
                AdminRole.superAdmin;
            // SUPER_ADMIN은 BusinessAdminShell에 진입하지 않으므로 standalone이
            // canonical이다. 나머지는 Shell Jobs 탭으로 통일한다 —
            // standalone은 하단 탭·back을 잃고 두 번째 controller를 만든다.
            final switched = !isSuper &&
                (expiredToId != null && expiredToId.isNotEmpty
                    ? AdminTabSwitcher.instance
                        .switchToJobsWithTarget(expiredToId)
                    : AdminTabSwitcher.instance
                        .switchToTab(AdminTabSwitcher.jobsTab));
            if (switched) {
              // Shell 탭을 바꿔도 이 화면이 root navigator 위에 남아 있으면
              // 사용자는 아무 변화를 보지 못한다. 알림함을 닫아야 Jobs가 드러난다.
              Navigator.of(context).pop();
            } else {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      JobsRootScreen(initialTargetToId: expiredToId),
                ),
              );
            }
          }
        }
        break;

      // ═══════════════════════════════════════════════════════════
      // 일자리 발견 알림 — [Phase 8.1C] toMatch
      // FCMService와 동일: toId 있으면 공고 상세 직접 진입, 없으면 전체 공고 목록 폴백
      // ═══════════════════════════════════════════════════════════
      case NotificationType.toMatch:
        {
          final toMatchToId = notification.data?['toId']?.toString();
          if (toMatchToId != null && toMatchToId.isNotEmpty) {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => JobPostingScreen(toId: toMatchToId)),
            );
          } else {
            // toId 없는 비정상 payload — CF는 항상 toId를 포함하므로 FCM 전달 오류
            // USER 모드: UserTabScope가 있으면 일자리 탭(1)으로 전환
            // ADMIN 모드: UserTabScope null → silent no-op
            UserTabScope.of(context)?.switchToTab(1);
          }
        }
        break;

      case NotificationType.noShowLedgerPending:
        // [NS-PENDING-DEST] 노쇼 원장 보류 경보 — (보류 키, 발생 번호) 한 건의 처리 화면.
        //   슈퍼관리자만 연다. 화면이 서버에서 현재 상태를 다시 읽고 역할도 다시 확인한다.
        if (AdminPermissions.fromUserProvider(context.read<UserProvider>()).role != AdminRole.superAdmin) {
          ToastHelper.showWarning('슈퍼관리자만 확인할 수 있는 알림입니다.');
          break;
        }
        // [.66] 푸시(onNotificationCreated)는 data 값을 모두 문자열로 싣는다 — occurrence '0' 을
        //   `as num?` 로 읽으면 TypeError 로 처리 화면이 열리지 않았다. 숫자·문자열 둘 다 읽는다.
        final occRaw = notification.data?['occurrence'];
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => NoShowPendingReviewScreen(
              pendingId: notification.data?['pendingId']?.toString(),
              occurrence: occRaw is num ? occRaw.toInt() : int.tryParse('${occRaw ?? ''}'),
              targetUid: notification.data?['uid']?.toString(),
            ),
          ),
        );
        break;

      case NotificationType.systemNotice:
      case NotificationType.signupAttemptExistingAccount: // 보안 안내 — 열 화면 없음 · 전문 표시
      case NotificationType.other:
        // 시스템 공지·기타: 열 화면이 없다. [.66] 예전에는 아무 반응이 없었고, 카드는 본문을 2줄로
        //   자르므로 긴 내용은 어디서도 끝까지 읽을 수 없었다 — 전문을 띄운다.
        //   other 는 앱이 모르는 종류(새 서버 유형 등)도 포함한다 — 열 화면이 없다는 것을 함께 말한다.
        //   푸시로 들어온 합성 알림은 제목·본문이 비어 있다 — 빈 창 대신 지금 보이는 목록을 그대로 둔다.
        if (notification.title.isEmpty && notification.body.isEmpty) break;
        await DialogHelper.showAlert(
          context,
          title: notification.title,
          message: notification.type == NotificationType.other
              ? '${notification.body}\n\n이 앱에서 따로 열 수 있는 화면이 없는 알림입니다.'
              : notification.body,
          icon: Icons.notifications_outlined,
        );
        break;
    }
    } finally {
      // 예외·정상 완료 모두 플래그 해제 — mounted 여부와 무관하게 해제해야
      // 동일 인스턴스가 재마운트됐을 때 첫 탭이 영구 차단되는 문제를 막는다.
      _isHandlingTap = false;
    }
  }
}
