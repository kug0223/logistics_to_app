import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../models/core/business_model.dart';
import '../../models/core/contract_template_model.dart';
import '../../screens/business_admin/contract_import_paste_screen.dart';
import '../../screens/business_admin/contract_template_edit_screen.dart';
import '../../services/contract_template_service.dart';
import '../../services/firestore_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/responsive_helper.dart';
import '../common/loading_widget.dart';
import 'contract_template_type_selector_sheet.dart';
import 'styled_dialog.dart';

/// 계약서 작성 시 템플릿 선택 바텀시트
///
/// Returns:
///   null  → 취소 (계약 생성 중단)
///   []    → 빈 계약서로 진행
///   [...]  → 선택한 템플릿의 조항 목록
class ContractTemplateSelectorDialog {
  /// 테스트 전용 — null 이면 운영 구현(FirebaseAuth·FirestoreService·ContractTemplateService)을 쓴다.
  ///   DayApplicantsReads.debugOverride 와 같은 관례.
  static ({
    String? Function() uid,
    Future<List<BusinessModel>> Function(String uid) myBusinesses,
    Future<List<ContractTemplateModel>> Function(String businessId) templates,
  })? debugReads;

  static Future<List<ContractArticle>?> show(
    BuildContext context, {
    required String businessId,
  }) async =>
      (await pick(context, businessId: businessId))?.articles;

  /// [DEFECT1-TEMPLATE] 고른 템플릿의 **조항과 id** 를 함께 돌려준다.
  ///   [show] 는 조항만 돌려줘 계약 생성 호출부가 `templateId` 를 넘길 길이 없었다 —
  ///   템플릿을 골라 발송해도 employment_contracts.templateId 가 늘 null 이었다(N 스모크 B4).
  ///   빈 계약서로 진행 = 조항 [] · id null. 취소 = null.
  static Future<ContractTemplatePick?> pick(
    BuildContext context, {
    required String businessId,
  }) {
    return DialogHelper.showSheet<ContractTemplatePick?>(
      context,
      isScrollControlled: true,
      builder: (_) => _SelectorSheet(businessId: businessId),
    );
  }
}

/// [DEFECT1-TEMPLATE] 템플릿 선택 결과 — 조항 + 템플릿 id(빈 계약서면 null).
class ContractTemplatePick {
  final List<ContractArticle> articles;
  final String? templateId;
  const ContractTemplatePick({required this.articles, this.templateId});

  /// 빈 계약서로 진행.
  static const empty = ContractTemplatePick(articles: <ContractArticle>[]);
}

class _SelectorSheet extends StatefulWidget {
  final String businessId;
  const _SelectorSheet({required this.businessId});

  @override
  State<_SelectorSheet> createState() => _SelectorSheetState();
}

class _SelectorSheetState extends State<_SelectorSheet> {
  final _service = ContractTemplateService();
  List<ContractTemplateModel>? _templates;
  int? _selectedIndex;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 다시 불러오기(재시도·템플릿 생성 후)가 겹치면 마지막 요청의 결과만 쓴다.
  int _loadSeq = 0;

  Future<void> _load() async {
    final seq = ++_loadSeq;
    // [TEMPLATE-READS.22] 호출부가 준 사업장(widget.businessId)의 템플릿은 어느 경로든 읽는다 —
    //   내 사업장 목록에 들어 있으면 그 한 칸으로, 아니면 아래 fallback 으로.
    //   그래서 내 사업장 조회를 기다리지 않고 함께 출발시키고, 같은 사업장은 이 한 번을 다시 쓴다
    //   (예전에는 목록 조회 → 사업장별 조회 → 0개면 같은 사업장을 한 번 더 읽는 직렬 3단계).
    //   다른 사업장은 미리 읽지 않는다. 실패는 그 결과가 실제로 쓰일 때만 오류가 된다.
    final reads = ContractTemplateSelectorDialog.debugReads;
    final templatesOf = reads?.templates ?? _service.getTemplates;
    final own = templatesOf(widget.businessId);
    own.then((_) {}, onError: (Object _) {});
    try {
      // 통합운영: 관리자의 모든 사업장 템플릿을 합쳐서 표시
      final uid = reads != null
          ? reads.uid()
          : FirebaseAuth.instance.currentUser?.uid;
      List<ContractTemplateModel> list = [];

      if (uid != null) {
        final businesses = await (reads?.myBusinesses ??
            FirestoreService().getMyBusinessOrThrow)(uid); // [R6-C2 · J14] 실패 = 아래 catch 의 실패 화면·다시 시도(내 사업장 템플릿만으로 조용히 줄이지 않음)
        if (businesses.isNotEmpty) {
          final allLists = await Future.wait(
            businesses.map((b) =>
                b.id == widget.businessId ? own : templatesOf(b.id)),
          );
          list = allLists.expand((l) => l).toList();
        }
      }

      // fallback: uid 취득 실패 or 사업장 없으면 TO의 businessId로 시도
      //   (이미 읽은 같은 사업장 결과를 쓴다 — 0개라고 다시 읽지 않는다)
      if (list.isEmpty) {
        list = await own;
      }

      // [5.11] 신규 계약에 쓸 수 있는 분류만 후보로 남긴다.
      //   이 다이얼로그의 목적은 "이번 계약에 사용할 템플릿 선택"이므로
      //   legacy outsource는 disabled 항목으로 보여주지 않고 후보에서 제외한다.
      //   결과가 비면 아래 empty flow(기존 계약서 가져오기 / ALfit 기본 조항 /
      //   빈 계약서)로 이어지므로 dead-end가 생기지 않는다.
      //   fallback 판정은 필터 이전 결과 기준을 유지한다 — 원래 의도(uid 경로
      //   실패 시 재조회)를 바꾸지 않기 위해서다.
      list = ContractTemplateModel.selectableForNewContract(list);

      if (mounted && seq == _loadSeq) setState(() { _templates = list; _loadError = null; });
    } catch (e) {
      debugPrint('❌ 계약 템플릿 로드 실패: $e');
      if (mounted && seq == _loadSeq) setState(() { _templates = []; _loadError = e.toString(); });
    }
  }

  void _confirm() {
    if (_selectedIndex == null) return;
    final t = _templates![_selectedIndex!];
    Navigator.pop(
        context,
        ContractTemplatePick(
            articles: t.articles, templateId: t.id.isEmpty ? null : t.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxH = MediaQuery.sizeOf(context).height * AppDialogSize.subSheetHeightRatio;

    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 핸들
          Container(
            margin: EdgeInsets.only(
                top: ResponsiveHelper.spacing(context, 12)),
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.grey300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),

          // 헤더
          Padding(
            padding: EdgeInsets.fromLTRB(
              ResponsiveHelper.spacing(context, 20),
              ResponsiveHelper.spacing(context, 16),
              ResponsiveHelper.spacing(context, 20),
              ResponsiveHelper.spacing(context, 8),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '계약서 템플릿 선택',
                    style: ResponsiveHelper.subtitleStyle(context)
                        .copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context, null),
                  icon: const Icon(Icons.close),
                  color: AppColors.grey500,
                ),
              ],
            ),
          ),

          Padding(
            padding: EdgeInsets.symmetric(
                horizontal: ResponsiveHelper.spacing(context, 20)),
            child: Text(
              '계약서 하단에 포함될 조항 템플릿을 선택하세요.\n제1~3조(당사자/근무조건/임금)는 자동으로 입력됩니다.',
              style: ResponsiveHelper.smallStyle(context,
                  color: AppColors.grey500),
            ),
          ),

          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          const Divider(height: 1, color: AppColors.grey100),

          // 본문
          Flexible(
            child: _templates == null
                ? const Padding(
                    padding: EdgeInsets.all(32),
                    child: LoadingWidget(),
                  )
                : _templates!.isEmpty
                    ? _buildEmpty(context, error: _loadError)
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: EdgeInsets.symmetric(
                          vertical:
                              ResponsiveHelper.spacing(context, 8),
                          horizontal:
                              ResponsiveHelper.spacing(context, 16),
                        ),
                        itemCount: _templates!.length,
                        separatorBuilder: (_, __) => SizedBox(
                            height:
                                ResponsiveHelper.spacing(context, 4)),
                        itemBuilder: (ctx, i) {
                          final t = _templates![i];
                          final selected = _selectedIndex == i;
                          return GestureDetector(
                            onTap: () =>
                                setState(() => _selectedIndex = i),
                            child: AnimatedContainer(
                              duration:
                                  const Duration(milliseconds: 150),
                              padding: EdgeInsets.all(
                                  ResponsiveHelper.spacing(
                                      context, 14)),
                              decoration: BoxDecoration(
                                color: selected
                                    ? theme.primaryColor
                                        .withValues(alpha: 0.06)
                                    : AppColors.textOnDark,
                                borderRadius:
                                    BorderRadius.circular(12),
                                border: Border.all(
                                  color: selected
                                      ? theme.primaryColor
                                      : AppColors.grey200,
                                  width: selected ? 1.5 : 1,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    selected
                                        ? Icons.check_circle
                                        : Icons.radio_button_unchecked,
                                    color: selected
                                        ? theme.primaryColor
                                        : AppColors.grey300,
                                    size: ResponsiveHelper.iconSize(
                                        context, 20),
                                  ),
                                  SizedBox(
                                      width: ResponsiveHelper.spacing(
                                          context, 12)),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                t.name,
                                                style: ResponsiveHelper
                                                    .bodyStyle(context)
                                                    .copyWith(
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            SizedBox(width: ResponsiveHelper.spacing(context, 6)),
                                            _TemplateTypeBadge(templateType: t.templateType),
                                          ],
                                        ),
                                        SizedBox(
                                            height:
                                                ResponsiveHelper.spacing(
                                                    context, 2)),
                                        Text(
                                          t.articles
                                              .take(2)
                                              .map((a) => a.title)
                                              .join(' · ')
                                              + (t.articles.length > 2
                                                  ? ' 외 ${t.articles.length - 2}개'
                                                  : ''),
                                          style: ResponsiveHelper
                                              .tinyStyle(context,
                                                  color:
                                                      AppColors.grey500),
                                          maxLines: 1,
                                          overflow:
                                              TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),

          // 하단 버튼
          SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 8),
                ResponsiveHelper.spacing(context, 16),
                ResponsiveHelper.spacing(context, 16),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_templates != null && _templates!.isNotEmpty)
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed:
                            _selectedIndex != null ? _confirm : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: theme.primaryColor,
                          disabledBackgroundColor: AppColors.grey200,
                          padding: EdgeInsets.symmetric(
                              vertical: ResponsiveHelper.spacing(
                                  context, 15)),
                          shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(12)),
                          elevation: 0,
                          foregroundColor: AppColors.textOnDark,
                        ),
                        child: Text(
                          '선택한 템플릿으로 계약서 작성',
                          style: ResponsiveHelper.bodyStyle(context)
                              .copyWith(
                                  color: AppColors.textOnDark,
                                  fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  SizedBox(
                      height: ResponsiveHelper.spacing(context, 8)),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: () =>
                          Navigator.pop(context, ContractTemplatePick.empty),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.grey600,
                        side: const BorderSide(
                            color: AppColors.grey300),
                        padding: EdgeInsets.symmetric(
                            vertical: ResponsiveHelper.spacing(
                                context, 14)),
                        shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(12)),
                      ),
                      child: Text(
                        '빈 계약서로 진행',
                        style:
                            ResponsiveHelper.bodyStyle(context),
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

  // ── 유형 선택 후 Import Flow 진입 ─────────────────────────────
  Future<void> _startImportFromEmpty() async {
    // 1. 유형 선택
    // [F-02] 붙여넣은 조항이 기본 조항을 대체하므로 유형은 분류 역할만 한다.
    final type = await DialogHelper.showSheet<String>(
      context,
      isScrollControlled: true,
      builder: (ctx) => const ContractTemplateTypeSelectorSheet(
        purpose: ContractTemplateTypePurpose.importClassification,
      ),
    );
    if (type == null || !mounted) return;

    // 2. PasteScreen push (바텀시트 위에 전체 화면으로 열림)
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ContractImportPasteScreen(
          businessId: widget.businessId,
          templateType: type,
        ),
      ),
    );
    if (saved == true && mounted) {
      // 저장 완료 → 목록 재조회
      setState(() { _templates = null; _loadError = null; });
      _load();
    }
  }

  // ── ALfit 기본 조항 직결 ─────────────────────────
  // 이전에는 이 버튼이 ContractTemplateListScreen(관리 화면)으로 이동해
  // [추가]→[ALfit 기본]→[유형] 3단계를 더 거치게 했다. 나머지 두 버튼은
  // 그 자리에서 끝나는데 이것만 맥락이 끊겼다.
  // _startImportFromEmpty와 동일한 패턴으로 유형 선택 → 편집기 직행.
  Future<void> _startDefaultFromEmpty() async {
    // 1. 유형 선택
    // [F-02] Import 경로와 같은 시트를 쓰지만 목적이 다르다 —
    //   여기서는 선택한 유형이 실제로 로드될 기본 조항을 결정한다.
    //   이전에는 Import 기준 문구("나중에 목록에서 구분할 용도")를 공유해
    //   이 경로의 실제 효과를 잘못 안내했다.
    final type = await DialogHelper.showSheet<String>(
      context,
      isScrollControlled: true,
      builder: (ctx) => const ContractTemplateTypeSelectorSheet(
        purpose: ContractTemplateTypePurpose.defaultCreation,
      ),
    );
    if (type == null || !mounted) return;

    // 2. 편집기 진입 — initialArticles를 넘기지 않으므로
    //    ContractTemplateModel.defaultArticlesFor(type)이 적용된다.
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ContractTemplateEditScreen(
          businessId: widget.businessId,
          initialTemplateType: type,
        ),
      ),
    );
    if (saved == true && mounted) {
      setState(() { _templates = null; _loadError = null; });
      _load();
    }
  }

  Widget _buildEmpty(BuildContext context, {String? error}) {
    final theme = Theme.of(context);
    // [F267-OVF-TEMPLATE] 큰 글자(B 2.0 · N 1.0 320×640)에서 시트 최대 높이를 넘는 빈/오류 안내를 스크롤로 — 내용·버튼·순서 그대로
    return SingleChildScrollView(
      child: Padding(
      padding: EdgeInsets.fromLTRB(
        ResponsiveHelper.spacing(context, 20),
        ResponsiveHelper.spacing(context, 24),
        ResponsiveHelper.spacing(context, 20),
        ResponsiveHelper.spacing(context, 8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.description_outlined, size: 48, color: AppColors.grey300),
          SizedBox(height: ResponsiveHelper.spacing(context, 12)),
          Text(
            error != null ? '템플릿 불러오기 실패' : '등록된 템플릿이 없습니다',
            style: ResponsiveHelper.bodyStyle(context).copyWith(
                color: error != null ? AppColors.errorDark : AppColors.textSecondary),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 4)),
          Text(
            error != null
                ? '오류가 발생했습니다. 아래에서 다시 시도하거나\n빈 계약서로 진행하세요.'
                : '계약서 조항 템플릿을 추가해두면\n빠르게 계약서를 작성할 수 있습니다.',
            textAlign: TextAlign.center,
            style:
                ResponsiveHelper.smallStyle(context, color: AppColors.textTertiary),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 20)),

          if (error != null) ...[
            // 에러 시: 다시 시도
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  setState(() {
                    _templates = null;
                    _loadError = null;
                  });
                  _load();
                },
                icon: const Icon(Icons.refresh, size: 16),
                label: Text('다시 시도',
                    style: ResponsiveHelper.smallStyle(context,
                        fontWeight: FontWeight.w600)),
                style: OutlinedButton.styleFrom(
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 10)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
          ] else ...[
            // 빈 상태 3개 선택지
            // 1) 기존 계약서로 시작
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _startImportFromEmpty,
                icon: const Icon(Icons.upload_file_outlined, size: 16),
                label: Text('기존 계약서로 시작',
                    style: ResponsiveHelper.smallStyle(context,
                        color: AppColors.textOnDark, fontWeight: FontWeight.w600)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primaryColor,
                  foregroundColor: AppColors.textOnDark,
                  elevation: 0,
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 12)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),

            // 2) ALfit 기본 조항 — 유형 선택 → 편집기 직행
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _startDefaultFromEmpty,
                icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                // CreationMethodSheet와 동일 명칭 — 완성된 계약서가 아니라
                //   작성을 시작하기 위한 참고용 기본 조항임을 이름에서 드러낸다.
                label: Text('ALfit 기본 조항',
                    style: ResponsiveHelper.smallStyle(context,
                        fontWeight: FontWeight.w600)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: theme.primaryColor,
                  side: BorderSide(color: theme.primaryColor.withValues(alpha: 0.5)),
                  padding: EdgeInsets.symmetric(
                      vertical: ResponsiveHelper.spacing(context, 12)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
            SizedBox(height: ResponsiveHelper.spacing(context, 8)),

            // 3) 빈 계약서로 진행
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, ContractTemplatePick.empty),
              child: Text(
                '빈 계약서로 진행',
                style: ResponsiveHelper.smallStyle(context,
                    color: AppColors.grey500),
              ),
            ),
          ],
        ],
      ),
      ),
    );
  }
}

// ─── 유형 배지 (소형) ─────────────────────────────────────────────

class _TemplateTypeBadge extends StatelessWidget {
  final String templateType;
  const _TemplateTypeBadge({required this.templateType});

  @override
  Widget build(BuildContext context) {
    Color color;
    Color bg;
    switch (templateType) {
      case ContractTemplateType.daily:
        color = AppColors.info;
        bg    = AppColors.infoBg;
        break;
      case ContractTemplateType.period:
        color = AppColors.success;
        bg    = AppColors.successBg;
        break;
      case ContractTemplateType.outsource:
        color = AppColors.warning;
        bg    = AppColors.warningBg;
        break;
      default:
        color = AppColors.grey600;
        bg    = AppColors.grey100;
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 5),
        vertical: ResponsiveHelper.spacing(context, 2),
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        ContractTemplateType.label(templateType),
        style: ResponsiveHelper.tinyStyle(context)
            .copyWith(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}
