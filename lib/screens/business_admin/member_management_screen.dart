import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/core/business_member_model.dart';
import '../../models/core/member_invitation_model.dart';
import '../../business_scope/business_scope.dart';
import '../../permissions/admin_permissions.dart';
import '../../providers/user_provider.dart';
import '../../services/firestore_service.dart';
import '../../services/member_service.dart';
import '../../theme/app_colors.dart';
import '../../time/time.dart';
import '../../presentation/relative_time_text.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/format_helper.dart';
import '../../utils/navigation_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../../utils/toast_helper.dart';
import '../../widgets/common/app_empty_state.dart';
import '../../widgets/common/app_menu_sheet.dart';
import '../../widgets/common/app_page_scaffold.dart';
import '../../widgets/common/common_widgets.dart';
import '../../widgets/common/first_line_icon.dart';
import '../../widgets/common/keep_words_text.dart';
import '../../widgets/common/loading_widget.dart';
import '../../widgets/common/notification_badge.dart';
import '../common/notification_screen.dart';
import 'member_management_reads.dart';
import '../../utils/server_reject_codes.dart' show requestActionErrorMessage, actionErrorMessage;

part 'member_management_cards.dart';

// 사업장별 멤버/초대 데이터 묶음
class _BizSection {
  final String id;
  final String name;
  final List<BusinessMemberModel> members;
  final List<MemberInvitationModel> pendingInvitations;

  _BizSection({
    required this.id,
    required this.name,
    required this.members,
    required this.pendingInvitations,
  });
}

class MemberManagementScreen extends StatefulWidget {
  const MemberManagementScreen({super.key, this.reads});

  /// [DU401] 읽기 경계(관측 seam). production 은 null — 아래 기존 서비스 호출 그대로.
  final MemberManagementReads? reads;

  @override
  State<MemberManagementScreen> createState() => _MemberManagementScreenState();
}

class _MemberManagementScreenState extends State<MemberManagementScreen> {
  final _service = MemberService();
  final _firestoreService = FirestoreService();
  List<_BizSection> _sections = [];
  // CF 오류 등으로 _sections = [] 상태여도 초대 버튼 표시용 — _load 성공 전반부에 저장
  List<String> _bizIds = [];
  Map<String, String> _bizNameMap = {};
  bool _loading = false;

  /// [impl_27b · L48 같은 꼴] 전체 읽기 중에 들어온 다시 읽기 요청(권한 변경·초대 뒤) — 버리지 않고 끝난 뒤 한 번 더.
  ///   예전에는 진행 중이면 return(전체)·건너뜀(사업장 하나) 해, 처리 **전에** 출발한 읽기가 앉았다.
  bool _reloadAgain = false;

  /// [impl_27b] 사업장별 다시 읽기 차례 — 같은 사업장의 두 다시 읽기 중 늦게 끝난 옛 것이 새 것을 덮지 않게.
  final Map<String, int> _sectionGen = {};
  bool _isProcessing = false;
  bool _isSubAdmin = false;
  // fetch 실패 여부 — false=초기/성공, true=오류
  // _sections == [] 와 조합해 "멤버 없음" vs "로드 실패" 구분 (UNKNOWN != ZERO)
  bool _hasError = false;
  // [H-2 E] 화면이 남는 새로고침 실패 — overlay 토스트 대신 화면 안 결과 띠 하나(목록 위 N2′ · 성공 EMPTY 부제 아래 N3).
  //   원문 · 오류 의미색/아이콘 · 4s · 재실패 교체 · 성공 로드/이탈 시 정리. 첫/재시도 실패의 오류 본문 정책은 그대로다.
  String? _refreshError;
  Timer? _refreshErrorTimer;

  void _showRefreshError(String message) {
    _refreshErrorTimer?.cancel();
    setState(() => _refreshError = message);
    _refreshErrorTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _refreshError = null);
    });
  }

  // [판정51] 옅은 의미 바탕 + 진한 글 · 아이콘(원문 label 1) — Standards §12.2 넓은 면은 진한 의미색으로 채우지 않는다. 본문 안에 놓여 다른 내용을 덮지 않는다.
  //   errorDark / errorBg 5.80:1. 반경 · 패딩 · 아이콘 · 간격 · 글 · 줄바꿈은 그대로(테두리 추가 0).
  Widget _refreshErrorBand(BuildContext context, String message) {
    const style = TextStyle(color: AppColors.errorDark, fontSize: 14, fontWeight: FontWeight.w500);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(color: AppColors.errorBg, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const FirstLineIcon(Icons.error_outline, size: 20, color: AppColors.errorDark, textStyle: style),
          const SizedBox(width: 12),
          Expanded(child: KeepWordsText(message, style: style)),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _refreshErrorTimer?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 사장 전용 화면 — 설정 메뉴 밖 직접 진입도 막는다.
      final up = context.read<UserProvider>();
      if (!AdminPermissions.fromUserProvider(up).isOwner) {
        Navigator.of(context).pop();
        return;
      }
      _load();
    });
  }

  Future<void> _load() async {
    if (_loading) {
      _reloadAgain = true;
      return;
    }
    setState(() => _loading = true);
    try {
      final up = context.read<UserProvider>();
      final user = up.currentUser;
      if (user == null) {
        setState(() { _sections = []; _loading = false; });
        return;
      }

      final isSubAdmin = user.isSubAdmin;
      final bizIds = AdminScopeSnapshot.fromUserProvider(up).scopeIds;

      if (bizIds.isEmpty) {
        setState(() { _sections = []; _isSubAdmin = isSubAdmin; _loading = false; });
        return;
      }

      // 사업장 이름 병렬 조회
      final businesses = await (widget.reads?.businessesByIds ?? _firestoreService.getBusinessesByIdsOrThrow)(bizIds); // [DU401] null = 실제 읽기 · [R6-C2 · J14] 실패는 아래 catch 의 오류 본문/결과 띠(이름 대신 id 노출 0)
      final bizNameMap = {for (final b in businesses) b.id: b.name};
      // 조기 저장 — 이후 CF 오류가 나도 _buildEmpty에서 초대 버튼 표시 가능
      if (mounted) setState(() { _bizIds = bizIds; _bizNameMap = bizNameMap; _isSubAdmin = isSubAdmin; });

      // 사업장별 멤버+초대 병렬 조회
      // SubAdmin은 초대 권한 없음 — getSentPendingInvitations 호출 스킵
      // M1: 각 사업장 내에서도 getMembers + getSentPendingInvitations 병렬 실행
      List<_BizSection> sectionResults = [];
      sectionResults = await Future.wait(
        bizIds.map((id) async {
          final pair = await Future.wait([
            (widget.reads?.members ?? _service.getMembers)(id), // [DU401] null = 기존 그대로
            isSubAdmin
                ? Future.value(<MemberInvitationModel>[])
                : (widget.reads?.sentPendingInvitations ?? _service.getSentPendingInvitations)(id), // [DU401] null = 기존 CF 읽기 그대로
          ]);
          return _BizSection(
            id: id,
            name: bizNameMap[id] ?? id,
            members: pair[0] as List<BusinessMemberModel>,
            pendingInvitations: pair[1] as List<MemberInvitationModel>,
          );
        }),
      );

      // M2: 이전 setState(() => _sections) + finally setState(() => _loading=false) 병합
      if (!mounted) return;
      if (_reloadAgain) {
        // [impl_27b] 이 결과는 다시 읽기 요청보다 먼저 출발했다 — 앉히지 않고 한 번 더 읽는다(로딩 유지).
        _reloadAgain = false;
        _loading = false;
        unawaited(_load());
        return;
      }
      _refreshErrorTimer?.cancel(); // [H-2 E] 성공 로드면 남은 결과 띠를 지운다
      setState(() { _sections = sectionResults; _loading = false; _hasError = false; _refreshError = null; });
    } catch (e) {
      if (mounted) {
        // 오류 본문이 같은 사실을 말하는 첫/재시도 로드 실패(_sections 비어 있음)에는 토스트를 겹쳐 띄우지 않는다.
        //   오류 본문 없이 성공 섹션 화면(비어 있지 않은 목록 · 성공 EMPTY)이 남는 새로고침 실패만 토스트로 알린다.
        //   [H-2 E] 화면이 남는 새로고침 실패는 overlay 토스트 대신 화면 안 결과 띠로 같은 문장을 보인다(FAB · 멤버 · 초대 가림 0).
        if (_sections.isNotEmpty) _showRefreshError('멤버 목록을 불러오지 못했어요'); // 해요체(오류 본문과 같은 문장)
        setState(() { _loading = false; _hasError = true; });
      }
    }
  }

  Future<void> _cancelInvitation(MemberInvitationModel invitation) async {
    if (_isProcessing) return;
    // 첫 await(확인 창) 전에 잠근다 — 창이 뜨기 전 연타로 취소가 두 번 나가지 않게. 닫으면 finally 가 푼다.
    setState(() => _isProcessing = true);
    try {
    // [판정52 §6 · 54 §5-4 · DU417] 초대 취소 확인 — 공용 삭제 결합 문구('초대을(를) 삭제') 대신 이 업무의 말(제목 · 최종 '초대 취소' · 닫기 '닫기').
    //   위험 확인창 형식 · 최종 위험색 · ok 이후 writer 는 그대로. 공용 showDeleteConfirm 은 바꾸지 않는다.
    final ok = await DialogHelper.showDangerConfirm(
      context,
      title: '초대 취소',
      message: '${invitation.targetName}님에게 보낸 초대를 취소하시겠습니까?\n\n취소하면 상대방이 더 이상 수락할 수 없습니다.',
      confirmText: '초대 취소',
      cancelText: '닫기',
    );
    if (ok != true || !mounted) return;
      await _service.cancelInvitation(invitation);
      if (!mounted) return;
      ToastHelper.showSuccess('초대를 취소했습니다');
      // 바뀐 것은 그 사업장의 초대 목록뿐이다 — 그 사업장만 다시 읽는다.
      unawaited(_reloadSection(invitation.businessId));
    } catch (e) {
      // [12-06 감사4 #5] 상대가 이미 수락·거절했거나 결과를 모르면 사유를 말하고 그 사업장을 다시 읽는다(처리할 수 없는 카드를 남기지 않는다).
      if (mounted) {
        ToastHelper.showError(requestActionErrorMessage(e, action: '초대 취소'));
        unawaited(_reloadSection(invitation.businessId));
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _invite(String businessId, String businessName) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _InviteDialog(
        businessId: businessId,
        businessName: businessName,
      ),
    );
    // 초대가 바꾼 것은 그 사업장의 대기 초대뿐이다 — 전 사업장(이름 + 멤버 + 초대)을 다시 읽지 않는다.
    if (result == true && mounted) unawaited(_reloadSection(businessId));
  }

  /// 한 사업장의 멤버 + 대기 초대만 다시 읽어 그 섹션을 바꾼다.
  ///   전체 로드가 진행 중이면 그것이 이 사업장도 읽으므로 건너뛴다. 섹션이 아직 없으면(첫 로드 전 · 오류 뒤) 전체를 읽는다.
  ///   실패하면 이전 섹션을 두고 화면 안 결과 띠로 알린다(전체 로드의 새로고침 실패와 같은 표현).
  Future<void> _reloadSection(String businessId) async {
    if (_loading) {
      _reloadAgain = true; // [impl_27b] 진행 중인 전체 읽기는 이 처리보다 먼저 출발했다 — 끝난 뒤 한 번 더
      return;
    }
    final idx = _sections.indexWhere((s) => s.id == businessId);
    if (idx < 0) {
      await _load();
      return;
    }
    final g = (_sectionGen[businessId] ?? 0) + 1;
    _sectionGen[businessId] = g;
    try {
      final pair = await Future.wait([
        (widget.reads?.members ?? _service.getMembers)(businessId),
        _isSubAdmin
            ? Future.value(<MemberInvitationModel>[])
            : (widget.reads?.sentPendingInvitations ?? _service.getSentPendingInvitations)(businessId),
      ]);
      if (!mounted || _loading || _sectionGen[businessId] != g) return;
      final i = _sections.indexWhere((s) => s.id == businessId);
      if (i < 0) return;
      final old = _sections[i];
      setState(() {
        _sections = [
          for (var k = 0; k < _sections.length; k++)
            k == i
                ? _BizSection(
                    id: old.id,
                    name: old.name,
                    members: pair[0] as List<BusinessMemberModel>,
                    pendingInvitations: pair[1] as List<MemberInvitationModel>,
                  )
                : _sections[k],
        ];
      });
    } catch (e) {
      debugPrint('⚠️ 사업장 멤버 다시 읽기 실패: $e');
      if (mounted) _showRefreshError('멤버 목록을 불러오지 못했어요');
    }
  }

  Future<void> _editPermissions(
      String businessId, BusinessMemberModel member) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final result = await DialogHelper.showSheet<MemberPermissions>(
        context,
        isScrollControlled: true,
        builder: (_) => _PermissionSheet(
          memberName: member.name,
          memberInitial: member.name.isNotEmpty ? member.name[0] : '?',
          current: member.permissions,
        ),
      );
      if (result == null || !mounted) return;
      await _service.updatePermissions(
        businessId: businessId,
        uid: member.uid,
        permissions: result,
      );
      if (!mounted) return;
      ToastHelper.showSuccess('권한이 업데이트되었습니다');
      _load();
    } catch (e) {
      if (mounted) {
        ToastHelper.showError(requestActionErrorMessage(e, action: '권한 변경')); // [12-06 감사4 #5]
        _load();
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _remove(String businessId, BusinessMemberModel member) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      // [판정54 §5-4 · DU417] 멤버 제거 확인 — 공용 삭제 결합 문구('멤버을(를) 삭제') 대신 실제 업무 '제거'(결과 토스트 '멤버가 제거되었습니다' 와 같은 동사).
      //   위험 확인창 형식 · 최종 위험색 · ok 이후 writer 는 그대로. 공용 showDeleteConfirm 은 바꾸지 않는다.
      final ok = await DialogHelper.showDangerConfirm(
        context,
        title: '멤버 제거',
        message: '${member.name}님을 멤버에서 제거하시겠습니까?',
        confirmText: '멤버 제거',
        cancelText: '닫기',
      );
      if (ok != true || !mounted) return;
      await _service.removeMember(
        businessId: businessId,
        uid: member.uid,
      );
      if (!mounted) return;
      ToastHelper.showSuccess('멤버가 제거되었습니다');
      _load();
    } catch (e) {
      if (mounted) {
        // [12-06 감사4 #5] 이미 스스로 탈퇴한 멤버(not-found) 등 — 사유를 말하고 다시 읽는다.
        ToastHelper.showError(requestActionErrorMessage(e, action: '멤버 제거'));
        _load();
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  bool get _isSingleBiz => _sections.length == 1;

  bool get _isEmpty => _sections.every(
      (s) => s.members.isEmpty && s.pendingInvitations.isEmpty);

  @override
  Widget build(BuildContext context) {
    final isEmpty = _isEmpty; // L2: build() 내 2회 중복 평가 방지
    return AppPageScaffold(
      title: '팀원 관리', // 실제 진입 이름(설정 '팀원 관리')에 맞춤 — 멤버 도메인명 · 서버 필드 · 다른 caller 무변경
      actions: [
        // GradientScaffold.onRefresh 대응 — empty 상태에서도 수동 새로고침 가능하도록 유지
        IconButton(
          icon: const Icon(Icons.refresh_rounded),
          color: AppColors.textSecondary,
          onPressed: _load,
          tooltip: '새로고침',
        ),
        IconButton(
          icon: const Icon(Icons.home_outlined),
          color: AppColors.textSecondary,
          onPressed: () => NavigationHelper.goHome(context),
          tooltip: '홈',
        ),
        NotificationBadge(
          child: IconButton(
            icon: const Icon(Icons.notifications_outlined),
            color: AppColors.textSecondary,
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NotificationScreen()),
            ),
            tooltip: '알림',
          ),
        ),
      ],
      // 떠 있는 FAB 를 두지 않는다 — 단일 사업장 목록은 사업장 머리 옆 '+ 멤버 초대' 글자 행동(_buildSingleBizHeader),
      //   정상 단일 빈 화면은 내용 안 공용 주 버튼(_buildEmpty). SubAdmin 무초대 · 다중 사업장 머리 '초대' 는 그대로다.
      // 본문 트리는 늘 Column[결과 띠?, Expanded(기존 본문)] — 띠가 들고 나도 목록이 다시 붙지 않는다(스크롤 유지).
      body: Column(
        children: [
          if (_refreshError != null && !_loading && _sections.isNotEmpty && !isEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(ResponsiveHelper.spacing(context, 16), ResponsiveHelper.spacing(context, 8), ResponsiveHelper.spacing(context, 16), 0),
              child: _refreshErrorBand(context, _refreshError!),
            ),
          Expanded(
            child: _loading
          ? const LoadingWidget()
          : _sections.isEmpty || isEmpty
              ? _buildEmpty(context)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: Builder(builder: (context) {
                    final items = [
                      for (final s in _sections) ..._buildSection(context, s),
                    ];
                    // AppPageScaffold는 body에 하단 SafeArea를 적용하지 않는다.
                    // GradientScaffold 내장 SafeArea 제거분을 보상하기 위해
                    // listPadding의 bottom에 기기 하단 인셋을 추가한다.
                    final lp = ResponsiveHelper.listPadding(context);
                    // [S024 초대] FAB 를 없애 FAB 전용 말단 여백(+72)도 없앤다 — 기본 목록 padding · 하단 inset 은 그대로.
                    // [H-2 E] 목록 identity/스크롤 보존 — 새로고침 중 LoadingWidget 로 목록이 다시 붙어도 PageStorage 가 이전 offset 을 되살린다
                    //   (새 내용 길이에 clamp · 위쪽 기준). 결과 띠가 들고 날 때는 같은 목록이라 offset(pixels) 그대로 · 띠 높이만큼 아래로 밀렸다 돌아온다.
                    return ListView.builder(
                      key: const PageStorageKey<String>('member_management_list'),
                      padding: lp.copyWith(
                        bottom: lp.bottom + MediaQuery.paddingOf(context).bottom,
                      ),
                      itemCount: items.length,
                      itemBuilder: (_, i) => items[i],
                    );
                  }),
                ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildSection(BuildContext context, _BizSection section) {
    final hasPending = section.pendingInvitations.isNotEmpty;
    final hasMembers = section.members.isNotEmpty;

    if (!hasPending && !hasMembers) {
      return [
        if (!_isSingleBiz)
          _buildBizHeader(context, section)
        else
          _buildSingleBizHeader(context, section),
        Padding(
          padding: EdgeInsets.only(
            bottom: ResponsiveHelper.spacing(context, 16),
          ),
          child: Center(
            child: Text(
              '등록된 멤버가 없습니다',
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.grey400),
            ),
          ),
        ),
      ];
    }

    return [
      if (!_isSingleBiz)
        _buildBizHeader(context, section)
      else
        _buildSingleBizHeader(context, section),
      if (hasPending) ...[
        _buildSectionHeader(
          context,
          '초대 대기 중 (${section.pendingInvitations.length}건)',
        ),
        ...section.pendingInvitations.map((inv) => _PendingInvitationCard(
              invitation: inv,
              onCancel: () => _cancelInvitation(inv),
            )),
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
      ],
      if (hasMembers) ...[
        if (hasPending)
          _buildSectionHeader(
            context,
            '등록된 멤버 (${section.members.length}명)',
          ),
        ...section.members.map((m) => _MemberCard(
              member: m,
              businessName: _isSingleBiz ? null : section.name,
              canEdit: !_isSubAdmin,
              onEdit: () => _editPermissions(section.id, m),
              onRemove: () => _remove(section.id, m),
            )),
      ],
      if (!_isSingleBiz)
        SizedBox(height: ResponsiveHelper.spacing(context, 8)),
    ];
  }

  // 단일 사업장 시 간결한 사업장 이름 표시 (섹션 헤더 없이 맥락 제공)
  // 같은 맥락 머리 옆 '+ 멤버 초대' 글자 행동(시안 '+ 근무 요청 등록' 형식 · 다중 사업장 머리 '초대' 와 같은 TextButton 계열).
  //   한 줄에 모자라면(큰 글자 · 좁은 폭) 같은 묶음의 다음 줄로 내려간다 — 이름 · 행동 글자를 줄이거나 자르지 않는다(이름 말줄임은 기존 그대로).
  Widget _buildSingleBizHeader(BuildContext context, _BizSection section) {
    final theme = Theme.of(context);
    final padding = EdgeInsets.only(
      top: ResponsiveHelper.spacing(context, 4),
      bottom: ResponsiveHelper.spacing(context, 10),
    );
    Widget nameRow(MainAxisSize size) => Row(
          mainAxisSize: size,
          children: [
            Icon(
              Icons.storefront_outlined,
              size: ResponsiveHelper.iconSize(context, 13),
              color: AppColors.grey500,
            ),
            SizedBox(width: ResponsiveHelper.spacing(context, 5)),
            Flexible(
              child: Text(
                section.name,
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.textSecondary), // grey600 4.30 → 5.52(화면 바탕)
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        );
    if (_isSubAdmin) {
      return Padding(padding: padding, child: nameRow(MainAxisSize.max)); // SubAdmin 무초대 — 기존 머리 그대로
    }
    return Padding(
      padding: padding,
      child: LayoutBuilder(
        builder: (context, c) => Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: ResponsiveHelper.spacing(context, 4),
          children: [
            ConstrainedBox(constraints: BoxConstraints(maxWidth: c.maxWidth), child: nameRow(MainAxisSize.min)),
            TextButton.icon(
              onPressed: () => _invite(section.id, section.name),
              icon: Icon(Icons.add, size: ResponsiveHelper.iconSize(context, 16)),
              label: Text('멤버 초대',
                  style: ResponsiveHelper.smallStyle(context,
                      color: theme.primaryColor,
                      fontWeight: FontWeight.w600)),
              style: TextButton.styleFrom(
                foregroundColor: theme.primaryColor,
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 10),
                  vertical: ResponsiveHelper.spacing(context, 4),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 다중 사업장 그룹 헤더 (+초대 버튼 포함)
  Widget _buildBizHeader(BuildContext context, _BizSection section) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(
        top: ResponsiveHelper.spacing(context, 16),
        bottom: ResponsiveHelper.spacing(context, 8),
      ),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 16,
            decoration: BoxDecoration(
              color: theme.primaryColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              section.name,
              style: ResponsiveHelper.bodyStyle(context).copyWith(
                fontWeight: FontWeight.w800,
                color: theme.primaryColor,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!_isSubAdmin)
            TextButton.icon(
              onPressed: () => _invite(section.id, section.name),
              icon: Icon(Icons.person_add_outlined,
                  size: ResponsiveHelper.iconSize(context, 15)),
              label: Text('초대',
                  style: ResponsiveHelper.smallStyle(context,
                      color: theme.primaryColor,
                      fontWeight: FontWeight.w600)),
              style: TextButton.styleFrom(
                foregroundColor: theme.primaryColor,
                padding: EdgeInsets.symmetric(
                  horizontal: ResponsiveHelper.spacing(context, 10),
                  vertical: ResponsiveHelper.spacing(context, 4),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // [판정51] 섹션 제목은 중립 진한 글(시안 '오늘의 근무' · '처리할 일' 과 같은 위계) — 의미색 글 · 색 막대 제거. 문구 · 수 · 굵기 · 크기 · 간격 그대로.
  Widget _buildSectionHeader(BuildContext context, String title) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: ResponsiveHelper.spacing(context, 8),
        top: ResponsiveHelper.spacing(context, 4),
      ),
      child: Text(
        title,
        style: ResponsiveHelper.smallStyle(context).copyWith(
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final theme = Theme.of(context);
    // _sections 우선, CF 오류 등으로 비었으면 _bizIds/_bizNameMap으로 폴백
    final bizList = _sections.isNotEmpty
        ? _sections.map((s) => (id: s.id, name: s.name)).toList()
        : _bizIds
            .where((id) => id.isNotEmpty)
            .map((id) => (id: id, name: _bizNameMap[id] ?? id))
            .toList();

    // 오류 시 "멤버 없음"이 아닌 "로드 실패" 표시 (UNKNOWN != ZERO) — [S024 초대] 진입 선택에도 쓰려고 위로 옮겼다
    final bool isError = _hasError && _sections.isEmpty;
    Widget? action;
    if (_isSubAdmin) {
      // SubAdmin은 초대 권한 없음 — 버튼 미표시
    } else if (bizList.length == 1) {
      // 단일 사업장 — 정상 빈 화면 = 다음 주행동 → 공용 전체 폭 주 버튼. 오류 화면은 기존 테두리형 진입 그대로.
      final biz = bizList.first;
      action = !isError
          ? Padding(
              padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 16)),
              child: CommonWidgets.primaryButton(
                context: context,
                text: '멤버 초대',
                icon: Icons.person_add_outlined,
                onPressed: () => _invite(biz.id, biz.name),
              ),
            )
          : Padding(
        padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 16)),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _invite(biz.id, biz.name),
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: EdgeInsets.symmetric(vertical: ResponsiveHelper.spacing(context, 20)),
              decoration: BoxDecoration(
                border: Border.all(color: theme.primaryColor.withValues(alpha: 0.3), width: 2),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.person_add_outlined, color: theme.primaryColor, size: ResponsiveHelper.iconSize(context, 24)),
                  SizedBox(width: ResponsiveHelper.spacing(context, 12)),
                  Text('멤버 초대', style: ResponsiveHelper.bodyStyle(context).copyWith(
                    color: theme.primaryColor, fontWeight: FontWeight.bold,
                  )),
                ],
              ),
            ),
          ),
        ),
      );
    } else if (bizList.length > 1) {
      // 다중 사업장 — 사업장별 초대 버튼 나열
      action = Padding(
        padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 16)),
        child: Column(
          children: bizList.map((biz) => Padding(
            padding: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _invite(biz.id, biz.name),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 16),
                    vertical: ResponsiveHelper.spacing(context, 14),
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: theme.primaryColor.withValues(alpha: 0.3), width: 1.5),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.business_outlined, color: theme.primaryColor, size: ResponsiveHelper.iconSize(context, 18)),
                      SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                      Expanded(
                        child: Text(biz.name, style: ResponsiveHelper.bodyStyle(context).copyWith(
                          color: theme.primaryColor, fontWeight: FontWeight.w600,
                        ), overflow: TextOverflow.ellipsis),
                      ),
                      Icon(Icons.person_add_outlined, color: theme.primaryColor, size: ResponsiveHelper.iconSize(context, 16)),
                      SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                      Text('초대', style: ResponsiveHelper.smallStyle(context, color: theme.primaryColor).copyWith(fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
            ),
          )).toList(),
        ),
      );
    }

    // isError 는 위(진입 선택)에서 계산했다
    // 정상 빈 화면(제목 · 안내)은 그대로 두고, 새로고침 실패만 부제 아래 · 초대 진입 위에 결과 띠(공용 AppEmptyState 변경 0).
    if (!isError && _refreshError != null) {
      final band = Padding(
        padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.spacing(context, 16)),
        child: _refreshErrorBand(context, _refreshError!),
      );
      action = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          band,
          if (action != null) ...[SizedBox(height: ResponsiveHelper.spacing(context, 12)), action],
        ],
      );
    }
    return AppEmptyState(
      icon: isError ? Icons.cloud_off_rounded : Icons.group_outlined,
      title: isError
          ? '멤버 목록을 불러오지 못했어요' // 해요체
          : '등록된 멤버가 없습니다',
      subtitle: isError
          ? (bizList.isNotEmpty
              ? '아래에서 새 멤버를 초대하거나 새로고침을 시도해 보세요'
              : '네트워크 상태를 확인한 후 새로고침해 보세요')
          : _isSubAdmin
              ? '관리자에게 문의하여 멤버를 초대받으세요'
              : bizList.length > 1
                  ? '초대할 사업장을 선택하세요'
                  : '멤버를 초대하고 사업장을 함께 관리해보세요',
      action: action,
    );
  }
}

// ─── 멤버 카드 ─────────────────────────────────────────────────

class _PermissionToggleList extends StatelessWidget {
  final MemberPermissions permissions;
  final ValueChanged<MemberPermissions> onChanged;

  const _PermissionToggleList(
      {required this.permissions, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 이체 취소는 급여 권한의 하위 권한 — 급여 권한이 꺼져 있으면 토글을 막는다.
    final cancelTransferDisabled = Perm.cancelTransfer.lockedIn(permissions);
    final items = [
      (
        Icons.campaign_outlined,
        '공고 관리',
        '공고 등록·수정·삭제',
        Perm.manageTo.flagOf(permissions),
        (v) => permissions.copyWith(canManageTo: v),
      ),
      (
        Icons.people_outline,
        '근무자 관리',
        '승인·출퇴근·확정 관리',
        Perm.manageWorkers.flagOf(permissions),
        (v) => permissions.copyWith(canManageWorkers: v),
      ),
      (
        Icons.payments_outlined,
        '급여 관리',
        '급여 확인·정산',
        Perm.manageWage.flagOf(permissions),
        // canManageWage OFF 시 canCancelTransfer 자동 해제
        (v) => v
            ? permissions.copyWith(canManageWage: true)
            : permissions.copyWith(canManageWage: false, canCancelTransfer: false),
      ),
      (
        Icons.description_outlined,
        '계약서 관리',
        '계약서 작성·템플릿',
        Perm.manageContract.flagOf(permissions),
        (v) => permissions.copyWith(canManageContract: v),
      ),
      (
        Icons.undo_outlined,
        '이체 완료 처리 취소',
        cancelTransferDisabled ? '급여 관리 권한이 필요합니다' : '잘못 처리된 이체완료 되돌리기',
        Perm.cancelTransfer.flagOf(permissions),
        (v) => permissions.copyWith(canCancelTransfer: v),
      ),
    ];

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow06,
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: List.generate(items.length, (index) {
          final (icon, title, subtitle, value, updater) = items[index];
          final isLast = index == items.length - 1;
          // canCancelTransfer(index 4)는 canManageWage=false 시 비활성
          final isDisabled = index == 4 && cancelTransferDisabled;
          return Column(
            children: [
              InkWell(
                onTap: isDisabled ? null : () => onChanged(updater(!value)),
                borderRadius: BorderRadius.vertical(
                  top: index == 0 ? const Radius.circular(12) : Radius.zero,
                  bottom:
                      isLast ? const Radius.circular(12) : Radius.zero,
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveHelper.spacing(context, 14),
                    vertical: ResponsiveHelper.spacing(context, 10),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: EdgeInsets.all(
                            ResponsiveHelper.spacing(context, 6)),
                        decoration: BoxDecoration(
                          color: (value && !isDisabled)
                              ? theme.primaryColor.withValues(alpha: 0.1)
                              : AppColors.grey100,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(icon,
                            size: ResponsiveHelper.iconSize(context, 16),
                            color: (value && !isDisabled)
                                ? theme.primaryColor
                                : AppColors.grey400),
                      ),
                      SizedBox(width: ResponsiveHelper.spacing(context, 10)),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title,
                                style: ResponsiveHelper.bodyStyle(context)
                                    .copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: (value && !isDisabled)
                                            ? null
                                            : AppColors.grey500)),
                            Text(subtitle,
                                style: ResponsiveHelper.tinyStyle(context,
                                    color: isDisabled
                                        ? AppColors.grey300
                                        : AppColors.grey400)),
                          ],
                        ),
                      ),
                      Switch(
                        value: isDisabled ? false : value,
                        onChanged: isDisabled ? null : (v) => onChanged(updater(v)),
                        activeThumbColor: theme.primaryColor,
                        activeTrackColor:
                            theme.primaryColor.withValues(alpha: 0.4),
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                      ),
                    ],
                  ),
                ),
              ),
              if (!isLast)
                Divider(
                    height: 1,
                    indent: ResponsiveHelper.spacing(context, 14),
                    endIndent: ResponsiveHelper.spacing(context, 14),
                    color: AppColors.grey100),
            ],
          );
        }),
      ),
    );
  }
}

// ─── 권한 수정 바텀시트 ───────────────────────────────────────────

class _PermissionSheet extends StatefulWidget {
  final String memberName;
  final String memberInitial;
  final MemberPermissions current;

  const _PermissionSheet({
    required this.memberName,
    required this.memberInitial,
    required this.current,
  });

  @override
  State<_PermissionSheet> createState() => _PermissionSheetState();
}

class _PermissionSheetState extends State<_PermissionSheet> {
  late MemberPermissions _permissions;

  @override
  void initState() {
    super.initState();
    _permissions = widget.current;
  }

  static const _items = [
    (Icons.campaign_outlined,   '공고 관리',   '공고 등록·수정·삭제'),
    (Icons.people_outline,      '근무자 관리', '승인·출퇴근·확정 관리'),
    (Icons.payments_outlined,   '급여 관리',   '급여 확인·정산'),
    (Icons.description_outlined,'계약서 관리', '계약서 작성·템플릿'),
    (Icons.undo_outlined,       '이체 완료 처리 취소', '잘못 처리된 이체완료 되돌리기'),
  ];

  bool _getValue(int i) => Perm.values[i].flagOf(_permissions);

  MemberPermissions _setValue(int i, bool v) => switch (i) {
    0 => _permissions.copyWith(canManageTo: v),
    1 => _permissions.copyWith(canManageWorkers: v),
    // 급여 권한을 끄면 이체 취소도 함께 끈다.
    2 => v
        ? _permissions.copyWith(canManageWage: true)
        : _permissions.copyWith(canManageWage: false, canCancelTransfer: false),
    3 => _permissions.copyWith(canManageContract: v),
    _ => _permissions.copyWith(canCancelTransfer: v),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canSave = _permissions.hasAnyPermission;

    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 드래그 핸들
          const SizedBox(height: 12),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.grey300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 20),

          // 헤더 — 아바타 + 이름
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Container(
                  width: ResponsiveHelper.spacing(context, 48),
                  height: ResponsiveHelper.spacing(context, 48),
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text(
                      widget.memberInitial,
                      style: ResponsiveHelper.subtitleStyle(context).copyWith(
                        color: theme.primaryColor,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.memberName,
                        style: ResponsiveHelper.subtitleStyle(context)
                            .copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '권한 수정',
                        style: ResponsiveHelper.smallStyle(context,
                            color: AppColors.grey500),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1, color: AppColors.grey100),

          // 권한 항목 — 평면 리스트 (외부 카드 없음)
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: List.generate(_items.length, (i) {
                  final (icon, title, subtitle) = _items[i];
                  final value = _getValue(i);
                  // 이체 취소(급여 권한의 하위 권한)는 급여 권한이 꺼져 있으면 막는다.
                  final isDisabled = Perm.values[i].lockedIn(_permissions);
                  return Column(
                    children: [
                      InkWell(
                        onTap: isDisabled
                            ? null
                            : () => setState(
                                () => _permissions = _setValue(i, !value)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 14),
                          child: Row(
                            children: [
                              Container(
                                width: ResponsiveHelper.spacing(context, 40),
                                height: ResponsiveHelper.spacing(context, 40),
                                decoration: BoxDecoration(
                                  color: (value && !isDisabled)
                                      ? theme.primaryColor.withValues(alpha: 0.1)
                                      : AppColors.grey100,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(
                                  icon,
                                  size: ResponsiveHelper.iconSize(context, 18),
                                  color: (value && !isDisabled)
                                      ? theme.primaryColor
                                      : AppColors.grey400,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      title,
                                      style: ResponsiveHelper.bodyStyle(context)
                                          .copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: (value && !isDisabled)
                                            ? AppColors.grey800
                                            : AppColors.grey500,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      // 비활성 시 의존성 힌트 표시
                                      isDisabled ? '급여 관리 권한이 필요합니다' : subtitle,
                                      style: ResponsiveHelper.tinyStyle(context,
                                          color: isDisabled
                                              ? AppColors.grey300
                                              : AppColors.grey400),
                                    ),
                                  ],
                                ),
                              ),
                              Switch(
                                value: isDisabled ? false : value,
                                onChanged: isDisabled
                                    ? null
                                    : (v) => setState(
                                        () => _permissions = _setValue(i, v)),
                                activeThumbColor: AppColors.surface,
                                activeTrackColor: theme.primaryColor,
                                inactiveThumbColor: AppColors.surface,
                                inactiveTrackColor: AppColors.grey300,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (i < _items.length - 1)
                        const Divider(
                            height: 1,
                            indent: 74,
                            endIndent: 20,
                            color: AppColors.grey100),
                    ],
                  );
                }),
              ),
            ),
          ),

          const Divider(height: 1, color: AppColors.grey100),
          const SizedBox(height: 16),

          // 버튼 영역
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.grey600,
                      side: const BorderSide(color: AppColors.grey300),
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 14)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text('취소',
                        style: ResponsiveHelper.bodyStyle(context)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    onPressed: canSave
                        ? () => Navigator.pop(context, _permissions)
                        : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.primaryColor,
                      foregroundColor: AppColors.textOnDark,
                      disabledBackgroundColor: AppColors.grey200,
                      disabledForegroundColor: AppColors.grey400,
                      elevation: 0,
                      padding: EdgeInsets.symmetric(
                          vertical: ResponsiveHelper.spacing(context, 14)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text(
                      '저장',
                      style: ResponsiveHelper.bodyStyle(context).copyWith(
                          color: canSave ? AppColors.textOnDark : AppColors.grey400,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
