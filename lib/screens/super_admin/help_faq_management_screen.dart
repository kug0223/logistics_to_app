// lib/screens/super_admin/help_faq_management_screen.dart
// 슈퍼관리자 도움말 FAQ 관리 화면
// - 지원자/관리자 탭 분리
// - 항목 추가·수정·삭제·활성화·순서 변경

import 'package:flutter/material.dart';
import '../../models/core/help_faq_model.dart';
import '../../permissions/admin_permissions.dart';
import '../../services/help_faq_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/text_layout.dart';
import '../../utils/toast_helper.dart';
import '../../widgets/common/app_page_scaffold.dart';
import '../../widgets/common/loading_widget.dart';
import '../../utils/action_guard.dart';
import '../../utils/keep_content_refresh.dart';
import '../../widgets/common/keep_content_body.dart';

class HelpFaqManagementScreen extends StatefulWidget {
  const HelpFaqManagementScreen({super.key, this.load});

  /// [DU504] 시험용 읽기 경계 — null 이면 Firestore `help_faqs`(HelpFaqService.getAllItems, 기존 동작). 배지 설정 `.61` 과 같은 모양.
  final Future<List<HelpFaqModel>> Function(String role)? load;

  @override
  State<HelpFaqManagementScreen> createState() =>
      _HelpFaqManagementScreenState();
}

class _HelpFaqManagementScreenState extends State<HelpFaqManagementScreen>
    with SingleTickerProviderStateMixin, KeepContentRefreshMixin {
  final _service = HelpFaqService();
  late TabController _tabController;

  List<HelpFaqModel> _userItems = [];
  List<HelpFaqModel> _adminItems = [];
  bool _isLoading = true;
  bool _isSaving = false;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (AdminPermissions.of(context, listen: false).role != AdminRole.superAdmin) {
        Navigator.pop(context);
        return;
      }
      _load();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // [L48 · impl_28] 처리 뒤 다시 읽기는 목록을 유지한다(잠금 + 얇은 진행 표시 · KeepContentRefreshMixin) — 첫 읽기·실패 화면만 전체 로딩 · 늦은 옛 응답 착지 0.
    final t = beginContentLoad(canKeep: !_hasError);
    if (!t.keep) setState(() { _isLoading = true; _hasError = false; });
    var shown = false;
    try {
      final get = widget.load ?? _service.getAllItems;
      final results = await Future.wait([
        get('user'),
        get('admin'),
      ]);
      if (!isCurrentContentLoad(t.gen)) return;
      setState(() {
        _userItems = results[0];
        _adminItems = results[1];
      });
      shown = true;
    } catch (e) {
      if (!isCurrentContentLoad(t.gen)) return;
      setState(() => _hasError = true);
      ToastHelper.showError('FAQ를 불러오는데 실패했습니다');
    } finally {
      if (isCurrentContentLoad(t.gen)) {
        setState(() => _isLoading = false);
        finishContentLoad(t.gen, shown: shown);
      }
    }
  }

  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_seedDefaultsLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _seedDefaults() =>
      ActionGuard.runVoid(ActionGuard.ownerKey('helpFaq._isSaving', this), () => _seedDefaultsLocked());

  Future<void> _seedDefaultsLocked() async {
    if (_isSaving) return; // [impl_16] 창 없이 먼저 잠그는 다른 저장이 진행 중이면 들어오지 않는다
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '기본값으로 초기화',
      message: '현재 FAQ 전체가 기본값으로 교체됩니다.\n이 작업은 되돌릴 수 없습니다.',
      confirmText: '초기화',
      confirmColor: AppColors.errorDark,
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSaving = true);
    try {
      await _service.seedDefaults();
      if (!mounted) return;
      ToastHelper.showSuccess('기본값으로 초기화되었습니다');
      await _load();
    } catch (e) {
      if (mounted) ToastHelper.showError('초기화에 실패했습니다');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_addItemLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _addItem(String role) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('helpFaq._isSaving', this), () => _addItemLocked(role));

  Future<void> _addItemLocked(String role) async {
    if (_isSaving) return; // [impl_16] 창 없이 먼저 잠그는 다른 저장이 진행 중이면 들어오지 않는다
    final result = await _showEditSheet(
      context,
      role: role,
      item: null,
      existingCategories: _categoriesFor(role),
    );
    if (result == null || !mounted) return;
    setState(() => _isSaving = true);
    try {
      final order = role == 'user' ? _userItems.length : _adminItems.length;
      await _service.addItem(result.copyWith(order: order));
      if (!mounted) return;
      ToastHelper.showSuccess('항목이 추가되었습니다');
      await _load();
    } catch (e) {
      // [.65] 응답을 못 받았을 수 있다 — 실제로 추가됐는지 목록을 다시 읽어 보여 준다.
      if (mounted) ToastHelper.showError('추가하지 못했습니다. 현재 상태를 다시 불러왔습니다');
      if (mounted) await _load();
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_editItemLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _editItem(HelpFaqModel item) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('helpFaq._isSaving', this), () => _editItemLocked(item));

  Future<void> _editItemLocked(HelpFaqModel item) async {
    if (_isSaving) return; // [impl_16] 창 없이 먼저 잠그는 다른 저장이 진행 중이면 들어오지 않는다
    final result = await _showEditSheet(
      context,
      role: item.role,
      item: item,
      existingCategories: _categoriesFor(item.role),
    );
    if (result == null || !mounted) return;
    setState(() => _isSaving = true);
    try {
      // [.65] 열었을 때 내용과 지금이 같을 때만 내용 필드를 쓴다(다른 관리자의 변경을 덮지 않는다).
      await _service.updateContent(result, expected: item);
      if (!mounted) return;
      ToastHelper.showSuccess('저장되었습니다');
      await _load();
    } on HelpFaqChangedException {
      if (mounted) ToastHelper.showError('다른 관리자가 먼저 이 항목을 바꿨습니다. 최신 내용을 다시 불러왔습니다');
      if (mounted) await _load();
    } on HelpFaqGoneException {
      if (mounted) ToastHelper.showError('이미 삭제된 항목입니다. 목록을 다시 불러왔습니다');
      if (mounted) await _load();
    } catch (e) {
      // 응답을 못 받았을 수도 있다 — 실제 저장 상태를 다시 읽어 보여 준다.
      if (mounted) ToastHelper.showError('저장하지 못했습니다. 현재 상태를 다시 불러왔습니다');
      if (mounted) await _load();
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // [I9 · impl_16] 확인·선택 창(첫 await) **전에** 같은 화면의 같은 잠금 묶음을 잠근다 — 창이 뜨기 전 연타의
  //   두 번째 진입이 창·mutation 을 한 번 더 내지 않게(본문 `_deleteItemLocked` 은 그대로 · 화면 플래그는 진행 표시로 유지).
  Future<void> _deleteItem(HelpFaqModel item) =>
      ActionGuard.runVoid(ActionGuard.ownerKey('helpFaq._isSaving', this), () => _deleteItemLocked(item));

  Future<void> _deleteItemLocked(HelpFaqModel item) async {
    if (_isSaving) return; // [impl_16] 창 없이 먼저 잠그는 다른 저장이 진행 중이면 들어오지 않는다
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '항목 삭제',
      message: '"${item.isHeader ? faqCategoryLabel(item.category) : item.question}"을(를) 삭제할까요?',
      confirmText: '삭제',
      confirmColor: AppColors.errorDark,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _isSaving = true);
    try {
      await _service.deleteItem(item.id);
      if (!mounted) return;
      ToastHelper.showSuccess('삭제되었습니다');
      await _load();
    } catch (e) {
      if (mounted) ToastHelper.showError('삭제하지 못했습니다. 현재 상태를 다시 불러왔습니다');
      if (mounted) await _load();
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _toggleActive(HelpFaqModel item) async {
    // 재진입 방어: 연속 탭 시 updateItem 병렬 실행 → 최종 상태 비결정적 방지
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      // [.65] 활성 여부 하나만 쓴다 — 이전에는 화면이 들고 있던 항목 전체를 다시 써서
      //   다른 관리자가 그 사이 고친 답변을 되돌렸다.
      await _service.setActive(item.id, !item.isActive);
      if (!mounted) return;
      await _load();
    } catch (e) {
      if (mounted) ToastHelper.showError('변경하지 못했습니다. 현재 상태를 다시 불러왔습니다');
      if (mounted) await _load();
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _reorder(String role, int oldIndex, int newIndex) async {
    if (_isSaving) return; // _toggleActive / _delete 진행 중 재진입 방지
    final items = role == 'user' ? _userItems : _adminItems;
    final original = List<HelpFaqModel>.from(items);
    if (newIndex > oldIndex) newIndex--;
    final updated = List<HelpFaqModel>.from(items);
    final moved = updated.removeAt(oldIndex);
    updated.insert(newIndex, moved);
    // 즉시 UI 반영
    setState(() {
      if (role == 'user') {
        _userItems = updated;
      } else {
        _adminItems = updated;
      }
    });
    try {
      await _service.reorderItems(updated);
    } catch (e) {
      if (mounted) {
        setState(() {
          if (role == 'user') {
            _userItems = original;
          } else {
            _adminItems = original;
          }
        });
        ToastHelper.showError('순서 저장에 실패했습니다');
      }
    }
  }

  List<String> _categoriesFor(String role) {
    final items = role == 'user' ? _userItems : _adminItems;
    return items
        .where((i) => i.isHeader)
        .map((i) => i.category)
        .toSet()
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // [DU497] 큰 글자 · 좁은 폭(B 320@2.0)에서 고정 두 탭 이름이 잘렸다 — 한 줄에 안 들어가면 가로 스크롤(DU495 · DU430 과 같은 판정).
    //   perTab 110 = '관리자 FAQ' 글자 + 좌우 여백.
    final tabsFit = TextLayout.tabsFit(context, MediaQuery.sizeOf(context).width, 2, perTab: 110);
    return AppPageScaffold(
      title: '도움말 FAQ 관리',
      actions: [
        if (_isSaving)
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation(theme.primaryColor),
              ),
            ),
          )
        else
          IconButton(
            icon: const Icon(Icons.restore, color: AppColors.textSecondary),
            tooltip: '기본값으로 초기화',
            onPressed: _seedDefaults,
          ),
      ],
      bottom: TabBar(
        controller: _tabController,
        isScrollable: !tabsFit,
        tabAlignment: tabsFit ? null : TabAlignment.start,
        labelColor: theme.primaryColor,
        unselectedLabelColor: AppColors.textSecondary, // [DU497] grey500(2.68) → 보조 글자색(DU495 와 같다)
        indicatorColor: theme.primaryColor,
        tabs: const [
          Tab(text: '지원자 FAQ'),
          Tab(text: '관리자 FAQ'),
        ],
      ),
      body: KeepContentBody(
        refreshing: refreshingKeep,
        child: _isLoading
          ? const LoadingWidget()
          : _hasError
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.error_outline, size: 48, color: AppColors.error),
                      const SizedBox(height: 12),
                      Text('FAQ를 불러오지 못했습니다',
                          style: ResponsiveHelper.bodyStyle(context)),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: _load,
                        child: const Text('다시 시도'),
                      ),
                    ],
                  ),
                )
              : TabBarView(
              controller: _tabController,
              children: [
                _FaqList(
                  items: _userItems,
                  theme: theme,
                  onAdd: () => _addItem('user'),
                  onEdit: _editItem,
                  onDelete: _deleteItem,
                  onToggle: _toggleActive,
                  onReorder: (o, n) => _reorder('user', o, n),
                ),
                _FaqList(
                  items: _adminItems,
                  theme: theme,
                  onAdd: () => _addItem('admin'),
                  onEdit: _editItem,
                  onDelete: _deleteItem,
                  onToggle: _toggleActive,
                  onReorder: (o, n) => _reorder('admin', o, n),
                ),
              ],
            ),
      ),
    );
  }
}

// ──────────────────────────────────────────────
// FAQ 목록 위젯
// ──────────────────────────────────────────────
class _FaqList extends StatelessWidget {
  final List<HelpFaqModel> items;
  final ThemeData theme;
  final VoidCallback onAdd;
  final Future<void> Function(HelpFaqModel) onEdit;
  final Future<void> Function(HelpFaqModel) onDelete;
  final Future<void> Function(HelpFaqModel) onToggle;
  final Future<void> Function(int, int) onReorder;

  const _FaqList({
    required this.items,
    required this.theme,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
    required this.onToggle,
    required this.onReorder,
  });

  @override
  Widget build(BuildContext context) {
    final sp = ResponsiveHelper.spacing(context, 1);
    // [DU504 · 감사48 (가)] 떠 있는 '항목 추가' 버튼(FAB)을 두지 않는다 — 목록 머리 오른쪽 글자 행동(S024 '+ 멤버 초대' · DU503 '+ 배지 추가'와 같다).
    //   header 는 순서 바꾸기 대상이 아니다. 아래 여백은 FAB 자리(80)가 필요 없어 16 이다.
    return ReorderableListView.builder(
      padding: EdgeInsets.fromLTRB(sp * 16, sp * 8, sp * 16, sp * 16),
      header: Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: EdgeInsets.only(bottom: sp * 4),
          child: TextButton.icon(
            onPressed: onAdd,
            icon: Icon(Icons.add, size: ResponsiveHelper.iconSize(context, 16)),
            label: Text('항목 추가',
                style: ResponsiveHelper.smallStyle(context,
                    color: theme.primaryColor, fontWeight: FontWeight.w600)),
            style: TextButton.styleFrom(
              foregroundColor: theme.primaryColor,
              minimumSize: const Size(48, 48),
              padding: EdgeInsets.symmetric(horizontal: sp * 10, vertical: sp * 4),
            ),
          ),
        ),
      ),
      itemCount: items.length,
      onReorder: onReorder,
      itemBuilder: (context, i) {
        final item = items[i];
        return _FaqRowItem(
          key: ValueKey(item.id.isEmpty ? '${item.role}_$i' : item.id),
          item: item,
          theme: theme,
          onEdit: () => onEdit(item),
          onDelete: () => onDelete(item),
          onToggle: () => onToggle(item),
        );
      },
    );
  }
}

class _FaqRowItem extends StatelessWidget {
  final HelpFaqModel item;
  final ThemeData theme;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onToggle;

  const _FaqRowItem({
    super.key,
    required this.item,
    required this.theme,
    required this.onEdit,
    required this.onDelete,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final sp = ResponsiveHelper.spacing(context, 1);
    final isHeader = item.isHeader;
    // [.65] 큰 글자(1.3 이상)에서는 버튼 4개가 제목 칸을 4글자 폭으로 줄여 낱말도 끊겼다 —
    //   버튼을 제목 아래 줄(오른쪽)로 내린다.
    // [DU510 · 후속117 S055 행] 기본 배율에서도 조작 4개가 오른쪽에 붙어 질문 칸이 좁았다 — 모든 배율에서 질문 · 답 미리보기를
    //   행 전체 폭에 두고 조작은 아래 줄 오른쪽에 둔다(순서 · 콜백 · 툴팁 그대로).
    final sub = _subtitle(context);
    final actions = _actions();
    return Container(
      margin: EdgeInsets.only(bottom: sp * 6),
      decoration: BoxDecoration(
        color: isHeader
            ? theme.primaryColor.withValues(alpha: 0.06)
            : (item.isActive ? AppColors.surface : AppColors.grey50),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isHeader
              ? theme.primaryColor.withValues(alpha: 0.2)
              : AppColors.grey200,
        ),
      ),
      child: ListTile(
        contentPadding:
            EdgeInsets.symmetric(horizontal: sp * 14, vertical: sp * 2),
        leading: isHeader
            ? Icon(Icons.label_outline,
                color: theme.primaryColor, size: sp * 20)
            : Icon(
                item.isActive
                    ? Icons.help_outline_rounded
                    : Icons.visibility_off_outlined,
                // [DU510] 비활성 grey400(흰 면 2.6:1) → 보조 글자색 — 꺼짐은 눈 감은 아이콘 · 회색 면이 말한다.
                color: AppColors.textSecondary,
                size: sp * 18,
              ),
        // [.65] 버튼 4개 옆 좁은 칸에서 '지/원하나요?'처럼 음절이 끊겼다 — 낱말 단위로 줄바꿈.
        title: Text(
          TextLayout.keepWords(isHeader ? faqCategoryLabel(item.category) : item.question),
          style: ResponsiveHelper.bodyStyle(context).copyWith(
            fontWeight: isHeader ? FontWeight.w700 : FontWeight.w500,
            // [DU510] 비활성 질문도 읽히게(grey400 2.6:1 → textSecondary) — 상태 구분은 아이콘 · 면 · 토글.
            color: item.isActive ? null : AppColors.textSecondary,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (sub != null) sub,
            Align(alignment: Alignment.centerRight, child: actions),
          ],
        ),
      ),
    );
  }

  Widget? _subtitle(BuildContext context) {
    return item.isHeader
        ? Text(
            '카테고리 헤더',
            style: ResponsiveHelper.smallStyle(context, color: theme.primaryColor),
          )
        : item.answer.isNotEmpty
            ? Text(
                item.answer,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                // [DU510] 답 미리보기 grey500(2.8:1) → textSecondary. 한 줄 요약 말줄임은 목록 요약이라 둔다(전문은 수정 시트).
                style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
              )
            : null;
  }

  Widget _actions() {
    return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: Icon(
                item.isActive
                    ? Icons.toggle_on_rounded
                    : Icons.toggle_off_rounded,
                // [DU510] 꺼짐 grey400 → textSecondary(켜짐 = 주 색 · 모양으로 구분).
                color: item.isActive ? theme.primaryColor : AppColors.textSecondary,
                size: 28,
              ),
              onPressed: onToggle,
              tooltip: item.isActive ? '비활성화' : '활성화',
            ),
            IconButton(
              icon: Icon(Icons.edit_outlined,
                  size: 18, color: AppColors.grey600),
              onPressed: onEdit,
              tooltip: '수정',
            ),
            IconButton(
              // [DU510 · DU245] 삭제 **진입**은 중립 보조색 — 위험색은 최종 확인 창(confirmColor errorDark)에만.
              icon: Icon(Icons.delete_outline,
                  size: 18, color: AppColors.textSecondary),
              onPressed: onDelete,
              tooltip: '삭제',
            ),
            Icon(Icons.drag_handle, color: AppColors.grey400, size: 20),
          ],
        );
  }
}

// ──────────────────────────────────────────────
// FAQ 편집 바텀시트
// ──────────────────────────────────────────────
Future<HelpFaqModel?> _showEditSheet(
  BuildContext context, {
  required String role,
  required HelpFaqModel? item,
  required List<String> existingCategories,
}) {
  return DialogHelper.showSheet<HelpFaqModel>(
    context,
    isScrollControlled: true,
    builder: (ctx) => _EditSheet(
      role: role,
      item: item,
      existingCategories: existingCategories,
    ),
  );
}

class _EditSheet extends StatefulWidget {
  final String role;
  final HelpFaqModel? item;
  final List<String> existingCategories;

  const _EditSheet({
    required this.role,
    required this.item,
    required this.existingCategories,
  });

  @override
  State<_EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends State<_EditSheet> {
  late final TextEditingController _categoryCtrl;
  late final TextEditingController _questionCtrl;
  late final TextEditingController _answerCtrl;
  bool _isHeader = false;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _isHeader = item?.isHeader ?? false;
    _categoryCtrl =
        TextEditingController(text: item?.category ?? '');
    _questionCtrl =
        TextEditingController(text: item != null && !item.isHeader ? item.question : '');
    _answerCtrl = TextEditingController(text: item?.answer ?? '');
  }

  @override
  void dispose() {
    _categoryCtrl.dispose();
    _questionCtrl.dispose();
    _answerCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    FocusScope.of(context).unfocus();
    final category = _categoryCtrl.text.trim();
    if (category.isEmpty) {
      ToastHelper.showError('카테고리를 입력해주세요');
      return;
    }
    if (!_isHeader && _questionCtrl.text.trim().isEmpty) {
      ToastHelper.showError('질문을 입력해주세요');
      return;
    }
    if (!_isHeader && _answerCtrl.text.trim().isEmpty) {
      ToastHelper.showError('답변을 입력해주세요');
      return;
    }
    final item = widget.item;
    final result = HelpFaqModel(
      id: item?.id ?? '',
      role: widget.role,
      order: item?.order ?? 0,
      category: category,
      question: _isHeader ? category : _questionCtrl.text.trim(),
      answer: _isHeader ? '' : _answerCtrl.text.trim(),
      isHeader: _isHeader,
      isActive: item?.isActive ?? true,
    );
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sp = ResponsiveHelper.spacing(context, 1);
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 드래그 핸들
          Center(
            child: Container(
              margin: EdgeInsets.only(top: sp * 12, bottom: sp * 4),
              width: sp * 40,
              height: sp * 4,
              decoration: BoxDecoration(
                color: AppColors.grey300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: sp * 20, vertical: sp * 4),
            child: Text(
              widget.item == null ? 'FAQ 항목 추가' : 'FAQ 항목 수정',
              style: ResponsiveHelper.titleStyle(context),
            ),
          ),
          const Divider(height: 1),
          // [.65] 392·2.0 에서 아래로 264px 넘쳐 저장 버튼에 닿지 못했다 — 남은 높이 안에서 스크롤한다.
          Flexible(
            child: SingleChildScrollView(
            padding: EdgeInsets.all(sp * 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 헤더 여부 스위치
                Row(
                  children: [
                    Icon(Icons.label_outline,
                        size: sp * 18, color: theme.primaryColor),
                    SizedBox(width: sp * 8),
                    Text('카테고리 헤더',
                        style: ResponsiveHelper.bodyStyle(context)),
                    const Spacer(),
                    Switch(
                      value: _isHeader,
                      onChanged: (v) => setState(() => _isHeader = v),
                      activeThumbColor: theme.primaryColor,
                    ),
                  ],
                ),
                SizedBox(height: sp * 16),
                // 카테고리
                Text('카테고리',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.grey600,
                        fontWeight: FontWeight.w600)),
                SizedBox(height: sp * 6),
                // 기존 카테고리 선택
                if (widget.existingCategories.isNotEmpty) ...[
                  Wrap(
                    spacing: sp * 6,
                    runSpacing: sp * 6,
                    children: widget.existingCategories.map((cat) {
                      final selected =
                          _categoryCtrl.text == cat;
                      return GestureDetector(
                        onTap: () =>
                            setState(() => _categoryCtrl.text = cat),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                              horizontal: sp * 10, vertical: sp * 6),
                          decoration: BoxDecoration(
                            color: selected
                                ? theme.primaryColor
                                : AppColors.grey100,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            faqCategoryLabel(cat),
                            style: ResponsiveHelper.smallStyle(context,
                                color: selected
                                    ? AppColors.textOnDark
                                    : AppColors.grey700),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  SizedBox(height: sp * 8),
                ],
                TextField(
                  controller: _categoryCtrl,
                  decoration: InputDecoration(
                    hintText: '예) 공고 & 지원',
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8)),
                    contentPadding: EdgeInsets.all(sp * 12),
                  ),
                  style: ResponsiveHelper.bodyStyle(context),
                  onChanged: (_) => setState(() {}),
                ),
                // 질문/답변 (헤더가 아닐 때만)
                if (!_isHeader) ...[
                  SizedBox(height: sp * 16),
                  Text('질문',
                      style: ResponsiveHelper.smallStyle(context,
                          color: AppColors.grey600,
                          fontWeight: FontWeight.w600)),
                  SizedBox(height: sp * 6),
                  TextField(
                    controller: _questionCtrl,
                    decoration: InputDecoration(
                      hintText: '예) 공고에 어떻게 지원하나요?',
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8)),
                      contentPadding: EdgeInsets.all(sp * 12),
                    ),
                    style: ResponsiveHelper.bodyStyle(context),
                  ),
                  SizedBox(height: sp * 16),
                  Text('답변',
                      style: ResponsiveHelper.smallStyle(context,
                          color: AppColors.grey600,
                          fontWeight: FontWeight.w600)),
                  SizedBox(height: sp * 6),
                  TextField(
                    controller: _answerCtrl,
                    decoration: InputDecoration(
                      hintText: '상세 설명을 입력하세요',
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8)),
                      contentPadding: EdgeInsets.all(sp * 12),
                    ),
                    style: ResponsiveHelper.bodyStyle(context),
                    maxLines: 5,
                    minLines: 3,
                  ),
                ],
                SizedBox(height: sp * 24),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.primaryColor,
                      foregroundColor: AppColors.textOnDark,
                      padding: EdgeInsets.symmetric(vertical: sp * 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    child: Text(
                      widget.item == null ? '추가' : '저장',
                      style: ResponsiveHelper.bodyStyle(context,
                          color: AppColors.textOnDark,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          ),
          ),
        ],
      ),
    );
  }
}

/// [NOTI2 C3 · 2026-12-08] FAQ 분류 이름의 **표시용** 글자 — 앞에 붙은 이모지·기호·공백만 뗀다.
///   DEV 에 남은 옛 분류 원값(앞에 그림 문자가 붙은 '공고 & 지원' 등)을 그대로 두고(그룹 키 · 선택 비교 · 입력 칸 · 저장은 원값) 화면에만 깔끔히 보인다.
///   글자·숫자·여는 괄호부터는 남긴다. 다 떼면 비는 값은 원문 그대로.
String faqCategoryLabel(String raw) {
  final stripped = raw.replaceFirst(RegExp(r'^[^\p{L}\p{N}(\[「]+', unicode: true), '');
  return stripped.isEmpty ? raw.trim() : stripped.trimRight();
}
