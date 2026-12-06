import '../../utils/server_reject_codes.dart' show adminActionErrorMessage;
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Providers
import '../../providers/user_provider.dart';
import '../../services/analytics_service.dart';

// Utils
import 'package:cloud_functions/cloud_functions.dart';
import '../../api/alfit_api.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../../utils/toast_helper.dart';

// Widgets
import '../../widgets/common/loading_widget.dart';

// Services
import 'package:firebase_auth/firebase_auth.dart';
import '../../services/auth_service.dart';
import '../../services/fcm_service.dart';

// Screens
import 'auth_start_screen.dart'; // [ALFIT-AUTH-KAKAO-ONBOARDING.1] '회원가입' = 카카오 시작 화면
import '../../theme/app_colors.dart';

/// [판정280 C280-01] 휴대폰 본인인증으로 비밀번호를 찾는 길이 닫혔다는 안내(서버 LEGACY_PASS_FLOW_CLOSED).
const String kLegacyPassResetClosedMessage =
    '휴대폰 본인인증으로 비밀번호를 찾는 방법은 종료됐어요. 카카오로 시작하거나 고객센터에 문의해 주세요.';

/// ALfit 로그인 화면 - 포커스 이동 + 아이디/비밀번호 찾기
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.openedFromStart = false});

  /// [ALFIT-AUTH-KAKAO-ONBOARDING.1] 시작 화면(AuthStartScreen)의 '아이디로 로그인' 으로 열렸다.
  ///   이때는 뒤로 버튼을 보이고, 로그인에 성공하면 이 화면을 닫는다(아래 AuthWrapper 가 이미 홈으로 바뀌었다).
  final bool openedFromStart;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _saveId = false;

  final _authService = AuthService();
  // [NEW-04] _auth 는 _PasswordResetSheet 내부에서 직접 생성 (LoginScreen에서 제거)

  final _usernameFocus = FocusNode();
  final _passwordFocus = FocusNode();

  // 바텀시트용 FocusNode + TextEditingController — 화면 lifecycle에서 관리
  // dismiss 애니메이션(300ms)이 끝나기 전에 dispose되면 TextField crash 발생하므로
  // addPostFrameCallback 대신 State.dispose()에서 일괄 정리
  final _findUsernameNameFocus = FocusNode();
  final _findUsernamePhoneFocus = FocusNode();
  final _findUsernameNameController = TextEditingController();
  final _findUsernamePhoneController = TextEditingController();

  // [NEW-04] 비밀번호 찾기 controller/focus는 _PasswordResetSheet가 자체 소유.
  // LoginScreen State에서 제거하여 lifecycle 불일치(disposed controller 참조) 원천 차단.

  @override
  void initState() {
    super.initState();
    _loadSavedId();
  }

  Future<void> _loadSavedId() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('saved_username') ?? '';
    // async gap 동안 사용자가 이미 타이핑했으면 덮어쓰지 않음
    if (saved.isNotEmpty && mounted && _usernameController.text.isEmpty) {
      setState(() {
        _usernameController.text = saved;
        _saveId = true;
      });
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    _findUsernameNameFocus.dispose();
    _findUsernamePhoneFocus.dispose();
    _findUsernameNameController.dispose();
    _findUsernamePhoneController.dispose();
    // [NEW-04] 비밀번호찾기 controller/focus는 _PasswordResetSheet.dispose()가 처리
    super.dispose();
  }

  Future<void> _handleLogin() async {
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();

    // 아이디 저장/삭제
    final prefs = await SharedPreferences.getInstance();
    if (_saveId) {
      await prefs.setString('saved_username', _usernameController.text.trim());
    } else {
      await prefs.remove('saved_username');
    }
    if (!mounted) return;

    final userProvider = context.read<UserProvider>();
    if (userProvider.isLoading) return;
    final success = await userProvider.signIn(
      _usernameController.text.trim(),
      _passwordController.text,
    );

    if (!mounted) return;
    if (success) {
      AnalyticsService.logLogin(userProvider.currentUser?.role.name ?? 'UNKNOWN');
      if (widget.openedFromStart && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    } else {
      // [L1 · 12-04] 옛 가입 미완료 계정은 복구 화면 대신 오류 문구 하나(AuthService.signIn → LoginGate.legacySignupClosedMessage).
      final err = userProvider.error;
      ToastHelper.showError(
        (err != null && err.isNotEmpty) ? err : '아이디 또는 비밀번호가 올바르지 않습니다.',
      );
    }
  }

  /// [판정280 C280-02] 카카오 시작 화면으로 — 시작 화면에서 왔으면 돌아가고, 아니면 연다.
  void _goKakaoStart() {
    if (!mounted) return;
    if (widget.openedFromStart && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => const AuthStartScreen()));
  }

  Future<void> _showFindUsernameDialog() async {
    // 이전 호출에서 남은 내용 초기화
    _findUsernameNameController.clear();
    _findUsernamePhoneController.clear();
    // [AUTH-FIX §4] 복수 계정 지원: null=미검색, []=없음, non-empty=발견
    List<Map<String, String>>? foundAccounts;
    bool isSearching = false;

    // [AUTH-FIX §5] 앞 2자리만 노출, 나머지 마스킹 (e.g. ab*****)
    String maskUsername(String u) =>
        u.length > 2 ? '${u.substring(0, 2)}${'*' * (u.length - 2)}' : u;

    String roleLabel(String role) {
      switch (role) {
        case 'BUSINESS_ADMIN': return '사업장 관리자';
        case 'USER': return '지원자';
        default: return role;
      }
    }

    await DialogHelper.showSheet(
        context,
        isScrollControlled: true,
        builder: (sheetContext) => StatefulBuilder(
            builder: (ctx, setSheetState) {
              Future<void> search() async {
                if (_findUsernameNameController.text.isEmpty) {
                  ToastHelper.showWarning('이름을 입력해주세요');
                  _findUsernameNameFocus.requestFocus();
                  return;
                }
                if (_findUsernamePhoneController.text.isEmpty) {
                  ToastHelper.showWarning('전화번호를 입력해주세요');
                  _findUsernamePhoneFocus.requestFocus();
                  return;
                }
                setSheetState(() => isSearching = true);
                final result = await _authService.findUsername(
                  name: _findUsernameNameController.text,
                  phone: _findUsernamePhoneController.text,
                );
                if (!ctx.mounted) return;
                setSheetState(() {
                  isSearching = false;
                  foundAccounts = result;
                });
              }

              return Padding(
                padding: EdgeInsets.only(bottom: MediaQuery.of(sheetContext).viewInsets.bottom),
                child: Container(
                  decoration: const BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                  ),
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(24, 0, 24, 40 + MediaQuery.of(ctx).padding.bottom),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            margin: const EdgeInsets.only(top: 12, bottom: 24),
                            width: 40, height: 4,
                            decoration: BoxDecoration(color: AppColors.grey300, borderRadius: BorderRadius.circular(2)),
                          ),
                        ),
                        if (foundAccounts == null) ...[
                          Text('아이디 찾기',
                              style: ResponsiveHelper.titleStyle(ctx).copyWith(fontWeight: FontWeight.w700, color: AppColors.grey900)),
                          const SizedBox(height: 6),
                          Text('가입 시 입력한 이름과 전화번호를 입력해주세요',
                              style: ResponsiveHelper.bodyStyle(ctx).copyWith(color: AppColors.textSecondary)),
                          const SizedBox(height: 24),
                          _buildSheetTextField(
                            context: ctx,
                            controller: _findUsernameNameController,
                            focusNode: _findUsernameNameFocus,
                            label: '이름', hint: '홍길동', icon: Icons.person_outline,
                            onSubmitted: (_) => _findUsernamePhoneFocus.requestFocus(),
                          ),
                          const SizedBox(height: 12),
                          _buildSheetTextField(
                            context: ctx,
                            controller: _findUsernamePhoneController,
                            focusNode: _findUsernamePhoneFocus,
                            label: '전화번호', hint: '01012345678', icon: Icons.phone_outlined,
                            keyboardType: TextInputType.phone, maxLength: 11,
                            onSubmitted: (_) => search(),
                          ),
                          const SizedBox(height: 24),
                          ElevatedButton(
                            onPressed: isSearching ? null : search,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Theme.of(ctx).primaryColor,
                              foregroundColor: AppColors.textOnDark,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              elevation: 0,
                            ),
                            child: isSearching
                                ? const SizedBox(width: 20, height: 20,
                                    child: CircularProgressIndicator(color: AppColors.textOnDark, strokeWidth: 2))
                                : Text('아이디 찾기', style: ResponsiveHelper.subtitleStyle(ctx, color: AppColors.textOnDark).copyWith(fontWeight: FontWeight.w600)),
                          ),
                        ] else if (foundAccounts!.isEmpty) ...[
                          const SizedBox(height: 8),
                          Icon(Icons.search_off_rounded, size: 60, color: AppColors.grey300),
                          const SizedBox(height: 16),
                          Text('일치하는 계정을 찾을 수 없어요',
                              textAlign: TextAlign.center,
                              style: ResponsiveHelper.subtitleStyle(ctx).copyWith(fontWeight: FontWeight.w700, color: AppColors.grey900)),
                          const SizedBox(height: 8),
                          Text('입력하신 정보를 다시 확인해주세요',
                              textAlign: TextAlign.center,
                              style: ResponsiveHelper.bodyStyle(ctx).copyWith(color: AppColors.textSecondary)),
                          const SizedBox(height: 28),
                          OutlinedButton(
                            onPressed: () => setSheetState(() => foundAccounts = null),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              side: BorderSide(color: Theme.of(ctx).primaryColor),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                            child: Text('다시 찾기',
                                style: ResponsiveHelper.subtitleStyle(ctx).copyWith(fontWeight: FontWeight.w600, color: Theme.of(ctx).primaryColor)),
                          ),
                        ] else ...[
                          // [AUTH-FIX §4] 복수 계정 결과 표시
                          const SizedBox(height: 8),
                          Icon(Icons.check_circle_rounded, size: 60, color: Theme.of(ctx).primaryColor),
                          const SizedBox(height: 16),
                          Text(
                            // [판정280 C280-02] 카카오로 가입한 계정만 있으면 '카카오로 가입하셨어요'.
                            foundAccounts!.every((a) => a['provider'] == 'kakao')
                                ? '카카오로 가입하셨어요'
                                : (foundAccounts!.length == 1 ? '아이디를 찾았어요' : '${foundAccounts!.length}개의 계정을 찾았어요'),
                            textAlign: TextAlign.center,
                            style: ResponsiveHelper.subtitleStyle(ctx).copyWith(fontWeight: FontWeight.w700, color: AppColors.grey900),
                          ),
                          const SizedBox(height: 20),
                          ...foundAccounts!.map((account) {
                            final username = account['username'] ?? '';
                            final role = account['role'] ?? '';
                            final isKakao = account['provider'] == 'kakao';
                            return Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
                              decoration: BoxDecoration(
                                color: Theme.of(ctx).primaryColor.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      // [판정280 C280-02] 카카오 계정은 아이디가 없다 — 가입 수단을 말한다.
                                      isKakao ? '카카오로 가입' : maskUsername(username),
                                      style: ResponsiveHelper.subtitleStyle(ctx).copyWith(
                                        fontWeight: FontWeight.w800,
                                        color: Theme.of(ctx).primaryColor,
                                        letterSpacing: 1.5,
                                      ),
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: Theme.of(ctx).primaryColor.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      roleLabel(role),
                                      style: ResponsiveHelper.smallStyle(ctx).copyWith(
                                        color: Theme.of(ctx).primaryColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                          const SizedBox(height: 14),
                          // [판정280 C280-02] 카카오로 가입한 계정이 있으면 카카오 시작으로 바로 잇는다.
                          if (foundAccounts!.any((a) => a['provider'] == 'kakao')) ...[
                            OutlinedButton(
                              onPressed: () {
                                FocusScope.of(ctx).unfocus();
                                Navigator.pop(sheetContext);
                                _goKakaoStart();
                              },
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 16),
                                side: BorderSide(color: Theme.of(ctx).primaryColor),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              ),
                              child: Text('카카오로 로그인하기',
                                  style: ResponsiveHelper.subtitleStyle(ctx).copyWith(
                                      fontWeight: FontWeight.w600, color: Theme.of(ctx).primaryColor)),
                            ),
                            const SizedBox(height: 10),
                          ],
                          ElevatedButton(
                            onPressed: () {
                              FocusScope.of(ctx).unfocus();
                              Navigator.pop(sheetContext);
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Theme.of(ctx).primaryColor,
                              foregroundColor: AppColors.textOnDark,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              elevation: 0,
                            ),
                            child: Text('확인', style: ResponsiveHelper.subtitleStyle(ctx, color: AppColors.textOnDark).copyWith(fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
      );
  }

  /// [NEW-04] 비밀번호 찾기 바텀시트 — controller/focus 소유권을 _PasswordResetSheet에 위임.
  /// LoginScreen이 AuthWrapper에 의해 dispose되어도 시트의 controller는 영향받지 않는다.
  Future<void> _showFindPasswordDialog() async {
    await DialogHelper.showSheet(
      context,
      isScrollControlled: true,
      builder: (sheetContext) => const _PasswordResetSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    // sizeOf / paddingOf 는 키보드 상태와 무관 — 키보드 애니메이션 중 리빌드 없음
    final size = MediaQuery.sizeOf(context);
    final sysPadding = MediaQuery.paddingOf(context);
    // [LOGIN-ONE-SCREEN.34] 좁은 화면·큰 글자에서도 로그인은 스크롤 없이 한 화면에 — 글자 대신 여백·장식을 줄인다.
    //   기본 배치는 배율 1.0 기준 높이 약 760dp 가 필요하다. 사용자 배율을 곱해 화면 높이에 안 들어가면 압축 배치:
    //   위 여백 12%→20, 로고 2.4→1.6배, 소개 문구 숨김, 카드·입력 사이 간격 축소. 읽는 글자(입력·버튼·안내)는 그대로.
    //   화면 크기로 한 번 정한다 — 키보드가 올라와도(sizeOf 불변) 배치가 바뀌지 않는다.
    final compact = !TextLayout.fits(context, size.height, 760);

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Builder(
        builder: (ctx) {
          final isLoading = ctx.select<UserProvider, bool>((p) => p.isLoading);
          return LoadingOverlay(
            isLoading: isLoading,
            message: '로그인 중...',
            child: Container(
              width: double.infinity,
              height: double.infinity,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Theme.of(ctx).primaryColor,
                    Theme.of(ctx).colorScheme.secondary,
                  ],
                ),
              ),
              child: Stack(
                children: [
                  // 빛번짐 — 상단 우측 (스플래시 동일)
                  Positioned(
                    top: -size.height * 0.12,
                    right: -size.width * 0.15,
                    child: Container(
                      width: size.width * 0.75,
                      height: size.width * 0.75,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.textOnDark.withValues(alpha: 0.07),
                      ),
                    ),
                  ),
                  // 빛번짐 — 하단 좌측
                  Positioned(
                    bottom: -size.height * 0.08,
                    left: -size.width * 0.2,
                    child: Container(
                      width: size.width * 0.65,
                      height: size.width * 0.65,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.textOnDark.withValues(alpha: 0.05),
                      ),
                    ),
                  ),
                  // 콘텐츠 — LayoutBuilder 없음
                  // size.height 기반 고정 패딩 → 키보드 프레임마다 재계산 없음 → 부드러운 전환
                  Positioned.fill(
                    child: SingleChildScrollView(
                      physics: const ClampingScrollPhysics(),
                      padding: EdgeInsets.only(
                        top: sysPadding.top + (compact ? 20 : size.height * 0.12),
                        bottom: math.max(24.0, sysPadding.bottom + 16),
                      ),
                      // [LOGIN-ONE-SCREEN.34] 압축 배치는 남는 높이 가운데에 둔다(기기 392·2.0: 카드가 위에 붙고 아래 절반이 비었다).
                      //   높이는 화면 크기(sizeOf)로만 정한다 — 키보드가 올라오면 스크롤될 뿐 배치는 그대로.
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: compact
                            ? math.max(0.0, size.height - sysPadding.top - 20 - math.max(24.0, sysPadding.bottom + 16))
                            : 0),
                        child: Align(alignment: compact ? Alignment.center : Alignment.topCenter, child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 로고 — 좌측 정렬, 아이콘 없음
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 28),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'ALfit',
                                  style: TextStyle(
                                    fontSize: ResponsiveHelper.titleStyle(ctx).fontSize! * (compact ? 1.6 : 2.4),
                                    fontWeight: FontWeight.w800,
                                    color: AppColors.textOnDark,
                                    letterSpacing: 2,
                                    height: 1,
                                  ),
                                ),
                                if (!compact) const SizedBox(height: 6),
                                if (!compact) Text(
                                  '나에게 딱 맞는 알바 매칭',
                                  style: ResponsiveHelper.bodyStyle(ctx).copyWith(
                                    color: AppColors.textOnDark.withValues(alpha: 0.75),
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ],
                            ),
                          ),

                          SizedBox(height: compact ? 16 : size.height * 0.04),

                          // 로그인 카드
                          Container(
                            margin: const EdgeInsets.symmetric(horizontal: 20),
                            padding: compact
                                ? const EdgeInsets.fromLTRB(20, 20, 20, 16)
                                : const EdgeInsets.fromLTRB(24, 32, 24, 32),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(24),
                              boxShadow: const [
                                BoxShadow(
                                  color: AppColors.shadow18,
                                  blurRadius: 32,
                                  offset: Offset(0, 10),
                                ),
                              ],
                            ),
                            child: _buildForm(ctx, isLoading, compact: compact),
                          ),
                        ],
                      )),
                      ),
                    ),
                  ),
                  // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 시작 화면에서 열렸을 때만 뒤로 버튼(48×48).
                  if (widget.openedFromStart)
                    Positioned(
                      top: sysPadding.top + 4,
                      left: 4,
                      child: IconButton(
                        tooltip: '뒤로',
                        onPressed: () => Navigator.of(ctx).maybePop(),
                        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                        icon: const Icon(Icons.arrow_back, color: AppColors.textOnDark),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildForm(BuildContext context, bool isLoading, {bool compact = false}) {
    // [LOGIN-ONE-SCREEN.34] 압축 배치에서는 간격만 줄인다.
    double gap(double normal, double tight) => compact ? tight : normal;
    final theme = Theme.of(context);

    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '로그인',
            style: ResponsiveHelper.titleStyle(context).copyWith(
              fontWeight: FontWeight.w700,
              color: AppColors.grey900,
              height: 1,
            ),
          ),

          SizedBox(height: gap(28, 14)),

          _buildTextField(
            context: context,
            theme: theme,
            controller: _usernameController,
            focusNode: _usernameFocus,
            label: '아이디',
            hint: '아이디를 입력하세요',
            icon: Icons.account_circle_outlined,
            textInputAction: TextInputAction.next,
            onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
            validator: (value) {
              if (value == null || value.isEmpty) return '아이디를 입력해주세요';
              return null;
            },
          ),

          SizedBox(height: gap(16, 10)),

          _buildTextField(
            context: context,
            theme: theme,
            controller: _passwordController,
            focusNode: _passwordFocus,
            label: '비밀번호',
            hint: '비밀번호를 입력하세요',
            icon: Icons.lock_outline,
            obscureText: _obscurePassword,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _handleLogin(),
            suffixIcon: IconButton(
              icon: Icon(
                _obscurePassword ? Icons.visibility_off : Icons.visibility,
                color: AppColors.grey600, // [DU318] grey400 1.88 → grey600 4.61 — 누를 수 있는 아이콘
                size: 20,
              ),
              onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
            ),
            validator: (value) {
              if (value == null || value.isEmpty) return '비밀번호를 입력해주세요';
              if (value.length < 8) return '비밀번호는 8자 이상이어야 합니다';
              return null;
            },
          ),

          // [DU326 ④] 아래 줄 receiver 가 48 이 되며 생긴 안쪽 여백만큼 줄인다(보이는 간격 유지)
          SizedBox(height: gap(6, 2)),

          // 아이디 저장 체크박스 + 아이디/비밀번호 찾기
          // [UI-INTEGRATION.33] 한 Row + Spacer 라 392·2.0 에서 132px 넘쳤다(기기). 두 묶음을
          //   양 끝에 두되, 안 들어가면 찾기 묶음이 다음 줄로 간다(글자는 줄이지 않는다).
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 4,
            children: [
             // [DU326 ①] 체크(20) + 글자(19)가 따로 작았다 — 한 receiver(최소 48×48)로 묶는다. 같은 행동이라 겹침이 아니다.
             MergeSemantics(
              child: InkWell(
               onTap: () => setState(() => _saveId = !_saveId),
               borderRadius: BorderRadius.circular(8),
               child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: 20,
                height: 20,
                child: Checkbox(
                  value: _saveId,
                  onChanged: (v) => setState(() => _saveId = v ?? false),
                  activeColor: theme.primaryColor,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '아이디 저장',
                style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
              ),
              const SizedBox(width: 4),
                ]),
               ),
              ),
             ),
             // [DU326 ③] Row → Wrap — 320x640 2.0 에서 두 버튼이 57px 넘쳤다. 좁으면 줄을 바꾼다.
             // [DU326 b] 줄을 바꾸면 세로 구분선이 첫 줄 끝에 홀로 남았다(320x640 2.0) — 구분선 대신 간격 8 로 나눈다.
             Wrap(alignment: WrapAlignment.end, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              TextButton(
                onPressed: _showFindUsernameDialog,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.grey600,
                  // [DU326 ②] receiver 최소 48×48(글자 · 모양 그대로)
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text('아이디 찾기', style: ResponsiveHelper.smallStyle(context)),
              ),
              TextButton(
                onPressed: _showFindPasswordDialog,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.grey600,
                  minimumSize: const Size(48, 48), // [DU326 ②]
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text('비밀번호 찾기', style: ResponsiveHelper.smallStyle(context)),
              ),
             ]),
            ],
          ),

          SizedBox(height: gap(16, 8)), // [DU326 ④] 이전 gap(24, 14)

          // 로그인 버튼
          ElevatedButton(
            onPressed: isLoading ? null : _handleLogin,
            style: ElevatedButton.styleFrom(
              backgroundColor: theme.primaryColor,
              foregroundColor: AppColors.textOnDark,
              padding: EdgeInsets.symmetric(vertical: gap(16, 12)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              elevation: 0,
            ),
            child: Text(
              '로그인',
              style: ResponsiveHelper.subtitleStyle(context, color: AppColors.textOnDark)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),

          SizedBox(height: gap(20, 12)),

          const Divider(color: AppColors.grey200, height: 1),

          SizedBox(height: gap(4, 0)), // [DU326 ④] 이전 gap(14, 8) — 회원가입 receiver 48 의 안쪽 여백만큼

          // 회원가입 링크 — 카드 안
          // [UI-INTEGRATION.33] 392·2.0 에서 4.2px 넘쳤다 — 안 들어가면 '회원가입' 이 다음 줄 가운데로.
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '계정이 없으신가요?',
                style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
              ),
              TextButton(
                // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · B277-03] 옛 아이디 가입(RegisterScreen) 입구를 닫았다 —
                //   새 가입은 카카오 시작 화면 하나다. 시작 화면에서 왔으면 그리로 돌아가고, 아니면 연다.
                onPressed: () {
                  if (widget.openedFromStart && Navigator.of(context).canPop()) {
                    Navigator.of(context).pop();
                    return;
                  }
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AuthStartScreen()),
                  );
                },
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48), // [DU326 ②] receiver 최소 48×48
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  '회원가입',
                  style: ResponsiveHelper.smallStyle(context).copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.primaryColor,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// ✨ 텍스트 필드 빌더 (포커스 이동 지원)
  Widget _buildTextField({
    required BuildContext context,
    required ThemeData theme,
    required TextEditingController controller,
    required FocusNode focusNode,
    required String label,
    required String hint,
    required IconData icon,
    bool obscureText = false,
    TextInputAction? textInputAction,
    Function(String)? onFieldSubmitted,
    Widget? suffixIcon,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: controller,
      focusNode: focusNode,
      obscureText: obscureText,
      textInputAction: textInputAction,
      onFieldSubmitted: onFieldSubmitted,
      style: ResponsiveHelper.bodyStyle(context),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        hintStyle: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary), // [DU318] grey400 1.75 → textTertiary
        prefixIcon: Icon(
          icon,
          color: theme.primaryColor,
          size: ResponsiveHelper.iconSize(context, 22),
        ),
        suffixIcon: suffixIcon,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppColors.grey300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppColors.grey300),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: theme.primaryColor,
            width: 2,
          ),
        ),
        filled: true,
        fillColor: AppColors.grey50,
        contentPadding: EdgeInsets.symmetric(
          horizontal: ResponsiveHelper.spacing(context, 14),
          vertical: ResponsiveHelper.spacing(context, 14),
        ),
        isDense: true,
      ),
      validator: validator,
    );
  }

  Widget _buildSheetTextField({
    required BuildContext context,
    required TextEditingController controller,
    required FocusNode focusNode,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType? keyboardType,
    int? maxLength,
    bool enabled = true,
    bool obscureText = false,
    Widget? suffixWidget,
    Function(String)? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      keyboardType: keyboardType,
      maxLength: maxLength,
      enabled: enabled,
      obscureText: obscureText,
      onSubmitted: onSubmitted,
      style: ResponsiveHelper.bodyStyle(context),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        hintStyle: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary), // [DU318] grey400 1.75 → textTertiary
        prefixIcon: Icon(icon, color: Theme.of(context).primaryColor, size: 20),
        suffixIcon: suffixWidget != null
            ? Padding(
                padding: const EdgeInsets.only(right: 12),
                child: suffixWidget,
              )
            : null,
        suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
        counterText: '',
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppColors.grey300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppColors.grey300),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: AppColors.grey200),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Theme.of(context).primaryColor, width: 2),
        ),
        filled: true,
        fillColor: enabled ? AppColors.grey50 : AppColors.grey100,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        isDense: true,
      ),
    );
  }
}

// ── [NEW-04] 비밀번호 재설정 바텀시트 ──────────────────────────────────────────
//
// 분리 이유:
//   비밀번호 재설정 흐름은 signInWithCustomToken → updatePassword → signOut 순으로
//   임시 Firebase Auth 세션을 사용한다.
//   이 사이에 authStateChanges 이벤트가 발생하면 AuthWrapper가 LoginScreen을 dispose할 수 있고,
//   LoginScreen.State가 소유한 controller를 바텀시트가 계속 참조하면 disposed controller 오류가 발생한다.
//
// 해결:
//   controller/focusNode를 이 위젯의 State가 직접 소유하고 initState/dispose에서 관리한다.
//   LoginScreen이 먼저 dispose되어도 이 시트의 controller는 영향을 받지 않는다.
//   바텀시트가 닫힐 때 State.dispose()가 호출되어 controller도 함께 정리된다.

class _PasswordResetSheet extends StatefulWidget {
  const _PasswordResetSheet();

  @override
  State<_PasswordResetSheet> createState() => _PasswordResetSheetState();
}

class _PasswordResetSheetState extends State<_PasswordResetSheet> {
  // [NEW-04] controller/focus 자체 소유 — LoginScreen lifecycle과 완전 독립
  final _usernameController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _usernameFocus = FocusNode();
  final _newPasswordFocus = FocusNode();
  final _confirmPasswordFocus = FocusNode();

  // Firebase 인스턴스 — 시트 자체에서 직접 참조 (LoginScreen 의존 제거)
  final _auth = FirebaseAuth.instance;
  final _authService = AuthService();

  // 0: 아이디 + 인증, 1: 새 비밀번호 입력, 2: 완료
  int _step = 0;
  bool _isChanging = false;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  String? _customToken;

  // [AUTH-FIX §2] 외국인 OTP 플로우
  bool _isForeign = false;
  bool _otpSent = false;
  bool _isSendingOtp = false;
  bool _isVerifyingOtp = false;
  String? _maskedPhone;
  final _otpCodeController = TextEditingController();
  final _otpCodeFocus = FocusNode();

  @override
  void dispose() {
    _usernameController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    _usernameFocus.dispose();
    _newPasswordFocus.dispose();
    _confirmPasswordFocus.dispose();
    // [AUTH-FIX §2] 외국인 OTP 플로우 리소스 정리
    _otpCodeController.dispose();
    _otpCodeFocus.dispose();
    super.dispose();
  }

  // ── 외국인 OTP 인증 ────────────────────────────────────────────────────────

  // [AUTH-FIX §2] 1단계: username → recovery phone으로 OTP 발송
  Future<void> _doOtpSend() async {
    if (_usernameController.text.trim().isEmpty) {
      ToastHelper.showWarning('아이디를 입력해주세요');
      _usernameFocus.requestFocus();
      return;
    }
    setState(() => _isSendingOtp = true);
    try {
      final maskedPhone = await _authService.sendOtpForPasswordReset(
        _usernameController.text.trim(),
      );
      if (!mounted) return;
      if (maskedPhone == null || maskedPhone.isEmpty) {
        ToastHelper.showError('입력한 정보를 확인할 수 없어요.');
        setState(() => _isSendingOtp = false);
        return;
      }
      setState(() {
        _isSendingOtp = false;
        _otpSent = true;
        _maskedPhone = maskedPhone;
      });
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted) _otpCodeFocus.requestFocus();
      });
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      setState(() => _isSendingOtp = false);
      ToastHelper.showError(adminActionErrorMessage(e, fallback: '입력한 정보를 확인할 수 없어요.'));
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSendingOtp = false);
      ToastHelper.showError('오류가 발생했습니다. 다시 시도해주세요');
    }
  }

  // [AUTH-FIX §2] 2단계: OTP 검증 → Custom Token 발급 → step 1로 전환
  Future<void> _doOtpVerify() async {
    final code = _otpCodeController.text.trim();
    if (code.length < 6) {
      ToastHelper.showWarning('인증번호 6자리를 입력해주세요');
      _otpCodeFocus.requestFocus();
      return;
    }
    setState(() => _isVerifyingOtp = true);
    try {
      final customToken = await _authService.resetPasswordWithOtp(
        username: _usernameController.text.trim(),
        code: code,
      );
      if (!mounted) return;
      if (customToken == null || customToken.isEmpty) {
        ToastHelper.showError('인증번호가 올바르지 않습니다');
        setState(() => _isVerifyingOtp = false);
        return;
      }
      _customToken = customToken;
      setState(() { _isVerifyingOtp = false; _step = 1; });
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted) _newPasswordFocus.requestFocus();
      });
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      setState(() => _isVerifyingOtp = false);
      ToastHelper.showError(adminActionErrorMessage(e, fallback: '인증번호가 올바르지 않습니다'));
    } catch (e) {
      if (!mounted) return;
      setState(() => _isVerifyingOtp = false);
      ToastHelper.showError('오류가 발생했습니다. 다시 시도해주세요');
    }
  }

  // ── PASS 인증 ──────────────────────────────────────────────────────────────
  // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정280 C280-01] 휴대폰 본인인증(resetPassword)으로 비밀번호를 찾는 길은
  //   서버에서 닫혔다(resetPasswordWithPass · verifyPassAuth resetPassword = LEGACY_PASS_FLOW_CLOSED).
  //   KG 창을 연 뒤 거절받는 막힌 길을 보이지 않는다 — 내국인 칸은 안내만, 외국인 OTP(옛 QA 유지)는 그대로.

  // ── 비밀번호 변경 ──────────────────────────────────────────────────────────

  Future<void> _resetPassword() async {
    final pw = _newPasswordController.text;
    final pwRegex = RegExp(r'^(?=.*[a-zA-Z])(?=.*\d)(?=.*[!@#$%^&*(),.?":{}|<>]).{8,}$');
    if (!pwRegex.hasMatch(pw)) {
      ToastHelper.showWarning('비밀번호는 8자 이상이며\n영문·숫자·특수문자를 포함해야 합니다');
      _newPasswordFocus.requestFocus();
      return;
    }
    if (pw != _confirmPasswordController.text) {
      ToastHelper.showWarning('비밀번호가 일치하지 않습니다');
      _confirmPasswordFocus.requestFocus();
      return;
    }
    if (_customToken == null) {
      ToastHelper.showError('인증 세션이 만료되었습니다. 다시 본인인증을 진행해주세요');
      setState(() => _step = 0);
      return;
    }
    setState(() => _isChanging = true);
    // [NEW-QA-05 FIX] Provider 참조를 첫 번째 await 이전에 캡처.
    // unmount 이후에도 Auth state cleanup이 반드시 실행되어야 하므로
    // context.read()를 await 이후에 호출하면 안 됨.
    // 원칙: "인증 state cleanup은 mounted와 무관하게 실행. UI 조작만 mounted 확인."
    final userProvider = context.read<UserProvider>();
    try {
      // [NEW-04] 임시 Custom Token 세션으로 재로그인 → 비밀번호 변경 → 즉시 로그아웃.
      // signInWithCustomToken 이후 authStateChanges 이벤트가 발생해 AuthWrapper가
      // LoginScreen을 dispose할 수 있지만, 이 시트의 controller는 이 State가 소유하므로
      // disposed controller 오류가 발생하지 않는다.
      final cred = await _auth.signInWithCustomToken(_customToken!);
      await cred.user!.updatePassword(pw);
      // [AUTH-FIX BUG-AUTH-09] 비밀번호 변경 후 기존 모든 세션 서버 측 revoke (best-effort)
      try {
        await AlfitApi.instance.auth.revokeUserSession({});
      } catch (e) {
        debugPrint('⚠️ [PasswordReset] revokeUserSession 실패: $e');
      }
      // mounted 무관하게 cleanup — Sheet가 닫혀도 ghost session 방지 보장
      userProvider.invalidatePendingUserLoads();
      // [N3 · AUD-11] 임시 세션 동안 FCM 초기화가 이 계정에 기기 토큰을 등록했을 수 있다 — Auth 를 끊기 **전에**
      //   서버 해제(주인이 이 계정일 때만) + 기기 토큰 폐기로 정리한다(로그아웃과 같은 경로 · 4초 상한 · best-effort).
      try { await FCMService().clearToken(networkTimeout: const Duration(seconds: 4), revokeDevice: true); } catch (_) {}
      await _auth.signOut(); // 임시 세션 즉시 종료 → 새 비밀번호로 재로그인 유도
      if (!mounted) return;
      setState(() { _isChanging = false; _step = 2; });
    } catch (e) {
      // cleanup 먼저 (mounted 무관) → UI 업데이트는 mounted 확인 후
      userProvider.invalidatePendingUserLoads();
      try { await FCMService().clearToken(networkTimeout: const Duration(seconds: 4), revokeDevice: true); } catch (_) {} // [N3] 위와 같다
      await _auth.signOut(); // 임시 세션 정리 — 미정리 시 의도치 않은 로그인 전환
      if (mounted) {
        setState(() => _isChanging = false);
        ToastHelper.showError('비밀번호 변경에 실패했습니다. 다시 시도해주세요');
      }
    }
  }

  // ── 빌드 ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 40 + MediaQuery.of(context).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 12, bottom: 24),
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.grey300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // ── 완료 화면 ──
              if (_step == 2) ...[
                const SizedBox(height: 8),
                Icon(Icons.check_circle_rounded, size: 60, color: Theme.of(context).primaryColor),
                const SizedBox(height: 16),
                Text('비밀번호가 변경되었어요',
                    textAlign: TextAlign.center,
                    style: ResponsiveHelper.subtitleStyle(context).copyWith(fontWeight: FontWeight.w700, color: AppColors.grey900)),
                const SizedBox(height: 8),
                Text('새 비밀번호로 로그인해주세요',
                    textAlign: TextAlign.center,
                    style: ResponsiveHelper.bodyStyle(context).copyWith(color: AppColors.textSecondary)),
                const SizedBox(height: 28),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).primaryColor,
                    foregroundColor: AppColors.textOnDark,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    elevation: 0,
                    // [BTN-FG-01] 자식 Text 에 주면 subtitleStyle 의 기본색
                    //   (AppColors.textPrimary)이 foregroundColor 를 이긴다.
                    textStyle: ResponsiveHelper.subtitleStyle(context).copyWith(fontWeight: FontWeight.w600),
                  ),
                  child: const Text('로그인하러 가기'),
                ),
                const SizedBox(height: 8),

              // ── 새 비밀번호 입력 ──
              ] else if (_step == 1) ...[
                Text('비밀번호 재설정',
                    style: ResponsiveHelper.titleStyle(context).copyWith(fontWeight: FontWeight.w700, color: AppColors.grey900)),
                const SizedBox(height: 6),
                Text('새로 사용할 비밀번호를 입력해주세요',
                    style: ResponsiveHelper.bodyStyle(context).copyWith(color: AppColors.textSecondary)),
                const SizedBox(height: 24),
                _buildTextField(
                  controller: _newPasswordController,
                  focusNode: _newPasswordFocus,
                  label: '새 비밀번호',
                  hint: '8자 이상, 영문·숫자·특수문자 포함',
                  icon: Icons.lock_outline,
                  obscureText: _obscureNew,
                  suffixWidget: Semantics(
                    button: true,
                    label: _obscureNew ? '비밀번호 표시' : '비밀번호 숨김',
                    child: GestureDetector(
                      onTap: () => setState(() => _obscureNew = !_obscureNew),
                      child: Icon(_obscureNew ? Icons.visibility_off : Icons.visibility,
                          color: AppColors.grey600, size: 20), // [DU318] grey400 → grey600
                    ),
                  ),
                  onSubmitted: (_) => _confirmPasswordFocus.requestFocus(),
                ),
                const SizedBox(height: 12),
                _buildTextField(
                  controller: _confirmPasswordController,
                  focusNode: _confirmPasswordFocus,
                  label: '비밀번호 확인',
                  hint: '비밀번호를 다시 입력해주세요',
                  icon: Icons.lock_outline,
                  obscureText: _obscureConfirm,
                  suffixWidget: Semantics(
                    button: true,
                    label: _obscureConfirm ? '비밀번호 표시' : '비밀번호 숨김',
                    child: GestureDetector(
                      onTap: () => setState(() => _obscureConfirm = !_obscureConfirm),
                      child: Icon(_obscureConfirm ? Icons.visibility_off : Icons.visibility,
                          color: AppColors.grey600, size: 20), // [DU318] grey400 → grey600
                    ),
                  ),
                  onSubmitted: (_) => _resetPassword(),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: _isChanging ? null : _resetPassword,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).primaryColor,
                    foregroundColor: AppColors.textOnDark,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    elevation: 0,
                  ),
                  child: _isChanging
                      ? const SizedBox(width: 20, height: 20,
                          child: CircularProgressIndicator(color: AppColors.textOnDark, strokeWidth: 2))
                      : Text('비밀번호 변경', style: ResponsiveHelper.subtitleStyle(context, color: AppColors.textOnDark).copyWith(fontWeight: FontWeight.w600)),
                ),

              // ── 아이디 입력 + 인증 (내국인: PASS / 외국인: OTP) ──
              ] else ...[
                Text('비밀번호 찾기',
                    style: ResponsiveHelper.titleStyle(context).copyWith(fontWeight: FontWeight.w700, color: AppColors.grey900)),
                const SizedBox(height: 6),
                Text(
                  _isForeign
                      ? '아이디 입력 후 등록된 연락처로 인증번호를 받습니다'
                      : '아이디 입력 후 본인인증을 진행해주세요.',
                  style: ResponsiveHelper.bodyStyle(context).copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 16),
                // [AUTH-FIX §2] 내국인/외국인 토글
                Row(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() {
                          _isForeign = false;
                          _otpSent = false;
                          _otpCodeController.clear();
                          _maskedPhone = null;
                        }),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            color: !_isForeign
                                ? Theme.of(context).primaryColor
                                : AppColors.grey100,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '내국인',
                            textAlign: TextAlign.center,
                            style: ResponsiveHelper.bodyStyle(context).copyWith(
                              fontWeight: FontWeight.w600,
                              color: !_isForeign ? AppColors.textOnDark : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() {
                          _isForeign = true;
                          _otpSent = false;
                          _otpCodeController.clear();
                          _maskedPhone = null;
                        }),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            color: _isForeign
                                ? Theme.of(context).primaryColor
                                : AppColors.grey100,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '외국인',
                            textAlign: TextAlign.center,
                            style: ResponsiveHelper.bodyStyle(context).copyWith(
                              fontWeight: FontWeight.w600,
                              color: _isForeign ? AppColors.textOnDark : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _buildTextField(
                  controller: _usernameController,
                  focusNode: _usernameFocus,
                  label: '아이디',
                  hint: 'your_username',
                  icon: Icons.account_circle_outlined,
                  onSubmitted: (_) { if (_isForeign) _doOtpSend(); },
                ),
                const SizedBox(height: 16),
                if (!_isForeign) ...[
                  // 내국인: PASS 본인인증
                  // [판정280 C280-01] 닫힌 휴대폰 본인인증 비밀번호 찾기 대신 안내만 둔다.
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.grey100,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      TextLayout.keepWords(kLegacyPassResetClosedMessage),
                      semanticsLabel: kLegacyPassResetClosedMessage,
                      style: ResponsiveHelper.smallStyle(context, color: AppColors.textPrimary),
                    ),
                  )
                ] else if (!_otpSent) ...[
                  // 외국인 1단계: OTP 발송 요청
                  ElevatedButton(
                    onPressed: _isSendingOtp ? null : _doOtpSend,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).primaryColor,
                      foregroundColor: AppColors.textOnDark,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      elevation: 0,
                    ),
                    child: _isSendingOtp
                        ? const SizedBox(width: 20, height: 20,
                            child: CircularProgressIndicator(color: AppColors.textOnDark, strokeWidth: 2))
                        : Text('인증번호 받기', style: ResponsiveHelper.subtitleStyle(context, color: AppColors.textOnDark).copyWith(fontWeight: FontWeight.w600)),
                  ),
                ] else ...[
                  // 외국인 2단계: OTP 입력 + 검증
                  Text(
                    '$_maskedPhone 으로 인증번호를 발송했습니다',
                    textAlign: TextAlign.center,
                    style: ResponsiveHelper.smallStyle(context).copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  _buildTextField(
                    controller: _otpCodeController,
                    focusNode: _otpCodeFocus,
                    label: '인증번호',
                    hint: '6자리 숫자 입력',
                    icon: Icons.sms_outlined,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    onSubmitted: (_) => _doOtpVerify(),
                  ),
                  const SizedBox(height: 12),
                  ElevatedButton(
                    onPressed: _isVerifyingOtp ? null : _doOtpVerify,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).primaryColor,
                      foregroundColor: AppColors.textOnDark,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      elevation: 0,
                    ),
                    child: _isVerifyingOtp
                        ? const SizedBox(width: 20, height: 20,
                            child: CircularProgressIndicator(color: AppColors.textOnDark, strokeWidth: 2))
                        : Text('인증 확인', style: ResponsiveHelper.subtitleStyle(context, color: AppColors.textOnDark).copyWith(fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 10),
                  Center(
                    child: TextButton(
                      onPressed: _isSendingOtp ? null : () => setState(() {
                        _otpSent = false;
                        _otpCodeController.clear();
                        _maskedPhone = null;
                      }),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        '인증번호 다시 받기',
                        style: ResponsiveHelper.bodyStyle(context).copyWith(
                          color: Theme.of(context).primaryColor,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ── 텍스트 필드 헬퍼 (시트 자체 소유 — LoginScreen helper 의존 제거) ────────

  Widget _buildTextField({
    required TextEditingController controller,
    required FocusNode focusNode,
    required String label,
    required String hint,
    required IconData icon,
    bool obscureText = false,
    Widget? suffixWidget,
    TextInputType? keyboardType,
    int? maxLength,
    Function(String)? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      obscureText: obscureText,
      keyboardType: keyboardType,
      maxLength: maxLength,
      onSubmitted: onSubmitted,
      style: ResponsiveHelper.bodyStyle(context),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        hintStyle: ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary), // [DU318] grey400 1.75 → textTertiary
        prefixIcon: Icon(icon, color: Theme.of(context).primaryColor, size: 20),
        suffixIcon: suffixWidget != null
            ? Padding(padding: const EdgeInsets.only(right: 12), child: suffixWidget)
            : null,
        suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: AppColors.grey300)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: AppColors.grey300)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: Theme.of(context).primaryColor, width: 2)),
        filled: true,
        fillColor: AppColors.grey50,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        isDense: true,
        counterText: maxLength != null ? '' : null, // 글자수 카운터 숨김
      ),
    );
  }
}