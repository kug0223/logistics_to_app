part of 'attendance_check_screen.dart';

// 출퇴근 화면 — 출근·퇴근·위치/비콘 확인·사업장 미리 받기·재확인 응답(본 파일에서 옮김 · 동작 그대로)
extension _AttendanceCheckActions on _AttendanceCheckScreenState {
  /// 출근 체크 — 사업장 attendanceType에 따라 GPS/비콘 자동 분기
  Future<void> _checkIn(ApplicationModel work) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);

    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) { setState(() => _isProcessing = false); return; }

    try {
      _setStage('시간 확인 중…');
      // 사업장을 이미 알고 위치 권한도 이미 있으면 위치 측정을 **지금** 시작한다 —
      //   시간 확인·사업장 확인과 겹친다. 권한이 없으면 시작하지 않는다(고지 → OS 권한 → 측정 순서 유지).
      //   수동 방식·닫힌 사업장처럼 위치가 필요 없는 근무에는 시작하지 않는다. 판정은 그대로 아래에서 한다.
      final knownBusiness = _freshResolvedBusiness(work.businessId);
      final earlyFix = (knownBusiness != null &&
              _needsLocation(knownBusiness.attendanceType) &&
              !AttendanceCheckScreen.closedForNewCheckIn(
                  knownBusiness, work, FormatHelper.toKstDate(_now())))
          ? _startFixIfPermitted()
          : null;
      // 0. 기기 시간 변조 감지 (서버 시각과 5분 이상 차이 시 차단)
      //   미리 받은 서버 시각 표본이 조건을 맞으면 왕복 없이 확인(아니면 예전과 같은 서버 확인).
      final timeValid = await _deviceTimeValidForTap(uid);
      if (!timeValid) {
        if (mounted) {
          await DialogHelper.showError(
            context,
            message: '기기 시간이 실제 시간과 크게 다릅니다.\n'
                '설정에서 "자동 날짜/시간"을 켠 후 다시 시도해주세요.',
          );
        }
        return;
      }

      // 1. 사업장 정보 로드 (attendanceType 확인) — 목록을 읽을 때 받아 둔 문서가 있으면 그것을 쓴다.
      final business = await _businessFor(work.businessId);
      if (business == null) {
        if (mounted) await DialogHelper.showError(context, message: '사업장 정보를 찾을 수 없습니다.');
        return;
      }
      // 같은 사업장 문서로 시작한 측정만 쓴다 — 그 사이 새로 읽은 문서면 아래 기존 순서로 다시 잰다.
      final fix = identical(business, knownBusiness) ? await earlyFix : null;

      // [BUSINESS-ARCHIVE] 위치 확인 전에 막는다 — 닫힌 사업장에서 GPS 를 요구하지 않는다.
      if (AttendanceCheckScreen.closedForNewCheckIn(
          business, work, FormatHelper.toKstDate(_now()))) {
        if (mounted) {
          await DialogHelper.showError(
            context,
            message: '사업장이 운영을 종료해 오늘은 출근할 수 없어요.\n'
                '지난 근무의 급여는 그대로 처리됩니다.',
          );
        }
        return;
      }

      final type = business.attendanceType; // 'gps' | 'beacon' | 'both' | 'manual'
      _setStage('위치 확인 중…');

      // 2. 방식별 검증
      String usedMethod = type;
      double? lat, lng;

      // 수동 방식: 관리자만 처리 가능, 근로자는 직접 체크 불가
      if (type == 'manual') {
        if (mounted) {
          await DialogHelper.showError(
            context,
            title: '수동 출근 방식',
            message: '이 사업장은 관리자가 직접 출퇴근을 처리합니다.\n관리자에게 문의해주세요.',
          );
        }
        return;
      }

      if (type == 'gps') {
        // ── GPS 전용 ───────────────────────────────────────────
        final ok = await _verifyByGPS(business, loadingMsg: 'GPS 확인 중...', earlyFix: fix?.fix);
        if (ok == null) return; // 권한 거부 등
        if (!ok.$1) return;    // 범위 밖
        lat = ok.$2; lng = ok.$3;
        usedMethod = 'gps';

      } else if (type == 'beacon') {
        // ── 비콘 전용 ─────────────────────────────────────────
        // 비콘 스캔 후 GPS도 획득 — server GPS 거리 검증에 사용
        final ok = await _verifyByBeacon(business, earlyFix: fix?.fix);
        if (!ok.$1 || !mounted) return;
        lat = ok.$2; lng = ok.$3;
        usedMethod = 'beacon';

      } else {
        // ── GPS + 비콘 병행 (both) ─────────────────────────────
        // GPS를 먼저 시도
        final gpsResult = await _verifyByGPS(business, silent: true, earlyFix: fix?.fix);

        if (gpsResult != null && gpsResult.$1) {
          // GPS 성공
          lat = gpsResult.$2; lng = gpsResult.$3;
          usedMethod = 'gps';
        } else {
          // GPS 실패 또는 권한 없음 → 비콘 폴백
          // 예전에는 안내 뒤 600ms 를 그냥 기다렸다(로딩 창과 겹침 방지) — 기다리지 않고 바로 스캔한다.
          if (mounted) ToastHelper.showInfo('GPS 확인 불가 — 비콘으로 재시도합니다.');
          if (!mounted) return;
          // 비콘 폴백도 GPS 좌표 획득 필수
          final beaconOk = await _verifyByBeacon(business);
          if (!beaconOk.$1 || !mounted) return;
          lat = beaconOk.$2; lng = beaconOk.$3;
          usedMethod = 'beacon';
        }
      }

      // 3. Firestore 출근 기록 저장 (비콘 방식은 lat/lng null — 불필요)
      // 단기 근무: work.workDate 사용 — 야간 근무 자정 이후 체크인 시 docId가 다음 날로 밀리는 것 방지 [060]
      // 장기 근무: 오늘 날짜 사용 — work.workDate는 계약 시작일(고정값)이라 날짜별 docId 분리 불가
      // [R7-P2-1 잔여] 장기 근무의 근무일도 **KST 자정**으로 만든다 —
      //   서버가 docId 를 KST 로 만들고(callableCheckIn), 홈·목록도 KST 로
      //   읽는다. 여기만 기기 로컬 자정이면 비-KST 기기에서 하루 밀린
      //   근무일이 저장된다.
      final attendanceWorkDate = work.isLongTermApplication
          ? FormatHelper.toKstDate(_now())
          : work.workDate;
      _setStage('출근 기록 중…');
      final attendanceId = await _firestoreService.checkIn(
        applicationId: work.id,
        userId: uid,
        businessId: work.businessId,
        businessName: work.businessName,
        workDate: attendanceWorkDate,
        workType: work.selectedWorkType,
        latitude: lat,
        longitude: lng,
        scheduledStartTime: work.startTime.isNotEmpty ? work.startTime : null,
        scheduledEndTime: work.endTime.isNotEmpty ? work.endTime : null,
        method: usedMethod,
        attendanceRules: business.attendanceRules,
      );

      if (attendanceId != null && mounted) {
        ToastHelper.showSuccess('출근이 완료되었습니다!');
        AnalyticsService.logCheckIn(method: usedMethod);
        if (!mounted) return;
        // 화면을 비우지 않고 다시 읽는다 · 출근은 계약을 바꾸지 않으므로 계약 목록은 다시 받지 않는다.
        _setStage(null);
        await _loadTodayWorks(quiet: true, keepContracts: true);
        if (!mounted) return;
        _showRoundingFeedback(work.id, isCheckIn: true);
      }
    } catch (e) {
      debugPrint('❌ 출근 체크 실패: $e');
      if (mounted) {
        // [12-06] 공통 분류 — 서버 거절은 서버 안내(코드 꼬리표 제거) · 결과 모름은 다시 읽은 상태를 보게 · 예외 문자열 0
        await DialogHelper.showError(context, message: ApiErrorCopy.toast(ApiError.from(e), action: '출근'));
      }
      // 에러 후에도 재조회 — 배치 선처리(NO_SHOW 등)로 상태가 바뀐 경우 UI 동기화
      //   화면은 비우지 않는다. 거절 이유가 계약일 수 있으므로 계약 목록은 새로 받는다.
      if (mounted) await _loadTodayWorks(quiet: true);
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _stage = null;
        });
      } else {
        _isProcessing = false; // mounted 아닐 때도 잠금 해제
        _stage = null;
      }
    }
  }

  // ── 반올림 피드백 ──────────────────────────────────────────────
  /// _loadTodayWorks() 완료 후 호출. 반올림이 발생한 경우에만 안내 토스트 표시.
  void _showRoundingFeedback(String workId, {required bool isCheckIn}) {
    final att = _attendanceMap[workId];
    if (att == null) return;

    final String? original;
    final String? rounded;
    if (isCheckIn) {
      original = att.originalCheckIn;
      rounded = att.checkIn;
    } else {
      original = att.originalCheckOut;
      rounded = att.checkOut;
    }

    if (original == null || rounded == null || rounded.isEmpty) return;
    final originalTrimmed = original.split(':').take(2).join(':');
    final roundedTrimmed  = rounded.split(':').take(2).join(':');
    if (originalTrimmed == roundedTrimmed) return;

    final label = isCheckIn ? '출근' : '퇴근';
    ToastHelper.showInfo('$label 시간 $originalTrimmed → $roundedTrimmed 으로 처리됐어요');
  }

  // ── GPS 검증 헬퍼 ──────────────────────────────────────────────
  /// 반환: null=권한없음/오류, (bool verified, double? lat, double? lng)
  Future<(bool, double?, double?)?> _verifyByGPS(
    BusinessModel business, {
    String loadingMsg = 'GPS 확인 중...',
    bool silent = false,
    // 이미 권한을 확인하고 시작해 둔 측정. 있으면 고지·권한 확인을 건너뛴다
    //   (권한이 이미 있으면 고지 창도 원래 뜨지 않는다) — 없으면 아래 기존 순서 그대로.
    Future<LocationFix>? earlyFix,
    // [U7 · 판정302 §3 · 12-05] 퇴근 경로도 이 함수를 쓴다 — 오류 문구를 출근으로 고정하지 않는다.
    bool checkOut = false,
  }) async {
    final punch = checkOut ? '퇴근' : '출근';
    if (earlyFix == null) {
    // [RELEASE-CORRECTION-PRIVACY-INLINE-DISCLOSURE]
    //   OS 권한 팝업이 뜨기 **직전에** 위치를 왜·언제 쓰는지 먼저 말한다.
    //   이미 허용했거나 silent 폴백 분기면 뜨지 않는다 — 매번 묻지 않는다.
    //   여기서 물러나면 OS 팝업도 띄우지 않고 조용히 돌아간다(거부 안내 없음).
    if (!silent && await LocationHelper.willPromptForPermission()) {
      if (!mounted) return null;
      final agreed = await DialogHelper.showConfirm(
        context,
        title: PrivacyDisclosure.location.title,
        message: PrivacyDisclosure.location.asMessage,
        confirmText: '계속',
        icon: Icons.my_location,
        // 위치 고지 머리 아이콘 = brand — 행동 '계속'(brand)과 같은 계열 · 같은 화면 '퇴근 확인' 창의 기본 머리색과 같다.
        iconColor: AppColors.brand,
      );
      if (!agreed) return null;
    }

    // GPS 권한/서비스 상세 체크 — silent 모드에서는 OS 팝업 억제(both 모드 폴백 분기)
    final locationResult = await LocationHelper.checkAndRequestPermissionDetailed(
      requestIfNeeded: !silent,
    );
    if (locationResult != LocationCheckResult.ok) {
      if (!silent && mounted) {
        final isServiceOff  = locationResult == LocationCheckResult.serviceDisabled;
        final isDeniedForever = locationResult == LocationCheckResult.permissionDeniedForever;
        final goToSettings = await DialogHelper.showConfirm(
          context,
          title: isServiceOff ? 'GPS를 켜주세요' : '위치 권한 필요',
          message: isServiceOff
              ? '기기의 위치 서비스(GPS)가 꺼져 있습니다.\n설정 앱에서 위치 서비스를 켜주세요.'
              : isDeniedForever
                  ? '위치 권한이 영구적으로 거부되었습니다.\n설정 앱에서 위치 권한을 허용해주세요.'
                  : '출퇴근 체크를 위해 위치 권한이 필요합니다.',
          confirmText: '설정 열기',
          icon: isServiceOff ? Icons.gps_off : Icons.location_off,
          iconColor: AppColors.warning,
        );
        if (goToSettings) {
          if (isServiceOff) {
            LocationHelper.openLocationSettings();
          } else {
            LocationHelper.openAppSettings();
          }
        }
      }
      return null;
    }
    }

    bool loadingDialogShown = false;
    NavigatorState? loadingNav;
    if (!silent && mounted) {
      loadingNav = Navigator.of(context, rootNavigator: true);
      DialogHelper.showLoading(context, message: loadingMsg);
      loadingDialogShown = true;
    }
    // 바로 위에서 권한을 확인했다 — 측정 안에서 같은 확인을 다시 하지 않는다.
    final fixResult = await (earlyFix ??
            LocationHelper.getCurrentPositionFix(permissionChecked: true))
        .whenComplete(() {
      if (loadingDialogShown && loadingNav != null &&
          loadingNav.mounted && loadingNav.canPop()) {
        loadingNav.pop();
      }
    });
    final position = fixResult.position;

    if (position == null) {
      // [F291-C10] 실패 이유별로 안내한다 — 시간 초과·권한/서비스·측정 실패를 가짜 GPS 로 묶어 말하지 않는다.
      //   가짜 위치는 그대로 거부한다(이유만 정확히 말한다).
      if (!silent && mounted) {
        await DialogHelper.showError(
          context,
          message: _fixFailureMessage(fixResult.failure),
        );
      }
      return null;
    }

    // GPS 정확도 경고 (100m 초과 시 — 실내 GPS 등)
    if (!silent && position.accuracy > 100 && mounted) {
      ToastHelper.showWarning(
        'GPS 정확도가 낮습니다 (${position.accuracy.toStringAsFixed(0)}m).\n'
        '야외에서 다시 시도하면 더 정확합니다.',
      );
    }

    // 사업장 GPS 좌표 미설정 체크
    if (business.latitude == null || business.longitude == null) {
      if (!silent && mounted) {
        await DialogHelper.showError(
          context,
          title: '사업장 위치 미설정',
          message: '사업장의 GPS 위치가 등록되어 있지 않습니다.\n관리자에게 사업장 위치 등록을 요청하세요.',
        );
      }
      return null;
    }

    // gpsRadius=0(미설정) 시 GPS 검증 항상 실패하는 버그 — 100m 기본값 적용
    final gpsRadius = business.gpsRadius > 0 ? business.gpsRadius.toDouble() : 100.0;
    final isNearby = LocationHelper.isWithinRadius(
      currentLat: position.latitude,
      currentLon: position.longitude,
      businessLat: business.latitude!,
      businessLon: business.longitude!,
      radiusInMeters: gpsRadius,
    );

    if (!isNearby && !silent && mounted) {
      final distance = LocationHelper.calculateDistance(
        lat1: position.latitude, lon1: position.longitude,
        lat2: business.latitude!, lon2: business.longitude!,
      );
      await DialogHelper.showError(
        context,
        title: '$punch 위치 오류',
        message: '사업장에서 너무 멉니다.\n'
            '현재 거리: ${LocationHelper.formatDistance(distance)}\n'
            '사업장 근처(${gpsRadius.toInt()}m 이내)에서 $punch해주세요.',
      );
    }

    return (isNearby, position.latitude, position.longitude);
  }

  // ── 비콘 검증 헬퍼 ─────────────────────────────────────────────
  /// 반환: (verified, lat, lng)
  /// 비콘 스캔 성공 후 GPS 좌표도 필수 획득 — server GPS radius 검증에 사용
  /// bare beacon(GPS 좌표 없음) 원격 체크인 차단 목적
  Future<(bool, double?, double?)> _verifyByBeacon(
    BusinessModel business, {
    Future<LocationFix>? earlyFix,
    bool checkOut = false, // [U7 · 12-05] 퇴근 경로 문구
  }) async {
    final punch = checkOut ? '퇴근' : '출근';
    final uuid = business.beaconUUID;
    if (uuid == null || uuid.isEmpty) {
      if (mounted) {
        await DialogHelper.showError(
          context,
          title: '비콘 설정 오류',
          message: '사업장에 비콘 UUID가 등록되어 있지 않습니다.\n관리자에게 문의하세요.',
        );
      }
      return (false, null, null);
    }

    // 위치 권한이 이미 있으면 GPS 측정을 비콘 스캔과 **동시에** 시작한다(예전: 스캔이 끝난 뒤 측정).
    //   권한이 없으면 시작하지 않고 스캔 뒤 기존 순서(권한 요청 포함)로 잰다.
    final Future<LocationFix>? parallelFix =
        earlyFix ?? (await _startFixIfPermitted())?.fix;

    // getBusinessById 이후 unmount 가능 — mounted 체크 후 Navigator.of(context) 호출
    if (!mounted) return (false, null, null);
    final nav = Navigator.of(context, rootNavigator: true);
    // GPS와 동일하게 loadingShown 플래그 도입 — mounted=false 시 다이얼로그가
    //            표시되지 않았음에도 nav.pop()이 실행돼 다른 라우트를 팝하는 버그 방지
    bool loadingShown = false;
    if (mounted) {
      DialogHelper.showLoading(context, message: '비콘 스캔 중...\n(최대 10초 소요)');
      loadingShown = true;
    }

    final result = await BeaconHelper.isBeaconNearby(
      uuid: uuid,
      major: business.beaconMajor,
      minor: business.beaconMinor,
      rssiThreshold: business.beaconRssiThreshold,
    );

    if (loadingShown && nav.canPop()) nav.pop(); // 로딩 다이얼로그를 열었을 때만 닫기
    if (!mounted) return (false, null, null);

    if (result == null) {
      if (mounted) {
        await DialogHelper.showError(
          context,
          title: '블루투스 오류',
          message: '블루투스 권한이 없거나 비콘 스캔에 실패했습니다.\n'
              '블루투스가 켜져 있는지 확인해주세요.',
        );
      }
      return (false, null, null);
    }

    if (!result) {
      if (mounted) {
        await DialogHelper.showError(
          context,
          title: '비콘 미감지',
          message: '사업장 비콘을 감지하지 못했습니다.\n'
              '사업장 내부에서 다시 시도해주세요.',
        );
      }
      return (false, null, null);
    }

    // 비콘 근접 확인 후 GPS 좌표도 획득 — server-side GPS 검증에 필요
    // GPS가 없으면 server에서 위치 검증 불가 → 체크인 차단
    if (!mounted) return (false, null, null);
    DialogHelper.showLoading(context, message: 'GPS 확인 중...');
    final gpsFix =
        await (parallelFix ?? LocationHelper.getCurrentPositionFix());
    final gpsPosition = gpsFix.position;
    if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    if (!mounted) return (false, null, null);

    if (gpsPosition == null) {
      if (mounted) {
        // [F291-C10] 가짜 위치·시간 초과는 그 이유를 말한다. 그 밖(권한·서비스·측정 실패)은 기존 안내.
        final failure = gpsFix.failure;
        await DialogHelper.showError(
          context,
          title: 'GPS 필요',
          message: (failure == LocationFixFailure.mocked ||
                  failure == LocationFixFailure.timeout)
              ? _fixFailureMessage(failure)
              : '비콘 $punch 시 GPS 위치도 확인이 필요합니다.\n'
                  'GPS를 활성화하고 다시 시도해주세요.',
        );
      }
      return (false, null, null);
    }

    return (true, gpsPosition.latitude, gpsPosition.longitude);
  }

  /// 퇴근 체크 — attendanceType에 따라 GPS/비콘 분기
  Future<void> _checkOut(ApplicationModel work, AttendanceModel attendance) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);

    try {
      final confirmed = await DialogHelper.showConfirm(
        context,
        title: '퇴근 확인',
        message: '퇴근 처리하시겠습니까?',
        confirmText: '퇴근',
      );
      if (!confirmed || !mounted) return;
      _setStage('위치 확인 중…');
      // 목록을 읽을 때 받아 둔 사업장 문서가 있으면 그것을 쓴다.
      final business = await _businessFor(work.businessId);
      if (business == null) {
        if (mounted) await DialogHelper.showError(context, message: '사업장 정보를 찾을 수 없습니다.');
        return;
      }

      final type = business.attendanceType;
      String usedMethod = type;
      double? lat, lng;

      if (type == 'manual') {
        if (mounted) {
          await DialogHelper.showError(
            context,
            title: '수동 출퇴근 방식',
            message: '이 사업장은 관리자가 직접 출퇴근을 처리합니다.\n관리자에게 문의해주세요.',
          );
        }
        return;
      }

      if (type == 'beacon') {
        // 비콘 전용: 비콘 스캔 후 GPS도 획득 — server GPS 거리 검증에 사용
        final ok = await _verifyByBeacon(business, checkOut: true);
        if (!ok.$1 || !mounted) return;
        lat = ok.$2; lng = ok.$3;
        usedMethod = 'beacon';
      } else if (type == 'both') {
        // GPS + 비콘 병행: 출근과 동일하게 GPS 먼저, 실패 시 비콘 폴백
        final gpsResult = await _verifyByGPS(business, silent: true, checkOut: true);
        if (gpsResult != null && gpsResult.$1) {
          lat = gpsResult.$2; lng = gpsResult.$3;
          usedMethod = 'gps';
        } else {
          // 고정 600ms 대기 없이 바로 비콘 스캔으로 간다.
          if (mounted) ToastHelper.showInfo('GPS 확인 불가 — 비콘으로 재시도합니다.');
          if (!mounted) return;
          // 비콘 폴백도 GPS 좌표 획득 필수
          final beaconOk = await _verifyByBeacon(business, checkOut: true);
          if (!beaconOk.$1 || !mounted) return;
          lat = beaconOk.$2; lng = beaconOk.$3;
          usedMethod = 'beacon';
        }
      } else {
        // GPS 전용: 반경 확인 후 퇴근 처리
        final result = await _verifyByGPS(business, loadingMsg: 'GPS 확인 중...', checkOut: true);
        if (result == null) return;
        final (ok, resultLat, resultLng) = result;
        if (!ok) return;
        lat = resultLat;
        lng = resultLng;
        usedMethod = 'gps';
      }

      // endTime < startTime 검증은 _firestoreService.checkOut() 내부에만 있음.
      //           클라이언트에서는 사전 차단 없이 서비스 계층의 에러 응답에만 의존.
      _setStage('퇴근 기록 중…');
      final result = await _firestoreService.checkOutWithResult(
        attendanceId: attendance.id,
        workDate: attendance.workDate,
        latitude: lat,
        longitude: lng,
        method: usedMethod,
        scheduledEndTime: work.endTime.isNotEmpty ? work.endTime : null,
        scheduledStartTime: work.startTime.isNotEmpty ? work.startTime : null,
        attendanceRules: business.attendanceRules,
      );

      if (result.success && mounted) {
        final uid = context.read<UserProvider>().currentUser?.uid;
        if (uid != null) _firestoreService.invalidateMyAttendanceCache(uid);
        AnalyticsService.logCheckOut(method: usedMethod);
        // 화면을 비우지 않고 다시 읽는다 · 퇴근은 계약을 바꾸지 않으므로 계약 목록은 다시 받지 않는다.
        _setStage(null);
        final refresh = _loadTodayWorks(quiet: true, keepContracts: true);
        // 인정 0분 여부는 서버 응답으로 바로 안다 — 다시 읽기를 기다리지 않고 안내한다.
        //   응답에 값이 없으면(구 서버) 기존처럼 다시 읽은 기록으로 판단한다.
        final zeroFromServer = result.isZeroWork;
        if (zeroFromServer == null) await refresh;
        if (!mounted) return;

        // 두 사실을 구분해 말한다.
        //
        //   사업장의 계산 단위가 남은 근무보다 크면 인정 시간이 0분이 된다
        //   (20분 근무 · 조퇴 단위 30분, 또는 유예 초과 지각 · 지각 단위 30분).
        //   예전에는 이 경우 퇴근 요청이 **실패**해서 근로자가 근무를 끝낼 수
        //   없었고 실제 퇴근 증거도 남지 않았다. 이제 증거는 기록되지만,
        //   그것을 "퇴근이 완료되었습니다" 로만 말하면 인정 0분과 관리자
        //   확인이 필요하다는 사실이 가려진다.
        //
        //   근로자 잘못이 아니므로 그렇게 읽히는 문구를 쓰지 않는다.
        final att = _attendanceMap[work.id];
        if (zeroFromServer ?? (att?.isZeroWork == true)) {
          await DialogHelper.showAlert(
            context,
            title: '퇴근 시각은 기록됐어요',
            message: '퇴근하신 시각은 그대로 저장됐습니다.\n\n'
                '다만 이 사업장의 근태 계산 기준으로는 인정 근무시간이 '
                '0분으로 계산돼, 관리자 확인이 필요합니다.\n'
                '관리자가 근태를 확인하면 급여가 계산됩니다.',
            icon: Icons.schedule,
            iconColor: AppColors.warning,
          );
        } else {
          ToastHelper.showSuccess('퇴근이 완료되었습니다!');
          // 반올림 안내는 다시 읽은 기록으로 한다.
          await refresh;
          if (!mounted) return;
          _showRoundingFeedback(work.id, isCheckIn: false);
        }
      }
    } catch (e) {
      debugPrint('❌ 퇴근 체크 실패: $e');
      if (mounted) {
        await DialogHelper.showError(context, message: ApiErrorCopy.toast(ApiError.from(e), action: '퇴근'));
      }
      // 출근 실패와 같이 오류 뒤에도 다시 읽는다 — 응답만 늦고 서버는 퇴근을 기록했으면 '퇴근하기' 버튼이
      //   그대로 남아 다시 눌러도 '이미 퇴근' 오류만 반복됐다. 거절 이유가 계약일 수 있으므로 출근 실패처럼 계약도 새로 받는다.
      if (mounted) await _loadTodayWorks(quiet: true);
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _stage = null;
        });
      } else {
        _isProcessing = false;
        _stage = null;
      }
    }
  }

  // ── 사업장 미리 읽기 · 위치 측정 미리 시작 ─────────────

  /// 오늘 근무 사업장 문서를 기다리지 않고 받아 둔다. 실패는 여기서 삼키고 누를 때 새로 읽는다.
  void _prefetchBusinesses(Iterable<ApplicationModel> works) {
    final read = _reads.businessById;
    if (read == null) return;
    final ids = works.map((w) => w.businessId).where((id) => id.isNotEmpty).toSet();
    for (final id in ids) {
      final at = DateTime.now();
      final future = read(id);
      _businessPrefetch[id] = (at: at, future: future);
      future.then((b) {
        if (b != null && identical(_businessPrefetch[id]?.future, future)) {
          _businessResolved[id] = (at: at, business: b);
        }
      }, onError: (Object e) {
        debugPrint('⚠️ 출근 화면 사업장 미리 읽기 실패($id): $e');
      });
    }
  }

  /// 미리 받은 사업장 문서(아직 신선한 것)만 — 없으면 null.
  BusinessModel? _freshResolvedBusiness(String businessId) {
    final r = _businessResolved[businessId];
    if (r == null) return null;
    if (DateTime.now().difference(r.at) >= _AttendanceCheckScreenState._businessPrefetchMaxAge) return null;
    return r.business;
  }

  /// 누를 때 쓸 사업장 문서 — 미리 받은 것이 신선하면 그것, 아니면(오래됨·실패·없음) 지금 새로 읽는다.
  Future<BusinessModel?> _businessFor(String businessId) async {
    final p = _businessPrefetch[businessId];
    if (p != null && DateTime.now().difference(p.at) < _AttendanceCheckScreenState._businessPrefetchMaxAge) {
      try {
        final b = await p.future;
        if (b != null) return b;
      } catch (_) {
        // 미리 읽기 실패 — 아래에서 새로 읽는다.
      }
    }
    try {
      return await _firestoreService.getBusinessByIdOrThrow(businessId);
    } catch (e) {
      // [R6 J14] 못 읽음 ≠ '사업장 정보를 찾을 수 없습니다'(없음) — 출퇴근 catch 가 이 문장을 그대로 보인다.
      debugPrint('❌ 출퇴근 사업장 조회 실패: $e');
      throw Exception('사업장 정보를 확인하지 못했어요. 연결을 확인하고 다시 시도해 주세요.');
    }
  }

  static bool _needsLocation(String attendanceType) =>
      attendanceType == 'gps' || attendanceType == 'beacon' || attendanceType == 'both';

  /// 위치 권한·위치 서비스가 **이미** 켜져 있을 때만 측정을 시작한다(요청 팝업 없음).
  ///   아니면 null — 호출부는 기존 순서(고지 → OS 권한 → 측정)로 간다.
  Future<({Future<LocationFix> fix})?> _startFixIfPermitted() async {
    final r = await LocationHelper.checkAndRequestPermissionDetailed(
        requestIfNeeded: false);
    if (r != LocationCheckResult.ok) return null;
    return (fix: LocationHelper.getCurrentPositionFix(permissionChecked: true));
  }

  String _fixFailureMessage(LocationFixFailure? failure) =>
      AttendanceCheckScreen.fixFailureMessageFor(failure);

  /// 리컨펌 응답 처리 — confirmed: 출근 확인, declined: 취소 후 목록 갱신
  Future<void> _respondToReconfirm(ApplicationModel work, String response) async {
    if (_isReconfirming) return;
    setState(() => _isReconfirming = true);
    try {
      final responder = widget.reconfirmResponder;
      // [12-06 감사9 A9-03] 서버 결과판 그대로 — 이미 다른 응답으로 처리됨·결과 모름을 '취소됨'/'실패'로 단정하지 않고,
      //   어느 경우든(거절 포함) 목록을 다시 읽어 실제 상태를 보인다.
      final r = responder != null
          ? (await responder(work.id, response)
              ? ReconfirmResult.applied(response)
              : ReconfirmResult.fromError(const NetworkOfflineException('처리하지 못했어요'), response))
          : await _firestoreService.respondToReconfirm(work.id, response: response);
      if (!mounted) return;
      // [12-06 FSM P1 · 판정 FSM_policy_bundle_decision_1 P1] 응답은 처음 것으로 고정(번복 전이 없음).
      //   이미 '출근 확인'한 근무에서 '출근 불가'를 눌렀다면 실제로 근무를 못 하는 것 — 기존 확정 취소로 잇는다
      //   (확정 취소 확인창은 방금 거쳤다 · 누르기 전엔 아무것도 취소하지 않는다 · 노쇼 판정은 서버).
      if (r.outcome == ReconfirmOutcome.alreadyAnswered && r.answeredAs == 'confirmed' && response == 'declined') {
        await _offerConfirmedCancelAfterReconfirm(work);
        return;
      }
      final line = r.line;
      switch (line.tone) {
        case 'success':
          ToastHelper.showSuccess(line.message);
        case 'info':
          ToastHelper.showInfo(line.message);
        default:
          ToastHelper.showError(line.message);
      }
      await _loadTodayWorks();
    } finally {
      if (mounted) setState(() => _isReconfirming = false);
    }
  }

  /// [12-06 FSM P1] 이미 '출근 확인'으로 응답한 근무 → 확정 취소로 잇기. 결과·노쇼 안내는 서버 판정 그대로.
  Future<void> _offerConfirmedCancelAfterReconfirm(ApplicationModel work) async {
    final go = await DialogHelper.showConfirm(
      context,
      title: '이미 출근 확인한 근무예요',
      message: TextLayout.keepWords('출근 확인 응답은 바꿀 수 없어요. 근무할 수 없게 됐다면 확정을 취소해 주세요.\n'
          '확정 취소는 방금 본 안내와 같은 기준으로 처리돼요.'),
      confirmText: '확정 취소하기',
      cancelText: '닫기',
    );
    if (!go || !mounted) {
      if (mounted) await _loadTodayWorks();
      return;
    }
    // [12-06 FSM 소급 C1] 결과판 사용 — 확인창 동안 오프라인이 되어도 예외로 새지 않고 안내·다시 읽기에 닿는다.
    final r = await _firestoreService.cancelConfirmedApplicationWithResult(work.id);
    if (!mounted) return;
    // 어느 경우든 실제 상태를 먼저 다시 읽고, 안내는 한 번.
    await _loadTodayWorks();
    if (!mounted) return;
    if (r.success) {
      if (r.noShowApplied == true) {
        ToastHelper.showWarning('확정이 취소되었습니다. 노쇼 1회가 기록되었습니다.');
      } else {
        ToastHelper.showSuccess('확정이 취소되었습니다');
      }
    } else if (r.outcomeUnknown) {
      ToastHelper.showWarning(r.adminToast);
    } else {
      ToastHelper.showError(r.message);
    }
  }
}
