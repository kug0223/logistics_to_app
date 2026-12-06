import 'dart:async';
import 'app_version_service.dart';
import '../utils/perf_log.dart';
import 'cold_start_readiness.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'fcm_token_revoker.dart';
import 'fcm_token_registrar.dart';
import '../api/alfit_api.dart';
import '../screens/common/notification_screen.dart';
import '../screens/contract/contract_sign_screen.dart';
import '../screens/user/my_applications_screen.dart';
import '../screens/user/interim_settlement_result_destination.dart';
import '../screens/user/worker_notification_destination.dart'; // [12-06 FSM P7] 알림함과 같은 근로자 목적지 판정
import '../screens/common/document_management_screen.dart';
import '../screens/user/my_schedule_screen.dart';
import '../screens/user/user_contracts_screen.dart';
import '../screens/user/attendance_check_screen.dart';
import '../screens/user/my_reviews_screen.dart';
import '../screens/common/job_posting_screen.dart';         // [Phase 8.1C] toMatch 공고 상세 진입
import 'contract_service.dart';
import 'firestore_service.dart';
import '../models/core/employment_contract_model.dart';
import '../models/core/notification_model.dart';
import '../utils/admin_tab_switcher.dart';
import '../utils/app_navigator_observer.dart';

/// FCM 푸시 알림 서비스
class FCMService {
  static final FCMService _instance = FCMService._internal();
  factory FCMService() => _instance;
  FCMService._internal();

  final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  // [.69 FCM-DEVICE-REVOKE] 로그아웃 때 기기 토큰 폐기 — 다음 계정에 같은 토큰이 붙지 않게(fcm_token_revoker.dart).
  static const String _kRevokePendingKey = 'fcm_device_token_revoke_pending';
  static const Duration _kRevokeWait = Duration(seconds: 4);
  late final DeviceTokenRevoker _revoker = DeviceTokenRevoker(
    deleteToken: () => _messaging.deleteToken(),
    readPending: () async => (await SharedPreferences.getInstance()).getBool(_kRevokePendingKey) ?? false,
    writePending: (v) async {
      final p = await SharedPreferences.getInstance();
      v ? await p.setBool(_kRevokePendingKey, true) : await p.remove(_kRevokePendingKey);
    },
  );

  /// 앱 시작 — 이전 로그아웃이 끝내지 못한 기기 토큰 폐기를 이어서 한다(로그인하지 않아도).
  /// 결과는 표식으로 남는다. 로그인은 [initialize] 에서 이 폐기를 다시 기다린다.
  Future<bool> settlePendingRevoke() => _revoker.settle(timeout: const Duration(seconds: 10));

  String? _currentUserId;
  bool _currentUserIsAdmin = false;  // 역할 가드 판단용 (contractSigned 등)
  bool _isInitialized = false;
  bool _isInitializing = false;        // 중복 초기화 방지 플래그
  String? _pendingUserId;              // [118] 초기화 진행 중 계정 전환 요청 대기
  bool _notificationScreenVisible = false; // 알림 화면 중복 스택 방지 플래그
  StreamSubscription? _tokenRefreshSub;
  StreamSubscription? _onMessageSub;
  StreamSubscription? _onMessageOpenedAppSub;

  /// [Phase 9D] cold-start pending payload
  ///
  /// FCM terminated notification tap 또는 local notification terminated tap으로 앱이 시작된 경우,
  /// initialize() 시점에 Navigator/role root가 아직 마운트되지 않았을 수 있으므로
  /// 즉시 navigate하지 않고 여기에 저장한다.
  ///
  /// 소비: role root(UserRootScreen / BusinessAdminShell / AdminHomeScreen)의
  ///   initState → addPostFrameCallback → consumePendingColdStartPayload() 에서 정확히 1회 소비.
  /// 해제: clearToken()(로그아웃) 시 null로 초기화 (cross-account replay 방지).
  Map<String, dynamic>? _pendingColdStartPayload;
  
  /// [M-1] 외국인 계정 승인 시 UserProvider 전체 프로필 재로드 콜백
  /// refreshUserData()를 가리키는 단일 콜백 — 여러 구독자가 필요 없으므로 Set 아닌 단순 필드 사용
  VoidCallback? _userProfileRefreshCallback;

  /// [M-1] 외국인 계정 승인 FCM 수신 시 호출할 콜백 설정 (UserProvider.initialize에서 등록)
  /// UserProvider는 앱 수명 동안 지속되므로 별도 해제 불필요 (refreshUserData는 currentUser 없으면 no-op)
  void setUserProfileRefreshCallback(VoidCallback? callback) {
    _userProfileRefreshCallback = callback;
  }

  /// 관리자 데이터 갱신 콜백 (포그라운드 지원/취소 알림 수신 시 호출)
  final Set<VoidCallback> _adminRefreshCallbacks = {};

  void addAdminRefreshListener(VoidCallback callback) {
    _adminRefreshCallbacks.add(callback);
  }

  void removeAdminRefreshListener(VoidCallback callback) {
    _adminRefreshCallbacks.remove(callback);
  }

  void _notifyAdminRefresh() {
    for (final cb in _adminRefreshCallbacks) {
      cb();
    }
  }

  /// USER 홈 데이터 갱신 콜백 (지원 확정/거절 등 근무자 관련 FCM 수신 시 호출)
  final Set<VoidCallback> _userDataRefreshCallbacks = {};

  void addUserDataRefreshListener(VoidCallback callback) {
    _userDataRefreshCallbacks.add(callback);
  }

  void removeUserDataRefreshListener(VoidCallback callback) {
    _userDataRefreshCallbacks.remove(callback);
  }

  void _notifyUserDataRefresh() {
    for (final cb in _userDataRefreshCallbacks) {
      cb();
    }
  }

  /// USER 미서명 계약서 갱신 콜백 (contractSignRequested FCM 수신 시 호출)
  final Set<VoidCallback> _userContractRefreshCallbacks = {};

  void addUserContractRefreshListener(VoidCallback callback) {
    _userContractRefreshCallbacks.add(callback);
  }

  void removeUserContractRefreshListener(VoidCallback callback) {
    _userContractRefreshCallbacks.remove(callback);
  }

  void _notifyUserContractRefresh() {
    for (final cb in _userContractRefreshCallbacks) {
      cb();
    }
  }

  /// 전역 Navigator Key (main.dart에서 설정)
  GlobalKey<NavigatorState>? _navigatorKey;
  
  /// Navigator Key 설정
  void setNavigatorKey(GlobalKey<NavigatorState> key) {
    _navigatorKey = key;
  }

  /// 서브어드민 모드 전환 시 알람 라우팅 기준 갱신 (initialize 재호출 없이 플래그만 변경)
  void updateAdminStatus(bool isAdmin) {
    _currentUserIsAdmin = isAdmin;
  }

  /// FCM 초기화 (로그인 후 호출)
  /// [isAdmin] 관리자 여부 — contractSigned 등 역할 가드에 사용 (기본 false = USER로 간주)
  Future<void> initialize(String userId, {bool isAdmin = false}) async {
    _currentUserIsAdmin = isAdmin;
    if (_isInitialized && _currentUserId == userId) {
      debugPrint('ℹ️ FCM 이미 초기화됨: $userId');
      return;
    }
    if (_isInitializing) {
      if (_currentUserId != userId) {
        // [118] 다른 사용자로 전환 요청 — 현재 초기화 완료 후 재초기화
        _pendingUserId = userId;
        debugPrint('ℹ️ FCM 초기화 진행 중 — 계정 전환($userId) 대기 등록');
      } else {
        debugPrint('ℹ️ FCM 초기화 진행 중 — 중복 호출 무시');
      }
      return;
    }
    _pendingUserId = null;
    _isInitializing = true;
    // [PERF-L2 · 판정289 §2] 이 초기화의 세션 번호. 로그아웃(clearToken)·다음 초기화가 올리면
    //   아래 각 await 뒤의 늦은 continuation 은 권한·등록·리스너·payload 를 **아무것도 쓰지 않고** 멈춘다.
    //   홈이 이 초기화를 더는 기다리지 않으므로(UserProvider._runAuxInit) 로그아웃이 그 사이에 올 수 있다.
    final session = ++_session;
    bool stale() => session != _session;
    _coldStart.begin(session);

    try {
      _currentUserId = userId;

      // 1. 알림 권한 요청
      final authorized = await _requestPermission();
      PerfLog.mark('fcm.permission.done', () => {'granted': authorized});
      if (stale()) return;

      // 2. 로컬 알림 초기화 (포그라운드용)
      await _initializeLocalNotifications();
      if (stale()) return;

      // 3. FCM 토큰 저장 — 권한 거부 시 저장하지 않음 (불필요한 FCM 발송 비용 방지)
      //   [.69] 이전 계정의 기기 토큰 폐기가 남아 있으면 먼저 끝낸다 — 못 끝내면 이번에는 등록하지 않는다
      //   (같은 토큰이 두 계정에 붙으면 이전 계정 알림이 이 기기로 온다). 다음 로그인·앱 시작이 다시 시도한다.
      // [N3R · 판정303r] 이 로그인의 FCM 세션 — 등록·해제 요청에 싣는다(서버가 세대·세션으로 수락 순서를 정한다).
      //   세대는 기기에 저장한 단조 값이다. 늦게 끝난(낡은) 초기화는 세션을 남기지 않는다.
      final fcmSession = await _nextFcmSession();
      if (stale()) return;
      _fcmSession = fcmSession;

      final revokeSettled = await _revoker.settle(timeout: _kRevokeWait);
      PerfLog.mark('fcm.revoke.settled', () => {'ok': revokeSettled});
      if (stale()) return;
      if (!revokeSettled) debugPrint('⚠️ FCM 이전 토큰 폐기 미완료 — 이번 로그인은 토큰 등록을 미룬다');
      if (authorized && revokeSettled && _currentUserId == userId) {
        await _saveToken(expectUid: userId, session: session);
        PerfLog.mark('fcm.token.done');
      }
      if (stale()) return;

      // 4. 토큰 갱신 리스너
      _tokenRefreshSub?.cancel();
      _tokenRefreshSub = _messaging.onTokenRefresh.listen(
        (newToken) async { await _updateToken(newToken); },
        onError: (e) => debugPrint('⚠️ FCM 토큰 갱신 스트림 에러: $e'),
      );

      // 5. 포그라운드 메시지 리스너
      _onMessageSub?.cancel();
      _onMessageSub = FirebaseMessaging.onMessage.listen(
        _handleForegroundMessage,
        onError: (e) => debugPrint('⚠️ FCM 포그라운드 메시지 스트림 에러: $e'),
      );

      // 6. 백그라운드 메시지 클릭 리스너
      _onMessageOpenedAppSub?.cancel();
      _onMessageOpenedAppSub = FirebaseMessaging.onMessageOpenedApp.listen(
        _handleMessageOpenedApp,
        onError: (e) => debugPrint('⚠️ FCM 앱 열기 메시지 스트림 에러: $e'),
      );

      // 7. cold-start pending payload 감지 (Phase 9D)
      // 즉시 navigate하지 않고 저장 — role root 가 [consumeColdStartPayloadWhenReady] 로 준비 완료 뒤 정확히 1회 소비.
      // 7a. FCM terminated notification tap
      final initialMessage = await _messaging.getInitialMessage();
      if (stale()) return;
      if (initialMessage != null) {
        debugPrint('🔔 FCM cold-start tap: ${initialMessage.notification?.title}');
        _pendingColdStartPayload = Map<String, dynamic>.from(initialMessage.data);
        debugPrint('📌 FCM cold-start payload 저장: $_pendingColdStartPayload');
      }
      // 7b. Local notification terminated tap (포그라운드 수신 후 앱 종료, 이후 탭)
      // FCM payload가 이미 있으면 건너뜀 — 둘은 mutually exclusive이지만 방어 처리
      if (_pendingColdStartPayload == null) {
        try {
          final launchDetails = await _localNotifications.getNotificationAppLaunchDetails();
          if (stale()) return;
          if (launchDetails?.didNotificationLaunchApp == true) {
            final lpayload = launchDetails!.notificationResponse?.payload;
            if (lpayload != null && lpayload.isNotEmpty) {
              final data = Map<String, dynamic>.from(jsonDecode(lpayload) as Map);
              _pendingColdStartPayload = data;
              debugPrint('📌 local notification cold-start payload 저장');
            }
          }
        } catch (e) {
          debugPrint('⚠️ getNotificationAppLaunchDetails 실패 (무시): $e');
        }
      }

      _isInitialized = true;
      debugPrint('✅ FCM 초기화 완료: $userId');
    } catch (e) {
      debugPrint('❌ FCM 초기화 실패: $e');
      // [PERF-L2] 낡은 세션의 실패가 지금 세션의 상태·구독을 지우지 않는다.
      if (!stale()) {
        _currentUserId = null;
        await _tokenRefreshSub?.cancel();
        await _onMessageSub?.cancel();
        await _onMessageOpenedAppSub?.cancel();
        _tokenRefreshSub = null;
        _onMessageSub = null;
        _onMessageOpenedAppSub = null;
      }
    } finally {
      // [PERF-L2] cold-start 준비는 성공·실패·세션 취소 모두 **끝난 상태**다 — 기다리는 root 를 붙들지 않는다.
      if (_coldStart.settle(session)) {
        PerfLog.mark('fcm.coldstart.ready', () => {'payload': _pendingColdStartPayload != null});
      }
      // 낡은 세션은 지금 세션의 초기화 플래그·대기 전환을 건드리지 않는다.
      if (!stale()) {
        _isInitializing = false;
        // [118] 초기화 중 계정 전환 요청이 있었으면 재초기화
        final pending = _pendingUserId;
        _pendingUserId = null;
        if (pending != null && pending != _currentUserId) {
          debugPrint('🔄 FCM 계정 전환 재초기화: $pending');
          await initialize(pending);
        }
      }
    }
  }

  // ── [PERF-L2 · 판정289 §2] cold-start payload 준비 ─────────────────────────
  //
  //   예전에는 UserProvider 가 FCM 초기화를 다 기다린 뒤 홈을 열었고, role root 가 첫 프레임에
  //   payload 를 꺼냈다. 이제 홈이 먼저 열리므로 root 가 payload 저장 전에 꺼내면 알림 탭이 사라진다.
  //   그래서 (uid, session) 에 묶인 준비 future 를 두고, root 는 그 완료 뒤 재검사하고 1회 소비한다.
  //   timeout 은 두지 않는다 — 준비는 성공·실패·로그아웃 모두에서 반드시 끝난다(finally · clearToken).

  /// 초기화 세션 번호 — initialize 시작·clearToken 마다 증가.
  int _session = 0;
  final ColdStartReadiness _coldStart = ColdStartReadiness();

  /// role root(UserRootScreen · BusinessAdminShell · super_admin AdminHomeScreen)가 부른다.
  ///
  ///   준비가 끝난 뒤 ① root 가 아직 살아 있고([isActive]) ② 세션이 그대로이며 ③ 현재 FCM 사용자가
  ///   [uid] 이고 ④ 버전 차단이 아닐 때만 [consumePendingColdStartPayload] 로 **1회** 소비한다.
  ///   준비 중 세션이 바뀌면(계정 전환 재초기화) 새 준비를 한 번 더 기다린다. 로그아웃이면 소비 0.
  ///   payload 없음 · 조회 실패 · 세션 취소는 모두 끝(terminal)이다 — 홈 로딩을 붙들지 않는다.
  Future<void> consumeColdStartPayloadWhenReady({
    required String? uid,
    required bool Function() isActive,
  }) async {
    if (uid == null) return;
    final ok = await _coldStart.waitFor(
      stillValid: (session) =>
          isActive() &&
          session == _session && // 로그아웃(clearToken)이면 세션이 올라가 있다
          _currentUserId == uid &&
          !AppVersionService.entryBlocked,
    );
    if (ok) consumePendingColdStartPayload();
  }

  /// 알림 권한 요청 — authorized/provisional이면 true 반환
  Future<bool> _requestPermission() async {
    final settings = await _messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    debugPrint('📱 알림 권한 상태: ${settings.authorizationStatus}');
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  /// 로컬 알림 초기화
  Future<void> _initializeLocalNotifications() async {
    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _localNotifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    // Android 알림 채널 생성
    const androidChannel = AndroidNotificationChannel(
      'alfit_notifications',
      'ALfit 알림',
      description: 'ALfit 앱 알림',
      importance: Importance.high,
    );

    await _localNotifications
        .resolvePlatformSpecificImplementation
            <AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(androidChannel);
  }

  /// FCM 토큰 저장
  Future<void> _saveToken({required String expectUid, required int session}) async {
    if (_currentUserId == null) return;

    final token = await _messaging.getToken();
    // [PERF-L2] getToken 을 기다리는 사이 로그아웃·계정 전환이 오면 등록하지 않는다(.69 순서 보존 —
    //   새 계정은 자기 초기화에서 폐기 settle 뒤 등록한다).
    if (session != _session || _currentUserId != expectUid) return;
    if (token != null) {
      await _updateToken(token);
    }
  }

  /// FCM 토큰 등록 — [N3 · AUD-11] 서버 callable(callableRegisterFcmToken) 단일 writer.
  ///   멀티 디바이스(최대 5) · 하위 호환 단일 필드 · 갱신 시각 · **다른 계정에서 같은 토큰 제거**는 서버가 한 거래로 한다.
  ///   앱은 users 문서의 토큰 필드를 직접 쓰지 않는다(fcm_token_registrar.dart).
  ///   호출 시점의 세션·uid 를 묶는다 — 로그아웃·계정 전환 뒤 늦은 등록(getToken·onTokenRefresh)은 보내지 않는다.
  Future<void> _updateToken(String token) async {
    final uid = _currentUserId;
    final fcmSession = _fcmSession;
    if (uid == null || fcmSession == null) return;
    final session = _session;
    final ok = await _tokenRegistrar.register(
      token,
      expectUid: uid,
      session: fcmSession,
      stillValid: () => session == _session && _currentUserId == uid && identical(_fcmSession, fcmSession),
    );
    debugPrint(ok ? '✅ FCM 토큰 등록 완료' : 'ℹ️ FCM 토큰 등록 생략·실패 — 다음 로그인·토큰 갱신에서 다시 한다');
  }

  /// [N3R] 이 로그인의 FCM 세션(initialize 가 만들고 clearToken 이 지운다).
  FcmSession? _fcmSession;
  static const String _kFcmSessionSeqKey = 'fcm_session_seq';

  /// [N3R] 다음 세션 — 세대 = max(기기 저장값 + 1, 지금 ms) 를 저장하고 돌려준다. 저장소 실패여도 지금 ms 로 진행.
  Future<FcmSession> _nextFcmSession() async {
    SharedPreferences? prefs;
    int? stored;
    try {
      prefs = await SharedPreferences.getInstance();
      stored = prefs.getInt(_kFcmSessionSeqKey);
    } catch (_) {}
    // clock-ok: 세션 세대 고유값(기기 저장값 + 1 과 지금 ms 중 큰 값) — 고정 시계면 세대가 겹친다
    final s = FcmSession.next(storedSeq: stored, nowMs: DateTime.now().millisecondsSinceEpoch);
    try {
      await prefs?.setInt(_kFcmSessionSeqKey, s.seq);
    } catch (_) {}
    return s;
  }

  late final FcmTokenRegistrar _tokenRegistrar = FcmTokenRegistrar(
    // [R2-T2] 서버 호출 창구(A2) — 이름(register/unregister)으로 명세를 찾아 같은 10초 · 응답 data 그대로.
    call: (name, data) => ApiTransport.instance.callRaw(ApiFns.all.firstWhere((f) => f.name == name), data,
        timeout: const Duration(seconds: 10)),
    authUid: () => FirebaseAuth.instance.currentUser?.uid,
  );

  /// 포그라운드 메시지 처리
  void _handleForegroundMessage(RemoteMessage message) {
    debugPrint('📩 포그라운드 메시지 수신: ${message.notification?.title}');

    final notification = message.notification;
    final title = notification?.title ?? message.data['title'] as String? ?? '';
    final body = notification?.body ?? message.data['body'] as String? ?? '';
    if (title.isNotEmpty || body.isNotEmpty) {
      _showLocalNotification(
        title: title,
        body: body,
        payload: jsonEncode(message.data),
      ).catchError((e) => debugPrint('⚠️ 로컬 알림 표시 실패: $e'));
    }

    final type = message.data['type'] as String? ?? '';

    // 지원/취소/계약서 서명 완료 알림 수신 시 관리자 화면 자동 갱신
    const adminRefreshTypes = {'newApplication', 'applicationCanceled', 'contractSigned', 'confirmationCanceled'};
    if (adminRefreshTypes.contains(type)) {
      _notifyAdminRefresh();
    }

    // 계약서 서명 요청 수신 시 USER 미서명 계약서 목록 갱신 (노란 바 즉시 표시)
    if (type == 'contractSignRequested') {
      _notifyUserContractRefresh();
    }

    // 지원 확정/거절·임금 확정 수신 시 USER 홈 데이터 갱신
    const userRefreshTypes = {'applicationConfirmed', 'applicationRejected', 'wageConfirmed'};
    if (userRefreshTypes.contains(type)) {
      _notifyUserDataRefresh();
    }

    // [M-1] 외국인 계정 승인 수신 시 UserProvider 전체 프로필 재로드
    // pending 상태의 외국인 사용자가 포그라운드에서 승인 FCM을 받으면
    // UserProvider.refreshUserData() 호출 → accountStatus active 감지 → AuthWrapper가 홈화면 전환
    if (type == 'foreignAccountApproved') {
      _userProfileRefreshCallback?.call();
    }
  }

  /// 로컬 알림 표시
  Future<void> _showLocalNotification({
    required String title,
    required String body,
    String? payload,
  }) async {
    const androidDetails = AndroidNotificationDetails(
      'alfit_notifications',
      'ALfit 알림',
      channelDescription: 'ALfit 앱 알림',
      importance: Importance.high,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _localNotifications.show(
      DateTime.now().microsecondsSinceEpoch.remainder(0x7FFFFFFF), // clock-ok: 로컬 알림 id 고유값
      title,
      body,
      details,
      payload: payload,
    );
  }

  /// 알림 탭 처리
  void _onNotificationTap(NotificationResponse response) => _handleTapPayload(response.payload);

  /// [AUD-5 ①-1 · impl_61] 시험용 진입 — 로컬 알림 탭과 같은 처리.
  @visibleForTesting
  void debugHandleTapPayload(String? payload) => _handleTapPayload(payload);

  /// [AUD-5 ①-1 · impl_61] 시험용 — 로그인 상태(FCM 현재 사용자)를 직접 둔다.
  @visibleForTesting
  set debugCurrentUserId(String? uid) => _currentUserId = uid;

  /// [AUD-5 ①-1 · impl_61] 이 payload 로 지금 이동해도 되는가.
  ///   로그아웃(현재 사용자 없음) → 이동 0 — 트레이에 남은 로컬 알림을 누르면 로그인 화면 위로 근로자 화면이 열렸다.
  ///   payload 에 받는 사람(`recipientUid`)이 있고 현재 사용자와 다르면 → 이동 0(계정 전환 뒤 이전 계정 알림).
  ///   `recipientUid` 가 없으면(구서버) 기존 동작 그대로.
  @visibleForTesting
  static bool payloadNavigable(Map<String, dynamic> data, String? currentUid) {
    if (currentUid == null) return false;
    final recipient = data['recipientUid'];
    if (recipient is String && recipient.isNotEmpty && recipient != currentUid) return false;
    return true;
  }

  void _handleTapPayload(String? payload) {
    debugPrint('🔔 알림 탭: $payload');
    // [AUD-5 ①-1] 로그아웃 상태면 어디로도 이동하지 않는다(알림 목록 폴백 포함).
    if (_currentUserId == null) {
      debugPrint('⛔ 로그인 전 알림 탭 — 이동하지 않는다');
      return;
    }
    if (payload != null && payload.isNotEmpty) {
      try {
        final data = Map<String, dynamic>.from(jsonDecode(payload) as Map);
        _navigateByPayload(data);
        return;
      // payload 파싱/네비게이션 실패 시 알림 목록으로 폴백 — 사용자 경험 보호
      } catch (_) {}
    }
    _navigateToNotificationScreen();
  }

  /// 백그라운드 메시지 클릭 처리 — payload type으로 세부 화면 이동
  void _handleMessageOpenedApp(RemoteMessage message) {
    debugPrint('📩 백그라운드 메시지 클릭: ${message.data}');
    _navigateByPayload(message.data);
  }

  /// FCM 목적지 push helper — 실제 root Navigator top route 기반 TOP dedupe 적용
  ///
  /// AppNavigatorObserver.instance.currentRouteName == 'fcm:$destinationKey' 일 때만
  /// push skip. 비-FCM route(anonymous MaterialPageRoute)가 top이면 push 허용.
  /// RouteSettings.name = 'fcm:$destinationKey' 설정 (내부 navigation metadata 용도).
  void _pushFcmScreen({
    required String destinationKey,
    required WidgetBuilder builder,
  }) {
    // [VERSION-GATE] 업데이트로 막아 둔 앱을 알림 한 번으로 열 수 없다 —
    //   딥링크는 차단 화면 **위로** push 되므로 여기서 멈춘다.
    if (AppVersionService.entryBlocked) {
      debugPrint("⛔ 최소 버전 미달 — 딥링크 이동을 막는다");
      return;
    }
    if (_navigatorKey?.currentState == null) return;
    final targetName = 'fcm:$destinationKey';
    // 실제 root navigator top route name과 비교 — _fcmKeyStack이 아닌 observer 기반
    if (AppNavigatorObserver.instance.currentRouteName == targetName) return;
    _navigatorKey!.currentState!.push(
      MaterialPageRoute(
        settings: RouteSettings(name: targetName),
        builder: builder,
      ),
    );
  }

  /// FCM data payload 기반 딥링크 라우팅
  void _navigateByPayload(Map<String, dynamic> data) {
    if (_navigatorKey?.currentState == null) return;
    // [AUD-5 ①-1 · impl_61] 모든 진입(로컬 탭 · 백그라운드 열기 · cold start 소비)의 공통 문 — 로그아웃 · 다른 수신자면 이동 0.
    if (!payloadNavigable(data, _currentUserId)) {
      debugPrint('⛔ 현재 사용자의 알림이 아니다 — 이동하지 않는다');
      return;
    }
    // [12-06 감사6 N-06] 푸시를 누른 것 = 그 알림을 연 것 — 목적지가 어디든 공통 문에서 한 번 읽음 처리한다.
    //   예전엔 공고 만료(toDetail) 한 분기만 처리해, 다른 화면으로 바로 간 알림은 알림함에 미읽음으로 남았다.
    //   notificationId 가 없는 payload 는 아무것도 하지 않는다(추정 금지 · 아래 함수 주석).
    _markNotificationReadFromPayload(data);
    // [CROSS-DOMAIN-R5.1A] 권한이 걸린 알림의 판정 기준은 언제나 type이다.
    //
    //   아래 switch는 screen을 먼저 본다. 인앱 dispatcher는 type을 먼저 본다.
    //   두 값이 어긋난 payload에서는 같은 알림이 서로 다른 목적지로 갈 수 있고,
    //   목적지가 다르면 적용되는 권한도 달라진다.
    //   그래서 관리자 맥락에서 권한이 걸린 타입은 screen을 보지 않고
    //   dispatcher로 넘긴다 — 판정은 한 곳에서만 일어난다.
    //   근로자 수신 경로(_currentUserIsAdmin == false)는 그대로 둔다.
    // [CROSS-DOMAIN-R5.1G.1] 여기에 `_currentUserIsAdmin &&`가 있었다.
    //
    //   그 값은 initialize/updateAdminStatus가 채우는 **캐시**다. 관리자 모드를
    //   벗어났거나 아직 갱신되지 않은 순간에는 false가 되고, 그러면 같은
    //   payload가 이 분기를 건너뛰어 screen 기준 worker route로 흘렀다.
    //   같은 알림이 캐시 상태 때문에 다른 도메인 화면으로 가는 것이고,
    //   목적지가 다르면 적용되는 권한도 달라진다.
    //
    //   판정은 캐시가 아니라 **type + 현재 계정 맥락**이다. 그래서 권한이 걸린
    //   타입은 역할을 묻지 않고 공용 dispatcher로 보낸다. 거기서 현재 role·
    //   membership·permission을 다시 보고 목적지를 정한다 —
    //   근로자 수신분(dual-recipient)은 dispatcher의 isUser 분기가 받고,
    //   순수 USER나 배정이 회수된 SUB_ADMIN은 그 자리에서 fail-closed다.
    //   `_currentUserIsAdmin`은 이제 표시·레거시 힌트용으로만 남는다.
    final rawType = data['type'] as String?;
    if (rawType != null && kPermissionBearingNotifTypes.contains(rawType)) {
      _navigateToNotificationScreen(autoDispatchPayload: data);
      return;
    }
    // [12-06 FSM P7 N08·N10] 근로자 수신 알림은 알림함 탭과 같은 판정(type 기준 · screen 보다 먼저) —
    //   예전엔 연장 제안·확정 근무 변경 제안이 알림 목록으로, 중간정산 이체 완료는 수입 현황(알림함은 일정)으로 갈렸다.
    final workerDest = workerNotificationDestinationOf(rawType, data);
    if (workerDest != null) {
      final ctx = _navigatorKey?.currentContext;
      if (ctx != null) {
        openWorkerNotificationDestination(
          ctx,
          destination: workerDest,
          type: rawType,
          data: data,
          uid: _currentUserId,
          push: (builder, key) async => _pushFcmScreen(destinationKey: key, builder: builder),
        );
        return;
      }
    }
    // screen 필드 우선, 없으면 type 폴백 (일부 알림은 screen 없이 type만 포함)
    final screen = (data['screen'] as String?) ?? (data['type'] as String?);
    // BUG-5 수정: 다중 사업장 서브어드민이 알림 탭 시 올바른 사업장으로 이동하도록 businessId 추출
    final notifBusinessId = data['businessId'] as String?;
    switch (screen) {
      // 계약서 서명 요청 — contractId로 계약서 직접 로드 후 서명 화면 이동 (B안: 최단 경로)
      case 'contractSign':
        _navigateToContractSign(data); // fire-and-forget: 내부에서 await + _pushFcmScreen 처리
        break;
      // 근무자 서명 완료 알림 — 관리자 전용, 계약 관리 화면으로 직접 이동
      // SP-M-2 수정: initialize() 시 저장된 _currentUserIsAdmin으로 역할 가드.
      // USER(isAdmin=false)이면 관리자 전용 화면 대신 UserContractsScreen으로 폴백.
      case 'contractSigned':
        if (_currentUserIsAdmin) {
          // [CROSS-DOMAIN-R5.1] 관리자 목적지는 canonical dispatcher를 거친다.
          //   여기서 바로 밀면 capability 검사가 없다 — 인앱 경로는 같은 알림에
          //   canManageContract를 요구한다. _currentUserIsAdmin은 관리자 모드로
          //   전환한 SUB_ADMIN에도 true이므로, 권한이 회수된 뒤에도 푸시로
          //   들어갈 수 있었다. 권한 판정은 한 곳에만 둔다.
          _navigateToNotificationScreen(autoDispatchPayload: data);
        } else {
          _pushFcmScreen(
            destinationKey: 'user_contracts',
            builder: (_) => const UserContractsScreen(),
          );
        }
        break;
      case 'userContracts': // contractVoided 알림 딥링크 (H-34)
        _pushFcmScreen(
          destinationKey: 'user_contracts',
          builder: (_) => const UserContractsScreen(),
        );
        break;
      case 'mySchedule': // contractRenewed·contractTerminating·workReminder 등 일정 관련
        _pushFcmScreen(
          destinationKey: 'my_schedule',
          builder: (_) => const MyScheduleScreen(),
        );
        break;
      // wageTransferred(실송금 완료) → MyScheduleScreen (wageConfirmed와 동일 목적지로 통일)
      // UserContractsScreen은 계약서 화면이므로 급여 알림 목적지로 부적합
      case 'wageTransferred':
        _pushFcmScreen(
          destinationKey: 'my_schedule',
          builder: (_) => const MyScheduleScreen(),
        );
        break;
      // [PATCH-FCM-A1A] fixedWorker (고용 생애주기 관리자 알림)
      // WORKFORCE-SUBADMIN-BIZCTX-01 회피: notification target B ≠ effective business A 시
      // switchToTab(workforceTab)은 A context로 열려 wrong-context가 되므로 interim NotificationScreen 사용.
      // TODO(R3B): NotificationScreen canonicalization 후 target-business-aware route로 개선
      case 'fixedWorker':
        if (_currentUserIsAdmin) {
          _navigateToNotificationScreen();
        } else {
          _navigateToNotificationScreen();
        }
        break;
      // 'contractRenewal'(contractExpiringReminder) — 관리자는 계약 관리 화면으로 직접 이동.
      // 갱신 대상 계약은 이미 완료(완료 탭)된 상태이므로 Tab 3이 가장 관련성 높음.
      case 'contractRenewal':
        // [CROSS-DOMAIN-R5.1] canonical dispatcher 경유 — canManageContract 검사.
        _navigateToNotificationScreen(autoDispatchPayload: data);
        break;
      // ─── [Phase 8.1C] 일자리 매칭 알림 ─────────────────────────
      // toMatch: 근로자가 가능일에 새 일자리 발견 → 해당 공고 상세 직접 진입
      // toId 없는 경우: CF는 항상 toId를 포함하므로 FCM 전달 오류 등 비정상 상황.
      // 공고가 CLOSED/FULL/EXPIRED 상태여도 JobPostingScreen이 자체 처리
      // (_isEffectivelyClosed 게터로 안내 + 지원버튼 비활성).
      // DELETED(getTO→null)는 화면 내부에서 오류 toast 처리.
      case 'toMatch':
        {
          final toMatchToId = data['toId'] as String?;
          if (toMatchToId != null && toMatchToId.isNotEmpty) {
            _pushFcmScreen(
              destinationKey: 'job_posting_$toMatchToId',
              builder: (_) => JobPostingScreen(toId: toMatchToId),
            );
          } else {
            // toId 없는 비정상 payload — CF는 항상 toId를 포함하므로 FCM 전달 오류
            debugPrint('⚠️ [FCM] toMatch payload missing toId — ignored');
          }
        }
        break;
      // ─── TO 초대 알림 ────────────────────────────────────────────
      // toInvite: 근무자가 초대 수신 → 내 지원내역(초대 탭)으로 이동
      case 'toInvite':
      // toInviteCanceled: 관리자가 초대 취소 → 근무자가 수신 → 내 지원내역으로
      case 'toInviteCanceled':
        _pushFcmScreen(
          destinationKey: 'my_applications',
          builder: (_) => const MyApplicationsScreen(),
        );
        break;
      // toInviteAccepted/Declined: 관리자가 수신 → Jobs 탭 (공고 관리 canonical destination)
      // [PATCH-FCM-B] ADMIN.POSTING.ROUTE-INTEGRITY-01
      // admin: Jobs tab (Shell active + visible) / NotificationScreen fallback
      // worker: MyApplicationsScreen (기존 유지)
      // [CROSS-DOMAIN-R5.3B] 다른 업무 제안 — 근로자 수신, 대상 Application 지목.
      //   인앱 dispatcher와 **같은 focusApplicationId**를 넘긴다.
      case 'workReassignmentOffered':
        _pushFcmScreen(
          destinationKey: notificationFocusKey('my_applications', data['applicationId']?.toString()),
          builder: (_) => MyApplicationsScreen(
            focusApplicationId: data['applicationId']?.toString(),
          ),
        );
        break;
      // workReassignmentAccepted/Declined: 관리자 수신 — 초대 결과와 같은 경로.
      case 'workReassignmentAccepted':
      case 'workReassignmentDeclined':
      case 'toInviteAccepted':
      case 'toInviteDeclined':
      // [Q35 · 12-05] 확정 근무 변경 결과 — 같은 관리자 경로(실제 권한 판정은 위 dispatcher).
      case 'confirmedReassignmentAccepted':
      case 'confirmedReassignmentDeclined':
      case 'confirmedReassignmentSuperseded':
        if (_currentUserIsAdmin) {
          // [POSTING-V2-03A.1] 이 알림의 대상은 공고가 아니라 **특정 지원자**다.
          //   Jobs root만 열면 어느 초대인지 알 수 없어 목록에서 찾아야 했다.
          //   알림함의 canonical resolver(_openWorkApplicantsFromNotification)로
          //   payload를 흘려보내 NotificationScreen 직접 탭과 같은 결과를 만든다.
          _navigateToNotificationScreen(autoDispatchPayload: data);
        } else {
          _pushFcmScreen(
            destinationKey: 'my_applications',
            builder: (_) => const MyApplicationsScreen(),
          );
        }
        break;
      // ─── 지원 확정/거부 (근무자 전용) ──────────────────────────
      case 'applicationConfirmed':
      case 'applicationRejected':
      // callableConfirmApplication이 screen='applicationDetail'을 포함하므로
      // data['screen']='applicationDetail' → type 폴백 없이 이 케이스로 직접 라우팅
      case 'applicationDetail':
        // [CROSS-DOMAIN-R5.1G.1] 인앱과 같은 목적지·같은 identity를 쓴다.
        //   같은 payload가 두 경로에서 다른 화면을 열면 안 된다.
        _pushFcmScreen(
          destinationKey: notificationFocusKey('my_applications', data['applicationId'] as String?),
          builder: (_) => MyApplicationsScreen(
            focusApplicationId: data['applicationId'] as String?,
          ),
        );
        break;
      // ─── 파트변경 알림 (근무자 전용) ─────────────────────────
      case 'workTypeChanged':
        _pushFcmScreen(
          destinationKey: 'my_applications',
          builder: (_) => const MyApplicationsScreen(),
        );
        break;
      // ─── 확정 취소 — 관리자:알림목록위임(WorkApplicantsDialog context 필요), 근무자:내지원내역 ───
      case 'confirmationCanceled':
        if (_currentUserIsAdmin) {
          _navigateToNotificationScreen();
        } else {
          _pushFcmScreen(
            destinationKey: 'my_applications',
            builder: (_) => const MyApplicationsScreen(),
          );
        }
        break;
      // ─── 신규지원/지원취소 — 관리자:알림목록위임, 근무자:내지원내역 ───
      // WorkApplicantsDialog는 toId·context 필요 → 알림 탭에서 처리
      case 'newApplication':
      case 'applicationCanceled':
        if (_currentUserIsAdmin) {
          _navigateToNotificationScreen();
        } else {
          _pushFcmScreen(
            destinationKey: 'my_applications',
            builder: (_) => const MyApplicationsScreen(),
          );
        }
        break;
      // ─── 리컨펌 출근 확인 요청 (근무자 전용) ──────────────────────
      // AttendanceCheckScreen은 constructor param 없음 (오늘 근무 로드는 screen 내부에서 처리)
      case 'attendanceCheck':
        _pushFcmScreen(
          destinationKey: 'attendance_check',
          builder: (_) => const AttendanceCheckScreen(),
        );
        break;
      // ─── 근무 알림 (근무자 전용) ─────────────────────────────────
      case 'workReminder':
      case 'workCanceled':
        _pushFcmScreen(
          destinationKey: 'my_schedule',
          builder: (_) => const MyScheduleScreen(),
        );
        break;
      // ─── 스케줄 변경 ─────────────────────────────────────────────
      // scheduleChangeRequested: WORKFORCE-SUBADMIN-BIZCTX-01 회피 — NotificationScreen 경유
      // TODO(R3B): NotificationScreen canonicalization 후 ScheduleRequestManagementDialog 직접 연결
      case 'scheduleChangeRequest': // [12-06 감사6 N-02] 관리자 생성 요청 → 근로자(서버 원문) — 알림 목록에서 내 요청으로
      case 'scheduleChangeRequested':
        if (_currentUserIsAdmin) {
          _navigateToNotificationScreen();
        } else {
          _navigateToNotificationScreen(); // MyRequestsDialog는 알림 탭에서 열림
        }
        break;
      case 'scheduleChangeApproved':
      case 'scheduleChangeRejected':
        _pushFcmScreen(
          destinationKey: 'my_schedule',
          builder: (_) => const MyScheduleScreen(),
        );
        break;
      // ─── 계약해지 신청 ────────────────────────────────────────────
      // [PATCH-FCM-A1B] terminationRequested: admin→worker 방향 — admin path DEAD LEGACY
      // producer(callableRequestTermination)는 workerUid에게만 발송; admin은 safe fallback
      case 'terminationRequested':
        if (_currentUserIsAdmin) {
          _navigateToNotificationScreen();
        } else {
          _navigateToNotificationScreen();
        }
        break;
      // ─── 퇴사 신청 ───────────────────────────────────────────────
      // [PATCH-FCM-A1B] resignRequested: worker→admin 방향 — canManageWorkers
      // WORKFORCE-SUBADMIN-BIZCTX-01 회피: interim NotificationScreen (R3B에서 개선)
      case 'resignRequested':
        if (_currentUserIsAdmin) {
          _navigateToNotificationScreen();
        } else {
          _navigateToNotificationScreen();
        }
        break;
      // ─── 계약 작성 요청 ──────────────────────────────────────────
      // contractRequested: worker→admin — 근로자가 계약서 발송을 요청/독촉 → 미발송 탭에서 처리.
      case 'contractRequested':
        // [CROSS-DOMAIN-R5.1] canonical dispatcher 경유 — canManageContract 검사.
        _navigateToNotificationScreen(autoDispatchPayload: data);
        break;
      // ─── 고용 생애주기 결과 알림 ─────────────────────────────────
      // [PATCH-FCM-A1C] FCM-BRANCH6-DEAD-ADMIN: admin path는 producer상 dead legacy.
      // 관리자 수신 이벤트는 screen='fixedWorker'로 Branch 2에서 처리됨.
      // 예상치 못한 legacy payload에 대한 admin safe fallback: NotificationScreen.
      case 'terminationApproved':
      case 'terminationRejected':
      case 'resignApproved':
      case 'resignRejected':
        if (_currentUserIsAdmin) {
          _navigateToNotificationScreen();
        } else {
          _pushFcmScreen(
            destinationKey: 'my_applications',
            builder: (_) => const MyApplicationsScreen(),
          );
        }
        break;
      // ─── 멤버 초대 결과 — 관리자에게 발송 ──────────────────────
      // memberInvitationReceived: 다이얼로그 처리 필요 → 알림 탭에서 처리 (케이스 없음 → default)
      case 'memberInvitationAccepted':
      case 'memberInvitationRejected':
        // FCM deep link는 NotificationScreen 경유 — 인앱 알림에서 MemberManagementScreen으로 이동
        _navigateToNotificationScreen();
        break;
      // ─── 신분증 열람 ─────────────────────────────────────────────
      case 'idCardAccessRequested':
        _navigateToNotificationScreen(); // MyRequestsDialog는 알림 탭에서 열림
        break;
      case 'idCardAccessApproved':
      case 'idCardAccessRejected':
        // 신분증 열람 결과는 알림 목록에서 열람 컨텍스트와 함께 처리
        _navigateToNotificationScreen();
        break;
      // ─── 리뷰 ────────────────────────────────────────────────────
      case 'reviewReceived':
        if (_currentUserIsAdmin) {
          // [CROSS-DOMAIN-R5.1] canonical dispatcher 경유 — canManageWorkers 검사.
          //   여기서는 businessId조차 보지 않고 관리자 목록을 열고 있었다.
          _navigateToNotificationScreen(autoDispatchPayload: data);
        } else {
          // "리뷰 받았습니다" → 내 근무 평가 화면에서 직접 확인
          _pushFcmScreen(
            destinationKey: 'my_reviews',
            builder: (_) => const MyReviewsScreen(),
          );
        }
        break;
      case 'REVIEW_REQUEST':
        _navigateToNotificationScreen(); // 리뷰 다이얼로그는 context 필요 → 알림 탭에서 처리
        break;
      // ─── 급여 확정/취소/소급 공제 (근무자 전용) ─────────────────
      case 'wageConfirmed':
      case 'wageCancelConfirmed':
      case 'retroactiveDeductionAlert':
        _pushFcmScreen(
          destinationKey: 'my_schedule',
          builder: (_) => const MyScheduleScreen(),
        );
        break;
      // ─── 중간정산 (FCM-01) ────────────────────────────────────────
      // interimSettlementAdmin → PayrollPaymentDashboardScreen(tab 3).
      // SUB_ADMIN: role==USER → _currentUserIsAdmin==false → NotificationScreen 경유 permission 검증.
      // year/month: settlement tab query는 businessId 기준(month-free), DateTime.now() fallback 안전.
      case 'interimSettlementAdmin': // 관리자 수신 — 급여 중간정산 탭으로 직접 이동
        if (_currentUserIsAdmin) {
          // [FCM-ROUTE-01-NULL-GUARD] businessId 없거나 공백이면 알림함 폴백 (빈 Dashboard 방지)
          if (notifBusinessId == null || notifBusinessId.trim().isEmpty) {
            _navigateToNotificationScreen();
            break;
          }
          // [CROSS-DOMAIN-R5.1] 이 알림은 canManageWage 서브어드민에게도
          //   팬아웃된다(callableRequestInterimSettlement). 그 뒤 권한이
          //   회수돼도 여기서는 그대로 통과했다 — 인앱 경로는 같은 알림에
          //   canManageWage를 다시 읽는다. 판정은 한 곳에만 둔다.
          //   목적지(급여 대시보드 tab 3)는 dispatcher 쪽과 같다.
          _navigateToNotificationScreen(autoDispatchPayload: data);
        } else {
          _navigateToNotificationScreen();
        }
        break;
      // [12-05 알림 전수] 서류 재등록 요청 · 서류 확인 결과 — payload 에 screen 이 없어 type 으로 온다.
      //   예전엔 둘 다 default(알림 목록)였다 — 알림함 탭과 같은 내 서류 화면으로.
      case 'documentReuploadRequested':
      case 'documentReviewed':
        _pushFcmScreen(
          destinationKey: 'document_management',
          builder: (_) => const DocumentManagementScreen(),
        );
        break;
      case 'interimSettlementRejected': // 거절 payload 에는 screen 이 없다 — type 폴백으로 들어온다
      case 'interimSettlement': // 근무자 수신 — [U2 · 12-05] 결과별 목적지(알림함 탭과 같은 판정)
        final ctx = _navigatorKey?.currentContext;
        if (ctx == null) break;
        openInterimSettlementResult(
          ctx,
          type: rawType,
          uid: _currentUserId,
          push: (builder, key) async => _pushFcmScreen(destinationKey: key, builder: builder),
        );
        break;
      // ─── 공고 만료 임박 (관리자 전용, CF masterScheduler) ────
      case 'toDetail': // toPostingExpired / toPostingExpiringTomorrow의 screen 값
        if (_currentUserIsAdmin) {
          // [POSTING-V2-03A.1] payload의 toId까지 전달해 해당 공고를 연다 —
          //   Jobs root만 열면 어느 공고가 만료됐는지 목록에서 찾아야 했다.
          //   filter는 건드리지 않는다(1회성 reveal).
          final expiredToId = data['toId']?.toString();
          final switched = expiredToId != null && expiredToId.isNotEmpty
              ? AdminTabSwitcher.instance.switchToJobsWithTarget(expiredToId)
              : AdminTabSwitcher.instance.switchToTab(AdminTabSwitcher.jobsTab);
          if (switched) {
            // [POSTING-V2-03A.1] 읽음 처리는 공통 문(_navigateByPayload 첫머리)이 맡는다(12-06 감사6 N-06).
          } else {
            // Shell 미활성(disposed) edge case → 알림함 fallback.
            // 정상 cold-start에서는 AdminTabSwitcher가 initState 동기 등록 → true.
            // (이 경로는 NotificationScreen이 읽음 처리를 맡는다)
            _navigateToNotificationScreen(autoDispatchPayload: data);
          }
        } else {
          _navigateToNotificationScreen();
        }
        break;
      // [M-1] 외국인 계정 승인 딥링크 — 특정 화면 이동 없이 프로필 재로드만 트리거
      // UserProvider.refreshUserData() → accountStatus active → AuthWrapper가 홈화면 자동 전환
      // 앱 종료 상태에서 탭 시에는 authStateChanges 재발화로 처리되므로 여기서는 백그라운드 복귀 전용
      case 'foreignAccountApproved':
        _userProfileRefreshCallback?.call();
        break;
      default:
        _navigateToNotificationScreen();
    }
  }

  /// 계약서 서명 화면 직접 이동 — contractId(있으면 단건 GET) 또는 applicationId 기반 조회 후
  /// ContractSignScreen 푸시. 조회 실패 시 UserContractsScreen으로 폴백.
  ///
  /// [보안] USER role은 employment_contracts 직접 list가 거부된다.
  /// FCM payload에 contractId가 있으면 getById(단건 GET)를 우선 사용하고,
  /// 없을 때만 getByApplication(workerId 경로) 폴백을 허용한다.
  ///
  /// [dedupe] entity-specific key 'contract_sign:$contractId' 사용.
  /// async 시작 전 TOP dedupe 선제 검사 — 같은 계약서는 중복 push 차단.
  Future<void> _navigateToContractSign(Map<String, dynamic> data) async {
    final contractId = data['contractId'] as String?;
    final applicationId = data['applicationId'] as String?;

    const fallbackKey = 'user_contracts';

    // contractId 없고 applicationId도 없으면 목록으로 폴백
    if ((contractId == null || contractId.isEmpty) &&
        (applicationId == null || applicationId.isEmpty)) {
      _pushFcmScreen(
        destinationKey: fallbackKey,
        builder: (_) => const UserContractsScreen(),
      );
      return;
    }
    if (_currentUserId == null) {
      _pushFcmScreen(
        destinationKey: fallbackKey,
        builder: (_) => const UserContractsScreen(),
      );
      return;
    }

    // entity key 결정 — async 시작 전 TOP dedupe 선제 검사
    final signKey = (contractId != null && contractId.isNotEmpty)
        ? 'contract_sign:$contractId'
        : fallbackKey;
    if (AppNavigatorObserver.instance.currentRouteName == 'fcm:$signKey') return;

    try {
      EmploymentContractModel? contract;

      // contractId 우선 — 단건 GET, USER role도 허용됨 (list 쿼리 PERMISSION_DENIED 회피)
      if (contractId != null && contractId.isNotEmpty) {
        contract = await ContractService().getById(contractId);
      }

      // [FCM-FIX] 폴백(applicationId 기반 list 쿼리) 제거 — USER는 employment_contracts list 불가
      // → notification_screen.dart 동일 정책: getByApplication 경로 차단, 목록 화면으로 안내
      if (_navigatorKey?.currentState == null) return;
      if (contract == null) {
        _pushFcmScreen(
          destinationKey: fallbackKey,
          builder: (_) => const UserContractsScreen(),
        );
        return;
      }
      _pushFcmScreen(
        destinationKey: signKey,
        builder: (_) => ContractSignScreen(contract: contract!, role: 'worker'),
      );
    } catch (e) {
      debugPrint('❌ FCM contractSign 계약서 로드 실패: $e');
      _pushFcmScreen(
        destinationKey: fallbackKey,
        builder: (_) => const UserContractsScreen(),
      );
    }
  }
  
  /// [Phase 9D] cold-start pending payload 소비 — role root의 initState에서 1회 호출
  ///
  /// 호출 시점: UserRootScreen / BusinessAdminShell / AdminHomeScreen의 initState →
  ///   addPostFrameCallback. 이 시점에는 role root가 실제로 마운트되어 있으므로
  ///   Navigator.push()의 back stack이 정상적으로 동작한다(Back → role root).
  ///
  /// 단일 소비 보장: payload를 null로 초기화한 후 navigate — 재진입/rebuild에서 중복 navigate 없음.
  /// Auth 안전성: initialize()는 로그인 상태에서만 호출되므로 payload는 항상 현재 인증 사용자의 것.
  ///   cross-account 방지: clearToken()(로그아웃) 시 payload 초기화 — 다른 계정 재로그인 후 replay 없음.
  void consumePendingColdStartPayload() {
    final payload = _pendingColdStartPayload;
    if (payload == null) return;
    _pendingColdStartPayload = null; // 먼저 clear — 재진입 중복 방지
    debugPrint('🔔 cold-start payload 소비: $payload');
    _navigateByPayload(payload);
  }

  /// 알림 화면으로 이동 — 이미 열려있으면 중복 push 차단
  /// [POSTING-V2-03A.1] 알림함을 거치지 않는 FCM 경로의 읽음 처리.
  ///
  /// payload의 `notificationId`는 onNotificationCreated(CF)가 Firestore 문서를
  /// 만들며 실어 보낸 **그 문서의 id**다. 이 값이 없으면 아무 것도 하지 않는다 —
  /// type·toId로 최신 알림을 추정해 엉뚱한 문서를 읽음 처리하지 않는다.
  /// NotificationProvider는 snapshot stream 기반이라 이 write가 목록에 반영된다.
  void _markNotificationReadFromPayload(Map<String, dynamic> data) {
    final uid = _currentUserId;
    final notificationId = data['notificationId']?.toString();
    if (uid == null || notificationId == null || notificationId.isEmpty) return;
    FirestoreService()
        .markNotificationAsRead(uid, notificationId)
        .catchError((Object e) {
      debugPrint('⚠️ [FCM] 알림 읽음 처리 실패: $e');
      return false;
    });
  }

  /// [POSTING-V2-03A.1] [autoDispatchPayload]를 주면 알림함이 열리자마자
  /// 그 payload를 기존 tap handler로 흘려 정확한 대상까지 연다.
  /// 없으면 종전대로 목록만 연다.
  void _navigateToNotificationScreen({
    Map<String, dynamic>? autoDispatchPayload,
  }) {
    if (_navigatorKey?.currentState == null) {
      debugPrint('⚠️ Navigator가 아직 준비되지 않음');
      return;
    }
    // [VERSION-GATE] 업데이트로 막아 둔 앱을 알림 한 번으로 열 수 없다 —
    //   딥링크는 차단 화면 **위로** push 되므로 여기서 멈춘다.
    if (AppVersionService.entryBlocked) {
      debugPrint("⛔ 최소 버전 미달 — 딥링크 이동을 막는다");
      return;
    }
    if (_notificationScreenVisible) return;

    _notificationScreenVisible = true;
    _navigatorKey!.currentState!.push(
      MaterialPageRoute(
        builder: (_) =>
            NotificationScreen(autoDispatchPayload: autoDispatchPayload),
      ),
    ).then((_) {
      _notificationScreenVisible = false;
    });
  }

  /// 로그아웃 시 토큰 삭제
  ///
  /// [.68] 구독·계정 상태는 네트워크를 기다리기 **전에** 정리한다. 예전에는 서버 응답 뒤(finally)에 정리했는데,
  ///   오프라인이면 토큰 문서 갱신이 서버 확인을 기다리며 끝나지 않아 로그아웃 전체가 멈췄다(기기: 30초 넘게 SA 홈,
  ///   재연결 뒤에야 로그인 화면). [networkTimeout] 을 주면 그 시간 뒤 정리를 포기하고 돌아온다 — 상태는 이미
  ///   정리됐으므로, 늦게 끝난 요청이 다음 계정의 구독을 지우는 일이 없다.
  ///
  /// [.69] 반환값 = 서버 문서에서 **이 기기 토큰**을 지웠다고 확인했는가(토큰을 알았고, 갱신이 상한 안에 끝남).
  ///   [revokeDevice] 는 로그아웃 전용 — 기기 토큰 자체를 폐기한다(문서 정리가 못 끝나도 이전 계정 알림이 이 기기로 못 오게).
  ///   폐기 전에 현재 토큰을 먼저 읽는다(폐기 뒤 새 토큰을 지우려 하지 않게).
  Future<bool> clearToken({Duration? networkTimeout, bool revokeDevice = false}) async {
    final uid = _currentUserId;
    // [N3R] 이 세션으로 해제한다(서버가 그 세션을 닫는다 → 같은 세션의 늦은 등록·옛 세대 등록 거절).
    final fcmSession = _fcmSession;
    _fcmSession = null;
    // _currentUserId null 여부와 무관하게 구독은 항상 취소
    _tokenRefreshSub?.cancel();
    _tokenRefreshSub = null;
    _onMessageSub?.cancel();
    _onMessageSub = null;
    _onMessageOpenedAppSub?.cancel();
    _onMessageOpenedAppSub = null;
    _currentUserId = null;
    _isInitialized = false;
    _isInitializing = false;
    // [PERF-L2] 진행 중 초기화의 늦은 continuation 을 무효화하고, cold-start 대기자를 끝낸다(다음 계정으로 넘기지 않음).
    _session++;
    _coldStart.cancel();
    _notificationScreenVisible = false; // 로그아웃 시 리셋 — 재로그인 후 알림 화면 진입 가능하도록
    _pendingColdStartPayload = null;    // [Phase 9D] cross-account replay 방지
    // [AUD-5 ①-1 · impl_61] 트레이에 남은 이전 계정의 로컬 알림을 지운다 — 다음 계정이 눌러 이전 계정 목적지로 가지 않게.
    try {
      await _localNotifications.cancelAll().timeout(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('⚠️ 로컬 알림 정리 실패 (무시): $e');
    }
    // _fcmKeyStack 제거됨 — AppNavigatorObserver가 실제 top route 추적 (NAV.3-FIX-A)
    Future<T> bounded<T>(Future<T> f) => networkTimeout == null ? f : f.timeout(networkTimeout);
    String? currentToken;
    try {
      currentToken = await bounded(_messaging.getToken());
    } catch (e) {
      debugPrint('⚠️ FCM 현재 토큰 확인 실패: $e');
    }
    // [N3 · AUD-11] 해제도 서버 callable(callableUnregisterFcmToken) — 이 계정의 이 기기 토큰만 지운다
    //   (다른 디바이스 토큰 유지 · 소유 색인은 주인이 이 계정일 때만 · 진행 중 등록을 먼저 기다림).
    //   기기 토큰을 모르면 서버에 보낼 것이 없다 — 예전처럼 legacy 단일 필드를 통째로 지우면 다른 기기 값을 지울 수 있었다.
    //   상한(networkTimeout)과 기기 폐기 병행은 그대로다. 실패해도 로그아웃은 계속된다(best-effort).
    Future<bool> removeToken() async {
      final token = currentToken;
      if (uid == null || token == null || fcmSession == null) return false;
      final ok = await _tokenRegistrar.unregister(token,
          expectUid: uid, session: fcmSession, timeout: networkTimeout);
      debugPrint(ok ? '✅ FCM 토큰 해제 완료' : '⚠️ FCM 토큰 해제 미완료(best-effort)');
      return ok;
    }
    final results = await Future.wait([
      removeToken(),
      if (revokeDevice) _revoker.revoke(timeout: networkTimeout ?? _kRevokeWait),
    ]);
    if (revokeDevice && !results.last) debugPrint('⚠️ FCM 기기 토큰 폐기 미완료 — 다음 로그인·앱 시작에서 이어서 한다');
    return results.first;
  }
}