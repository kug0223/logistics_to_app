part of 'user_provider.dart';

// UserProvider 본문 중 세션 흐름(로그인 · 사용자 불러오기 · 로그아웃 · 선택 사업장 권한 구독) —
//   1,500줄 기준(정리 기준 3)으로 옮겼다. 클래스에는 같은 이름의 얇은 껍데기가 남는다(시험 대역이 그 이름을 그대로 덮어쓴다).
//   동작 변경 0: 본문은 그대로이고, 클래스의 정적 멤버만 `UserProvider.` 를 붙였다(확장 안에서는 이름만으로 보이지 않는다).
extension _UserProviderSession on UserProvider {
  void _startMemberPermsListenerImpl(String businessId, String uid) {
    // BUG-7 수정: 새 리스너 연결 전에 구 리스너를 먼저 취소 → 구 사업장 이벤트가 새 권한을 덮어쓰는 경쟁조건 방지
    _memberPermsSub?.cancel();
    _memberPermsBusinessId = businessId;
    _memberPermsSub = FirebaseFirestore.instance
        .collection('businesses')
        .doc(businessId)
        .collection('members')
        .doc(uid)
        .snapshots()
        .listen((snap) {
      if (_disposed) return;
      try {
        final data = snap.data();
        if (data != null) {
          // 권한은 멤버 문서의 'permissions' 서브맵 안에 있음 (getMemberPermissions와 동일 구조)
          _memberPermissions = MemberPermissions.fromMap(
              (data['permissions'] as Map<String, dynamic>?) ?? {});
          _selectedPermsReadFailed = false; // [R6 J23] 새 정상 snapshot 이 지난 읽기 실패를 해소
          // [POSTING-V2-03B.1] Posting UI는 02G.1 이후 canonical map을 본다.
          //   이 listener가 _memberPermissions만 갱신하던 탓에, 실시간으로
          //   들어온 권한 회수가 공고 탭·카드에 반영되지 않았다.
          //   같은 snapshot으로 map도 정렬한다 — 새 listener도, 새 read도 없다.
          _setBusinessPermission(businessId, _memberPermissions);
          // [CROSS-DOMAIN-R5.1F.4] 선택 사업장 값도 신선도를 남긴다 —
          //   대상 사업장 구독과 같은 축을 쓴다.
          _setPermissionWatchState(businessId, PermissionWatchState.verified);
        } else {
          // BUG-2 수정: 멤버 문서 삭제(권한 전면 해제) 시 캐시를 null로 초기화
          _memberPermissions = null;
          _selectedPermsReadFailed = false; // [R6 J23] 문서 없음 = 확인된 사실
          // [POSTING-V2-03B.1] membership 자체가 사라졌으므로 map에서도 제거한다.
          //   fail-closed: canForBusiness가 곧바로 false를 돌려준다.
          _setBusinessPermission(businessId, null);
          // [CROSS-DOMAIN-R5.1F.4] 문서가 없다는 것도 확인된 사실이다.
          _setPermissionWatchState(businessId, PermissionWatchState.verified);
          // membership 상실 → 모든 in-flight switchToAdminMode 무효화.
          // 원칙: "membership 상실 시 모든 in-flight switch는 즉시 stale 처리된다."
          // _switchGeneration++를 _isAdminMode 조건 바깥에 배치:
          //   · switchToAdminMode는 _isAdminMode=true를 첫 번째 await 이전 동기 실행으로 보장하므로
          //     현재 코드에서 _isAdminMode==false인 in-flight switch는 없음.
          //   · 그러나 미래 코드 변경(await 추가 등)에 대한 방어적 구조와
          //     "membership 상실 = 무조건 invalidation" 원칙의 정확한 표현을 위해 외부 배치.
          _switchGeneration++;
          // 관리자가 권한 회수(member 문서 삭제) 시 정리.
          // 단, 이 이벤트는 "**이 사업장** membership이
          //   사라졌다"는 뜻이지 "모든 SUB_ADMIN 자격이 사라졌다"가 아니다.
          //   배정이 [A, B]이고 B만 회수된 다중 사업장 SubAdmin을 A까지
          //   관리자 모드에서 내보내면 안 된다. 최신 배정을 확인한 뒤 판단한다.
          if (_isAdminMode) {
            // 이 사업장 listener는 더 의미가 없다 — 복구가 새 사업장에 다시 건다.
            _memberPermsSub?.cancel();
            _memberPermsSub = null;
    _memberPermsBusinessId = null;
            unawaited(_recoverFromSelectedMembershipLoss(businessId));
          }
        }
        notifyListeners();
      } catch (e) {
        debugPrint('⚠️ memberPerms 파싱 실패 (권한 유지): $e');
      }
    }, onError: (e) {
      // [CROSS-DOMAIN-R5.1F.4] 대상 사업장 구독과 같은 원칙이다.
      //
      //   Firestore의 listen 에러는 terminal이라 이 구독은 다시 snapshot을
      //   주지 않는다. 그런데 _memberPermsSub가 non-null로 남아 있으면
      //   _normalizeSelectedContext가 "이미 이 사업장을 보고 있다"고 판단해
      //   access refresh에서도 다시 붙이지 않는다 — 영영 죽은 채로 남는다.
      //   자리를 비워 기존 refresh 경로가 다시 붙일 수 있게 한다.
      //
      //   권한 값은 지우지 않는다(ERROR ≠ NO_PERMISSION). 대신 그 값이
      //   검증된 값이 아니라고 표시한다.
      debugPrint('⚠️ memberPerms 리스너 에러: $e');
      if (_disposed) return;
      _memberPermsSub?.cancel();
      _memberPermsSub = null;
      _memberPermsBusinessId = null;
      _setPermissionWatchState(businessId, PermissionWatchState.error);
      notifyListeners();
    });
  }

  Future<void> _loadUserDataImpl(String uid) async {
    // 세대 카운터: 이 호출이 최신임을 식별. signOut 또는 새 호출이 오면 _loadGeneration이 증가하여
    // 이 gen과 불일치 → stale load를 조기 종료.
    final gen = ++_loadGeneration;
    PerfLog.mark('user.load.start');
    // signIn/signUp 경로는 호출 전에 이미 _isLoading=true를 설정하지만,
    // initialize() 의 Auth 스트림 경로는 여기서 설정한다.
    if (!_isLoading) {
      _isLoading = true;
      notifyListeners();
    }
    try {
      // [.25 AUTH-BOUNDARY] 읽은 값은 세대 확인 **뒤에** 대입한다. 예전에는 먼저
      //   `_currentUser` 에 넣고 나서 세대를 봤기 때문에, 로그아웃 뒤 늦게 온 이전 계정
      //   응답이 사용자를 다시 세우거나 B 로그인 뒤 늦은 A 응답이 B 를 A 로 바꿨다(LOCAL 재현).
      // main 이 버전 판정과 겹쳐 미리 출발시킨 같은 uid 의 읽기가 있으면 그것을 1회 쓴다
      //   (시효 20초 · 실패하면 평소처럼 다시 읽는다). 아래 세대 검사·계정 판정은 그대로다.
      final prefetched = UserSnapshotPrefetch.take(uid);
      // [PERF-L12] 미리 읽기가 없으면 첫 App Check 토큰에 합류한 뒤 읽는다(이미 끝났으면 즉시 · 상한 8초).
      if (prefetched == null) await AppCheckReady.wait();
      if (_disposed || _loadGeneration != gen) return;
      final loaded = prefetched == null
          ? await _authService.getUserData(uid)
          : await prefetched.then<UserModel?>((u) => u,
              onError: (Object _) => _authService.getUserData(uid));
      PerfLog.mark('user.doc.done', () => {'found': loaded != null, 'prefetched': prefetched != null});
      if (_disposed) return; // dispose 후 결과를 반영하지 않음
      // stale request는 현재 state를 절대 변경하지 않는다.
      // "A load → B login 완료 → A stale 응답" 케이스에서 userB 상태를 훼손 방지.
      // signOut 및 authStateChanges(null)이 독립적으로 모든 logout state를 책임진다.
      if (_loadGeneration != gen) return;
      // 다른 계정으로 바뀌었으면 추천 표시 캐시를 버린다(키에 uid 가 있어도 세대째 폐기).
      if (_currentUser?.uid != loaded?.uid) unawaited(HomeRecommendCache.shared.invalidateAll());
      _currentUser = loaded;
      // [SA-MINWAGE.51] 앱 시작 때 최저시급 읽기는 로그인 전이라 설정을 받지 못했다(기기: 안내 10,320 / 설정 10,600).
      //   로그인된 사용자가 생긴 뒤 한 번 다시 읽는다 — 실패하면 기존 캐시·내장값(기존 동작) 그대로.
      if (loaded != null) unawaited(WageCalculator.loadMinimumWages());
      // 보험료율도 같다 — 로그인 전 읽기는 규칙(isLoggedIn)에 막혀 내장값이 남았다
      //   (기기: SA 저장 5.0% 인데 관리자 미리보기는 내장 4.75%).
      if (loaded != null) unawaited(InsuranceRateService.loadRates());

      // Auth session 존재하지만 users/{uid} 문서 없는 고아 세션 정리.
      // signIn() 경로는 auth_service.signIn()에서 이미 signOut+throw 처리됨.
      // 앱 재시작(authStateChanges auto-restore) 또는 refreshUserData 경로에서만 이 분기 도달.
      // 네트워크 오류는 getUserData가 rethrow → 아래 catch가 처리하므로 이 분기에는 미도달.
      //
      // showToast: false — 이 경로는 사용자가 의도한 로그아웃이 아님.
      //   (예전 외국인 가입의 임시 phone-auth 계정이 이 경로로 들어왔다 — 그 가입 화면 · 휴대폰 인증 서비스는 L1 12-04 삭제.)
      //   showToast: true이면 "로그아웃되었습니다" 토스트가 엉뚱한 화면 위에 오표시됨.
      if (_currentUser == null) {
        // 조건 없이 signOut 하지 않는다.
        //
        //   삭제가 마지막 Auth 단계에서 멈추면 이 상태가 남는다 —
        //   Auth 존재 · user 문서 없음 · tombstone 존재. 여기서 로그아웃하면
        //   다시 로그인해도 같은 자리로 돌아와 **삭제를 끝낼 수 없다.**
        //
        //   tombstone 이 없으면(= 삭제와 무관한 프로필 부재) 기존 동작을
        //   그대로 유지한다(§28).
        final recovery = await _authService.getDeletionRecoveryState();
        if (_disposed || _loadGeneration != gen) return;
        if (recovery != DeletionRecoveryState.none) {
          // UNKNOWN 도 세션을 유지한다 — 모른다를 "삭제 아님"으로 읽지 않는다.
          _deletionRecovery = recovery;
          _isLoading = false;
          notifyListeners();
          return;
        }
        await _authService.signOut(showToast: false); // Firebase Auth 세션만 정리 (경량, 토스트 없음)
        // authStateChanges(null) 핸들러가 _currentUser=null + _isLoading=false + notifyListeners() 처리
        return;
      }

      // user 문서는 살아 있지만 삭제 freeze 가 선 상태.
      //   일반 제품 화면으로 들어가면 안 된다 — 삭제를 재개할 화면으로 간다.
      //   `accountStatus` 는 user 문서가 있는 동안의 projection 이므로 여기서
      //   추가 조회 없이 그대로 쓴다.
      if (_currentUser?.accountStatus == 'deleting') {
        _currentUser = null;
        _deletionRecovery = DeletionRecoveryState.required;
        _error = null;
        _isLoading = false;
        notifyListeners();
        return;
      }
      // 정상 계정으로 확인됐다 — 이전 재개 상태를 남겨 두지 않는다.
      _deletionRecovery = DeletionRecoveryState.none;

      // pending / registration_pending(옛 가입 미완료) 계정 방어 — 자동 복원 경로에서도 AuthWrapper 가
      // 메인화면으로 이동하지 않도록 _currentUser 를 세팅하지 않고 조기 반환한다.
      // [L1 · 12-04] 아이디 로그인은 이 계정의 세션을 끊고 안내한다(AuthService.signIn · LoginGate.incompleteLegacy).
      final acStatus = _currentUser?.accountStatus;
      if (acStatus == 'pending' || acStatus == 'registration_pending') {
        _currentUser = null;
        // [V3] '슈퍼관리자 승인' 메시지 제거 — 자동 가입 완료 flow 사용
        _error = null; // 에러 메시지 없음 — 로그인 화면으로 남는다
        _isLoading = false;
        notifyListeners();
        return;
      }

      // 자동 복원·custom token 로그인도 아이디 로그인과 **같은**
      //   계정 상태 판정을 지난다(이용 차단 · 거절 · 기간 제한 → 세션 정리). 삭제 진행 중(deleting)은 위에서
      //   이미 삭제 재개로 보냈고, 가입 미완료(pending)도 위 분기가 처리한다. 업무 gate 는 서버가 따로 본다.
      final gate = LoginGate.fromUser(_currentUser!);
      if (gate.signsOut) {
        debugPrint('🚫 [_loadUserData] 계정 상태로 세션 정리: ${gate.kind}');
        _currentUser = null;
        _error = gate.message;
        _isLoading = false;
        await _authService.signOut(showToast: false);
        if (_disposed) return;
        notifyListeners();
        return;
      }

      if (_currentUser != null) {
        // 스냅샷: await 이후 signOut() 경쟁조건으로 _currentUser가 null이 될 수 있음
        final user = _currentUser!;

        // 알림 Provider 초기화
        _notificationProvider?.setUser(user.uid);

        // FCM 초기화 + 하위 관리자 권한 로드 병렬 실행 (서로 독립)
        if (user.isSubAdmin) {
          final prefs = await SharedPreferences.getInstance();
          if (_loadGeneration != gen) return; //

          // 마지막 선택 사업장 복원 (단일/다중 모두)
          // SA-05: 재진입 시에도 포함 여부 재검증 — 제거된 사업장 ID 유지 방지
          final currentSel = _selectedSubAdminBusinessId;
          if (currentSel != null && !user.subAdminBusinessIds.contains(currentSel)) {
            _selectedSubAdminBusinessId = null;
          }
          // [R6 J13] 계정별 키 — 옛 기기 단위 키는 이 계정 키가 없고 범위 안일 때만 한 번 옮기고 지운다.
          await UserProvider._migrateSubAdminLegacyKeys(prefs, user.uid, user.subAdminBusinessIds);
          if (_loadGeneration != gen) return;
          if (_selectedSubAdminBusinessId == null) {
            final saved = prefs.getString(UserProvider.subAdminLastBizKeyFor(user.uid));
            if (saved != null && user.subAdminBusinessIds.contains(saved)) {
              _selectedSubAdminBusinessId = saved;
            }
          }

          // 앱 재시작 후에도 관리자 모드 상태 복원
          final savedIsAdminMode = prefs.getBool(UserProvider.subAdminIsAdminModeKeyFor(user.uid)) ?? false;
          _isAdminMode = savedIsAdminMode;

          final activeBizId = _selectedSubAdminBusinessId ?? user.subAdminBusinessIds.firstOrNull;

          // FCM은 일단 false로 초기화, permissions 로드 완료 후 실제 모드 반영 (race 방지)
          // [PERF-L2 · 판정289 §2] FCM(권한 창·토큰 등록)은 홈 진입을 막지 않는다 — 독립 진행 ·
          //   오류 관찰 · 세대 검사(_runAuxInit). 권한 요청 **시점**은 그대로(지금 출발).
          //   홈 진입은 아래 서브관리자 권한·사업장 이름·저장 모드 판정이 끝난 뒤다.
          _runAuxInit(gen, 'fcm', () => FCMService().initialize(user.uid, isAdmin: false));
          final permsFuture = activeBizId != null
              ? MemberService().getMemberPermissions(activeBizId, uid)
              : Future.value(null);
          final namesFuture = user.subAdminBusinessIds.length > 1
              ? FirestoreService().getBusinessNames(user.subAdminBusinessIds)
              : Future.value(<String, String>{});
          // [POSTING-V2-02G.1] 배정 사업장별 권한 — 이름 배치와 같은 지점에서 한 번.
          final permMapFuture = _hydrateSubAdminPermissions(user, uid, gen: gen);
          // [ROOT-FUTURE] 나중에 await 하는(또는 앞에서 return 하면 아예 await 하지 않는) future — 먼저 실패해도 '처리되지 않은 오류'(Crashlytics fatal)로 새지 않게. await 하는 곳은 그대로 같은 오류를 받는다.
          namesFuture.ignore();
          permMapFuture.ignore();

          // D1-20 수정: permsFuture 예외 시 외부 catch로 빠져 _permissionsLoaded=false 잔존 방지
          try {
            _memberPermissions = await permsFuture;
            _selectedPermsReadFailed = false;
          } catch (e) {
            debugPrint('⚠️ getMemberPermissions 실패: $e');
            _memberPermissions = null;
            _selectedPermsReadFailed = activeBizId != null; // [R6 J23] 못 읽음 ≠ 문서 없음
          }
          if (_loadGeneration != gen) return; //
          _permissionsLoaded = true;
          try {
            _subAdminBusinessNames = await namesFuture;
          } catch (e) { // err-ok: J14 선택 필드(사업장 이름)만 '이름 확인 불가 사업장' — 권한·모드 판정은 그대로(선택 시트 id 노출 0)
            debugPrint('⚠️ 서브관리자 사업장 이름 조회 실패: $e');
            _subAdminBusinessNames = {
              for (final id in user.subAdminBusinessIds) id: '이름 확인 불가 사업장',
            };
          }
          if (_loadGeneration != gen) return; //
          _subAdminBusinessNamesView = Map.unmodifiable(_subAdminBusinessNames);
          // [POSTING-V2-02G.1] 사업장별 실패는 내부에서 격리된다 — 여기서 throw 없음.
          await permMapFuture;
          if (_loadGeneration != gen) return; //

          // permissions 로드 완료 후 저장된 모드 상태를 FCM에 반영
          if (savedIsAdminMode) {
            FCMService().updateAdminStatus(true);
          }

          // D1-19 수정: dispose()가 _memberPermsSub?.cancel() 실행 후 이 라인에 도달하면
          // _startMemberPermsListener가 새 구독을 생성하고 어디서도 cancel()되지 않는 누수 발생.
          // _disposed 체크를 리스너 연결 전으로 이동하여 방지.
          if (_disposed || _loadGeneration != gen) return; // gen 체크 병합
          if (activeBizId != null) {
            _startMemberPermsListener(activeBizId, uid);
          }
        } else {
          _memberPermissions = null;
          _isAdminMode = false;

          if (user.isUser) {
            // FCM 초기화 + 미서명 계약서 로드 + homeRegion bootstrap 병렬 실행
            if (_contractFcmCallback == null) {
              _contractFcmCallback = () => refreshPendingContracts();
              FCMService().addUserContractRefreshListener(_contractFcmCallback!);
            }
            // [PERF-L2 · 판정289 §2] 셋 다 홈 진입의 전제가 아니다 — 예전에는 셋이 다 끝날 때까지
            //   (첫 로그인은 알림 권한 창 응답까지) 로딩을 풀지 않았다. 지금은 계정 판정이 끝나면
            //   홈을 연다. 각자 독립 상태·오류 관찰·세대 검사(_runAuxInit)를 가진다.
            //   · FCM: 권한 요청 시점 그대로(지금 출발) · 알림 탭 cold-start payload 는
            //     FCMService.consumeColdStartPayloadWhenReady 가 준비 완료 뒤 1회 소비한다.
            //   · 미서명 계약: pendingContractsStatus 가 LOADING/LOADED/PARTIAL/ERROR 를 따로 말한다
            //     (아직 모르는 것을 '미서명 없음'으로 접지 않는다).
            //   · homeRegion 보정: 늦게 끝나면 반영 후 알린다(세대가 바뀌었으면 쓰지 않는다).
            _runAuxInit(gen, 'fcm', () => FCMService().initialize(user.uid, isAdmin: false));
            _runAuxInit(gen, 'pendingContracts', () => refreshPendingContracts(joinInFlight: true));
            _runAuxInit(gen, 'homeRegion', () => _bootstrapHomeRegion(uid, user, gen: gen));
          } else {
            _runAuxInit(gen, 'fcm', () => FCMService().initialize(user.uid, isAdmin: UserProvider._isAdminRole(user)));
          }
        }
      }

      PerfLog.mark('user.core.ready', () => {'role': _currentUser?.roleString ?? 'none'});
      _isLoading = false;
      notifyListeners();
    } catch (e) {
      // [.25 AUTH-BOUNDARY] 낡은 로드의 실패는 지금 세션을 건드리지 않는다 — 로딩 해제·
      //   오류 표시·토큰 오류 자동 로그아웃이 새 사용자에게 적용되지 않게 한다.
      if (_disposed || _loadGeneration != gen) return;
      debugPrint('❌ 사용자 데이터 로드 실패: $e');
      _error = e.toString();
      _isLoading = false;

      if (e.toString().contains('invalid-user-token') ||
          e.toString().contains('user-token-expired') ||
          e.toString().contains('user-not-found')) {
        debugPrint('🔄 유효하지 않은 토큰 - 자동 로그아웃');
        await signOut();
        return; // signOut()이 이미 notifyListeners() 처리함
      }

      // permission-denied: 삭제된 계정의 기기 캐시일 수 있음.
      // Firebase Auth reload()로 확인 — 실패하면 stale session → 자동 로그아웃.
      if (e.toString().contains('permission-denied')) {
        try {
          await FirebaseAuth.instance.currentUser?.reload();
        } catch (_) {
          debugPrint('🔄 삭제된 계정 캐시 감지 - 자동 로그아웃');
          await signOut();
          return;
        }
      }

      notifyListeners();
    }
  }

  Future<bool> _signInImpl(String username, String password) async {
    _isSigningIn = true;
    try {
      _isLoading = true;
      _error = null;
      notifyListeners();

      // [PERF-L12] 앱을 켜자마자 누른 로그인도 첫 App Check 토큰에 합류한다(대개 이미 끝나 즉시 통과).
      await AppCheckReady.wait();
      final user = await _authService.signIn(username, password);
      if (user != null) {
        // _loadUserData로 FCM·NotificationProvider·권한 초기화까지 한번에 처리
        // [LOGIN-INIT-SINGLE] 인증 직후 authStateChanges 가 같은 사용자의 로드를 이미 시작했고 그 뒤 다른
        //   로드·로그아웃이 없었으면 그 로드에 합류한다. 위 auth_service 확인(차단·가입 상태·제재)은 그대로 먼저 끝났다.
        //   합류한 로드가 이 사용자를 세우지 못했으면(읽기 실패 등) 예전처럼 한 번 더 읽는다.
        final joined = _signInLoad;
        _signInLoad = null;
        if (joined != null && joined.uid == user.uid && joined.gen == _loadGeneration) {
          await joined.future;
          if (_currentUser?.uid != user.uid || joined.gen != _loadGeneration) {
            await _loadUserData(user.uid);
          }
        } else {
          await _loadUserData(user.uid);
        }
        if (kDebugMode) debugPrint('✅ 로그인 성공: ${user.email}');
        return true;
      }
      
      _error = '로그인에 실패했습니다';
      return false;
    } catch (e) {
      // 삭제가 끝나지 않은 계정 — Auth 세션을
      //   유지한 채 재개 화면으로 보낸다. 로그인 → 로그아웃 루프를 만들지
      //   않는다.
      if (e is DeletionRecoveryRequiredException) {
        _deletionRecovery = DeletionRecoveryState.required;
        debugPrint('⚠️ [signIn] 탈퇴 미완료 계정 감지 — 삭제 재개 필요');
        return false;
      }
      // auth_service가 이미 사용자 친화적 메시지로 throw하므로 'Exception: ' prefix만 제거
      _error = e.toString().replaceFirst('Exception: ', '');
      debugPrint('❌ 로그인 실패: $e');
      return false;
    } finally {
      _isSigningIn = false;
      _signInLoad = null;
      // SP-M-1: _loadUserData 성공 시 내부에서 이미 _isLoading=false + notifyListeners 처리됨.
      // finally가 무조건 재호출하면 불필요한 이중 rebuild 발생 — _isLoading이 아직 true일 때만 정리.
      if (_isLoading) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _signInWithCustomTokenImpl(String customToken) async {
    _isSigningIn = true;
    try {
      _isLoading = true;
      _error = null;
      notifyListeners();

      await AppCheckReady.wait(); // [PERF-L12] signIn 과 같다
      final user = await _authService.signInWithCustomToken(customToken);
      if (user == null) {
        _error = '로그인에 실패했습니다';
        return false;
      }
      final joined = _signInLoad;
      _signInLoad = null;
      if (joined != null && joined.uid == user.uid && joined.gen == _loadGeneration) {
        await joined.future;
        if (_currentUser?.uid != user.uid || joined.gen != _loadGeneration) {
          await _loadUserData(user.uid);
        }
      } else {
        await _loadUserData(user.uid);
      }
      // 삭제 재개로 갔으면 currentUser 가 없다 — 로그인 성공으로 세지 않지만 세션은 유지된다.
      return _currentUser?.uid == user.uid;
    } catch (e) {
      if (e is DeletionRecoveryRequiredException) {
        _deletionRecovery = DeletionRecoveryState.required;
        return false;
      }
      _error = e.toString().replaceFirst('Exception: ', '');
      return false;
    } finally {
      _isSigningIn = false;
      _signInLoad = null;
      if (_isLoading) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _signOutImpl() async {
    try {
      // Ghost session 방지: 진행 중인 _loadUserData가 있으면 즉시 무효화
      _loadGeneration++;
      // [F317-SESSION] 로그아웃 **시작** 순간 세션 세대를 올린다(동기) — 이 뒤에 도착하는 옛 세션의
      //   읽기 묶음 응답·파생 이름·이름 조회는 반환·캐시 저장되지 않는다(아래 FCM 정리 await 를 기다리지 않는다).
      SessionEpoch.bump(reason: 'signOut');
      // 재개 상태를 들고 로그아웃하면 로그인 화면이
      //   아니라 재개 화면이 계속 뜬다. 세션이 끊기면 그 판정도 끝난다 —
      //   다음 로그인에서 서버에 다시 묻는다(tombstone 은 그대로 남는다).
      _deletionRecovery = DeletionRecoveryState.none;
      // [R7-P4.4E.2A] 첫 공고 준비 판정은 **그 계정의 것**이다.
      //   버리지 않으면 다음에 로그인한 관리자가 이전 사람의 사업장 기준
      //   판정을 잠시 보게 된다. 그 값으로 '공고 등록' 버튼이 뜨거나
      //   사라지면, 남의 사업장 상태로 내 행동이 정해지는 셈이다.
      FirstPostingReadinessStore.reset();
      // 추천 표시 캐시 — 로그아웃(성공·실패)마다 세대를 올리고 지운다(같은 uid 재로그인도 옛 값 0).
      unawaited(HomeRecommendCache.shared.invalidateAll());
      // 알림 Provider 정리
      _notificationProvider?.clearUser();

      // FCM USER 계약서 갱신 콜백 해제
      if (_contractFcmCallback != null) {
        FCMService().removeUserContractRefreshListener(_contractFcmCallback!);
        _contractFcmCallback = null;
      }

      _memberPermsSub?.cancel();
      _memberPermsSub = null;
    _memberPermsBusinessId = null;

      // FCM 토큰 삭제 — [.68] 오프라인이면 서버 확인을 기다리다 로그아웃이 멈췄다. 정리는 시도하되 상한을 둔다.
      // [.69] 기기 토큰도 폐기 — 문서 정리가 오프라인으로 못 끝나도 다음 계정에 같은 토큰이 붙지 않게.
      await FCMService().clearToken(networkTimeout: const Duration(seconds: 4), revokeDevice: true);

      // D1-18 수정: 로그아웃 시 SharedPreferences 서브어드민 키 삭제
      // 미삭제 시 다른 계정이 같은 기기에서 로그인하면 이전 계정의 isAdminMode가 이월됨
      //   [R6 J13] 계정별 키로 좁혔다 — 이 계정의 모드 키를 지우고(다음 로그인은 근무자 모드로 시작), 남은 옛 기기 키도 지운다.
      //   선택 사업장은 계정별이라 다른 계정으로 새지 않는다(같은 계정 재로그인 때 이어 쓴다).
      final prefs = await SharedPreferences.getInstance();
      final outUid = _currentUser?.uid;
      if (outUid != null) await prefs.remove(UserProvider.subAdminIsAdminModeKeyFor(outUid));
      await prefs.remove(UserProvider._kSubAdminIsAdminModeLegacyKey);
      await prefs.remove(UserProvider._kSubAdminLastBizLegacyKey);

      await _authService.signOut();
      _currentUser = null;
      _memberPermissions = null;
      _permissionsLoaded = false;
      _isAdminMode = false;
      _selectedSubAdminBusinessId = null;
      _subAdminBusinessNames = {};
      _subAdminBusinessNamesView = const {};
      _clearSubAdminPermissionMap();
      _pendingContracts = [];
      _pendingContractsSeq++; // 로그아웃 전에 출발한 미서명 조회는 쓰지 않는다
      _pendingContractsInFlight = null;
      _pendingContractsStatus = PendingContractsStatus.unknown;
      _signInLoad = null; // [LOGIN-INIT-SINGLE] 로그아웃 전 로그인 로드에 합류하지 않는다
      _error = null;
      _isLoading = false;

      // [특이사항] 로그아웃 시 FirestoreService 메모리 캐시 정리.
      // Firestore 오프라인 영속성 캐시(clearPersistence)는 활성 리스너와 충돌 위험이 있어
      // 호출 시점이 제한적이다 — 메모리 캐시(_userCache 등)만 정리한다.
      // 같은 기기에서 다른 계정으로 로그인 시 이전 사용자의 캐시된 사용자 정보 노출 방지.
      FirestoreService().clearCache();

      debugPrint('✅ 로그아웃 성공');
      notifyListeners();
      // goHome()이 AuthWrapper를 스택에서 제거한 경우에도 로그인 화면으로
      // 이동하도록 popUntil 대신 AuthWrapper를 새로 push하는 방식 사용.
      redirectToLogin();
      // [AUD-10 M2·M3 · impl_70] 이미지 캐시(메모리·디스크)와 플러그인 공유 사본(cache/share_plus · cache/share)을 비운다.
      //   로그인 화면으로 바꾼 뒤에 부른다 — 디스크 정리는 기다리지 않는다(로그아웃을 늦추지 않는다).
      SensitiveCacheCleanup.onSignOut();
    } catch (e) {
      debugPrint('❌ 로그아웃 실패: $e');
      // 로그아웃 실패해도 로컬 상태는 초기화
      _notificationProvider?.clearUser();
      if (_contractFcmCallback != null) {
        FCMService().removeUserContractRefreshListener(_contractFcmCallback!);
        _contractFcmCallback = null;
      }
      _memberPermsSub?.cancel();
      _memberPermsSub = null;
    _memberPermsBusinessId = null;
      _currentUser = null;
      _memberPermissions = null;
      _permissionsLoaded = false;
      _isAdminMode = false;
      _selectedSubAdminBusinessId = null;
      _subAdminBusinessNames = {};
      _subAdminBusinessNamesView = const {};
      _clearSubAdminPermissionMap();
      _pendingContracts = [];
      _pendingContractsSeq++; // 로그아웃 전에 출발한 미서명 조회는 쓰지 않는다
      _pendingContractsInFlight = null;
      _pendingContractsStatus = PendingContractsStatus.unknown;
      _signInLoad = null; // [LOGIN-INIT-SINGLE] 로그아웃 전 로그인 로드에 합류하지 않는다
      _error = null;
      FirestoreService().clearCache();
      notifyListeners();
      redirectToLogin();
      SensitiveCacheCleanup.onSignOut(); // 실패 갈래도 같은 정리
    }
  }
}
