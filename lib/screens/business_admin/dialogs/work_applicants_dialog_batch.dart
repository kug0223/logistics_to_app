part of 'work_applicants_dialog.dart';

// 업무별 지원자 대화상자 — 일괄 확정·계약 미리보기·계약 일괄/단건 작성·일괄 거절·통계 갱신. work_applicants_dialog.dart 에서 나눔(동작 동일).
extension _WorkApplicantsBatch on _WorkApplicantsDialogState {
  /// 일괄 승인 (계약서 생성 + 인감 날인 + 근무자 발송)
  Future<void> _batchApprove() async {
    if (_selectedIds.isEmpty || _isProcessing) return;
    // 일괄 승인은 canManageTo 권한 필요
    if (!_canManageTo()) {
      ToastHelper.showWarning('지원서 처리 권한이 없습니다.');
      return;
    }
    // batch approve = 승인+계약 통합 → canManageContract도 필요.
    // mutation(CONFIRMED 변경) 전에 차단하여 CONFIRMED→PENDING 롤백 사이클 방지.
    if (!_canManageContract()) {
      ToastHelper.showWarning('계약서 관리 권한이 없습니다.');
      return;
    }

    // 인원 체크 (일괄 승인은 단일 업무 모드에서만 실행됨)
    // 단건 승인과 같은 관문을 쓴다.
    final bulkBlockReason =
        _capacityBlockReason(widget.work, _selectedIds.length);
    if (bulkBlockReason != null) {
      ToastHelper.showWarning(bulkBlockReason);
      return;
    }

    // 첫 번째 await 전에 가드 설정 — 템플릿 선택 다이얼로그가 열려 있는 동안 중복 탭 차단
    setState(() => _isProcessing = true);

    // 1. 계약서 템플릿 선택
    final businessId = widget.toItem.to.businessId;
    final templatePick = await ContractTemplateSelectorDialog.pick(context, businessId: businessId);
    final articles = templatePick?.articles;
    if (articles == null) {
      if (mounted) setState(() => _isProcessing = false);
      return;
    }
    if (!mounted) return;

    // 2. 사업장 정보 + 인감 로드
    // seal은 _resolveEmployerSeal로 조회 — SUB_ADMIN은 owner seal 사용
    late BusinessModel business;
    const String? sealBase64 = null;
    const String sealType = 'stamp';
    bool continueToProcess = false;

    try {
      final b = await _firestoreService.getBusinessByIdOrThrow(businessId); // [R6 J14] 못 읽음은 던진다(null = 사업장 문서 없음만) — catch 가 오류 안내
      if (b == null) {
        if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
        return;
      }
      business = b;
      final sealReady = await _employerSealReady(business);
      if (sealReady != true) {
        if (!mounted) return;
        if (sealReady == null) {
          ToastHelper.showError('사업주 날인 상태를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.');
        } else {
          await _showSealMissingDialog(isBatchApprove: true);
        }
        return;
      }
      continueToProcess = true;
    } catch (e) {
      debugPrint('❌ [_batchApprove] 사업장 정보 조회 실패: $e');
      if (mounted) ToastHelper.showError('사업장 정보를 불러오는 중 오류가 발생했습니다');
    } finally {
      // 실제 일괄 처리로 이어지는 경우 _isProcessing을 유지, 아니면 복원
      if (!continueToProcess && mounted) setState(() => _isProcessing = false);
    }

    if (!mounted) return;

    // 3. 처리 대상 확정 → 그중 첫 건으로 미리보기 계약서 생성
    //
    //   [BULK-DISPATCH] 대상 수집을 미리보기 **앞**으로 옮겼다. 두 가지 때문이다.
    //     · 미리보기가 약속하는 건수와 실제로 시도하는 건수가 같아진다.
    //       (전에는 `_selectedIds.length` 를 보여 주고, 지원자 정보를 못 읽은
    //        건은 조용히 빠진 채 "일부 실패"로 끝났다)
    //     · 첫 선택 건의 지원자 정보가 없으면 **나머지 멀쩡한 선택까지**
    //       전부 중단됐다. 이제 시도 가능한 것 중 첫 건을 쓴다.
    final toProcess = <Map<String, dynamic>>[];
    for (final appId in _selectedIds.toList()) {
      final item = _applicants.firstWhere(
        (i) => (i['application'] as ApplicationModel).id == appId,
        orElse: () => <String, dynamic>{},
      );
      if (item.isNotEmpty && item['user'] != null) toProcess.add(item);
    }
    final skippedCount = _selectedIds.length - toProcess.length;
    if (toProcess.isEmpty) {
      ToastHelper.showWarning('선택한 $skippedCount건의 지원자 정보를 불러오지 못했습니다. '
          '목록을 새로고침한 뒤 다시 시도해주세요.');
      if (mounted) setState(() => _isProcessing = false);
      return;
    }

    final firstItem = toProcess.first;
    final firstApp = firstItem['application'] as ApplicationModel;
    final firstUser = firstItem['user'] as UserModel;
    final firstWorkDetail = widget.work ?? _getWorkForApp(firstApp);
    if (firstWorkDetail == null) {
      ToastHelper.showError('업무 정보를 찾을 수 없습니다');
      if (mounted) setState(() => _isProcessing = false);
      return;
    }

    setState(() => _isProcessing = true);
    late EmploymentContractModel previewContract;
    try {
      // buildPreviewContract: 번들 탐색 없이 항상 isNewUnsaved=true 반환 → Firestore 미저장
      previewContract = await ContractService().buildPreviewContract(
        application: firstApp,
        business: business,
        worker: firstUser,
        workDetail: firstWorkDetail,
        articles: articles,
      );
    } catch (e) {
      if (mounted) ToastHelper.showError('계약서 미리보기 생성에 실패했습니다');
      return;
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }

    if (!mounted) return;

    // 4. 미리보기 다이얼로그
    final confirmed = await _showBatchContractPreview(
      contract: previewContract,
      sealBase64: sealBase64,
      sealType: sealType,
      count: toProcess.length,
    );
    if (confirmed != true || !mounted) return;

    // 5. 일괄 처리
    setState(() => _isProcessing = true);
    try {
      final userProvider = context.read<UserProvider>();
      final adminUID = userProvider.currentUser?.uid;
  
      // 처리 대상(`toProcess`)·시도 못 한 수(`skippedCount`)는 미리보기 전에
      //   이미 확정했다 — 관리자가 승인한 건수와 같은 집합으로 돌린다.

      // 실패로 **보이는** 결과를 원장에 물어 확정한다.
      //
      //   불변식: **계약이 있거나 있는지 확인할 수 없으면 되돌리지 않는다.**
      //
      //   오류 코드는 어디까지 처리됐는지 말해 주지 않는다. 서버는 트랜잭션
      //   커밋 뒤로는 던지지 않지만(알림 실패는 CF 안에서 삼킨다), 전송 계층과
      //   클라이언트 파싱은 **커밋 뒤에도** 던질 수 있다. 그래서 코드로 추측하지
      //   않고 그 지원서 하나의 원장을 본다.
      //
      // ─────────────────────────────────────────────────────────────────
      // [ROLLBACK-ATOMICITY] **확정 롤백은 더 이상 하지 않는다.**
      //
      //   원장을 읽고 쓰기까지의 틈에 다른 관리자가 계약을 발행할 수 있다.
      //   그러면 예전 코드는 그 **정상 계약을 void 하고** 지원서를 PENDING 으로
      //   되돌렸다(실측 재현: scripts/rbatom-rollback-race.js RA-A/M1).
      //
      //   그 틈을 닫을 수 있는지 세 모델로 실측했다.
      //     · 지원서 문서만 트랜잭션 → 계약은 **다른 컬렉션의 새 문서**라
      //       충돌로 잡히지 않는다. 게다가 클라이언트 SDK 트랜잭션은
      //       쿼리를 읽을 수 없어 "계약이 없다"를 트랜잭션 안에서 물을 수도 없다.
      //     · 서버 트랜잭션 안에서 원장을 질의 → 읽을 때 **없던** 문서는
      //       phantom 이라 잡히지 않는다.
      //     · 발행과 롤백이 지원서 표식을 공유 → 가능해 보이지만, 그 안전성은
      //       프로덕션 Firestore 트랜잭션 의미론에 달려 있고 격리 에뮬레이터는
      //       충돌 감지 자체를 하지 않아(RA-X0) **입증할 수 없다.**
      //
      //   입증되지 않은 안전성에 기대어 남의 계약을 void 할 수는 없다. 쓰기를
      //   하지 않으면 그 위험은 **의미론과 무관하게 0** 이다. 그래서 좌석을
      //   유지하고 관리자에게 재발송을 요구한다(`needsReissue`).
      //   확정이 남으니 겹침 자동취소(B)도 올바른 결과가 되어, 예전
      //   `batchRollbackWithCollateral` 경고가 가리켰던 **복구 불가 2차 피해가
      //   애초에 생기지 않는다.**
      //
      //   되살리는 조건: 계약 발행 CF 가 **같은 트랜잭션에서** 지원서에 표식을
      //   쓰고(설계는 하네스 M4), 그 경쟁이 실제 Firestore 에서 입증될 때.
      // ─────────────────────────────────────────────────────────────────
      //
      //   남은 판단은 **쓰기 없는 분류**다.
      //     ① 원장 조회가 성공했고, 발송된 계약이 없다
      //     ② 지원서를 다시 읽을 수 있다
      //     ③ 이미 PENDING → 확정 전 실패(확인된 실패)
      //     ④ 좌석 보유 상태 그대로 → `needsReissue`
      //     ⑤ 그 밖(취소·노쇼·끝난 관계) → `rejected`
      //   하나라도 확인되지 않으면 `unknown` 으로 남긴다.
      //
      //   `mayRollback: false` 는 **응답을 못 받은** 경우다. 그때 원장이
      //   "없다"고 답해도 좌석 판단으로 넘어가지 않는다 — 그 요청이 아직
      //   서버에서 살아 있을 수 있어서, 읽은 직후에 커밋될 수 있다.
      //   그 경우 원장 조회는 `already` 로 **올려 주는 데만** 쓴다.
      Future<String> settleFailure(String appId, Object err,
          {required bool mayRollback}) async {
        final probe = await ContractService()
            .probeIssuedContract(appId, businessId: businessId);
        if (probe == ContractLedgerProbe.issued) {
          debugPrint('ℹ️ [$appId] 실패로 보였지만 계약이 원장에 있다 — 롤백 금지: $err');
          return 'already';
        }
        if (probe == ContractLedgerProbe.unknown) {
          debugPrint('⚠️ [$appId] 원장 확인 불가 — 롤백 금지: $err');
          return 'unknown';
        }
        if (!mayRollback) {
          debugPrint('⚠️ [$appId] 응답 미수신 — 원장에 없지만 진행 중일 수 있어 롤백 금지');
          return 'unknown';
        }

        // ② 지원서 재조회 — 읽기 실패를 "되돌려도 된다"로 바꾸지 않는다.
        final DocumentSnapshot<Map<String, dynamic>> appSnap;
        try {
          appSnap = await WorkApplicantsReads.applicationFromServer(appId);
        } catch (readErr) {
          debugPrint('⚠️ [$appId] 지원서 재조회 실패 — 롤백 금지: $readErr');
          return 'unknown';
        }
        if (!appSnap.exists) {
          debugPrint('⚠️ [$appId] 지원서가 없다 — 되돌릴 대상이 없다: $err');
          return 'unknown';
        }
        final appData = appSnap.data() ?? const <String, dynamic>{};

        // ③-0 이미 PENDING 이면 **되돌릴 것이 없다.**
        //   확정 자체가 실패한 경우가 여기다 — 쓸 필요도 없고, 이것은
        //   계약도 없고 좌석도 안 잡힌 **확인된 실패**다.
        if ((appData['status'] as String?) == AppStatus.pending) {
          debugPrint('❌ [$appId] 확정 전 실패 — 되돌릴 것이 없다: $err');
          return 'failed';
        }

        // ⑤ 다른 요청·사람이 뒤이어 바꿨는가.
        //
        //   확정은 `callableConfirmApplication` 이 하고, 그 CF 가 쓰는 값은
        //   **`CONTRACT_PENDING`** 이다(`CONFIRMED` 가 아니다 — 여기를
        //   `CONFIRMED` 로만 적으면 정상 경로가 전부 이 분기로 떨어진다).
        //   둘 다 "좌석 보유·계약 미발송"을 뜻하므로 서버의 좌석 집합
        //   (CONFIRMED_STATUSES)과 같은 한 벌을 쓴다.
        //   CANCELED·NO_SHOW·REJECTED·EXPIRED, 그리고 누군가 이미 PENDING 으로
        //   되돌린 경우는 모두 여기서 걸러진다.
        final nowStatus = appData['status'] as String?;
        if (nowStatus == null ||
            !AppStatus.confirmedStatuses.contains(nowStatus)) {
          debugPrint('⚠️ [$appId] 후속 변경 감지 (status=$nowStatus): $err');
          return 'rejected';
        }
        // 좌석 반납·해지·퇴사로 끝난 관계도 "건드리지 않는다"에 해당한다.
        //    CF 의 발송 대상 판정(srvNeedsContractIssue)과 같은 필드를 본다.
        const endedStatuses = {'APPROVED', 'AUTO_APPROVED'};
        if (appData['staffingReleasedAt'] != null ||
            endedStatuses.contains(appData['terminationStatus'] as String?) ||
            endedStatuses.contains(appData['resignStatus'] as String?)) {
          debugPrint('⚠️ [$appId] 끝난 관계 — 건드리지 않는다: $err');
          return 'rejected';
        }

        // ④ 좌석은 유효하고 계약만 없다. **쓰지 않는다.**
        //   확정을 그대로 두고 관리자에게 재발송을 요구한다.
        debugPrint('❌ [$appId] 확정 유지 + 계약 미발송 — 재발송 필요: $err');
        return 'needsReissue';
      }

      // 단건 처리 함수
      //   'sent' | 'already' | 'needsReissue' | 'rejected' | 'unknown' | 'failed'
      Future<String> processOne(Map<String, dynamic> item) async {
        final app = item['application'] as ApplicationModel;
        final user = item['user'] as UserModel;
        final appId = app.id;
        final appWorkDetail = widget.work ?? _getWorkForApp(app);
        if (appWorkDetail == null) return 'failed';
        try {
          final affectedTOIds = await _firestoreService.updateApplicationStatus(
            applicationId: appId,
            // [CONFIRM-BUSINESSID] 확정 CF 는 businessId 가 없으면 invalid-argument 로
            //   거절한다 — 이 일괄 경로는 그래서 한 건도 확정하지 못했다.
            //   지원서 자신의 사업장을 보낸다(같은 창의 개별 확정과 같은 값).
            businessId: app.businessId,
            status: AppStatus.confirmed,
            confirmedBy: adminUID,
          );
          if (affectedTOIds.isNotEmpty) {
            // 확정 시 겹치는 B 지원서가 AUTO_CANCELED 된다.
            // [ROLLBACK-ATOMICITY] 예전에는 이 사실을 "롤백 시 B 는 복구
            //   불가"라는 경고로 이어 붙였다. 이제 확정을 되돌리지 않으므로
            //   B 의 자동취소는 **옳은 결과**다 — 경고할 일이 아니다.
            _affectedOtherTOIds.addAll(affectedTOIds);
          }
          // updateApplicationStatus 완료 후 Firestore에는 computedWorkEndDate가
          // 저장되지만 로컬 app 객체는 구버전이라 workEndDate가 null일 수 있음.
          // 서버에서 최신 데이터를 재조회해 contractEnd 공백 발급 버그를 방지.
          final freshAppDoc = await WorkApplicantsReads.applicationFromServer(appId);
          // 승인 처리 직후 문서가 삭제된 경쟁 상태 방어 (catch(itemErr)로 롤백됨)
          if (!freshAppDoc.exists) throw Exception('지원서를 찾을 수 없습니다');
          // fromMap → tryFromFirestore: 파싱 실패 시 크래시 대신 명시적 예외
          final freshApp = ApplicationModel.tryFromFirestore(freshAppDoc) ??
              (throw Exception('승인 후 지원서 파싱 실패'));
          final contract = await ContractService().findOrCreateContract(
            application: freshApp,
            business: business,
            worker: user,
            workDetail: appWorkDetail,
            articles: articles,
            templateId: templatePick?.templateId, // [DEFECT1-TEMPLATE]
          );
          await ContractService().saveEmployerSignature(
            contract: contract,
          );
          return 'sent';
        } on FirebaseFunctionsException catch (e) {
          // [BULK-DISPATCH] "이미 발송된 근무"는 **실패가 아니다.**
          //
          //   예전에는 이것도 아래 catch 로 떨어져 확정을 PENDING 으로
          //   되돌렸다. 계약서는 서버에 멀쩡히 살아 있는데 지원서만 PENDING 이
          //   되어 **계약과 지원서 상태가 어긋난다.** 관리자에게도 "실패"로
          //   보여 다시 누르게 만들고, 눌러도 또 같은 결과다.
          //   day_applicants_dialog 는 이미 이렇게 구별하고 있었다.
          if (e.code == ApiCode.alreadyExists) {
            debugPrint('ℹ️ [$appId] 이미 발송된 근무 — 중복 발송 차단됨');
            return 'already';
          }
          // [BULK-DISPATCH] 응답을 못 받은 것은 **실패가 아니다.**
          //
          //   타임아웃·연결 끊김에서는 서버가 계약서를 이미 썼는지 알 수 없다.
          //   여기서 PENDING 으로 되돌리면, 커밋됐을 때 근로자는 **지원서가
          //   PENDING 인 계약서에 서명하게 된다.** 확정 상태를 그대로 두는 쪽이
          //   복구 가능하다 — 계약서가 없으면 `계약 미작성 확정자`로 보이고
          //   관리자가 다시 보내면 되고, 있으면 그대로 맞는 상태다.
          if (_indeterminateCfCodes.contains(e.code)) {
            debugPrint('⚠️ [$appId] 처리 여부 확인 불가 (${e.code})');
            // 원장을 한 번 본다. 단 **올려 주는 데만**
            //   쓴다 — 계약이 보이면 `already`, 아니면 그대로 `unknown`.
            //   되돌리지는 않는다(요청이 아직 진행 중일 수 있다).
            return settleFailure(appId, e, mayRollback: false);
          }
          // 오류 코드 하나로 결과를 정하지 않는다.
          //   원장에 물어본 뒤 분류한다 — 위 settleFailure.
          return settleFailure(appId, e, mayRollback: true);
        } catch (itemErr) {
          // **커밋 뒤에 터지는 예외도 여기로 온다.**
          //   예: CF 응답을 다 받고 나서 `saveEmployerSignature` 가 응답 모양을
          //   검사하다 던지는 경우. 계약은 이미 저장됐는데 예외 하나만 보고
          //   되돌리면 지원서와 계약이 어긋난다. 그래서 원장을 본다.
          return settleFailure(appId, itemErr, mayRollback: true);
        }
      }

      // 5개씩 배치 병렬 처리 (Firebase rate limit 고려)
      const batchSize = 5;
      int successCount = 0;
      int alreadyCount = 0;
      int unknownCount = 0;
      int reissueCount = 0;
      int rejectedCount = 0;
      for (var i = 0; i < toProcess.length; i += batchSize) {
        final batch = toProcess.sublist(i, min(i + batchSize, toProcess.length));
        final results = await Future.wait(batch.map(processOne));
        successCount += results.where((r) => r == 'sent').length;
        alreadyCount += results.where((r) => r == 'already').length;
        unknownCount += results.where((r) => r == 'unknown').length;
        reissueCount += results.where((r) => r == 'needsReissue').length;
        rejectedCount += results.where((r) => r == 'rejected').length;
      }
      if (!mounted) return;

      // [BULK-DISPATCH] 단위는 **건**이다 — 선택은 지원서 단위라서 같은
      //   근로자의 다른 날짜가 여러 건으로 잡힌다. "명"으로 적으면 사람 수로
      //   읽힌다(같은 사람의 3일이 "3명"이 됐다).
      //   기준도 `toProcess.length` 로 맞춘다 — `_selectedIds` 에는 사용자
      //   정보를 못 읽어 처리에서 빠진 것도 들어 있어 항상 실패처럼 보였다.
      final failedCount = toProcess.length -
          successCount - alreadyCount - unknownCount -
          reissueCount - rejectedCount;
      // [ROLLBACK-ATOMICITY] 네 가지를 서로 다른 문장으로 말한다.
      //   섞으면 관리자가 할 일을 못 고른다 — 재발송할 건, 확인할 건,
      //   손대지 않은 건, 시도조차 못 한 건은 각자 다른 행동을 부른다.
      final skippedMsg = skippedCount > 0
          ? '\n$skippedCount건은 지원자 정보를 불러오지 못해 시도하지 못했습니다.'
          : '';
      final unknownMsg = unknownCount > 0
          ? '\n$unknownCount건은 처리 여부를 확인하지 못했습니다. 목록에서 계약 상태를 확인해주세요.'
          : '';
      final reissueMsg = reissueCount > 0
          ? '\n$reissueCount건은 확정은 유지됐고 계약서만 발송되지 않았습니다. '
              '계약서 미작성 목록에서 다시 발송해주세요.'
          : '';
      final rejectedMsg = rejectedCount > 0
          ? '\n$rejectedCount건은 그 사이 다른 변경이 있어 건드리지 않았습니다.'
          : '';
      final tailMsg = '$reissueMsg$rejectedMsg$unknownMsg$skippedMsg';
      if (failedCount > 0) {
        ToastHelper.showWarning(
            '$successCount/${toProcess.length}건 계약서 발송 완료. '
            '실패한 $failedCount건은 다시 시도해주세요.$tailMsg');
      } else if (tailMsg.isNotEmpty) {
        // 시도한 것은 전부 됐더라도 **전부는 아니다** — 성공으로 끝내지 않는다.
        ToastHelper.showWarning('$successCount건 계약서 발송 완료.'
            '${alreadyCount > 0 ? ' ($alreadyCount건은 이미 발송된 근무)' : ''}'
            '$tailMsg');
      } else if (alreadyCount > 0) {
        ToastHelper.showSuccess(successCount > 0
            ? '$successCount건 계약서를 발송했습니다 ($alreadyCount건은 이미 발송된 근무)'
            : '$alreadyCount건은 이미 계약서가 발송된 근무예요');
      } else {
        ToastHelper.showSuccess('${toProcess.length}건 계약서를 발송했습니다');
      }
      _selectedIds.clear();
      if (mounted) setState(() { _isBatchMode = false; _selectAll = false; });
      await _loadApplicants();
      await _updateLocalStats();
      if (!mounted) return;

      for (var toId in _affectedOtherTOIds) {
        _firestoreService.clearCache(toId: toId);
      }
    } catch (e) {
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '처리 중 오류가 발생했습니다'));
      debugPrint('❌ 일괄 계약 발송 실패: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 일괄 계약서 미리보기 다이얼로그
  Future<bool?> _showBatchContractPreview({
    required EmploymentContractModel contract,
    required String? sealBase64,
    String sealType = 'stamp',
    required int count,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Column(
          children: [
            // 헤더
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
              decoration: BoxDecoration(
                color: Theme.of(ctx).primaryColor,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.description_outlined, color: AppColors.textOnDark, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '근로계약서 미리보기',
                      style: ResponsiveHelper.subtitleStyle(ctx).copyWith(color: AppColors.textOnDark, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    icon: const Icon(Icons.close, color: AppColors.textOnDark, size: 20),
                  ),
                ],
              ),
            ),
            // 안내 배너
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              color: AppColors.grey100,
              child: Text(
                // [BULK-DISPATCH] 한 근무일 = 한 계약 = 한 장이다.
                //   "N명에게"는 사람 수로 읽혀서, 같은 사람의 3일을 고른
                //   관리자가 3명에게 보내는 줄 알았다.
                '아래 조건으로 선택한 $count건의 근무에 계약서가 발송됩니다.\n'
                '근무일마다 계약서가 1장씩 따로 만들어집니다.\n'
                '이름·생년월일 등 개인정보는 각 근무자별로 적용됩니다.',
                style: ResponsiveHelper.smallStyle(ctx, color: AppColors.textPrimary),
                textAlign: TextAlign.center,
              ),
            ),
            // 계약서 본문
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ContractTemplateWidget(
                  snapshot: contract.snapshot,
                  contractDate: contract.createdAt,
                  slots: contract.slots,
                  articles: contract.articles,
                  // [R8P6-SIG-CUTOVER] 서명 이미지는 열 때마다 서버가 권한을
                  //   보고 15분 링크를 낸다 — 계약과 역할만 넘긴다.
                  contractId: contract.id,
                  hasEmployerSignature: contract.hasEmployerSignature,
                  hasWorkerSignature: contract.hasWorkerSignature,
                  employerSealBase64: sealBase64,
                  employerSealType: sealType,
                ),
              ),
            ),
            // 하단 버튼
            Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              decoration: BoxDecoration(
                color: AppColors.surface,
                boxShadow: [
                  BoxShadow(
                    color: AppColors.shadow06,
                    blurRadius: 8,
                    offset: const Offset(0, -2),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('취소'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text('$count건 발송'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 확정자 계약서 일괄작성 (이미 확정된 상태 → 상태 변경 없이 계약서만 생성)
  Future<void> _batchCreateContractsForConfirmed() async {
    if (_isContractBatchProcessing) return;
    setState(() => _isContractBatchProcessing = true);
    final businessId = widget.toItem.to.businessId;

    // 1. 템플릿 선택
    final templatePick = await ContractTemplateSelectorDialog.pick(context, businessId: businessId);
    final articles = templatePick?.articles;
    if (articles == null || !mounted) {
      if (mounted) setState(() => _isContractBatchProcessing = false);
      return;
    }

    // 2. 사업장 정보 로드 + 인감 확인
    // seal은 _resolveEmployerSeal로 조회 — SUB_ADMIN은 owner seal 사용
    late BusinessModel business;
    const String? sealBase64 = null;
    const String sealType = 'stamp';
    try {
      final b = await _firestoreService.getBusinessByIdOrThrow(businessId); // [R6 J14] 못 읽음은 던진다(null = 사업장 문서 없음만) — catch 가 오류 안내
      if (b == null) {
        if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
        return;
      }
      business = b;
      final sealReady = await _employerSealReady(business);
      if (sealReady != true) {
        if (!mounted) return;
        if (sealReady == null) {
          ToastHelper.showError('사업주 날인 상태를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.');
        } else {
          await _showSealMissingDialog(isBatchApprove: true);
        }
        setState(() => _isContractBatchProcessing = false);
        return;
      }
    } catch (e) {
      debugPrint('❌ [_batchCreateContractsForConfirmed] 사업장 정보 조회 실패: $e');
      if (mounted) ToastHelper.showError('사업장 정보를 불러오는 중 오류가 발생했습니다');
      return;
    } finally {
      if (mounted) setState(() => _isContractBatchProcessing = false);
    }
    if (!mounted) return;

    // 4. 계약 미작성 확정자 수집
    //   [REISSUE-RECOVERY] 판정은 한 곳(_needsContractIssue)만 쓴다 —
    //   조회 실패를 대상에 넣지 않고, 좌석을 반납한 건도 넣지 않는다.
    final toProcess = _applicants
        .where((item) =>
            _needsContractIssue(item['application'] as ApplicationModel))
        .toList();
    if (toProcess.isEmpty) return;

    // 5. 첫 번째 대상으로 미리보기 생성
    final firstApp = toProcess.first['application'] as ApplicationModel;
    final firstUser = toProcess.first['user'] as UserModel?;
    if (firstUser == null) {
      ToastHelper.showError('지원자 정보를 불러올 수 없습니다');
      return;
    }
    final firstWorkDetail = widget.work ?? _getWorkForApp(firstApp);
    if (firstWorkDetail == null) {
      ToastHelper.showError('업무 정보를 찾을 수 없습니다');
      return;
    }

    setState(() => _isContractBatchProcessing = true);
    late EmploymentContractModel previewContract;
    try {
      previewContract = await ContractService().buildPreviewContract(
        application: firstApp,
        business: business,
        worker: firstUser,
        workDetail: firstWorkDetail,
        articles: articles,
      );
    } catch (e) {
      if (mounted) ToastHelper.showError('계약서 미리보기 생성에 실패했습니다');
      return;
    } finally {
      if (mounted) setState(() => _isContractBatchProcessing = false);
    }
    if (!mounted) return;

    // 6. 미리보기 다이얼로그
    final confirmed = await _showBatchContractPreview(
      contract: previewContract,
      sealBase64: sealBase64,
      sealType: sealType,
      count: toProcess.length,
    );
    if (confirmed != true || !mounted) return;

    // 7. 일괄 계약서 생성 + 날인
    setState(() => _isContractBatchProcessing = true);
    try {
      // [BULK-DISPATCH] 'sent' | 'already' | 'failed' — 세 결과를 구별한다.
      //   `already-exists` 는 서버가 **중복 발송을 막은 것**이고 계약서는 이미
      //   있다. 실패로 적으면 관리자가 눌러도 눌러도 같은 경고를 본다.
      Future<String> processOne(Map<String, dynamic> item) async {
        final app = item['application'] as ApplicationModel;
        final user = item['user'] as UserModel?;
        if (user == null) return 'failed';
        final appWorkDetail = widget.work ?? _getWorkForApp(app);
        if (appWorkDetail == null) return 'failed';
        try {
          final contract = await ContractService().findOrCreateContract(
            application: app,
            business: business,
            worker: user,
            workDetail: appWorkDetail,
            articles: articles,
            templateId: templatePick?.templateId, // [DEFECT1-TEMPLATE]
          );
          await ContractService().saveEmployerSignature(
            contract: contract,
          );
          return 'sent';
        } on FirebaseFunctionsException catch (e) {
          if (e.code == ApiCode.alreadyExists) {
            debugPrint('ℹ️ [${app.id}] 이미 발송된 근무 — 중복 발송 차단됨');
            return 'already';
          }
          debugPrint('❌ [${app.id}] 계약서 발송 실패: $e');
          return 'failed';
        } catch (e) {
          debugPrint('❌ [${app.id}] 계약서 발송 실패: $e');
          return 'failed';
        }
      }

      const batchSize = 5;
      int successCount = 0;
      int alreadyCount = 0;
      final List<Map<String, dynamic>> successItems = [];
      for (var i = 0; i < toProcess.length; i += batchSize) {
        final batch = toProcess.sublist(i, min(i + batchSize, toProcess.length));
        final results = await Future.wait(batch.map(processOne));
        if (!mounted) return;
        for (var j = 0; j < batch.length; j++) {
          if (results[j] == 'sent') {
            successCount++;
            successItems.add(batch[j]);
          } else if (results[j] == 'already') {
            alreadyCount++;
          }
        }
      }

      if (!mounted) return;
      // [BULK-DISPATCH] 단위는 **건**이다 — 한 근무일 = 한 독립 계약이라서
      //   같은 근로자의 3일이 3건으로 잡힌다. "명"으로 적으면 사람 수로 읽힌다.
      final failedCount = toProcess.length - successCount - alreadyCount;
      if (failedCount > 0) {
        ToastHelper.showWarning('$successCount/${toProcess.length}건 계약서 발송 완료. '
            '실패한 $failedCount건은 다시 시도해주세요.');
      } else if (alreadyCount > 0) {
        ToastHelper.showSuccess(successCount > 0
            ? '$successCount건 계약서를 발송했습니다 ($alreadyCount건은 이미 발송된 근무)'
            : '$alreadyCount건은 이미 계약서가 발송된 근무예요');
      } else {
        ToastHelper.showSuccess('${toProcess.length}건 계약서를 발송했습니다');
      }
      if (successCount > 0) {
        _hasChanges = true;
        setState(() {
          for (final item in successItems) {
            final app = item['application'] as ApplicationModel;
            _contractStatusMap = _contractStatusMap.withStatus(app.id, 'pending_worker');
          }
        });
      }
      // 이미 발송된 건은 **현재 상태를 모른다**(근로자가 서명했을 수도 있다).
      //   `pending_worker` 로 추측해 쓰지 않고 서버에서 다시 읽는다.
      if (alreadyCount > 0) {
        _hasChanges = true;
        await _loadApplicants();
      }
    } catch (e) {
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '처리 중 오류가 발생했습니다'));
      debugPrint('❌ 계약서 일괄 발송 실패: $e');
    } finally {
      if (mounted) setState(() => _isContractBatchProcessing = false);
    }
  }

  /// 개별 계약서 작성 (확정자 단건)
  Future<void> _createContractForConfirmedUser(Map<String, dynamic> item) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    final app = item['application'] as ApplicationModel;
    final user = item['user'] as UserModel?;
    if (user == null) {
      if (mounted) setState(() => _isProcessing = false);
      return;
    }
    final businessId = widget.toItem.to.businessId;

    // 1. 템플릿 선택
    final templatePick = await ContractTemplateSelectorDialog.pick(context, businessId: businessId);
    final articles = templatePick?.articles;
    if (articles == null || !mounted) {
      if (mounted) setState(() => _isProcessing = false);
      return;
    }

    // 2. 사업장 정보 로드 + 인감 확인 + 미리보기 생성
    // seal은 _resolveEmployerSeal로 조회 — SUB_ADMIN은 owner seal 사용
    final resolvedWork = widget.work ?? _getWorkForApp(app);
    if (resolvedWork == null) {
      ToastHelper.showError('업무 정보를 찾을 수 없습니다');
      if (mounted) setState(() => _isProcessing = false);
      return;
    }
    const String? sealBase64 = null;
    const String sealType = 'stamp';
    late EmploymentContractModel previewContract;
    try {
      final b = await _firestoreService.getBusinessByIdOrThrow(businessId); // [R6 J14] 못 읽음은 던진다(null = 사업장 문서 없음만) — catch 가 오류 안내
      if (b == null) {
        if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
        return;
      }
      final sealReady = await _employerSealReady(b);
      if (sealReady != true) {
        if (!mounted) return;
        if (sealReady == null) {
          ToastHelper.showError('사업주 날인 상태를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.');
        } else {
          await _showSealMissingDialog(isBatchApprove: false);
        }
        setState(() => _isProcessing = false);
        return;
      }
      previewContract = await ContractService().buildPreviewContract(
        application: app,
        business: b,
        worker: user,
        workDetail: resolvedWork,
        articles: articles,
      );
    } catch (e) {
      if (mounted) ToastHelper.showError('계약서 미리보기 생성에 실패했습니다');
      return;
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
    if (!mounted) return;

    // 4. 미리보기
    final ok = await _showBatchContractPreview(
      contract: previewContract,
      sealBase64: sealBase64,
      sealType: sealType,
      count: 1,
    );
    if (ok != true || !mounted) return;

    // 5. 계약서 생성 + 날인
    setState(() => _isProcessing = true);
    try {
      final b = await _firestoreService.getBusinessByIdOrThrow(businessId); // [R6 J14] 못 읽음은 던진다(null = 사업장 문서 없음만) — catch 가 오류 안내
      if (b == null) {
        if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
        return;
      }
        final contract = await ContractService().findOrCreateContract(
        application: app,
        business: b,
        worker: user,
        workDetail: resolvedWork,
        articles: articles,
        templateId: templatePick?.templateId, // [DEFECT1-TEMPLATE]
      );
      await ContractService().saveEmployerSignature(
        contract: contract,
      );
      if (!mounted) return;
      ToastHelper.showSuccess('계약서가 발송되었습니다');
      _hasChanges = true;
      setState(() => _contractStatusMap = _contractStatusMap.withStatus(app.id, 'pending_worker'));
    } catch (e) {
      if (mounted) ToastHelper.showError('계약서 발송 실패: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 일괄 거절
  Future<void> _batchReject() async {
    if (_selectedIds.isEmpty || _isProcessing) return;
    // 일괄 거절은 canManageTo 권한 필요
    if (!_canManageTo()) {
      ToastHelper.showWarning('지원서 처리 권한이 없습니다.');
      return;
    }
    setState(() => _isProcessing = true);

    final userProvider = context.read<UserProvider>();
    final reason = await DialogHelper.showRejectReasonPicker(
      context,
      title: '일괄 거절',
      // [BULK-DISPATCH] 같은 선택 집합이므로 단위도 같다 — 지원서(근무일) 건수다.
      message: '선택한 ${_selectedIds.length}건의 지원을 거절합니다.\n거절 사유를 선택해주세요.',
    );

    if (reason == null || !mounted) {
      if (mounted) setState(() => _isProcessing = false);
      return;
    }

    try {
      final adminUID = userProvider.currentUser?.uid;
      // 순회 중 컬렉션 변경을 방지하기 위해 복사본으로 순회
      final idsToReject = List<String>.from(_selectedIds);

      // 병렬 거절 처리 — 개별 try-catch로 성공/실패 카운팅
      final rejectResults = await Future.wait(idsToReject.map((appId) async {
        try {
          await _firestoreService.updateApplicationStatus(
            applicationId: appId,
            status: AppStatus.rejected,
            rejectedBy: adminUID,
            message: reason,
          );
          return true;
        } catch (e) {
          debugPrint('❌ [_batchReject] 거절 실패 [$appId]: $e');
          return false;
        }
      }));
      final successCount = rejectResults.where((r) => r).length;
      final failCount = rejectResults.where((r) => !r).length;

      if (!mounted) return;
      if (successCount > 0) {
        final msg = failCount > 0
            ? '$successCount건 거절 완료 ($failCount건 실패)'
            : '$successCount건의 지원을 거절했습니다';
        ToastHelper.showSuccess(msg);
        _selectedIds.clear();
        await _loadApplicants();
        if (!mounted) return;
        await _updateLocalStats();
      } else {
        ToastHelper.showError('거절 처리 중 오류가 발생했습니다');
      }
    } catch (e) {
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '거절 처리 중 오류가 발생했습니다'));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }
  /// 로컬 통계 갱신 (toItem의 workDetailStats + slot 단위 카운트 업데이트)
  /// _loadApplicants 직후 캐시된 _allApplications를 재사용해 이중 fetch 방지
  Future<void> _updateLocalStats({bool markChanged = true}) async {
    // 첫 로드에서는 변경이 아니다 — 부모에게 갱신을 요구하지 않는다.
    if (markChanged) _hasChanges = true;

    // 로컬 재집계는 **과도기 값**이다.
    //
    //   `_allApplications` 는 `callableGetApplicationsByBiz` 의 결과이고
    //   그 callable 은 페이징한다(`hasMore`/`lastDocId`). 즉 이 목록은
    //   부분집합일 수 있다 — 부분집합으로 전체 자리 수를 주장할 수 없다.
    //   서버가 세는 좌석은 정원 가드·반납·자동취소까지 반영한다.
    //
    //   그래서 두 가지를 지킨다.
    //     mutation 직후 → 즉시 반응을 위해 로컬 값을 쓰고 **반드시**
    //                     canonical 재조회를 이어 붙인다.
    //     최초 로드     → 로컬 값을 정원으로 쓰지 않는다. initState 가
    //                     이미 canonical 조회를 시작했고, 여기서
    //                     `applyLocal` 을 부르면 그 응답을 폐기해 버린다.
    final applyToCapacity = markChanged;
    if (applyToCapacity && widget.work != null) {
      // 기다리지 않는다 — 로컬 값으로 이미 화면은 맞다.
      //   microtask 라 아래 `applyLocal` 이 먼저 seq 를 올린 뒤 실행된다.
      Future.microtask(_loadCapacity);
    }

    try {
      final applications = _allApplications;

      final Map<String, Map<String, int>> newStats = {};
      int totalPending = 0;
      int totalConfirmed = 0;

      // [R7-P1-2 DEVICE.1E] 업무 목록은 카드와 같은 순서로 폴백한다.
      //
      //   여기는 `widget.toItem.workDetails` 하나만 봤다. 공고 카드가 단건/
      //   장기용으로 합성해 넘기는 TOItem 은 그 목록이 **비어 있다**. 그래서
      //   이 루프는 한 번도 돌지 않고 `newStats = {}` 가 되었고, 아래에서
      //   그 빈 map 이 `widget.toItem.workDetailStats` 를 **덮어썼다**.
      //
      //   이 함수는 initState 에서 `_loadApplicants` 직후에도 불린다 —
      //   즉 다이얼로그는 열리자마자 자기가 정원을 읽을 map 을 스스로
      //   지우고 있었다. 그것이 `정원 확인 불가` 의 실제 원인이다.
      //   (카드는 다음 build 에서 합성 item 을 새로 만들어 복구되지만,
      //    다이얼로그는 그 한 번의 snapshot 밖에 갖지 못한다)
      final details = widget.toItem.workDetails.isNotEmpty
          ? widget.toItem.workDetails
          : (widget.toItem.slot != null ? const <WorkDetailData>[] : widget.toItem.to.workDetails);

      // [R7-P1-2 DEVICE.1E] 좌석 규칙은 canonical 한 쪽만 쓴다.
      //
      //   여기는 status 만 봤다. `loadTOWorkDetails` 는 이미 반납 좌석과
      //   끝난 장기 약속을 빼고 센다. 같은 화면의 두 집계가 다른 규칙을
      //   쓰면, 확정 처리 한 번에 숫자가 조용히 갈라진다.
      final seatDay = _workApplicantsNow();
      // [R7-P1-2 DEVICE.1E.1] 좌석 규칙은 섹션 분류와 **같은 함수**다.
      bool countsAsSeat(ApplicationModel a) =>
          staffingRelationOf(a, seatDay).isCurrentStaffing;

      for (final work in details) {
        int pending = 0;
        int confirmed = 0;

        for (final app in applications) {
          // [E2-INVITED-SEAT] canonical wdId 를 먼저 본다 — 지원서 소속 판정
          //   (belongsToThisWork)·loadTOWorkDetails 와 같은 순서. 아래는 legacy.
          final bool matches;
          final wdId = app.workDetailId;
          final appWd = app.wdId;
          final workWd = work.wdId;
          if (appWd != null && appWd.isNotEmpty &&
              workWd != null && workWd.isNotEmpty) {
            matches = appWd == workWd;
          } else if (wdId != null && wdId.isNotEmpty) {
            if (wdId == work.id) {
              matches = true;
            } else if (wdId == work.workType) {
              // 레거시: workDetailId = workType만 → 시간으로 추가 확인
              matches = app.startTime == work.startTime &&
                  app.endTime == work.endTime;
            } else {
              matches = false;
            }
          } else {
            matches = app.selectedWorkType == work.workType &&
                app.startTime == work.startTime &&
                app.endTime == work.endTime;
          }
          if (matches && countsAsSeat(app)) {
            // [E2-INVITED-SEAT] `대기` 는 서버 PENDING_STATUSES(PENDING·INVITED).
            //   이 함수는 창이 **처음 열릴 때도** 돌고 그 값을 카드가 공유하는
            //   TOItem 에 덮어쓴다 — PENDING 만 세면 창을 한 번 열었다 닫은 카드가
            //   다음 build 에서 `대기 0` 이 됐다(설치 앱 실측).
            if (AppStatus.seatPendingStatuses.contains(app.status)) pending++;
            if (app.status == AppStatus.confirmed || app.status == AppStatus.contractPending) confirmed++;
          }
        }

        newStats[work.canonicalId] = {'pending': pending, 'confirmed': confirmed};
        totalPending += pending;
        totalConfirmed += confirmed;
      }

      // [R7-P1-2 DEVICE.1E] 아는 값을 **모르는 값으로** 덮지 않는다.
      //   셀 업무가 하나도 없었다면 이 계산은 정원에 대해 아무 말도 하지
      //   못한 것이다. 그때 빈 map 을 쓰면 UNKNOWN 을 만들어 낼 뿐이다.
      if (newStats.isNotEmpty) {
        widget.toItem.workDetailStats = newStats;
        // 슬롯 헤더 숫자도 즉시 갱신
        widget.toItem
            .updateOuterStats(confirmed: totalConfirmed, pending: totalPending);
        // 이 화면의 정원도 같은 값으로 맞추되,
        //   **진행 중이던 canonical 응답을 무효화**한다. 그러지 않으면
        //   mutation 전에 나간 요청이 늦게 도착해 방금 확정한 사람을
        //   지워 버린다. 그 다음 canonical 재조회가 최종 권위를 되돌린다.
        if (applyToCapacity) _capacity.applyLocal(newStats);
      }
    } catch (e) {
      // 실패 시 현재 다이얼로그 목록 기준으로 현재 업무만 업데이트
      // _applicants(필터된 Map 목록) → _allApplications(원본 ApplicationModel 목록) 사용
      // _applicants는 현재 업무(widget.work)로 필터된 결과라 전체 통계가 정확하지 않음
      int pending = 0;
      int confirmed = 0;

      // [R7-P1-2 DEVICE.1E] 폴백도 같은 좌석 규칙을 쓴다.
      final seatDay = _workApplicantsNow();
      for (final app in _allApplications) {
        if (!staffingRelationOf(app, seatDay).isCurrentStaffing) continue;
        if (AppStatus.seatPendingStatuses.contains(app.status)) pending++;
        if (app.status == AppStatus.confirmed || app.status == AppStatus.contractPending) confirmed++;
      }

      widget.toItem.workDetailStats ??= {};
      if (widget.work != null) {
        final entry = {'pending': pending, 'confirmed': confirmed};
        widget.toItem.workDetailStats![widget.work!.canonicalId] = entry;
        if (applyToCapacity) _capacity.applyLocal({widget.work!.canonicalId: entry});
      }
    }
  }
  /// [R7-PRE1A.1] 확인 문구·토스트에서 사람을 가리키는 표기.
  ///
  ///   `김지현(W-014)` — 동명이인이 있는 명단에서 관리자가 **무엇을 하려는지**
  ///   확인할 수 있어야 한다. 이름만 적으면 두 사람 중 어느 쪽인지 알 수 없다.
  ///   번호가 없으면 이름만 — 괄호만 남은 이름을 만들지 않는다.
  String _personLabelOf(UserModel? user, String fallback) =>
      user?.nameWithPersonNo ?? fallback;
}
