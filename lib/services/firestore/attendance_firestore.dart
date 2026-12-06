part of '../firestore_service.dart';

// ═══════════════════════════════════════════════════════════
// 출근/스케줄/퇴사 관리 (Attendance & Schedule Management)
// ═══════════════════════════════════════════════════════════

/// `loadHasWorkedMap` 의 판정식(원래 그 안에 있던 그대로) — 이미 받은 근태로 같은 판정을 낼 때 쓴다.
///   조건: checkIn 이 있고 결근·노쇼가 아님 OR wageStatus 가 confirmed/transferred.
Map<String, bool> attendanceHasWorkedMap(Iterable<AttendanceModel> atts) => {
      for (final att in atts)
        if ((att.checkIn != null &&
                att.status != AttendanceModel.statusAbsent &&
                att.status != AttendanceModel.statusNoShow) ||
            att.isWageConfirmed ||
            att.isWageTransferred)
          att.userId: true
    };

extension AttendanceFirestore on FirestoreService {
  // ═══════════════════════════════════════════════════════════
  // 🕐 출근 관리 (Attendance Management)
  // ═══════════════════════════════════════════════════════════

  /// 출근 체크
  /// callableCheckIn CF로 이전 — 반올림·소유권·서버 시각 강제.
  /// 이전 이유: 클라이언트 DateTime.now() 조작으로 출근 시각·반올림 위조 가능.
  /// CF에서 소유권, 사업장, 휴무일, 퇴직 여부, 반올림을 모두 서버 측 재검증.
  Future<String?> checkIn({
    required String applicationId,
    required String userId,
    required String businessId,
    required String businessName,
    required DateTime workDate,
    required String workType,
    double? latitude,
    double? longitude,
    String method = 'gps',
    String? scheduledStartTime,
    String? scheduledEndTime,
    AttendanceRules? attendanceRules,
  }) async {
    NetworkChecker.instance.assertOnline('출근 체크를 하려면 인터넷 연결이 필요합니다.');
    GlobalLoadingController.show('출근 처리 중...');
    try {
      debugPrint('🕐 [checkIn] CF 호출...');
      debugPrint('   applicationId: $applicationId, workDate: $workDate');

      // AttendanceRules.toMap()에 rulesUpdatedAt(Timestamp)이 포함되어 있어 직렬화 오류 발생.
      // CF에 필요한 int 필드만 선택적으로 전달.
      Map<String, int>? rulesMap;
      if (attendanceRules != null) {
        rulesMap = {
          'earlyWindow': attendanceRules.earlyWindow,
          'earlyArrivalUnit': attendanceRules.earlyArrivalUnit,
          'lateGrace': attendanceRules.lateGrace,
          'lateUnit': attendanceRules.lateUnit,
          'lateWindow': attendanceRules.lateWindow,
          'overtimeUnit': attendanceRules.overtimeUnit,
          'earlyLeaveUnit': attendanceRules.earlyLeaveUnit,
        };
      }

      final raw = await ApiTransport.instance.callRaw(ApiFns.callableCheckIn, {
        'applicationId': applicationId,
        'businessId': businessId,
        'businessName': businessName,
        'workDateMs': workDate.millisecondsSinceEpoch,
        'workType': workType,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        'method': method,
        if (scheduledStartTime != null) 'scheduledStartTime': scheduledStartTime,
        if (scheduledEndTime != null) 'scheduledEndTime': scheduledEndTime,
        if (rulesMap != null) 'attendanceRules': rulesMap,
      });

      final data = raw as Map<dynamic, dynamic>?;
      final attendanceId = data?['attendanceId'] as String?;
      debugPrint('✅ 출근 체크 완료 (CF): $attendanceId');
      invalidateMyAttendanceCache(userId);
      return attendanceId;
    } on FirebaseFunctionsException catch (e) {
      debugPrint('❌ 출근 체크 실패 (CF): ${e.code} ${e.message}');
      rethrow; // [12-06] details.code 를 지키고 화면이 공통 분류(ApiError)로 안내한다 — 예외 문자열 감싸기 금지
    } catch (e) {
      debugPrint('❌ 출근 체크 실패: $e');
      rethrow;
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 퇴근 체크
  /// callableCheckOut CF로 이전 — 반올림·근무시간 계산·서버 시각 강제.
  /// 이전 이유: 클라이언트 DateTime.now() 및 workHours 계산 조작 가능 → 서버 강제.
  Future<bool> checkOut({
    required String attendanceId,
    required DateTime workDate,
    double? latitude,
    double? longitude,
    String method = 'gps',
    String? scheduledEndTime,
    String? scheduledStartTime,
    AttendanceRules? attendanceRules,
  }) async {
    final r = await checkOutWithResult(
      attendanceId: attendanceId,
      workDate: workDate,
      latitude: latitude,
      longitude: longitude,
      method: method,
      scheduledEndTime: scheduledEndTime,
      scheduledStartTime: scheduledStartTime,
      attendanceRules: attendanceRules,
    );
    return r.success;
  }

  /// 퇴근 체크 — 서버 응답의 `isZeroWork` 를 함께 돌려준다.
  ///   서버(callableCheckOut)는 `{success, isZeroWork}` 를 돌려주는데 예전에는 응답을 버리고
  ///   목록을 다시 읽은 뒤에야 같은 값을 알았다. 응답에 값이 없으면(구 서버) null — 호출부가 다시 읽은 값으로 판단한다.
  Future<({bool success, bool? isZeroWork})> checkOutWithResult({
    required String attendanceId,
    required DateTime workDate,
    double? latitude,
    double? longitude,
    String method = 'gps',
    String? scheduledEndTime,
    String? scheduledStartTime,
    AttendanceRules? attendanceRules,
  }) async {
    NetworkChecker.instance.assertOnline('퇴근 체크를 하려면 인터넷 연결이 필요합니다.');
    GlobalLoadingController.show('퇴근 처리 중...');
    try {
      debugPrint('🕐 [checkOut] CF 호출...');
      debugPrint('   attendanceId: $attendanceId');

      // rulesUpdatedAt(Timestamp) 제외하고 int 필드만 전달
      Map<String, int>? rulesMap;
      if (attendanceRules != null) {
        rulesMap = {
          'earlyWindow': attendanceRules.earlyWindow,
          'earlyArrivalUnit': attendanceRules.earlyArrivalUnit,
          'lateGrace': attendanceRules.lateGrace,
          'lateUnit': attendanceRules.lateUnit,
          'lateWindow': attendanceRules.lateWindow,
          'overtimeUnit': attendanceRules.overtimeUnit,
          'earlyLeaveUnit': attendanceRules.earlyLeaveUnit,
        };
      }

      final data = await ApiTransport.instance.callRaw(ApiFns.callableCheckOut, {
        'attendanceId': attendanceId,
        'workDateMs': workDate.millisecondsSinceEpoch,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        'method': method,
        if (scheduledStartTime != null) 'scheduledStartTime': scheduledStartTime,
        if (scheduledEndTime != null) 'scheduledEndTime': scheduledEndTime,
        if (rulesMap != null) 'attendanceRules': rulesMap,
      });

      debugPrint('✅ 퇴근 체크 완료 (CF)');
      final zero = data is Map ? data['isZeroWork'] : null;
      return (success: true, isZeroWork: zero is bool ? zero : null);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('❌ 퇴근 체크 실패 (CF): ${e.code} ${e.message}');
      rethrow; // [12-06] details.code 를 지키고 화면이 공통 분류(ApiError)로 안내한다 — 예외 문자열 감싸기 금지
    } catch (e) {
      debugPrint('❌ 퇴근 체크 실패: $e');
      rethrow;
    } finally {
      GlobalLoadingController.hide();
    }
  }


  /// 오늘 내 출근 기록 조회
  ///
  /// docId는 `${applicationId}_yyyyMMdd`로 결정적이므로 오늘·어제 순으로 직접 조회.
  /// [R8-P9E] 이 근무는 더 이상 진행 중이 아닌가.
  ///
  /// 퇴근했거나, 퇴근 누락으로 마감됐거나, 노쇼·결근으로 처리된 상태.
  /// 소비부(attendance_check_screen)가 "어제 기록은 숨긴다"고 판단할 때 쓰는
  /// 조건과 같은 집합이다 — 두 곳이 다른 말을 하면 안 된다.
  static bool _isAttendanceFinished(AttendanceModel att) =>
      att.checkOut != null ||
      att.status == 'missed_checkout' ||
      att.status == AttendanceModel.statusNoShow ||
      att.status == AttendanceModel.statusAbsent ||
      att.status == AttendanceModel.statusNoShowReview; // [P2-귀책] 판정이 내려진 지난 근무(출근 불가)

  /// workDate 범위 쿼리 대신 docId 직접 조회를 사용해야 하는 이유:
  ///   - 단기 야간 근무: workDate = 어제(근무 시작일) → 어제 docId로 퇴근 전까지 유지
  ///   - 장기 근무: checkIn 시 workDate = 오늘 날짜 (시작일 아님) → 오늘 docId
  ///   - 범위 쿼리는 workDate 값에 의존하므로 두 케이스를 limit(1)로 함께 처리할 때 비결정적
  Future<AttendanceModel?> getTodayAttendance({
    required String userId,
    required String applicationId,
  }) async {
    try {
      // 문서 ID의 날짜는 서버가 KST로 만든다
      //   (callableCheckIn: `${applicationId}_${KST yyyyMMdd}`). 여기서 기기
      //   로컬 자정으로 만들면 비KST 기기에서 다른 ID를 찾게 된다. 아래
      //   전날 폴백이 서쪽으로 밀린 경우만 가려 줬을 뿐 동쪽은 그대로 놓쳤다.
      final todayStart = FormatHelper.toKstDate(AppClock.now());

      // [R7-CROSSCUT-TIME.1B] 날짜 키 조립식을 복제하지 않는다 — writer 와
      //   같은 의미를 두 군데서 따로 만들면 한쪽만 고쳐지는 날이 온다.
      //   `formatDateStamp` 는 instant → KST 성분이므로 기기 TZ 와 무관하다.
      final yesterday = todayStart.subtract(const Duration(days: 1));

      for (final date in [todayStart, yesterday]) {
        final docId = '${applicationId}_${FormatHelper.formatDateStamp(date)}';
        final doc = await _firestore.collection('attendance').doc(docId).get();
        if (!doc.exists) continue;
        final att = AttendanceModel.tryFromFirestore(doc);
        if (att == null) continue;
        // 소유자 검증 (타인 applicationId 조회 방지)
        if (att.userId != userId) continue;

        // [R8-P9E] 전날 문서는 **아직 끝나지 않은 근무**일 때만 오늘의 답이다.
        //
        //   이 폴백은 야간 근무를 위한 것이다 — 어제 22시에 출근해 오늘
        //   새벽에 퇴근하는 근무는 어제 docId 아래 살아 있고, 그 사람에게
        //   오늘 필요한 것은 '퇴근하기'다.
        //
        //   그런데 조건이 없어서, 이미 끝난 어제 근무까지 오늘의 출근 기록인
        //   것처럼 돌려줬다. 장기 근무자는 계약 하나로 매일 일하는데
        //   오늘 문서는 출근 전까지 없으므로, 어제 정상 퇴근한 다음 날마다
        //   이 폴백이 어제 문서를 집어 온다. 소비부는 그것을 보고 오늘
        //   근무 카드를 통째로 지웠다 — 출근 버튼까지 함께.
        //
        //   끝난 근무는 오늘에 대해 아무것도 말해 주지 않는다. null 이 맞다.
        if (date == yesterday && _isAttendanceFinished(att)) continue;

        return att;
      }
      return null;
    } catch (e) {
      // [R6 J14] 못 읽은 것을 '기록 없음'으로 접지 않는다 — 출근한 사람에게 '출근하기'가 다시 보인다.
      //   던져서 출퇴근 화면이 실패 상태(다시 시도)로 남게 한다(attendance_check_screen _loadError).
      debugPrint('❌ 오늘 출근 기록 조회 실패: $e');
      rethrow;
    }
  }

  /// 특정 날짜에 실제로 근무한 근로자 맵 반환 (확정취소 버튼 가드 공통 로직)
  ///
  /// key = userId, value = true
  /// 조건: checkIn이 있고 결근·노쇼가 아닌 경우 OR wageStatus가 confirmed/transferred
  /// day_applicants_dialog · work_applicants_dialog 공통 사용
  Future<Map<String, bool>> loadHasWorkedMap({
    required String businessId,
    required DateTime date,
    // [ADMIN-APPLICANTS-POSTCONFIRM] 같은 날 같은 조회가 이미 출발했으면 그것을 쓴다(요청 1회).
    Future<List<AttendanceModel>>? attendances,
  }) async {
    try {
      final atts = await (attendances ??
          getAttendanceByDate(businessId: businessId, date: date));
      return attendanceHasWorkedMap(atts);
    } catch (e) {
      debugPrint('⚠️ loadHasWorkedMap 실패 ($date): $e');
      rethrow; // 빈 맵 반환 시 "근무자 없음"으로 오인 → 확정취소 가드 오동작
    }
  }

  /// [bundle3] [getAttendanceByDate] 가 callableGetAdminAttendances 에 보내는 인자 — 읽기 묶음 미리 받기와 같은 맵.
  static Map<String, dynamic> adminDayParams({required String businessId, required DateTime date}) {
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(date);
    return {
      'businessId': businessId,
      'startMs': dateStart.millisecondsSinceEpoch,
      'endMs': dateEnd.millisecondsSinceEpoch,
    };
  }

  /// [bundle7] [getWeeklyAttendanceByBusiness] 가 callableGetAdminAttendances 에 보내는 인자 — 읽기 묶음 미리 받기와 같은 맵.
  ///   주간 창의 양 끝 = KST 영업일 경계(시작 주 첫날 0시 ~ 끝 날 다음날 0시).
  static Map<String, dynamic> adminWeekParams(
      {required String businessId, required DateTime weekStart, required DateTime weekEnd}) {
    final (start, _) = FormatHelper.kstDayRange(weekStart);
    final (_, end) = FormatHelper.kstDayRange(weekEnd);
    return {
      'businessId': businessId,
      'startMs': start.millisecondsSinceEpoch,
      'endMs': end.millisecondsSinceEpoch,
    };
  }

  /// 특정 날짜 출근 기록 조회 (관리자용 — CF 프록시)
  Future<List<AttendanceModel>> getAttendanceByDate({
    required String businessId,
    required DateTime date,
  }) async {
    // try-catch 제거 — 호출자(loadHasWorkedMap)가 rethrow를 담당
    // return [] 시 "근무자 없음"으로 오인되어 확정취소 가드가 오동작할 수 있음
    //
    // [R1.2.1] KST 영업일 창. 이 결과는 DayApplicantsDialog에서 같은 날짜의
    //   지원자 목록과 uid로 맞춰지므로, 지원자 쿼리만 KST로 고치고 여기를 두면
    //   UTC 기기에서 '이미 근무한 사람'이 비어 확정취소 가드가 풀린다.
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(date);
    return _callableGetAdminAttendances(
      businessId: businessId,
      startDate: dateStart,
      endDate: dateEnd,
    );
  }

  /// [NOSHOW-CONTRACT-GUARD] KST 영업일 [first, last] 의 근태 — 계약 발행 판정 재료.
  ///   실패도, 상한 도달(결과가 잘렸을 수 있음)도 **던진다** — 모름은 "근태 없음"이 아니다.
  Future<List<AttendanceModel>> getAttendanceForKstDays({
    required String businessId,
    required DateTime first,
    required DateTime last,
  }) {
    final (start, _) = FormatHelper.kstDayRange(first);
    final (_, end) = FormatHelper.kstDayRange(last);
    return _callableGetAdminAttendances(
      businessId: businessId,
      startDate: start,
      endDate: end,
      throwOnLimit: true,
    );
  }
  /// 특정 날짜 NO_SHOW 상태인 출근 기록의 applicationId 집합 반환.
  /// DayApplicantsDialog에서 "대체 인력 충원" 버튼 표시 판단에 사용.
  /// 실패 시 빈 Set 반환 — false-positive 방지보다 버튼 미표시가 낫다.
  Future<Set<String>> getNoShowApplicationIdsByDate({
    required String businessId,
    required DateTime date,
    // [ADMIN-APPLICANTS-POSTCONFIRM] loadHasWorkedMap 과 같은 조회를 공유할 때.
    Future<List<AttendanceModel>>? attendances,
  }) async {
    try {
      final records = await (attendances ??
          getAttendanceByDate(businessId: businessId, date: date));
      return records
          .where((a) => a.status == 'NO_SHOW' && a.applicationId.isNotEmpty)
          .map((a) => a.applicationId)
          .toSet();
    } catch (e) {
      debugPrint('[AttendanceFirestore] getNoShowApplicationIdsByDate 실패: $e');
      // [R8-P7.3] 노쇼 여부를 못 읽은 것을 "노쇼 없음"으로 말하지 않는다

      rethrow;
    }
  }

  /// 사용자별 월별 출근 기록 조회 (CF 프록시, 2분 TTL 캐시)
  /// attendance list 규칙에서 isUser() 제거 → CF로 auth.uid 기반 서버 검증
  /// [bundle3] 그 달 내 근태가 신선한 캐시나 진행 중 조회로 이미 있는가(조회 0) — 읽기 묶음이 같은 달을 다시 받지 않게.
  bool hasMyMonthlyAttendancesReady({required String userId, required int year, required int month}) {
    final cacheKey = '${userId}_${year}_$month';
    final ts = _myAttendanceCacheTimestamps[cacheKey];
    if (_myAttendanceCache[cacheKey] != null && ts != null &&
        DateTime.now().difference(ts) < FirestoreService._myAttendanceCacheTTL) {
      return true;
    }
    return _myAttendanceInFlight[cacheKey] != null;
  }

  Future<List<AttendanceModel>> getMyMonthlyAttendances({
    required String userId,
    required int year,
    required int month,
  }) async {
    final cacheKey = '${userId}_${year}_$month';
    final cached = _myAttendanceCache[cacheKey];
    final ts = _myAttendanceCacheTimestamps[cacheKey];
    if (cached != null && ts != null &&
        DateTime.now().difference(ts) < FirestoreService._myAttendanceCacheTTL) {
      return cached;
    }
    // 같은 사용자·연·월 조회가 이미 날아가 있으면 그 응답을 함께 받는다.
    final inFlight = _myAttendanceInFlight[cacheKey];
    if (inFlight != null) return inFlight;
    final generation = _myAttendanceGeneration[userId] ?? 0;
    final request = _fetchMyMonthlyAttendances(
        cacheKey: cacheKey, userId: userId, year: year, month: month,
        cached: cached, generation: generation);
    _myAttendanceInFlight[cacheKey] = request;
    void release() {
      if (identical(_myAttendanceInFlight[cacheKey], request)) {
        _myAttendanceInFlight.remove(cacheKey);
      }
    }
    unawaited(request.then<void>((_) => release(), onError: (Object _) => release()));
    return request;
  }

  Future<List<AttendanceModel>> _fetchMyMonthlyAttendances({
    required String cacheKey,
    required String userId,
    required int year,
    required int month,
    required List<AttendanceModel>? cached,
    required int generation,
  }) async {
    try {
      final req = <String, dynamic>{'year': year, 'month': month};
      // [F317-INVALIDATION] 무효화 전에 출발한 묶음 슬롯은 허브가 도메인 세대로 거른다(출발 때 묶인 세대 ≠ 지금이면 원래 호출).
      final data = await ReadBundleHub.instance.takeOr('getMyMonthlyAttendances', req, () async {
        final fake = FirestoreService.debugMyMonthlyAttendancesCall;
        if (fake != null) return fake(req);
        final r = await ApiTransport.instance.callRaw(ApiFns.getMyMonthlyAttendances, req);
        return r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
      });
      // 근로자 홈 묶음과 같은 해석 함수.
      final list = _parseMyAttendanceItems(data['items'] as List?);
      // 출발한 뒤 무효화됐다면(출퇴근 등) 이 응답은 변경 전 값일 수 있다 — 캐시에 남기지 않는다.
      if ((_myAttendanceGeneration[userId] ?? 0) == generation) {
        _myAttendanceCache[cacheKey] = list;
        _myAttendanceCacheTimestamps[cacheKey] = AppClock.now();
      }
      return list;
    } catch (e) {
      // 실패를 빈 목록으로 바꾸지 않는다.
      //   이 조회는 근로자의 수입 숫자를 만든다. 빈 목록을 돌려주면 홈과
      //   수입 상세가 "근무 완료 0원 · 예상 수입 0원"을 자신 있게 그리고,
      //   근로자는 일한 돈이 사라진 것으로 읽는다. 0원과 모르는 것은
      //   전혀 다른 뜻이다.
      //   호출자(홈·수입 상세·일정)는 모두 try/catch를 갖고 있으므로
      //   판단은 화면이 한다. getMyApplications와 같은 계열의 수정이다.
      //   캐시가 있으면 stale을 주는 편이 빈 화면보다 낫다.
      debugPrint('❌ 월별 출근 기록 조회 실패: $e');
      if (cached != null) return cached;
      rethrow;
    }
  }

  /// 관리자용 출근 기록 목록 조회 (CF 프록시)
  /// attendance allow list: if false 이후 이 CF 사용 — 서버사이드 권한 검증
  Future<List<AttendanceModel>> _callableGetAdminAttendances({
    required String businessId,
    required DateTime startDate,
    required DateTime endDate,
    String? userId,
    bool throwOnLimit = false,
  }) async {
    final r = await _callableGetAdminAttendancesWithLimit(
      businessId: businessId,
      startDate: startDate,
      endDate: endDate,
      userId: userId,
    );
    if (r.limitReached && throwOnLimit) {
      throw StateError('callableGetAdminAttendances limit reached — 결과가 잘렸을 수 있다');
    }
    return r.rows;
  }

  /// [STATUS-DIALOG-READS.27] 그날(KST) 근태를 **한 번** 읽고, 상한 도달 여부를 함께 준다.
  ///
  ///   인력 현황은 같은 날 근태를 두 번 읽었다 — 근무 이력·노쇼용(`getAttendanceByDate`,
  ///   상한 도달은 로그만)과 계약 발행 판정용(`getAttendanceForKstDays`, 상한 도달은 던짐).
  ///   창(`kstDayRange`)이 같고 다른 것은 상한 도달의 취급뿐이라, 응답 하나에서 두 판정을
  ///   각자 내면 된다. 판정 규칙은 그대로다.
  Future<({List<AttendanceModel> rows, bool limitReached})>
      getAttendanceByDateWithLimit({
    required String businessId,
    required DateTime date,
  }) {
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(date);
    return _callableGetAdminAttendancesWithLimit(
      businessId: businessId,
      startDate: dateStart,
      endDate: dateEnd,
    );
  }

  Future<({List<AttendanceModel> rows, bool limitReached})>
      _callableGetAdminAttendancesWithLimit({
    required String businessId,
    required DateTime startDate,
    required DateTime endDate,
    String? userId,
  }) async {
    final params = <String, dynamic>{
      'businessId': businessId,
      'startMs': startDate.millisecondsSinceEpoch,
      'endMs': endDate.millisecondsSinceEpoch,
    };
    if (userId != null) params['userId'] = userId;
    // [bundle3] 근무 탭 첫 진입 읽기 묶음이 같은 인자로 미리 받았으면 그 응답을 쓴다.
    final data = await ReadBundleHub.instance.takeOr('callableGetAdminAttendances', params,
        () => AlfitApi.instance.attendance.getAdminAttendances(params, const ApiCallOptions(viaBundle: false)));
    final items = (data['items'] as List<dynamic>? ?? []);
    final limitReached = data['limitReached'] as bool? ?? false;
    if (limitReached) {
      debugPrint('⚠️ callableGetAdminAttendances: limit(10000) 도달 — 데이터 누락 가능 (bizId=$businessId)');
    }
    // [BUNDLE1] 해석은 관리자 홈 묶음과 같은 함수.
    final rows = parseAdminAttendanceItems(items);
    return (rows: rows, limitReached: limitReached);
  }

  // ═══════════════════════════════════════════════════════════
  // 스케줄 변경 요청 관리 (Schedule Change Request Management)
  // ═══════════════════════════════════════════════════════════

  /// 스케줄 변경 요청 생성
  Future<String?> createScheduleChangeRequest(ScheduleChangeRequestModel request) async {
    // [특이사항] LEAVE 요청 시 해당 날짜에 이미 출근한 경우 차단.
    // 출근 후 LEAVE 승인 시 application.leaveDates에는 날짜가 추가되지만
    // attendance.status는 'present'로 남아 데이터 불일치가 발생한다.
    // → 의도적 검증 예외 — try-catch 밖에서 throw하여 호출부로 전파
    //
    // [R7-CROSSCUT-TIME.1B] 날짜 키를 **기기 로컬 성분으로 만들지 않는다**.
    //   attendance 문서 id 의 날짜는 서버가 KST 로 만든다
    //   (`callableCheckIn`: `${applicationId}_${KST yyyyMMdd}`).
    //   예전에는 `targetDate.year/.month/.day` 를 그대로 썼는데,
    //   `ScheduleChangeRequestModel.fromMap` 이 `toLocal()` 로 파싱하므로
    //   비-KST 기기에서는 하루 어긋난 문서를 조회한다. 그러면 "출근기록 없음"
    //   으로 읽혀 이 차단이 그냥 통과한다.
    //
    //   현재 이 경로의 production 호출자는 0 이다(`createScheduleChangeRequest`
    //   호출부 둘 모두 ADMIN · EXTRA_WORK/NO_WORK). 실제 금지 변경은
    //   `callableApproveScheduleChangeRequest` 의 서버 재검증이 막는다.
    //   그래도 식만 남겨 두면 지원자 LEAVE UI 가 붙는 날 조용히 되살아난다.
    if (request.requestType == RequestType.LEAVE &&
        request.requestedBy == RequesterType.APPLICANT) {
      final dateStr = FormatHelper.formatDateStamp(request.targetDate);
      final attendanceDoc = await _firestore
          .collection('attendance')
          .doc('${request.applicationId}_$dateStr')
          .get();
      if (attendanceDoc.exists &&
          attendanceDoc.data()?['checkIn'] != null) {
        throw Exception('이미 출근한 날짜는 휴무 요청을 할 수 없습니다.');
      }
    }

    // 관리자 생성 요청(EXTRA_WORK·NO_WORK)은 callableCreateScheduleChangeRequest CF로 이전.
    // CF 내부에서 Firestore 트랜잭션으로 PENDING uniqueness 보장 (TOCTOU 방어).
    // 알림 발송도 CF 내부에서 처리되므로 클라이언트 측 알림 호출 제거.
    if (request.requestedBy == RequesterType.ADMIN) {
      try {
        final data = await AlfitApi.instance.application.createScheduleChangeRequest({
          'applicationId': request.applicationId,
          'businessId': request.businessId,
          'targetDateMs': request.targetDate.millisecondsSinceEpoch,
          'requestType': request.requestType.name,
          if (request.reason != null) 'reason': request.reason,
          if (request.wageAmount != null) 'wageAmount': request.wageAmount,
          'applicantName': request.applicantName,
        });
        final requestId = data['requestId'] as String?;
        final created = data['created'] as bool? ?? false;
        debugPrint(
          created
              ? '✅ 스케줄 변경 요청 생성 완료 (CF): $requestId'
              : '✅ 스케줄 변경 요청 이미 존재 (중복 방지, CF): $requestId',
        );
        return requestId;
      } on FirebaseFunctionsException catch (e) {
        debugPrint('❌ 스케줄 변경 요청 생성 실패 (CF): ${e.code} ${e.message}');
        return null;
      } catch (e) {
        debugPrint('❌ 스케줄 변경 요청 생성 실패: $e');
        return null;
      }
    }

    // 지원자(APPLICANT)가 생성하는 경우는 기존 Firestore 직접 쓰기 유지.
    // (APPLICANT 경로는 rules의 allow create 조건으로 보호됨)
    try {
      // requestedAt 서버 타임스탬프 오버라이드 — toMap의 DateTime 값 조작 차단
      final scrMap = request.toMap()..['requestedAt'] = FieldValue.serverTimestamp();
      final docRef = await _firestore.collection('schedule_change_requests').add(scrMap);
      debugPrint('✅ 스케줄 변경 요청 생성 완료: ${docRef.id}');

      // 🔔 알림 생성 (fire-and-forget) — 지원자 요청 시 관리자에게 알림
      // ignore: unawaited_futures
      _sendScheduleChangeRequestNotification(
        businessId: request.businessId,
        requesterName: request.applicantName,
        requestType: request.requestType.name,
        targetDate: request.targetDate,
        requestId: docRef.id,
        reason: request.reason,
      );

      return docRef.id;
    } catch (e) {
      debugPrint('❌ 스케줄 변경 요청 생성 실패: $e');
      return null;
    }
  }

  /// 사업장의 모든 스케줄 변경 요청 조회
  /// 직접 Firestore → callableGetScheduleChangeRequests CF 이전
  Future<List<ScheduleChangeRequestModel>> getAllScheduleChangeRequests(String businessId) async {
    try {
      final result = await AlfitApi.instance.application.getScheduleChangeRequests({
        'businessId': businessId,
        'pendingOnly': false,
        'limit': 2000,
      });
      final items = (result['items'] as List<dynamic>?) ?? [];
      return items.whereType<Map>().map((e) {
        final m = Map<String, dynamic>.from(e);
        final id = m.remove('id') as String? ?? '';
        return ScheduleChangeRequestModel.tryFromMap(_cfHydrate(m), id);
      }).whereType<ScheduleChangeRequestModel>().toList();
    } catch (e) {
      debugPrint('❌ 스케줄 변경 요청 조회 실패: $e');
      rethrow;
    }
  }

  /// 지원자의 스케줄 변경 요청 조회
  // 캐시 데이터로 중복 요청 방어 로직이 오동작하지 않도록 항상 서버에서 최신 상태 조회
  // orderBy('requestedAt') 제거 — applicantUid isEqualTo + orderBy requestedAt 복합 인덱스 쿼리에서
  //   request.query.filters.applicantUid가 null을 반환해 PERMISSION_DENIED 유발
  //   orderBy 제거 후 클라이언트 정렬. 보안 규칙: isUser() && filters.applicantUid == auth.uid.
  /// callableGetMyScheduleChanges — applicantUid 서버 검증 강제
  Future<List<ScheduleChangeRequestModel>> getMyScheduleChangeRequests(String applicantUid) async {
    try {
      final result = await AlfitApi.instance.application.getMyScheduleChanges({});
      return ((result['items'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ScheduleChangeRequestModel.tryFromMap(raw, id);
          })
          .whereType<ScheduleChangeRequestModel>()
          .toList()
        ..sort((a, b) => b.requestedAt.compareTo(a.requestedAt)));
    } catch (e) {
      debugPrint('❌ 내 스케줄 변경 요청 조회 실패: $e');
      // [R8-P7.3] 내 요청을 못 읽은 것을 "요청 없음"으로 말하지 않는다

      rethrow;
    }
  }

  /// 특정 날짜의 대기중인 스케줄 변경 요청 조회 (다중 사업장)
  ///
  /// whereIn은 보안 규칙 request.query.filters.businessId를 채우지 못해
  /// isAdminOf 검증 실패 → PERMISSION_DENIED 발생.
  /// 사업장별 개별 isEqualTo 쿼리로 분리하여 보안 규칙 충족.
  /// callableGetScheduleChangeRequestsForDate
  Future<List<ScheduleChangeRequestModel>> getScheduleChangeRequestsForDate({
    required DateTime date,
    required List<String> businessIds,
  }) async {
    if (businessIds.isEmpty) return [];
    try {
      final result = await AlfitApi.instance.application.getScheduleChangeRequestsForDate({
        'businessIds': businessIds,
        'dateMs': date.millisecondsSinceEpoch,
      });
      return (result['items'] as List? ?? [])
          .whereType<Map>()
          .map((m) {
            final raw = _cfHydrate(Map<String, dynamic>.from(m));
            final id = raw.remove('id') as String? ?? '';
            return ScheduleChangeRequestModel.tryFromMap(raw, id);
          })
          .whereType<ScheduleChangeRequestModel>()
          .toList();
    } catch (e) {
      // [R8-P7.2] 빈 목록을 돌려주지 않는다. 조회가 실패했는데
      //   "변경 요청 없음"이라고 말하면 관리자가 승인해야 할 일이 사라진다.
      //   실제로 이 경로는 businessId+status+targetDate 복합 인덱스가 없어
      //   계속 INTERNAL 이었고, 그 사실이 빈 목록에 가려져 있었다.
      debugPrint('❌ 날짜별 스케줄 변경 요청 조회 실패: $e');
      rethrow;
    }
  }

  /// 스케줄 변경 요청 승인
  ///
  /// 타입별 Application 배열 필드 업데이트 (트랜잭션 내 원자 처리):
  ///   · LEAVE / NO_WORK → leaveDates 추가: isLeaveDateOn=true → 당일 명단·출근 차단
  ///   · EXTRA_WORK      → extraWorkDates 추가: isExtraWorkDateOn=true → 비근무 요일 출근 허용
  ///   · CANCEL_LEAVE    → leaveDates 제거 [B1 수정]: 미제거 시 isLeaveDateOn=true 유지 → 출근 불가 상태 고착
  ///   · CANCEL_EXTRA    → extraWorkDates 제거 : 미제거 시 isExtraWorkDateOn=true 유지 → 당일 명단 잔류
  ///
  /// ⚠️ CANCEL_LEAVE/CANCEL_EXTRA 분기를 수정할 때 removeWhere 누락 금지.
  ///    누락 시 근무자가 출근 불가 상태에 빠지거나 비근무일에 명단에 표시되는 문제 재발.
  /// 스케줄 변경 요청 승인
  /// callableApproveScheduleChangeRequest CF로 이전 — respondedByUid CF 직접 기록 + assertBizAdmin 권한 검증
  /// 이전 이유:
  ///  1. respondedByUid를 클라이언트가 설정 → 다른 관리자 UID 위조 가능 (M5 취약점)
  ///  2. 트랜잭션 내 businessId 권한 검증 없이 rules에만 의존 → CF assertBizAdmin으로 강화
  Future<bool> approveScheduleChangeRequest({
    required String requestId,
  }) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableApproveScheduleChangeRequest, {
        'requestId': requestId,
        'action': 'APPROVED',
      });

      debugPrint('✅ 스케줄 변경 요청 승인 완료 (CF): $requestId');
      // 캐시 무효화: 관리자 기기에는 근무자의 "내 지원 목록" 캐시가 없으므로 no-op
      return true;
    } catch (e) {
      // [impl_42 · 12-06 감사2] 모든 실패를 올린다 — 화면이 보류(requestHeldMessageOf)·이미 처리됨·결과 모름을 구분한다.
      if (e.toString().contains('이미 처리된 요청')) {
        debugPrint('⚠️ 이미 처리된 요청: $requestId');
      } else {
        debugPrint('❌ 스케줄 변경 요청 승인 실패: $e');
      }
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 이미 처리됨·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 스케줄 변경 요청 거절
  /// callableApproveScheduleChangeRequest CF로 이전 (action=REJECTED)
  Future<bool> rejectScheduleChangeRequest({
    required String requestId,
    String? rejectReason,
  }) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableApproveScheduleChangeRequest, {
        'requestId': requestId,
        'action': 'REJECTED',
        if (rejectReason != null) 'rejectReason': rejectReason,
      });

      debugPrint('✅ 스케줄 변경 요청 거절 완료 (CF): $requestId');
      return true;
    } catch (e) {
      // [impl_42 · 12-06 감사2] 모든 실패를 올린다 — 화면이 보류(requestHeldMessageOf)·이미 처리됨·결과 모름을 구분한다.
      if (e.toString().contains('이미 처리된 요청')) {
        debugPrint('⚠️ 이미 처리된 요청: $requestId');
      } else {
        debugPrint('❌ 스케줄 변경 요청 거절 실패: $e');
      }
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 이미 처리됨·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }
  /// 🔔 스케줄 변경 요청 알림 전송 (관리자에게)
  Future<void> _sendScheduleChangeRequestNotification({
    required String businessId,
    required String requesterName,
    required String requestType,
    required DateTime targetDate,
    required String requestId,
    String? reason,
  }) async {
    try {
      // 사업장 관리자 UID 조회
      final businessDoc = await _firestore.collection('businesses').doc(businessId).get(const GetOptions(source: Source.server));
      if (!businessDoc.exists) return;
      
      final adminIds = List<String>.from(businessDoc.data()?['adminIds'] as List? ?? []);
      if (adminIds.isEmpty) {
        final fallback = businessDoc.data()?['ownerId'] as String?;
        if (fallback != null && fallback.isNotEmpty) adminIds.add(fallback);
      }
      if (adminIds.isEmpty) return;

      await Future.wait(adminIds.map((adminUid) => createNotification(
        NotificationModel.createScheduleChangeRequested(
          userId: adminUid,
          requesterName: requesterName,
          requestType: requestType,
          targetDate: targetDate,
          requestId: requestId,
          businessId: businessId,
          reason: reason,
        ),
      )));

      debugPrint('🔔 스케줄 변경 요청 알림 전송 완료 → 관리자: ${adminIds.length}명');
    } catch (e) {
      debugPrint('⚠️ 스케줄 변경 요청 알림 전송 실패: $e');
    }
  }

  // _sendScheduleChangeApprovedNotification, _sendScheduleChangeRejectedNotification 삭제
  // callableApproveScheduleChangeRequest CF가 알림을 직접 전송하므로 클라이언트 알림 함수 불필요

  /// 스케줄 변경 요청 취소
  /// callableCancelScheduleChangeRequest
  ///   이전 이유: applications leaveDates/extraWorkDates가 rules에서 명시적으로 보호되지 않아
  ///             관리자가 임의 배열로 덮어쓸 수 있었음. CF Admin SDK로 이전 후 차단 가능.
  Future<bool> cancelScheduleChangeRequest({
    required String requestId,
  }) async {
    GlobalLoadingController.show('처리 중...');
    try {
      await ApiTransport.instance.callRaw(ApiFns.callableCancelScheduleChangeRequest, {'requestId': requestId});
      debugPrint('✅ 스케줄 변경 요청 취소 완료: $requestId');
      return true;
    } on FirebaseFunctionsException catch (e) {
      debugPrint('❌ 스케줄 변경 요청 취소 CF 오류: ${e.code} / ${e.message}');
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 이미 처리됨·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } catch (e) {
      debugPrint('❌ 스케줄 변경 요청 취소 실패: $e');
      rethrow; // [12-06 감사2 F4] false 로 접지 않는다 — 화면이 이미 처리됨·결과 모름을 구분해 말한다(requestActionErrorMessage).
    } finally {
      GlobalLoadingController.hide();
    }
  }

  /// 사업장 주간 출근 기록 일괄 조회 (userId → AttendanceModel 리스트, CF 프록시)
  Future<Map<String, List<AttendanceModel>>> getWeeklyAttendanceByBusiness({
    required String businessId,
    required DateTime weekStart,
    required DateTime weekEnd,
  }) async {
    try {
      // 주간 창의 양 끝도 KST 영업일 경계다.
      final (start, _) = FormatHelper.kstDayRange(weekStart);
      final (_, end) = FormatHelper.kstDayRange(weekEnd);
      final records = await _callableGetAdminAttendances(
        businessId: businessId,
        startDate: start,
        endDate: end,
      );
      final map = <String, List<AttendanceModel>>{};
      for (final att in records) {
        map.putIfAbsent(att.userId, () => []).add(att);
      }
      return map;
    } catch (e) {
      // [R8-P7.2] 근태다. 조회가 실패했는데 빈 맵을 돌려주면
      //   "그 주에 아무도 출근하지 않았다"와 구분되지 않는다.
      debugPrint('❌ 주간 출근 기록 조회 실패: $e');
      rethrow;
    }
  }

}
