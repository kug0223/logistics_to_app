part of '../firestore_service.dart';

// 지원 상태 바꾸기(확정·취소·확정 취소·재확인·좌석 반납·일괄 확정)와 내부 도우미·연장 제안 — 서버 호출만(창구 경유). application_firestore.dart 에서 나눔(동작 동일).
extension ApplicationStatusFirestore on FirestoreService {
  /// 지원자 확정 (충돌 지원서 자동 취소 포함)
  /// 반환: 충돌로 취소된 TO ID 목록
  Future<List<String>> updateApplicationStatus({
    required String applicationId,
    required String status,
    /// 확정 경로에서 서버가 **문서를 읽기 전에** 인가하도록
    /// 어느 사업장 일인지 함께 보낸다. 없으면 서버는 문서에서 사업장을 읽은 뒤
    /// 인가하는데, 그 순서에서는 id 존재 여부가 응답 모양으로 새어나간다.
    String? businessId,
    String? confirmedBy,
    String? rejectedBy,
    String? canceledBy,
    String? message,
  }) async {
    GlobalLoadingController.show('처리 중...');
    try {
      if (status == AppStatus.confirmed) {
        return await _confirmWithConflictCheck(
          applicationId: applicationId,
          businessId: businessId,
          confirmedBy: confirmedBy,
          message: message,
        );
      }

      // REJECTED → callableRejectApplication (rejectedBy 서버 강제)
      if (status == AppStatus.rejected) {
        await rejectApplication(applicationId, message: message);
        return [];
      }

      // contractPending 직접 write → callableApproveApplicationForReview
      // status + pending counters + notification → 서버 atomic 처리.
      //   callableApproveApplicationForReview:
      //     - status + totalPending/slot.pendingCount/wdId.pendingCount: 동일 transaction (atomic)
      //     - approval notification: deterministic doc ID(application_confirmed_{id}) + doc.create()
      //   alreadyApproved=true여도 callable이 notification ensure 실행 — client 구별 불필요.
      //   client는 local cache invalidation만 담당.
      if (status == AppStatus.contractPending) {
        // callable 실패 시 throw propagate — caller가 failure UX 처리
        await ApiTransport.instance.callRaw(ApiFns.callableApproveApplicationForReview, {'applicationId': applicationId});

        // Local cache invalidation — callable success 후 실행 (최초 승인/retry 모두).
        // uid는 callable input에 없으므로 서버 read로 확보.
        // read 실패 시 cache stale — approve 자체는 이미 성공이므로 non-critical.
        try {
          final cpSnap = await _firestore
              .collection('applications')
              .doc(applicationId)
              .get(const GetOptions(source: Source.server));
          final cpUid = cpSnap.data()?['uid'] as String? ?? '';
          if (cpUid.isNotEmpty) invalidateMyApplicationsCache(cpUid);
        } catch (e) {
          debugPrint('⚠️ [updateApplicationStatus] 로컬 캐시 무효화 실패 (approve는 성공): $e');
        }

        return [];
      }

      final appDoc = await _firestore
          .collection('applications')
          .doc(applicationId)
          .get(const GetOptions(source: Source.server));
      if (!appDoc.exists) return [];

      final appData = appDoc.data()!;
      final prevStatus = appData['status'] as String?;
      final toId = appData['toId'] as String?;
      // [R7-5] slotId·selectedWorkType 은 더 읽지 않는다 — 파생 집계를
      //   여기서 계산하지 않게 되면서 쓸 곳이 없어졌다. 서버 재집계는
      //   toId 하나로 공고의 모든 슬롯·업무를 원장에서 다시 센다.

      // 확정/계약 서명 상태는 거절로 전이 불가 (cancelConfirmedApplication() 사용)
      if (status == AppStatus.rejected &&
          AppStatus.confirmedStatuses.contains(prevStatus)) {
        ToastHelper.showError('확정된 지원서는 거절할 수 없습니다.\n취소 처리를 이용해주세요.');
        return [];
      }

      // [B-001] 비활성 상태(거절/취소)의 지원서는 관리자가 직접 PENDING으로 되돌릴 수 없음
      // 재지원은 callableApplyToTO CF 경로(지원자 직접 재지원)만 허용 — wage/startTime 등 재검증 필요
      if (status == AppStatus.pending && AppStatus.inactiveStates.contains(prevStatus)) {
        ToastHelper.showError('거절/취소된 지원서는 재활성화할 수 없습니다.\n지원자가 직접 재지원해야 합니다.');
        return [];
      }

      // REJECTED 분기는 line 391에서 CF 호출 후 이미 return됨
      // → rejectedBy 클라이언트 직접 쓰기 취약점이 활성화되지 않으나 코드 명확성을 위해 제거
      final updates = <String, dynamic>{'status': status};
      if (status == AppStatus.canceled) {
        updates['canceledAt'] = FieldValue.serverTimestamp();
        updates['cancelReason'] = 'ADMIN_CANCELED'; // [GAP-02] 관리자 취소 root 감사 trail (USER 경로는 cancelApplication에서 'USER_CANCELED' 별도 기록)
        // canceledBy는 rules에서 admin 경로 직접 쓰기 차단 — statusHistory.by로 감사 로그 대체
        // statusHistory.at: Firestore 배열 요소 내부에서 serverTimestamp() 미지원
        // → 클라이언트 시계 사용이 불가피. 법적 근거는 루트 canceledAt(serverTimestamp)을 사용.
        updates['statusHistory'] = _appendHistory(appData, {
          'status': 'CANCELED',
          'at': Timestamp.now(),
          'by': canceledBy,
          'action': 'ADMIN_CANCEL',
        });
      } else if (status == AppStatus.pending &&
          AppStatus.confirmedStatuses.contains(prevStatus)) {
        // confirmed → pending 롤백 이력 기록
        updates['statusHistory'] = _appendHistory(appData, {
          'status': 'PENDING',
          'at': Timestamp.now(),
          'by': confirmedBy,
          'action': 'CONFIRM_ROLLBACK',
        });
      }

      final batch = _firestore.batch();
      batch.update(appDoc.reference, updates);
      // TO 카운터(totalConfirmed/totalPending) 직접 쓰기는
      // rules에서 isSuperAdmin() / isUser() 전용 — isToAdmin 경로 차단.
      // 배치에 포함 시 PERMISSION_DENIED → application 상태 업데이트까지 실패.
      // 아래 별도 counterBatch에서 비임계 처리 (실패 시 CF syncTOStats 교정).

      await batch.commit();

      // 확정 취소/취소 시 계약서 무효화 — callableVoidApplicationContracts CF 경유
      // assertBizAdmin 서버 교차검증. application 상태 변경(batch) 완료 후 처리.
      // 원자성 분리: CF 실패 시 계약서가 유령 상태로 남을 수 있으나 application은 이미 복구됨.
      // CANCELED 경로도 포함 — CONFIRMED→CANCELED 시 계약서 유령 상태 방지
      if ((status == AppStatus.pending || status == AppStatus.canceled) &&
          AppStatus.confirmedStatuses.contains(prevStatus)) {
        try {
          final contractBusinessId = appData['businessId'] as String? ?? '';
          await ApiTransport.instance.callRaw(ApiFns.callableVoidApplicationContracts, {'applicationId': applicationId, 'businessId': contractBusinessId});
        } catch (e) {
          debugPrint('⚠️ [H-CF-2] 계약서 무효화 CF 실패 (복구 가능): $e');
          ToastHelper.showWarning('계약서 무효화 처리 중 오류가 발생했습니다. 계약서를 직접 확인해 주세요.');
        }
      }

      // TO/슬롯 카운터 낙관적 업데이트 — 비임계 별도 배치
      // tos totalConfirmed/totalPending은 rules상 admin 직접 쓰기 불가(PERMISSION_DENIED 가능).
      // 슬롯 confirmedCount/pendingCount(±1)는 isToAdmin 허용이지만 같은 배치라 같이 실패.
      // CF syncTOStats가 최종 교정하므로 실패는 UI 일시 불일치만 발생.
      // [R7-5] 파생 집계를 클라이언트 batch 로 손대지 않는다.
      //
      //   이 경로는 좌석 상태를 바꾼다(확정 → 대기 롤백, 대기 → 취소).
      //   그런데 여기서 쓸 수 있었던 것은 `totalConfirmed`·`totalPending` 과
      //   슬롯 합계뿐이고, 업무 단위 `workDetailCounts` 는 rules 가 막아
      //   손댈 수 없었다. 그래서 계약서 생성 실패로 CONTRACT_PENDING →
      //   PENDING 롤백이 돌면 업무 단위 확정 수가 1 로 남았다.
      //   `syncTOStats` 트리거는 그 필드를 재계산하지 않으므로 영구히 남는다.
      //
      //   대신 서버의 재집계 command 를 부른다. 원장에서 전량 다시 세므로
      //   멱등하고, identity 를 확정할 수 없는 슬롯은 fail-closed 로
      //   건드리지 않는다. 드문 경로라 읽기 비용도 감당할 만하다.
      //
      //   실패해도 원장 변경은 이미 끝났다 — 실패로 말하지 않는다.
      if (toId != null) {
        try {
          await ApiTransport.instance.callRaw(ApiFns.callableRecalculateTOStats, {'toId': toId});
        } catch (e) {
          debugPrint('⚠️ [updateApplicationStatus] 재집계 실패 — 상태 변경은 완료됨: $e');
        }
        clearCache(toId: toId);
      }

      // 알림
      final applicantUid = appData['uid'] as String? ?? '';
      if (applicantUid.isEmpty) return [];
      invalidateMyApplicationsCache(applicantUid);
      if (AppStatus.confirmedStatuses.contains(prevStatus)) {
        await createNotification(NotificationModel.createConfirmationCanceled(
          userId: applicantUid,
          businessName: appData['businessName'] as String? ?? '',
          businessId: appData['businessId'] as String? ?? '',
          workType: appData['selectedWorkType'] as String? ?? '',
          workDate: (appData['workDate'] as Timestamp?)?.toDate() ?? AppClock.now(),
          applicationId: applicationId,
          cancelReason: message,
        ));
      } else if (prevStatus == AppStatus.pending && status == AppStatus.contractPending) {
        // 승인 → 계약서 대기 전환 시 근로자에게 알림
        await createNotification(NotificationModel.createApplicationConfirmed(
          userId: applicantUid,
          businessName: appData['businessName'] as String? ?? '',
          businessId: appData['businessId'] as String? ?? '',
          workType: appData['selectedWorkType'] as String? ?? '',
          workDate: (appData['workDate'] as Timestamp?)?.toDate() ?? AppClock.now(),
          applicationId: applicationId,
        ));
      } else if (prevStatus == AppStatus.pending && status == AppStatus.rejected) {
        await createNotification(NotificationModel.createApplicationRejected(
          userId: applicantUid,
          businessName: appData['businessName'] as String? ?? '',
          businessId: appData['businessId'] as String? ?? '',
          workType: appData['selectedWorkType'] as String? ?? '',
          workDate: (appData['workDate'] as Timestamp?)?.toDate() ?? AppClock.now(),
          applicationId: applicationId,
          rejectReason: message,
        ));
      }
      return [];
    } catch (e) {
      debugPrint('❌ 지원서 상태 업데이트 실패: $e');
      rethrow;
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 지원 취소 (사용자용 — PENDING 상태만)
  Future<bool> cancelApplication(String applicationId, String uid) async {
    NetworkChecker.instance.assertOnline('지원 취소를 하려면 인터넷 연결이 필요합니다.');
    try {
      final appDoc = await _firestore
          .collection('applications')
          .doc(applicationId)
          .get(const GetOptions(source: Source.server));
      if (!appDoc.exists) {
        ToastHelper.showError('지원서를 찾을 수 없습니다.');
        return false;
      }
      final appData = appDoc.data()!;
      if (appData['uid'] != uid) {
        ToastHelper.showError('본인의 지원서만 취소할 수 있습니다.');
        return false;
      }
      final currentStatus = appData['status'] as String?;
      if (AppStatus.confirmedStatuses.contains(currentStatus)) {
        ToastHelper.showError('확정된 TO는 취소할 수 없습니다.\n관리자에게 문의해주세요.');
        return false;
      }
      // REJECTED/AUTO_CANCELED 는 이미 비활성 — pendingCount 이중 감소 방지
      if (currentStatus == AppStatus.rejected) {
        ToastHelper.showInfo('이미 거절된 지원서입니다.');
        return true;
      }
      if (AppStatus.inactiveStates.contains(currentStatus)) {
        ToastHelper.showInfo('이미 취소된 지원서입니다.');
        return true;
      }

      final toId = appData['toId'] as String?;
      final slotId = appData['slotId'] as String?;

      // TOCTOU 방지: 조회(get) 이후 배치 커밋 사이에 관리자가 지원자를
      // 확정(CONTRACT_PENDING/CONFIRMED)할 수 있다. 트랜잭션으로 서버 상태를 재확인해
      // 확정된 지원서를 사용자가 취소하는 것을 원자적으로 막는다.
      // [R7-5] 실제로 PENDING → CANCELED 로 넘어갔을 때만 카운터를 내린다.
      var didCancel = false;
      await _firestore.runTransaction((tx) async {
        final fresh = await tx.get(appDoc.reference);
        final freshStatus = fresh.data()?['status'] as String?;
        if (AppStatus.confirmedStatuses.contains(freshStatus)) {
          throw Exception('확정된 TO는 취소할 수 없습니다.');
        }
        if (AppStatus.inactiveStates.contains(freshStatus)) {
          // 이미 취소됨 — 멱등 처리
          return;
        }
        // 트랜잭션 시작 후 문서가 삭제된 경우(경쟁조건) — 멱등 처리
        final freshData = fresh.data();
        if (freshData == null) return;
        tx.update(appDoc.reference, {
          'status': 'CANCELED',
          'canceledAt': FieldValue.serverTimestamp(),
          // 취소 주체를 명시해 관리자(ADMIN_CANCELED)/사용자(USER_CANCELED)를 구분.
          // 이전 코드는 cancelReason을 저장하지 않아 분쟁 발생 시 취소 경위 추적이 불가능했다.
          'cancelReason': 'USER_CANCELED',
          // 트랜잭션 외부 스냅샷(appData)의 statusHistory 사용 → 동시 업데이트 시 유실
          // freshData로 교체하여 트랜잭션 내 최신 데이터 기반으로 append
          'statusHistory': _appendHistory(freshData, {
            'status': 'CANCELED',
            'at': Timestamp.now(),
            'by': uid,
            'action': 'CANCEL',
            'reason': 'USER_CANCELED',
          }),
        });
        // [R7-5] 카운터는 여기서 건드리지 않는다.
        //
        //   예전에는 `totalPending` 과 슬롯 `pendingCount` 를 여기서 직접
        //   내렸다. 그런데 업무 단위(`workDetailCounts[wdId].pendingCount`)는
        //   rules 가 막아 손댈 수 없었고, 대신 처리한다던
        //   `callableIncrementSlotPending` 은 **앱 어디에서도 호출되지
        //   않았다**(전수 확인). 그래서 취소할 때마다 업무 단위 값만
        //   그대로 남았고, 취소·재지원을 반복하면 원장은 1인데 그 값은
        //   2, 3으로 벌어졌다.
        //
        //   이제 세 카운터를 그 CF 하나가 한 transaction 에서 함께 내린다.
        //   바로 아래에서 호출한다. 이 파일의 경고가 지시한 대로,
        //   CF 를 부르는 이상 여기서 같은 값을 또 내리지 않는다 —
        //   그러면 한 번의 취소가 2씩 깎인다.
        didCancel = true;
      });
      // [R7-5] 원장이 바뀐 뒤, 파생 카운터 셋을 권위 command 하나로 내린다.
      //
      //   `callableIncrementSlotPending` 은 `totalPending` · 슬롯
      //   `pendingCount` · `workDetailCounts[wdId].pendingCount` 를 한
      //   transaction 에서 함께 갱신하고, 지원서 문서의
      //   `pendingDecrementedAt` 플래그로 멱등하다 — 재시도해도 두 번
      //   깎이지 않는다.
      //
      //   실패해도 취소는 이미 성공했다. 사용자에게 "취소 실패"라고
      //   말하지 않는다. 상위 두 카운터는 `syncTOStats` 트리거가 원장에서
      //   다시 세어 맞춘다. 업무 단위 값만 어긋난 채 남고, 그것은 이 호출을
      //   다시 하면 복구된다(멱등).
      if (didCancel && toId != null) {
        try {
          await ApiTransport.instance.callRaw(ApiFns.callableIncrementSlotPending, {
            'applicationId': applicationId,
            'toId': toId,
            if (slotId != null) 'slotId': slotId,
            'delta': -1,
          });
        } catch (e) {
          debugPrint('⚠️ 지원 취소 후 카운터 갱신 실패 (취소 자체는 성공): $e');
        }
      }

      if (toId != null) clearCache(toId: toId);
      invalidateMyApplicationsCache(uid); // 내 지원 목록 캐시 무효화

      await _cleanupApplicationRelatedData(
        applicationId: applicationId,
        uid: uid,
        // USER 자기 취소 — targetUserId 필터 경로 (businessId 미전달)
      );
      if (toId != null) {
        _sendApplicationCanceledNotification(
          businessId: appData['businessId'] as String? ?? '',
          applicantUid: uid,
          workType: appData['selectedWorkType'] as String? ?? '',
          workDate: (appData['workDate'] as Timestamp?)?.toDate() ?? AppClock.now(),
          applicationId: applicationId,
          toId: toId,
          workDetailId: appData['workDetailId'] as String? ?? '',
        );
      }
      ToastHelper.showSuccess('지원이 취소되었습니다.');
      return true;
    } catch (e) {
      debugPrint('❌ 지원 취소 실패: $e');
      ToastHelper.showError('지원 취소에 실패했습니다.');
      return false;
    }
  }

  /// 확정된 지원 취소 (노쇼 패널티 포함, 관리자/사용자 공용)
  // application 상태 업데이트는 callableCancelConfirmedApplication CF로 이전
  //   canceledBy 위조 차단: 관리자 A가 관리자 B UID를 전달해 책임 전가하는 공격 차단
  //   statusHistory.at 위조 차단: 클라이언트 Timestamp.now() → CF 서버 시간
  // canceledBy 파라미터는 하위 호환 유지 — CF 내부에서 callerUid로 대체됨
  //
  // [impl_59] bool 판 — 예전 호출자(근무자 화면 apply_work_dialog)를 위한 얇은 포장이다.
  //   판정·사유는 [cancelConfirmedApplicationWithResult] 가 정한다. 오프라인이면 예전처럼 호출자에게 던지고,
  //   실패면 사유 한 줄을 토스트로 띄운 뒤 false 를 돌려준다(호출자는 false 에 토스트를 더 띄우지 않는다).
  //   관리자 화면은 결과판을 써서 다시 읽은 뒤 사유를 한 번만 띄운다(이중 토스트 0).
  Future<bool> cancelConfirmedApplication(
    String applicationId, {
    bool applyNoShowPenalty = false,
    String? canceledBy,   // 하위 호환 — CF가 callerUid로 대체, 이 값은 무시됨
    String? cancelReason, // 관리자 취소 사유
  }) async {
    NetworkChecker.instance.assertOnline('확정 취소를 하려면 인터넷 연결이 필요합니다.');
    final r = await cancelConfirmedApplicationWithResult(
      applicationId,
      applyNoShowPenalty: applyNoShowPenalty,
      cancelReason: cancelReason,
    );
    if (!r.success) ToastHelper.showError(r.message);
    return r.success;
  }

  /// [impl_59] 확정 취소 — 결과판. **토스트를 띄우지 않는다**(안내는 호출 화면이 [ConfirmCancelResult.message] 로 한 번).
  ///   서버 거절은 이유를, 시간 초과·모르는 예외·응답 이상은 '결과 모름'([ConfirmCancelResult.outcomeUnknown])을 돌려준다.
  Future<ConfirmCancelResult> cancelConfirmedApplicationWithResult(
    String applicationId, {
    bool applyNoShowPenalty = false,
    String? canceledBy,   // 하위 호환 — CF가 callerUid로 대체, 이 값은 무시됨
    String? cancelReason, // 관리자 취소 사유
  }) async {
    try {
      NetworkChecker.instance.assertOnline('확정 취소를 하려면 인터넷 연결이 필요합니다.');
    } on NetworkOfflineException catch (e) {
      return ConfirmCancelResult.fromError(e);
    }
    GlobalLoadingController.show('처리 중...');
    try {
      // 1. CF로 application 상태 업데이트 (canceledBy·at 서버 강제)
      final cfResult = await AlfitApi.instance.application.cancelConfirmedApplication({
        'applicationId': applicationId,
        if (cancelReason != null) 'cancelReason': cancelReason,
        if (applyNoShowPenalty) 'applyNoShowPenalty': true,
      });
      final cfData = Map<String, dynamic>.from(cfResult);
      final uid = cfData['workerUid'] as String? ?? '';
      // [impl_59] 성공 응답인데 근무자 uid 가 없다 — 취소 여부를 단정하지 않는다(예전: 안내 없이 false).
      if (uid.isEmpty) return const ConfirmCancelResult.unknown();

      final toId = cfData['toId'] as String?;
      final slotId = cfData['slotId'] as String?;
      final businessId = cfData['businessId'] as String?;
      final isAdminCancel = cfData['isAdminCancel'] as bool? ?? false;
      // 서버가 판정한 penalty 여부를 사용 (client boolean 무시)
      final serverShouldPenalty = cfData['shouldApplyNoShowPenalty'] as bool? ?? false;
      // [R8-P3B.1] workType·businessName·workDate·workDetailId 는 알림 문구에만
      //   쓰였다. 알림이 CF 로 가면서 여기서는 더 읽지 않는다 — CF 응답 필드
      //   자체는 하위 호환을 위해 그대로 둔다.

      // 2. 캐시 무효화 (Fix-A: capacity decrement는 서버 TX에서 atomic 처리 완료 — 별도 CF 호출 불필요)
      // serverShouldPenalty=$serverShouldPenalty 참고용 — no-show penalty도 서버 인라인 처리됨
      if (toId != null) clearCache(toId: toId);

      // 4+5. 슬롯 재계산 + 관련 데이터 정리 동시 실행 (2 RTT → 1 RTT)
      final cleanupBusinessId = isAdminCancel
          ? (businessId?.isEmpty ?? true) ? null : businessId
          : null;
      await Future.wait([
        if (toId != null && slotId != null) _recalculateSlotStatus(toId, slotId),
        _cleanupApplicationRelatedData(
          applicationId: applicationId,
          uid: uid,
          businessId: cleanupBusinessId,
        ),
      ]);

      // 6. 알림 — [R8-P3B.1] callableCancelConfirmedApplication CF 안으로 이관.
      //
      //   여기서는 CF 응답을 받은 뒤 알림 callable 을 **다시** 불렀다.
      //   관리자 취소면 1회, 근무자 자기 취소면 사업장·근무자 문서를 읽고
      //   관리자 수만큼 불렀다. 왕복 하나가 DEV 실측 600ms대다 — 취소를 누른
      //   사람이 그만큼 더 기다렸고, 응답 직후 앱이 죽으면 알림은 사라졌다.
      //
      //   수신자 범위는 그대로다: 관리자 취소 → 근무자 본인,
      //   근무자 취소 → businesses.adminIds(비었으면 ownerId).
      //   (confirmationCanceled 는 원래 서브어드민 팬아웃 대상이 아니다.)

      debugPrint('✅ 확정 취소 완료 (관리자: $isAdminCancel, 패널티(서버판정): $serverShouldPenalty)');
      return const ConfirmCancelResult.succeeded();
    } on FirebaseFunctionsException catch (e) {
      // [impl_59] 예전: not-found · failed-precondition 만 사유 토스트(서버 문구 그대로 — '[Fix-A] …' 개발 문장 포함), 나머지 일반 문구.
      //   이제 사유를 돌려준다 — not-found/permission-denied 는 고정 안내, 그 밖의 거절은 보여도 되는 서버 문구, 시간 초과 등은 결과 모름.
      debugPrint('❌ 확정 취소 CF 오류: ${e.code} ${e.message}');
      return ConfirmCancelResult.fromError(e);
    } catch (e) {
      debugPrint('❌ 확정 취소 실패: $e');
      return ConfirmCancelResult.fromError(e);
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 리컨펌(재확인) 알림 응답 — 단기 근무 전용
  ///
  /// [response]: 'confirmed' (출근 확인) | 'declined' (취소)
  /// declined 시 CF에서 취소 처리 + TrustScore -1 적용 후 슬롯 감소.
  Future<bool> respondToReconfirm(
    String applicationId, {
    required String response,
  }) async {
    NetworkChecker.instance.assertOnline('리컨펌 응답을 전송하려면 인터넷 연결이 필요합니다.');
    GlobalLoadingController.show('처리 중...');
    try {
      final cfResult = await AlfitApi.instance.application.respondToReconfirm({
        'applicationId': applicationId,
        'response': response,
      });
      final cfData = Map<String, dynamic>.from(cfResult);

      if (response == 'declined') {
        // Fix-A: capacity decrement는 callableRespondToReconfirm TX에서 atomic 처리 완료
        // callableDecrementSlotConfirmed 후속 호출 불필요 — 캐시 무효화만 수행
        final toId = cfData['toId'] as String?;
        if (toId != null) clearCache(toId: toId);
      }

      return true;
    } on FirebaseFunctionsException catch (e) {
      if (e.code == 'already-processed') return true;
      debugPrint('❌ respondToReconfirm CF 실패: code=${e.code}, message=${e.message}');
      ToastHelper.showError(e.message ?? '처리에 실패했습니다. 다시 시도해주세요.');
      return false;
    } catch (e) {
      debugPrint('❌ respondToReconfirm 실패: $e');
      ToastHelper.showError('처리에 실패했습니다. 다시 시도해주세요.');
      return false;
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// NO_SHOW된 확정 지원서의 모집 정원을 반납.
  ///
  /// - CF가 단기/Flex 여부, attendance.status==NO_SHOW, staffingReleasedAt 미설정 검증.
  /// - 성공 시: staffingReleasedAt 마커 설정 + TO/slot/wdCount 감소 (단일 TX).
  /// - 실패 시 false 반환 + Toast.
  Future<bool> releaseNoshowSeat({required String applicationId}) async {
    GlobalLoadingController.show('빈자리 다시 모집 처리 중...');
    try {
      final cfResult = await AlfitApi.instance.attendance.releaseNoshowSeat({
        'applicationId': applicationId,
      });
      final cfData = Map<String, dynamic>.from(cfResult);
      final toId = cfData['toId'] as String?;
      if (toId != null) clearCache(toId: toId);
      debugPrint('✅ [R5.1] 좌석 반납 완료 applicationId=$applicationId toId=$toId');
      return true;
    } on FirebaseFunctionsException catch (e) {
      if (e.code == ApiCode.alreadyExists) {
        // 이미 반납된 상태 — 멱등 성공 처리
        debugPrint('[R5.1] releaseNoshowSeat: already released (멱등)');
        return true;
      }
      debugPrint('❌ [R5.1] releaseNoshowSeat CF 실패: code=${e.code}, message=${e.message}');
      // [impl_59 · 판정] 서버 거절 사유는 그대로 전한다 — 단 보여도 되는 문장일 때만(adminActionErrorMessage).
      //   결과를 모르는 실패(시간 초과 등)는 '결과를 확인하지 못했어요', 개발 문장이 섞인 거절은 '하지 못했어요' 기본 안내.
      final releaseFallback = serverOutcomeUnknownCodes.contains(e.code)
          ? '빈자리 다시 모집 처리 결과를 확인하지 못했어요'
          : noshowReleaseFailedMessage;
      ToastHelper.showError(adminActionErrorMessage(e, fallback: releaseFallback));
      return false;
    } catch (e) {
      debugPrint('❌ [R5.1] releaseNoshowSeat 실패: $e');
      ToastHelper.showError('빈자리 다시 모집 처리 결과를 확인하지 못했어요');
      return false;
    } finally {
      GlobalLoadingController.hide();
    }
  }


  // ───────────────────────────────────────────────────────
  // 일괄 처리
  // ───────────────────────────────────────────────────────

  /// 지원서 일괄 확정
  ///
  /// [설계 원칙] 반드시 순차 처리(for-loop)를 사용한다.
  /// 이전 코드는 Future.wait으로 병렬 확정을 시도했으나, 같은 지원자의 여러 지원서를
  /// 동시에 확정하면 _confirmWithConflictCheck 내부의 CONTRACT_PENDING 선점 트랜잭션이
  /// 서로 충돌(이슈 #186)을 필연적으로 일으킨다. 순차 처리 시 앞 확정이 완료된 후
  /// 충돌 탐지가 정상 작동해 자동 취소까지 올바르게 처리된다.
  Future<BatchResult> batchConfirmApplications({
    required List<String> applicationIds,
    required String adminUID,
  }) async {
    if (applicationIds.isEmpty) return BatchResult(success: 0, failed: 0);
    int success = 0;
    int failed = 0;
    // failedIds로 부분 실패 시 재처리 대상 applicationId 특정 가능
    final List<String> failedIds = [];
    for (final id in applicationIds) {
      try {
        await updateApplicationStatus(
          applicationId: id,
          status: 'CONFIRMED',
          confirmedBy: adminUID,
        );
        success++;
      } catch (e) {
        debugPrint('❌ 지원서 일괄 확정 실패 ($id): $e');
        failed++;
        failedIds.add(id); // 실패한 applicationId 기록
      }
    }
    return BatchResult(success: success, failed: failed, failedIds: failedIds);
  }


  // ───────────────────────────────────────────────────────
  // 내부 헬퍼
  // ───────────────────────────────────────────────────────

  /// 확정 처리 (충돌 자동 취소 포함) — callableConfirmApplication CF 이전
  /// 트랜잭션·CAPACITY-GUARD·배치·슬롯 재계산·확정 알림을 서버에서 원자적으로 처리
  Future<List<String>> _confirmWithConflictCheck({
    required String applicationId,
    String? businessId,
    String? confirmedBy,
    String? message,
  }) async {
    NetworkChecker.instance.assertOnline('지원자 확정을 하려면 인터넷 연결이 필요합니다.');


    final result = await AlfitApi.instance.application.confirmApplication({
      'applicationId': applicationId,
      if (businessId != null && businessId.isNotEmpty) 'businessId': businessId,
      if (message != null) 'message': message,
    });

    final data = result;
    if (data['alreadyConfirmed'] == true) return [];

    // [SYSTEM-INTEGRATION-R2.1] 이 신호는 '초과 확정'이 아니다.
    //
    //   서버는 트랜잭션 안에서 confirmedCount >= requiredCount이면 확정 자체를
    //   막는다(정원이 초과되었습니다). capacityWarning은 그 검증을 **통과한 뒤**
    //   증가한 결과를 다시 읽어 conf >= req가 된 경우 — 즉 이 확정으로 마지막
    //   자리가 찼다는 뜻이다. 그런데 문구는 '초과 확정됩니다'라고 말해서,
    //   관리자가 정원을 넘겨 확정했다고 믿게 만들었다. 오버부킹 기능은 제품에
    //   존재하지 않는다.
    // [SIM-A] 안쪽 map 은 플러그인이 `Map<Object?, Object?>` 로 준다(최상위만
    //   변환된다). `as Map<String, dynamic>?` 는 **확정이 커밋된 뒤** TypeError 를
    //   던졌고 — 정원 1 이면 마지막 자리라 항상 온다 — 화면은 성공을 오류로
    //   말하며 재조회를 건너뛰었다. 아래 periodRevision·appInfo 와 같은 방식으로 읽는다.
    final capacityWarning =
        (data['capacityWarning'] as Map?)?.cast<String, dynamic>();
    if (capacityWarning != null) {
      ToastHelper.showSuccess(
        '[${capacityWarning['workType']}] 모집인원 ${capacityWarning['required']}명이 모두 찼습니다.');
    }

    // [CONTRACT-PERIOD-RULE] 지원 때 제시된 종료일과 확정 종료일이 다르면
    //   **조용히 넘기지 않는다.** 규칙을 고치기 전에 만들어진 PENDING
    //   지원서가 여기로 온다 — 그 지원자는 예전 식으로 계산된 날짜를 보고
    //   지원했다. 관리자가 확정하는 자리에서 그 차이를 말해 준다.
    //   서버는 같은 사실을 지원서에 `workEndDatePresentedAtApply` /
    //   `workEndDateRevisedAt` 로 남긴다.
    final periodRevision =
        (data['periodRevision'] as Map?)?.cast<String, dynamic>();
    if (periodRevision != null) {
      final presented = periodRevision['presentedMs'] as int?;
      final applied = periodRevision['appliedMs'] as int?;
      if (presented != null && applied != null) {
        // [R7-전환 CPT-A] 문구에 **누구의 지원서인지**를 넣는다.
        //   일괄 확정에서는 이 토스트가 여러 번 뜨는데, 날짜만 있으면
        //   어느 건이 정정됐는지 관리자가 귀속시킬 수 없었다.
        showPeriodRevisionNotice(
          presented: DateTime.fromMillisecondsSinceEpoch(presented),
          applied: DateTime.fromMillisecondsSinceEpoch(applied),
          applicantName: periodRevision['applicantName'] as String?,
        );
      }
    }

    final appInfo = (data['appInfo'] as Map?)?.cast<String, dynamic>() ?? {};
    final toId = appInfo['toId'] as String?;
    final uid = appInfo['uid'] as String? ?? '';
    if (toId != null) clearCache(toId: toId);
    if (uid.isNotEmpty) invalidateMyApplicationsCache(uid);

    // [HARDENING] 충돌 AUTO_CANCEL은 callableConfirmApplication 트랜잭션 내에서 원자적으로 처리됨.
    // confirm 응답의 autoCanceledDetails 필드에서 직접 수신.
    final canceledDetails = ((data['autoCanceledDetails'] as List?) ?? [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    debugPrint('✅ 확정 완료 — 트랜잭션 내 AUTO_CANCEL ${canceledDetails.length}건');

    // 자동 취소된 충돌 지원서의 TO 캐시 무효화
    // detail['id']는 applicationId이고 TO 캐시 키는 toId — detail['toId'] 사용해야 함
    final Set<String> affectedTOIds = {};
    for (final detail in canceledDetails) {
      final tId = detail['toId'] as String?;
      if (tId != null) affectedTOIds.add(tId);
    }
    for (final tId in affectedTOIds) {
      clearCache(toId: tId);
    }

    // [R7-APPLICATION-LIFECYCLE.1E] 자동 취소 알림을 여기서 보내지 않는다.
    //
    //   예전에는 이 자리에서 `_sendApplicationAutoCanceledNotification` 으로
    //   접힌 지원자마다 알림을 만들었다. 알림의 주인이 **확정한 관리자의
    //   기기**였던 것이고, 그래서
    //     · 다른 입구(검토 승인·초대 수락·재배치·연장 수락)에서는 알림이
    //       아예 없었고,
    //     · 다른 사업장의 지원이 접힌 경우에는 `createNotification` 이
    //       "해당 사업장 관리자와 근무자 간 알림만 허용됩니다" 로 거부됐고,
    //     · 관리자 앱이 응답 전에 죽으면 알림 계약도 사라졌다.
    //
    //   이제 서버의 좌석 계약(`srvApplySeatCommitOverlap`)이 취소와 **같은
    //   트랜잭션**에서 알림 문서를 만든다. 여기서 또 보내면 중복이 된다.
    //   응답의 `autoCanceledDetails` 는 그대로 받는다 — 아래 캐시 무효화가
    //   그 값을 쓴다(구버전 클라이언트 호환을 위해 서버 응답도 유지).

    debugPrint('✅ 확정 완료 + ${canceledDetails.length}건 AUTO_CANCEL');
    return affectedTOIds.toList();
  }

  // [R7-5] 파생 카운터를 클라이언트에서 증감하던 helper 를 제거했다.
  //
  //   _incrementTOPending / _incrementTOConfirmed / _decrementTOConfirmed.
  //   세 helper 는 totalPending·totalConfirmed 와 슬롯 합계만 쓸 수 있었고
  //   업무 단위 workDetailCounts 는 rules 가 막아 손대지 못했다. 그래서
  //   쓰는 쪽마다 절반만 맞는 상태를 남겼다.
  //
  //   이제 파생 집계를 정하는 곳은 서버뿐이다 — 각 전이의 권위 command,
  //   그리고 드문 경로에서는 callableRecalculateTOStats 전량 재집계.
  //   같은 판단을 두 군데서 하지 않기 위해 여기 남겨 두지 않는다.

  // ───────────────────────────────────────────────────────
  // 슬롯 상태 재계산
  // ───────────────────────────────────────────────────────

  /// 확정 인원 변경 후 슬롯 status('open'↔'full') 재계산
  /// CLOSED 슬롯은 건드리지 않음
  ///
  /// [특이사항] CF syncTOStats도 동일한 슬롯 status를 count() 기반으로 덮어씀(이중 갱신).
  ///   이 함수는 CF 실행 전까지 즉각 UI 반영을 위한 낙관적 업데이트.
  ///   최종 status는 CF가 교정하므로 이 함수의 실패(catch)는 데이터 무결성에 영향 없음.
  Future<void> _recalculateSlotStatus(String toId, String slotId) async {
    final slotRef = _firestore
        .collection('tos').doc(toId)
        .collection('slots').doc(slotId);
    try {
      await _firestore.runTransaction((tx) async {
        final snap = await tx.get(slotRef);
        if (!snap.exists) return;
        final data = snap.data()!;
        // isManualClosed 가드 추가 — updateSlotStats와 일관성 유지
        if (data['status'] == 'closed' || data['isManualClosed'] == true) return;
        final confirmed = (data['confirmedCount'] as num?)?.toInt() ?? 0;
        final workDetails = data['workDetails'] as List? ?? [];
        final totalRequired = workDetails.fold<int>(
          0, (acc, d) => acc + (((d as Map<String, dynamic>)['requiredCount'] as num?)?.toInt() ?? 0));
        if (totalRequired <= 0) return;
        final newStatus = confirmed >= totalRequired ? 'full' : 'open';
        if (data['status'] != newStatus) {
          tx.update(slotRef, {'status': newStatus});
        }
      });
    } catch (e) {
      debugPrint('⚠️ 슬롯 상태 재계산 실패 ($slotId): $e');
    }
  }

  // ───────────────────────────────────────────────────────
  // 연관 데이터 정리
  // ───────────────────────────────────────────────────────

  /// 지원서 취소/퇴사 시 연관 데이터(신분증요청, 스케줄변경, 출근기록) 일괄 정리
  ///
  /// [businessId] 유무에 따라 Firestore 보안 규칙 경로가 달라짐:
  ///   null → USER 경로: `targetUserId == uid` 필터 사용
  ///          (근무자 자기 취소: cancelApplication, cancelConfirmedApplication isAdminCancel=false)
  ///   non-null → ADMIN 경로: `requesterBusinessId == businessId` 필터 사용
  ///          (관리자 취소: cancelConfirmedApplication isAdminCancel=true)
  ///
  // callableCleanupApplicationData CF 이전 완료
  // Admin SDK로 idCardAccessRequests·schedule_change_requests·attendance 일괄 정리.
  // USER list 직접 쿼리 불필요 → schedule_change_requests·idCardAccessRequests USER list 규칙 차단 가능.
  Future<void> _cleanupApplicationRelatedData({
    required String applicationId,
    required String uid,   // CF 내부에서 application.uid로 서버 검증 — 이 값은 미사용
    String? businessId,    // CF 내부에서 callerUid 권한 검증 — 이 값은 미사용
    WriteBatch? batch,     // CF는 자체 배치 사용 — 이 값은 미사용
  }) async {
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableCleanupApplicationData, {'applicationId': applicationId});
    } catch (e) {
      debugPrint('❌ 연관 데이터 정리 실패: $e');
      if (batch != null) rethrow;
    }
  }

  // ───────────────────────────────────────────────────────
  // 알림 헬퍼
  // ───────────────────────────────────────────────────────

  // _sendNewApplicationNotification 제거 — callableApplyToTO CF 내부 Admin SDK로 이전
  // 이유: 지원자는 members 서브컬렉션 비소속 → createNotification CF 차단이었으나
  //        근본 해결책은 서버사이드 발송으로 전환함

  Future<void> _sendApplicationCanceledNotification({
    required String businessId,
    required String applicantUid,
    required String workType,
    required DateTime workDate,
    required String applicationId,
    required String toId,
    required String workDetailId,
  }) async {
    try {
      // 두 쿼리 독립적 — 동시에 시작
      final bizFuture = _firestore.collection('businesses').doc(businessId).get();
      final userFuture = _firestore.collection('users').doc(applicantUid).get();

      final businessDoc = await bizFuture;
      if (!businessDoc.exists) return;
      final adminIds = List<String>.from(businessDoc.data()?['adminIds'] as List? ?? []);
      if (adminIds.isEmpty) {
        final fallback = businessDoc.data()?['ownerId'] as String?;
        if (fallback != null && fallback.isNotEmpty) adminIds.add(fallback);
      }
      if (adminIds.isEmpty) return;
      final userDoc = await userFuture;
      final applicantName = userDoc.data()?['name'] as String? ?? '지원자';
      await Future.wait(adminIds.map((adminUid) => createNotification(
        NotificationModel.createApplicationCanceled(
          userId: adminUid,
          applicantName: applicantName,
          workType: workType,
          workDate: workDate,
          applicationId: applicationId,
          businessId: businessId,
          toId: toId,
          workDetailId: workDetailId,
        ),
      )));
    } catch (e) {
      debugPrint('⚠️ 지원 취소 알림 전송 실패: $e');
    }
  }

  // [R7-APPLICATION-LIFECYCLE.1E] `_sendApplicationAutoCanceledNotification`
  //   을 지웠다. 일정 겹침으로 접힌 지원의 알림은 서버 좌석 계약이 취소와
  //   같은 트랜잭션에서 만든다 — 관리자 기기가 그 계약의 주인이면 입구마다
  //   결과가 달라지고, 다른 사업장 건은 권한 때문에 아예 발송되지 않았다.

  /// 특정 필드만 업데이트
  /// 화이트리스트 필드만 허용 — 임의 필드 덮어쓰기 차단
  static const _updateApplicationAllowedFields = {
    'isStarred',
    'renewalDecision',
    'terminationCompletionNotifiedAt',
  };

  Future<void> updateApplicationFields(
    String applicationId,
    Map<String, dynamic> fields,
  ) async {
    final invalid = fields.keys.where((k) => !_updateApplicationAllowedFields.contains(k)).toList();
    if (invalid.isNotEmpty) {
      throw Exception('[updateApplicationFields] 허용되지 않은 필드: $invalid');
    }
    await _firestore.collection('applications').doc(applicationId).update(fields);
  }

  // [RENEWAL-PROPOSAL-COMMITMENT] `createRenewedApplication` 은 삭제됐다.
  //
  //   그 메서드는 관리자 혼자 새 계약(CONTRACT_PENDING)을 만들었다.
  //   그런데 그 상태는 좌석이 있고 출근할 수 있고 결근 대상이 되는
  //   상태다 — 근로자는 아직 아무 말도 하지 않았는데.
  //
  //   이제 관리자는 `createRenewalProposal` 로 **제안**만 하고, 약속은
  //   근로자가 `acceptRenewalProposal` 로 수락할 때 성립한다.
  //   서버의 옛 callable 은 남아 있되 거절한다 — 구버전 앱이 조용히
  //   우회하는 것보다 이유를 말해 주는 편이 낫다.

  // ── [RENEWAL-PROPOSAL-COMMITMENT] 연장 제안 ────────────────────────
  //
  //   `createRenewedApplication` 은 관리자 혼자 새 계약을 만들었다.
  //   이제 관리자는 **제안**만 하고, 약속은 근로자가 수락할 때 성립한다.

  Future<String> createRenewalProposal({
    required String oldApplicationId,
    required DateTime effectiveStart,
    required DateTime effectiveEnd,
    String? supersedeProposalId,
  }) async {
    NetworkChecker.instance.assertOnline('연장 제안 중 네트워크 연결이 필요합니다.');
    try {
      final r = await ApiTransport.instance.callRaw(ApiFns.callableCreateRenewalProposal, {
        'oldApplicationId': oldApplicationId,
        'effectiveStartMs': effectiveStart.millisecondsSinceEpoch,
        'effectiveEndMs': effectiveEnd.millisecondsSinceEpoch,
        if (supersedeProposalId != null)
          'supersedeProposalId': supersedeProposalId,
      });
      final data = (r as Map<dynamic, dynamic>?) ?? {};
      final id = data['proposalId'] as String? ?? '';
      if (id.isEmpty) throw Exception('연장 제안 응답에 제안 ID가 없습니다.');
      return id;
    } on FirebaseFunctionsException catch (e) {
      throw Exception(e.message ?? '연장 제안 중 오류가 발생했습니다.');
    }
  }

  /// 관리자: 이 사업장에서 응답을 기다리는 제안.
  ///
  /// 실패를 "제안 없음"으로 바꾸지 않는다 — 그러면 이미 보낸 제안을
  /// 관리자가 또 보내게 된다.
  Future<List<RenewalProposalModel>> getPendingRenewalProposals(
      String businessId) async {
    final r = await AlfitApi.instance.contract.getRenewalProposalsByBiz({
      'businessId': businessId,
    });
    return ((r['proposals'] as List?) ?? [])
        .whereType<Map>()
        .map((m) {
          final raw = _cfHydrate(Map<String, dynamic>.from(m));
          final id = raw.remove('id') as String? ?? '';
          return RenewalProposalModel.tryFromMap(raw, id);
        })
        .whereType<RenewalProposalModel>()
        .toList();
  }

  /// 근로자: 내가 응답해야 할 제안.
  Future<List<RenewalProposalModel>> getMyRenewalProposals() async {
    final r = await AlfitApi.instance.contract.getMyRenewalProposals({});
    return _parseMyRenewalProposals(r);
  }

  /// 근로자 수락 — 여기서 약속이 성립한다.
  Future<String> acceptRenewalProposal(String proposalId) async {
    NetworkChecker.instance.assertOnline('연장 수락 중 네트워크 연결이 필요합니다.');
    GlobalLoadingController.show('연장 수락 중...');
    try {
      final r = await ApiTransport.instance.callRaw(ApiFns.callableAcceptRenewalProposal, {'proposalId': proposalId});
      final data = (r as Map<dynamic, dynamic>?) ?? {};
      return data['newApplicationId'] as String? ?? '';
    } on FirebaseFunctionsException catch (e) {
      throw Exception(e.message ?? '연장 수락 중 오류가 발생했습니다.');
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 근로자 거절 — 해지도 퇴사도 아니다. 기존 계약은 종료일까지 유지된다.
  Future<void> declineRenewalProposal(String proposalId) async {
    NetworkChecker.instance.assertOnline('연장 거절 중 네트워크 연결이 필요합니다.');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableDeclineRenewalProposal, {'proposalId': proposalId});
    } on FirebaseFunctionsException catch (e) {
      throw Exception(e.message ?? '연장 거절 중 오류가 발생했습니다.');
    }
  }

  /// statusHistory 배열에 새 항목 추가 후 최근 20개만 유지
  /// arrayUnion 대신 사용 — 문서 크기 폭증 방지
  List<Map<String, dynamic>> _appendHistory(
    Map<String, dynamic> appData,
    Map<String, dynamic> newEntry,
  ) {
    final raw = appData['statusHistory'] as List? ?? [];
    final history = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    history.add(newEntry);
    if (history.length > 20) {
      return history.sublist(history.length - 20);
    }
    return history;
  }
}
