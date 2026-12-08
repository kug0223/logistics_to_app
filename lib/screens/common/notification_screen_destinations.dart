part of 'notification_screen.dart';

// [R2-T2] notification_screen.dart 에서 옮긴 알림 목적지 열기 · 관리자 접근 재검증(동작 동일 · 파일 1,500줄 상한).

/// [DECIDE1 PM-2] 알림 탭 권한 판정이 모름·오류일 때 사용자 문서(사업장 목록)를 새로 읽는 최대 횟수 — 첫 읽기 1 + 재시도 1.
const int adminScopeRefreshAttempts = 2;

/// 알림 탭의 관리자 권한 판정. 허용/거부가 바로 나오면 그대로 쓴다.
///
/// [DECIDE1 감사 §4.1 PM-2] 모름·오류면 메모리의 사업장 목록(managedBusinessIds · 배정)이 낡았을 수 있다 —
///   기존 [UserProvider.refreshAdminScopeState]로 사용자 문서를 **한 번** 새로 읽고 같은 공용 판정으로 다시 본다.
///   서브관리자는 대상 사업장 구독을 붙이고(죽은 구독은 기존 재시도 API로 다시 붙임) 응답을 잠시 기다린다(최대 약 3초).
///   그래도 모름·오류면(읽기 실패를 포함) **1회만** 더 읽고 재판정한다 — 무한 재시도 · unknown 임시 허용 · 새 권한 체계 없음.
///   기다리는 동안 계정이 바뀌면(uid 변경) 이전 판단을 쓰지 않고 모름으로 끝낸다.
Future<PermissionCheck> awaitAdminCheckWithScopeRefresh(
  UserProvider up, PermissionCheck Function(AdminPermissions ap) q, String? businessId) async {
  var c = q(AdminPermissions.fromUserProvider(up));
  if (c == PermissionCheck.allowed || c == PermissionCheck.denied) return c;
  final uid = up.currentUser?.uid;
  final isSubAdmin = AdminPermissions.fromUserProvider(up).isSubAdmin;
  final watchId = isSubAdmin && businessId != null && businessId.isNotEmpty ? businessId : null;
  final release = watchId == null ? null : up.watchBusinessPermissions(watchId);
  try {
    for (var attempt = 0; attempt < adminScopeRefreshAttempts; attempt++) {
      if (watchId != null) up.retryBusinessPermissionWatch(watchId);
      await up.refreshAdminScopeState();
      if (up.currentUser?.uid != uid) return PermissionCheck.unknown;
      c = q(AdminPermissions.fromUserProvider(up));
      if (isSubAdmin) {
        for (var i = 0; i < 10 && c == PermissionCheck.unknown; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (up.currentUser?.uid != uid) return PermissionCheck.unknown;
          c = q(AdminPermissions.fromUserProvider(up));
        }
      }
      if (c == PermissionCheck.allowed || c == PermissionCheck.denied) break;
    }
  } finally {
    release?.call();
  }
  return c;
}

extension _NotificationDestinations on _NotificationScreenState {
  /// 알림에서 계약서 서명 화면 열기 (근무자용)
  Future<void> _openContractSignFromNotification(
    BuildContext context,
    NotificationModel notification,
  ) async {
    final contractId = notification.data?['contractId']?.toString();
    final applicationId = notification.data?['applicationId']?.toString();

    // contractId / applicationId 둘 다 없으면 내 지원 목록으로 이동
    if ((contractId == null || contractId.isEmpty) &&
        (applicationId == null || applicationId.isEmpty)) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
      );
      return;
    }

    // async gap 이전에 context 의존 값 추출
    final currentUser = context.read<UserProvider>().currentUser;
    final nav = Navigator.of(context, rootNavigator: true); // 언마운트 후에도, showDialog와 동일한 루트 내비게이터로 팝

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(canPop: false, child: LoadingWidget()),
    );

    try {
      EmploymentContractModel? contract;

      // contractId 우선 — get 단건 조회, list 복합 쿼리 권한 문제 없음
      if (contractId != null && contractId.isNotEmpty) {
        contract = await ContractService().getById(contractId);
        // 본인 계약서인지 검증 (타인 contractId 주입 방어)
        if (contract != null && contract.workerId != currentUser?.uid) {
          if (nav.canPop()) nav.pop();
          if (context.mounted) ToastHelper.showError('본인의 계약서가 아닙니다');
          return;
        }
      }

      // fallback: contractId 없으면 계약서 조회 불가 (USER list 권한 없음)
      // contractId는 계약서 서명 요청 알림 생성 시 항상 포함되어야 함
      if (contract == null && applicationId != null && applicationId.isNotEmpty) {
        // contractId로 조회 실패 = 계약서 삭제됐거나 권한 없음 → 안내 + 내 지원 목록으로 이동
        if (nav.canPop()) nav.pop();
        if (context.mounted) {
          ToastHelper.showError('계약서를 찾을 수 없습니다. 삭제됐거나 권한이 없습니다.');
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
          );
        }
        return;
      }

      if (nav.canPop()) nav.pop();
      if (!context.mounted) return;

      if (contract == null) {
        ToastHelper.showError('계약서를 찾을 수 없습니다');
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const MyApplicationsScreen()),
        );
        return;
      }

      // [D-1 수정] 계약서 현재 상태 재확인 — 알림 발송 후 상태가 변경된 경우 방어
      // 알림이 발송된 뒤 관리자가 계약서를 취소/수정했거나 근무자가 이미 서명한 경우를 처리
      if (contract.status == ContractStatus.voided) {
        ToastHelper.showWarning('취소된 계약서입니다. 계약서 목록에서 확인하세요.');
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const UserContractsScreen()),
        );
        return;
      }
      if (!contract.needsWorkerSignature) {
        // pendingEmployer(관리자 서명 대기) 또는 completed(이미 양쪽 서명 완료) 상태
        ToastHelper.showInfo('이미 서명이 완료된 계약서입니다. 계약서 목록에서 확인하세요.');
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const UserContractsScreen()),
        );
        return;
      }

      // [B-5] 서명 완료 후 알림 읽음 처리 — pop 반환값으로 서명 완료 여부 확인
      final nonNullContract = contract; // null 체크 통과 후 — 람다 내 타입 승격 불가 우회
      final notifProvider = context.read<NotificationProvider>(); // async gap 전 참조 고정
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ContractSignScreen(contract: nonNullContract, role: 'worker'),
        ),
      ).then((result) {
        if (mounted && result != null) {
          notifProvider.markAsRead(notification.id);
        }
      });
    } catch (e) {
      if (nav.canPop()) nav.pop();
      if (context.mounted) ToastHelper.showError('계약서를 불러오는데 실패했습니다');
    }
  }

  /// [E-1 수정] 재확인 요청 알림 탭 — AttendanceCheckScreen으로 이동
  ///
  /// 스테일 방어: applicationId로 현재 지원 상태를 재조회해
  /// `reconfirmRespondedAt`이 이미 설정된 경우 "이미 처리된 요청" 안내 후 MyScheduleScreen으로 이동.
  ///
  /// FCMService의 `reconfirmRequest` 케이스도 AttendanceCheckScreen으로 이동하므로,
  /// 이 메서드와 동일한 목적지를 사용해 FCM 탭 / 알림함 탭 일관성을 보장한다.
  Future<void> _openReconfirmFromNotification(
    BuildContext context,
    NotificationModel notification,
  ) async {
    // [12-06 FSM P7 N08] '이미 응답함' 확인 · 목적지는 푸시와 한 벌(openReconfirmDestination).
    await openReconfirmDestination(
      applicationId: notification.data?['applicationId']?.toString(),
      push: (builder, _) async {
        if (context.mounted) Navigator.push(context, MaterialPageRoute(builder: builder));
      },
    );
  }

  /// [12-06 FSM P7 N08·N10] 근로자 수신 알림 목적지 — 푸시와 같은 판정(workerNotificationDestinationOf).
  Future<void> _openWorkerNotificationDestination(
    BuildContext context,
    NotificationModel notification,
    UserProvider userProvider,
  ) async {
    final type = notification.type.name;
    final dest = workerNotificationDestinationOf(type, notification.data) ??
        WorkerNotificationDestination.mySchedule;
    await openWorkerNotificationDestination(
      context,
      destination: dest,
      type: type,
      data: notification.data,
      uid: userProvider.currentUser?.uid,
      push: (builder, _) async {
        if (context.mounted) Navigator.push(context, MaterialPageRoute(builder: builder));
      },
    );
  }

  /// [12-06 FSM P7 N07] 미서명 계약 무효(관리자 수신) — 계약 관리 무효 탭 · canManageContract 재검증.
  //   권한(canManageContract) 판정은 호출하는 case 가 한다 — 권한 라우트는 case 블록 안에 둔다(알림 권한 계약 시험).
  void _openVoidedContractsFromNotification(
    BuildContext context,
    NotificationModel notification,
  ) {
    final bizId = notification.data?['businessId']?.toString();
    if (bizId == null || bizId.isEmpty) {
      ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => AdminContractManagementScreen(businessId: bizId, initialTab: 4)),
    );
  }

  /// 리뷰 작성 요청 알림 탭 — requestKey로 review_requests 조회 후 다이얼로그 직접 표시
  Future<void> _openReviewDialogFromNotification(
    BuildContext context,
    NotificationModel notification,
    bool isUser,
  ) async {
    final requestKey = notification.data?['requestKey']?.toString();

    // requestKey 없으면 목록 화면으로 폴백
    if (requestKey == null || requestKey.isEmpty) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => isUser ? const MyScheduleScreen() : const AdminReviewListScreen(),
        ),
      );
      return;
    }

    final navReview = Navigator.of(context, rootNavigator: true); // 언마운트 후에도, showDialog와 동일한 루트 내비게이터로 팝

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(canPop: false, child: LoadingWidget()),
    );

    try {
      final reviewService = MonthlyReviewService();
      // [J14] 요청을 못 읽은 것은 '요청 없음'이 아니다 — 다른 화면으로 보내지 않고 다시 시도하게 한다.
      final reqResult = await reviewService.loadReviewRequest(requestKey);
      if (reqResult is ApiFailure<ReviewRequestModel?>) {
        if (navReview.canPop()) navReview.pop();
        if (context.mounted) {
          ToastHelper.showError('리뷰 요청을 확인하지 못했어요. 잠시 뒤 다시 눌러 주세요.');
        }
        return;
      }
      final ReviewRequestModel? req = reqResult.valueOrNull;

      if (req == null) {
        if (navReview.canPop()) navReview.pop();
        if (context.mounted) {
          ToastHelper.showError('리뷰 요청 정보를 찾을 수 없습니다');
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => isUser ? const MyScheduleScreen() : const AdminReviewListScreen(),
            ),
          );
        }
        return;
      }

      if (!context.mounted) {
        if (navReview.canPop()) navReview.pop();
        return;
      }

      // [G-13 UX guard] 이미 작성한 리뷰 알림을 재탭했을 때 빈 폼이 열리지 않도록 클라이언트 차단.
      // 서버는 결정론적 reviewKey + Firestore 트랜잭션으로 중복 생성을 원천 차단함.
      // 여기서의 차단은 UX 개선 레이어이며 서버 검증을 대체하지 않는다.
      final bool alreadySubmitted = isUser
          ? req.workerStatus == ReviewPartyStatus.submitted
          : req.adminStatus == ReviewPartyStatus.submitted;
      if (alreadySubmitted) {
        if (navReview.canPop()) navReview.pop();
        if (context.mounted) ToastHelper.showInfo('이미 작성한 리뷰입니다.');
        return;
      }

      // [R7-RER.2 §5] 알림은 자격을 보장하지 않는다.
      //   알림이 발송된 뒤 관리자가 급여 마감을 취소하면 그 달의 근거가
      //   사라진다. 오래된 알림으로 들어온 경우 빈 폼을 열지 않고
      //   복구 경로를 말한다. 서버(Rules·onReviewCreated)가 canonical 경계다.
      if (req.isEligibilitySuspended) {
        if (navReview.canPop()) navReview.pop();
        if (context.mounted) {
          ToastHelper.showInfo(
              MonthlyReviewService.eligibilitySuspendedMessage);
        }
        return;
      }

      final currentUser = context.read<UserProvider>().currentUser;
      if (currentUser == null) {
        if (navReview.canPop()) navReview.pop();
        if (context.mounted) ToastHelper.showError('사용자 정보를 찾을 수 없습니다');
        return;
      }
      if (!context.mounted) {
        if (navReview.canPop()) navReview.pop();
        return;
      }

      final yearMonthStr =
          '${req.reviewYear}-${req.reviewMonth.toString().padLeft(2, '0')}';

      // attendance 기반 실제 근무일 수 조회 (로딩 유지)
      int workDaysInMonth = 0;
      int onTimeDays = 0;
      int lateDays = 0;
      String? workerGender;
      int? workerAge;

      try {
        if (!isUser) {
          // 관리자: worker 프로필 + attendance CF 경유 병렬 조회
          // [.62] 프로필을 `users/{workerId}` 직접 get 으로 읽었다. 규칙은 users get 을
          //   본인·SA 에게만 연다 → 관리자는 **항상** permission-denied 였고, 알림의
          //   '리뷰 작성'이 창을 열지 못했다. 리뷰 목록 화면과 같은 callable 을 쓴다.
          const opts = ApiCallOptions(timeout: Duration(seconds: 30));
          final results = await Future.wait([
            AlfitApi.instance.profile.getUsersBatch({
              'uids': [req.workerId],
              'businessId': req.businessId,
            }, opts),
            AlfitApi.instance.attendance.getAdminAttendances({
              'businessId': req.businessId,
              'yearMonth': yearMonthStr,
              'userId': req.workerId,
            }, opts),
          ]);
          final usersResult = results[0];
          // 플러그인은 최상위만 Map<String, dynamic> 으로 바꾼다 — 안쪽은 cast 로 감싼다.
          final users =
              (usersResult['users'] as Map?)?.cast<String, dynamic>() ?? {};
          final workerData =
              (users[req.workerId] as Map?)?.cast<String, dynamic>();
          if (workerData != null) {
            workerGender = workerData['gender'] as String?;
            final birthDateRaw = workerData['birthDate'];
            if (birthDateRaw is Map) {
              final s = (birthDateRaw['_seconds'] as num? ?? 0).toInt();
              // [R6 J27 D12] 나이의 '올해'·출생 연도 = KST 달력(기기 시간대 무관).
              workerAge = Kst.dayOf(AppClock.now()).year -
                  Kst.dayOf(DateTime.fromMillisecondsSinceEpoch(s * 1000, isUtc: true)).year;
            }
          }
          final cfResult = results[1];
          final cfItems = (cfResult['items'] as List<dynamic>? ?? []);
          // 리뷰 목록과 같은 canonical 실근무 판정 — 노쇼·결근은 wageStatus 가
          //   confirmed(0원 마감)여도 근무일이 아니다.
          //   [REVIEW-ABSENCE-METRIC] 정시·지각도 같은 행에서 센다(목록과 같은 함수).
          final summary =
              AttendanceModel.reviewAttendanceSummary(cfItems.whereType<Map>());
          workDaysInMonth = summary.workDays;
          onTimeDays = summary.onTime;
          lateDays = summary.late;
        } else {
          // 근무자: CF 프록시로 조회 (직접 list 불허 — Firestore 규칙)
          final attendances = await FirestoreService().getMyMonthlyAttendances(
            userId: currentUser.uid,
            year: req.reviewYear,
            month: req.reviewMonth,
          );
          workDaysInMonth = attendances
              .where((a) =>
                  a.businessId == req.businessId &&
                  (a.isWageConfirmed || a.isWageTransferred))
              .length;
        }
      } catch (e) {
        debugPrint('❌ 리뷰 요청 정보 로드 실패: $e');
        if (context.mounted) {
          if (navReview.canPop()) navReview.pop();
          ToastHelper.showError('리뷰 정보를 불러오는데 실패했습니다');
        }
        return; // 불완전한 데이터로 리뷰 다이얼로그 열지 않음
      }

      if (navReview.canPop()) navReview.pop(); // 로딩 닫기 — 모든 데이터 준비 후
      if (!context.mounted) return;

      if (!isUser) {
        // 관리자 → 근무자 리뷰 다이얼로그
        await showMonthlyReviewDialog(
          context,
          reviewerId: currentUser.uid,
          reviewerName: currentUser.name,
          businessId: req.businessId,
          businessName: req.businessName,
          targetUserId: req.workerId,
          targetUserName: req.workerName,
          targetUserGender: workerGender,
          targetUserAge: workerAge,
          reviewYear: req.reviewYear,
          reviewMonth: req.reviewMonth,
          workDaysInMonth: workDaysInMonth,
          normalAttendanceDays: onTimeDays,
          lateDays: lateDays,
          requestId: req.id,
        );
      } else {
        // 근무자 → 사업장 리뷰 다이얼로그
        await showBusinessReviewDialog(
          context,
          reviewerId: currentUser.uid,
          businessId: req.businessId,
          businessName: req.businessName,
          reviewYear: req.reviewYear,
          reviewMonth: req.reviewMonth,
          workDaysInMonth: workDaysInMonth,
          requestId: req.id,
        );
      }
    } catch (e) {
      if (navReview.canPop()) navReview.pop();
      if (context.mounted) ToastHelper.showError('리뷰 정보를 불러오는데 실패했습니다');
    }
  }

  /// 내 요청 다이얼로그 표시
  void _showMyRequestsDialog(BuildContext context, String? uid) {
    if (uid == null) {
      ToastHelper.showError('사용자 정보를 찾을 수 없습니다');
      return;
    }

    MyRequestsDialog.show(context, applicantUid: uid);
  }

  /// 신분증 열람 승인/거절 알림 → 해당 근무자 상세 다이얼로그
  Future<void> _openWorkerDetailFromNotification(
    BuildContext context,
    String workerId,
    String? businessId,
  ) async {
    final nav = Navigator.of(context, rootNavigator: true);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(canPop: false, child: LoadingWidget()),
    );
    UserModel? user;
    Object? loadError;
    try {
      user = await AuthService().getUserData(workerId);
    } catch (e) {
      loadError = e;
    } finally {
      if (nav.mounted && nav.canPop()) nav.pop();
    }

    if (loadError != null) {
      if (context.mounted) ToastHelper.showError('근무자 정보를 불러오는 중 오류가 발생했습니다');
      return;
    }
    if (!context.mounted) return;
    if (user == null) {
      ToastHelper.showError('근무자 정보를 불러올 수 없습니다');
      return;
    }
    await WorkerDetailDialog.show(
      context: context,
      user: user,
      businessId: businessId,
    );
  }

  /// 하위 관리자 초대 수락/거절 처리
  Future<void> _handleMemberInvitation(
    BuildContext context,
    NotificationModel notification,
  ) async {
    final invitationId = notification.data?['invitationId']?.toString();
    if (invitationId == null || invitationId.isEmpty) {
      ToastHelper.showError('초대 정보를 찾을 수 없습니다');
      return;
    }

    final navInvite = Navigator.of(context, rootNavigator: true); // 언마운트 후에도, showDialog와 동일한 루트 내비게이터로 팝

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(canPop: false, child: LoadingWidget()),
    );

    try {
      final invitation = await MemberService().getInvitation(invitationId);

      if (navInvite.canPop()) navInvite.pop();
      if (!context.mounted) return;

      // [BUG-M-01 수정] 만료 초대도 여기서 차단 — acceptInvitation 서버 레이어도 막지만
      // 팝업을 보여준 뒤 오류 토스트로 끝나는 불필요한 UX를 방지
      final isExpired = invitation != null &&
          AppClock.now().isAfter(invitation.createdAt.add(const Duration(days: 3)));
      if (invitation == null || !invitation.isPending || isExpired) {
        ToastHelper.showError(
          isExpired ? '초대 유효기간(3일)이 만료되었습니다.' : '이미 처리된 초대입니다',
        );
        return;
      }

      final result = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StyledDialog(
          title: '${invitation.businessName} 초대',
          icon: Icons.person_add_outlined,
          headerColor: AppColors.brand,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${invitation.invitedByName}님이 하위 관리자로 초대했습니다.',
                style: ResponsiveHelper.bodyStyle(ctx),
              ),
              SizedBox(height: ResponsiveHelper.spacing(ctx, 12)),
              StyledDialogInfoCard.notice(
                '부여 권한\n${invitation.permissions.summaryText}',
              ),
            ],
          ),
          actions: [
            StyledDialogButton.cancel(
              text: '거절',
              onPressed: () => Navigator.pop(ctx, false),
            ),
            StyledDialogButton.primary(
              text: '수락',
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );

      if (result == null || !context.mounted) return;

      final navInvite2 = Navigator.of(context, rootNavigator: true); // 두 번째 다이얼로그용 사전 캡처

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(canPop: false, child: LoadingWidget()),
      );

      if (result) {
        // [12-06 감사9 A9-01] 결과 모름(시간 초과 등) = 서버가 수락했을 수 있다 — '오류'로 단정하지 않고 계정 정보를 다시 읽는다
        //   (수락됐다면 관리자 모드가 열린다). 다시 누르면 서버가 '이미 멤버'로 알려 준다. 거절·오프라인은 아래 공통 처리.
        try {
          await MemberService().acceptInvitation(invitation);
        } catch (e) {
          if (!actionOutcomeUnknown(e)) rethrow;
          if (navInvite2.canPop()) navInvite2.pop();
          if (!context.mounted) return;
          ToastHelper.showError('초대 수락 결과를 확인하지 못했어요 · 잠시 뒤 알림을 다시 눌러 상태를 확인해 주세요');
          unawaited(context.read<UserProvider>().refreshUserData());
          return;
        }
        if (navInvite2.canPop()) navInvite2.pop();
        if (!context.mounted) return;

        // onMemberInvitationAccepted CF 트리거가 subAdminBusinessIds를 기록하기 전에
        // refreshUserData()를 호출하면 isSubAdmin=false 상태로 읽힘.
        // UserProvider를 사전 캡처해 await 후에도 context 없이 접근 가능하게 함.
        final userProvider = context.read<UserProvider>();
        await userProvider.refreshUserData();

        // CF 트리거 완료까지 최대 6초(4회 × 1.5초) 폴링 — isSubAdmin이 true가 되면 즉시 종료
        if (!userProvider.isSubAdmin) {
          for (int i = 0; i < 4; i++) {
            await Future.delayed(const Duration(milliseconds: 1500));
            await userProvider.refreshUserData();
            if (userProvider.isSubAdmin) break;
          }
        }

        if (!context.mounted) return;
        if (userProvider.isSubAdmin) {
          // [PD-01] 초대 수락 완료 → 관리자 모드 전환 CTA 다이얼로그
          final switchNow = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => StyledDialog(
              title: '초대 수락 완료',
              icon: Icons.admin_panel_settings_outlined,
              headerColor: AppColors.brand,
              content: Text(
                '${invitation.businessName} 관리자로 초대를 수락했습니다.\n지금 관리자 모드로 전환하시겠습니까?',
                style: ResponsiveHelper.bodyStyle(ctx),
              ),
              actions: [
                StyledDialogButton.cancel(
                  text: '나중에',
                  onPressed: () => Navigator.pop(ctx, false),
                ),
                StyledDialogButton.primary(
                  text: '관리자 모드로 전환',
                  onPressed: () => Navigator.pop(ctx, true),
                ),
              ],
            ),
          );
          if (switchNow == true && context.mounted) {
            await userProvider.switchToAdminMode(invitation.businessId);
            // switchToAdminMode → notifyListeners() → AuthWrapper 반응형 라우팅 → BusinessAdminShell
          }
        } else {
          ToastHelper.showSuccess('초대를 수락했습니다. 잠시 후 앱을 재시작하면 관리자 모드를 사용할 수 있어요.');
        }
      } else {
        await MemberService().rejectInvitation(invitation);
        if (navInvite2.canPop()) navInvite2.pop();
        if (context.mounted) ToastHelper.showSuccess('초대를 거절했습니다');
      }
    } catch (e) {
      if (navInvite.canPop()) navInvite.pop();
      if (context.mounted) {
        // [D05] 만료·이미처리된 초대는 Exception 메시지를 그대로 표시 (acceptInvitation 참고)
        ToastHelper.showError(actionErrorMessage(e, fallback: '초대 처리 중 오류가 발생했습니다')); // [12-06] 공통 거르기
      }
    }
  }

  /// 알림에서 지원자 관리 다이얼로그 열기
  // workDate가 있는 알림 → DayApplicantsDialog (날짜 기준 지원자 관리)
  Future<void> _openDayApplicantsDialog(
    BuildContext context,
    DateTime date,
    String? preferredBusinessId,
  ) async {
    final up = context.read<UserProvider>();
    final uid = up.currentUser?.uid;
    if (uid == null) return;

    final nav = Navigator.of(context, rootNavigator: true);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(canPop: false, child: LoadingWidget()),
    );

    try {
      final fsService = FirestoreService();
      List<BusinessModel> businesses;
      if (up.isSubAdmin && up.effectiveBusinessId != null) {
        // [impl_55 · AUD-4 H4] OrThrow — 조회 실패는 아래 catch('데이터를 불러오는데 실패했습니다')로
        final biz = await fsService.getBusinessByIdOrThrow(up.effectiveBusinessId!);
        businesses = biz != null ? [biz] : [];
      } else {
        businesses = await fsService.getMyBusinessOrThrow(uid);
      }

      if (nav.canPop()) nav.pop();
      if (!context.mounted) return;

      if (businesses.isEmpty) {
        ToastHelper.showWarning('등록된 사업장이 없습니다');
        return;
      }

      // [ISG2-REFRESH] 결과를 버리고 있었다 — 알림에서 들어와 확정·초대를
      //   해도 공고 탭·Home 이 모르고 있었다.
      // [J11 · D13] 알림 대상 사업장(preferredBusinessId = notification.data.businessId)으로 연다 — 대상 우선 ·
      //   대상 없으면 focus → 단일 → 선택 시트(취소 = 열기 0). 대상을 연 것만으로 focus 는 바꾸지 않는다(A1).
      final changed = await AdminScopedDialogs.openDayApplicants(
        context,
        date: date,
        targetBusinessId: preferredBusinessId,
        businessIds: businesses.map((b) => b.id).toList(),
        businesses: businesses,
      );
      if (changed == true) {
        WorkforceController.notifyDataChanged(
          origin: AdminMutationOrigin.home,
        );
      }
    } catch (e) {
      if (nav.canPop()) nav.pop();
      debugPrint('❌ DayApplicantsDialog 로드 실패: $e');
      if (!context.mounted) return;
      ToastHelper.showError('데이터를 불러오는데 실패했습니다');
    }
  }

  // ══════════════════════════════════════════════════════════════════
  // 관리자 알림 접근 검증 헬퍼
  // ══════════════════════════════════════════════════════════════════

  /// 관리자 알림 탭 시 접근 권한을 재검증한다.
  ///
  /// [DECIDE1 PM-2 · SCAN_date_range_permission_audit_1 §3] 예전에는 이 함수가 권한을 **두 번째로 구현**했다
  ///   (사장 목록 밖 무조건 허용 · 사업장 id 없으면 무조건 통과 · Firestore 멤버 권한 직접 조회). 이제 공용
  ///   [AdminPermissions] 판정 하나에 맡긴다 — 화면 버튼과 알림 진입이 같은 답을 낸다.
  ///
  ///   · 대상 있는 업무 = `check(perm, 실제 businessId)` · perm 없으면(읽기 진입) `checkMember` — 관계만 본다.
  ///   · [ownerOnly] = 소유자 전용 목적지(멤버 관리) — 슈퍼관리자·서브관리자 capability 로 넓히지 않는다.
  ///   · id 없는 목록 문맥([businessIdRequired] false) = `checkAny(perm)` — 예전의 missing-id 무조건 통과 대신 실제 권한.
  ///   · 거부(denied)와 모름(unknown)·오류(error)를 구별한다. 서브관리자 권한이 아직 없으면(하이드레이션 전)
  ///     그 사업장 권한 구독을 잠시 붙여 기다렸다가(기존 watchBusinessPermissions · 영구 구독 아님) 다시 판정한다.
  Future<_AdminAccessResult> _validateAdminNotificationAccess(
    BuildContext context, {
    required String? businessId,
    Perm? perm,
    bool ownerOnly = false,
    bool businessIdRequired = true,
  }) async {
    final up = context.read<UserProvider>();
    final hasId = businessId != null && businessId.isNotEmpty;

    switch (AdminPermissions.fromUserProvider(up).role) {
      case AdminRole.unknown:
        // [R6 J22] 사용자를 아직 불러오지 못했으면 허용하지 않는다 — 모름(다시 시도).
        return _AdminAccessResult.permissionUnknown;
      case AdminRole.none:
        return _AdminAccessResult.invalidContext;
      case AdminRole.owner:
      case AdminRole.superAdmin:
      case AdminRole.subAdmin:
        break;
    }

    if (ownerOnly) {
      // 초대 수락/거절 → 멤버 관리(목적지도 isOwner 만 연다).
      if (businessIdRequired && !hasId) return _AdminAccessResult.noBusinessId;
      return AdminPermissions.fromUserProvider(up).isOwner
          ? _AdminAccessResult.allowed
          : _AdminAccessResult.noPermission;
    }

    if (!hasId) {
      if (businessIdRequired) return _AdminAccessResult.noBusinessId;
      // 목록 문맥(사업장 파라미터 없이 여는 목록) — 어느 사업장에서든 그 일을 할 수 있는가.
      if (perm == null) return _AdminAccessResult.allowed;
      return _accessOf(await _awaitAdminCheck(up, (ap) => ap.checkAny(perm), null), up, null);
    }

    final c = await _awaitAdminCheck(
        up, (ap) => perm == null ? ap.checkMember(businessId) : ap.check(perm, businessId), businessId);
    return _accessOf(c, up, businessId);
  }

  /// 공용 판정을 읽는다 — 모름·오류면 사업장 목록을 새로 읽고 재판정([awaitAdminCheckWithScopeRefresh]).
  Future<PermissionCheck> _awaitAdminCheck(
          UserProvider up, PermissionCheck Function(AdminPermissions ap) q, String? businessId) =>
      awaitAdminCheckWithScopeRefresh(up, q, businessId);

  _AdminAccessResult _accessOf(PermissionCheck c, UserProvider up, String? businessId) {
    switch (c) {
      case PermissionCheck.allowed:
        return _AdminAccessResult.allowed;
      case PermissionCheck.denied:
        // 서브관리자가 배정 밖 사업장 알림을 누른 경우는 '사업장 권한 없음'으로 따로 말한다.
        final ap = AdminPermissions.fromUserProvider(up);
        if (businessId != null && ap.isSubAdmin && !ap.facts.assignedIds.contains(businessId)) {
          return _AdminAccessResult.noBusinessAccess;
        }
        return _AdminAccessResult.noPermission;
      case PermissionCheck.unknown:
      case PermissionCheck.error:
        return _AdminAccessResult.permissionUnknown;
    }
  }

  /// 검증 결과에 따른 사용자 메시지 표시 후 접근 허용 여부 반환.
  /// true → 화면 이동 진행, false → 차단.
  bool _handleAdminAccess(_AdminAccessResult result) {
    switch (result) {
      case _AdminAccessResult.allowed:
        return true;
      case _AdminAccessResult.noBusinessAccess:
        ToastHelper.showWarning('해당 사업장에 대한 관리자 권한이 없습니다.');
        return false;
      case _AdminAccessResult.noPermission:
        ToastHelper.showWarning('이 업무를 처리할 권한이 없습니다.');
        return false;
      case _AdminAccessResult.permissionUnknown:
        // 막되, 없다고 말하지 않는다 — 다시 시도하면 되는 상황이다.
        ToastHelper.showError('권한 정보를 확인하지 못했습니다. 잠시 후 다시 시도해주세요.');
        return false;
      case _AdminAccessResult.noBusinessId:
        ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
        return false;
      case _AdminAccessResult.invalidContext:
        ToastHelper.showWarning('현재 처리할 수 없는 알림입니다.');
        return false;
    }
  }

  Future<void> _openWorkApplicantsFromNotification(
    BuildContext context,
    NotificationModel notification,
  ) async {
    // 심층 방어: 호출부 isUser && !isSubAdmin 가드 외 함수 진입부에서도 재차 확인
    // tos 직접 GET을 수행하므로 순수 USER 역할이 도달하면 데이터 노출 위험이 있다.
    // SubAdmin은 role==USER이지만 관리자 알림을 수신하므로 통과 (isSubAdmin 제외 필수)
    final up = context.read<UserProvider>();
    if (up.isUser && !up.isSubAdmin) return;


    final data = notification.data;
    final fallbackBusinessId = data?['businessId']?.toString();

    // workDate가 있는 경우 → 날짜 기준 지원자 관리 다이얼로그로 직행
    final workDateStr = data?['workDate']?.toString();
    final workDate = workDateStr != null ? DateTime.tryParse(workDateStr) : null;
    if (workDate != null) {
      await _openDayApplicantsDialog(context, workDate, fallbackBusinessId);
      return;
    }

    if (data == null) {
      ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
      return;
    }

    var toId = data['toId']?.toString();
    var resolvedWdId = data['wdId']?.toString();
    var resolvedWorkDetailId = data['workDetailId']?.toString();
    // [Q35 · 12-05] 확정 근무 변경 '진행 못 함' 알림은 원래 지원서(sourceApplicationId)만 싣는다 — 같은 역추적에 쓴다.
    // [12-06 감사6 N-07] 근무자 이용 제한 알림(reconfirmAdminWarning 재사용 · reason WORKER_SANCTIONED)은 확정 근무
    //   여러 건을 applicationIds 로만 싣는다 — 예전엔 막다른 '알림 정보를 확인할 수 없습니다'. 첫 건으로 같은 역추적.
    final sanctionedIds = data['applicationIds'];
    final applicationId = (data['applicationId'] ?? data['sourceApplicationId'] ??
            (sanctionedIds is List && sanctionedIds.isNotEmpty ? sanctionedIds.first : null))
        ?.toString();

    // [CALLER1-PATCH] toId 또는 WD identity 미존재 시 레거시 호환 — applicationId로 역추적
    // State A: toId 없음 + WD 없음 → 전체 복원 시도
    // State B: toId 있음 + WD 없음 → WD identity만 복원 시도 (toId 보존)
    // State C: toId 있음 + WD 없음 + Application에도 selectedWorkType/wdId 없음 → safe failure
    final notifHasWdIdentity =
        (resolvedWdId != null && resolvedWdId.isNotEmpty) ||
        (resolvedWorkDetailId != null && resolvedWorkDetailId.isNotEmpty);
    if (applicationId != null &&
        applicationId.isNotEmpty &&
        ((toId == null || toId.isEmpty) || !notifHasWdIdentity)) {
      try {
        final appDoc = await readNotificationApplication(applicationId);
        if (!appDoc.exists || appDoc.data() == null) {
          ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
          return;
        }
        final appData = appDoc.data()!;
        // [보안] businessId 바인딩: 알림 businessId와 지원서 businessId 반드시 일치
        final appBusinessId = appData['businessId']?.toString();
        if (fallbackBusinessId != null && fallbackBusinessId.isNotEmpty &&
            appBusinessId != fallbackBusinessId) {
          ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
          return;
        }
        // toId: null/empty 일 때만 Application에서 복원. 유효한 알림 toId는 보존.
        final appToId = appData['toId']?.toString();
        if ((toId == null || toId.isEmpty) &&
            appToId != null && appToId.isNotEmpty) {
          toId = appToId;
        }
        // wdId: null/empty 일 때만 복원 (??= 는 null만 체크하므로 empty-string 포함 처리)
        final appWdId = appData['wdId']?.toString();
        if ((resolvedWdId == null || resolvedWdId.isEmpty) &&
            appWdId != null && appWdId.isNotEmpty) {
          resolvedWdId = appWdId;
        }
        final existingWdKey = resolvedWorkDetailId;
        if (existingWdKey == null || existingWdKey.isEmpty) {
          final wt = appData['selectedWorkType']?.toString();
          final st = appData['startTime']?.toString();
          final et = appData['endTime']?.toString();
          if (wt != null && wt.isNotEmpty &&
              st != null && st.isNotEmpty &&
              et != null && et.isNotEmpty) {
            resolvedWorkDetailId = '${wt}_${st}_$et';
          }
        }
      } catch (e) {
        debugPrint('⚠️ [알림] 지원서 역추적 실패: $e');
        ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
        return;
      }
    }

    // toId: TO 로드 필수. wdId 또는 workDetailId 중 하나: WorkDetail 매칭 필수.
    final hasWdIdentifier =
        (resolvedWdId != null && resolvedWdId.isNotEmpty) ||
        (resolvedWorkDetailId != null && resolvedWorkDetailId.isNotEmpty);
    if (toId == null || toId.isEmpty || !hasWdIdentifier) {
      ToastHelper.showWarning('알림 정보를 확인할 수 없습니다.');
      return;
    }

    if (!context.mounted) return;
    final navWA = Navigator.of(context, rootNavigator: true); // 언마운트 후에도, showDialog와 동일한 루트 내비게이터로 팝

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(canPop: false, child: LoadingWidget()),
    );

    try {
      final toDoc = await readNotificationTo(toId);

      if (!toDoc.exists) {
        if (navWA.canPop()) navWA.pop();
        if (!context.mounted) return;
        ToastHelper.showError('공고를 찾을 수 없습니다');
        return;
      }

      final toData = toDoc.data();
      if (toData == null) {
        if (navWA.canPop()) navWA.pop();
        if (!context.mounted) return;
        ToastHelper.showError('공고 데이터를 불러올 수 없습니다');
        return;
      }
      final to = TOModel.tryFromMap(toData, toId);
      if (to == null) {
        if (navWA.canPop()) navWA.pop();
        if (!context.mounted) return;
        ToastHelper.showError('공고 데이터를 불러올 수 없습니다');
        return;
      }

      // workDetails는 tos/{toId}의 배열 필드 — 서브컬렉션이 아님.
      // [CALLER1-PATCH] 해소 우선순위: (1) wdId(Phase 8.1E canonical), (2) composite/legacyId
      final workDetail = to.workDetails.cast<WorkDetailModel?>().firstWhere(
        (wd) =>
          (resolvedWdId != null && resolvedWdId.isNotEmpty && wd?.wdId == resolvedWdId) ||
          (resolvedWorkDetailId != null && resolvedWorkDetailId.isNotEmpty &&
           (wd?.id == resolvedWorkDetailId || wd?.legacyId == resolvedWorkDetailId)),
        orElse: () => null,
      );

      if (workDetail == null) {
        if (navWA.canPop()) navWA.pop();
        if (!context.mounted) return;
        ToastHelper.showError('업무 정보를 찾을 수 없습니다');
        return;
      }

      final toItem = TOItem(
        to: to,
        workDetails: [workDetail],
        confirmedCount: workDetail.currentCount,
        pendingCount: workDetail.pendingCount,
        totalRequired: workDetail.requiredCount,
        isWorkDetailLoaded: true,
      );

      // [DECIDE1 PM-2] 판정 대상 = **로드된 공고의 사업장**(to.businessId) — payload 의 fallback id 가 아니다.
      //   공용 check(manageTo) 하나로 판정하고(사장 목록 밖·하이드레이션 전 = 모름 · 구독 오류 = 오류),
      //   다이얼로그에 권한 snapshot 을 넣지 않는다(예전 snapshot 주입·unknown→snapshot 허용 우회 제거).
      //   위 알림↔지원서 businessId 바인딩은 그대로다.
      final targetCheck = await _awaitAdminCheck(
          up, (ap) => ap.check(Perm.manageTo, to.businessId), to.businessId);
      if (!context.mounted) {
        if (navWA.mounted && navWA.canPop()) navWA.pop();
        return;
      }
      switch (targetCheck) {
        case PermissionCheck.allowed:
          break;
        case PermissionCheck.denied:
          if (navWA.canPop()) navWA.pop();
          ToastHelper.showWarning('이 업무에 대한 접근 권한이 없습니다.');
          return;
        case PermissionCheck.unknown:
        case PermissionCheck.error:
          if (navWA.canPop()) navWA.pop();
          ToastHelper.showError('권한 정보를 확인하지 못했습니다. 잠시 후 다시 시도해주세요.');
          return;
      }

      if (navWA.canPop()) navWA.pop();
      if (!context.mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!context.mounted) return;
        // workDate: 알림 data에 저장된 ISO 문자열 → 파싱 실패 시 null(헤더 TO 날짜 폴백)
        final workDateStr = data['workDate']?.toString();
        final initialDate = workDateStr != null
            ? DateTime.tryParse(workDateStr)
            : null;
        // [ISG2-REFRESH] 같은 이유로 결과를 읽는다.
        final waResult = await showDialog<WorkApplicantsDialogResult>(
          context: context,
          barrierDismissible: false,
          builder: (_) => WorkApplicantsDialog(
            work: workDetail,
            toItem: toItem,
            onChanged: () {},
            // 지원/지원취소 알림에서 특정 지원자를 맨 앞에 하이라이트
            initialApplicationId: applicationId,
            initialDate: initialDate,
          ),
        );
        // [ISG2-REFRESH] 초대만 바뀐 경우는 Home 숫자가 그대로다.
        if (waResult != null && waResult.homeRelevant) {
          WorkforceController.notifyDataChanged(
            origin: AdminMutationOrigin.home,
          );
        }
      });
    } catch (e) {
      if (navWA.canPop()) navWA.pop();
      debugPrint('❌ 알림 네비게이션 실패: $e');
      if (!context.mounted) return;
      ToastHelper.showError('데이터를 불러오는데 실패했습니다');
    }
  }
}
