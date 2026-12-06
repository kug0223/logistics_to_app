import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cloud_functions/cloud_functions.dart' show FirebaseFunctionsException;
import '../../api/alfit_api.dart';
import '../../permissions/admin_permissions.dart';
import '../../time/time.dart';
import '../user/user_settings_reads.dart';
import 'package:package_info_plus/package_info_plus.dart';

// Models
import '../../models/core/user_model.dart';

// Providers
import '../../providers/user_provider.dart';
import '../../providers/theme_provider.dart';
import 'deletion_reauth_screen.dart';

// Utils
import '../../utils/withdraw_preview.dart' show withdrawBlockLabel, withdrawWarningLabel;
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../../utils/navigation_helper.dart';
import '../../utils/perf_log.dart';
import '../../utils/picker_cache_scope.dart';

// Widgets
import '../../widgets/common/common_widgets.dart';
import '../../widgets/contract/signature_pad_widget.dart';
// restart_program_dialog, trust_score_info_dialog: [5A.2A] 신뢰도 UI 제거
import '../../widgets/common/badge_display_widget.dart';

// Screens
import '../business_admin/contract_template_list_screen.dart';
import '../business_admin/member_management_screen.dart';
import '../business_admin/admin_review_list_screen.dart';
import '../business_admin/admin_stats_screen.dart';
import '../business_admin/work_type_management_screen.dart';
import 'document_management_screen.dart';
import 'help_screen.dart';
import '../user/my_reviews_screen.dart';
import 'profile_edit_screen.dart';
import '../business_admin/business_list_screen.dart';
import '../business_admin/admin_contract_management_screen.dart';
import '../business_admin/payroll/payroll_payment_dashboard_screen.dart';
import '../business_admin/business_admin_home_screen.dart';
import '../user/my_applications_screen.dart';
import '../user/subadmin_leave_screen.dart';
import '../super_admin/all_businesses_screen.dart';
import '../super_admin/all_users_screen.dart';
import '../super_admin/legal_terms_management_screen.dart';
import '../../services/business_posting_readiness.dart';
import '../../services/legal_terms_service.dart';
import '../../models/core/legal_terms_model.dart';
import '../super_admin/help_faq_management_screen.dart';

// Tour
import 'tour_screen.dart';

// Services
import '../../services/auth_service.dart';
import '../../services/firestore_service.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../services/fcm_service.dart';

// Utils
import '../../utils/toast_helper.dart';
import '../../utils/image_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/action_guard.dart';
import '../../utils/business_picker_helper.dart';
import '../../theme/app_colors.dart';
import '../../widgets/common/app_page_actions.dart';
import '../../widgets/common/terms_read_only_screen.dart';
import '../../widgets/user/pending_contract_bar.dart';
import '../../widgets/common/app_page_scaffold.dart';

part 'settings_screen_account.dart';
part 'settings_screen_seal.dart';

/// 설정 화면 진입 시 바로 보여줄 항목.
///
/// [FP-07] 다른 화면의 CTA가 "설정으로 이동"만 하면 사용자가 긴 목록에서
/// 항목을 직접 찾아야 한다. 지금은 인감/서명 하나만 필요하므로
/// navigation framework를 만들지 않고 최소 진입점만 둔다.
enum SettingsTarget { seal }

/// ✨ 통합 설정 화면 (역할별 메뉴 자동 표시)
class SettingsScreen extends StatefulWidget {
  /// 지정하면 해당 섹션이 보이도록 스크롤한다. null이면 기존대로 최상단.
  final SettingsTarget? initialTarget;

  const SettingsScreen({super.key, this.initialTarget});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// [FP-07] initialTarget 스크롤용 — 지정되지 않으면 쓰이지 않는다.
  final _scrollCtrl = ScrollController();
  final _sealKey = GlobalKey();
  bool _isPushEnabled = true;
  bool _isLoading = true;
  Map<String, bool> _notifPrefs = Map.of(UserModel.defaultNotifPrefs);
  bool _isNotifPrefsLoading = false;
  bool _isNotifExpanded = false;
  String _appVersion = '';
  String _sealType = 'stamp';
  String? _resolvedBusinessId;
  bool _isSealLoading = true;
  /// [J14] 내 사업장 조회가 실패했다 — '사업장 미등록'과 다르다(등록 안내 대신 다시 시도).
  bool _businessLookupFailed = false;
  // [PERF] base64 디코딩 캐시 — build마다 재디코딩 방지
  Uint8List? _cachedSignatureBytes;
  String? _cachedSignatureBase64;
  Uint8List? _cachedSealBytes;
  String? _cachedSealBase64;

  @override
  void initState() {
    super.initState();
    // [PERF_TAB · bundle3] 관리(설정) 탭 첫 진입 — 알림 상태 + 날인 조회.
    final perf = PerfScreen.begin('PERF_TAB', 'settings');
    final notif = _loadNotificationStatus();
    _loadAppVersion();
    final seal = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) => seal.complete(_loadBusinessSeal()));
    if (perf != null) Future.wait([notif, seal.future]).whenComplete(perf.done).ignore();
    // [FP-07] 지정된 섹션으로 이동 — ListView(children:)이라 전 항목이
    //   빌드되므로 ensureVisible이 동작한다. 실패해도 최상단일 뿐이다.
    if (widget.initialTarget != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToTarget());
    }
  }

  void _scrollToTarget() {
    if (!mounted) return;
    final ctx = switch (widget.initialTarget) {
      SettingsTarget.seal => _sealKey.currentContext,
      null => null,
    };
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
      alignment: 0.1,
    );
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadBusinessSeal() async {
    final user = context.read<UserProvider>().currentUser;

    // BUSINESS_ADMIN·SUB_ADMIN 외에는 즉시 로딩 해제
    if (user == null || (PermissionFacts.roleOf(user) != AdminRole.owner && !user.isSubAdmin)) {
      if (mounted) setState(() => _isSealLoading = false);
      return;
    }

    // 날인 + 사업장 ID 즉시 표시 (비동기 쿼리 전, 블로킹 없음)
    if (!mounted) return;
    setState(() {
      _sealType = user.sealType;
      _resolvedBusinessId = context.read<UserProvider>().effectiveBusinessId;
      // BUSINESS_ADMIN: null → 아래 CF 조회 분기로 진입 / SUB_ADMIN: effectiveBusinessId(선택 사업장)
      _isSealLoading = false;
    });

    // effectiveBusinessId가 null(BUSINESS_ADMIN 멀티사업장)이면 CF로 사업장 조회 (UI 블로킹 없음)
    if (_resolvedBusinessId == null) {
      _businessLookupFailed = false;
      try {
        // [R2-T2] 서버 호출 창구(A2) · 옛 시간 한도(플러그인 기본 60초) 유지.
        final response = await AlfitApi.instance.business
            .getMyBusiness({}, const ApiCallOptions(timeout: Duration(seconds: 60)));
        final list = (response['businesses'] as List?) ?? [];
        if (list.isNotEmpty && mounted) {
          final first = Map<String, dynamic>.from(list.first as Map);
          setState(() => _resolvedBusinessId = first['id'] as String?);
        }
      } catch (e) {
        // [J14] 조회 실패를 '사업장 없음'으로 그리지 않는다 — 날인 칸만 '확인하지 못함 · 다시 시도'.
        if (kDebugMode) debugPrint('⚠️ 사업장 조회 실패: $e');
        if (mounted) setState(() => _businessLookupFailed = true);
      }
    }
  }

  Future<void> _loadAppVersion() async {
    final info = await PackageInfo.fromPlatform();
    if (mounted) setState(() => _appVersion = info.version);
  }

  /// 알림 상태 로드
  Future<void> _loadNotificationStatus() async {
    final userProvider = context.read<UserProvider>();
    final userId = userProvider.currentUser?.uid;

    if (userId != null) {
      // 시스템 권한 + Firestore fcmToken 둘 다 확인
      final permissionStatus = await Permission.notification.status;
      final systemGranted = permissionStatus.isGranted;

      bool hasFcmToken = false;
      Map<String, bool>? savedPrefs;
      if (systemGranted) {
        final data = await readMyUserDocForSettings(userId);
        hasFcmToken = data?['fcmToken'] != null;
        final raw = data?['notifPrefs'];
        if (raw is Map) {
          savedPrefs = Map<String, bool>.from(
            raw.map((k, v) => MapEntry(k.toString(), v == true)),
          );
        }
      }

      if (mounted) {
        setState(() {
          _isPushEnabled = systemGranted && hasFcmToken;
          if (savedPrefs != null) {
            _notifPrefs = {
              ...UserModel.defaultNotifPrefs,
              ...savedPrefs,
            };
          }
          _isLoading = false;
        });
      }
    } else {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 개별 알림 카테고리 토글
  Future<void> _toggleNotifPref(String key, bool value) async {
    final userId = context.read<UserProvider>().currentUser?.uid;
    if (userId == null) return;
    setState(() {
      _notifPrefs = {..._notifPrefs, key: value};
      _isNotifPrefsLoading = true;
    });
    try {
      await writeMyNotifPrefs(userId, _notifPrefs);
    } catch (e) {
      // 실패 시 롤백
      if (mounted) {
        setState(() => _notifPrefs = {..._notifPrefs, key: !value});
        ToastHelper.showError('설정 저장에 실패했습니다');
      }
    } finally {
      if (mounted) setState(() => _isNotifPrefsLoading = false);
    }
  }

  /// 푸시 알림 토글
  Future<void> _togglePushNotification(bool value) async {
    if (_isLoading) return; // 중복 실행 방어
    setState(() => _isLoading = true);

    try {
      final userProvider = context.read<UserProvider>();
      final userId = userProvider.currentUser?.uid;

      if (userId == null) {
        return;
      }

      // SubAdmin은 현재 모드(isAdminMode) 기준, 그 외는 isAdmin 그대로
      final isAdminForFcm = userProvider.isSubAdmin
          ? userProvider.isAdminMode
          // 서브관리자가 아니면 옛 isAdmin = 슈퍼관리자 · 사장(역할 장치와 같은 답)
          : const {AdminRole.superAdmin, AdminRole.owner}
              .contains(AdminPermissions.fromUserProvider(userProvider).role);
      if (value) {
        // 알림 켜기 → 시스템 권한 먼저 확인
        final permissionStatus = await Permission.notification.status;
        if (permissionStatus.isDenied) {
          await Permission.notification.request();
        }
        final granted = await Permission.notification.isGranted;
        if (!mounted) return;
        if (!granted) {
          ToastHelper.showWarning('기기 설정에서 알림 권한을 허용해주세요');
          await openAppSettings();
          return;
        }
        await FCMService().initialize(userId, isAdmin: isAdminForFcm);
        if (!mounted) return;
        ToastHelper.showSuccess('푸시 알림이 활성화되었습니다');
      } else {
        // 알림 끄기 → 이 기기 토큰을 서버 문서에서 지운다(서버는 그 문서의 토큰으로 보낸다).
        //   [.69] 서버 반영이 확인돼야 '꺼짐'이라고 말한다. 못 지웠으면 이 기기로 계속 올 수 있으므로
        //   앱 쪽 수신도 되돌려 표시와 실제를 맞추고, 실패를 그대로 알린다(다시 누르면 재시도).
        final removed = await FCMService().clearToken(networkTimeout: const Duration(seconds: 8));
        if (!mounted) return;
        if (!removed) {
          await FCMService().initialize(userId, isAdmin: isAdminForFcm);
          if (!mounted) return;
          ToastHelper.showError('푸시 알림을 끄지 못했습니다. 서버에 반영되지 않아 알림이 계속 올 수 있어요. 연결을 확인한 뒤 다시 시도해 주세요.');
          return;
        }
        ToastHelper.showSuccess('푸시 알림이 비활성화되었습니다');
      }

      setState(() => _isPushEnabled = value);
    } catch (e) {
      if (kDebugMode) debugPrint('❌ 알림 설정 변경 실패: $e');
      if (mounted) ToastHelper.showError('알림 설정 변경에 실패했습니다');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Selector<UserProvider, ({UserModel? user, bool isAdminMode})>(
      selector: (_, p) => (user: p.currentUser, isAdminMode: p.isAdminMode),
      builder: (context, data, _) {
        final user = data.user;
        final userProvider = context.read<UserProvider>();
        final theme = Theme.of(context);
        // [R2-T2] 역할 판정 장치(A5) — 이 화면이 보는 사용자 값 그대로(UserRole 하나 = 역할 하나).
        final role = PermissionFacts.roleOf(user);
        final isOwner = role == AdminRole.owner;
        final isSuper = role == AdminRole.superAdmin;
        // [R6 J20] 권한 질문은 AdminPermissions 한 곳(옛 UserProvider.checkCurrentBusiness/checkForBusiness 대신) —
        //   '지금 보는 사업장'(서브관리자 = 선택 사업장) 기준 · 권한 값이 바뀌면 다시 그린다(listen).
        final perms = AdminPermissions.of(context);
        final isSubAdminInAdminMode =
            (user?.isSubAdmin ?? false) && data.isAdminMode;
        final isSubAdminInUserMode =
            (user?.isSubAdmin ?? false) && !data.isAdminMode;
        final showUserItems =
            user?.isUser == true || isSubAdminInUserMode;
        final showAdminSection =
            isOwner || isSubAdminInAdminMode;

        // [R7-P1-6 P16-M] 관리자 역할만 D0 의 flat admin shell 로 바꾼다.
        //
        //   이 화면은 **역할이 공유한다**. USER·SubAdmin(사용자 모드)도 들어와
        //   '설정' 으로 본다(`showUserItems`). 이전 감사 메모는 "USER 진입 경로가
        //   없다"고 적었는데 현행 HEAD 에서는 사실이 아니다 —
        //   `contract_sign_screen`·`job_posting_screen`·`notification_screen` 이
        //   여는 경로가 있고 SubAdmin 은 모드 전환으로 이 화면을 양쪽에서 쓴다.
        //   그래서 shell 을 통째로 바꾸면 **지원자 공통 레이아웃까지** 바뀐다.
        //   지원자 쪽은 P2 소유이므로 건드리지 않는다.
        //
        //   프로필 블록은 그라디언트 헤더 위에 흰 글자로 그려져 있다. flat 배경
        //   (grey100)에 그대로 내리면 보이지 않으므로, 관리자 경로에서는 같은
        //   블록을 **brand 색 카드**(radius 16)에 담아 대비를 유지한다 —
        //   내용·문구·정보량은 그대로다.
        final useAdminShell =
            showAdminSection || isSuper;
        final listBody = ListView(
            controller: _scrollCtrl,
            padding: ResponsiveHelper.listPadding(context),
            children: [
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),

              // UX-04: 설정 화면에 필수/선택 항목 구분 없음
              // 근로자 기준 공고 지원 필수 항목: PASS 본인인증, 신분증, 통장사본, 계좌 등록
              // 현재는 '내 서류 관리' 안에 모두 섞여 있어 신규 사용자가 무엇을 먼저 해야 하는지 파악 어려움
              // 개선 방향: 미완료 필수 항목에 빨간 뱃지 표시, 또는 상단에 "완료 N/4" 진행 바 추가
              // ── 내 정보 ──────────────────────────────────────────
              _buildSectionHeader(context, '내 정보', Icons.person_outline),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              _buildMenuGroup(context, [
                _SettingsItem(
                  icon: Icons.edit_outlined,
                  iconColor: theme.primaryColor,
                  title: '프로필 관리', // [DU312 V2(b)] 진입 문구를 화면 제목 · MY 탭과 같게(Codex 11-15 판정)
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const ProfileEditScreen())),
                ),
              ]),
              if (showUserItems) ...[
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildMenuGroup(context, [
                  _buildDocumentMenuItem(context, user),
                  _SettingsItem(
                    icon: Icons.star_rounded,
                    iconColor: AppColors.warning,
                    title: '내 평가 확인',
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const MyReviewsScreen())),
                  ),
                ]),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildSignatureCard(context, user),
              ],

              // ── 서브관리자 관리 ─────────────────────────────────
              if (user?.isSubAdmin == true) ...[
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                _buildSectionHeader(
                    context, '서브관리자 관리', Icons.admin_panel_settings_outlined),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildMenuGroup(context, [
                  // [PD-01] 관리자 모드 중일 때: 지원자 모드 복귀 CTA
                  if (isSubAdminInAdminMode)
                    _SettingsItem(
                      icon: Icons.person_outline,
                      iconColor: AppColors.infoDark,
                      title: '지원자 모드로 전환',
                      onTap: () => userProvider.toggleAdminMode(),
                      // toggleAdminMode() → notifyListeners() → AuthWrapper 반응형 라우팅 → UserRootScreen
                    ),
                  _SettingsItem(
                    icon: Icons.logout_outlined,
                    // [DU525] 탈퇴 '진입' 행은 중립 — 위험색은 확인 순간에만(회원탈퇴 링크 DU245 · 로그아웃 DU247 과 같다).
                    iconColor: AppColors.grey600,
                    title: '서브관리자 탈퇴',
                    subtitle: '${user!.subAdminBusinessIds.length}개 사업장',
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const SubadminLeaveScreen())),
                  ),
                ]),
              ],

              SizedBox(height: ResponsiveHelper.spacing(context, 20)),

              // ── [사업장 관리] ─────────────────────────────────────
              // BUSINESS_ADMIN 또는 SUB_ADMIN(관리자 모드)에게 표시.
              // 권한별 개별 항목은 nullable로 처리해 _buildMenuGroup에서 자동 필터.
              if (showAdminSection) ...[
                _buildSectionHeader(
                    context, '사업장 관리', Icons.business_outlined),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                // [5D.2A] BUSINESS_ADMIN: 사업장 서류 관리 → BusinessListScreen
                // DocumentManagementScreen은 legacy users/{uid} 경로만 업데이트 — BUSINESS_ADMIN primary UX 부적합
                if (isOwner) ...[
                  _buildMenuGroup(context, [
                    _SettingsItem(
                      icon: Icons.description_outlined,
                      iconColor: AppColors.successDark,
                      title: '사업장 서류 관리',
                      // [X0 실기기 2026-11-25] '사업장 정보'와 같은 목록→정보 화면으로 가던 것을
                      //   목록→수정 폼 '정보·서류' 단계로 연결(사업자등록증 확인·교체).
                      onTap: () => NavigationHelper.push<void>(context,
                          destination: const BusinessListScreen(openDocuments: true)),
                    ),
                  ]),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                ],
                // 날인 카드: BUSINESS_ADMIN 항상 / SubAdmin은 canManageContract일 때만
                if (isOwner ||
                    !perms.checkFocus(Perm.manageContract).hidesAffordance) ...[
                  KeyedSubtree(key: _sealKey, child: _buildSealCard(context, user)),
                  SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                ],
                _buildMenuGroup(context, [
                  _SettingsItem(
                    icon: Icons.business_outlined,
                    iconColor: AppColors.purpleDark,
                    title: '사업장 정보',
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const BusinessListScreen())),
                  ),
                  isOwner ||
                          !perms.checkFocus(Perm.manageTo).hidesAffordance
                      ? _SettingsItem(
                          icon: Icons.work_outline,
                          iconColor: AppColors.warningDark,
                          title: '업무 관리',
                          onTap: () async {
                            final nav = Navigator.of(context);
                            final biz =
                                await BusinessPickerHelper.pick(context);
                            if (biz == null || !mounted) return;
                            nav.push(MaterialPageRoute(
                                builder: (_) => WorkTypeManagementScreen(
                                    businessId: biz.id,
                                    businessName: biz.name)));
                          },
                        )
                      : null,
                  isOwner
                      ? _SettingsItem(
                          icon: Icons.group_outlined,
                          iconColor: theme.primaryColor,
                          title: '팀원 관리',
                          onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) =>
                                      const MemberManagementScreen())),
                        )
                      : null,
                ]),
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
              ],

              // ── [계약] ────────────────────────────────────────────
              // BUSINESS_ADMIN 또는 canManageContract SUB_ADMIN에게 표시.
              if (showAdminSection &&
                  (isOwner ||
                      !perms.checkFocus(Perm.manageContract).hidesAffordance)) ...[
                _buildSectionHeader(
                    context, '계약', Icons.description_outlined),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildMenuGroup(context, [
                  _SettingsItem(
                    icon: Icons.folder_open_outlined,
                    iconColor: AppColors.infoDark,
                    title: '계약 관리',
                    onTap: () async {
                      final nav = Navigator.of(context);
                      // [BUSINESS-ARCHIVE] 운영 종료한 사업장의 계약도 볼 수 있어야 한다.
                      final biz = await BusinessPickerHelper.pick(context,
                          includeClosed: true);
                      if (biz == null || !mounted) return;
                      nav.push(MaterialPageRoute(
                          builder: (_) => AdminContractManagementScreen(
                              businessId: biz.id,
                              businessName: biz.name)));
                    },
                  ),
                  _SettingsItem(
                    icon: Icons.article_outlined,
                    iconColor: AppColors.infoDark,
                    title: '계약서 템플릿',
                    onTap: () async {
                      final nav = Navigator.of(context);
                      final biz = await BusinessPickerHelper.pick(context);
                      if (biz == null || !mounted) return;
                      if (kDebugMode) {
                        debugPrint(
                            '📋 [settings/contractTemplate] businessId=${biz.id}');
                      }
                      nav.push(MaterialPageRoute(
                          builder: (_) =>
                              ContractTemplateListScreen(businessId: biz.id)));
                    },
                  ),
                ]),
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
              ],

              // ── [분석] ────────────────────────────────────────────
              // BUSINESS_ADMIN 또는 canManageWage·canManageWorkers SUB_ADMIN에게 표시.
              if (showAdminSection &&
                  (isOwner ||
                      !perms.checkFocus(Perm.manageWage).hidesAffordance ||
                      !perms.checkFocus(Perm.manageWorkers).hidesAffordance)) ...[
                _buildSectionHeader(context, '분석', Icons.bar_chart_outlined),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildMenuGroup(context, [
                  isOwner ||
                          !perms.checkFocus(Perm.manageWage).hidesAffordance
                      ? _SettingsItem(
                          icon: Icons.insights_outlined,
                          iconColor: AppColors.purpleDark,
                          title: '통계',
                          onTap: () async {
                            final nav = Navigator.of(context);
                            final biz = await BusinessPickerHelper.pick(
                                context,
                                includeClosed: true);
                            if (biz == null || !mounted) return;
                            // [ADMIN-MONTHLY-1] 메뉴는 '현재 사업장'의 급여 권한으로 열리지만 선택지는
                            //   배정된 사업장 전부다. 급여 권한이 없는 사업장의 통계는 서버가 금액을 빼고
                            //   주므로 화면에는 인건비 0원·'미확정'으로 보였다(LOCAL 재현). 고른 사업장으로 다시 본다.
                            if (!AdminPermissions.fromUserProvider(userProvider)
                                .can(Perm.manageWage, biz.id)) {
                              ToastHelper.showWarning(
                                  '이 사업장의 급여 관리 권한이 없어 통계를 열 수 없어요.');
                              return;
                            }
                            nav.push(MaterialPageRoute(
                                builder: (_) =>
                                    AdminStatsScreen(businessIds: [biz.id])));
                          },
                        )
                      : null,
                  isOwner ||
                          !perms.checkFocus(Perm.manageWorkers).hidesAffordance
                      ? _SettingsItem(
                          icon: Icons.rate_review_outlined,
                          iconColor: AppColors.warningDark,
                          title: '리뷰 관리',
                          onTap: () async {
                            final nav = Navigator.of(context);
                            final biz = await BusinessPickerHelper.pick(
                                context,
                                includeClosed: true);
                            if (biz == null || !mounted) return;
                            nav.push(MaterialPageRoute(
                                builder: (_) =>
                                    AdminReviewListScreen(businessId: biz.id)));
                          },
                        )
                      : null,
                ]),
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
              ],

              // ── 관리자 메뉴 (슈퍼) ──────────────────────────────
              if (isSuper) ...[
                _buildSectionHeader(
                    context, '관리자 메뉴', Icons.admin_panel_settings_outlined),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildMenuGroup(context, [
                  _SettingsItem(
                    icon: Icons.people_outline,
                    iconColor: AppColors.errorDark,
                    title: '전체 사용자 관리',
                    onTap: () => NavigationHelper.push(context,
                        destination: const AllUsersScreen()),
                  ),
                  _SettingsItem(
                    icon: Icons.business_center_outlined,
                    iconColor: AppColors.purpleDark,
                    title: '전체 사업장 관리',
                    onTap: () => NavigationHelper.push(context,
                        destination: const AllBusinessesScreen()),
                  ),
                  _SettingsItem(
                    icon: Icons.gavel_outlined,
                    iconColor: AppColors.infoDark,
                    title: '약관 관리',
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) =>
                                const LegalTermsManagementScreen())),
                  ),
                  _SettingsItem(
                    icon: Icons.help_outline_rounded,
                    iconColor: AppColors.successDark,
                    title: '도움말 FAQ 관리',
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const HelpFaqManagementScreen())),
                  ),
                ]),
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                _buildSectionHeader(
                    context, '개발자 도구', Icons.developer_mode_outlined),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildMenuGroup(context, [
                  _SettingsItem(
                    icon: Icons.sync,
                    iconColor: AppColors.warningDark,
                    title: 'Application 마이그레이션',
                    onTap: () => _runApplicationMigration(context),
                  ),
                  _SettingsItem(
                    icon: Icons.access_time_filled,
                    iconColor: AppColors.info,
                    title: '총 근무시간 마이그레이션',
                    subtitle: 'totalWorkHours 0 오류 복구',
                    onTap: () => _runWorkHoursMigration(context),
                  ),
                ]),
                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
              ],

              // ── 알림 ─────────────────────────────────────────────
              _buildSectionHeader(context, '알림', Icons.notifications_outlined),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              _buildNotificationToggleCard(context),
              if (_isPushEnabled) ...[
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
                _buildNotifExpandTile(context,
                    isEffectiveAdmin:
                        showAdminSection || isSuper),
              ],
              SizedBox(height: ResponsiveHelper.spacing(context, 4)),
              _buildMenuGroup(context, [
                _SettingsItem(
                  icon: Icons.settings_applications_outlined,
                  iconColor: AppColors.grey600,
                  title: '시스템 알림 설정',
                  onTap: () async => openAppSettings(),
                ),
              ]),
              SizedBox(height: ResponsiveHelper.spacing(context, 20)),

              // ── 앱 정보 ──────────────────────────────────────────
              _buildSectionHeader(context, '앱 정보', Icons.info_outline),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              _buildInfoCard(context, items: [
                {
                  'icon': Icons.phone_android,
                  'title': '앱 버전',
                  'value': _appVersion.isEmpty ? '...' : _appVersion,
                },
              ]),
              SizedBox(height: ResponsiveHelper.spacing(context, 20)),

              // ── 도움말 ───────────────────────────────────────────
              _buildSectionHeader(context, '도움말', Icons.help_outline),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              _buildMenuGroup(context, [
                _SettingsItem(
                  icon: Icons.help_outline,
                  iconColor: AppColors.infoDark,
                  title: '도움말 (Q&A)',
                  onTap: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const HelpScreen())),
                ),
                _SettingsItem(
                  icon: Icons.tour_outlined,
                  iconColor: AppColors.purpleDark,
                  title: '가이드 다시 보기',
                  // [R7-ONBOARDING.1] 두 가지를 고쳤다.
                  //
                  //   ① `TourHelper.resetAll()` 이 **모든 역할**의 투어 기록을
                  //      지웠다. 관리자가 가이드를 한 번 보면 지원자 홈의
                  //      자동 투어까지 되살아났다(하위관리자는 모드 전환만으로
                  //      그 상태를 만났다). 보는 것과 기록을 지우는 것은
                  //      다른 일이다 — 이제 아무 플래그도 건드리지 않는다.
                  //
                  //   ② 지우고 나서 완료 표시를 하지 않아, 다음 홈 진입에서
                  //      투어가 **자동으로 다시** 떴다. 자동 노출 자체를
                  //      없앴으므로 그 경로도 사라졌다.
                  onTap: () async {
                    final role =
                        context.read<UserProvider>().currentUser?.role.name ??
                            'USER';
                    await pushTourScreen(context, role: role);
                  },
                ),
              ]),
              SizedBox(height: ResponsiveHelper.spacing(context, 20)),

              // ── 법적 고지 ─────────────────────────────────────────
              // [LEGAL-FIX 2026-08-10] 사용자가 약관을 언제든 열람할 수 있도록 추가
              // 개인정보보호법 제35조(열람 요구권) + Google Play 정책 요구사항
              _buildSectionHeader(context, '법적 고지', Icons.policy_outlined),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              _buildMenuGroup(context, [
                _SettingsItem(
                  icon: Icons.article_outlined,
                  iconColor: AppColors.grey600,
                  title: '서비스 이용약관',
                  onTap: () =>
                      _showTermsInApp(context, 'service_terms', '서비스 이용약관'),
                ),
                _SettingsItem(
                  icon: Icons.privacy_tip_outlined,
                  iconColor: AppColors.infoDark,
                  title: '개인정보 처리방침',
                  onTap: () =>
                      _showTermsInApp(context, 'privacy_policy', '개인정보 처리방침'),
                ),
                _SettingsItem(
                  icon: Icons.location_on_outlined,
                  iconColor: AppColors.successDark,
                  title: '위치정보 이용 동의',
                  onTap: () =>
                      _showTermsInApp(context, 'location_terms', '위치정보 이용 동의'),
                ),
              ]),
              SizedBox(height: ResponsiveHelper.spacing(context, 24)),

              // ── 로그아웃 / 회원탈퇴 ─────────────────────────────
              _buildLogoutButton(context, userProvider),
              SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              _buildDeleteAccountButton(context, userProvider),
              SizedBox(height: ResponsiveHelper.spacing(context, 24)),
            ],
        );

        // [R7-P3-4] 지원자 경로도 flat shell 로 맞춘다.
        //
        //   P1-6 에서 관리자 경로만 바꾸고 지원자 쪽은 P2 소유라 남겨 뒀다.
        //   그 사이 MY 탭·홈·일정·일자리가 모두 flat 이 되어, 이 화면만
        //   파란 헤더로 열리고 있었다. 프로필 블록의 대비 문제는 관리자 경로가
        //   이미 푼 방식(brand 색 카드)을 **그대로** 쓴다 — 내용·문구 동일.
        //
        //   지원자 경로에만 있던 기능은 잃지 않는다:
        //   우상단 홈·알림(배지 포함)과 미서명 계약 바. 새로고침은 원래 없었다.
        //   관리자 경로에는 이 셋을 **더하지 않는다** — 없던 것을 만들지 않는다.
        return AppPageScaffold(
          title: useAdminShell
              ? (showAdminSection ? '관리' : '설정')
              : '설정',
          actions: useAdminShell ? const [] : appPageActions(context),
          bottomNavigationBar: useAdminShell
              ? null
              : const PendingContractBar(useSafeArea: true),
          body: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  ResponsiveHelper.spacing(context, 16),
                  ResponsiveHelper.spacing(context, 12),
                  ResponsiveHelper.spacing(context, 16),
                  0,
                ),
                // [P4.2B-ID-01] 관리자 경로만 tonal 로 내렸다.
                //
                //   이 블록에는 InkWell 도 onTap 도 없다 — 프로필 편집도,
                //   역할 전환도, 사업장 전환도 아니다. 순수한 이름표다.
                //   그런데 관리 탭에서 가장 진한 면(primary 100%)을 그것이
                //   차지하고, 실제로 누를 수 있는 모든 메뉴 행은 흰 바탕에
                //   회색 아이콘이었다. **만질 수 없는 것이 가장 강했다.**
                //
                //   [R7-P4.2B VR-03] 세 안을 360dp 에서 직접 그려 재 봤다.
                //     x1.0  A=103  B/C=88 / x1.3  A=118  B/C=123
                //   높이는 근거가 아니다(큰 글꼴에서 역전). 근거는 면적의
                //   강도다. B(흰 면)는 아래 메뉴 행과 구별이 사라져 이름표가
                //   또 하나의 누를 수 있는 행처럼 읽혔다. C 는 brand 를
                //   유지하면서 강도만 내린다.
                //
                //   지원자 경로는 그대로 둔다 — 그쪽 블록은 이름표가 아니라
                //   근무·평점·지각·노쇼를 담은 정보 면이라 성격이 다르다.
                //
                // [DU531 · 감사128 V2] 지원자 경로도 같은 옅은 brand 면으로 낮춘다 — 면 · 글자색만 통일하고
                //   크기 · 여백(아래 `tonal`) · 통계 · 배지 · 문구는 경로별 그대로다.
                child: Container(
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                        color: theme.primaryColor.withValues(alpha: 0.16)),
                  ),
                  child: _buildHeaderProfile(context, userProvider,
                      tonal: useAdminShell),
                ),
              ),
              Expanded(child: listBody),
            ],
          ),
        );
      },
    );
  }

  /// ✨ 세련된 프로필 카드
  /// 파란 헤더 — 가로 compact 프로필 (공간 최소화)
  Widget _buildSettingsAvatar(BuildContext context, UserModel? user,
      {bool tonal = false}) {
    // [P4.2B-ID-01] tonal 면 위에서는 흰 아이콘이 보이지 않는다.
    //   아바타 크기도 함께 내린다 — 이름표가 첫 화면을 덜 차지한다.
    // [DU531 · 감사128 V2] 색은 두 경로 모두 옅은 면 기준(brand 아이콘 · brand 10% 원). `tonal` 은 크기만 가른다.
    final fg = Theme.of(context).primaryColor;
    final size = ResponsiveHelper.spacing(context, tonal ? 44 : 52);
    final photoUrl = user?.profileImageUrl;
    final hasPhoto = photoUrl != null && photoUrl.isNotEmpty;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Theme.of(context).primaryColor.withValues(alpha: 0.10),
        shape: BoxShape.circle,
      ),
      child: ClipOval(
        child: hasPhoto
            ? CachedNetworkImage(
                imageUrl: photoUrl,
                fit: BoxFit.cover,
                placeholder: (_, __) => Icon(
                  Icons.person,
                  size: ResponsiveHelper.iconSize(context, tonal ? 24 : 30),
                  color: fg,
                ),
                errorWidget: (_, __, ___) => Icon(
                  Icons.person,
                  size: ResponsiveHelper.iconSize(context, tonal ? 24 : 30),
                  color: fg,
                ),
              )
            : Icon(
                Icons.person,
                size: ResponsiveHelper.iconSize(context, tonal ? 24 : 30),
                color: fg,
              ),
      ),
    );
  }

  Widget _buildHeaderProfile(BuildContext context, UserProvider userProvider,
      {bool tonal = false}) {
    final user = userProvider.currentUser;
    final isUser = user?.isUser == true;
    // [P4.2B-ID-01] tonal 면에서는 흰 글자가 전부 사라진다. 색만 바꾸고
    //   구성(아바타 · 이름 · @아이디 · 역할 배지)과 문구는 그대로 둔다.
    // [DU531 · 감사128 V2] 두 경로 모두 옅은 brand 면 위다 — 이름 textPrimary · 보조 textSecondary.
    //   역할 칩은 역할과 무관하게 같은 중립(흰 면 · textSecondary)이고 역할은 글자(역할명)로 말한다.
    //   `tonal` 은 이제 크기 · 여백만 가른다(관리자 44 · 14 / 지원자 52 · 16).
    const nameColor = AppColors.textPrimary;
    const subColor = AppColors.textSecondary;
    const badgeFg = AppColors.textSecondary;
    const badgeBg = AppColors.surface;
    // [.61] 지원자 통계 줄 — 값은 이름 색 · 이름표는 보조 색(값/라벨 위계).
    const statValue = nameColor;
    const statLabel = subColor;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, tonal ? 14 : 16),
        ResponsiveHelper.spacing(context, tonal ? 14 : 4),
        ResponsiveHelper.spacing(context, tonal ? 14 : 16),
        ResponsiveHelper.spacing(context, tonal ? 14 : 16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 아바타(좌) + 이름/역할(우) 가로 배치
          Row(
            children: [
              // 작은 아바타
              _buildSettingsAvatar(context, user, tonal: tonal),
              SizedBox(width: ResponsiveHelper.spacing(context, tonal ? 12 : 14)),
              // 이름 + 아이디 + 역할
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user?.name ?? '사용자',
                      style: ResponsiveHelper.subtitleStyle(context).copyWith(
                        color: nameColor,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '@${user?.username ?? 'username'}',
                      style:
                          ResponsiveHelper.tinyStyle(context, color: subColor),
                    ),
                    const SizedBox(height: 6),
                    // 역할 배지 (작게)
                    // [UI-BALANCE.38] 관리자 홈과 같은 규칙 — 폭이 모자라는 큰 글자에서는 채움·테두리·아이콘 없이
                    //   글자만 둔다(역할 표시는 유지, 이름보다 무겁지 않게). 기본 크기는 예전 배지 그대로.
                    if (!TextLayout.fits(context, MediaQuery.sizeOf(context).width, 360))
                      Text(
                        CommonWidgets.getRoleName(user?.roleString ?? 'USER'),
                        style: ResponsiveHelper.tinyStyle(context,
                            color: badgeFg, fontWeight: FontWeight.w600),
                      )
                    else
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: ResponsiveHelper.spacing(context, 8),
                        vertical: ResponsiveHelper.spacing(context, 3),
                      ),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            PermissionFacts.roleOf(user) == AdminRole.superAdmin
                                ? Icons.verified_user
                                : PermissionFacts.roleOf(user) == AdminRole.owner
                                    ? Icons.admin_panel_settings
                                    : Icons.person,
                            size: ResponsiveHelper.iconSize(context, 12),
                            color: badgeFg,
                          ),
                          SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                          Text(
                            CommonWidgets.getRoleName(
                                user?.roleString ?? 'USER'),
                            style: ResponsiveHelper.tinyStyle(context,
                                color: badgeFg,
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          // ── 지원자 근무 통계 (한 줄 compact) — [5A.2A] 신뢰도 점수/등급/재시작 제거
          if (isUser && user != null) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 12)),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 12),
                vertical: ResponsiveHelper.spacing(context, 8),
              ),
              decoration: BoxDecoration(
                // [DU531 · 감사128 V2] 옅은 면 위 중립 칸 — 반투명 흰색(진한 면 전용)을 흰 면으로.
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(10),
              ),
              // [.61] Row 는 392·2.0 에서 32px 넘쳤다 — 통계 단위로 줄을 바꾼다.
              child: Wrap(
                runSpacing: ResponsiveHelper.spacing(context, 6),
                children: [
                  // 통계 4개 inline
                  _miniStat(context, '근무', '${user.totalWorkDays}일',
                      valueColor: statValue, labelColor: statLabel),
                  _miniStat(
                      context, '평점', user.averageRating.toStringAsFixed(1),
                      valueColor: statValue, labelColor: statLabel),
                  _miniStat(context, '지각(90일)', '${user.recentLateCount}회',
                      valueColor: statValue, labelColor: statLabel),
                  _miniStat(context, '노쇼(90일)', '${user.recentNoShowCount}회',
                      valueColor: statValue, labelColor: statLabel),
                ],
              ),
            ),

            // 배지 영역 (보유 배지 있을 때만 표시)
            if (user.badges.isNotEmpty) ...[
              SizedBox(height: ResponsiveHelper.spacing(context, 12)),
              BadgeDisplayWidget(
                badgeIds: user.badges,
                compact: true,
                maxDisplay: 8,
              ),
            ],
          ],
        ],
      ),
    );
  }

  // [.61] tonal(관리 탭 SubAdmin) 면에서 흰 글자가 배경에 묻혔다 — 머리 블록과 같은 색을 받는다.
  Widget _miniStat(BuildContext context, String label, String value,
      {required Color valueColor, required Color labelColor}) {
    return Padding(
      padding: EdgeInsets.only(left: ResponsiveHelper.spacing(context, 8)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value,
              style: ResponsiveHelper.tinyStyle(context,
                  color: valueColor, fontWeight: FontWeight.bold)),
          Text(label,
              style: ResponsiveHelper.tinyStyle(context,
                  color: labelColor)),
        ],
      ),
    );
  }

  // [5A.2A] _showRestartProgramDialog 제거 — 재시작 프로그램 폐기

  /// [DU241] 섹션 제목 — 관리자 홈(S010)·슈퍼관리자 홈(S062)과 같은 16 bold 본문색, 글자만.
  ///   [icon] 은 호출부 호환을 위해 남기고 그리지 않는다(시안의 섹션 제목은 아이콘이 없다).
  Widget _buildSectionHeader(
      BuildContext context, String title, IconData icon) {
    return Padding(
      padding: EdgeInsets.only(left: ResponsiveHelper.spacing(context, 4)),
      // 원문 그대로 — 짧은 두세 낱말이라 낱말 결합 문자가 필요 없고, 기존 시험·접근성이 원문으로 찾는다.
      child: Text(
        title,
        style: const TextStyle(
            fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.textPrimary),
      ),
    );
  }

  /// [PERF] 내 서류 관리 메뉴 아이템 — subtitle·subtitleColor 중복 계산 방지
  _SettingsItem _buildDocumentMenuItem(BuildContext context, UserModel? user) {
    final idDone = user?.hasIdDocument ?? false;
    final accDone = (user?.bankName?.isNotEmpty ?? false) &&
        (user?.accountNumber?.isNotEmpty ?? false);
    final bookDone = user?.hasBankbookDocument ?? false;
    final done = [idDone, accDone, bookDone].where((v) => v).length;
    return _SettingsItem(
      icon: Icons.folder_special_outlined,
      iconColor: AppColors.successDark,
      title: '내 서류 관리',
      subtitle: done == 3
          ? '신분증 · 계좌 · 통장사본 모두 완료'
          : done == 0
              ? '신분증 · 계좌 · 통장사본 미등록'
              : '서류 $done/3 완료',
      // [DU241] 상태색은 글자용 진한 토큰(흰 카드 위 ≥4.5).
      subtitleColor: done == 3
          ? AppColors.successDark
          : done == 0
              ? AppColors.errorDark
              : AppColors.warningDark,
      onTap: () => NavigationHelper.push<bool>(context,
          destination: const DocumentManagementScreen()),
    );
  }

  /// 여러 메뉴 항목을 하나의 카드로 묶는 그룹 위젯
  Widget _buildMenuGroup(BuildContext context, List<_SettingsItem?> items) {
    final valid = items.whereType<_SettingsItem>().toList();
    if (valid.isEmpty) return const SizedBox.shrink();
    return Container(
      decoration: CommonWidgets.compactCardDecoration(),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(
          children: [
            for (int i = 0; i < valid.length; i++) ...[
              _buildMenuRow(context, valid[i]),
              if (i < valid.length - 1)
                Divider(
                    height: 1,
                    indent: ResponsiveHelper.spacing(context, 64),
                    thickness: 1,
                    color: AppColors.grey100),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMenuRow(BuildContext context, _SettingsItem item) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: item.onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: ResponsiveHelper.spacing(context, 16),
            vertical: ResponsiveHelper.spacing(context, 12),
          ),
          child: Row(children: [
            // [DU241] 아이콘은 중립 — S010 '처리할 일' 행과 같은 grey100 상자·grey600. 색으로 종류를 말하지 않는다.
            //   되돌리기 어려운 행동(iconColor=error, 예: 서브관리자 탈퇴)만 위험색을 남긴다.
            Container(
              width: ResponsiveHelper.spacing(context, 36),
              height: ResponsiveHelper.spacing(context, 36),
              decoration: BoxDecoration(
                color: item.iconColor == AppColors.error
                    ? AppColors.errorBg
                    : AppColors.grey100,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(item.icon,
                  color: item.iconColor == AppColors.error
                      ? AppColors.errorDark
                      : AppColors.grey600,
                  size: ResponsiveHelper.iconSize(context, 18)),
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 12)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 제목·설명은 원문 그대로 — 짧은 문구이고, 기존 시험·접근성이 원문으로 찾는다.
                  Text(item.title,
                      style: ResponsiveHelper.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.w600)),
                  if (item.subtitle != null)
                    Text(item.subtitle!,
                        style: ResponsiveHelper.smallStyle(context,
                            color: item.subtitleColor ?? AppColors.textSecondary)),
                ],
              ),
            ),
            Icon(Icons.chevron_right,
                size: ResponsiveHelper.iconSize(context, 18),
                color: AppColors.grey400),
          ]),
        ),
      ),
    );
  }

  /// ✨ 세련된 정보 카드
  Widget _buildInfoCard(
    BuildContext context, {
    required List<Map<String, dynamic>> items,
  }) {
    return Container(
      decoration: CommonWidgets.compactCardDecoration(),
      child: Column(
        children: List.generate(items.length, (index) {
          final item = items[index];
          final isLast = index == items.length - 1;
          return Column(children: [
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 16),
                vertical: ResponsiveHelper.spacing(context, 12),
              ),
              child: Row(children: [
                // [DU241] 중립 아이콘 상자(S010 과 같음).
                Container(
                  width: ResponsiveHelper.spacing(context, 36),
                  height: ResponsiveHelper.spacing(context, 36),
                  decoration: BoxDecoration(
                    color: AppColors.grey100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    item['icon'] as IconData,
                    color: AppColors.grey600,
                    size: ResponsiveHelper.iconSize(context, 18),
                  ),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(item['title'] as String,
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(fontWeight: FontWeight.w600)),
                      Text(item['value'] as String,
                          style: ResponsiveHelper.bodyStyle(context,
                              color: AppColors.textSecondary)), // [DU241]
                    ],
                  ),
                ),
              ]),
            ),
            if (!isLast)
              Divider(
                  height: 1,
                  indent: ResponsiveHelper.spacing(context, 64),
                  thickness: 1,
                  color: AppColors.grey100),
          ]);
        }),
      ),
    );
  }

  Widget _buildNotificationToggleCard(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: CommonWidgets.compactCardDecoration(),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 16),
          vertical: ResponsiveHelper.spacing(context, 12),
        ),
        child: Row(children: [
          // [DU241] 중립 아이콘 상자(S010 과 같음) — 켜짐/꺼짐은 스위치와 문구가 말한다.
          Container(
            width: ResponsiveHelper.spacing(context, 36),
            height: ResponsiveHelper.spacing(context, 36),
            decoration: BoxDecoration(
              color: AppColors.grey100,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.notifications_active,
                color: AppColors.grey600, size: ResponsiveHelper.iconSize(context, 18)),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('푸시 알림',
                    style: ResponsiveHelper.bodyStyle(context)
                        .copyWith(fontWeight: FontWeight.w600)),
                Text(
                  _isPushEnabled ? '알림을 받고 있습니다' : '알림이 꺼져 있습니다',
                  style: ResponsiveHelper.tinyStyle(context,
                      color: AppColors.textSecondary), // [DU241]
                ),
              ],
            ),
          ),
          _isLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Switch(
                  value: _isPushEnabled,
                  onChanged: _togglePushNotification,
                  activeThumbColor: theme.primaryColor,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
        ]),
      ),
    );
  }

  Widget _buildNotifExpandTile(BuildContext context,
      {bool isEffectiveAdmin = false}) {
    final theme = Theme.of(context);
    final items = isEffectiveAdmin
        ? [
            (
              UserModel.notifReviewAlert,
              '리뷰 요청 알림',
              Icons.rate_review_outlined
            ),
            (UserModel.notifContractAlert, '계약 알림', Icons.description_outlined),
            (UserModel.notifWageAlert, '임금 확정 알림', Icons.payments_outlined),
          ]
        : [
            (UserModel.notifWorkReminder, '근무 리마인더', Icons.schedule_outlined),
            (
              UserModel.notifApplicationUpdate,
              '지원 결과 알림',  // 거절·취소·일정변경 (확정·취소는 항상 수신)
              Icons.check_circle_outline
            ),
            (
              UserModel.notifReviewAlert,
              '리뷰 요청 알림',
              Icons.rate_review_outlined
            ),
            (UserModel.notifContractAlert, '계약 알림', Icons.description_outlined),
            (UserModel.notifWageAlert, '임금 확정 알림', Icons.payments_outlined),
            (
              UserModel.notifToMatchAlert,
              '새 일자리 알림',
              Icons.work_outline
            ),
          ];
    final enabledCount =
        items.where((item) => _notifPrefs[item.$1] ?? true).length;

    return Container(
      decoration: CommonWidgets.compactCardDecoration(),
      child: Column(
        children: [
          // 헤더 — 탭으로 펼치기/접기
          InkWell(
            onTap: () => setState(() => _isNotifExpanded = !_isNotifExpanded),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 16),
                vertical: ResponsiveHelper.spacing(context, 12),
              ),
              child: Row(children: [
                Icon(Icons.tune_outlined,
                    size: ResponsiveHelper.iconSize(context, 18),
                    color: AppColors.grey600), // [DU241] 중립 아이콘
                SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                Expanded(
                  child: Text('알림 세부 설정',
                      style: ResponsiveHelper.bodyStyle(context)),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('$enabledCount/${items.length}',
                      style: ResponsiveHelper.tinyStyle(context,
                              color: theme.primaryColor)
                          .copyWith(fontWeight: FontWeight.w600)),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                AnimatedRotation(
                  turns: _isNotifExpanded ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: Icon(Icons.keyboard_arrow_down,
                      size: ResponsiveHelper.iconSize(context, 22),
                      color: AppColors.grey400),
                ),
              ]),
            ),
          ),
          // 펼쳐지는 개별 항목
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeInOut,
            child: _isNotifExpanded
                ? Column(
                    children: [
                      const Divider(height: 1, color: AppColors.grey100),
                      ...items.asMap().entries.map((entry) {
                        final i = entry.key;
                        final (key, label, icon) = entry.value;
                        final enabled = _notifPrefs[key] ?? true;
                        return Column(
                          children: [
                            Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal:
                                    ResponsiveHelper.spacing(context, 16),
                                vertical: ResponsiveHelper.spacing(context, 10),
                              ),
                              child: Row(children: [
                                Icon(icon,
                                    size:
                                        ResponsiveHelper.iconSize(context, 18),
                                    color: enabled
                                        ? AppColors.grey600 // [DU241] 중립 — 켜짐은 스위치가 말한다
                                        : AppColors.grey400),
                                SizedBox(
                                    width:
                                        ResponsiveHelper.spacing(context, 12)),
                                Expanded(
                                  child: Text(label,
                                      style: ResponsiveHelper.bodyStyle(context)
                                          .copyWith(
                                              color: enabled
                                                  ? null
                                                  : AppColors.textSecondary)), // [DU241] 꺼진 항목도 읽힌다
                                ),
                                Switch(
                                  value: enabled,
                                  onChanged: _isNotifPrefsLoading
                                      ? null
                                      : (v) => _toggleNotifPref(key, v),
                                  activeThumbColor: theme.primaryColor,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                              ]),
                            ),
                            if (i < items.length - 1)
                              const Divider(
                                  height: 1,
                                  indent: 46,
                                  color: AppColors.grey100),
                          ],
                        );
                      }),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }


  /// part 파일(extension)에서 화면을 다시 그릴 때 쓰는 통로 — setState 와 같다(R2-T2 분할).
  void _rebuild(VoidCallback fn) => setState(fn);
}


// ─────────────────────────────────────────────────────────────────────────────

// ── 설정 메뉴 그룹용 데이터 클래스 ─────────────────────────────────
class _SettingsItem {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final Color? subtitleColor;
  final VoidCallback onTap;

  const _SettingsItem({
    required this.icon,
    required this.iconColor,
    required this.title,
    this.subtitle,
    this.subtitleColor,
    required this.onTap,
  });
}

// [DU263] 약관 읽기 전용 화면은 공용 TermsReadOnlyScreen(lib/widgets/common/terms_read_only_screen.dart)으로 옮겼다.
